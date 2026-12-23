//! Binding 3 against a **fake table**: what a row may say, what the reader refuses, and that every
//! entry of `FoundryApi_v10` is accounted for (`docs/design/lua-3d.md` §3).
//!
//! The rows this build publishes are proved against the real table in
//! `engine/tests/script_described.zig`. The rows here are the test's own, chosen for the shapes
//! they reach.

const std = @import("std");
const script = @import("root.zig");
const calls = @import("calls.zig");

const c = script.c;
const testing = std.testing;

const prepare: u32 = 1 << c.FOUNDRY_SCRIPT_PHASE_PREPARE;
const update: u32 = 1 << c.FOUNDRY_SCRIPT_PHASE_UPDATE;

/// Shapes no published row has yet: a struct in, nested and by value, sized and not; a handle in
/// and out; two answers.
const test_rows = [_]calls.Row{
    .{ .entry = "render3d_camera_set", .when = update, .params = &.{ .self, .{ .in = .auto } } },
    .{ .entry = "audio_listener_set", .when = update, .params = &.{ .self, .{ .in = .auto } } },
    .{ .entry = "world_transform_set", .when = update, .params = &.{ .{ .in = .auto }, .{ .in = .auto } } },
    .{ .entry = "world_transform_get", .params = &.{ .{ .in = .auto }, .{ .out = .auto } } },
    .{ .entry = "world_destroy_entity", .when = update, .params = &.{.{ .in = .auto }} },
    .{ .entry = "content_generation", .params = &.{.{ .out = .auto }} },
    .{ .entry = "record_field_count", .params = &.{ .{ .in = .auto }, .{ .out = .auto } } },
    .{ .entry = "content_find", .params = &.{ .{ .in = .auto }, .{ .out = .auto } } },
    .{ .entry = "audio_output_count", .when = update, .params = &.{ .self, .{ .out = .auto }, .{ .out = .auto } } },
    .{ .entry = "ui_separator", .params = &.{} },
    .{ .entry = "host_info", .params = &.{.{ .out = .auto }} },
    .{ .entry = "input_keyboard", .params = &.{.{ .out = .auto }} },
    .{ .entry = "input_gamepad", .params = &.{ .{ .in = .auto }, .{ .out = .auto } } },
    .{ .entry = "mod_hold_acquire", .when = update, .params = &.{ .self, .{ .in = .{ .one_of = calls.grants } } } },
    .{ .entry = "input_key_label", .params = &.{ .{ .in = .{ .one_of = calls.keys } }, .{ .out = .auto } } },
};
const test_table: []const c.ScriptCall = &struct {
    const built = calls.build(&test_rows);
}.built;

const own_identity: u64 = 0x5000_0001;

