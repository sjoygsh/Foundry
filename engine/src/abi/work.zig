//! Work a mod starts and collects later: jobs, and assets asked for without waiting
//! (`docs/design/public-api-v10.md` §4.1, §4.2; ADR-0106).
//!
//! **When a result may be seen is chosen as the work starts,** never by when it finished. Work for
//! presentation (`due` zero) is seen as soon as it is done, and a system may not look. Work for a
//! tick is pending until `advance` begins exactly that tick, which waits for it if it must.
//!
//! **A tick is one `Host.pump`,** counted here rather than taken from the host's own tick number:
//! loading a save can move that number either way, and would strand what was in flight.
//!
//! **A job's thread reaches nothing.** `inJob` is what makes `Host.current` answer null there, so
//! every call of every version refuses through the check it already has.
//!
//! Everything here runs on the main thread except `Job.run`, which touches its own `Job` alone.

const std = @import("std");
const asset = @import("asset");
const core = @import("core");

const calls_asset = @import("calls_asset.zig");
const types = @import("types.zig");
const work_types = @import("work_types.zig");

const Allocator = std.mem.Allocator;
const Mod = types.Mod;
const Result = types.Result;
const log = core.log.scoped(.abi);

/// Jobs and asset requests alive at once, every consumer's together. Each consumer's own limit
/// is far below it (`policy.Limits.jobs`).
pub const max_work: u32 = 256;

/// What both buffers are aligned to, which is enough for any C type a mod would put in them.
pub const alignment: std.mem.Alignment = .@"16";

threadlocal var in_job: bool = false;

/// Whether the calling thread is running a mod's job.
pub fn inJob() bool {
    return in_job;
}

/// On the heap, because a pool thread holds a pointer to it.
const Job = struct {
    run_fn: work_types.JobFn,
    input: []align(16) u8,
    output: []align(16) u8,
    code: i32 = 0,
    started: bool = false,
    done: core.tasks.Done = .{},

    fn run(erased: *anyopaque) void {
        const self: *Job = @ptrCast(@alignCast(erased));
        // Restored, not cleared: `immediate` runs this on a thread that has other things to do.
        const outer = in_job;
        in_job = true;
        defer in_job = outer;
        // What a job leaves unwritten must read the same every time. Megabytes of it are a job's work and
        // not a tick's.
        @memset(self.output, 0);
        self.code = self.run_fn(pointer(self.input), self.input.len, @constCast(pointer(self.output)), self.output.len);
    }

    fn pointer(bytes: []align(16) u8) ?*const anyopaque {
        return if (bytes.len == 0) null else bytes.ptr;
    }

    fn destroy(self: *Job, gpa: Allocator) void {
        giveBack(gpa, self.input);
        giveBack(gpa, self.output);
        gpa.destroy(self);
    }

    /// As `alignedAlloc` and `free`, which in a safe build also write over every byte of both buffers, on
    /// the main thread: milliseconds of a tick for a job with megabytes.
    fn take(gpa: Allocator, len: usize) Allocator.Error![]align(16) u8 {
        if (len == 0) return &.{};
        const bytes = gpa.rawAlloc(len, alignment, @returnAddress()) orelse return error.OutOfMemory;
        return @alignCast(bytes[0..len]);
    }

    fn giveBack(gpa: Allocator, bytes: []align(16) u8) void {
        if (bytes.len != 0) gpa.rawFree(bytes, alignment, @returnAddress());
    }
};

pub const State = enum { pending, succeeded, failed };

pub const Slot = struct {
    generation: u32 = 0,
    active: bool = false,
    /// Released while unfinished. Its handle is dead; the slot and its bytes still count.
    abandoned: bool = false,
    owner: Mod = .none,
    /// The tick that first sees the result, or zero for presentation.
    due: u64 = 0,
    state: State = .pending,
    result: Result = .ok,
    of: union(enum) {
        job: *Job,
        request: struct {
            handle: asset.AssetHandle,
            /// The reference has been handed to the mod, and is its own to release.
            taken: bool = false,
        },
    } = undefined,

    fn settle(self: *Slot, result: Result) void {
        self.result = result;
        self.state = if (result == .ok) .succeeded else .failed;
    }

    fn settleJob(self: *Slot) void {
        const code = self.of.job.code;
        self.settle(Result.fromCode(code) orelse unknown: {
            log.warn("a job answered {d}, which is no result code", .{code});
            break :unknown .internal;
        });
    }
};

