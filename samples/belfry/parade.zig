//! `FOUNDRY_BELFRY_CLIPS=1`: the keeper and a sexton stand by the door and play every clip and blend
//! they have, one after another, so a person or a run nobody watches sees each drawn.
const std = @import("std");
const asset = @import("asset");
const core = @import("core");
const render3d = @import("render3d");
const figure_mod = @import("figure.zig");
const level_mod = @import("level.zig");
const ContentId = core.ContentId;
const Mat4 = core.math.Mat4;
const Quat = core.math.Quat;
const Vec3 = core.math.Vec3;
const log = core.log.scoped(.belfry);

/// The sexton as its set names it, since the parade needs no sexton record.
const sexton: figure_mod.Parts = .{
    .model = .fromString("belfry:models.sexton"),
    .set = .fromString("belfry:sexton.set"),
    .machine = .fromString("belfry:sexton.machine"),
};

pub const Parade = struct {
    seconds_each: f32,
    walkers: [2]Walker,

    const Walker = struct {
        figure: figure_mod.Figure,
        model: render3d.ModelHandle = .none,
        at: Vec3,
        index: usize = 0,
        seconds: f32 = 0,
        /// Clips drawn at least once.
        drawn: std.StaticBitSet(64) = .initEmpty(),
    };

    pub fn init(content: *render3d.Content, rigs: *asset.Rigs, seconds_each: f32) !Parade {
        var self: Parade = .{ .seconds_each = seconds_each, .walkers = undefined };
        for (&self.walkers, [_]figure_mod.Parts{ .keeper, sexton }, [_]f32{ -0.7, 0.7 }) |*w, parts, x| {
            w.* = .{ .figure = try .init(rigs, parts), .at = .init(x, -0.4, 7.5) };
            w.model = content.acquireModel(parts.model) catch |err| blk: {
                log.warn("model {f} is not drawn ({t})", .{ parts.model, err });
                break :blk .none;
            };
        }
        return self;
    }
    pub fn deinit(self: *Parade, content: *render3d.Content, rigs: *asset.Rigs) void {
        for (&self.walkers) |*w| {
            if (!w.model.isNone()) content.releaseModel(w.model);
            w.figure.deinit(rigs);
        }
    }

    pub fn step(self: *Parade, rigs: *const asset.Rigs, dt: f32) void {
        for (&self.walkers) |*w| {
            const clips = w.figure.clips(rigs);
            if (clips.len == 0) continue;
            w.seconds += dt;
            if (w.seconds >= self.seconds_each) {
                w.seconds = 0;
                w.index = (w.index + 1) % clips.len;
                log.info("clips: {s}", .{clips[w.index].label});
            }
            _ = w.figure.show(rigs, w.index, w.seconds, Mat4.trs(w.at, Quat.fromAxisAngle(.up, std.math.pi * 0.85), .one));
        }
    }
    pub fn draw(self: *Parade, content: *render3d.Content) !void {
        for (&self.walkers) |*w| {
            if (w.model.isNone() or w.figure.skin().len == 0) continue;
            try content.drawModel(.{ .model = w.model, .world = w.figure.to_world, .skin = w.figure.skin() });
            if (w.index < w.drawn.capacity()) w.drawn.set(w.index);
        }
    }
    pub fn report(self: *const Parade, rigs: *const asset.Rigs) void {
        for (&self.walkers) |*w| log.info("clips: {f} drew {d} of {d}", .{ w.figure.parts.model, w.drawn.count(), w.figure.clips(rigs).len });
    }
    /// Near and in front, where both are seen whole.
    pub fn orbit() level_mod.Orbit {
        return .{ .yaw = 0, .pitch = -0.1, .distance = 4.5, .target = .init(0, 0.6, 7.5) };
    }
};
