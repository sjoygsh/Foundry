//! `FoundryApi_v10` attacked by a real C mod, beside an honest neighbour that owns one of
//! everything (`public-api-v10.md` §14.2, M48 Step 12).
//!
//! The host is `whole_host.zig`'s, with every subsystem lent. What is asked is that each attack gets
//! its documented answer, that the neighbour's things and the simulation are what they are with no
//! attacker at all, and that afterwards nothing of the attacker's is left.

const std = @import("std");
const abi = @import("abi");
const core = @import("core");
const physics = @import("physics3d");
const platform = @import("platform");
const render = @import("render3d");
const scene = @import("scene");
const options = @import("mod_pipeline_options");

const whole = @import("whole_host.zig");
const models = @import("model_content.zig");

const t = std.testing;
const gpa = t.allocator;
const id = models.id;
const R = abi.Result;
const api = whole.api;
const Whole = whole.Whole;
const d3 = abi.public3d;

/// The fixture's `Foreign`: every handle in the table is one `uint64_t`.
const Foreign = extern struct {
    mod: u64 = 0,
    instance: u64 = 0,
    skinned: u64 = 0,
    light: u64 = 0,
    emitter: u64 = 0,
    body: u64 = 0,
    character: u64 = 0,
    mesh: u64 = 0,
    texture: u64 = 0,
    material: u64 = 0,
    job: u64 = 0,
    request: u64 = 0,
    nav_mesh: u64 = 0,
    crowd: u64 = 0,
    agent: u64 = 0,
    voice: u64 = 0,
    screen: u64 = 0,
    figure: u64 = 0,
};

const Report = extern struct {
    failed_line: u32,
    failed_code: i32,
    calls: u32,
    frames: u32,
    steps: u32,
    jobs_answered: u32,
};

pub fn policyFor(_: ?*anyopaque, who: core.ContentId) abi.Policy {
    if (who.eql(id("a:mod"))) return .{ .grants = .initFull() };
    return .{
        .grants = if (who.eql(id("bad:granted"))) .initFull() else .initEmpty(),
        .limits = .{
            .instances = 8,
            .lights = 3,
            .casting_lights = 1,
            .bodies = 8,
            .characters = 2,
            .geometry_bytes = 64 << 10,
            .meshes = 4,
            .textures = 4,
            .materials = 4,
            .particles = 200,
            .emitters = 2,
            .nav_meshes = 3,
            .crowds = 1,
            .agents = 8,
            .animated_instances = 2,
            .voices = 3,
            .screens = 2,
            .jobs = 4,
            .job_bytes = 4096,
        },
    };
}

fn at(x: f32, y: f32, z: f32) d3.Mat4 {
    return @bitCast(core.math.Mat4.translation(.init(x, y, z)));
}

fn quietJob(_: ?*const anyopaque, _: u64, output: ?*anyopaque, size: u64) callconv(.c) i32 {
    const bytes: [*]u8 = @ptrCast(output.?);
    @memset(bytes[0..size], 7);
    return 0;
}

/// A value field by field, since an `extern` struct's padding is not a value: an optimized build
/// may leave anything there, and did on Windows (M48 Step 14).
fn feed(h: *std.hash.Wyhash, value: anytype) void {
    switch (@typeInfo(@TypeOf(value))) {
        .@"struct" => |info| inline for (info.fields) |field| feed(h, @field(value, field.name)),
        .float, .int => h.update(std.mem.asBytes(&value)),
        else => @compileError("not hashed: " ++ @typeName(@TypeOf(value))),
    }
}

