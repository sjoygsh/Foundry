//! `foundry.import` and a package of several files (ADR-0113, `docs/design/lua-3d.md` §8), against
//! `manager_tests.zig`'s host.

const std = @import("std");
const script = @import("root.zig");
const Host = @import("manager_tests.zig").Host;

const testing = std.testing;
const gpa = testing.allocator;

const Package = struct {
    manager: script.Manager,
    slot: *script.Slot,

    /// `demo:mod`, which requires `lib:content`.
    fn start(self: *Package, text: []const u8) !void {
        var descriptor = Host.publish("demo:mod", "demo:scripts.main", text, 3);
        descriptor.requires = &.{ "foundry:core", "lib:content" };
        self.manager = try script.Manager.init(gpa, &Host.getApi, .{});
        errdefer self.manager.deinit();
        self.slot = try self.manager.add(descriptor);
        self.manager.activateAll();
    }

    fn deinit(self: *Package) void {
        self.manager.deinit();
    }

    fn ready(self: *Package) !void {
        if (self.slot.status != .ready) std.debug.print("{s}\n", .{Host.lastLog()});
        try testing.expectEqual(script.Status.ready, self.slot.status);
    }

    fn poll(self: *Package, want: script.Reload) !void {
        const got = self.manager.pollReload().outcome;
        if (got != want) std.debug.print("{s}\n", .{Host.lastLog()});
        try testing.expectEqual(want, got);
        // Seen once is seen: nothing is tried again until something changes.
        try testing.expectEqual(script.Reload.idle, self.manager.pollReload().outcome);
    }
};

/// Says what the package's parts say, each tick.
const main =
    \\local a, b = foundry.import("demo:scripts.a"), foundry.import("demo:scripts.b")
    \\return { state_version = 1, init = function() return { n = 0 } end, update = function(state)
    \\    state.n = state.n + 1
    \\    foundry.log_write("info", "says " .. a.word() .. b.word() .. tostring(state.n))
    \\end }
;
const file_a = "local lib = foundry.import(\"lib:scripts.word\") return { word = function() return \"a\" .. lib end }";
const file_b = "local lib = foundry.import(\"lib:scripts.word\") return { word = function() return \"b\" .. lib end }";

fn expectSays(package: *Package, tick: u64, text: []const u8) !void {
    Host.tick(tick);
    try package.ready();
    try testing.expectEqualStrings(text, Host.lastLog());
}

test "three files and a library run as one, and a change to any one replaces all or nothing" {
    Host.reset();
    Host.module("demo:scripts.a", file_a);
    Host.module("demo:scripts.b", file_b);
    Host.module("lib:scripts.word", "return 'x'");
    var package: Package = undefined;
    try package.start(main);
    defer package.deinit();
    try expectSays(&package, 0, "says axbx1");
    try testing.expectEqual(@as(i32, 1), Host.refs("lib:scripts.word"));

    // Each in turn, and the state goes on through every one.
    Host.edit("lib:scripts.word", "return 'y'");
    try package.poll(.reloaded);
    try expectSays(&package, 1, "says ayby2");
    Host.edit("demo:scripts.b", "return { word = function() return 'B' end }");
    try package.poll(.reloaded);
    try expectSays(&package, 2, "says ayB3");
    Host.edit("demo:scripts.a", "return { word = function() return 'A' end }");
    try package.poll(.reloaded);
    try expectSays(&package, 3, "says AB4");
    // Nothing imports the library now, so it is neither held nor watched.
    try testing.expectEqual(@as(i32, 0), Host.refs("lib:scripts.word"));
    Host.edit("lib:scripts.word", "return 'z'");
    try testing.expectEqual(script.Reload.idle, package.manager.pollReload().outcome);
    Host.edit("demo:scripts.main", main ++ " ");
    try package.poll(.reloaded);
    try expectSays(&package, 4, "says AB5");

    // Two change, one is broken, and neither is taken.
    Host.edit("demo:scripts.a", "return { word = function() return 'new' end }");
    Host.edit("demo:scripts.b", "local x = 1\nreturn }");
    try package.poll(.refused);
    try testing.expect(Host.logged("demo:mod / demo:scripts.b:2 — load, tick 0: syntax"));
    try expectSays(&package, 5, "says AB6");
    // Mending the broken one brings both.
    Host.edit("demo:scripts.b", "return { word = function() return 'mended' end }");
    try package.poll(.reloaded);
    try expectSays(&package, 6, "says newmended7");
}

