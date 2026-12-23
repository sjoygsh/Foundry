//! Every `FoundryApi_v10` call v10 added, with arguments drawn at random, in M25's shape
//! (`public-api-v10.md` §14.2, M48 Step 12): three seeds, 10,000 calls each, on `whole_host.zig`'s
//! host with an honest neighbour beside it.
//!
//! The calls are made where a mod makes them: a third in its system, a third in its frame callback
//! and a third outside both. Handles are its own, its neighbour's, stale or invented; numbers are
//! ordinary, at an edge, or not numbers. A pointer is null or points at more than any count that is
//! not refused could reach, because no table can check one.

const std = @import("std");
const abi = @import("abi");
const core = @import("core");
const d3 = abi.public3d;

const hostile = @import("abi_hostile.zig");
const models = @import("model_content.zig");
const whole = @import("whole_host.zig");

const t = std.testing;
const api = whole.api;
const R = abi.Result;
const Rng = core.rng.Pcg32;

const fields = @typeInfo(abi.Api_v10).@"struct".fields[@typeInfo(abi.Api_v9).@"struct".fields.len..];
/// How many of an array there really are.
const room = 4096;
const calls = 10_000;
const batch = 37;

/// Which of `Foreign`'s a handle of this type is.
fn kindOf(comptime T: type) ?[]const u8 {
    return switch (T) {
        d3.Instance => "instance",
        d3.Light => "light",
        d3.Body3D => "body",
        d3.Character => "character",
        abi.effects_types.Emitter => "emitter",
        abi.geometry_types.Mesh => "mesh",
        abi.geometry_types.Texture => "texture",
        abi.geometry_types.Material => "material",
        abi.work_types.Job => "job",
        abi.work_types.AssetRequest => "request",
        abi.nav_types.Mesh => "nav_mesh",
        abi.nav_types.Crowd => "crowd",
        abi.nav_types.Agent => "agent",
        abi.Voice => "voice",
        abi.words_types.Screen => "screen",
        else => null,
    };
}

/// What answers a mod only while it has a hold, and what gets it one or gives it back.
fn needsHold(comptime call: []const u8) bool {
    for ([_][]const u8{
        "mod_hold_",          "render3d_camera_set", "pointer_capture_set", "frame_environment_set", "frame_tone_set", "audio_listener_set",
        "audio_bus_set_gain", "audio_effect_set",    "music_",
    }) |start| if (std.mem.startsWith(u8, call, start)) return true;
    return false;
}

fn ends(comptime call: []const u8) bool {
    for ([_][]const u8{ "_destroy", "_release", "_close", "_remove" }) |ending| if (std.mem.endsWith(u8, call, ending)) return true;
    return false;
}

/// Content a call of this name can use. The rest of the package is what it cannot.
fn fitting(comptime call: []const u8) []const []const u8 {
    for (contents) |row| if (std.mem.startsWith(u8, call, row[0])) return row[1];
    return &whole.ids;
}

fn fittingWords(comptime call: []const u8) []const []const u8 {
    for (sayings) |row| if (std.mem.startsWith(u8, call, row[0])) return row[1];
    return &whole.words;
}

/// By the start of a call's name; the first that matches. An empty one is no ID at all.
const Row = struct { []const u8, []const []const u8 };
const contents = [_]Row{
    .{ "nav_mesh_build", &.{"demo:nav.yard"} },
    .{ "nav_crowd_set_area_cost", &.{"demo:a.mud"} },
    .{ "animator_add", &.{ "demo:set", "demo:machine", "" } },
    .{ "render3d_instance_create_ex", &.{ "demo:hero", "demo:models.pair", "demo:models.lamp" } },
    .{ "render3d_instance", &.{ "demo:materials.crate", "" } },
    .{ "runtime_material", &.{ "foundry:shading.lit", "" } },
    .{ "particles", &.{"demo:fx.sparks"} },
    .{ "frame_environment", &.{ "demo:environments.dusk", "" } },
    .{ "frame_tone", &.{ "demo:tones.auto", "" } },
    .{ "physics3d", &.{ "", "demo:c.yard" } },
    .{ "audio_bus", &.{ "demo:bus.world", "demo:bus.music" } },
    .{ "audio_effect", &.{ "demo:bus.world", "demo:fx.open" } },
    .{ "audio", &.{ "demo:sound.hum", "demo:sound.sting" } },
    .{ "music_stinger", &.{"demo:music.caught"} },
    .{ "music", &.{ "demo:music.calm", "demo:music.chase" } },
    .{ "render_", &.{"demo:fonts.body"} },
    .{ "string_format", &.{"demo:words"} },
    .{ "ui_screen_open", &.{"demo:layouts.panel"} },
    .{ "input_context", &.{ "demo:context.menu", "demo:context.play" } },
    .{ "input_binding", &.{ "demo:action.jump", "demo:action.use" } },
    .{ "asset", &.{ "demo:textures.crate", "demo:sound.hum" } },
};
const sayings = [_]Row{
    .{ "animator_param", &.{"speed"} },
    .{ "animator_play", &.{ "walk", "idle" } },
    .{ "render3d_instance_aim", &.{ "look", "head" } },
    .{ "string_format", &.{ "more", "lamps", "n" } },
    .{ "locale_choose", &.{ "en", "ka" } },
    .{ "ui_screen", &.{ "title", "more", "bright", "loud", "hue", "who", "done", "rows", "row" } },
    .{ "input_binding", &.{ "key.w", "key.space", "pad.south" } },
};