pub const Kind = enum { job, request };

pub const Work = struct {
    slots: [max_work]Slot = @splat(.{}),
    ticks: u64 = 0,
    /// Waits the application's own client caused. A mod's are in its `ModSlot`.
    client_waits: u64 = 0,

    pub const Use = struct { count: u64 = 0, bytes: u64 = 0 };

    pub fn used(self: *const Work, who: Mod) Use {
        var use: Use = .{};
        for (&self.slots) |*slot| {
            if (!slot.active or !slot.owner.eql(who)) continue;
            // Released before its tick, and still running on it: when it ends is a thread's.
            if (slot.abandoned and slot.due != 0 and slot.due <= self.ticks) continue;
            use.count += 1;
            if (slot.of == .job) use.bytes += slot.of.job.input.len + slot.of.job.output.len;
        }
        return use;
    }

    /// The slot a handle names: active, not abandoned, and the kind asked for.
    pub fn find(self: *Work, bits: u64, kind: Kind) ?*Slot {
        const handle: core.Handle(Slot) = .fromBits(bits);
        if (handle.index >= max_work) return null;
        const slot = &self.slots[handle.index];
        if (!slot.active or slot.abandoned or slot.generation != handle.generation) return null;
        return if (std.meta.activeTag(slot.of) == @as(std.meta.Tag(@TypeOf(slot.of)), switch (kind) {
            .job => .job,
            .request => .request,
        })) slot else null;
    }

    fn open(self: *Work, owner: Mod, after_ticks: u32) ?u32 {
        for (&self.slots, 0..) |*slot, i| {
            if (slot.active) continue;
            const generation = if (slot.generation +% 1 == 0) 1 else slot.generation +% 1;
            slot.* = .{
                .generation = generation,
                .active = true,
                .owner = owner,
                .due = if (after_ticks == 0) 0 else self.ticks + after_ticks,
            };
            return @intCast(i);
        }
        return null;
    }

    fn bitsOf(self: *const Work, index: u32) u64 {
        return (core.Handle(Slot){ .index = index, .generation = self.slots[index].generation }).bits();
    }

    fn close(slot: *Slot) void {
        slot.active = false;
        slot.abandoned = false;
        slot.of = undefined;
    }

    pub const StartError = error{ Limit, OutOfMemory };

    /// The caller has checked the limits and that a non-empty input has a pointer.
    pub fn startJob(self: *Work, gpa: Allocator, tasks: core.Tasks, owner: Mod, desc: work_types.JobDesc) StartError!u64 {
        const input_len = std.math.cast(usize, desc.input_size) orelse return error.OutOfMemory;
        const output_len = std.math.cast(usize, desc.output_size) orelse return error.OutOfMemory;
        const input = try Job.take(gpa, input_len);
        errdefer Job.giveBack(gpa, input);
        if (input_len != 0) @memcpy(input, @as([*]const u8, @ptrCast(desc.input.?))[0..input_len]);
        const output = try Job.take(gpa, output_len);
        errdefer Job.giveBack(gpa, output);
        const job = try gpa.create(Job);
        errdefer gpa.destroy(job);
        job.* = .{ .run_fn = desc.run.?, .input = input, .output = output };

        const index = self.open(owner, desc.after_ticks) orelse return error.Limit;
        self.slots[index].of = .{ .job = job };
        begin(job, tasks);
        return self.bitsOf(index);
    }

    /// The caller has already requested `handle`, whose reference this takes.
    pub fn openRequest(self: *Work, owner: Mod, after_ticks: u32, handle: asset.AssetHandle) ?u64 {
        const index = self.open(owner, after_ticks) orelse return null;
        self.slots[index].of = .{ .request = .{ .handle = handle } };
        return self.bitsOf(index);
    }

    /// A full queue is not an error: the next `advance` or poll tries again, and a job still
    /// waiting at its tick is run there.
    fn begin(job: *Job, tasks: core.Tasks) void {
        if (job.started) return;
        tasks.start(.{ .context = job, .call = Job.run }, &job.done) catch return;
        job.started = true;
    }

    /// Returns when the job has run, here if no thread had begun it.
    fn complete(job: *Job, tasks: core.Tasks) void {
        if (job.started) return tasks.finish(&job.done);
        Job.run(job);
        job.started = true;
        job.done.set();
    }

    /// Brings presentation work up to date. A tick's own is `advance`'s alone to change.
    pub fn refresh(h: anytype, slot: *Slot) void {
        if (slot.state != .pending) return;
        switch (slot.of) {
            .job => |job| {
                if (h.tasks) |tasks| begin(job, tasks);
                if (slot.due == 0 and job.done.isSet()) slot.settleJob();
            },
            .request => |request| {
                if (slot.due != 0) return;
                const engine = h.engine orelse return;
                settleRequest(slot, engine.assets.state(request.handle));
            },
        }
    }

    fn settleRequest(slot: *Slot, state: ?asset.State) void {
        switch (state orelse return slot.settle(.not_found)) {
            .pending => {},
            .ready => slot.settle(.ok),
            .failed => |err| slot.settle(calls_asset.acquireFailure(err)),
        }
    }

    /// Begins the next tick: what is due is finished and becomes visible, in slot order.
    pub fn advance(self: *Work, h: anytype) void {
        self.ticks += 1;
        for (&self.slots) |*slot| {
            if (!slot.active) continue;
            const due_now = slot.due != 0 and slot.due <= self.ticks;
            switch (slot.of) {
                .job => |job| {
                    if (slot.abandoned) {
                        // A tick's keeps its place until its tick, so that when a thread
                        // finished never decides whether a system's next start is refused.
                        if (slot.due != 0 and !due_now) continue;
                        if (job.started and !job.done.isSet()) continue;
                        job.destroy(h.tasks_allocator.?);
                        close(slot);
                        continue;
                    }
                    if (slot.state != .pending) continue;
                    if (due_now) {
                        if (!job.done.isSet()) {
                            h.countWait(slot.owner, "job");
                            complete(job, h.tasks.?);
                        }
                        slot.settleJob();
                    } else refresh(h, slot);
                },
                .request => |request| {
                    if (!due_now or slot.state != .pending) continue;
                    const engine = h.engine orelse continue;
                    const state = engine.assets.state(request.handle);
                    if (state != null and state.? == .pending) {
                        h.countWait(slot.owner, "asset");
                        slot.settle(if (engine.assets.complete(engine.gpa, request.handle)) .ok else |err| calls_asset.acquireFailure(err));
                    } else settleRequest(slot, state);
                },
            }
        }
    }

    pub fn release(h: anytype, slot: *Slot) void {
        switch (slot.of) {
            .request => |request| {
                if (!request.taken) if (h.engine) |engine| engine.assets.release(request.handle);
                close(slot);
            },
            .job => |job| {
                if (slot.state == .pending) {
                    // Stale from here on, though the slot is still held.
                    slot.abandoned = true;
                    if (slot.due != 0 or (job.started and !job.done.isSet())) return;
                }
                job.destroy(h.tasks_allocator.?);
                close(slot);
            },
        }
    }

    /// Before a mod's shutdown runs: nothing of its may still be running in code it is about to
    /// take down.
    pub fn finishOwner(self: *Work, h: anytype, owner: Mod) void {
        for (&self.slots) |*slot| {
            if (!slot.active or !slot.owner.eql(owner) or slot.of != .job) continue;
            const job = slot.of.job;
            if (!job.started or job.done.isSet()) continue;
            log.info("waiting for a job of {s} to finish", .{h.modName(owner) orelse "the application"});
            h.tasks.?.finish(&job.done);
        }
    }

    /// Frees everything an owner has, or with null everything there is.
    pub fn releaseOwner(self: *Work, h: anytype, owner: ?Mod) void {
        for (&self.slots) |*slot| {
            if (!slot.active) continue;
            if (owner) |who| if (!slot.owner.eql(who)) continue;
            switch (slot.of) {
                .request => release(h, slot),
                .job => |job| {
                    if (job.started) h.tasks.?.finish(&job.done);
                    job.destroy(h.tasks_allocator.?);
                    close(slot);
                },
            }
        }
    }
};