test "a refused attempt is tried again when any file it asked for changes, even one that was missing" {
    Host.reset();
    Host.module("demo:scripts.a", "return 1");
    var package: Package = undefined;
    const plain = "return { state_version = 1, init = function() return {} end, update = function() end }";
    try package.start("foundry.import('demo:scripts.a')\n" ++ plain);
    defer package.deinit();
    try package.ready();

    // The new code asks for a file the running code never had, which is not there yet.
    Host.edit("demo:scripts.main", "foundry.import('demo:scripts.new')\n" ++ plain);
    try package.poll(.refused);
    try testing.expect(Host.logged("/ demo:scripts.main:1 — load, tick 0: source_rejected — load: source_rejected: foundry.import: there is no 'demo:scripts.new' in the loaded content"));
    Host.module("demo:scripts.new", "return nil");
    try package.poll(.refused);
    try testing.expect(Host.logged("'demo:scripts.new' returned nothing"));
    // The running package's own file still counts too, and is no use on its own.
    Host.edit("demo:scripts.a", "return 2");
    try package.poll(.refused);
    Host.edit("demo:scripts.new", "return 3");
    try package.poll(.reloaded);
    try testing.expectEqual(@as(i32, 0), Host.refs("demo:scripts.a"));
    try testing.expectEqual(@as(i32, 1), Host.refs("demo:scripts.new"));
}

test "a package that never started holds nothing, and starts when a module of its is mended" {
    Host.reset();
    Host.module("demo:scripts.a", "local t = nil return t.x");
    var package: Package = undefined;
    try package.start("foundry.import('demo:scripts.a')\nreturn { state_version = 1, init = function() return {} end, update = function() end }");
    defer package.deinit();
    try testing.expectEqual(script.Status.faulted, package.slot.status);
    testing.expect(Host.logged("/ demo:scripts.a:1 — load, tick 0: runtime — load: attempt to index a nil value")) catch |err| {
        std.debug.print("{s}\n", .{Host.lastLog()});
        return err;
    };
    try testing.expectEqual(@as(i32, 0), Host.refs("demo:scripts.a"));
    try testing.expectEqual(script.Reload.idle, package.manager.pollReload().outcome);
    Host.edit("demo:scripts.a", "return 1");
    try package.poll(.reloaded);
    try package.ready();
    try testing.expectEqual(@as(i32, 1), Host.refs("demo:scripts.a"));
}

test "a line that fails is named by the file it is in, while it loads and when it runs" {
    Host.reset();
    Host.module("demo:scripts.a", "return {\n  go = function()\n    foundry.log_write()\n  end }");
    var package: Package = undefined;
    try package.start("local a = foundry.import('demo:scripts.a')\nreturn { state_version = 1, init = function() return {} end, update = a.go }");
    defer package.deinit();
    try package.ready();
    Host.tick(0);
    try testing.expectEqual(script.Status.faulted, package.slot.status);
    try testing.expect(Host.logged("demo:mod / demo:scripts.a:3 — update, tick 0:"));
}