const points = [_]d3.Vec3{ v3(0, 0, 0), v3(1, 0, 0), v3(0, 1, 0), v3(0, 0, 1) };
const order = [_]u32{ 0, 1, 2 };
const texels: [16]u8 = @splat(99);

/// A value of this type that a call would take, or null for one that needs no help.
fn sound(comptime T: type) ?T {
    const nav = abi.nav_types;
    const upright: d3.Quat = .{ .x = 0, .y = 0, .z = 0, .w = 1 };
    const ball: d3.Shape3D = .{ .kind = 0, .radius = 0.5, .half_height = 0, .half_extents = v3(0, 0, 0) };
    const there: d3.Pose3D = .{ .position = v3(50, 0, 0), .rotation = upright };
    return switch (T) {
        d3.Quat => upright,
        d3.Vec3 => v3(1, 1, 1),
        d3.Mat4 => .{ .elements = .{ 1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1, 0, 0, 0, -4, 1 } },
        d3.Pose3D => there,
        d3.Shape3D => ball,
        d3.Filter3D => .{ .mask = std.math.maxInt(u32), .reserved = 0, .ignore = .none },
        d3.Camera3D => .{ .position = v3(0, 1, 3), .rotation = upright, .fov_y = 1, .near = 0.1, .far = 50, .width = 0, .height = 0 },
        abi.geometry_types.MeshDesc => .{ .positions = &points, .indices = &order, .vertex_count = 4, .index_count = 3 },
        abi.geometry_types.TextureDesc => .{ .width = 2, .height = 2, .pixels = &texels, .pixel_bytes = 16 },
        abi.geometry_types.MaterialDesc => .{},
        abi.geometry_types.MaterialRef => .{ .content = models.id("demo:materials.spark") },
        abi.geometry_types.TextureRef => .{},
        abi.effects_types.LightDesc => .{ .kind = 1, .color = v3(1, 1, 1), .intensity = 10, .range = 4 },
        abi.body_types.BodyDesc => .{ .kind = 1, .shape = ball, .pose = there },
        abi.body_types.CharacterConfig => .{ .config = .{ .radius = 0.3, .height = 1.8, .max_slope = 0.7, .step_height = 0.2, .snap_distance = 0.1, .max_move = 1, .layer = 2, .mask = 1 } },
        nav.Box => .{ .half_extents = v3(0.5, 0.5, 0.5), .pose = .{ .position = v3(6, 0, 3), .rotation = upright } },
        nav.CrowdDesc => .{ .max_agents = 4, .max_searches_per_step = 4, .max_nodes = 1024, .blocked_ticks = 60, .horizon = 1.5 },
        nav.AgentDesc => .{ .radius = 0.3, .height = 1.8, .speed = 1.4, .acceleration = 8, .arrival_radius = 0.25, .replan_ticks = 15, .target_extent = v3(0.5, 2, 0.5) },
        nav.PathDesc => .{ .from = v3(1, 0, 3), .to = v3(9, 0, 3), .extent = v3(1, 1, 1) },
        abi.animation_types.Play => .{ .clip = .from("walk"), .speed = 1 },
        abi.animation_types.Ground => .{ .point = v3(0, 0, 0), .normal = v3(0, 1, 0), .hit = 1 },
        abi.audio_types.PlayDesc => .{ .sound = models.id("demo:sound.hum"), .spatial = 1, .looping = 1, .attenuation = models.id("demo:att.near") },
        abi.audio_types.FadeDesc => .{ .frames = 100, .to = 0.5 },
        abi.audio_types.Listener => .{ .position = v3(0, 0, 0), .forward = v3(0, 0, -1), .up = v3(0, 1, 0) },
        abi.words_types.TextStyle => .{ .font = models.id("demo:fonts.body"), .pixel_size = 16 },
        abi.words_types.StringArg => .{ .name = .from("n"), .kind = 0, .integer = 2 },
        abi.words_types.UiText => .{},
        abi.RenderTextOptions => .{ .position = .{ .x = 5, .y = 5 }, .scale = 1, .tint = .{ .r = 1, .g = 1, .b = 1, .a = 1 }, .layer = 0, .blend = 0, .letter_spacing = 0, .line_spacing = 0 },
        abi.UiRect => .{ .x = 10, .y = 10, .w = 100, .h = 100 },
        abi.UiVec2 => .{ .x = 100, .y = 100 },
        abi.input.Binding => .{ .source = .from("key.w"), .axis = 0, .scale = 1, .threshold = 0.5, .deadzone = 0.15, .overridden = 0 },
        abi.work_types.JobDesc => .{ .run = &Sweep.quietly, .output_size = 8, .after_ticks = 2 },
        abi.frame_types.FrameCallbackDesc => .{ .run = &Sweep.stayQuiet },
        else => null,
    };
}

