//! What a mod's job and asset request promise (`docs/design/public-api-v10.md` §14.2), against
//! executors that finish in every order. The same calls from C are `engine/tests/abi_policy.zig`'s.

const std = @import("std");
const asset = @import("asset");
const core = @import("core");
const data = @import("data");
const scene = @import("scene");

const api = @import("api.zig");
const host_mod = @import("host.zig");
const policy = @import("policy.zig");
const test_engine = @import("test_engine.zig");
const types = @import("types.zig");
const work_types = @import("work_types.zig");

const testing = std.testing;
const expectEqual = testing.expectEqual;
const Manual = core.tasks.Manual;
const Mod = types.Mod;
const Result = types.Result;
const TestEngine = test_engine.TestEngine;
const Host = host_mod.HostOf(TestEngine);
const v10 = api.TableOf(Host).v10;

const Fixture = struct {
    engine: TestEngine,
    host: Host,
    manual: Manual,
    a: Mod = .none,
    b: Mod = .none,

    fn init(queue: u32) !*Fixture {
        const f = try testing.allocator.create(Fixture);
        f.* = .{ .engine = try .init(testing.allocator), .host = .{}, .manual = try .init(testing.allocator, queue) };
        f.engine.settle();
        f.host = .{
            .engine = &f.engine,
            .tasks = f.manual.tasks(),
            .tasks_allocator = testing.allocator,
            .policy = .{ .of = &policyFor },
        };
        f.host.bind();
        f.a = try f.host.issueMod(.fromString("a:mod"), "a:mod");
        f.b = try f.host.issueMod(.fromString("b:mod"), "b:mod");
        return f;
    }

    fn policyFor(_: ?*anyopaque, id: core.ContentId) policy.Policy {
        if (id.eql(.fromString("a:mod"))) return .{ .limits = .{ .jobs = 6, .job_bytes = 256 } };
        return .{};
    }

    fn deinit(f: *Fixture) void {
        f.host.unbind();
        f.engine.deinit();
        f.manual.deinit();
        testing.allocator.destroy(f);
    }

    fn start(f: *Fixture, who: Mod, desc: work_types.JobDesc, out: *work_types.Job) Result {
        const scope = f.host.enterCaller(who);
        defer scope.restore();
        return v10.job_start(who, &desc, out);
    }

    fn poll(f: *Fixture, who: Mod, job: work_types.Job) !work_types.JobStatus {
        const scope = f.host.enterCaller(who);
        defer scope.restore();
        var status: work_types.JobStatus = .{};
        try expectEqual(Result.ok, v10.job_poll(job, &status));
        return status;
    }

    fn release(f: *Fixture, who: Mod, job: work_types.Job) Result {
        const scope = f.host.enterCaller(who);
        defer scope.restore();
        return v10.job_release(job);
    }

    fn usedBy(f: *Fixture, who: Mod) [2]u64 {
        return .{ f.host.used(who, .jobs), f.host.used(who, .job_bytes) };
    }

    /// Runs `update` as a system of `who`'s, as a world would.
    fn inSystem(f: *Fixture, who: Mod, ctx: ?*anyopaque, update: types.SystemUpdate) !void {
        const slot = f.host.openSystem(who, .{ .ctx = ctx, .update = update }) orelse return error.TestUnexpectedResult;
        defer f.host.closeSystem(slot);
        var world: scene.World = undefined; // never read: the ABI drops it
        Host.systemUpdate(slot, &world, .{ .tick = 0, .delta = .{ .ns = 1 } });
    }
};

/// Sums its input's bytes into a `u32`.
fn sum(input: ?*const anyopaque, input_size: u64, output: ?*anyopaque, output_size: u64) callconv(.c) i32 {
    if (output_size != 4) return @intFromEnum(Result.invalid_argument);
    const total: *u32 = @ptrCast(@alignCast(output.?));
    for (@as([*]const u8, @ptrCast(input.?))[0..@intCast(input_size)]) |b| total.* += b;
    return 0;
}

fn sumOf(status: work_types.JobStatus) u32 {
    return @as(*const u32, @ptrCast(@alignCast(status.output.?))).*;
}

