//! Binding 3's two sides against the VM alone (ADR-0111, `docs/design/lua-3d.md` §5): what each side
//! has of its own, what a frame may read and never write, and the messages between them.

const std = @import("std");
const script = @import("root.zig");

const c = script.c;
const testing = std.testing;

/// A table with a log, so a script can say what it saw.
const Fake = struct {
    var v2: c.FoundryApi_v2 = undefined;
    var v9: c.FoundryApi_v9 = undefined;
    var v10: c.FoundryApi_v10 = undefined;
    var said: std.ArrayList(u8) = .empty;

    fn reset() void {
        v2 = std.mem.zeroes(c.FoundryApi_v2);
        v2.version = 2;
        v2.size = @sizeOf(c.FoundryApi_v2);
        v2.log_write = &logWrite;
        v2.id_from_string = &idFromString;
        v2.world_entity_count = &entityCount;
        v2.content_find = &contentFind;
        v9 = std.mem.zeroes(c.FoundryApi_v9);
        v9.version = 9;
        v9.size = @sizeOf(c.FoundryApi_v9);
        v10 = std.mem.zeroes(c.FoundryApi_v10);
        v10.version = 10;
        v10.size = @sizeOf(c.FoundryApi_v10);
        said.clearAndFree(testing.allocator);
    }

    fn getApi(version: u32) callconv(.c) ?*const anyopaque {
        return switch (version) {
            2 => &v2,
            9 => &v9,
            10 => &v10,
            else => null,
        };
    }

    fn logWrite(_: c.FoundryMod, _: c.FoundryLogLevel, message: c.FoundryStr) callconv(.c) c.FoundryResult {
        said.appendSlice(testing.allocator, message.ptr[0..@intCast(message.len)]) catch return c.FOUNDRY_ERR_LIMIT;
        said.append(testing.allocator, ';') catch return c.FOUNDRY_ERR_LIMIT;
        return c.FOUNDRY_OK;
    }

    fn idFromString(text: c.FoundryStr, out: [*c]c.FoundryContentId) callconv(.c) c.FoundryResult {
        out.*.hash = std.hash.Wyhash.hash(1, text.ptr[0..@intCast(text.len)]);
        return c.FOUNDRY_OK;
    }

    fn contentFind(_: c.FoundryContentId, out: [*c]c.FoundryRecord) callconv(.c) c.FoundryResult {
        out.*.bits = 0x1_0000_0001;
        return c.FOUNDRY_OK;
    }

    fn entityCount(out: [*c]u32) callconv(.c) c.FoundryResult {
        out.* = 0;
        return c.FOUNDRY_OK;
    }
};

const Bound = struct {
    runtime: script.Runtime = .{},
    ledger: script.Ledger = std.mem.zeroes(script.Ledger),
    made: script.Made = std.mem.zeroes(script.Made),
    ticks: u64 = 0,
    frames: u64 = 0,

    fn open(self: *Bound, config: script.Config) !void {
        Fake.reset();
        var full = config;
        full.get_api = &Fake.getApi;
        full.self = 0x5000_0001;
        full.ledger = &self.ledger;
        full.made = &self.made;
        if (full.binding == 1) full.binding = 3;
        try self.runtime.init(testing.allocator, full);
    }

    fn start(self: *Bound, source: []const u8) !void {
        try self.open(.{});
        errdefer self.deinit();
        try self.load(source);
    }

    fn load(self: *Bound, source: []const u8) !void {
        errdefer std.debug.print("{s}\n", .{self.runtime.diagnostic()});
        try self.runtime.loadModule(source, "t:main");
        try self.runtime.initState();
    }

    fn deinit(self: *Bound) void {
        self.runtime.deinit();
        Fake.said.clearAndFree(testing.allocator);
    }

    fn tick(self: *Bound) !void {
        self.ticks += 1;
        errdefer std.debug.print("{s}\n", .{self.runtime.diagnostic()});
        try self.runtime.update(.{ .tick = self.ticks, .delta_ns = 16_666_667 });
    }

    fn turn(self: *Bound) script.Error!void {
        self.frames += 1;
        return self.runtime.frame(.{ .size = @sizeOf(c.FoundryFrame), .delta = 0.02, .alpha = 0.25, .reserved = 0, .extent = .{ .x = 640, .y = 360 }, .index = self.frames });
    }

    fn frame(self: *Bound) !void {
        errdefer std.debug.print("{s}\n", .{self.runtime.diagnostic()});
        try self.turn();
    }

    fn heard(_: *Bound, text: []const u8) !void {
        try testing.expectEqualStrings(text, Fake.said.items);
        Fake.said.clearRetainingCapacity();
    }
};