const Fake = struct {
    var v2: c.FoundryApi_v2 = undefined;
    var v9: c.FoundryApi_v9 = undefined;
    var v10: c.FoundryApi_v10 = undefined;
    var answer: c.FoundryResult = c.FOUNDRY_OK;
    var made: u32 = 0;
    var self_bits: u64 = 0;
    var camera: c.FoundryCamera3D = undefined;
    var listener: c.FoundryListener = undefined;
    var transform: c.FoundryTransform = undefined;
    var info_size: u32 = 0;
    var grant: u32 = 0;

    fn reset() void {
        v2 = std.mem.zeroes(c.FoundryApi_v2);
        v2.version = 2;
        v2.size = @sizeOf(c.FoundryApi_v2);
        v2.world_next_entity = &nextEntity;
        v2.id_from_string = &idFromString;
        v9 = std.mem.zeroes(c.FoundryApi_v9);
        v9.version = 9;
        v9.size = @sizeOf(c.FoundryApi_v9);
        v10 = std.mem.zeroes(c.FoundryApi_v10);
        v10.version = 10;
        v10.size = @sizeOf(c.FoundryApi_v10);
        v10.render3d_camera_set = &cameraSet;
        v10.audio_listener_set = &listenerSet;
        v10.world_transform_set = &transformSet;
        v10.world_transform_get = &transformGet;
        v10.world_destroy_entity = &destroy;
        v10.content_generation = &generation;
        v10.record_field_count = &fieldCount;
        v10.content_find = &find;
        v10.audio_output_count = &outputs;
        v10.ui_separator = &separator;
        v10.host_info = &hostInfo;
        v10.input_keyboard = &keyboard;
        v10.input_gamepad = &gamepad;
        v10.mod_hold_acquire = &hold;
        answer = c.FOUNDRY_OK;
        made = 0;
        self_bits = 0;
        info_size = 0;
        grant = 0;
    }

    fn getApi(version: u32) callconv(.c) ?*const anyopaque {
        return switch (version) {
            2 => &v2,
            9 => &v9,
            10 => &v10,
            else => null,
        };
    }

    fn upTo9(version: u32) callconv(.c) ?*const anyopaque {
        return if (version == 10) null else getApi(version);
    }

    fn idFromString(text: c.FoundryStr, out: [*c]c.FoundryContentId) callconv(.c) c.FoundryResult {
        if (std.mem.indexOfScalar(u8, text.ptr[0..text.len], ':') == null) return c.FOUNDRY_ERR_INVALID_ARGUMENT;
        out.*.hash = 77;
        return c.FOUNDRY_OK;
    }

    fn nextEntity(_: [*c]c.FoundryCursor, out: [*c]c.FoundryEntity) callconv(.c) c.FoundryResult {
        out.*.bits = 5;
        return c.FOUNDRY_OK;
    }

    fn cameraSet(self: c.FoundryMod, value: [*c]const c.FoundryCamera3D) callconv(.c) c.FoundryResult {
        made += 1;
        self_bits = self.bits;
        camera = value.*;
        return answer;
    }

    fn listenerSet(_: c.FoundryMod, value: [*c]const c.FoundryListener) callconv(.c) c.FoundryResult {
        made += 1;
        listener = value.*;
        return answer;
    }

    fn transformSet(_: c.FoundryEntity, value: [*c]const c.FoundryTransform) callconv(.c) c.FoundryResult {
        made += 1;
        transform = value.*;
        return answer;
    }

    fn transformGet(_: c.FoundryEntity, out: [*c]c.FoundryTransform) callconv(.c) c.FoundryResult {
        out.* = transform;
        return answer;
    }

    fn destroy(_: c.FoundryEntity) callconv(.c) c.FoundryResult {
        made += 1;
        return answer;
    }

    fn generation(out: [*c]u64) callconv(.c) c.FoundryResult {
        out.* = std.math.maxInt(u64);
        return answer;
    }

    fn fieldCount(_: c.FoundryRecord, out: [*c]u32) callconv(.c) c.FoundryResult {
        out.* = 4;
        return answer;
    }

    fn find(id: c.FoundryContentId, out: [*c]c.FoundryRecord) callconv(.c) c.FoundryResult {
        out.*.bits = id.hash;
        return answer;
    }

    fn outputs(_: c.FoundryMod, count: [*c]u32, chosen: [*c]u32) callconv(.c) c.FoundryResult {
        count.* = 3;
        chosen.* = 1;
        return answer;
    }

    fn separator() callconv(.c) c.FoundryResult {
        made += 1;
        return answer;
    }

    fn hostInfo(out: [*c]c.FoundryHostInfo) callconv(.c) c.FoundryResult {
        info_size = out.*.size;
        out.*.application.hash = 77;
        out.*.foundry_minor = 48;
        out.*.os = c.FOUNDRY_OS_LINUX;
        out.*.renderer = 900;
        out.*.has_window = 1;
        return answer;
    }

    fn keyboard(out: [*c]c.FoundryKeyboardState) callconv(.c) c.FoundryResult {
        // One key in each half of the set, so a word's index is proved as well as a bit's.
        const low: usize = c.FOUNDRY_KEY_A;
        const high: usize = c.FOUNDRY_KEY_MENU;
        const state: *c.FoundryKeyboardState = out;
        state.held[low / 64] |= @as(u64, 1) << @intCast(low % 64);
        state.held[high / 64] |= @as(u64, 1) << @intCast(high % 64);
        out.*.modifiers = c.FOUNDRY_MODIFIER_CTRL | c.FOUNDRY_MODIFIER_NUM_LOCK;
        out.*.focused = 1;
        return answer;
    }

    fn gamepad(slot: u32, out: [*c]c.FoundryGamepadState) callconv(.c) c.FoundryResult {
        made += 1;
        out.*.connected = @intFromBool(slot == 1);
        out.*.kind = c.FOUNDRY_PAD_KIND_PLAYSTATION;
        out.*.buttons_held = 1 << c.FOUNDRY_PAD_SOUTH | 1 << c.FOUNDRY_PAD_TOUCHPAD_PRESS;
        const state: *c.FoundryGamepadState = out;
        state.axes[c.FOUNDRY_PAD_AXIS_RIGHT_Y] = 0.5;
        state.face = .{ c.FOUNDRY_PAD_LABEL_CROSS, c.FOUNDRY_PAD_LABEL_CIRCLE, c.FOUNDRY_PAD_LABEL_SQUARE, c.FOUNDRY_PAD_LABEL_TRIANGLE };
        return answer;
    }

    fn hold(self: c.FoundryMod, which: c.FoundryGrant) callconv(.c) c.FoundryResult {
        made += 1;
        self_bits = self.bits;
        grant = which;
        return answer;
    }
};

