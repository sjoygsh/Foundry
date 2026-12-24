//! M49 Step 11's exit (`docs/design/lua-3d.md` §16): a tick sees a Lua job's answer on exactly the tick
//! it was wanted for, whatever order the jobs finish in, and nothing of a job outlives its script.
//!
//! What a job may do and how it fails is `engine/src/script/job_tests.zig`'s.

const std = @import("std");
const abi = @import("abi");
const core = @import("core");
const whole = @import("script_whole.zig");

const testing = std.testing;
const gpa = testing.allocator;
const Scripted = whole.Scripted;
const File = Scripted.File;

const modules = [_]File{
    .{ .name = "demo:scripts.sum", .text =
    \\return function(given)
    \\    local total = 0
    \\    for i = 1, #given do total = total + string.byte(given, i) * i end
    \\    return string.pack("<d", math.sin(total)) .. given
    \\end
    },
    .{ .name = "demo:scripts.fails", .text = "return function(given) error('no ' .. given) end" },
    .{ .name = "demo:scripts.fills", .text = "return function() local t = {} while true do t[#t + 1] = {} end end" },
    .{ .name = "demo:scripts.spins", .text = "return function() while true do end end" },
};

/// Room for more jobs than a mod has by default.
const roomy: abi.PolicySource = .{ .of = &struct {
    fn of(_: ?*anyopaque, _: core.ContentId) abi.Policy {
        return .{ .grants = .initFull(), .limits = .{ .jobs = 16, .job_bytes = 256 << 20 } };
    }
}.of };

/// Each round starts four jobs on one tick, wanted on the four after it, and writes down what it sees
/// on each: so the state at the end of a round says when every answer came.
const rounds =
    \\local kinds = { "demo:scripts.sum", "demo:scripts.fails", "demo:scripts.fills", "demo:scripts.sum" }
    \\return {
    \\    state_version = 1,
    \\    init = function() return { at = 0, seen = "" } end,
    \\    update = function(state, step, own)
    \\        if state.at == 0 then
    \\            state.seen, own.jobs = "", {}
    \\            for i = 1, 4 do own.jobs[i] = assert(foundry.job_start(kinds[i], "bytes " .. tostring(i), i)) end
    \\        end
    \\        for i = 1, 4 do
    \\            if own.jobs[i] then
    \\                local status, bytes = foundry.job_poll(own.jobs[i])
    \\                assert((status == "pending") == (state.at < i))
    \\                state.seen = state.seen .. tostring(state.at) .. status .. (bytes or "")
    \\                -- One tick more, and it is done with.
    \\                if state.at > i then
    \\                    foundry.job_release(own.jobs[i])
    \\                    own.jobs[i] = nil
    \\                end
    \\            end
    \\        end
    \\        state.at = (state.at + 1) % 6
    \\    end,
    \\}
;

/// A round's hash, with nothing done to the jobs but what `between` does after each tick.
fn round(s: *Scripted, context: anytype, comptime between: fn (@TypeOf(context), usize) void) !u64 {
    for (0..6) |tick| {
        try s.run(1);
        between(context, tick);
    }
    return s.stateHash();
}

