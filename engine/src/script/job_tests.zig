//! Background work (`docs/design/lua-3d.md` §10): what a job's own VM may do and how it fails, the heap
//! it lives in, and the script's three calls against `manager_tests.zig`'s host with a fake pool. The
//! real pool, ticks and limits are `engine/tests/script_jobs.zig`'s.

const std = @import("std");
const script = @import("root.zig");
const Host = @import("manager_tests.zig").Host;

const c = script.c;
const testing = std.testing;
const gpa = testing.allocator;

// -- A job alone --------------------------------------------------------------------------------

const Output = []align(16) u8;

fn sinCos(_: f64, out: [*c]f64) callconv(.c) void {
    out[0] = 0.25;
    out[1] = 0.5;
}

fn atan2(_: f64, _: f64) callconv(.c) f64 {
    return 0.75;
}

/// What `jobs.c` lays out.
fn inputFor(text: []const u8, bytes: []const u8) ![]align(16) u8 {
    const name = "demo:scripts.job";
    const Head = extern struct { name: u64, text: u64, bytes: u64, math: c.FoundryScriptMath };
    const head: Head = .{ .name = name.len, .text = text.len, .bytes = bytes.len, .math = .{ .sin_cos = &sinCos, .atan2 = &atan2 } };
    const out = try gpa.alignedAlloc(u8, .@"16", @sizeOf(Head) + name.len + 1 + text.len + bytes.len);
    var writer: std.Io.Writer = .fixed(out);
    writer.writeAll(std.mem.asBytes(&head)) catch unreachable;
    writer.writeAll(name ++ "\x00") catch unreachable;
    writer.writeAll(text) catch unreachable;
    writer.writeAll(bytes) catch unreachable;
    return out;
}

const Answer = struct {
    output: Output,
    failed: bool,
    bytes: []const u8,

    fn deinit(self: Answer) void {
        gpa.free(self.output);
    }
};

fn runIn(size: usize, text: []const u8, bytes: []const u8) !Answer {
    const input = try inputFor(text, bytes);
    defer gpa.free(input);
    const output = try gpa.alignedAlloc(u8, .@"16", size);
    errdefer gpa.free(output);
    @memset(output, 0);
    try testing.expectEqual(c.FOUNDRY_OK, c.foundry_script_job_run(input.ptr, input.len, output.ptr, output.len));
    const head: *const c.FoundryScriptJobAnswer = @ptrCast(output.ptr);
    return .{ .output = output, .failed = head.failed != 0, .bytes = output[@sizeOf(c.FoundryScriptJobAnswer)..][0..@intCast(head.length)] };
}

const whole: usize = c.FOUNDRY_SCRIPT_JOB_OUTPUT;

fn expectAnswer(text: []const u8, bytes: []const u8, want: []const u8) !void {
    const answer = try runIn(whole, text, bytes);
    defer answer.deinit();
    try testing.expectEqualStrings(want, answer.bytes);
    try testing.expect(!answer.failed);
}

fn expectFails(text: []const u8, bytes: []const u8, why: []const u8) !void {
    const answer = try runIn(whole, text, bytes);
    defer answer.deinit();
    try testing.expectEqualStrings(why, answer.bytes);
    try testing.expect(answer.failed);
}

test "a job gives bytes for bytes, with the language and nothing of the engine" {
    try expectAnswer("return function(given) return given .. '!' end", "a\x00b", "a\x00b!");
    try expectAnswer("return function(given) return '' end", "", "");
    try expectAnswer(
        \\return function(given)
        \\    local a, b = string.unpack("<hf", given)
        \\    return table.concat({ a, b, math.sin(1), math.cos(1), math.atan(1), type(foundry), type(io), type(os), type(require), type(pcall) }, " ")
        \\end
    , "\x07\x00\x00\x00\x20\x40", "7 2.5 0.25 0.5 0.75 nil nil nil nil nil");
    // Two of one job differ in nothing, and what a first one leaves in its globals is gone.
    for (0..2) |_| try expectAnswer("n = (n or 0) + 1 return function() return tostring(n) end", "", "1");
}

test "a job says why it failed, and where" {
    try expectFails("return {}", "", "demo:scripts.job: contract: a job's module must return a function; it returned a table");
    try expectFails("local x = 1", "", "demo:scripts.job: contract: a job's module must return a function; it returned a nil");
    try expectFails("return function() return 4 end", "", "demo:scripts.job: contract: a job's function must return a string of bytes; it returned a number");
    try expectFails("return function() end", "", "demo:scripts.job: contract: a job's function must return a string of bytes; it returned a nil");
    try expectFails("return\nfunction( end", "", "demo:scripts.job:2: load: <name> or '...' expected near 'end'");
    // `error` adds no line to what a script says itself, here as anywhere.
    try expectFails("return function(given)\n error('bad ' .. given) end", "seed", "demo:scripts.job: job: bad seed");
    try expectFails("\nlocal t = nil return t.x", "", "demo:scripts.job:2: job: attempt to index a nil value (local 't')");
    try expectFails("return function() return foundry.import('demo:other') end", "", "demo:scripts.job:1: job: attempt to index a nil value (global 'foundry')");
    try expectFails("return function()\nwhile true do end end", "", "instruction_limit: demo:scripts.job: a job may run 10000000 instructions");
    try expectFails("while true do end", "", "instruction_limit: demo:scripts.job: a job may run 10000000 instructions");
    try expectFails("return function() local t = {} for i = 1, 1000000 do t[i] = i end return '' end", "", "memory_limit: demo:scripts.job: a job has 4 MiB for everything it makes");
    // Deep recursion ends too, in an error or for want of memory.
    const deep = try runIn(whole, "local function f() return 1 + f() end return f", "");
    defer deep.deinit();
    try testing.expect(deep.failed);
}

