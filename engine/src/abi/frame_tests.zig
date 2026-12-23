//! What a frame callback may do, what it may not, and what is put right after it
//! (`docs/design/public-api-v10.md` §14.2), with the camera and pointer holds. The same from C,
//! through a real renderer, is `engine/tests/abi_frame.zig`'s.

const std = @import("std");
const core = @import("core");
const ui = @import("ui");

const api = @import("api.zig");
const frame_types = @import("frame_types.zig");
const host_mod = @import("host.zig");
const policy = @import("policy.zig");
const public3d = @import("public3d_types.zig");
const test_engine = @import("test_engine.zig");
const types = @import("types.zig");
const work_types = @import("work_types.zig");

const testing = std.testing;
const expect = testing.expect;
const expectEqual = testing.expectEqual;
const Mod = types.Mod;
const Result = types.Result;
const Host = host_mod.HostOf(test_engine.TestEngine);
const v10 = api.TableOf(Host).v10;

const style: ui.Style = .{
    .font = .{ .cell = .init(8, 8) },
    .line_height = 14,
    .padding = .init(4, 4),
    .spacing = 2,
    .text = .white,
    .text_dim = .white,
    .surface = .black,
    .control = .white,
    .control_hot = .white,
    .control_active = .white,
    .accent = .white,
};

const Fixture = struct {
    engine: test_engine.TestEngine,
    context: ui.Context,
    host: Host,
    a: Mod = .none,
    b: Mod = .none,

    fn init() !*Fixture {
        const f = try testing.allocator.create(Fixture);
        f.* = .{ .engine = try .init(testing.allocator), .context = .init(testing.allocator, style), .host = .{} };
        f.engine.settle();
        f.host = .{ .engine = &f.engine, .ui_context = &f.context, .calls_frames = true, .policy = .{ .of = &both } };
        f.host.bind();
        f.a = try f.host.issueMod(.fromString("a:mod"), "a:mod");
        f.b = try f.host.issueMod(.fromString("b:mod"), "b:mod");
        return f;
    }

    fn both(_: ?*anyopaque, _: core.ContentId) policy.Policy {
        return .{ .grants = .initMany(&.{ .camera, .pointer }) };
    }

    fn deinit(f: *Fixture) void {
        f.host.unbind();
        f.context.deinit();
        f.engine.deinit();
        testing.allocator.destroy(f);
    }

    fn register(f: *Fixture, who: Mod, ctx: ?*anyopaque, run: frame_types.FrameFn) Result {
        const scope = f.host.enterCaller(who);
        defer scope.restore();
        return v10.frame_callback_register(who, &.{ .ctx = ctx, .run = run });
    }

    /// One frame, as a host has one: its UI open around the callbacks.
    fn frame(f: *Fixture, input: ui.Input) void {
        f.context.begin(input, .init(0, 0, 640, 360));
        f.host.frame(.{ .extent = .{ .x = 640, .y = 360 }, .delta = 0.016, .alpha = 0.5, .index = 7 });
        f.context.end();
    }
};

const Str = types.Str;
const area: @import("ui_types.zig").Rect = .{ .w = 100, .h = 100 };

test "callbacks run in load order, each in its own profiler scope, and see the frame" {
    const f = try Fixture.init();
    defer f.deinit();
    const Order = struct {
        var seen: [4]u8 = @splat(0);
        var n: usize = 0;
        fn note(ctx: ?*anyopaque, frame: ?*const frame_types.Frame) callconv(.c) void {
            const given = frame.?.*;
            const right = given.size == 32 and given.extent.x == 640 and given.delta == 0.016 and given.alpha == 0.5 and given.index == 7;
            seen[n] = if (right) @as(*const u8, @ptrCast(ctx.?)).* else '!';
            n += 1;
        }
    };
    Order.n = 0;
    // Registered backwards: load order decides, not who asked first.
    try expectEqual(Result.ok, f.register(f.b, @constCast("b"), Order.note));
    try expectEqual(Result.ok, f.register(f.a, @constCast("a"), Order.note));
    f.frame(.{});
    try testing.expectEqualStrings("ab", Order.seen[0..Order.n]);
    const names = f.engine.scope_names.items;
    try testing.expectEqualStrings("mod.frame:a:mod", names[names.len - 2]);
    try testing.expectEqualStrings("mod.frame:b:mod", names[names.len - 1]);
    try expectEqual(@as(u32, 0), f.engine.open_scopes);

    // Unregistered, and refused: neither is called again.
    {
        const scope = f.host.enterCaller(f.a);
        defer scope.restore();
        try expectEqual(Result.ok, v10.frame_callback_unregister(f.a));
        try expectEqual(Result.not_found, v10.frame_callback_unregister(f.a));
    }
    f.host.refuseMod(f.b);
    f.frame(.{});
    try expectEqual(@as(usize, 2), Order.n);
}