test "a tick sees each answer on the tick it was wanted, in every order the jobs can finish" {
    var s: Scripted = undefined;
    try s.initWith(rounds, &modules, roomy);
    defer s.deinit();
    const pool = s.w.host.tasks;
    const nothing = struct {
        fn between(_: void, _: usize) void {}
    }.between;

    // As they are started, which is the soonest there is.
    s.w.host.tasks = core.tasks.immediate;
    const expected = try round(&s, {}, nothing);
    try testing.expectEqual(expected, try round(&s, {}, nothing));

    // Each of the 24 orders, with so many of them finished before each tick. None is as late as there is:
    // every tick then finishes its own.
    var manual: core.tasks.Manual = try .init(gpa, 8);
    defer manual.deinit();
    defer manual.runAll();
    const Order = struct {
        manual: *core.tasks.Manual,
        order: [4]u8,
        each: usize,
        /// Which jobs are still held, in the order they are held in.
        held: [4]u8 = .{ 0, 1, 2, 3 },
        next: usize = 0,

        fn between(self: *@This(), tick: usize) void {
            // The one due next was finished by the tick itself, if nothing had finished it.
            var left = self.each;
            while (left != 0 and self.next < 4) : (self.next += 1) {
                const at = self.place(self.order[self.next], tick) orelse continue;
                self.manual.runAt(at);
                self.held[self.order[self.next]] = 0xff;
                left -= 1;
            }
            // Due on the next tick, and finished there.
            if (tick < 4) self.held[tick] = 0xff;
        }

        fn place(self: *@This(), job: u8, tick: usize) ?u32 {
            if (job < tick or self.held[job] == 0xff) return null;
            var at: u32 = 0;
            for (self.held[tick..job]) |other| at += @intFromBool(other != 0xff);
            return at;
        }
    };
    s.w.host.tasks = manual.tasks();
    var count: usize = 0;
    for (0..256) |code| {
        const order: [4]u8 = .{ @truncate(code & 3), @truncate(code >> 2 & 3), @truncate(code >> 4 & 3), @truncate(code >> 6) };
        var in: u4 = 0;
        for (order) |job| in |= @as(u4, 1) << @intCast(job);
        if (in != 0xf) continue;
        for (0..5) |each| {
            var state: Order = .{ .manual = &manual, .order = order, .each = each };
            try testing.expectEqual(expected, try round(&s, &state, Order.between));
            try testing.expectEqual(@as(u32, 0), manual.pending());
            count += 1;
        }
    }
    try testing.expectEqual(@as(usize, 24 * 5), count);

    // A queue with no room, and one with room for one: the rest wait for their tick.
    for (0..2) |room| {
        var small: core.tasks.Manual = try .init(gpa, @intCast(room));
        defer small.deinit();
        defer small.runAll();
        s.w.host.tasks = small.tasks();
        try testing.expectEqual(expected, try round(&s, {}, nothing));
    }
    // And real threads.
    s.w.host.tasks = pool;
    for (0..20) |_| try testing.expectEqual(expected, try round(&s, {}, nothing));
}

/// Holds each job on its own thread until as many as it waits for are there.
const Together = struct {
    pool: core.Tasks,
    wanted: u32,
    here: std.atomic.Value(u32) = .init(0),
    alone: std.atomic.Value(bool) = .init(false),
    tasks: [4]core.tasks.Task = undefined,
    slots: [4]Slot = undefined,
    count: usize = 0,

    const Slot = struct { all: *Together, index: usize };
    const vtable: core.Tasks.VTable = .{ .start = start, .wait = wait, .finish = finish };

    fn of(ptr: *anyopaque) *Together {
        return @ptrCast(@alignCast(ptr));
    }

    fn start(ptr: *anyopaque, task: core.tasks.Task, done: *core.tasks.Done) core.tasks.StartError!void {
        const self = of(ptr);
        const slot = &self.slots[self.count];
        slot.* = .{ .all = self, .index = self.count };
        self.tasks[self.count] = task;
        try self.pool.start(.{ .context = slot, .call = run }, done);
        self.count += 1;
    }

    fn run(erased: *anyopaque) void {
        const slot: *Slot = @ptrCast(@alignCast(erased));
        const self = slot.all;
        _ = self.here.fetchAdd(1, .acq_rel);
        var turns: usize = 0;
        while (self.here.load(.acquire) < self.wanted) : (turns += 1) {
            if (turns == 1 << 24) {
                self.alone.store(true, .release);
                break;
            }
            std.Thread.yield() catch {};
        }
        self.tasks[slot.index].call(self.tasks[slot.index].context);
    }

    fn wait(ptr: *anyopaque) void {
        of(ptr).pool.wait();
    }

    fn finish(ptr: *anyopaque, done: *core.tasks.Done) void {
        of(ptr).pool.finish(done);
    }
};