test "an answer has up to 1 MiB, and one byte more is too much" {
    const long = "return function(given) local n = string.unpack('i', given) return string.pack('c1048576', 'x') .. string.pack('c' .. tostring(n), 'y') end";
    const most = try runIn(whole, "return function() return string.pack('c1048576', 'x') end", "");
    defer most.deinit();
    try testing.expect(!most.failed);
    try testing.expectEqual(@as(usize, 1 << 20), most.bytes.len);
    try testing.expectEqual(@as(u8, 'x'), most.bytes[0]);
    try testing.expect(std.mem.allEqual(u8, most.bytes[1..], 0));
    try expectFails(long, "\x01\x00\x00\x00", "demo:scripts.job: limit: a job's answer may have at most 1 MiB");
    // As much in, and out again.
    const bytes = try gpa.alloc(u8, 1 << 20);
    defer gpa.free(bytes);
    for (bytes, 0..) |*byte, i| byte.* = @truncate(i *% 31);
    try expectAnswer("return function(given) return given end", bytes, bytes);
}

/// Makes and drops enough of every kind of thing to need its heap collected.
const busy =
    \\return function(given)
    \\    local keep, total = {}, 0
    \\    for i = 1, 4000 do
    \\        local t = { i, tostring(i) .. given, function() return i end }
    \\        if i % 40 == 0 then keep[#keep + 1] = t end
    \\        total = total + t[3]()
    \\    end
    \\    local parts = {}
    \\    for i = 1, #keep do parts[i] = keep[i][2] end
    \\    return tostring(total) .. table.concat(parts, ",")
    \\end
;

test "a heap of any size either does the work or says it was too small" {
    const right = try runIn(whole, busy, "z");
    defer right.deinit();
    try testing.expect(!right.failed);
    var worked: usize = 0;
    var short: usize = 0;
    // Every place an allocation can fail is the last one that fits for some size.
    var size: usize = 17;
    while (size < 160 << 10) : (size += 397) {
        const answer = try runIn(size, busy, "z");
        defer answer.deinit();
        if (answer.failed) {
            short += 1;
            const why = "memory_limit: demo:scripts.job: a job has 4 MiB for everything it makes";
            try testing.expectEqualStrings(why[0..@min(why.len, size - 16)], answer.bytes);
        } else {
            worked += 1;
            try testing.expectEqualStrings(right.bytes, answer.bytes);
        }
    }
    try testing.expect(worked > 10 and short > 10);
    // Nothing that is no job is read as one.
    var none: [16]u8 align(16) = undefined;
    var roomy: [64]u8 align(16) = undefined;
    try testing.expectEqual(c.FOUNDRY_ERR_INVALID_ARGUMENT, c.foundry_script_job_run(null, 0, &roomy, roomy.len));
    try testing.expectEqual(c.FOUNDRY_ERR_INVALID_ARGUMENT, c.foundry_script_job_run(&none, 16, &roomy, roomy.len));
    try testing.expectEqual(c.FOUNDRY_ERR_INVALID_ARGUMENT, c.foundry_script_job_run(&none, 16, &none, 16));
    const input = try inputFor("return 1", "");
    defer gpa.free(input);
    try testing.expectEqual(c.FOUNDRY_ERR_INVALID_ARGUMENT, c.foundry_script_job_run(input.ptr, input.len, &none, 16));
    try testing.expectEqual(c.FOUNDRY_ERR_INVALID_ARGUMENT, c.foundry_script_job_run(input.ptr, input.len, null, 0));
}

test "the heap keeps every piece apart, whole and in its block, and gets all of itself back" {
    const block = try gpa.alignedAlloc(u8, .@"16", (64 << 10) + 32);
    defer gpa.free(block);
    // What is on either side is not the heap's.
    @memset(block, 0xa5);
    const inside = block[16 .. block.len - 16];
    var heap: c.FoundryScriptHeap = undefined;
    try testing.expectEqual(@as(c_int, 1), c.foundry_script_heap_init(&heap, inside.ptr, inside.len));

    const Piece = struct { at: [*]u8, len: usize, mark: u8 };
    var pieces: std.ArrayList(Piece) = .empty;
    defer pieces.deinit(gpa);
    var prng: std.Random.DefaultPrng = .init(11);
    const random = prng.random();
    var refused: usize = 0;
    for (0..60_000) |turn| {
        const scale = random.uintLessThan(u5, 13);
        const len = 1 + random.uintLessThan(usize, @as(usize, 1) << scale);
        const mark: u8 = @truncate(turn);
        if (pieces.items.len != 0 and random.uintLessThan(u32, 100) < 60) {
            const i = random.uintLessThan(usize, pieces.items.len);
            const old = pieces.items[i];
            try testing.expect(std.mem.allEqual(u8, old.at[0..old.len], old.mark));
            if (random.boolean()) {
                _ = pieces.swapRemove(i);
                try testing.expect(c.foundry_script_heap_resize(&heap, old.at, old.len, 0) == null);
                continue;
            }
            const moved: [*]u8 = @ptrCast(c.foundry_script_heap_resize(&heap, old.at, old.len, len) orelse {
                // Only growing may fail, and then nothing has changed.
                try testing.expect(len > old.len);
                try testing.expect(std.mem.allEqual(u8, old.at[0..old.len], old.mark));
                refused += 1;
                continue;
            });
            try testing.expect(std.mem.allEqual(u8, moved[0..@min(old.len, len)], old.mark));
            @memset(moved[0..len], mark);
            pieces.items[i] = .{ .at = moved, .len = len, .mark = mark };
        } else {
            const at: [*]u8 = @ptrCast(c.foundry_script_heap_resize(&heap, null, 0, len) orelse {
                refused += 1;
                continue;
            });
            try testing.expect(std.mem.isAligned(@intFromPtr(at), 16));
            try testing.expect(@intFromPtr(at) >= @intFromPtr(inside.ptr) and @intFromPtr(at) + len <= @intFromPtr(inside.ptr) + inside.len);
            @memset(at[0..len], mark);
            try pieces.append(gpa, .{ .at = at, .len = len, .mark = mark });
        }
    }
    try testing.expect(refused > 100);
    for (pieces.items) |old| {
        try testing.expect(std.mem.allEqual(u8, old.at[0..old.len], old.mark));
        _ = c.foundry_script_heap_resize(&heap, old.at, old.len, 0);
    }
    // One piece again.
    const all = c.foundry_script_heap_resize(&heap, null, 0, (64 << 10) - 24);
    try testing.expect(all != null);
    try testing.expect(c.foundry_script_heap_resize(&heap, null, 0, 1) == null);
    try testing.expect(std.mem.allEqual(u8, block[0..16], 0xa5) and std.mem.allEqual(u8, block[block.len - 16 ..], 0xa5));

    // More than any block, and a size that would come round to a small one.
    for ([_]usize{ 1 << 20, 1 << 40, std.math.maxInt(usize) - 4 }) |much| try testing.expect(c.foundry_script_heap_resize(&heap, null, 0, much) == null);
    _ = c.foundry_script_heap_resize(&heap, all, (64 << 10) - 24, 0);
    const small = c.foundry_script_heap_resize(&heap, null, 0, 16);
    try testing.expect(small != null);
    for ([_]usize{ 1 << 20, 1 << 40, std.math.maxInt(usize) - 4 }) |much| {
        try testing.expect(c.foundry_script_heap_resize(&heap, null, 0, much) == null);
        try testing.expect(c.foundry_script_heap_resize(&heap, small, 16, much) == null);
    }

    try testing.expectEqual(@as(c_int, 0), c.foundry_script_heap_init(&heap, inside.ptr, 40));
    try testing.expect(c.foundry_script_heap_resize(&heap, null, 0, 1) == null);
    try testing.expectEqual(@as(c_int, 0), c.foundry_script_heap_init(&heap, inside.ptr, c.FOUNDRY_SCRIPT_HEAP_MOST + 16));
}

test "a piece that cannot grow leaves the free one after it to others" {
    var block: [1024]u8 align(16) = undefined;
    var heap: c.FoundryScriptHeap = undefined;
    try testing.expectEqual(@as(c_int, 1), c.foundry_script_heap_init(&heap, &block, block.len));
    const resize = c.foundry_script_heap_resize;
    const first = resize(&heap, null, 0, 40).?;
    const gap = resize(&heap, null, 0, 40).?;
    try testing.expect(resize(&heap, null, 0, 40) != null);
    // Everything behind the last.
    while (resize(&heap, null, 0, 8) != null) {}
    _ = resize(&heap, gap, 40, 0);
    // The gap is too small for it, and there is nowhere else.
    try testing.expect(resize(&heap, first, 40, 200) == null);
    try testing.expectEqual(gap, resize(&heap, null, 0, 40).?);
}

test "where its heap lies does not decide what memory a job needs" {
    // Keys with no order but their addresses, coming and going.
    const churn =
        \\return function(given)
        \\    local t, ring, all = {}, {}, { string.len, string.sub, math.sin, math.floor }
        \\    for i = 1, 12000 do
        \\        local k = i % 50 == 0 and all[i // 50 % 4 + 1] or {}
        \\        t[k] = i
        \\        local at = i % 700 + 1
        \\        if ring[at] then t[ring[at]] = nil end
        \\        ring[at] = k
        \\    end
        \\    return "ok"
        \\end
    ;
    const input = try inputFor(churn, "");
    defer gpa.free(input);
    const block = try gpa.alignedAlloc(u8, .@"16", (1 << 20) + 4096);
    defer gpa.free(block);
    var least: [4]usize = undefined;
    for (&least, 0..) |*found, i| {
        var short: usize = 1024;
        var enough: usize = 1 << 20;
        while (enough - short > 16) {
            const size = (short + enough) / 2 & ~@as(usize, 15);
            const output = block[i * 7 * 16 ..][0..size];
            @memset(output, 0);
            try testing.expectEqual(c.FOUNDRY_OK, c.foundry_script_job_run(input.ptr, input.len, output.ptr, output.len));
            const head: *const c.FoundryScriptJobAnswer = @ptrCast(@alignCast(output.ptr));
            if (head.failed != 0) short = size else enough = size;
        }
        found.* = enough;
    }
    errdefer std.debug.print("{any}\n", .{least});
    try testing.expect(std.mem.allEqual(usize, &least, least[0]));
}

// -- The script's side --------------------------------------------------------------------------

/// Runs a job inside `job_start`, and shows it when the test says so.
const Pool = struct {
    const Job = struct { output: ?Output = null, code: c.FoundryResult = 0 };
    var jobs: [8]Job = @splat(.{});
    var started: usize = 0;
    var last: c.FoundryJobDesc = undefined;
    var ready: bool = false;
    var start_answer: c.FoundryResult = c.FOUNDRY_OK;
    var poll_answer: c.FoundryResult = c.FOUNDRY_OK;
    /// What the answer is said to have for a length, if anything.
    var length: ?u64 = null;
    /// Set over what a job itself returned.
    var broken: c.FoundryResult = c.FOUNDRY_OK;
    var released: usize = 0;

    var asset_state: u32 = c.FOUNDRY_WORK_PENDING;
    var requests_ended: usize = 0;
    var assets_given_back: usize = 0;

    fn reset() void {
        Host.reset();
        Host.more = &add;
        for (&jobs) |*job| {
            if (job.output) |output| gpa.free(output);
            job.* = .{};
        }
        started = 0;
        ready = false;
        start_answer = c.FOUNDRY_OK;
        poll_answer = c.FOUNDRY_OK;
        broken = c.FOUNDRY_OK;
        length = null;
        released = 0;
        asset_state = c.FOUNDRY_WORK_PENDING;
        requests_ended = 0;
        assets_given_back = 0;
    }

    fn add(table: *c.FoundryApi_v10) void {
        table.job_start = &start;
        table.job_poll = &poll;
        table.job_release = &release;
        table.asset_acquire_start = &assetStart;
        table.asset_acquire_poll = &assetPoll;
        table.asset_acquire_release = &assetEnd;
        table.asset_release = &assetGiveBack;
    }

    fn start(_: c.FoundryMod, desc: [*c]const c.FoundryJobDesc, out: [*c]c.FoundryJob) callconv(.c) c.FoundryResult {
        if (start_answer != c.FOUNDRY_OK) return start_answer;
        last = desc.*;
        const output = gpa.alignedAlloc(u8, .@"16", @intCast(desc.*.output_size)) catch return c.FOUNDRY_ERR_OUT_OF_MEMORY;
        @memset(output, 0);
        const input = gpa.alignedAlloc(u8, .@"16", @intCast(desc.*.input_size)) catch return c.FOUNDRY_ERR_OUT_OF_MEMORY;
        defer gpa.free(input);
        @memcpy(input, @as([*]const u8, @ptrCast(desc.*.input))[0..input.len]);
        jobs[started] = .{ .output = output, .code = desc.*.run.?(input.ptr, input.len, output.ptr, output.len) };
        started += 1;
        out.*.bits = started;
        return c.FOUNDRY_OK;
    }

    fn poll(job: c.FoundryJob, out: [*c]c.FoundryJobStatus) callconv(.c) c.FoundryResult {
        if (poll_answer != c.FOUNDRY_OK) return poll_answer;
        const output = jobs[@intCast(job.bits - 1)].output orelse return c.FOUNDRY_ERR_INVALID_HANDLE;
        if (out.*.size != @sizeOf(c.FoundryJobStatus)) return c.FOUNDRY_ERR_INVALID_ARGUMENT;
        if (!ready) return c.FOUNDRY_OK;
        out.*.result = if (broken != c.FOUNDRY_OK) broken else jobs[@intCast(job.bits - 1)].code;
        out.*.state = if (out.*.result == c.FOUNDRY_OK) c.FOUNDRY_WORK_SUCCEEDED else c.FOUNDRY_WORK_FAILED;
        if (out.*.result != c.FOUNDRY_OK) return c.FOUNDRY_OK;
        if (length) |bytes| @as(*c.FoundryScriptJobAnswer, @ptrCast(output.ptr)).length = bytes;
        out.*.output = output.ptr;
        out.*.output_size = output.len;
        return c.FOUNDRY_OK;
    }

    fn release(job: c.FoundryJob) callconv(.c) c.FoundryResult {
        const slot = &jobs[@intCast(job.bits - 1)];
        gpa.free(slot.output orelse return c.FOUNDRY_ERR_INVALID_HANDLE);
        slot.output = null;
        released += 1;
        return c.FOUNDRY_OK;
    }

    fn assetStart(_: c.FoundryMod, id: c.FoundryContentId, _: u32, out: [*c]c.FoundryAssetRequest) callconv(.c) c.FoundryResult {
        if (id.hash == 0) return c.FOUNDRY_ERR_INVALID_ARGUMENT;
        out.*.bits = 90;
        return start_answer;
    }

    fn assetPoll(_: c.FoundryAssetRequest, out: [*c]c.FoundryAssetStatus) callconv(.c) c.FoundryResult {
        out.*.state = asset_state;
        if (asset_state == c.FOUNDRY_WORK_SUCCEEDED) out.*.asset.bits = 91;
        if (asset_state == c.FOUNDRY_WORK_FAILED) out.*.result = c.FOUNDRY_ERR_NOT_FOUND;
        return c.FOUNDRY_OK;
    }

    fn assetEnd(request: c.FoundryAssetRequest) callconv(.c) c.FoundryResult {
        if (request.bits == 90) requests_ended += 1;
        return c.FOUNDRY_OK;
    }

    fn assetGiveBack(asset: c.FoundryAsset) callconv(.c) c.FoundryResult {
        if (asset.bits == 91) assets_given_back += 1;
        return c.FOUNDRY_OK;
    }
};

const double = "return function(given) return given .. given end";

/// A package whose `update` is this, over what `own` kept.
const Package = struct {
    manager: script.Manager,
    slot: *script.Slot,
    ticks: u64 = 0,

    fn start(self: *Package, comptime update: []const u8) !void {
        return self.startWith(gpa, body(update));
    }

    fn body(comptime update: []const u8) []const u8 {
        return "return { state_version = 1, init = function() return {} end, update = function(state, step, own)\n" ++ update ++ "\nend }";
    }

    fn startWith(self: *Package, allocator: std.mem.Allocator, text: []const u8) !void {
        var descriptor = Host.publish("demo:mod", "demo:scripts.main", text, 3);
        descriptor.requires = &.{"lib:content"};
        self.ticks = 0;
        self.manager = try script.Manager.init(allocator, &Host.getApi, .{});
        errdefer self.manager.deinit();
        self.slot = try self.manager.add(descriptor);
        self.manager.activateAll();
    }

    fn deinit(self: *Package) void {
        self.manager.deinit();
    }

    fn tick(self: *Package) void {
        Host.tick(self.ticks);
        self.ticks += 1;
    }

    fn ready(self: *Package) !void {
        if (self.slot.status != .ready) std.debug.print("{s}\n", .{Host.lastLog()});
        try testing.expectEqual(script.Status.ready, self.slot.status);
    }
};

const polling =
    \\if own.job == nil then own.job = foundry.job_start("demo:scripts.double", "ab", 3) end
    \\local status, bytes = foundry.job_poll(own.job)
    \\foundry.log_write("info", status .. " " .. tostring(bytes))
;

test "a script starts a job with its bytes, polls it and ends it" {
    Pool.reset();
    defer Pool.reset();
    Host.module("demo:scripts.double", double);
    var package: Package = undefined;
    try package.start(polling);
    defer package.deinit();
    package.tick();
    try package.ready();
    try testing.expectEqualStrings("pending nil", Host.lastLog());
    try testing.expectEqual(@as(u32, 3), Pool.last.after_ticks);
    try testing.expectEqual(whole, Pool.last.output_size);
    try testing.expectEqual(@as(i32, 1), Host.refs("demo:scripts.double"));
    Pool.ready = true;
    package.tick();
    try testing.expectEqualStrings("succeeded abab", Host.lastLog());
    // An answer is there to read until the job is ended.
    package.tick();
    try testing.expectEqualStrings("succeeded abab", Host.lastLog());
    Pool.broken = c.FOUNDRY_ERR_INTERNAL;
    package.tick();
    try testing.expectEqualStrings("failed internal", Host.lastLog());
    // Nothing past its end is read, whatever its front says.
    Pool.broken = c.FOUNDRY_OK;
    Pool.length = whole;
    package.tick();
    try testing.expectEqualStrings("failed internal", Host.lastLog());
    try testing.expectEqual(@as(usize, 1), Pool.started);
}

test "a job that failed answers why, and one that is ended is gone" {
    Pool.reset();
    defer Pool.reset();
    Pool.ready = true;
    Host.module("demo:scripts.bad", "return 4");
    var package: Package = undefined;
    try package.start(
        \\local job = foundry.job_start("demo:scripts.bad", "", 0)
        \\local status, why = foundry.job_poll(job)
        \\foundry.log_write("info", status .. " " .. why)
        \\assert(foundry.job_release(job) == true)
        \\if step.tick == 1 then foundry.job_poll(job) end
    );
    defer package.deinit();
    package.tick();
    try package.ready();
    try testing.expectEqualStrings("failed demo:scripts.bad: contract: a job's module must return a function; it returned a number", Host.lastLog());
    try testing.expectEqual(@as(u32, 0), package.slot.made.count);
    package.tick();
    try testing.expectEqual(script.Status.faulted, package.slot.status);
    try testing.expect(Host.logged("stale_handle: foundry.job_poll"));
}

test "each refusal of a job's calls" {
    const cases = [_][2][]const u8{
        .{ "foundry.job_start('demo:scripts.double', 'a')", "invalid_argument: foundry.job_start: takes a module's id" },
        .{ "foundry.job_start('demo:scripts.double', 'a', 1, 2)", "invalid_argument: foundry.job_start: takes a module's id" },
        .{ "foundry.job_start(4, 'a', 1)", "invalid_argument: foundry.job_start: takes one content id" },
        .{ "foundry.job_start('double', 'a', 1)", "invalid_argument: foundry.job_start: 'double' is not a content id" },
        .{ "foundry.job_start('other:scripts.double', 'a', 1)", "contract: foundry.job_start: 'other:scripts.double' belongs to a package" },
        .{ "foundry.job_start('demo:scripts.none', 'a', 1)", "source_rejected: foundry.job_start: there is no 'demo:scripts.none'" },
        .{ "foundry.job_start('demo:scripts.empty', 'a', 1)", "source_rejected: foundry.job_start: 'demo:scripts.empty' must have between" },
        .{ "foundry.job_start('demo:scripts.binary', 'a', 1)", "source_rejected: foundry.job_start: 'demo:scripts.binary' is not text" },
        .{ "foundry.job_start('demo:scripts.double', 4, 1)", "invalid_argument: foundry.job_start: argument 2 must be a string" },
        .{ "foundry.job_start('demo:scripts.double', string.pack('c1048576', '') .. 'a', 1)", "invalid_argument: foundry.job_start: argument 2 is longer than 1 MiB" },
        .{ "foundry.job_start('demo:scripts.double', 'a', 1.5)", "invalid_argument: foundry.job_start: argument 3 must be an integer" },
        .{ "foundry.job_start('demo:scripts.double', 'a', -1)", "invalid_argument: foundry.job_start: argument 3 is out of range" },
        .{ "foundry.job_start('demo:scripts.double', 'a', 4294967296)", "invalid_argument: foundry.job_start: argument 3 is out of range" },
        .{ "foundry.job_poll(4)", "invalid_argument: foundry.job_poll: takes a job" },
        .{ "foundry.job_poll()", "invalid_argument: foundry.job_poll: takes a job" },
        .{ "foundry.job_poll(foundry.asset_acquire_start('demo:scripts.double', 1))", "invalid_argument: foundry.job_poll: takes a job" },
        .{ "foundry.job_release(4)", "invalid_argument: foundry.job_release: takes a job" },
        .{ "foundry.asset_acquire_poll(foundry.job_start('demo:scripts.double', 'a', 1))", "argument 1 must be an asset request" },
        .{ "foundry.import('demo:scripts.double')", "contract: foundry.import: may be called only while a file loads" },
    };
    inline for (cases) |case| {
        Pool.reset();
        Host.module("demo:scripts.double", double);
        Host.module("demo:scripts.empty", "");
        Host.module("demo:scripts.binary", "\x1bLua");
        var package: Package = undefined;
        try package.start(case[0]);
        defer package.deinit();
        try package.ready();
        package.tick();
        try testing.expectEqual(script.Status.faulted, package.slot.status);
        if (!Host.logged(case[1])) std.debug.print("{s}\n", .{Host.lastLog()});
        try testing.expect(Host.logged(case[1]));
    }
    // Before there is a tick there is nobody to start one for.
    inline for (.{ "foundry.job_start('demo:scripts.double', '', 1)", "foundry.job_poll(1)", "foundry.job_release(1)" }) |call| {
        Pool.reset();
        var package: Package = undefined;
        try package.startWith(gpa, "local job = " ++ call ++ " return {}");
        defer package.deinit();
        try testing.expect(Host.logged("may be called only in setup, update or frame"));
    }
    Pool.reset();
}

// A pool with no threads runs a job where it is started, inside the tick of the VM that asked for it.
test "a job that runs within its starter's tick leaves the starter's keys where they were" {
    Pool.reset();
    defer Pool.reset();
    Host.module("demo:scripts.double", double);
    var package: Package = undefined;
    try package.start(
        \\local at, keys = {}, {}
        \\for i = 1, 300 do keys[i] = {} at[keys[i]] = i end
        \\assert(foundry.job_start("demo:scripts.double", "", 1))
        \\for i = 1, 300 do assert(at[keys[i]] == i) end
    );
    defer package.deinit();
    package.tick();
    try package.ready();
    try testing.expectEqual(@as(usize, 1), Pool.started);
}

test "a limit and a refusal are answers, and no memory is not" {
    Pool.reset();
    defer Pool.reset();
    Host.module("demo:scripts.double", double);
    var package: Package = undefined;
    try package.start(
        \\local job, why = foundry.job_start("demo:scripts.double", "", 1)
        \\if job ~= nil then own.job = job why = select(2, foundry.job_poll(job)) end
        \\foundry.log_write("info", tostring(why))
    );
    defer package.deinit();
    inline for (.{ .{ c.FOUNDRY_ERR_LIMIT, "limit" }, .{ c.FOUNDRY_ERR_REFUSED, "refused" }, .{ c.FOUNDRY_ERR_UNAVAILABLE, "unavailable" } }) |case| {
        Pool.start_answer = case[0];
        package.tick();
        try package.ready();
        try testing.expectEqualStrings(case[1], Host.lastLog());
    }
    try testing.expectEqual(@as(u32, 0), package.slot.made.count);
    // Asked for by the frame's own rule, a job for something seen is not a tick's to look at.
    Pool.start_answer = c.FOUNDRY_OK;
    Pool.poll_answer = c.FOUNDRY_ERR_REFUSED;
    package.tick();
    try testing.expectEqualStrings("refused", Host.lastLog());
    Pool.start_answer = c.FOUNDRY_ERR_OUT_OF_MEMORY;
    package.tick();
    try testing.expectEqual(script.Status.faulted, package.slot.status);
    try testing.expect(Host.logged("memory_limit: foundry.job_start"));
    try testing.expectEqual(@as(usize, 1), Pool.released);
}

test "a full ledger starts no job, and a host that runs none says so" {
    Pool.reset();
    defer Pool.reset();
    Host.module("demo:scripts.double", double);
    var package: Package = undefined;
    try package.start(
        \\local job, why = foundry.job_start("demo:scripts.double", "", 1)
        \\foundry.log_write("info", tostring(why))
    );
    defer package.deinit();
    // Its first tick begins with a ledger of its own.
    package.tick();
    try testing.expectEqual(@as(usize, 1), Pool.started);
    const made = &package.slot.made;
    made.count = c.FOUNDRY_SCRIPT_MAX_MADE;
    for (&made.things) |*thing| thing.* = .{ .kind = c.SCRIPT_MADE_JOB, .extra = 0, .bits = 1 };
    package.tick();
    try testing.expectEqualStrings("limit", Host.lastLog());
    try testing.expectEqual(@as(usize, 1), Pool.started);
    made.count = 0;
    Host.more = &struct {
        fn none(table: *c.FoundryApi_v10) void {
            Pool.add(table);
            table.job_start = null;
        }
    }.none;
    var without: Package = undefined;
    without.ticks = 0;
    without.manager = try script.Manager.init(gpa, &Host.getApi, .{});
    defer without.manager.deinit();
    without.slot = try without.manager.add(Host.publish("demo:other", "demo:scripts.other", Package.body(
        \\local job, why = foundry.job_start("demo:scripts.double", "", 1)
        \\foundry.log_write("info", tostring(why))
    ), 3));
    without.manager.activateAll();
    without.tick();
    try testing.expectEqualStrings("unavailable", Host.lastLog());
}

test "bytes in and out are paid for from the tick's instructions" {
    Pool.reset();
    defer Pool.reset();
    Pool.ready = true;
    Host.module("demo:scripts.same", "return function(given) return given end");
    var package: Package = undefined;
    // Each poll of a whole MiB is 16,384 instructions of a tick's 100,000.
    try package.start(
        \\if own.job == nil then own.job = foundry.job_start("demo:scripts.same", string.pack("c1048576", "z"), 1) return end
        \\local bytes
        \\for i = 1, 5 do bytes = select(2, foundry.job_poll(own.job)) end
        \\foundry.log_write("info", tostring(#bytes))
        \\if step.tick == 2 then foundry.job_poll(own.job) foundry.job_poll(own.job) end
    );
    defer package.deinit();
    package.tick();
    package.tick();
    try package.ready();
    try testing.expectEqualStrings("1048576", Host.lastLog());
    package.tick();
    try testing.expectEqual(script.Status.faulted, package.slot.status);
    try testing.expect(Host.logged("instruction_limit"));

    // And starting one as much.
    Pool.reset();
    Host.module("demo:scripts.same", "return function(given) return given end");
    var starting: Package = undefined;
    try starting.start("local z = string.pack('c1048576', 'z') for i = 1, 6 do foundry.job_release(foundry.job_start('demo:scripts.same', z, 1)) end");
    defer starting.deinit();
    starting.tick();
    try testing.expect(Host.logged("instruction_limit"));
    try testing.expectEqual(@as(usize, 5), Pool.started);
}

test "a stop, a reload and a load end what jobs and requests a script had" {
    Pool.reset();
    defer Pool.reset();
    Host.module("demo:scripts.double", double);
    const text = comptime Package.body(
        \\if own.job == nil then
        \\    own.job = foundry.job_start("demo:scripts.double", "", 9)
        \\    own.request = foundry.asset_acquire_start("demo:sound", 9)
        \\end
        \\if state.stop then error("stop") end
    );
    var package: Package = undefined;
    try package.startWith(gpa, text);
    defer package.deinit();
    package.tick();
    try package.ready();
    try testing.expectEqual(@as(u32, 2), package.slot.made.count);

    Host.edit("demo:scripts.main", text ++ " ");
    try testing.expectEqual(script.Reload.reloaded, package.manager.pollReload().outcome);
    package.tick();
    try testing.expectEqual([3]usize{ 1, 1, 2 }, .{ Pool.released, Pool.requests_ended, Pool.started });

    const saved = (try package.manager.saveState(package.slot)).?;
    defer gpa.free(saved.bytes);
    try testing.expectEqual(script.Loaded.restored, package.manager.loadState(package.slot, saved.version, saved.bytes));
    package.tick();
    try testing.expectEqual([3]usize{ 2, 2, 3 }, .{ Pool.released, Pool.requests_ended, Pool.started });

    Host.edit("demo:scripts.main", Package.body("error('stop')"));
    try testing.expectEqual(script.Reload.reloaded, package.manager.pollReload().outcome);
    package.tick();
    try testing.expectEqual([3]usize{ 3, 3, 3 }, .{ Pool.released, Pool.requests_ended, Pool.started });
    try testing.expectEqual(@as(u32, 0), package.slot.made.count);
}

test "an asset asked for ahead is given back once, whether its request is ended or left" {
    Pool.reset();
    defer Pool.reset();
    var package: Package = undefined;
    try package.start(
        \\if own.request == nil then own.request = foundry.asset_acquire_start("demo:sound", 2) end
        \\local status = foundry.asset_acquire_poll(own.request)
        \\foundry.log_write("info", status.state .. " " .. status.result .. " " .. type(status.asset))
        \\if step.tick == 3 then foundry.asset_acquire_release(own.request) error("stop") end
    );
    defer package.deinit();
    package.tick();
    try testing.expectEqualStrings("pending ok nil", Host.lastLog());
    try testing.expectEqual(@as(u32, 1), package.slot.made.count);
    Pool.asset_state = c.FOUNDRY_WORK_SUCCEEDED;
    package.tick();
    try testing.expectEqualStrings("succeeded ok userdata", Host.lastLog());
    // The request, and what it brought. Asking again brings no more.
    try testing.expectEqual(@as(u32, 2), package.slot.made.count);
    package.tick();
    try testing.expectEqual(@as(u32, 2), package.slot.made.count);
    package.tick();
    try testing.expectEqual(script.Status.faulted, package.slot.status);
    try testing.expectEqual([2]usize{ 1, 1 }, .{ Pool.requests_ended, Pool.assets_given_back });
    try testing.expectEqual(@as(u32, 0), package.slot.made.count);

    // Left alone, both go; and one that failed says as what.
    Pool.reset();
    var left: Package = undefined;
    try left.start(
        \\own.request = foundry.asset_acquire_start("demo:sound", 2)
        \\local status = foundry.asset_acquire_poll(own.request)
        \\foundry.log_write("info", status.state .. " " .. status.result)
        \\error("stop")
    );
    defer left.deinit();
    Pool.asset_state = c.FOUNDRY_WORK_FAILED;
    left.tick();
    try testing.expect(Host.logged("failed not_found"));
    try testing.expectEqual([2]usize{ 1, 0 }, .{ Pool.requests_ended, Pool.assets_given_back });
}

test "a job's module reloads with its package, and a broken one refuses the reload" {
    Pool.reset();
    defer Pool.reset();
    Pool.ready = true;
    Host.module("lib:scripts.double", double);
    var package: Package = undefined;
    // A new job each tick, of a library's module.
    const update =
        \\local job = foundry.job_start("lib:scripts.double", "ab", 1)
        \\foundry.log_write("info", select(2, foundry.job_poll(job)))
        \\foundry.job_release(job)
    ;
    try package.start(update);
    defer package.deinit();
    const poll = struct {
        fn poll(p: *Package, want: script.Reload) !void {
            try testing.expectEqual(want, p.manager.pollReload().outcome);
            try testing.expectEqual(script.Reload.idle, p.manager.pollReload().outcome);
        }
    }.poll;
    // Not watched until a job has asked for it.
    try poll(&package, .idle);
    package.tick();
    try testing.expectEqualStrings("abab", Host.lastLog());

    Host.edit("lib:scripts.double", "return function(");
    // Until the package is replaced, its jobs run the text they had.
    package.tick();
    try testing.expectEqualStrings("abab", Host.lastLog());
    try poll(&package, .refused);
    try testing.expect(Host.logged("demo:mod / lib:scripts.double:1 — load, tick 0: syntax"));
    package.tick();
    try testing.expectEqualStrings("abab", Host.lastLog());
    Host.edit("lib:scripts.double", "return function(given) return 'new' .. given end");
    try poll(&package, .reloaded);
    package.tick();
    try testing.expectEqualStrings("newab", Host.lastLog());
    try testing.expectEqual(@as(i32, 1), Host.refs("lib:scripts.double"));
    Pool.started = 0;

    // One that content has lost does not hold up a reload.
    Host.lose("lib:scripts.double");
    Host.edit("demo:scripts.main", comptime Package.body("") ++ " ");
    try poll(&package, .reloaded);
    package.tick();
    try package.ready();
}

test "a module that only a frame's jobs run is watched as well" {
    Pool.reset();
    defer Pool.reset();
    Pool.ready = true;
    Host.module("demo:scripts.double", double);
    var package: Package = undefined;
    try package.startWith(gpa,
        \\return { state_version = 1, init = function() return {} end, update = function() end, frame = function(state, frame, own, view)
        \\    if view.job == nil then view.job = foundry.job_start("demo:scripts.double", "ab", 0) end
        \\    foundry.log_write("info", select(2, foundry.job_poll(view.job)))
        \\end }
    );
    defer package.deinit();
    package.tick();
    Host.frame(0);
    try package.ready();
    try testing.expectEqualStrings("abab", Host.lastLog());
    Host.edit("demo:scripts.double", "return function() return 'new' end");
    try testing.expectEqual(script.Reload.reloaded, package.manager.pollReload().outcome);
    package.tick();
    Host.frame(0);
    try testing.expectEqualStrings("new", Host.lastLog());
}

test "a job's module that was missing is looked for again when content changes" {
    Pool.reset();
    defer Pool.reset();
    Pool.ready = true;
    var package: Package = undefined;
    try package.start(polling);
    defer package.deinit();
    package.tick();
    try testing.expectEqual(script.Status.faulted, package.slot.status);
    try testing.expectEqual(script.Reload.idle, package.manager.pollReload().outcome);
    Host.module("demo:scripts.double", double);
    try testing.expectEqual(script.Reload.reloaded, package.manager.pollReload().outcome);
    package.tick();
    try testing.expectEqualStrings("succeeded abab", Host.lastLog());
}

test "memory refused at every allocation of a job's calls leaves nothing behind" {
    var fail: usize = 0;
    var done = false;
    while (!done) : (fail += 1) {
        Pool.reset();
        Pool.ready = true;
        Host.module("demo:scripts.double", double);
        var package: Package = undefined;
        try package.startWith(gpa, comptime Package.body(polling ++ "\nif step.tick == 1 then foundry.job_release(own.job) end"));
        // Only from here: making the VM is other tests' to refuse, and has thousands of places to.
        package.slot.runtime.failAfterAllocations(fail);
        for (0..2) |_| package.tick();
        done = package.slot.status == .ready;
        if (done) {
            try package.ready();
            try testing.expectEqualStrings("succeeded abab", Host.lastLog());
        } else try testing.expectEqual(script.Status.faulted, package.slot.status);
        // Whatever stopped it, each job that was started has been let go.
        try testing.expectEqual(Pool.started, Pool.released);
        package.deinit();
        try testing.expectEqual(@as(i32, 0), Host.refs("demo:scripts.double"));
    }
    Pool.reset();
    try testing.expect(fail > 10);
}