test "registering says when nobody would call, and refuses what it cannot run" {
    const f = try Fixture.init();
    defer f.deinit();
    const Nothing = struct {
        fn run(_: ?*anyopaque, _: ?*const frame_types.Frame) callconv(.c) void {}
    };
    try expectEqual(Result.refused, v10.frame_callback_register(f.a, &.{ .run = Nothing.run }));
    try expectEqual(Result.invalid_argument, v10.frame_callback_register(.none, &.{ .run = Nothing.run }));
    const scope = f.host.enterCaller(f.a);
    defer scope.restore();
    try expectEqual(Result.invalid_argument, v10.frame_callback_register(f.a, &.{}));
    try expectEqual(Result.invalid_argument, v10.frame_callback_register(f.a, &.{ .size = 8, .run = Nothing.run }));
    try expectEqual(Result.refused, v10.frame_callback_register(f.b, &.{ .run = Nothing.run }));
    f.host.calls_frames = false;
    try expectEqual(Result.unavailable, v10.frame_callback_register(f.a, &.{ .run = Nothing.run }));
}

/// Every call that changes the simulation, all refused in a frame callback.
const changes = [_][]const u8{
    "world_register_component",  "world_register_saved_component", "world_component_converters",
    "world_register_system",     "world_create_entity",            "world_destroy_entity",
    "world_add_component",       "world_remove_component",         "world_spawn",
    "world_spawn_scene",         "world_component_bytes",          "world_component_set_bool",
    "world_component_set_i64",   "world_component_set_u64",        "world_component_set_f64",
    "world_component_set_id",    "world_transform_set",            "world_parent_set",
    "physics_create_body",       "physics_destroy_body",           "physics_move_body",
    "physics3d_body_create",     "physics3d_body_destroy",         "physics3d_body_set_pose",
    "physics3d_body_set_filter", "physics3d_character_create",     "physics3d_character_destroy",
    "physics3d_character_move",  "physics3d_character_set_feet",   "mod_storage_register",
    "particles_create",          "particles_destroy",              "particles_set_transform",
    "particles_play",            "particles_stop",                 "particles_clear",
    "physics3d_body_create_ex",  "physics3d_body_set_scale",       "physics3d_body_set_push",
    "physics3d_body_move",       "physics3d_character_create_ex",  "physics3d_character_move_ex",
    "nav_crowd_create",          "nav_crowd_destroy",              "nav_crowd_set_mesh",
    "nav_crowd_add",             "nav_crowd_remove",               "nav_crowd_set_target",
    "nav_crowd_clear_target",    "nav_crowd_set_speed",            "nav_crowd_set_area_cost",
    "nav_crowd_step",            "nav_crowd_place",                "animator_add",
    "animator_play",             "animator_set_speed",             "animator_seek",
    "animator_param_set",
    // Not the simulation's: the UI's own frame, which the host has open.
           "ui_begin",                       "ui_end",
    "ui_theme_push",             "ui_theme_pop",                   "ui_style_set",
};

/// The calls on those same subsystems that only read. **A new `world_` or `physics` call in
/// neither list fails this file to compile,** as does a new `particles_`, `nav_` or `animator_` one, so nobody can add one without deciding.
const reads = [_][]const u8{
    "world_find_component_type",  "world_component_type_next",    "world_component_type_schema",
    "world_component_type_name",  "world_component_type_size",    "world_component_type_alignment",
    "world_component_type_count", "world_component_type_savable", "world_component_type_field_offset",
    "world_contains",             "world_entity_count",           "world_next_entity",
    "world_has_component",        "world_query_begin",            "world_query_next",
    "world_read_component",       "world_component_get_bool",     "world_component_get_i64",
    "world_component_get_u64",    "world_component_get_f64",      "world_component_get_id",
    "world_transform_get",        "world_parent_get",             "world_world_transform",
    "physics_query_point",        "physics_query_aabb",           "physics_query_ray",
    "physics_body_contacts",      "physics3d_raycast",            "physics3d_shape_cast",
    "physics3d_overlap",          "physics3d_body_get",           "physics3d_character_feet",
    "physics3d_character_body",   "particles_count",              "physics3d_body_get_ex",
    "physics3d_raycast_ex",       "physics3d_shape_cast_ex",      "physics3d_shape_sweep",
    "physics3d_contacts",         "physics3d_world_up",           "physics3d_report",
    "nav_mesh_state",             "nav_locate",                   "nav_path",
    "nav_crowd_wish",             "nav_crowd_report",             "animator_state",
    "animator_param_get",         "animator_events",              "animator_root_motion",
    // Refused there only for a mesh with a tick, which `nav_tests.zig` asks of them.
    "nav_mesh_build",             "nav_mesh_destroy",
};