test "two jobs run at once, each in a VM of its own" {
    // Each makes and drops thousands of things, and says what it came to.
    const work: File = .{ .name = "demo:scripts.work", .text =
        \\shared = (shared or 0) + 1
        \\return function(given)
        \\    local seed, total, names = string.unpack("<i", given), 0, {}
        \\    for i = 1, 20000 do
        \\        seed = (seed * 1103515245 + 12345) % 2147483648
        \\        local name = "n" .. tostring(seed % 500 + 0.5)
        \\        names[name] = { (names[name] or { 0 })[1] + 1, function() return seed end }
        \\        total = (total * 31 + names[name][1] + names[name][2]() % 7) % 1000003
        \\    end
        \\    return tostring(shared) .. " " .. tostring(total)
        \\end
    };
    var s: Scripted = undefined;
    try s.initWith(
        \\return {
        \\    state_version = 1,
        \\    init = function() return { seen = "" } end,
        \\    update = function(state, step, own)
        \\        if own.jobs == nil then
        \\            own.jobs = {}
        \\            for i = 1, 2 do own.jobs[i] = foundry.job_start("demo:scripts.work", string.pack("<i", i), 4) end
        \\        end
        \\        for i = 1, 2 do state.seen = state.seen .. foundry.job_poll(own.jobs[i]) .. (select(2, foundry.job_poll(own.jobs[i])) or "") .. ";" end
        \\    end,
        \\}
    , &.{work}, null);
    defer s.deinit();

    const Once = struct {
        fn run(scripted: *Scripted, tasks: core.Tasks) !u64 {
            scripted.w.host.tasks = tasks;
            try scripted.run(5);
            return scripted.stateHash();
        }
    };
    const pool = s.w.host.tasks.?;
    const start = try s.save();
    var from = start;
    defer from.deinit();
    const expected = try Once.run(&s, core.tasks.immediate);
    for (0..8) |_| {
        try s.load(&from);
        var both: Together = .{ .pool = pool, .wanted = 2 };
        try testing.expectEqual(expected, try Once.run(&s, .{ .ptr = &both, .vtable = &Together.vtable }));
        try testing.expect(!both.alone.load(.acquire));
        try testing.expectEqual(@as(usize, 2), both.count);
        s.w.host.tasks = pool;
    }
}

test "a job that never ends is ended, on its tick" {
    var s: Scripted = undefined;
    try s.initWith(
        \\return {
        \\    state_version = 1,
        \\    init = function() return { at = 0 } end,
        \\    update = function(state, step, own)
        \\        if state.at == 0 then own.job = foundry.job_start("demo:scripts.spins", "", 3) end
        \\        local status, why = foundry.job_poll(own.job)
        \\        if state.at < 3 then assert(status == "pending" and why == nil)
        \\        else assert(status == "failed" and why == "instruction_limit: demo:scripts.spins: a job may run 10000000 instructions") end
        \\        state.at = state.at + 1
        \\        if state.at == 5 then own.last = foundry.job_start("demo:scripts.spins", "", 90) end
        \\    end,
        \\}
    , &modules, null);
    // The last is still running when all of it is taken down.
    defer s.deinit();
    try s.run(5);
}

/// Asks once for what `setup` finds unanswered, as a script does that wants its answer after a load.
const asking =
    \\return {
    \\    state_version = 1,
    \\    init = function() return { at = 0, wanted = nil, answer = "" } end,
    \\    setup = function(state, own) if state.wanted then own.job = foundry.job_start("demo:scripts.sum", "x", math.max(state.wanted - state.at - 1, 1)) end end,
    \\    update = function(state, step, own)
    \\        state.at = state.at + 1
    \\        if state.at == 1 then
    \\            state.wanted = 6
    \\            own.job = foundry.job_start("demo:scripts.sum", "x", 5)
    \\        end
    \\        if state.wanted then
    \\            local status, bytes = foundry.job_poll(own.job)
    \\            if status ~= "pending" then state.wanted, state.answer = nil, tostring(state.at) .. status .. bytes end
    \\        end
    \\    end,
    \\}
;

test "a load and a reload with a job on its way let it go and ask again" {
    const Step = enum { nothing, load, reload };
    for ([_]Step{ .nothing, .load, .reload }) |step| {
        // Held until the end, and on real threads.
        for ([_]bool{ true, false }) |hold| {
            var s: Scripted = undefined;
            try s.initWith(asking, &modules, null);
            defer s.deinit();
            var manual: core.tasks.Manual = try .init(gpa, 8);
            defer manual.deinit();
            defer manual.runAll();
            const pool = s.w.host.tasks;
            defer s.w.host.tasks = pool;
            if (hold) s.w.host.tasks = manual.tasks();

            try s.run(2);
            var saved = try s.save();
            defer saved.deinit();
            try testing.expectEqual(@as(u64, 1), s.used(.jobs));
            switch (step) {
                .nothing => {},
                .load => try s.load(&saved),
                .reload => try s.edit(asking ++ " "),
            }
            // The old one keeps its place until its tick, and the new one, which `setup` asks for in the
            // next, has its own.
            try testing.expectEqual(@as(u64, 1), s.used(.jobs));
            try s.run(1);
            try testing.expectEqual(@as(u64, if (step == .nothing) 1 else 2), s.used(.jobs));
            try s.run(3);
            const state = (try s.manager.saveState(s.slot)).?;
            defer gpa.free(state.bytes);
            try testing.expect(std.mem.indexOf(u8, state.bytes, "6succeeded") != null);
            try testing.expectEqual(@as(u64, 1), s.used(.jobs));

            // Stopped with another on its way, nothing of it is left once its tick has passed.
            try s.edit(
                \\return { state_version = 1, init = function() return {} end, update = function(state, step, own)
                \\    if own.job then error("stop") end
                \\    own.job = foundry.job_start("demo:scripts.sum", "x", 2)
                \\end }
            );
            try s.run(1);
            try testing.expectEqual(@as(u64, 1), s.used(.jobs));
            try s.w.frame();
            try testing.expect(s.slot.status == .faulted);
            for (0..3) |_| try s.w.frame();
            try s.expectNothing();
        }
    }
}