const Order = enum { immediate, forward, reverse, only_when_due, full_queue, pool };

/// A system that starts a job a tick, each due one to three ticks on, and writes down every
/// state it sees. What it writes is what a simulation could act on.
const Watcher = struct {
    who: Mod,
    tick: u32 = 0,
    jobs: [12]work_types.Job = @splat(.none),
    seen: [12][12]u32 = @splat(@splat(9)),
    wrong: u32 = 0,

    fn after(i: usize) u32 {
        return @intCast(i % 3 + 1);
    }

    fn update(ctx: ?*anyopaque, _: ?*const types.Step) callconv(.c) void {
        const self: *Watcher = @ptrCast(@alignCast(ctx.?));
        for (self.jobs[0..self.tick], 0..) |*job, i| {
            if (job.isNone()) continue;
            var status: work_types.JobStatus = .{};
            if (v10.job_poll(job.*, &status) != .ok) self.wrong += 1;
            self.seen[self.tick][i] = status.state;
            if (status.state != work_types.succeeded) continue;
            if (sumOf(status) != i * 2) self.wrong += 1;
            if (v10.job_release(job.*) != .ok) self.wrong += 1;
            job.* = .none;
        }
        const input: [2]u8 = @splat(@intCast(self.tick));
        const desc: work_types.JobDesc = .{ .run = sum, .after_ticks = after(self.tick), .input = &input, .input_size = 2, .output_size = 4 };
        if (v10.job_start(self.who, &desc, &self.jobs[self.tick]) != .ok) self.wrong += 1;
        self.tick += 1;
    }
};

test "a system sees a result on exactly its tick, in every completion order" {
    for (std.enums.values(Order)) |order| {
        const f = try Fixture.init(if (order == .full_queue) 0 else 16);
        defer f.deinit();
        const pool = try f.engine.os.startBackground(testing.allocator, .{ .count = 2 });
        defer pool.deinit();
        switch (order) {
            .immediate => f.host.tasks = core.tasks.immediate,
            .pool => f.host.tasks = pool.tasks(),
            else => {},
        }
        // The fixture's host outlives neither: everything is released before the pool goes.
        defer f.host.work.releaseOwner(&f.host, null);

        var watcher: Watcher = .{ .who = f.a };
        for (0..12) |tick| {
            f.host.pump();
            try f.inSystem(f.a, &watcher, Watcher.update);
            switch (order) {
                .forward => f.manual.runAll(),
                .reverse => while (f.manual.pending() > 0) f.manual.runLast(),
                else => {},
            }
            for (0..tick) |i| {
                const due = i + Watcher.after(i);
                const want: u32 = if (tick < due) work_types.pending else if (tick == due) work_types.succeeded else 9;
                try expectEqual(want, watcher.seen[tick][i]);
            }
        }
        try expectEqual(@as(u32, 0), watcher.wrong);
        // A wait is counted when there was one, and only then.
        switch (order) {
            .immediate, .forward, .reverse => try expectEqual(@as(u64, 0), f.host.waitsOf(f.a)),
            .only_when_due, .full_queue => try expectEqual(@as(u64, 10), f.host.waitsOf(f.a)),
            .pool => {},
        }
    }
}

test "a presentation result arrives when it is done, and a system may not look" {
    const f = try Fixture.init(4);
    defer f.deinit();
    var job: work_types.Job = .none;
    var input = [_]u8{ 1, 2, 3 };
    try expectEqual(Result.ok, f.start(f.a, .{ .run = sum, .input = &input, .input_size = 3, .output_size = 4 }, &job));
    // Copied: what the mod does with its own buffer now is its own business.
    input = @splat(100);

    try expectEqual(work_types.pending, (try f.poll(f.a, job)).state);
    f.manual.runAll();
    const Look = struct {
        fn update(ctx: ?*anyopaque, _: ?*const types.Step) callconv(.c) void {
            const look: *@This() = @ptrCast(@alignCast(ctx.?));
            var status: work_types.JobStatus = .{};
            look.got = v10.job_poll(look.job, &status);
        }
        job: work_types.Job,
        got: Result = .ok,
    };
    var look: Look = .{ .job = job };
    try f.inSystem(f.a, &look, Look.update);
    try expectEqual(Result.refused, look.got);

    const status = try f.poll(f.a, job);
    try expectEqual(work_types.succeeded, status.state);
    try expectEqual(@as(u32, 6), sumOf(status));
    try testing.expect(std.mem.isAligned(@intFromPtr(status.output.?), 16));
    try expectEqual(Result.ok, f.release(f.a, job));
}