fn v3(x: f32, y: f32, z: f32) d3.Vec3 {
    return .{ .x = x, .y = y, .z = z };
}

/// The last few of each kind it was given, so that a call often has a live one to work on.
fn Kept(comptime T: type) type {
    return struct {
        const kind = T;
        var bits: [6]u64 = @splat(0);
        var next: usize = 0;
    };
}

const Sweep = struct {
    w: *whole.Whole,
    n: *hostile.Neighbour,
    self: abi.Mod,
    rng: Rng,
    entities: [3]abi.Entity = undefined,
    made: usize = 0,
    accepted: usize = 0,
    neighbour_holds: bool,
    counts: [fields.len]u32 = @splat(0),
    failure: ?anyerror = null,

    fn chance(s: *Sweep, percent: u32) bool {
        return s.rng.below(100) < percent;
    }

    fn number(s: *Sweep, comptime T: type) T {
        const picks = [_]f64{ 0, 1, 0.5, 0.1, 3, -1, 60, 1.0 / 60.0, 1e30, -1e30, std.math.nan(f64), std.math.inf(f64), -std.math.inf(f64) };
        return if (s.chance(5)) @floatCast(@as(f32, @bitCast(s.rng.next()))) else @floatCast(picks[s.rng.below(if (s.chance(85)) 8 else picks.len)]);
    }

    fn integer(s: *Sweep, comptime T: type) T {
        const small = s.rng.below(5);
        return switch (s.rng.below(12)) {
            0...7 => @intCast(small),
            8, 9 => @intCast(s.rng.below(65)),
            // Past every limit, so that what it counts is refused before it is read.
            10 => std.math.maxInt(T) - @as(T, @intCast(small)),
            else => if (@bitSizeOf(T) >= 32) (1 << 28) + @as(T, @intCast(s.rng.below(1 << 20))) else @bitCast(@as(std.meta.Int(.unsigned, @bitSizeOf(T)), @truncate(s.rng.next()))),
        };
    }

    fn word(s: *Sweep, comptime call: []const u8) abi.Str {
        if (s.chance(4)) return .{ .ptr = null, .len = s.rng.below(3) };
        if (s.chance(4)) return .from("\xFF\xFEnot words");
        const fit = comptime fittingWords(call);
        if (s.chance(80)) return .from(fit[s.rng.below(fit.len)]);
        return .from(whole.words[s.rng.below(whole.words.len)]);
    }

    fn value(s: *Sweep, comptime T: type, comptime call: []const u8) T {
        if (T == abi.Mod) return if (s.chance(92)) s.self else if (s.chance(50)) s.n.self else .{ .bits = s.rng.nextU64() };
        if (T == abi.Str) return s.word(call);
        if (T == abi.Entity) return if (s.chance(90)) s.entities[s.rng.below(s.entities.len)] else .{ .bits = s.rng.nextU64() };
        if (T == core.ContentId) {
            if (s.chance(6)) return .none;
            const fit = comptime fitting(call);
            if (s.chance(80)) {
                const name = fit[s.rng.below(fit.len)];
                return if (name.len == 0) .none else models.id(name);
            }
            return if (s.chance(4)) .{ .hash = s.rng.nextU64() } else models.id(whole.ids[s.rng.below(whole.ids.len)]);
        }
        if (T == abi.Cursor) return .{ .bits = if (s.chance(80)) 0 else s.rng.nextU64() };
        if (T == abi.UiId) return .{ .bits = if (s.chance(95)) 1 + s.rng.below(6) else 0 };
        if (comptime kindOf(T)) |kind| {
            const kept = &Kept(T).bits;
            // What ends a thing is mostly handed one it may not end, or there would be nothing left
            // for the rest to work on.
            if (comptime ends(call)) if (s.chance(85)) return .{ .bits = if (s.chance(50)) s.rng.nextU64() else @field(s.n.has, kind) };
            return switch (s.rng.below(20)) {
                0 => .{ .bits = 0 },
                1 => .{ .bits = s.rng.nextU64() },
                2, 3 => .{ .bits = @field(s.n.has, kind) },
                4...12 => .{ .bits = kept[(Kept(T).next +% kept.len -% 1) % kept.len] },
                else => .{ .bits = kept[s.rng.below(kept.len)] },
            };
        }
        switch (@typeInfo(T)) {
            .float => return s.number(T),
            .int => return s.integer(T),
            .array => |array| {
                var out: T = undefined;
                for (&out) |*each| each.* = s.value(array.child, call);
                return out;
            },
            .@"enum" => return @enumFromInt(0),
            .optional => |optional| return s.pointer(optional.child, "nested", call),
            .@"struct" => |info| {
                var out: T = undefined;
                // One a call would take, with one thing in it wrong as often as not: that is what
                // gets past the first check and into the ones behind it.
                if (comptime sound(T)) |usual| if (s.chance(85)) {
                    out = usual;
                    // A box may be large, and a floor a hundred metres across takes seconds here.
                    if (s.chance(if (T == abi.nav_types.Box) 97 else 60)) return out;
                    const spoiled = s.rng.below(info.fields.len);
                    inline for (info.fields, 0..) |field, i| {
                        if (i == spoiled) @field(out, field.name) = s.value(field.type, call);
                    }
                    return out;
                };
                @memset(std.mem.asBytes(&out), 0);
                inline for (info.fields) |field| {
                    const into = &@field(out, field.name);
                    if (comptime std.mem.eql(u8, field.name, "size")) {
                        into.* = if (s.chance(94)) @sizeOf(T) else s.integer(u32);
                    } else if (comptime std.mem.startsWith(u8, field.name, "reserved")) {
                        if (s.chance(3)) into.* = s.value(field.type, call);
                    } else if (field.defaultValue()) |usual| {
                        into.* = if (s.chance(60)) usual else s.value(field.type, call);
                    } else into.* = s.value(field.type, call);
                }
                return out;
            },
            else => @compileError("the sweep has no value for " ++ @typeName(T)),
        }
    }

    /// Null, or at storage of its own. `key` keeps two arguments of one type apart.
    fn pointer(s: *Sweep, comptime P: type, comptime key: []const u8, comptime call: []const u8) ?P {
        const info = @typeInfo(P).pointer;
        if (s.chance(4)) return null;
        if (@typeInfo(info.child) == .@"fn") return if (info.child == @typeInfo(Job).pointer.child) &quietly else &stayQuiet;
        const Item = if (info.child == anyopaque) u8 else info.child;
        const Store = struct {
            const name = key;
            var one: Item = undefined;
            var many: [room]Item align(16) = undefined;
        };
        if (info.child == anyopaque) return @ptrCast(&Store.many);
        if (info.size == .many) {
            @memset(std.mem.sliceAsBytes(&Store.many), 0);
            for (Store.many[0..8]) |*item| item.* = s.value(Item, call);
            for (Store.many[8..], 0..) |*item, i| item.* = Store.many[i % 8];
            return &Store.many;
        }
        Store.one = s.value(Item, call);
        // What a call both reads and writes: a length or a choice that is in range.
        if (!info.is_const and @typeInfo(Item) == .int) Store.one = @intCast(s.rng.below(3));
        return &Store.one;
    }

    fn argument(s: *Sweep, comptime T: type, comptime key: []const u8, comptime call: []const u8) T {
        if (@typeInfo(T) == .optional) return s.pointer(@typeInfo(T).optional.child, key, call);
        return s.value(T, call);
    }

    /// One batch of calls, from wherever it is called.
    fn run(s: *Sweep) void {
        s.batchOf() catch |err| {
            if (s.failure == null) s.failure = err;
        };
    }

    fn batchOf(s: *Sweep) !void {
        @setEvalBranchQuota(1_000_000);
        // Some of the time it has all it may hold, since what a hold opens is attacked as well.
        if (s.chance(20)) for (1..6) |grant| {
            _ = api.mod_hold_acquire(s.self, @intCast(grant));
        };
        for (0..batch) |_| {
            if (s.made == calls) return;
            // In turn, not by chance: each is called sixty-five times at least.
            const selected = s.made % fields.len;
            s.made += 1;
            inline for (fields, 0..) |field, index| {
                if (selected == index) {
                    const Args = std.meta.ArgsTuple(@typeInfo(field.type).pointer.child);
                    var args: Args = undefined;
                    inline for (@typeInfo(Args).@"struct".fields) |param| {
                        @field(args, param.name) = s.argument(param.type, field.name ++ param.name, field.name);
                    }
                    // Two that a number at random never fits: a rectangle and its bytes, a grant.
                    if (comptime std.mem.eql(u8, field.name, "runtime_texture_write")) if (s.chance(60)) {
                        args[1] = 0;
                        args[2] = 0;
                        args[3] = 1;
                        args[4] = 1;
                        args[6] = 4;
                    };
                    if (comptime std.mem.eql(u8, field.name, "mod_hold_acquire")) args[1] = 1 + s.rng.below(7);
                    const before = written(args);
                    const result = @call(.auto, @field(api, field.name), args);
                    s.counts[index] += 1;
                    switch (result) {
                        .ok => {
                            if (s.neighbour_holds and comptime needsHold(field.name)) {
                                std.debug.print("{s} worked under the neighbour's hold\n", .{field.name});
                                return error.HoldTaken;
                            }
                            s.accepted += 1;
                            keep(args);
                        },
                        .invalid_argument, .invalid_handle, .not_found, .unavailable, .unsupported, .limit, .refused, .already_exists => {
                            const said = comptime saysMore(field.name);
                            if (!(said and (result == .limit or result == .already_exists)) and before != written(args)) {
                                std.debug.print("{s} answered {t} and wrote something\n", .{ field.name, result });
                                return error.RefusalWrote;
                            }
                        },
                        else => {
                            std.debug.print("{s} answered {t}\n", .{ field.name, result });
                            return error.UndocumentedResult;
                        },
                    }
                }
            }
        }
    }

    /// Calls whose header says that a refusal still tells the caller how much there is, or who.
    fn saysMore(comptime name: []const u8) bool {
        for ([_][]const u8{ "string_format", "ui_screen_field_text", "render3d_model_lights_create", "input_binding_set" }) |each| {
            if (std.mem.eql(u8, name, each)) return true;
        }
        return false;
    }

    /// Everything a call could have written through its arguments.
    fn written(args: anytype) u64 {
        var h = std.hash.Wyhash.init(0);
        inline for (@typeInfo(@TypeOf(args)).@"struct".fields) |param| {
            if (@typeInfo(param.type) == .optional) {
                const info = @typeInfo(@typeInfo(param.type).optional.child).pointer;
                if (!info.is_const and @typeInfo(info.child) != .@"fn") {
                    if (@field(args, param.name)) |ptr| {
                        h.update(if (info.size == .many) std.mem.sliceAsBytes(ptr[0..room]) else std.mem.asBytes(ptr));
                    }
                }
            }
        }
        return h.final();
    }

    /// Handles a call gave out come back as arguments.
    fn keep(args: anytype) void {
        inline for (@typeInfo(@TypeOf(args)).@"struct".fields) |param| {
            if (@typeInfo(param.type) == .optional) {
                const info = @typeInfo(@typeInfo(param.type).optional.child).pointer;
                if (!info.is_const and info.size == .one and comptime kindOf(info.child) != null) {
                    if (@field(args, param.name)) |ptr| {
                        const kept = Kept(info.child);
                        kept.bits[kept.next % kept.bits.len] = ptr.bits;
                        kept.next += 1;
                    }
                }
            }
        }
    }

    const Job = @typeInfo(@FieldType(abi.work_types.JobDesc, "run")).optional.child;

    fn quietly(_: ?*const anyopaque, _: u64, _: ?*anyopaque, _: u64) callconv(.c) i32 {
        return 0;
    }

    fn stayQuiet(_: ?*anyopaque, _: ?*const abi.Frame) callconv(.c) void {}

    fn onStep(ctx: ?*anyopaque, _: ?*const abi.Step) callconv(.c) void {
        const s: *Sweep = @ptrCast(@alignCast(ctx.?));
        s.run();
    }

    fn onFrame(ctx: ?*anyopaque, _: ?*const abi.Frame) callconv(.c) void {
        const s: *Sweep = @ptrCast(@alignCast(ctx.?));
        s.run();
    }
};