test "a module runs once for each side, and its two copies share nothing" {
    Host.reset();
    Host.module("demo:scripts.count", "foundry.log_write = nil\nlocal n = 0\nreturn { next = function() n = n + 1 return n end }");
    // Loading may not write a library, so the module above is refused; the one below is not.
    var package: Package = undefined;
    try package.start(
        \\local a, b = foundry.import("demo:scripts.count"), foundry.import("demo:scripts.count")
        \\assert(a == b)
        \\shared = (shared or 0) + 1
        \\assert(shared == 1 and seen_by_module == nil or shared == 1)
        \\return { state_version = 1, init = function() return {} end,
        \\update = function(state) state.n = a.next() + b.next() foundry.log_write("info", "sim " .. tostring(state.n)) end,
        \\frame = function(state, f, own, view) foundry.log_write("info", "frame " .. tostring(a.next())) end }
    );
    defer package.deinit();
    try testing.expectEqual(script.Status.faulted, package.slot.status);
    Host.edit("demo:scripts.count", "local n = 0\nreturn { next = function() n = n + 1 return n end }");
    try package.poll(.reloaded);
    Host.tick(0);
    try testing.expectEqualStrings("sim 3", Host.lastLog());
    Host.frame(0);
    try testing.expectEqualStrings("frame 1", Host.lastLog());
    Host.tick(1);
    try testing.expectEqualStrings("sim 7", Host.lastLog());
}

const Refusal = struct { main: []const u8, a: []const u8 = "return 1", says: []const u8 };

test "every import that is refused says why, at the line that asked" {
    const tail = "\nreturn { state_version = 1, init = function() return {} end, update = function() end }";
    const cases = [_]Refusal{
        .{ .main = "\nfoundry.import('other:scripts.x')" ++ tail, .says = "demo:scripts.main:2 — load, tick 0: contract — load: contract: foundry.import: 'other:scripts.x' belongs to a package" },
        // A namespace that only begins like one of its own, and one that one of its own begins like.
        .{ .main = "foundry.import('de:scripts.x')" ++ tail, .says = "'de:scripts.x' belongs to a package" },
        .{ .main = "foundry.import('demolition:scripts.x')" ++ tail, .says = "'demolition:scripts.x' belongs to a package" },
        .{ .main = "foundry.import('de:scripts.x')" ++ tail, .says = "'de:scripts.x' belongs to a package" },
        .{ .main = "foundry.import('scripts/a.lua')" ++ tail, .says = "'scripts/a.lua' is not a content id" },
        .{ .main = "foundry.import(foundry.id_from_string('demo:scripts.a'))" ++ tail, .says = "takes one content id, written as a string" },
        .{ .main = "foundry.import('demo:scripts.a', 1)" ++ tail, .says = "takes one content id, written as a string" },
        .{ .main = "foundry.import('demo:scripts.main')" ++ tail, .says = "demo:scripts.main imports demo:scripts.main" },
        .{ .main = "foundry.import('demo:scripts.a')" ++ tail, .a = "\n\nreturn foundry.import('demo:scripts.b')", .says = "demo:scripts.b:1 — load, tick 0: contract — load: contract: foundry.import: demo:scripts.a imports demo:scripts.b imports demo:scripts.a" },
        .{ .main = "foundry.import('demo:scripts.a')" ++ tail, .a = "return", .says = "demo:scripts.main:1 — load, tick 0: contract — load: contract: foundry.import: 'demo:scripts.a' returned nothing" },
        .{ .main = "foundry.import('demo:scripts.a')" ++ tail, .a = "", .says = "must have between 1 byte and 256 KiB" },
        .{ .main = "foundry.import('demo:scripts.a')" ++ tail, .a = "\x1bLua", .says = "'demo:scripts.a' is not text" },
        .{ .main = "foundry.import('demo:scripts.a')" ++ tail, .a = "return 1 --\x00", .says = "'demo:scripts.a' is not text" },
        .{ .main = "foundry.import('demo:scripts.a')" ++ tail, .a = "while true do end", .says = "instruction_limit" },
        .{ .main = "return { state_version = 1, init = function() foundry.import('demo:scripts.a') return {} end, update = function() end }", .says = "may be called only while a file loads" },
    };
    for (cases) |case| {
        Host.reset();
        Host.module("demo:scripts.a", case.a);
        Host.module("demo:scripts.b", "foundry.import('demo:scripts.a') return 1");
        Host.module("other:scripts.x", "return 1");
        Host.module("demolition:scripts.x", "return 1");
        var package: Package = undefined;
        try package.start(case.main);
        defer package.deinit();
        try testing.expectEqual(script.Status.faulted, package.slot.status);
        testing.expect(Host.logged(case.says)) catch |err| {
            std.debug.print("wanted '{s}' in '{s}'\n", .{ case.says, Host.lastLog() });
            return err;
        };
        try testing.expectEqual(@as(i32, 0), Host.refs("demo:scripts.a"));
    }
}