test "a job finds its output all zeros, whatever the memory held" {
    const f = try Fixture.init(4);
    defer f.deinit();
    const memory = try testing.allocator.alloc(u8, 4096);
    defer testing.allocator.free(memory);
    @memset(memory, 0xa5);
    var fixed: std.heap.FixedBufferAllocator = .init(memory);
    f.host.tasks_allocator = fixed.allocator();
    const looks = struct {
        fn at(_: ?*const anyopaque, _: u64, output: ?*anyopaque, size: u64) callconv(.c) i32 {
            const bytes = @as([*]u8, @ptrCast(output.?))[0..@intCast(size)];
            defer @memset(bytes, 0x5a);
            return if (std.mem.allEqual(u8, bytes, 0)) 0 else @intFromEnum(Result.internal);
        }
    };
    // The second has the first one's memory. One is run by a thread, and one by the tick that wanted it.
    for ([_]core.Tasks{ core.tasks.immediate, f.manual.tasks() }) |tasks| {
        f.host.tasks = tasks;
        var job: work_types.Job = .none;
        try expectEqual(Result.ok, f.start(f.a, .{ .run = looks.at, .after_ticks = 1, .output_size = 64 }, &job));
        f.host.pump();
        try expectEqual(work_types.succeeded, (try f.poll(f.a, job)).state);
        try expectEqual(Result.ok, f.release(f.a, job));
    }
}

test "a job that fails says why, and an answer that is no code is an internal error" {
    const f = try Fixture.init(4);
    defer f.deinit();
    f.host.tasks = core.tasks.immediate;
    const answers = struct {
        fn missing(_: ?*const anyopaque, _: u64, _: ?*anyopaque, _: u64) callconv(.c) i32 {
            return @intFromEnum(Result.not_found);
        }
        fn nonsense(input: ?*const anyopaque, _: u64, output: ?*anyopaque, _: u64) callconv(.c) i32 {
            return if (input == null and output == null) 12345 else 0;
        }
    };
    var job: work_types.Job = .none;
    for ([_]work_types.JobFn{ answers.missing, answers.nonsense }, [_]Result{ .not_found, .internal }, [_]u64{ 8, 0 }) |run, want, output| {
        try expectEqual(Result.ok, f.start(f.a, .{ .run = run, .output_size = output }, &job));
        const status = try f.poll(f.a, job);
        try expectEqual(work_types.failed, status.state);
        try expectEqual(@intFromEnum(want), status.result);
        try testing.expect(status.output == null and status.output_size == 0);
        try expectEqual(Result.ok, f.release(f.a, job));
    }
}