const Bound = struct {
    runtime: script.Runtime = .{},
    ledger: script.Ledger = std.mem.zeroes(script.Ledger),
    made: script.Made = std.mem.zeroes(script.Made),

    fn init(self: *Bound, config: script.Config) !void {
        Fake.reset();
        var full = config;
        full.get_api = &Fake.getApi;
        full.self = own_identity;
        full.ledger = &self.ledger;
        full.made = &self.made;
        full.binding = 3;
        full.calls = test_table;
        try self.runtime.init(testing.allocator, full);
    }

    fn deinit(self: *Bound) void {
        self.runtime.deinit();
    }

    fn ok(self: *Bound, source: []const u8) !void {
        const got = self.runtime.run(source, .update) catch |err| {
            std.debug.print("{s}\n", .{self.runtime.diagnostic()});
            return err;
        };
        try testing.expectEqual(@as(i64, 1), got);
    }

    /// Refused in `category`, saying `text`, with no call made.
    fn refused(self: *Bound, source: []const u8, phase: script.Phase, category: script.Category, text: []const u8) !void {
        const before = Fake.made;
        try testing.expectError(error.RuntimeFailed, self.runtime.run(source, phase));
        testing.expect(std.mem.indexOf(u8, self.runtime.diagnostic(), text) != null) catch |err| {
            std.debug.print("wanted '{s}' in '{s}'\n", .{ text, self.runtime.diagnostic() });
            return err;
        };
        try testing.expectEqual(category, self.runtime.category());
        try testing.expectEqual(before, Fake.made);
    }
};

test "every entry of the table has a row or a reason, in the numbers the design gives" {
    comptime var total: usize = 0;
    inline for (@typeInfo(c.FoundryApi_v10).@"struct".fields) |field| {
        if (@typeInfo(field.type) == .optional) total += 1;
    }
    try testing.expectEqual(@as(usize, 445), total);
    var coming: usize = 0;
    for (calls.coming) |group| coming += group.entries.len;
    var withheld: usize = 0;
    for (calls.withheld) |group| withheld += group.entries.len;
    try testing.expectEqual(@as(usize, 47), calls.earlier.len);
    try testing.expectEqual(@as(usize, 268), calls.table.len + calls.written.len + coming);
    try testing.expectEqual(@as(usize, 11), calls.superseded.len);
    try testing.expectEqual(@as(usize, 22), calls.trusted.len);
    try testing.expectEqual(@as(usize, 97), withheld);

    // The check `calls.zig` compiles by sees a gap: without one list, its first entry is missing.
    comptime {
        @setEvalBranchQuota(4_000_000);
        std.debug.assert(calls.account(true) == null);
        std.debug.assert(calls.account(false) != null);
    }
}