test "a mod has room for three jobs, and one let go keeps its place until its tick" {
    var s: Scripted = undefined;
    try s.initWith(
        \\local function start(after) return foundry.job_start("demo:scripts.sum", "x", after) end
        \\return {
        \\    state_version = 1,
        \\    init = function() return { at = 0 } end,
        \\    update = function(state, step, own)
        \\        state.at = state.at + 1
        \\        if state.at == 1 then
        \\            own.jobs = { start(3), start(3), start(1) }
        \\            assert(#own.jobs == 3)
        \\            local job, why = start(1)
        \\            assert(job == nil and why == "limit")
        \\            for i = 1, 3 do foundry.job_release(own.jobs[i]) end
        \\        end
        \\        -- Whenever the threads finished them, one place is free on the second tick and all on the fourth.
        \\        local free, held = 0, {}
        \\        for i = 1, 4 do
        \\            held[i] = start(9)
        \\            if held[i] then free = free + 1 end
        \\        end
        \\        assert(free == ({ 0, 1, 0, 2 })[state.at])
        \\        for i = 1, free do foundry.job_release(held[i]) end
        \\    end,
        \\}
    , &modules, null);
    defer s.deinit();
    // The second tick's is wanted on the eleventh, and holds the place it was given until then.
    try s.run(4);
}

test "a job for what is seen is polled in a frame, and is not a tick's to look at" {
    var s: Scripted = undefined;
    try s.initWith(
        \\return {
        \\    state_version = 1,
        \\    init = function() return { at = 0 } end,
        \\    update = function(state, step, own)
        \\        state.at = state.at + 1
        \\        own.job = own.job or foundry.job_start("demo:scripts.sum", "x", 0)
        \\        local status, why = foundry.job_poll(own.job)
        \\        assert(status == nil and why == "refused")
        \\    end,
        \\    frame = function(state, frame, own, view)
        \\        view.job = view.job or foundry.job_start("demo:scripts.sum", "x", 0)
        \\        local status, bytes = foundry.job_poll(view.job)
        \\        if state.at == 1 then assert(status == "pending") end
        \\        if state.at == 3 then assert(status == "succeeded" and string.sub(bytes, 9) == "x") end
        \\    end,
        \\}
    , &modules, null);
    defer s.deinit();
    var manual: core.tasks.Manual = try .init(gpa, 8);
    defer manual.deinit();
    defer manual.runAll();
    const pool = s.w.host.tasks;
    defer s.w.host.tasks = pool;
    s.w.host.tasks = manual.tasks();
    try s.run(1);
    manual.runAll();
    try s.run(3);
}

test "an asset asked for ahead comes on its tick, and is let go with its script" {
    var s: Scripted = undefined;
    try s.init(
        \\return {
        \\    state_version = 1,
        \\    init = function() return { at = 0 } end,
        \\    update = function(state, step, own)
        \\        if state.at == 0 then
        \\            own.request = assert(foundry.asset_acquire_start("demo:sound.hum", 2))
        \\            own.none = foundry.asset_acquire_start("demo:sound.none", 2)
        \\        end
        \\        local now = foundry.asset_acquire_poll(own.request)
        \\        assert((now.state == "pending") == (state.at < 2))
        \\        if state.at == 2 then
        \\            assert(now.state == "succeeded" and now.asset)
        \\            own.sound = now.asset
        \\            foundry.asset_acquire_release(own.request)
        \\            own.request = foundry.asset_acquire_start("demo:sound.hum", 1)
        \\            state.at = 0
        \\            error("stop")
        \\        end
        \\        state.at = state.at + 1
        \\    end,
        \\}
    , null);
    defer s.deinit();
    try s.run(2);
    try s.w.frame();
    try testing.expect(s.slot.status == .faulted);
    try testing.expect(std.mem.indexOf(u8, std.mem.sliceTo(&s.slot.message_buf, 0), "stop") != null);
    for (0..2) |_| try s.w.frame();
    try s.expectNothing();
}