/// A module whose `init` answers `state` and whose sides do these.
inline fn module(comptime state: []const u8, comptime update: []const u8, comptime frame: []const u8) []const u8 {
    return "return { state_version = 1, init = function() return " ++ state ++ " end,\nupdate = function(state, step, own)\n" ++
        update ++ "\nend,\nframe = function(state, frame, own, view)\n" ++ frame ++ "\nend }";
}

const say = "local function say(...) for i = 1, select('#', ...) do foundry.log_write('info', tostring((select(i, ...)))) end end\n";

test "the two sides have their own locals and globals, and frame is told its frame" {
    var bound: Bound = .{};
    try bound.start(say ++ "local mine = 0\nshared = 0\n" ++ module(
        "{}",
        "mine = mine + 1 shared = shared + 1 say('u', mine, shared)",
        "mine = mine + 10 shared = shared + 10 say('f', mine, shared, frame.delta > 0.01, frame.alpha, frame.extent.x, frame.index)",
    ));
    defer bound.deinit();
    try bound.tick();
    try bound.frame();
    try bound.frame();
    try bound.tick();
    try bound.heard("u;1;1;f;10;10;true;0.25;640;1;f;20;20;true;0.25;640;2;u;2;2;");
}

test "a frame reads state and own as the tables they are" {
    var bound: Bound = .{};
    // More lines than one invocation may log: the limit is the runtime's to raise.
    try bound.open(.{ .log_limit = 100 });
    defer bound.deinit();
    try bound.load(say ++ module(
        "{ list = { 5, 6, 7 }, at = { x = 1, y = 2 }, name = 'n', on = true }",
        "own.thing = { n = 41 } state.list[1] = 42",
        \\say(type(state), type(state.at), #state.list, state.list[1], state.name, state.on, tostring(state.none))
        \\for k, v in pairs(state.at) do say(k, v) end
        \\for i, v in ipairs(state.list) do say(i, v) end
        \\for k, v in pairs(state) do say(k, type(v)) end
        \\say(state.at == state.at, own.thing.n)
        ,
    ));
    try bound.tick();
    try bound.frame();
    try bound.heard("table;table;3;42;n;true;nil;x;1;y;2;1;42;2;6;3;7;at;table;list;table;name;string;on;boolean;true;41;");
}

test "a frame cannot write to what the simulation reads, by any way" {
    const Case = struct { []const u8, []const u8 };
    inline for ([_]Case{
        .{ "state.gold = 5", "'gold': state is read-only in a frame; use foundry.send" },
        .{ "state.at.x = 5", "'x': state is read-only" },
        .{ "state.list[2] = 5", "[2]: state is read-only" },
        .{ "state.new = 5", "'new': state is read-only" },
        .{ "own.lamp = nil", "'lamp': own is read-only" },
        .{ "for _, t in pairs(state.deep) do t.x = 1 end", "'x': state is read-only" },
        .{ "for _, t in ipairs(state.deep) do t.x = 1 end", "'x': state is read-only" },
        .{ "view.t = state.at view.t.x = 1", "'x': state is read-only" },
        .{ "state.act()", "state holds a function, which a frame may not have" },
        .{ "math.pi = 3", "'pi': a library is read-only" },
        .{ "table.concat = nil", "'concat': a library is read-only" },
        .{ "foundry.send = nil", "'send': a library is read-only" },
        .{ "foundry.world_spawn('t:thing')", "foundry.world_spawn: only an update may change the world" },
        .{ "foundry.component_set(1, 2, 3, 4)", "foundry.component_set: only an update may change the world" },
    }) |case| {
        var bound: Bound = .{};
        try bound.start(module(
            "{ gold = 1, at = { x = 1 }, list = { 1, 2 }, deep = { { x = 0 } } }",
            "own.lamp = 1 if step.tick == 1 then state.act = function() state.gold = 99 end end",
            case[0],
        ));
        defer bound.deinit();
        try bound.tick();
        try testing.expectError(error.RuntimeFailed, bound.turn());
        testing.expect(std.mem.indexOf(u8, bound.runtime.diagnostic(), case[1]) != null) catch |err| {
            std.debug.print("wanted '{s}' in '{s}'\n", .{ case[1], bound.runtime.diagnostic() });
            return err;
        };
        try testing.expectEqual(script.Category.contract, bound.runtime.category());
    }
}

test "a frame has every library an update has" {
    var bound: Bound = .{};
    const libraries = "say(type(math.sin), type(string.pack), type(table.concat), type(foundry.log_write), table.concat(state.words, ' '))";
    try bound.start(say ++ module("{ words = { 'one', 'bed' } }", libraries, libraries));
    defer bound.deinit();
    const all = "function;function;function;function;one bed;";
    try bound.tick();
    try bound.heard(all);
    try bound.frame();
    try bound.heard(all);
}

test "an update cannot change a library either, for itself or for a frame" {
    var bound: Bound = .{};
    try bound.start(module("{}", "math.floor = 1", ""));
    defer bound.deinit();
    try testing.expectError(error.RuntimeFailed, bound.runtime.update(.{ .tick = 1, .delta_ns = 1 }));
    try testing.expect(std.mem.indexOf(u8, bound.runtime.diagnostic(), "'floor': a library is read-only") != null);
}

test "a generator read by a frame is a copy, and the simulation's is where it was" {
    var plain: Bound = .{};
    const update = "say(state.rng:next_u32())";
    try plain.start(say ++ module("{ rng = foundry.rng(1, 2) }", update, ""));
    try plain.tick();
    try plain.tick();
    const alone = try testing.allocator.dupe(u8, Fake.said.items);
    defer testing.allocator.free(alone);
    plain.deinit();

    var bound: Bound = .{};
    try bound.start(say ++ module("{ rng = foundry.rng(1, 2) }", update, "for i = 1, 5 do state.rng:next_u32() end local r = state.rng r:next_u32() view.r = r"));
    defer bound.deinit();
    try bound.tick();
    try bound.frame();
    try bound.frame();
    try bound.tick();
    try bound.heard(alone);
}

test "messages reach the next tick, in order, once, and as copies" {
    var bound: Bound = .{};
    try bound.open(.{ .log_limit = 100 });
    defer bound.deinit();
    try bound.load(say ++ module(
        "{ item = { id = foundry.id_from_string('t:axe'), tags = { 'a', 'b' } } }",
        \\say(#step.messages)
        \\for _, m in ipairs(step.messages) do
        \\  if type(m.value) == 'table' then
        \\    say(m.name, m.value.tags[2], m.value.id == state.item.id, m.value.tags ~= state.item.tags)
        \\    m.value.tags[1] = 'changed'
        \\  else say(m.name, m.value) end
        \\end
        \\say(state.item.tags[1])
    ,
        \\if frame.index == 1 then
        \\  view.t = { tags = { 'x', 'y' }, id = foundry.id_from_string('t:axe') }
        \\  assert(foundry.send('mine', view.t) == true)
        \\  view.t.tags[2] = 'late'
        \\  foundry.send('view', state.item)
        \\  foundry.send('none') foundry.send('no', false) foundry.send('f', 0.5)
        \\end
        ,
    ));
    try bound.tick();
    try bound.frame();
    try bound.frame();
    try bound.tick();
    try bound.tick();
    try bound.heard("0;a;5;mine;y;true;true;view;b;true;true;none;nil;no;false;f;0.5;a;0;a;");
}

test "at most 64 messages and 16 KiB wait, and one over is told so" {
    var bound: Bound = .{};
    try bound.start(say ++ module(
        "{}",
        "say(#step.messages)",
        \\if frame.index == 1 then
        \\  for i = 1, 64 do assert(foundry.send('m', i)) end
        \\  local sent, why = foundry.send('m', 65)
        \\  assert(sent == nil and why == 'limit')
        \\elseif frame.index == 2 then
        \\  local s = 'x'
        \\  for i = 1, 12 do s = s .. s end
        \\  assert(foundry.send('a', s) and foundry.send('b', s) and foundry.send('c', s))
        \\  local sent, why = foundry.send('d', { s })
        \\  assert(sent == nil and why == 'limit')
        \\  assert(foundry.send('e', 1))
        \\end
        ,
    ));
    defer bound.deinit();
    try bound.frame();
    try bound.tick();
    try bound.frame();
    try bound.tick();
    try bound.heard("64;4;");
}

test "what no message can carry raises, and so does sending from anywhere but a frame" {
    const Case = struct { []const u8, []const u8, script.Category };
    inline for ([_]Case{
        .{ "foundry.send()", "argument 1 must be a string", .invalid_argument },
        .{ "foundry.send('')", "1 to 64 bytes", .invalid_argument },
        .{ "foundry.send('a', 1, 2)", "a name and one value", .invalid_argument },
        .{ "foundry.send('a', 1/0)", "not finite", .invalid_argument },
        .{ "foundry.send('a', function() end)", "cannot carry a function", .invalid_argument },
        .{ "foundry.send('a', { [1.5] = 1 })", "keyed by a number", .invalid_argument },
        .{ "foundry.send('a', { [true] = 1 })", "keyed by a boolean", .invalid_argument },
        .{ "local t = {} t.t = t foundry.send('a', t)", "nests deeper than 16", .invalid_argument },
        .{ "foundry.send('a', foundry.content_find('t:axe'))", "dies with this frame", .invalid_argument },
        .{ "foundry.send('a', { foundry.content_find('t:axe') })", "dies with this frame", .invalid_argument },
        .{ "foundry.send('a', math)", "cannot carry a function", .invalid_argument },
    }) |case| {
        var bound: Bound = .{};
        try bound.start(module("{}", "", case[0]));
        defer bound.deinit();
        try testing.expectError(error.RuntimeFailed, bound.turn());
        testing.expect(std.mem.indexOf(u8, bound.runtime.diagnostic(), case[1]) != null) catch |err| {
            std.debug.print("wanted '{s}' in '{s}'\n", .{ case[1], bound.runtime.diagnostic() });
            return err;
        };
        try testing.expectEqual(case[2], bound.runtime.category());
    }
    var bound: Bound = .{};
    try bound.open(.{});
    defer bound.deinit();
    for ([_]script.Phase{ .prepare, .update }) |phase| {
        try testing.expectError(error.RuntimeFailed, bound.runtime.run("foundry.send('a', 1) return 1", phase));
        try testing.expect(std.mem.indexOf(u8, bound.runtime.diagnostic(), "may be called only in frame") != null);
    }
}

test "a load empties own, view and the messages that waited" {
    var bound: Bound = .{};
    try bound.start(say ++ module(
        "{ n = 0 }",
        "say(#step.messages, tostring(own.made)) own.made = true state.n = state.n + 1",
        "say(tostring(own.made), tostring(view.seen)) view.seen = true foundry.send('m', 1)",
    ));
    defer bound.deinit();
    try bound.tick();
    try bound.frame();
    try bound.heard("0;nil;true;nil;");
    var tree: [256]u8 = undefined;
    const written = try bound.runtime.snapshotState(&tree);
    try bound.runtime.restoreState(tree[0..written]);
    try bound.frame();
    try bound.runtime.restoreState(tree[0..written]);
    try bound.tick();
    try bound.frame();
    try bound.heard("nil;nil;0;nil;true;nil;");
    try bound.runtime.initState();
    try bound.tick();
    try bound.heard("0;nil;");
}

test "a frame has its own budget of instructions and of calls" {
    var bound: Bound = .{};
    try bound.open(.{ .instruction_limit = 100_000, .frame_instruction_limit = 2_000, .abi_call_limit = 10 });
    defer bound.deinit();
    try bound.load(module(
        "{}",
        "for i = 1, 5000 do local x = i end",
        "if frame.index == 2 then for i = 1, 5000 do local x = i end end for i = 1, frame.index == 3 and 11 or 10 do foundry.world_entity_count() end",
    ));
    try bound.tick();
    try bound.frame();
    try testing.expectError(error.InstructionLimit, bound.turn());
    try bound.tick();
    try testing.expectError(error.NativeWorkLimit, bound.turn());
    try testing.expect(bound.runtime.metrics().frame_instructions_peak <= 2_100);
    try testing.expect(bound.runtime.metrics().update_instructions_peak > 5_000);
}

test "a module without a frame has none to call, and binding 2 does not know the field" {
    var bound: Bound = .{};
    try bound.start("return { state_version = 1, init = function() return {} end, update = function() end }");
    defer bound.deinit();
    try testing.expect(!bound.runtime.hasFrame());
    try testing.expectError(error.InvalidArgument, bound.turn());

    var wrong: Bound = .{};
    try wrong.open(.{});
    defer wrong.deinit();
    try testing.expectError(error.ResultFailed, wrong.runtime.loadModule("return { state_version = 1, init = function() return {} end, update = function() end, frame = 5 }", "t:main"));
    try testing.expect(std.mem.indexOf(u8, wrong.runtime.diagnostic(), "frame must be a function") != null);

    var older: Bound = .{};
    try older.open(.{ .binding = 2 });
    defer older.deinit();
    try testing.expectError(error.ResultFailed, older.runtime.loadModule(module("{}", "", ""), "t:main"));
    try testing.expect(std.mem.indexOf(u8, older.runtime.diagnostic(), "no field 'frame'; binding 2") != null);
    // And a library there is a table a script may still change, as it always could.
    try testing.expectEqual(@as(i64, 3), try older.runtime.run("math.mine = 3 return math.mine", .update));
}

test "memory refused anywhere between two ticks and a frame is contained" {
    const source = module(
        "{ at = { x = 1 }, rng = foundry.rng(1, 2) }",
        "own.n = { step.tick } for _, m in ipairs(step.messages) do state.last = m.value end",
        "view.t = view.t or {} view.t.x = state.at.x + own.n[1] for k in pairs(state) do view[k] = k end foundry.send('m', { view.t, state.at, state.rng })",
    );
    var after: usize = 0;
    var refusals: usize = 0;
    while (after < 4096) : (after += 1) {
        var bound: Bound = .{};
        try bound.open(.{});
        defer bound.deinit();
        bound.runtime.failAfterAllocations(after);
        const done = blk: {
            bound.runtime.loadModule(source, "t:main") catch |err| break :blk err;
            bound.runtime.initState() catch |err| break :blk err;
            bound.runtime.update(.{ .tick = 1, .delta_ns = 1 }) catch |err| break :blk err;
            bound.turn() catch |err| break :blk err;
            bound.runtime.update(.{ .tick = 2, .delta_ns = 1 }) catch |err| break :blk err;
        };
        if (done) |_| break else |err| {
            try testing.expectEqual(error.MemoryLimit, err);
            refusals += 1;
        }
    }
    try testing.expect(refusals > 40 and after < 4096);
}