fn named(comptime list: []const []const u8, comptime name: []const u8) bool {
    for (list) |n| if (std.mem.eql(u8, n, name)) return true;
    return false;
}

test "a frame callback cannot change the world, and every call that could is in one list" {
    const Try = struct {
        var wrong: u32 = 0;
        var made: u32 = 0;
        fn run(_: ?*anyopaque, _: ?*const frame_types.Frame) callconv(.c) void {
            @setEvalBranchQuota(2_000_000);
            inline for (@typeInfo(api.Api_v10).@"struct".fields) |field| {
                const is_change = comptime named(&changes, field.name);
                if (comptime (std.mem.startsWith(u8, field.name, "world_") or std.mem.startsWith(u8, field.name, "physics") or std.mem.startsWith(u8, field.name, "particles_") or std.mem.startsWith(u8, field.name, "nav_") or std.mem.startsWith(u8, field.name, "animator_")) and
                    !is_change and !named(&reads, field.name))
                    @compileError(field.name ++ " is neither a change nor a read: decide which");
                if (is_change) {
                    const Args = std.meta.ArgsTuple(@typeInfo(field.type).pointer.child);
                    made += 1;
                    if (@call(.auto, @field(v10, field.name), std.mem.zeroes(Args)) != .refused) {
                        std.debug.print("{s} was not refused in a frame\n", .{field.name});
                        wrong += 1;
                    }
                }
            }
        }
    };
    const f = try Fixture.init();
    defer f.deinit();
    try expectEqual(Result.ok, f.register(f.a, null, Try.run));
    f.frame(.{});
    try expectEqual(@as(u32, changes.len), Try.made);
    try expectEqual(@as(u32, 0), Try.wrong);
    // Out of the frame they answer for themselves again.
    try expectEqual(Result.unavailable, v10.world_destroy_entity(.none));
}

test "what a callback leaves open is closed, and the third frame running turns it off" {
    const f = try Fixture.init();
    defer f.deinit();
    const Messy = struct {
        calls: u32 = 0,
        leave: enum { nothing, all, scope } = .all,
        wrong: u32 = 0,

        fn run(ctx: ?*anyopaque, _: ?*const frame_types.Frame) callconv(.c) void {
            const self: *@This() = @ptrCast(@alignCast(ctx.?));
            self.calls += 1;
            // Its package's seed is not its own to pop, nor is anything the host opened.
            if (v10.ui_pop_id() != .refused or v10.ui_end_panel() != .refused or
                v10.ui_end_disabled() != .refused or v10.scope_end() != .refused) self.wrong += 1;
            switch (self.leave) {
                .nothing => {},
                .scope => _ = v10.scope_begin(.from("left")),
                .all => {
                    const opened = [_]Result{
                        v10.ui_push_id(.{ .bits = 9 }),
                        v10.ui_begin_panel(.{ .bits = 1 }, &area),
                        v10.ui_begin_scroll(.{ .bits = 2 }, &area, 50),
                        v10.ui_begin_disabled(),
                        v10.ui_begin_row(.{ .bits = 3 }, 10),
                        v10.scope_begin(.from("left")),
                    };
                    for (opened) |r| if (r != .ok) {
                        self.wrong += 1;
                    };
                },
            }
        }
    };
    var messy: Messy = .{};
    var tidy: Messy = .{ .leave = .nothing };
    try expectEqual(Result.ok, f.register(f.a, &messy, Messy.run));
    try expectEqual(Result.ok, f.register(f.b, &tidy, Messy.run));

    const Check = struct {
        /// The host's own panel and scope stay open across the callbacks, and close as its own.
        fn frame(fx: *Fixture) !void {
            fx.context.begin(.{}, .init(0, 0, 640, 360));
            try ui.beginPanel(&fx.context, fx.context.childId("host"), .init(0, 0, 200, 200));
            try expectEqual(Result.ok, v10.scope_begin(.from("host")));
            const regions = fx.context.regions.depth();
            const clips = fx.context.list.clipDepth();
            fx.host.frame(.{});
            try expectEqual(regions, fx.context.regions.depth());
            try expectEqual(clips, fx.context.list.clipDepth());
            try expectEqual(@as(u32, 0), fx.context.disabled_depth);
            try expectEqual(@as(u32, 1), fx.engine.open_scopes);
            try expectEqual(Result.ok, v10.scope_end());
            try expectEqual(@as(u32, 0), fx.host.scope_depth + fx.host.ui_state.depth + fx.host.ui_state.container_depth);
            try ui.endPanel(&fx.context);
            fx.context.end();
        }
    };
    // Two in a row, a tidy one, then three: only a run of three counts.
    for ([_]@TypeOf(messy.leave){ .all, .scope, .nothing, .all, .scope }) |leave| {
        messy.leave = leave;
        try Check.frame(f);
    }
    try expectEqual(@as(u32, 5), messy.calls);
    messy.leave = .all;
    try Check.frame(f);
    try Check.frame(f);
    try expectEqual(@as(u32, 6), messy.calls);
    try expectEqual(@as(u32, 7), tidy.calls);
    try expectEqual(@as(u32, 0), messy.wrong + tidy.wrong);
    try expectEqual(Result.refused, f.register(f.a, &messy, Messy.run));
}