test "every refusal of the job calls" {
    const f = try Fixture.init(8);
    defer f.deinit();
    const good: work_types.JobDesc = .{ .run = sum, .input = "ab", .input_size = 2, .output_size = 4 };
    var job: work_types.Job = .none;
    var status: work_types.JobStatus = .{};

    var bad = good;
    bad.size -= 1;
    try expectEqual(Result.invalid_argument, f.start(f.a, bad, &job));
    bad = good;
    bad.run = null;
    try expectEqual(Result.invalid_argument, f.start(f.a, bad, &job));
    bad = good;
    bad.input = null;
    try expectEqual(Result.invalid_argument, f.start(f.a, bad, &job));
    // Sizes no buffer could have, alone and summed past 64 bits.
    bad = good;
    bad.output_size = std.math.maxInt(u64);
    try expectEqual(Result.limit, f.start(f.a, bad, &job));
    bad.output_size = 255;
    try expectEqual(Result.limit, f.start(f.a, bad, &job));
    try expectEqual(Result.refused, v10.job_start(f.a, &good, &job));
    try testing.expect(job.isNone());

    try expectEqual(Result.ok, f.start(f.a, good, &job));
    // Nobody else's to read or to end, the application's client included.
    try expectEqual(Result.refused, f.release(f.b, job));
    try expectEqual(Result.refused, v10.job_poll(job, &status));
    {
        const scope = f.host.enterCaller(f.a);
        defer scope.restore();
        status.size = 0;
        try expectEqual(Result.invalid_argument, v10.job_poll(job, &status));
        // A job is not an asset request, whatever its bits say.
        var other: work_types.AssetStatus = .{};
        try expectEqual(Result.invalid_handle, v10.asset_acquire_poll(.{ .bits = job.bits }, &other));
        try expectEqual(Result.invalid_handle, v10.job_release(.{ .bits = std.math.maxInt(u64) }));
        try expectEqual(Result.invalid_handle, v10.job_release(.none));
    }
    f.manual.runAll();
    try expectEqual(Result.ok, f.release(f.a, job));
    try expectEqual(Result.invalid_handle, f.release(f.a, job));

    f.host.tasks = null;
    try expectEqual(Result.unavailable, f.start(f.a, good, &job));
}

test "jobs and their bytes are limited, and a release makes room when no thread could tell" {
    const f = try Fixture.init(16);
    defer f.deinit();
    const desc: work_types.JobDesc = .{ .run = sum, .input = "ab", .input_size = 2, .output_size = 4 };
    var jobs: [7]work_types.Job = @splat(.none);
    var soon = desc;
    soon.after_ticks = 3;
    try expectEqual(Result.ok, f.start(f.a, soon, &jobs[0]));
    for (jobs[1..6]) |*job| try expectEqual(Result.ok, f.start(f.a, desc, job));
    try expectEqual([2]u64{ 6, 36 }, f.usedBy(f.a));
    try expectEqual([2]u64{ 0, 0 }, f.usedBy(f.b));
    try expectEqual(Result.limit, f.start(f.a, desc, &jobs[6]));
    // It is one mod's limit, not everybody's.
    try expectEqual(Result.ok, f.start(f.b, desc, &jobs[6]));

    // Abandoned while a thread may have it: the handle dies now, the room comes back after.
    try expectEqual(Result.ok, f.release(f.a, jobs[1]));
    try expectEqual(Result.invalid_handle, f.release(f.a, jobs[1]));
    f.host.pump();
    try expectEqual([2]u64{ 6, 36 }, f.usedBy(f.a));
    // A tick's keeps its room to its tick, though it has long finished.
    try expectEqual(Result.ok, f.release(f.a, jobs[0]));
    f.manual.runAll();
    try expectEqual([2]u64{ 6, 36 }, f.usedBy(f.a));
    f.host.pump();
    try expectEqual([2]u64{ 5, 30 }, f.usedBy(f.a));
    f.host.pump();
    try expectEqual([2]u64{ 4, 24 }, f.usedBy(f.a));
    try expectEqual(@as(u64, 0), f.host.waitsOf(f.a));
    try expectEqual(Result.ok, f.start(f.a, desc, &jobs[0]));

    // Bytes alone can be what runs out.
    var big = desc;
    big.output_size = 230;
    try expectEqual(Result.limit, f.start(f.a, big, &jobs[1]));
    big.output_size = 220;
    try expectEqual(Result.ok, f.start(f.a, big, &jobs[1]));
    f.manual.runAll();
}

test "a job let go before its tick stops counting on that tick, though no thread has run it" {
    const f = try Fixture.init(4);
    defer f.deinit();
    var job: work_types.Job = .none;
    try expectEqual(Result.ok, f.start(f.a, .{ .run = sum, .after_ticks = 1, .input = "ab", .input_size = 2, .output_size = 4 }, &job));
    try expectEqual(Result.ok, f.release(f.a, job));
    try expectEqual([2]u64{ 1, 6 }, f.usedBy(f.a));
    f.host.pump();
    // How long it stays with a thread is the machine's, and a simulation can ask what it has left.
    try expectEqual(@as(u32, 1), f.manual.pending());
    try expectEqual([2]u64{ 0, 0 }, f.usedBy(f.a));
    f.manual.runAll();
}