/// An honest mod with one of everything, played by the same table from Zig.
pub const Neighbour = struct {
    w: *Whole,
    self: abi.Mod,
    has: Foreign = .{},
    drew: u32 = 0,

    pub fn init(w: *Whole) !*Neighbour {
        const n = try gpa.create(Neighbour);
        errdefer gpa.destroy(n);
        n.* = .{ .w = w, .self = try w.host.issueMod(id("a:mod"), "a:mod") };
        n.has.mod = n.self.bits;
        const scope = w.host.enterCaller(n.self);
        defer scope.restore();
        const self = n.self;
        const here = at(0, 0, -3);
        const corners = [_]d3.Vec3{ .{ .x = 0, .y = 0, .z = 0 }, .{ .x = 1, .y = 0, .z = 0 }, .{ .x = 0, .y = 1, .z = 0 } };
        const texels: [16]u8 = @splat(200);
        try t.expectEqual(R.ok, api.render3d_instance_create_ex(self, id("demo:models.pair"), &here, @ptrCast(&n.has.instance)));
        try t.expectEqual(R.ok, api.render3d_instance_create_ex(self, id("demo:hero"), &here, @ptrCast(&n.has.skinned)));
        try t.expectEqual(R.ok, api.render3d_light_create_ex(self, &.{ .kind = 1, .color = .{ .x = 1, .y = 1, .z = 1 }, .intensity = 10, .range = 4 }, @ptrCast(&n.has.light)));
        try t.expectEqual(R.ok, api.particles_create(self, id("demo:fx.sparks"), &here, 5, @ptrCast(&n.has.emitter)));
        try t.expectEqual(R.ok, api.runtime_mesh_create(self, &.{ .positions = &corners, .indices = &[_]u32{ 0, 1, 2 }, .vertex_count = 3, .index_count = 3 }, @ptrCast(&n.has.mesh)));
        try t.expectEqual(R.ok, api.runtime_texture_create(self, &.{ .width = 2, .height = 2, .pixels = &texels, .pixel_bytes = 16 }, @ptrCast(&n.has.texture)));
        try t.expectEqual(R.ok, api.runtime_material_create(self, &.{ .base_color_texture = .{ .runtime = .{ .bits = n.has.texture } } }, @ptrCast(&n.has.material)));
        try t.expectEqual(R.ok, api.job_start(self, &.{ .run = &quietJob, .output_size = 4 }, @ptrCast(&n.has.job)));
        try t.expectEqual(R.ok, api.asset_acquire_start(self, id("demo:textures.crate"), 0, @ptrCast(&n.has.request)));
        try t.expectEqual(R.ok, api.nav_mesh_build(self, id("demo:nav.yard"), null, 0, 1, @ptrCast(&n.has.nav_mesh)));
        try t.expectEqual(R.ok, api.audio_play_ex(self, &.{ .sound = id("demo:sound.hum"), .looping = 1, .gain = 0.5 }, @ptrCast(&n.has.voice)));
        try t.expectEqual(R.ok, api.ui_screen_open(self, id("demo:layouts.panel"), @ptrCast(&n.has.screen)));
        try t.expectEqual(R.ok, api.world_create_entity(@ptrCast(&n.has.figure)));
        try t.expectEqual(R.ok, api.animator_add(.{ .bits = n.has.figure }, id("demo:set"), id("demo:machine")));
        try t.expectEqual(R.ok, api.animator_param_set(.{ .bits = n.has.figure }, .from("speed"), 1));
        try t.expectEqual(R.ok, api.render3d_instance_follow(self, .{ .bits = n.has.skinned }, .{ .bits = n.has.figure }));
        const pose: d3.Pose3D = .{ .position = .{ .x = 0, .y = 0.5, .z = -6 }, .rotation = .{ .x = 0, .y = 0, .z = 0, .w = 1 } };
        try t.expectEqual(R.ok, api.physics3d_body_create_ex(self, &.{ .kind = 1, .shape = .{ .kind = 2, .radius = 0, .half_height = 0, .half_extents = .{ .x = 0.5, .y = 0.5, .z = 0.5 } }, .pose = pose, .push = 0.5, .user = 41 }, @ptrCast(&n.has.body)));
        try t.expectEqual(R.ok, api.physics3d_character_create_ex(self, &.{ .config = .{ .radius = 0.3, .height = 1.8, .max_slope = 0.7, .step_height = 0.2, .snap_distance = 0.1, .max_move = 1, .layer = 2, .mask = 1 } }, .{ .x = 2, .y = 0, .z = 0 }, 42, @ptrCast(&n.has.character)));
        try t.expectEqual(R.ok, api.frame_callback_register(self, &.{ .ctx = n, .run = &onFrame }));
        return n;
    }

    pub fn deinit(n: *Neighbour) void {
        gpa.destroy(n);
    }

    fn onFrame(ctx: ?*anyopaque, _: ?*const abi.Frame) callconv(.c) void {
        const n: *Neighbour = @ptrCast(@alignCast(ctx.?));
        const screen: abi.words_types.Screen = .{ .bits = n.has.screen };
        // Every mod here has a "gauge". This one's stays at 0, wherever the others' go.
        var gauge: f32 = 1;
        const fine = api.ui_animate(.{ .bits = id("gauge").hash }, 0, 0, 1, 0, &gauge) == .ok and gauge == 0 and
            api.ui_screen_begin(screen) == .ok and
            api.ui_screen_text(screen, .from("title"), abi.words_types.every_item, .from("A")) == .ok and
            api.ui_screen_run(screen) == .ok;
        if (fine) n.drew += 1;
    }

    /// Its own part of a tick, as its system would do it.
    pub fn tick(n: *Neighbour) !void {
        const scope = n.w.host.enterCaller(n.self);
        defer scope.restore();
        const crowd: abi.nav_types.Crowd = .{ .bits = n.has.crowd };
        if (n.has.crowd == 0) {
            try t.expectEqual(R.ok, api.nav_crowd_create(n.self, .{ .bits = n.has.nav_mesh }, &.{ .max_agents = 4, .max_searches_per_step = 4, .max_nodes = 1024, .blocked_ticks = 60, .horizon = 1.5 }, @ptrCast(&n.has.crowd)));
            const walker: abi.nav_types.AgentDesc = .{ .radius = 0.3, .height = 1.8, .speed = 1.4, .acceleration = 8, .arrival_radius = 0.25, .replan_ticks = 15, .target_extent = .{ .x = 0.5, .y = 2, .z = 0.5 } };
            try t.expectEqual(R.ok, api.nav_crowd_add(.{ .bits = n.has.crowd }, &walker, .{ .x = 1, .y = 0, .z = 3 }, @ptrCast(&n.has.agent)));
            try t.expectEqual(R.ok, api.nav_crowd_set_target(.{ .bits = n.has.crowd }, .{ .bits = n.has.agent }, .{ .x = 9, .y = 0, .z = 3 }));
            return;
        }
        try t.expectEqual(R.ok, api.nav_crowd_step(crowd, 1.0 / 60.0));
        var moved: abi.body_types.CharacterMove = .{};
        try t.expectEqual(R.ok, api.physics3d_character_move_ex(.{ .bits = n.has.character }, .{ .x = 0.01, .y = -0.05, .z = 0 }, &moved));
    }

    /// Everything of this mod's that a simulation can see, as one number.
    pub fn hash(n: *Neighbour) !u64 {
        const w = n.w;
        var h = std.hash.Wyhash.init(0);
        const entity = (abi.Entity{ .bits = n.has.figure }).unwrap(scene.Entity);
        feed(&h, std.mem.bytesToValue(scene.animation.Animator, w.world.getComponent(entity, w.world.animation.?.animator).?));
        h.update(std.mem.asBytes(&w.particles.stateHash((abi.effects_types.Emitter{ .bits = n.has.emitter }).unwrap(render.ParticleEmitterHandle)).?));
        const body = w.collision.body((d3.Body3D{ .bits = n.has.body }).unwrap(physics.BodyHandle)).?;
        h.update(std.mem.asBytes(&body.pose.position));
        h.update(std.mem.asBytes(&body.scale));
        h.update(std.mem.asBytes(&body.push));
        var feet: d3.Vec3 = undefined;
        try t.expectEqual(R.ok, api.physics3d_character_feet(.{ .bits = n.has.character }, &feet));
        h.update(std.mem.asBytes(&feet));
        if (n.has.crowd != 0) {
            const scope = w.host.enterCaller(n.self);
            defer scope.restore();
            var wish: abi.nav_types.Wish = .{};
            try t.expectEqual(R.ok, api.nav_crowd_wish(.{ .bits = n.has.crowd }, .{ .bits = n.has.agent }, &wish));
            h.update(std.mem.asBytes(&wish.position));
            h.update(std.mem.asBytes(&wish.velocity));
        }
        return h.final();
    }

    /// Its things that are only for the screen and the ear are its own still, and still work.
    pub fn expectWhole(n: *Neighbour) !void {
        const w = n.w;
        const owner: ?u64 = n.self.bits;
        try t.expectEqual(owner, w.set.instanceOwner((d3.Instance{ .bits = n.has.instance }).unwrap(render.InstanceHandle)));
        try t.expectEqual(owner, w.set.instanceOwner((d3.Instance{ .bits = n.has.skinned }).unwrap(render.InstanceHandle)));
        try t.expectEqual(@as(f32, 10), w.set.lightValue((d3.Light{ .bits = n.has.light }).unwrap(render.InstanceLightHandle)).?.intensity);
        const scope = w.host.enterCaller(n.self);
        defer scope.restore();
        var state: u32 = 9;
        try t.expectEqual(R.ok, api.runtime_mesh_state(.{ .bits = n.has.mesh }, &state));
        try t.expectEqual(abi.geometry_types.ready, state);
        try t.expectEqual(R.ok, api.runtime_material_state(.{ .bits = n.has.material }, &state));
        try t.expectEqual(abi.geometry_types.ready, state);
        var status: abi.work_types.JobStatus = .{};
        try t.expectEqual(R.ok, api.job_poll(.{ .bits = n.has.job }, &status));
        try t.expectEqual(abi.work_types.succeeded, status.state);
        try t.expectEqualSlices(u8, &.{ 7, 7, 7, 7 }, @as([*]const u8, @ptrCast(status.output.?))[0..4]);
        var voice: abi.audio_types.VoiceState = .{};
        try t.expectEqual(R.ok, api.audio_voice_state(.{ .bits = n.has.voice }, &voice));
        try t.expectEqual(@as(u8, 1), voice.started);
    }
};