test "a row that does not fit its entry says why, and is what refuses to build" {
    const Case = struct { row: calls.Row, why: []const u8 };
    const cases = [_]Case{
        .{ .row = .{ .entry = "mod_grantd", .params = &.{} }, .why = "no such entry" },
        .{ .row = .{ .entry = "version", .params = &.{} }, .why = "not a function" },
        .{ .row = .{ .entry = "host_info", .params = &.{} }, .why = "another number of parameters" },
        .{ .row = .{ .entry = "host_info", .when = 0, .params = &.{.{ .out = .auto }} }, .why = "when it may be called" },
        .{ .row = .{ .entry = "host_info", .params = &.{.{ .in = .auto }} }, .why = "writes through" },
        .{ .row = .{ .entry = "host_info", .params = &.{.self} }, .why = "not a FoundryMod" },
        .{ .row = .{ .entry = "mod_granted", .params = &.{ .{ .in = .auto }, .{ .in = .auto }, .{ .out = .flag } } }, .why = "never comes from Lua" },
        .{ .row = .{ .entry = "mod_granted", .params = &.{ .self, .{ .in = .auto }, .{ .out = .auto } } }, .why = "a bare u8 or i32" },
        .{ .row = .{ .entry = "mod_granted", .params = &.{ .self, .{ .in = .flag }, .{ .out = .flag } } }, .why = "a flag is a FoundryBool" },
        .{ .row = .{ .entry = "mod_granted", .params = &.{ .self, .{ .out = .auto }, .{ .out = .flag } } }, .why = "not a pointer" },
        .{ .row = .{ .entry = "render3d_camera_set", .params = &.{ .self, .{ .out = .auto } } }, .why = "only reads" },
        .{ .row = .{ .entry = "ui_label", .params = &.{.widget} }, .why = "not a FoundryUiId" },
        .{ .row = .{ .entry = "ui_push_id", .params = &.{.widget} }, .why = "no text follows" },
        .{ .row = .{ .entry = "world_query_begin", .params = &.{ .{ .items = .{ .limit = 8 } }, .{ .in = .auto }, .{ .begins = .query } } }, .why = "no count follows" },
        .{ .row = .{ .entry = "render3d_model_lights_create", .params = &.{ .self, .{ .in = .auto }, .{ .list = .{ .limit = 8 } }, .capacity, .{ .out = .auto } } }, .why = "nothing says how many" },
        .{ .row = .{ .entry = "render3d_light_destroy", .params = &.{.{ .in = .auto }} }, .why = "does not say what it ends" },
        .{ .row = .{ .entry = "render3d_light_destroy", .ends = .{ .param = 1, .kind = c.SCRIPT_MADE_INSTANCE }, .params = &.{.{ .in = .auto }} }, .why = "as another kind" },
        .{ .row = .{ .entry = "render3d_light_destroy", .ends = .{ .param = 2, .kind = c.SCRIPT_MADE_LIGHT }, .params = &.{.{ .in = .auto }} }, .why = "Lua does not give" },
        .{ .row = .{ .entry = "render3d_light_set_ex", .owned = 1, .params = &.{ .{ .in = .auto }, .{ .in = .auto } } }, .why = "not an entity" },
        .{ .row = .{ .entry = "input_gamepad_slots", .params = &.{.{ .out = .maybe }} }, .why = "may be nil" },
        // A struct field nobody has said the meaning of.
        .{ .row = .{ .entry = "ui_text_ex", .params = &.{ .{ .in = .auto }, .{ .in = .auto } } }, .why = "FoundryUiTextOptions.alignment" },
        // Shapes that have no kind yet: a cursor, bytes, and a handle nobody has named.
        .{ .row = .{ .entry = "locale_next", .params = &.{ .{ .out = .auto }, .{ .out = .auto } } }, .why = "row kind of its own" },
        .{ .row = .{ .entry = "net_state_publish", .params = &.{ .{ .in = .auto }, .{ .in = .auto }, .{ .in = .auto }, .{ .in = .auto } } }, .why = "does not name that handle" },
    };
    inline for (cases) |case| {
        const why = comptime blk: {
            @setEvalBranchQuota(1_000_000);
            break :blk calls.misfit(case.row) orelse "it fits";
        };
        testing.expect(std.mem.indexOf(u8, why, case.why) != null) catch |err| {
            std.debug.print("{s}: wanted '{s}' in '{s}'\n", .{ case.row.entry, case.why, why });
            return err;
        };
    }
    inline for (test_rows) |row| comptime {
        @setEvalBranchQuota(1_000_000);
        std.debug.assert(calls.misfit(row) == null);
    };
}