test "a mod that is refused takes its running jobs with it, and no one else's" {
    const f = try Fixture.init(4);
    defer f.deinit();
    const Mark = struct {
        var ran: u32 = 0;
        fn run(_: ?*const anyopaque, _: u64, _: ?*anyopaque, _: u64) callconv(.c) i32 {
            ran += 1;
            return 0;
        }
    };
    Mark.ran = 0;
    var mine: work_types.Job = .none;
    var other: work_types.Job = .none;
    try expectEqual(Result.ok, f.start(f.a, .{ .run = Mark.run }, &mine));
    try expectEqual(Result.ok, f.start(f.b, .{ .run = Mark.run }, &other));
    f.host.refuseMod(f.a);
    // Its own was finished before its memory went; the other is still queued.
    try expectEqual(@as(u32, 1), Mark.ran);
    try expectEqual(@as(u32, 1), f.manual.pending());
    try expectEqual(work_types.pending, (try f.poll(f.b, other)).state);
    // And with one in flight, the host goes down cleanly: `unbind` finishes it.
}

const blobs =
    \\@schema blob { source string }
    \\blob mymod:blob.one { source "one.bin" }
    \\blob mymod:blob.gone { source "gone.bin" }
;

const Blob = struct {
    fn load(_: ?*anyopaque, _: std.mem.Allocator, _: data.store.Record, bytes: []const u8) asset.LoadError!asset.Payload {
        return .{ .bits = bytes.len };
    }
    fn unload(_: ?*anyopaque, _: std.mem.Allocator, _: asset.Payload) void {}
};

fn withBlobs(f: *Fixture) !void {
    try asset.schemas.registerAll(testing.allocator, &f.engine.schemas);
    const package = try f.engine.loadPackage("mymod:content", blobs);
    try f.engine.writeSource(package, "one.bin", "aaaa");
    try f.engine.assets.registerLoader(testing.allocator, .{
        .schema = data.SchemaId.fromStringUnchecked("mymod:blob"),
        .load = Blob.load,
        .unload = Blob.unload,
    });
    f.engine.assets.useTasks(f.manual.tasks());
}

/// Requests both blobs for the third tick and writes down what each tick sees.
const Asker = struct {
    who: Mod,
    requests: [2]work_types.AssetRequest = @splat(.none),
    seen: [5][2]work_types.AssetStatus = @splat(@splat(.{})),
    tick: usize = 0,
    wrong: u32 = 0,

    fn update(ctx: ?*anyopaque, _: ?*const types.Step) callconv(.c) void {
        const self: *Asker = @ptrCast(@alignCast(ctx.?));
        if (self.tick == 0) for ([_][]const u8{ "mymod:blob.one", "mymod:blob.gone" }, &self.requests) |name, *r| {
            if (v10.asset_acquire_start(self.who, .fromString(name), 3, r) != .ok) self.wrong += 1;
        };
        for (self.requests, &self.seen[self.tick]) |r, *s| if (v10.asset_acquire_poll(r, s) != .ok) {
            self.wrong += 1;
        };
        self.tick += 1;
    }
};

