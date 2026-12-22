//! A build on the background pool (`navigation.md` §7, ADR-0061).
//!
//! **The sources are copied at `start`,** on the calling thread, into one buffer the task owns,
//! so the caller may free or change its own geometry the moment `start` returns. The build runs
//! on whatever thread the executor chooses; `take` on the caller's thread answers the mesh, the
//! build's error, or nothing yet, and never blocks.
//!
//! **Arrival is presentation** (ADR-0061): when a mesh arrives may decide what is drawn and which
//! mesh a game uses from then on, never what a tick computed before it.

const std = @import("std");
const core = @import("core");

const config_mod = @import("config.zig");
const features_mod = @import("features.zig");
const input = @import("input.zig");
const poly = @import("poly.zig");

const Allocator = std.mem.Allocator;
const Vec3 = core.math.Vec3;

pub const StartError = Allocator.Error || core.tasks.StartError;

pub const Build = struct {
    state: *State,

    const State = struct {
        gpa: Allocator,
        config: config_mod.Config,
        positions: []Vec3,
        indices: []u32,
        sources: []input.Source,
        costs: []f32,
        volumes: []features_mod.Volume,
        links: []features_mod.LinkInput,
        result: poly.BuildError!poly.Mesh = error.OutOfMemory,
        done: core.tasks.Done = .{},
        begun: bool = false,
        taken: bool = false,

        fn run(context: *anyopaque) void {
            const self: *State = @ptrCast(@alignCast(context));
            self.result = poly.buildWith(self.gpa, self.config, self.sources, .{ .costs = self.costs, .volumes = self.volumes, .links = self.links });
        }

        fn destroy(self: *State) void {
            const gpa = self.gpa;
            gpa.free(self.positions);
            gpa.free(self.indices);
            gpa.free(self.sources);
            gpa.free(self.costs);
            gpa.free(self.volumes);
            gpa.free(self.links);
            gpa.destroy(self);
        }
    };

    /// Copies `sources` and starts their build on `tasks`. `gpa` must be safe to use from the
    /// executor's threads.
    pub fn start(tasks: core.Tasks, gpa: Allocator, config: config_mod.Config, sources: []const input.Source) StartError!Build {
        return startWith(tasks, gpa, config, sources, .{});
    }

    /// `start`, with `features` copied too.
    pub fn startWith(tasks: core.Tasks, gpa: Allocator, config: config_mod.Config, sources: []const input.Source, features: features_mod.Features) StartError!Build {
        var self = try prepare(gpa, config, sources, features);
        errdefer self.deinit();
        try self.begin(tasks);
        return self;
    }

    /// Copies everything and starts nothing: for a caller that keeps a build while an executor is
    /// full, and offers it again with `begin`.
    pub fn prepare(gpa: Allocator, config: config_mod.Config, sources: []const input.Source, features: features_mod.Features) Allocator.Error!Build {
        var positions: usize = 0;
        var indices: usize = 0;
        for (sources) |s| {
            positions += s.positions.len;
            indices += s.indices.len;
        }
        const state = try gpa.create(State);
        errdefer gpa.destroy(state);
        const p = try gpa.alloc(Vec3, positions);
        errdefer gpa.free(p);
        const ix = try gpa.alloc(u32, indices);
        errdefer gpa.free(ix);
        const copied = try gpa.alloc(input.Source, sources.len);
        errdefer gpa.free(copied);
        var pn: usize = 0;
        var in: usize = 0;
        for (sources, copied) |s, *c| {
            @memcpy(p[pn..][0..s.positions.len], s.positions);
            @memcpy(ix[in..][0..s.indices.len], s.indices);
            c.* = .{ .positions = p[pn..][0..s.positions.len], .indices = ix[in..][0..s.indices.len], .pose = s.pose };
            pn += s.positions.len;
            in += s.indices.len;
        }
        const costs = try gpa.dupe(f32, features.costs);
        errdefer gpa.free(costs);
        const volumes = try gpa.dupe(features_mod.Volume, features.volumes);
        errdefer gpa.free(volumes);
        const links = try gpa.dupe(features_mod.LinkInput, features.links);
        errdefer gpa.free(links);
        state.* = .{ .gpa = gpa, .config = config, .positions = p, .indices = ix, .sources = copied, .costs = costs, .volumes = volumes, .links = links };
        return .{ .state = state };
    }

    /// Hands a prepared build to `tasks`, once. A refusal leaves it as it was.
    pub fn begin(self: *Build, tasks: core.Tasks) core.tasks.StartError!void {
        if (self.state.begun) return;
        try tasks.start(.{ .context = self.state, .call = State.run }, &self.state.done);
        self.state.begun = true;
    }

    /// Returns once it has been built: here, if no thread had begun it. `tasks` is the one it was
    /// begun on.
    pub fn finish(self: *Build, tasks: core.Tasks) void {
        if (self.state.begun) return tasks.finish(&self.state.done);
        self.state.begun = true;
        State.run(self.state);
        self.state.done.set();
    }

    /// Whether the build has finished, so `take` will answer.
    pub fn ready(self: *const Build) bool {
        return self.state.done.isSet();
    }

    /// The mesh or the build's error once it has finished, and null before. Answers once: the
    /// mesh is the caller's from then on.
    pub fn take(self: *Build) ?(poly.BuildError!poly.Mesh) {
        if (!self.state.done.isSet() or self.state.taken) return null;
        self.state.taken = true;
        return self.state.result;
    }

    /// Frees the build. It must have finished, or never have begun; a mesh never taken is freed with it, which is how
    /// a stale build's result is discarded.
    pub fn deinit(self: *Build) void {
        std.debug.assert(!self.state.begun or self.state.done.isSet());
        if (!self.state.taken) {
            if (self.state.result) |*mesh| mesh.deinit(self.state.gpa) else |_| {}
        }
        self.state.destroy();
        self.* = undefined;
    }
};
