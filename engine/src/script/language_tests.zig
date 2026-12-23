//! What binding 3 adds to the language (`docs/design/lua-3d.md` §9): what each function answers, and
//! what it refuses. A C program reads and writes the same bytes in `engine/tests/script_language.zig`.

const std = @import("std");
const core = @import("core");
const script = @import("root.zig");
const Host = @import("manager_tests.zig").Host;

const testing = std.testing;

const Bound = struct {
    runtime: script.Runtime = .{},
    ledger: script.Ledger = std.mem.zeroes(script.Ledger),
    made: script.Made = std.mem.zeroes(script.Made),

    fn init(self: *Bound, binding: u32) !void {
        Host.reset();
        try self.runtime.init(testing.allocator, .{ .get_api = &Host.getApi, .self = 1, .ledger = &self.ledger, .made = &self.made, .binding = binding });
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

    fn refused(self: *Bound, source: []const u8, text: []const u8) !void {
        if (self.runtime.run(source, .update)) |_| return error.WasNotRefused else |_| {}
        testing.expect(std.mem.indexOf(u8, self.runtime.diagnostic(), text) != null) catch |err| {
            std.debug.print("wanted '{s}' in '{s}'\n", .{ text, self.runtime.diagnostic() });
            return err;
        };
    }
};

test "angles are core's, to the bit" {
    var bound: Bound = .{};
    try bound.init(3);
    defer bound.deinit();
    for ([_]f64{ 0.3, -0.3, 2.5, 100.125 }) |x| {
        var buf: [512]u8 = undefined;
        const sc = core.math.trig.sinCos(x);
        const source = try std.fmt.bufPrint(&buf, "local x = {d} return math.sin(x) == {d} and math.cos(x) == {d} and math.atan(x, -2) == {d} and math.tan(x) == math.sin(x) / math.cos(x) and 1 or 0", .{ x, sc[0], sc[1], core.math.trig.atan2(x, -2) });
        try bound.ok(source);
    }
    try bound.ok(
        \\local function near(a, b) return math.abs(a - b) < 1e-15 end
        \\assert(math.pi == 3.141592653589793 and math.sin(0) == 0 and math.cos(0) == 1)
        \\assert(math.atan(1) == math.pi / 4 and math.atan(1, 0) == math.pi / 2)
        \\assert(math.asin(1) == math.pi / 2 and math.asin(-1) == -math.pi / 2 and math.acos(1) == 0 and math.acos(-1) == math.pi)
        \\assert(near(math.asin(0.5), math.pi / 6) and near(math.acos(0.5), math.pi / 3) and near(math.asin(math.sin(0.7)), 0.7))
        \\local none = math.asin(2) assert(none ~= none)
        \\none = math.sin(1 / 0) assert(none ~= none)
        \\return 1
    );
    try bound.refused("math.sin('1')", "math.sin: argument 1 must be a number");
    try bound.refused("math.atan(1, {})", "math.atan: argument 2 must be a number");
    try bound.refused("math.pi = 3", "");
}

test "bytes are packed little end first, whatever is asked" {
    var bound: Bound = .{};
    try bound.init(3);
    defer bound.deinit();
    try bound.ok(
        \\assert(string.pack("I4", 0x01020304) == "\4\3\2\1" and string.pack("<h", -2) == "\xfe\xff")
        \\assert(string.pack("I3", 0x010203) == "\3\2\1" and string.pack("i", 1) == "\1\0\0\0" and string.pack("j", -1) == string.pack("J", -1))
        \\assert(string.pack("f", 1) == "\0\0\x80\x3f" and string.pack("d", 1) == "\0\0\0\0\0\0\xf0\x3f")
        \\assert(string.pack("s1 x c4 B", "ab", "xy", 9) == "\2ab\0xy\0\0\9" and string.pack("s", "a") == "\1\0\0\0\0\0\0\0a")
        \\assert(string.pack("") == "" and string.pack("h", 3.0) == "\3\0" and string.packsize("b h i3 x c5 d") == 20)
        \\return 1
    );
    try bound.ok(
        \\local function same(f, a, b) f = f .. " " .. f local x, y = string.unpack(f, string.pack(f, a, b)) return x == a and y == b end
        \\for n = 1, 8 do
        \\    local top = 2 ^ (8 * n - 1)
        \\    if n < 7 then assert(same("i" .. tostring(n), math.floor(top) - 1, -math.floor(top)) and same("I" .. tostring(n), math.floor(top * 2) - 1, 0)) end
        \\end
        \\assert(same("j", 9223372036854775807, -9223372036854775807 - 1) and same("i7", 36028797018963967, -36028797018963968))
        \\assert(same("d", 0.1, -1 / 0) and same("f", 0.5, 1 / 0) and same("s2", "", "a\0b") and same("c3", "a\0\0", "abc"))
        \\local a, next = string.unpack("B", "\1\2\3", 2) assert(a == 2 and next == 3)
        \\assert(string.unpack("", "") == 1 and string.unpack("x", "ab") == 2)
        \\return 1
    );
}

test "bytes that end too soon answer short, at every place they can" {
    var bound: Bound = .{};
    try bound.init(3);
    defer bound.deinit();
    try bound.ok(
        \\local f = "I2 s1 x f c3"
        \\local whole = string.pack(f, 7, "abcd", 1.5, "xyz")
        \\for n = 0, #whole - 1 do
        \\    local a, why, more = string.unpack(f, string.sub(whole, 1, n))
        \\    assert(a == nil and why == "short" and more == nil)
        \\end
        \\local a, b, c, d, next = string.unpack(f, whole) assert(a == 7 and b == "abcd" and c == 1.5 and d == "xyz" and next == #whole + 1)
        \\-- A count that lies, up to the largest there is.
        \\for _, lie in ipairs({ "\xff\xff\xff\xff\xff\xff\xff\xff", "\2\0\0\0\0\0\0\0" }) do
        \\    local got, why = string.unpack("s8", lie .. "a") assert(got == nil and why == "short")
        \\end
        \\local got, why = string.unpack("B", "a", 3) assert(got == nil and why == "short")
        \\got, why = string.unpack("B", "a", 9223372036854775807) assert(got == nil and why == "short")
        \\return 1
    );
}

test "what the formats refuse" {
    var bound: Bound = .{};
    try bound.init(3);
    defer bound.deinit();
    const cases = [_][2][]const u8{
        .{ "string.pack('>I4', 1)", "'>' is not in the format" },
        .{ "string.pack('l', 1)", "'l' is not in the format" },
        .{ "string.pack('z', 'a')", "'z' is not in the format" },
        .{ "string.pack('b\\0', 1)", "the format has a zero byte in it" },
        .{ "string.pack(1)", "argument 1 must be a string" },
        .{ "string.pack('I9', 1)", "the width after 'I' must be from 1 to 8" },
        .{ "string.pack('i0', 1)", "the width after 'i' must be from 1 to 8" },
        .{ "string.pack('c', 'a')", "'c' needs a width after it" },
        .{ "string.pack('c99999999999999999999', 'a')", "the width after 'c' must be from 1 to 1048576" },
        .{ "string.pack('bb', 1)", "needs more values than the 1" },
        .{ "string.pack('b', 1, 2)", "the format takes 1 value, not 2" },
        .{ "string.pack('b', 128)", "argument 2 does not fit 1 byte" },
        .{ "string.pack('b', -129)", "argument 2 does not fit 1 byte" },
        .{ "string.pack('B', -1)", "argument 2 does not fit 1 byte" },
        .{ "string.pack('I3', 16777216)", "argument 2 does not fit 3 bytes" },
        .{ "string.pack('b', 1.5)", "argument 2 must be an integer" },
        .{ "string.pack('b', '1')", "argument 2 must be an integer" },
        .{ "string.pack('d', '1')", "argument 2 must be a number" },
        .{ "string.pack('f', 1e39)", "does not fit a 32-bit float" },
        .{ "string.pack('s1', string.pack('c256', ''))", "too long for a count of 1 byte" },
        .{ "string.pack('c1', 'ab')", "longer than 1 bytes" },
        .{ "string.pack('s4', 1)", "argument 2 must be a string" },
        .{ "string.pack('c1048576 x', '')", "the result is longer than 1 MiB" },
        .{ "string.unpack('b', 1)", "argument 2 must be a string" },
        .{ "string.unpack('b', 'a', 0)", "argument 3 is a place from 1 on" },
        .{ "string.unpack('b', 'a', 1.5)", "argument 3 must be an integer" },
        .{ "string.packsize('s1')", "'s' has no size of its own" },
    };
    for (cases) |case| try bound.refused(case[0], case[1]);
    // One string of 257 letters, unpacked a byte at a time.
    try bound.refused("local f = '' for i = 1, 257 do f = f .. 'B' end string.unpack(f, string.pack('c257', ''))", "more than 256 values");
}

test "joining, and what it costs" {
    var bound: Bound = .{};
    try bound.init(3);
    defer bound.deinit();
    try bound.ok(
        \\assert(table.concat({}) == "" and table.concat({ "a", 2, 1.5 }, ", ") == "a, 2, 1.5" and table.concat({ "a", "b", "c" }, "-", 2) == "b-c")
        \\assert(table.concat({ "a", "b", "c" }, "", 2, 2) == "b" and table.concat({}, "x", 3, 1) == "")
        \\local t, long = {}, string.pack("c300", "") for i = 1, 200 do t[i] = long end
        \\assert(#table.concat(t, "::") == 200 * 300 + 199 * 2)
        \\t = {} t[9223372036854775807] = "end"
        \\assert(table.concat(t, "", 9223372036854775807, 9223372036854775807) == "end")
        \\return 1
    );
    try bound.refused("table.concat({ 'a', {} })", "value 2 is a table, not a string or a number");
    try bound.refused("table.concat({ 'a' }, '', 1, 2)", "value 2 is a nil");
    try bound.refused("table.concat('a')", "argument 1 must be a table");
    try bound.refused("table.concat({}, 1)", "argument 2 must be a string");
    try bound.refused("table.concat({}, '', 'a')", "argument 3 must be an integer");
    try bound.refused("table.concat({}, '', -9223372036854775807, 9223372036854775807)", "more than 65,536 values");
    try bound.refused("local big = string.pack('c600000', '') table.concat({ big, big })", "the result is longer than 1 MiB");
    try bound.refused("table.concat({ 'a', 'b' }, string.pack('c1048576', ''))", "the result is longer than 1 MiB");
    try bound.ok("return #table.concat({ 'a' }, string.pack('c1048576', '')) == 1 and #table.concat({ 'a', 'b' }, string.pack('c1048574', '')) == 1048576 and 1");
    // A mebibyte costs a tick's instructions what moving it costs the machine, so a loop of them ends.
    try testing.expectError(error.InstructionLimit, bound.runtime.run("for i = 1, 20 do string.pack('c1048576', '') end", .update));
    try testing.expectError(error.InstructionLimit, bound.runtime.run("local big = { string.pack('c1000000', '') } for i = 1, 20 do table.concat(big) end", .update));
    try testing.expectError(error.InstructionLimit, bound.runtime.run("local big = string.pack('c1000000', '') for i = 1, 20 do string.unpack('c1000000', big) end", .update));
}

test "bindings 1 and 2 have the language they had" {
    for ([_]u32{ 1, 2 }) |binding| {
        var bound: Bound = .{};
        try bound.init(binding);
        defer bound.deinit();
        try bound.ok("assert(table == nil and math.sin == nil and math.pi == nil and string.pack == nil) return 1");
    }
}

test "memory refused while bytes are joined is a memory failure and nothing else" {
    var after: usize = 0;
    while (after < 256) : (after += 1) {
        var bound: Bound = .{};
        try bound.init(3);
        defer bound.deinit();
        bound.runtime.failAfterAllocations(after);
        if (bound.runtime.run("local t = {} for i = 1, 40 do t[i] = string.pack('s2 c90', 'abc', 'd') end local a = string.unpack('c900', table.concat(t)) return #a == 900 and 1 or 0", .update)) |got| {
            try testing.expectEqual(@as(i64, 1), got);
            return;
        } else |err| try testing.expectEqual(error.MemoryLimit, err);
    }
    return error.NeverSucceeded;
}