test "an asset asked for ahead is there on exactly its tick, in every order, and so is its failure" {
    for ([_]Order{ .forward, .reverse, .only_when_due }) |order| {
        const f = try Fixture.init(8);
        defer f.deinit();
        try withBlobs(f);
        defer f.manual.runAll();
        var asker: Asker = .{ .who = f.a };
        for (0..5) |tick| {
            // A frame's own pump, then its step, as the engine orders them.
            _ = f.engine.assets.pump(testing.allocator, .{});
            f.host.pump();
            try f.inSystem(f.a, &asker, Asker.update);
            switch (order) {
                .forward => f.manual.runAll(),
                .reverse => while (f.manual.pending() > 0) f.manual.runLast(),
                else => {},
            }
            const one, const gone = asker.seen[tick];
            try expectEqual(if (tick < 3) work_types.pending else work_types.succeeded, one.state);
            try expectEqual(if (tick < 3) work_types.pending else work_types.failed, gone.state);
            try expectEqual(tick < 3, one.asset.isNone());
            try testing.expect(gone.asset.isNone());
            if (tick >= 3) try expectEqual(@intFromEnum(Result.not_found), gone.result);
        }
        try expectEqual(@as(u32, 0), asker.wrong);
        try expectEqual(@as(u64, if (order == .only_when_due) 2 else 0), f.host.waitsOf(f.a));

        // One reference came over, however often it was polled, and it outlives the request.
        const handle = asker.seen[4][0].asset;
        var refs: u32 = 0;
        try expectEqual(Result.ok, v10.asset_refcount(handle, &refs));
        try expectEqual(@as(u32, 1), refs);
        const scope = f.host.enterCaller(f.a);
        defer scope.restore();
        for (asker.requests) |r| try expectEqual(Result.ok, v10.asset_acquire_release(r));
        try expectEqual(Result.invalid_handle, v10.asset_acquire_release(asker.requests[0]));
        try expectEqual(Result.ok, v10.asset_refcount(handle, &refs));
        try expectEqual(@as(u32, 1), refs);
        try expectEqual(Result.ok, v10.asset_release(handle));
        try expectEqual([2]u64{ 0, 0 }, f.usedBy(f.a));
    }
}

test "a request nobody waits for lets its asset go, and each refusal of the asset calls" {
    const f = try Fixture.init(8);
    defer f.deinit();
    try withBlobs(f);
    defer f.manual.runAll();
    const one: types.ContentId = .fromString("mymod:blob.one");
    var request: work_types.AssetRequest = .none;
    var status: work_types.AssetStatus = .{};
    try expectEqual(Result.refused, v10.asset_acquire_start(f.a, one, 0, &request));

    const scope = f.host.enterCaller(f.a);
    defer scope.restore();
    try expectEqual(Result.invalid_argument, v10.asset_acquire_start(f.a, .none, 0, &request));
    try expectEqual(Result.not_found, v10.asset_acquire_start(f.a, .fromString("mymod:nothing"), 0, &request));
    try expectEqual(Result.refused, v10.asset_acquire_start(f.b, one, 0, &request));
    try testing.expect(request.isNone());

    try expectEqual(Result.ok, v10.asset_acquire_start(f.a, one, 0, &request));
    try expectEqual([2]u64{ 1, 0 }, f.usedBy(f.a));
    status.size = 1;
    try expectEqual(Result.invalid_argument, v10.asset_acquire_poll(request, &status));
    status = .{};
    try expectEqual(Result.ok, v10.asset_acquire_poll(request, &status));
    try expectEqual(work_types.pending, status.state);
    try expectEqual(Result.invalid_handle, v10.job_release(.{ .bits = request.bits }));
    {
        const theirs = f.host.enterCaller(f.b);
        defer theirs.restore();
        try expectEqual(Result.refused, v10.asset_acquire_poll(request, &status));
        try expectEqual(Result.refused, v10.asset_acquire_release(request));
    }
    try expectEqual(Result.ok, v10.asset_acquire_release(request));
    f.manual.runAll();
    _ = f.engine.assets.pump(testing.allocator, .{});
    try testing.expect(f.engine.assets.find(one) == null);

    // Finished, never collected, and given back with its mod.
    try expectEqual(Result.ok, v10.asset_acquire_start(f.a, one, 0, &request));
    _ = f.engine.assets.pump(testing.allocator, .{});
    f.manual.runAll();
    _ = f.engine.assets.pump(testing.allocator, .{});
    const handle = f.engine.assets.find(one).?;
    try expectEqual(@as(?u32, 1), f.engine.assets.refCount(handle));
    f.host.refuseMod(f.a);
    try expectEqual(@as(?u32, 0), f.engine.assets.refCount(handle));
}
