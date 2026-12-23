//! M49 Step 5's exit (`docs/design/lua-3d.md` §9): bytes packed in Lua are read by C, and C's by Lua.

const std = @import("std");
const script = @import("script");
const bindings = @import("script_bindings.zig");

const c = script.c;
const testing = std.testing;
const gpa = testing.allocator;

extern fn foundry_test_read_vertex(bytes: [*]const u8, length: usize) c_int;
extern fn foundry_test_write_vertex(bytes: [*]u8) usize;

/// The real tables, but for the log, where a script puts the bytes this test wants.
const Shim = struct {
    var v2: c.FoundryApi_v2 = undefined;
    var said: [128]u8 = undefined;
    var said_len: usize = 0;

    fn getApi(version: u32) callconv(.c) ?*const anyopaque {
        const real = bindings.getApi.?(version) orelse return null;
        if (version != 2) return real;
        v2 = @as(*const c.FoundryApi_v2, @ptrCast(@alignCast(real))).*;
        v2.log_write = &say;
        return &v2;
    }

    fn say(_: c.FoundryMod, _: i32, text: c.FoundryStr) callconv(.c) c.FoundryResult {
        said_len = @intCast(text.len);
        @memcpy(said[0..said_len], text.ptr[0..said_len]);
        return c.FOUNDRY_OK;
    }
};

test "bytes packed in Lua are a C struct, and a C struct is what Lua unpacks" {
    var ledger = std.mem.zeroes(script.Ledger);
    var made = std.mem.zeroes(script.Made);
    var runtime: script.Runtime = .{};
    try runtime.init(gpa, .{ .get_api = &Shim.getApi, .self = 1, .ledger = &ledger, .made = &made, .binding = 3 });
    defer runtime.deinit();
    errdefer std.debug.print("{s}\n", .{runtime.diagnostic()});

    _ = try runtime.run(
        \\local bytes = string.pack("<fff HH bbb B i4 d j s1", 1.5, -2.25, 0.1, 65535, 258, -128, 0, 127, 200, -70000, 0.1,
        \\    -9223372036854775807 - 1, "tulip")
        \\assert(#bytes == string.packsize("fffHHbbbBi4dj") + 6)
        \\foundry.log_write("info", bytes) return 1
    , .update);
    try testing.expectEqual(@as(c_int, 0), foundry_test_read_vertex(&Shim.said, Shim.said_len));

    var bytes: [40]u8 = undefined;
    try testing.expectEqual(bytes.len, foundry_test_write_vertex(&bytes));
    var source: std.ArrayList(u8) = .empty;
    defer source.deinit(gpa);
    try source.appendSlice(gpa, "local bytes = \"");
    for (bytes) |byte| try source.print(gpa, "\\x{x:0>2}", .{byte});
    try source.appendSlice(gpa,
        \\"
        \\local x, y, z, u, v, a, b, c, flags, bone, when, id, next = string.unpack("<fffHHbbbBi4dj", bytes)
        \\assert(x == 3.5 and y == 0 and z < -0.199 and z > -0.201 and u == 7 and v == 40000)
        \\assert(a == 1 and b == -1 and c == -128 and flags == 255 and bone == -2147483648)
        \\assert(when == 1e300 and id == -2 and next == 41)
        \\return 1
    );
    try testing.expectEqual(@as(i64, 1), try runtime.run(source.items, .update));
}
