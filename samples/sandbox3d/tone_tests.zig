//! M42's tones in the sample (`docs/design/tone.md` §10): the shipped day and room as the
//! scenery acquires them, the exposure the frames follow across a cut between them, `--tone=off`,
//! and the `dusk` mod's AgX, grade and table, loaded from its compiled package with no code.
const std = @import("std");
const app = @import("app");
const core = @import("core");
const data = @import("data");
const render3d = @import("render3d");
const scenery_mod = @import("scenery.zig");
const options = @import("walk_test_options");

const testing = std.testing;
const Vec3 = core.math.Vec3;

fn id(text: []const u8) core.ContentId {
    return core.ContentId.fromString(text);
}

const Rig = struct {
    engine: *app.Engine,
    renderer: render3d.Renderer,
    content: render3d.Content,
    scenery: scenery_mod.Scenery = .{},

    fn init(self: *Rig) !void {
        self.engine = try app.Engine.init(testing.allocator, .{ .headless = true, .workers = 0, .content_dir = options.generated, .content = &.{
            .{ .base_dir = std.fs.path.dirname(options.core_package).?, .file = std.fs.path.basename(options.core_package), .root = "core-assets" },
            .{ .base_dir = std.fs.path.dirname(options.package).?, .file = std.fs.path.basename(options.package), .root = "sandbox3d-assets" },
        } });
        errdefer self.engine.deinit();
        self.renderer = try render3d.Renderer.init(testing.allocator, self.engine.gpu, .{ .cull = false });
        errdefer self.renderer.deinit();
        self.content = render3d.Content.init(testing.allocator, &self.renderer, &self.engine.assets, .default);
        self.scenery = .{};
        self.scenery.refresh(testing.allocator, &self.engine.store, &self.content);
    }

    fn deinit(self: *Rig) void {
        self.scenery.deinit(&self.content);
        self.content.deinit();
        self.renderer.deinit();
        self.engine.deinit();
    }

    fn constants(self: *Rig, handle: render3d.ToneHandle) render3d.renderer.ToneConstants {
        return self.renderer.tones.getConst(handle).?.constants;
    }
};

/// Where the scenery's room and yard are: inside the walls and out on the hillside.
const room: Vec3 = .init(0, 1.6, 0);
const yard: Vec3 = .init(70, 1.6, 0);

fn at(ev: f32) render3d.Measurement {
    return .{ .ev100 = ev, .frame = 0 };
}

test "tone: the scenery draws the yard with the day's tone and the room with the room's" {
    if (comptime !options.available) return error.SkipZigTest;
    var rig: Rig = undefined;
    try rig.init();
    defer rig.deinit();
    const day = rig.scenery.tone(yard).?;
    const inside = rig.scenery.tone(room).?;
    try testing.expect(!day.eql(inside));
    try testing.expectEqual(id("sandbox3d:tones.day"), rig.renderer.toneName(day).?);
    try testing.expectEqual(id("sandbox3d:tones.room"), rig.renderer.toneName(inside).?);
    // Neutral, ungraded, blooming at 0.04, and measuring for their automatic exposure.
    for ([_]render3d.ToneHandle{ day, inside }) |handle| {
        const c = rig.constants(handle);
        try testing.expectEqual([4]u32{ 0, 0, 0, 0 }, c.mode);
        try testing.expectEqual(@as(f32, 0.04), c.bloom[0]);
        try testing.expect(rig.renderer.tones.getConst(handle).?.metering != null);
    }
    // `--tone=off`: no tone, and the config's EV.
    rig.scenery.tones_enabled = false;
    try testing.expect(rig.scenery.tone(yard) == null);
    try testing.expectEqual(@as(?f32, 6), rig.scenery.exposureFor(yard, 6, at(12)));
}

test "tone: the exposure adapts by simulation time and keeps its EV across a cut into the room" {
    if (comptime !options.available) return error.SkipZigTest;
    var rig: Rig = undefined;
    try rig.init();
    defer rig.deinit();
    // The first frame starts at the day's ev100 and no time has passed.
    try testing.expectEqual(@as(?f32, 6), rig.scenery.exposureFor(yard, null, null));
    // Two seconds of a bright yard (EV 14), a frame every sixtieth: darkening at 1 stop a second.
    var ev: f32 = 6;
    for (0..120) |_| {
        rig.scenery.advance(1.0 / 60.0);
        ev = rig.scenery.exposureFor(yard, null, at(14)).?;
    }
    try testing.expectApproxEqAbs(@as(f32, 14 - 8 * @exp(@as(f32, -2))), ev, 1e-3);
    // Into the room: the EV it had, clamped to the room's range (at most 12), then brightening
    // toward the dim room's EV 4 at 3 stops a second.
    const cut = rig.scenery.exposureFor(room, null, at(4)).?;
    try testing.expectEqual(@min(ev, 12), cut);
    for (0..60) |_| {
        rig.scenery.advance(1.0 / 60.0);
        ev = rig.scenery.exposureFor(room, null, at(4)).?;
    }
    try testing.expectApproxEqAbs(@as(f32, 4 + (cut - 4) * @exp(@as(f32, -3))), ev, 1e-3);
    // Back out: the room's EV carries into the yard's range.
    try testing.expectEqual(ev, rig.scenery.exposureFor(yard, null, at(14)).?);
}

test "tone: dusk overrides the day's tone with AgX, its grade and its table, with no code" {
    if (comptime !options.available) return error.SkipZigTest;
    const gpa = testing.allocator;
    var rig: Rig = undefined;
    try rig.init();
    defer rig.deinit();
    const day = rig.scenery.tone(yard).?;
    const bytes = try rig.engine.os.readFile(gpa, options.dusk_package, 16 * 1024 * 1024);
    defer gpa.free(bytes);
    var diags: data.Diagnostics = .init(gpa, .default);
    defer diags.deinit(gpa);
    const handle = try rig.engine.store.add(gpa, "dusk:content", bytes, &rig.engine.schemas, &diags);
    try rig.engine.assets.mount(gpa, handle, options.dusk_generated);
    try rig.content.contentChanged();
    rig.scenery.refresh(gpa, &rig.engine.store, &rig.content);
    // The same tone, re-read behind its handle: AgX, graded, and its 17-entry table.
    try testing.expect(rig.scenery.tone(yard).?.eql(day));
    const c = rig.constants(day);
    try testing.expectEqual([4]u32{ 1, 1, 17, 0 }, c.mode);
    try testing.expectEqual(@as(f32, 0.05), c.bloom[0]);
    try testing.expectEqual(@as(f32, 1.08), c.white_balance[0][3]);
    // Its exposure starts from dusk's EV100 of 4; the room's tone is the base's still.
    try testing.expectEqual(@as(?f32, 4), rig.scenery.exposureFor(yard, null, null));
    try testing.expectEqual([4]u32{ 0, 0, 0, 0 }, rig.constants(rig.scenery.tone(room).?).mode);
}