test "binding 3 needs version 10, and 1 and 2 do not see its calls" {
    Fake.reset();
    var ledger = std.mem.zeroes(script.Ledger);
    var made = std.mem.zeroes(script.Made);
    var old: script.Runtime = .{};
    try testing.expectError(error.UnsupportedApi, old.init(testing.allocator, .{
        .get_api = &Fake.upTo9,
        .self = own_identity,
        .ledger = &ledger,
        .made = &made,
        .binding = 3,
    }));
    Fake.v10.size -= 8;
    try testing.expectError(error.UnsupportedApi, old.init(testing.allocator, .{
        .get_api = &Fake.getApi,
        .self = own_identity,
        .ledger = &ledger,
        .made = &made,
        .binding = 3,
    }));
    try testing.expectError(error.InvalidArgument, old.init(testing.allocator, .{
        .get_api = &Fake.getApi,
        .self = own_identity,
        .ledger = &ledger,
        .made = &made,
        .binding = 4,
    }));
    for ([_]u32{ 1, 2 }) |binding| {
        var runtime: script.Runtime = .{};
        try runtime.init(testing.allocator, .{ .get_api = &Fake.upTo9, .self = own_identity, .ledger = &ledger, .made = &made, .binding = binding });
        defer runtime.deinit();
        try testing.expectEqual(@as(i64, 1), try runtime.execute("return (foundry.host_info == nil and foundry.world_spawn ~= nil) and 1 or 0"));
    }
}

test "binding 3 publishes exactly its rows, beside what binding 2 has" {
    Fake.reset();
    var ledger = std.mem.zeroes(script.Ledger);
    var made = std.mem.zeroes(script.Made);
    var names: [2]std.ArrayList(u8) = .{ .empty, .empty };
    defer for (&names) |*list| list.deinit(testing.allocator);
    var counts: [2]i64 = undefined;
    for ([_]u32{ 2, 3 }, &counts) |binding, *count| {
        var runtime: script.Runtime = .{};
        try runtime.init(testing.allocator, .{ .get_api = &Fake.getApi, .self = own_identity, .ledger = &ledger, .made = &made, .binding = binding });
        defer runtime.deinit();
        count.* = try runtime.execute("local n = 0 for _ in pairs(foundry) do n = n + 1 end return n");
        if (binding == 3) for (calls.table) |call| {
            var source: [128]u8 = undefined;
            const name = std.mem.span(call.name);
            const text = try std.fmt.bufPrint(&source, "return type({s}) == \"function\" and 1 or 0", .{name});
            try testing.expectEqual(@as(i64, 1), try runtime.execute(text));
        };
        if (binding == 3) inline for (calls.written) |name| {
            try testing.expectEqual(@as(i64, 1), try runtime.execute("return type(foundry." ++ name ++ ") == \"function\" and 1 or 0"));
        };
    }
    // And `send` and `import`, which are no entries of the table.
    try testing.expectEqual(counts[0] + @as(i64, @intCast(calls.table.len + calls.written.len)) + 2, counts[1]);
}

