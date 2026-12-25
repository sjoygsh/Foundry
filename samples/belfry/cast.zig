//! Who is in the tower as a frame draws them: the keeper, the sextons with their lamps, and the crabs.
//! Each figure is drawn between the last two ticks, in the pose of the later one.
const std = @import("std");
const core = @import("core");
const data = @import("data");
const render3d = @import("render3d");
const Effects = @import("effects.zig").Effects;
const figure_mod = @import("figure.zig");
const records = @import("game_records.zig");
const settings_mod = @import("settings.zig");
const Play = @import("play.zig").Play;

const Vec3 = core.math.Vec3;
const Quat = core.math.Quat;
const Mat4 = core.math.Mat4;
const log = core.log.scoped(.belfry);

pub const Cast = struct {
    keeper: render3d.ModelHandle = .none,
    sextons: [records.max_sextons]render3d.ModelHandle = @splat(.none),
    lamps: [records.max_sextons]?render3d.Light = @splat(null),
    crabs: [records.max_crabs]render3d.ModelHandle = @splat(.none),

    /// From the game's records, at the start and wherever content changes. A model that does not load is
    /// said once and left out.
    pub fn init(content: *render3d.Content, store: *const data.Store, content_records: *const records.Records) Cast {
        var self: Cast = .{};
        self.keeper = acquire(content, figure_mod.Parts.keeper.model);
        for (content_records.sextons.slice(), 0..) |*r, i| {
            self.sextons[i] = acquire(content, r.model);
            if (r.lamp.isNone()) continue;
            self.lamps[i] = settings_mod.lightRecord(store, r.lamp) catch |err| blk: {
                log.warn("lamp {f} is not lit ({t})", .{ r.lamp, err });
                break :blk null;
            };
        }
        for (content_records.crabs.slice(), 0..) |*r, i| self.crabs[i] = acquire(content, r.model);
        return self;
    }
    pub fn deinit(self: *Cast, content: *render3d.Content) void {
        for ([_][]const render3d.ModelHandle{ &.{self.keeper}, &self.sextons, &self.crabs }) |list| {
            for (list) |handle| if (!handle.isNone()) content.releaseModel(handle);
        }
        self.* = .{};
    }
    fn acquire(content: *render3d.Content, id: core.ContentId) render3d.ModelHandle {
        return content.acquireModel(id) catch |err| {
            log.warn("model {f} is not drawn ({t})", .{ id, err });
            return .none;
        };
    }

    /// Where each lamp's flame is: in the hand the pose puts it in, or at its record's height without one.
    /// `effects` makes them flicker, each by its number after the `first` that are placed.
    pub fn addLights(self: *const Cast, renderer: *render3d.Renderer, play: *const Play, alpha: f32, effects: ?*const Effects, first: usize) !void {
        for (self.lamps, 0..) |lamp, slot| if (lamp) |l| {
            const at = play.sextonAt(slot, alpha) orelse continue;
            const pose = play.after.sextons[slot].?;
            const record = &play.game.records.sextons.items[slot];
            var light = l;
            const flame = if (slot < play.sexton_count) play.sextons[slot].grip(play.rigs, "lamp") else null;
            light.world = Mat4.translation(if (flame) |f| f.add(at.feet.sub(pose.feet)) else at.feet.add(.init(0, record.lamp_height, 0)));
            if (effects) |e| light = e.burning(light, first + slot);
            // One light too many is dropped, and the frame drawn: a mod may bring more than fit.
            renderer.addLight(light) catch |err| switch (err) {
                error.TooManyLights => return,
                else => return err,
            };
        };
    }

    /// Between `Renderer.begin` and the frame's end. `hide_keeper` is the camera's, with no room behind them.
    pub fn draw(self: *const Cast, content: *render3d.Content, play: *const Play, alpha: f32, hide_keeper: bool) !void {
        if (!hide_keeper) try figure(content, self.keeper, &play.keeper, play.keeperWorld(alpha));
        for (play.sextons[0..play.sexton_count], 0..) |*f, slot| if (play.sextonAt(slot, alpha)) |at| {
            try figure(content, self.sextons[slot], f, Mat4.trs(at.feet, Quat.fromAxisAngle(.up, at.yaw), .one));
        };
        for (self.crabs, 0..) |model, slot| if (!model.isNone()) if (play.crabAt(slot, alpha)) |at| {
            try content.drawModel(.{ .model = model, .world = Mat4.trs(at.feet, Quat.fromAxisAngle(.up, at.yaw), .one) });
        };
    }
    fn figure(content: *render3d.Content, model: render3d.ModelHandle, f: *const figure_mod.Figure, world: Mat4) !void {
        if (model.isNone() or f.skin().len == 0) return;
        try content.drawModel(.{ .model = model, .world = world, .skin = f.skin() });
    }
};