/// With the five holds free to take, or all of them the neighbour's throughout.
fn sweep(seed: u64, neighbour_holds: bool) !void {
    const w = try whole.Whole.init(.{ .of = &hostile.policyFor });
    defer w.deinit();
    const n = try hostile.Neighbour.init(w);
    defer n.deinit();
    try hostile.settle(w, n);
    const bad = try w.host.issueMod(models.id("bad:granted"), "bad:granted");
    var s: Sweep = .{ .w = w, .n = n, .self = bad, .rng = .init(seed, 48), .neighbour_holds = neighbour_holds };
    if (neighbour_holds) {
        const scope = w.host.enterCaller(n.self);
        defer scope.restore();
        for (1..6) |grant| try t.expectEqual(R.ok, api.mod_hold_acquire(n.self, @intCast(grant)));
    }
    inline for (.{
        d3.Instance,               d3.Light,                    d3.Body3D,                  d3.Character,
        abi.effects_types.Emitter, abi.geometry_types.Mesh,     abi.geometry_types.Texture, abi.geometry_types.Material,
        abi.work_types.Job,        abi.work_types.AssetRequest, abi.nav_types.Mesh,         abi.nav_types.Crowd,
        abi.nav_types.Agent,       abi.Voice,                   abi.words_types.Screen,
    }) |T| Kept(T).bits = @splat(0);
    {
        const scope = w.host.enterCaller(bad);
        defer scope.restore();
        for (&s.entities) |*entity| try t.expectEqual(R.ok, api.world_create_entity(entity));
        // A figure to begin with: one that a machine steers, drawn, and one that nothing does.
        try t.expectEqual(R.ok, api.animator_add(s.entities[0], models.id("demo:set"), models.id("demo:machine")));
        try t.expectEqual(R.ok, api.animator_add(s.entities[1], models.id("demo:set"), .none));
        const here = sound(d3.Mat4).?;
        for (&Kept(d3.Instance).bits, 0..) |*kept, i| {
            if (i % 3 != 0) continue;
            var made: d3.Instance = .none;
            try t.expectEqual(R.ok, api.render3d_instance_create_ex(bad, models.id("demo:hero"), &here, &made));
            try t.expectEqual(R.ok, api.render3d_instance_follow(bad, made, s.entities[i % 2]));
            kept.* = made.bits;
        }
        try t.expectEqual(R.ok, api.world_register_system(bad, &.{ .id = models.id("bad:sweep"), .name = .from("bad:sweep"), .ctx = &s, .update = &Sweep.onStep }));
    }
    while (s.made < calls) {
        // It registers over its own callback, and is turned off for what it leaves open. The sweep
        // goes on all the same.
        w.host.frameCallback(bad).?.* = .{ .run = &Sweep.onFrame, .ctx = &s };
        try w.frame();
        {
            const scope = w.host.enterCaller(bad);
            defer scope.restore();
            s.run();
        }
        if (s.failure) |err| return err;
        try n.tick();
        inline for (@typeInfo(abi.Limits).@"struct".fields) |field| {
            const resource = @field(abi.Resource, field.name);
            try t.expect(w.host.used(bad, resource) <= hostile.policyFor(null, models.id("bad:granted")).limit(resource));
        }
    }
    for (s.counts) |count| try t.expect(count >= calls / fields.len);
    // Enough gets through that the calls behind the checks were reached too.
    try t.expect(s.accepted > calls / 6);
    try n.expectWhole();
    w.host.endHoldsOf(bad);
    w.host.refuseMod(bad);
    for (0..3) |_| {
        try w.frame();
        try n.tick();
    }
    try n.expectWhole();
    try hostile.expectNothingLeft(w, bad);
}

test "abi_hostile: ten thousand calls with arguments at random, seed 0x48" {
    try sweep(0x48, false);
}

test "abi_hostile: ten thousand calls with arguments at random and the neighbour holding everything, seed 0x5eed1234" {
    try sweep(0x5eed1234, true);
}

test "abi_hostile: ten thousand calls with arguments at random, seed 0xdeadbeefcafebabe" {
    try sweep(0xdeadbeefcafebabe, false);
}