test "a struct is a table with the header's names, both ways" {
    var bound: Bound = .{};
    try bound.init(.{});
    defer bound.deinit();
    try bound.ok(
        \\local done = foundry.render3d_camera_set({
        \\  position = { x = 1, y = 2.5, z = -3 }, rotation = { x = 0, y = 0, z = 0, w = 1 },
        \\  fov_y = 1.25, near = 0.1, far = 100, width = 1280, height = 720,
        \\})
        \\return done == true and 1 or 0
    );
    try testing.expectEqual(own_identity, Fake.self_bits);
    try testing.expectEqual(@as(f32, 2.5), Fake.camera.position.y);
    try testing.expectEqual(@as(f32, -3), Fake.camera.position.z);
    try testing.expectEqual(@as(f32, 1), Fake.camera.rotation.w);
    try testing.expectEqual(@as(f32, 100), Fake.camera.far);
    try testing.expectEqual(@as(u32, 720), Fake.camera.height);

    // A struct that carries its size: it is filled in, and a field left out is zero, as in C.
    try bound.ok("foundry.audio_listener_set({ position = { x = 4, y = 5, z = 6 } }) return 1");
    try testing.expectEqual(@as(u32, @sizeOf(c.FoundryListener)), Fake.listener.size);
    try testing.expectEqual(@as(f32, 5), Fake.listener.position.y);
    try testing.expectEqual(@as(f32, 0), Fake.listener.up.y);

    // Out and in again, through a handle; and an answer with nothing to say is `true`.
    try bound.ok(
        \\local e = foundry.world_next_entity()
        \\local t = { translation = { x = 1, y = 2, z = 3 }, rotation = { x = 0, y = 1, z = 0, w = 0 },
        \\            scale = { x = 2, y = 2, z = 2 } }
        \\assert(foundry.world_transform_set(e, t) == true)
        \\local back = foundry.world_transform_get(e)
        \\assert(back.translation.z == 3 and back.rotation.y == 1 and back.scale.x == 2)
        \\return foundry.world_transform_set(e, back) and 1 or 0
    );
    try testing.expectEqual(@as(f32, 3), Fake.transform.translation.z);
}

test "answers come back as names, flags, sets and several values" {
    var bound: Bound = .{};
    try bound.init(.{});
    defer bound.deinit();
    try bound.ok(
        \\local info = foundry.host_info()
        \\assert(info.os == "linux" and info.renderer == "unknown" and info.has_window == true)
        \\assert(info.foundry_minor == 48 and info.foundry_major == 0)
        \\assert(info.application == foundry.id_from_string("t:game"))
        \\assert(info.size == nil and info.reserved == nil)
        \\return 1
    );
    try testing.expectEqual(@as(u32, @sizeOf(c.FoundryHostInfo)), Fake.info_size);
    try bound.ok(
        \\local keys = foundry.input_keyboard()
        \\local n = 0
        \\for name, down in pairs(keys.held) do assert(down == true) n = n + 1 end
        \\assert(n == 2 and keys.held.a and keys.held.menu and not keys.held.b)
        \\assert(keys.modifiers.ctrl and keys.modifiers.num_lock and not keys.modifiers.shift)
        \\return keys.focused and 1 or 0
    );
    try bound.ok(
        \\local pad = foundry.input_gamepad(1)
        \\assert(pad.connected and pad.kind == "playstation")
        \\assert(pad.buttons_held.south and pad.buttons_held.touchpad_press and not pad.buttons_held.east)
        \\assert(pad.axes.right_y == 0.5 and pad.axes.left_x == 0)
        \\assert(pad.face[1] == "cross" and pad.face[4] == "triangle" and pad.face[5] == nil)
        \\return foundry.input_gamepad(0).connected and 0 or 1
    );
    try bound.ok("local n, chosen = foundry.audio_output_count() return (n == 3 and chosen == 1) and 1 or 0");
    try bound.ok("return foundry.ui_separator() == true and 1 or 0");
    // Past Lua's integers, as binding 1 has it.
    try bound.ok("return tostring(foundry.content_generation()) == \"18446744073709551615\" and 1 or 0");
    try bound.ok("return foundry.mod_hold_acquire(\"music\") == true and 1 or 0");
    try testing.expectEqual(@as(u32, 4), Fake.grant);
}