const frames = 12;

/// The neighbour on its own until it has a crowd too, which waits a tick for its mesh.
pub fn settle(w: *Whole, n: *Neighbour) !void {
    for (0..2) |_| {
        try w.frame();
        try n.tick();
    }
}

/// The neighbour's simulation, tick by tick, with nobody else there.
fn alone() !struct { [frames]u64, usize, usize } {
    const w = try Whole.init(.{ .of = &policyFor });
    defer w.deinit();
    const n = try Neighbour.init(w);
    defer n.deinit();
    try settle(w, n);
    var seen: [frames]u64 = undefined;
    for (&seen) |*tick| {
        try w.frame();
        try n.tick();
        tick.* = try n.hash();
    }
    try n.expectWhole();
    try t.expectEqual(@as(u32, frames + 2), n.drew);
    return .{ seen, w.ui_commands, w.drawn_2d };
}

fn attacked(who: []const u8, granted: bool) !void {
    const expected, const ui_commands, const drawn_2d = try alone();
    const w = try Whole.init(.{ .of = &policyFor });
    defer w.deinit();
    const n = try Neighbour.init(w);
    defer n.deinit();
    try settle(w, n);

    try w.stage(options.hostile_v10_mod_path, "hostile_v10_mod");
    var loader = abi.NativeLoaderOf(whole.Host).init(gpa, &w.host);
    defer loader.deinit();
    // The real image, given what it is to attack before its init runs.
    const path = try platform.os.joinPath(gpa, &.{ w.stack.out, "native", try libraryName(&name_buffer) });
    defer gpa.free(path);
    var image = try platform.os.Library.open(gpa, path);
    defer image.close();
    const report = image.symbol(*Report, "hostile_report").?;
    const mode = image.symbol(*u32, "hostile_frame_mode").?;
    report.* = std.mem.zeroes(Report);
    mode.* = 1;
    image.symbol(*Foreign, "hostile_foreign").?.* = n.has;
    image.symbol(*u32, "hostile_granted").?.* = @intFromBool(granted);
    image.symbol(*u32, "hostile_refuses_init").?.* = 0;
    try t.expect(try w.load(&loader, who, "hostile_v10_mod"));
    const bad = loader.loaded.items[0].self;
    try expectUnbeaten(report);

    const attack = image.symbol(*const fn (u32) callconv(.c) void, "hostile_attack").?;
    const as_bad = struct {
        fn run(host: *whole.Host, self: abi.Mod, f: *const fn (u32) callconv(.c) void, which: u32) void {
            const scope = host.enterCaller(self);
            defer scope.restore();
            f(which);
        }
    }.run;
    for (expected, 0..) |tick, i| {
        // From the seventh frame it closes nothing it opens. Three of those, and no more turns.
        if (i == 6) mode.* = 2;
        try w.frame();
        try n.tick();
        try expectUnbeaten(report);
        try t.expectEqual(tick, try n.hash());
        if (i == 1) as_bad(&w.host, bad, attack, 1);
        if (i == 3) as_bad(&w.host, bad, attack, 2);
        try expectUnbeaten(report);
    }
    as_bad(&w.host, bad, attack, 3);
    try expectUnbeaten(report);
    try t.expectEqual(@as(u32, 14), report.jobs_answered);
    try t.expectEqual(@as(u32, frames), report.steps);
    try t.expectEqual(@as(u32, 9), report.frames);
    try t.expectEqual(@as(u32, frames + 2), n.drew);
    // The neighbour's panel is what is left on the screen, as it is alone.
    try t.expectEqual(ui_commands, w.ui_commands);
    try t.expectEqual(drawn_2d, w.drawn_2d);
    try n.expectWhole();
    inline for (@typeInfo(abi.Limits).@"struct".fields) |field| {
        const resource = @field(abi.Resource, field.name);
        try t.expect(w.host.used(bad, resource) <= policyFor(null, id(who)).limit(resource));
    }
    inline for (.{ .camera, .look, .music, .mix }) |grant| try t.expectEqual(granted, w.host.hasHold(bad, grant));

    // It has no shutdown, so what it holds and what it runs end by the loader, and all it made
    // when the host lets it go, as `unbind` does for every mod.
    loader.shutdown();
    inline for (.{ .camera, .pointer, .look, .music, .mix }) |grant| try t.expect(!w.host.hasHold(bad, grant));
    try t.expectEqual(@as(u64, 0), w.host.used(bad, .jobs));
    w.host.refuseMod(bad);
    // A stopped voice fades out rather than click, which takes the mixer a buffer or two.
    for (0..3) |_| try w.frame();
    try expectNothingLeft(w, bad);
    try t.expectEqual(@as(?whole.Camera, null), w.host.heldCamera());
    for (0..3) |_| {
        try w.frame();
        try n.tick();
    }
    try t.expectEqual(frames, report.steps);
    try n.expectWhole();
    {
        const scope = w.host.enterCaller(n.self);
        defer scope.restore();
        for (1..6) |grant| try t.expectEqual(R.ok, api.mod_hold_acquire(n.self, @intCast(grant)));
    }
    try w.frame();
}