test "the bounds: 32 modules, eight deep, and a mebibyte together" {
    const tail = " return { state_version = 1, init = function() return {} end, update = function() end }";
    const names = comptime blk: {
        @setEvalBranchQuota(20_000);
        var out: [33][]const u8 = undefined;
        for (&out, 0..) |*name, i| name.* = std.fmt.comptimePrint("demo:m{d}", .{i});
        break :blk out;
    };
    const Run = struct {
        fn starts(count: usize, texts: []const []const u8) !bool {
            Host.reset();
            var source: std.ArrayList(u8) = .empty;
            defer source.deinit(gpa);
            for (names[0..count]) |name| {
                try source.appendSlice(gpa, "foundry.import('");
                try source.appendSlice(gpa, name);
                try source.appendSlice(gpa, "') ");
            }
            try source.appendSlice(gpa, tail);
            for (names, 0..) |name, i| Host.module(name, texts[@min(i, texts.len - 1)]);
            var package: Package = undefined;
            try package.start(source.items);
            defer package.deinit();
            return package.slot.status == .ready;
        }
    };
    try testing.expect(try Run.starts(32, &.{"return 1"}));
    try testing.expect(!try Run.starts(33, &.{"return 1"}));
    try testing.expect(Host.logged("may import at most 32 modules"));

    // Each imports the next, and the ninth is one too deep.
    const chain = comptime blk: {
        var out: [9][]const u8 = undefined;
        for (&out, 0..) |*text, i| text.* = std.fmt.comptimePrint("return foundry.import('demo:m{d}')", .{i + 1});
        break :blk out;
    };
    try testing.expect(try Run.starts(1, &(chain[0..7].* ++ .{"return 1"})));
    try testing.expect(!try Run.starts(1, &(chain[0..8].* ++ .{"return 1"})));
    try testing.expect(Host.logged("imports go at most 8 deep"));

    // Comments, which cost nothing but their bytes.
    const big = try gpa.alloc(u8, 250 * 1024);
    defer gpa.free(big);
    @memset(big, ' ');
    @memcpy(big[0..8], "return 1");
    try testing.expect(try Run.starts(4, &.{big}));
    try testing.expect(!try Run.starts(5, &.{big}));
    try testing.expect(Host.logged("the package's scripts would pass 1024 KiB"));
}

test "memory refused anywhere in an import leaves no file held" {
    var after: usize = 0;
    var refused: usize = 0;
    while (after < 4096) : (after += 1) {
        Host.reset();
        Host.module("demo:scripts.a", file_a);
        Host.module("demo:scripts.b", file_b);
        Host.module("lib:scripts.word", "return 'x'");
        var descriptor = Host.publish("demo:mod", "demo:scripts.main", main, 3);
        descriptor.requires = &.{"lib:content"};
        var limits: script.Limits = .{};
        limits.runtime.fail_after_allocations = after;
        var manager = try script.Manager.init(gpa, &Host.getApi, limits);
        const slot = try manager.add(descriptor);
        manager.activateAll();
        const ready = slot.status == .ready;
        if (!ready) try testing.expectEqual(@as(i32, 0), Host.refs("demo:scripts.a"));
        manager.deinit();
        for ([_][]const u8{ "demo:scripts.a", "demo:scripts.b", "lib:scripts.word", "demo:scripts.main" }) |name| try testing.expectEqual(@as(i32, 0), Host.refs(name));
        if (ready) break;
        refused += 1;
    }
    try testing.expect(refused > 5 and after < 4096);
}