test "what is misused raises, names the argument, and makes no call" {
    var bound: Bound = .{};
    try bound.init(.{});
    defer bound.deinit();
    const Case = struct { []const u8, []const u8 };
    const cases = [_]Case{
        .{ "foundry.input_gamepad()", "argument 1 must be an integer" },
        .{ "foundry.input_gamepad(1, 2)", "takes 1 argument, not 2" },
        .{ "foundry.input_gamepad('1')", "argument 1 must be an integer" },
        .{ "foundry.input_gamepad(1.5)", "argument 1 must be an integer" },
        .{ "foundry.input_gamepad(-1)", "argument 1 is out of range" },
        .{ "foundry.input_gamepad(4294967296)", "argument 1 is out of range" },
        .{ "foundry.input_gamepad(foundry.content_generation())", "argument 1 is out of range" },
        .{ "foundry.mod_hold_acquire(4)", "argument 1 must be a name" },
        .{ "foundry.mod_hold_acquire('Music')", "it takes camera, pointer, look, music, mix" },
        .{ "foundry.input_key_label('hyper')", "is not a name this call knows" },
        .{ "foundry.world_destroy_entity(5)", "argument 1 must be an entity" },
        .{ "foundry.world_destroy_entity(foundry.id_from_string('t:a'))", "argument 1 must be an entity" },
        .{ "foundry.content_find(7)", "argument 1 must be a content id" },
        .{ "foundry.content_find(foundry.world_next_entity())", "argument 1 must be a content id" },
        .{ "foundry.audio_listener_set(1)", "argument 1 must be a table" },
        .{ "foundry.audio_listener_set({ postion = 1 })", "argument 1 has no field 'postion'" },
        .{ "foundry.audio_listener_set({ size = 40 })", "argument 1 has no field 'size'" },
        .{ "foundry.audio_listener_set({ 1 })", "a key that is not a name" },
        .{ "foundry.audio_listener_set({ up = { x = 1, y = 2 } })", "argument 1.up.z is missing" },
        .{ "foundry.audio_listener_set({ up = { x = 1, y = 2, z = 'up' } })", "argument 1.up.z must be a number" },
        .{ "foundry.audio_listener_set({ up = { x = 1, y = 2, z = 1/0 } })", "argument 1.up.z is not finite" },
        .{ "foundry.audio_listener_set({ up = { x = 1, y = 2, z = 1e39 } })", "argument 1.up.z is too large" },
    };
    for (cases) |case| {
        var source: [160]u8 = undefined;
        try bound.refused(try std.fmt.bufPrint(&source, "{s} return 1", .{case[0]}), .update, .invalid_argument, case[1]);
    }
    // The wrong time, and a value that outlived its invocation.
    try bound.refused("foundry.mod_hold_acquire('music') return 1", .prepare, .contract, "only in update");
    try bound.ok("kept = foundry.content_find('t:a') assert(foundry.record_field_count(kept) == 4) return 1");
    try bound.refused("foundry.record_field_count(kept) return 1", .update, .stale_handle, "argument 1");
}