pub fn expectNothingLeft(w: *Whole, gone: abi.Mod) !void {
    inline for (@typeInfo(abi.Limits).@"struct".fields) |field| {
        const left = w.host.used(gone, @field(abi.Resource, field.name));
        if (left != 0) {
            std.debug.print("{d} {s} of a mod that has gone are left\n", .{ left, field.name });
            return error.LeftBehind;
        }
    }
}

fn expectUnbeaten(report: *const Report) !void {
    if (report.failed_line == 0) return;
    std.debug.print("hostile_v10_mod.c:{d} was answered {d}, after {d} calls\n", .{ report.failed_line, report.failed_code, report.calls });
    return error.AttackAnsweredWrongly;
}

var name_buffer: [64]u8 = undefined;
fn libraryName(buffer: []u8) ![]const u8 {
    const name = try abi.libraryFileNameAlloc(gpa, "hostile_v10_mod");
    defer gpa.free(name);
    @memcpy(buffer[0..name.len], name);
    return buffer[0..name.len];
}

test "abi_hostile: one that refuses its own init leaves nothing either" {
    const w = try Whole.init(.{ .of = &policyFor });
    defer w.deinit();
    const n = try Neighbour.init(w);
    defer n.deinit();
    try settle(w, n);
    try w.stage(options.hostile_v10_mod_path, "hostile_v10_mod");
    var loader = abi.NativeLoaderOf(whole.Host).init(gpa, &w.host);
    defer loader.deinit();
    const path = try platform.os.joinPath(gpa, &.{ w.stack.out, "native", try libraryName(&name_buffer) });
    defer gpa.free(path);
    var image = try platform.os.Library.open(gpa, path);
    defer image.close();
    const report = image.symbol(*Report, "hostile_report").?;
    report.* = std.mem.zeroes(Report);
    image.symbol(*Foreign, "hostile_foreign").?.* = n.has;
    image.symbol(*u32, "hostile_granted").?.* = 1;
    image.symbol(*u32, "hostile_refuses_init").?.* = 1;
    try t.expect(!try w.load(&loader, "bad:granted", "hostile_v10_mod"));
    try expectUnbeaten(report);
    for (0..4) |_| {
        try w.frame();
        try n.tick();
    }
    // Neither its system nor its frame callback ran, and it holds nothing.
    try t.expectEqual([2]u32{ 0, 0 }, .{ report.steps, report.frames });
    try expectNothingLeft(w, loader.loaded.items[0].self);
    try t.expectEqual(@as(?whole.Camera, null), w.host.heldCamera());
    try n.expectWhole();
}

test "abi_hostile: a mod with no grants breaks nothing and leaves nothing" {
    try attacked("bad:bare", false);
}

test "abi_hostile: nor does one that was granted everything" {
    try attacked("bad:granted", true);
}

test {
    _ = whole;
    _ = @import("abi_hostile_sweep.zig");
}