test "two mods that both name a button ok have two buttons" {
    const f = try Fixture.init();
    defer f.deinit();
    const Button = struct {
        at: @import("ui_types.zig").Rect,
        clicks: u32 = 0,
        fn run(ctx: ?*anyopaque, _: ?*const frame_types.Frame) callconv(.c) void {
            const self: *@This() = @ptrCast(@alignCast(ctx.?));
            var clicked: types.Bool = 0;
            _ = v10.ui_begin_panel(.{ .bits = 5 }, &self.at);
            if (v10.ui_button(.{ .bits = 6 }, .from("ok"), &clicked) == .ok) self.clicks += clicked;
            _ = v10.ui_end_panel();
        }
    };
    var a: Button = .{ .at = .{ .x = 0, .y = 0, .w = 100, .h = 60 } };
    var b: Button = .{ .at = .{ .x = 200, .y = 0, .w = 100, .h = 60 } };
    try expectEqual(Result.ok, f.register(f.a, &a, Button.run));
    try expectEqual(Result.ok, f.register(f.b, &b, Button.run));

    // Pressed and released over b's. With one identity between them, a's would take the press.
    const over: core.math.Vec2 = .init(212, 12);
    f.frame(.{ .pointer = over });
    f.frame(.{ .pointer = over });
    f.frame(.at(over, .pressed));
    f.frame(.at(over, .released));
    f.frame(.{ .pointer = over });
    try expectEqual(@as(u32, 0), a.clicks);
    try expectEqual(@as(u32, 1), b.clicks);
}

test "a job started in a frame has no table, and a presentation result can be read there" {
    const f = try Fixture.init();
    defer f.deinit();
    f.host.tasks = core.tasks.immediate;
    f.host.tasks_allocator = testing.allocator;
    const Worker = struct {
        who: Mod,
        state: u32 = 9,
        fn job(_: ?*const anyopaque, _: u64, _: ?*anyopaque, _: u64) callconv(.c) i32 {
            return if (v10.world_destroy_entity(.none) == .unavailable) 0 else @intFromEnum(Result.internal);
        }
        fn run(ctx: ?*anyopaque, _: ?*const frame_types.Frame) callconv(.c) void {
            const self: *@This() = @ptrCast(@alignCast(ctx.?));
            var handle: work_types.Job = .none;
            var status: work_types.JobStatus = .{};
            _ = v10.job_start(self.who, &.{ .run = job }, &handle);
            if (v10.job_poll(handle, &status) == .ok) self.state = status.state;
            _ = v10.job_release(handle);
        }
    };
    var worker: Worker = .{ .who = f.a };
    try expectEqual(Result.ok, f.register(f.a, &worker, Worker.run));
    f.frame(.{});
    try expectEqual(work_types.succeeded, worker.state);
}

test "the pointer is the holder's to capture, and comes back however the hold ends" {
    const f = try Fixture.init();
    defer f.deinit();
    const As = struct {
        fn set(fx: *Fixture, who: Mod, on: types.Bool) Result {
            const scope = fx.host.enterCaller(who);
            defer scope.restore();
            return v10.pointer_capture_set(who, on);
        }
    };
    try expectEqual(Result.refused, As.set(f, f.a, 1));
    try expect(f.host.acquireHold(f.a, .pointer));
    try expectEqual(Result.refused, As.set(f, f.b, 1));
    try expectEqual(Result.ok, As.set(f, f.a, 1));
    try expect(f.engine.pointer_captured);
    try expectEqual(Result.ok, As.set(f, f.a, 0));
    try expect(!f.engine.pointer_captured);

    try expectEqual(Result.ok, As.set(f, f.a, 1));
    f.host.endHold(.pointer);
    try expect(!f.engine.pointer_captured);
    // A capture the game made itself is not a mod's to end.
    f.engine.pointer_captured = true;
    try expect(f.host.acquireHold(f.b, .pointer));
    f.host.endHold(.pointer);
    try expect(f.engine.pointer_captured);

    try expect(f.host.acquireHold(f.a, .pointer));
    f.engine.has_pointer = false;
    try expectEqual(Result.unsupported, As.set(f, f.a, 1));
    f.engine.has_pointer = true;
    try expectEqual(Result.ok, As.set(f, f.a, 1));
    f.host.refuseMod(f.a);
    try expect(!f.engine.pointer_captured);
}