test "circumstance answers nil and a name; a mistake the engine finds raises" {
    var bound: Bound = .{};
    try bound.init(.{});
    defer bound.deinit();
    const Case = struct { c.FoundryResult, []const u8 };
    for ([_]Case{
        .{ c.FOUNDRY_END, "end" },
        .{ c.FOUNDRY_ERR_NOT_FOUND, "not_found" },
        .{ c.FOUNDRY_ERR_UNAVAILABLE, "unavailable" },
        .{ c.FOUNDRY_ERR_UNSUPPORTED, "unsupported" },
        .{ c.FOUNDRY_ERR_LIMIT, "limit" },
        .{ c.FOUNDRY_ERR_REFUSED, "refused" },
    }) |case| {
        Fake.answer = case[0];
        var source: [160]u8 = undefined;
        try bound.ok(try std.fmt.bufPrint(&source, "local a, b = foundry.mod_hold_acquire('look') return (a == nil and b == \"{s}\") and 1 or 0", .{case[1]}));
        try bound.ok(try std.fmt.bufPrint(&source, "local a, b = foundry.host_info() return (a == nil and b == \"{s}\") and 1 or 0", .{case[1]}));
    }
    Fake.answer = c.FOUNDRY_ERR_INVALID_HANDLE;
    try testing.expectError(error.RuntimeFailed, bound.runtime.run("foundry.mod_hold_acquire('look') return 1", .update));
    try testing.expectEqual(script.Category.stale_handle, bound.runtime.category());
    Fake.answer = c.FOUNDRY_ERR_INVALID_ARGUMENT;
    try testing.expectError(error.RuntimeFailed, bound.runtime.run("foundry.mod_hold_acquire('look') return 1", .update));
    try testing.expectEqual(script.Category.invalid_argument, bound.runtime.category());
    // An entry the table leaves out is unavailable, and never a call through nothing.
    Fake.answer = c.FOUNDRY_OK;
    try bound.ok("local a, b = foundry.input_key_label('a') return (a == nil and b == \"unavailable\") and 1 or 0");
}

test "described calls spend the invocation's budget, and only when they are made" {
    var bound: Bound = .{};
    try bound.init(.{ .abi_call_limit = 3 });
    defer bound.deinit();
    try bound.ok("for i = 1, 3 do foundry.input_gamepad(1) end return 1");
    Fake.made = 0;
    try testing.expectError(error.NativeWorkLimit, bound.runtime.run("for i = 1, 4 do foundry.input_gamepad(1) end return 1", .update));
    try testing.expectEqual(@as(u32, 3), Fake.made);
}

test "memory refused at any point inside a described call is contained" {
    var bound: Bound = .{};
    try bound.init(.{});
    defer bound.deinit();
    const source =
        \\local pad = foundry.input_gamepad(1)
        \\foundry.audio_listener_set({ position = { x = 1, y = 2, z = 3 } })
        \\return (pad.axes.right_y == 0.5 and foundry.host_info().os == "linux") and 1 or 0
    ;
    var refusals: usize = 0;
    var after: usize = 0;
    while (after < 512) : (after += 1) {
        bound.runtime.failAfterAllocations(after);
        const got = bound.runtime.run(source, .update);
        bound.runtime.clearAllocationFailure();
        if (got) |value| {
            try testing.expectEqual(@as(i64, 1), value);
            break;
        } else |err| {
            try testing.expectEqual(error.MemoryLimit, err);
            refusals += 1;
        }
    }
    try testing.expect(refusals > 8 and after < 512);
    try bound.ok(source);
}

test "names come from the header, whole and in its numbers" {
    const Case = struct { *const c.ScriptNames, []const u8, u64 };
    for ([_]Case{
        .{ calls.grants, "camera", 1 },
        .{ calls.grants, "language", 11 },
        .{ calls.keys, "a", c.FOUNDRY_KEY_A },
        .{ calls.keys, "menu", 105 },
        .{ calls.modifiers, "num_lock", 5 },
        .{ calls.pad_buttons, "touchpad_press", 20 },
    }) |case| {
        for (case[0].items[0..case[0].count]) |name| {
            if (!std.mem.eql(u8, std.mem.span(name.text), case[1])) continue;
            try testing.expectEqual(case[2], name.value);
            break;
        } else return error.TestUnexpectedResult;
    }
    try testing.expectEqual(@as(u32, 11), calls.grants.count);
    try testing.expectEqual(@as(u32, 21), calls.pad_buttons.count);
    try testing.expectEqual(@as(u32, 6), calls.modifiers.count);
}
