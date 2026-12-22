//! v10's jobs and asynchronous acquisition (`docs/design/public-api-v10.md` §4.1, §4.2,
//! ADR-0106). What they do is `work.zig`'s; this validates and answers.

const std = @import("std");

const calls_asset = @import("calls_asset.zig");
const calls_policy = @import("calls_policy.zig");
const types = @import("types.zig");
const work_mod = @import("work.zig");
const work_types = @import("work_types.zig");

const AssetRequest = work_types.AssetRequest;
const ContentId = types.ContentId;
const Job = work_types.Job;
const Mod = types.Mod;
const Result = types.Result;
const Work = work_mod.Work;

pub fn Of(comptime H: type) type {
    return struct {
        pub fn jobStart(self: Mod, desc: ?*const work_types.JobDesc, out: ?*Job) callconv(.c) Result {
            const given = desc orelse return .invalid_argument;
            const dst = out orelse return .invalid_argument;
            const h = H.current() orelse return .unavailable;
            const tasks = h.tasks orelse return .unavailable;
            const gpa = h.tasks_allocator orelse return .unavailable;
            const status = calls_policy.asker(h, self);
            if (status != .ok) return status;
            if (given.size != @sizeOf(work_types.JobDesc)) return .invalid_argument;
            if (given.run == null) return .invalid_argument;
            if (given.input == null and given.input_size != 0) return .invalid_argument;
            if (!h.hasRoom(self, .jobs, 1)) return .limit;
            if (!h.hasRoom(self, .job_bytes, given.input_size +| given.output_size)) return .limit;
            dst.* = .{ .bits = h.work.startJob(gpa, tasks, self, given.*) catch |err| return switch (err) {
                error.Limit => .limit,
                error.OutOfMemory => .out_of_memory,
            } };
            return .ok;
        }

        pub fn jobPoll(job: Job, out: ?*work_types.JobStatus) callconv(.c) Result {
            const dst = out orelse return .invalid_argument;
            const h = H.current() orelse return .unavailable;
            if (h.tasks == null) return .unavailable;
            if (dst.size != @sizeOf(work_types.JobStatus)) return .invalid_argument;
            const slot = switch (mine(h, job.bits, .job)) {
                .slot => |s| s,
                .refused => |result| return result,
            };
            if (slot.due == 0 and H.inSystem()) return .refused;
            Work.refresh(h, slot);
            dst.* = .{ .state = stateCode(slot.state), .result = @intFromEnum(slot.result) };
            if (slot.state == .succeeded) {
                const output = slot.of.job.output;
                if (output.len != 0) dst.output = output.ptr;
                dst.output_size = output.len;
            }
            return .ok;
        }

        pub fn jobRelease(job: Job) callconv(.c) Result {
            const h = H.current() orelse return .unavailable;
            if (h.tasks == null) return .unavailable;
            switch (mine(h, job.bits, .job)) {
                .slot => |slot| Work.release(h, slot),
                .refused => |result| return result,
            }
            return .ok;
        }

        pub fn assetAcquireStart(self: Mod, id: ContentId, after_ticks: u32, out: ?*AssetRequest) callconv(.c) Result {
            const dst = out orelse return .invalid_argument;
            const h = H.current() orelse return .unavailable;
            const engine = h.engine orelse return .unavailable;
            const status = calls_policy.asker(h, self);
            if (status != .ok) return status;
            if (id.isNone()) return .invalid_argument;
            if (!h.hasRoom(self, .jobs, 1)) return .limit;
            const handle = engine.assets.request(engine.gpa, id) catch |err| return calls_asset.acquireFailure(err);
            dst.* = .{ .bits = h.work.openRequest(self, after_ticks, handle) orelse {
                engine.assets.release(handle);
                return .limit;
            } };
            return .ok;
        }

        pub fn assetAcquirePoll(request: AssetRequest, out: ?*work_types.AssetStatus) callconv(.c) Result {
            const dst = out orelse return .invalid_argument;
            const h = H.current() orelse return .unavailable;
            if (h.engine == null) return .unavailable;
            if (dst.size != @sizeOf(work_types.AssetStatus)) return .invalid_argument;
            const slot = switch (mine(h, request.bits, .request)) {
                .slot => |s| s,
                .refused => |result| return result,
            };
            if (slot.due == 0 and H.inSystem()) return .refused;
            Work.refresh(h, slot);
            dst.* = .{ .state = stateCode(slot.state), .result = @intFromEnum(slot.result) };
            if (slot.state == .succeeded) {
                slot.of.request.taken = true;
                dst.asset = .wrap(slot.of.request.handle);
            }
            return .ok;
        }

        pub fn assetAcquireRelease(request: AssetRequest) callconv(.c) Result {
            const h = H.current() orelse return .unavailable;
            if (h.engine == null) return .unavailable;
            switch (mine(h, request.bits, .request)) {
                .slot => |slot| Work.release(h, slot),
                .refused => |result| return result,
            }
            return .ok;
        }

        const Mine = union(enum) { slot: *work_mod.Slot, refused: Result };

        /// The work a handle names, if whoever is running started it.
        fn mine(h: *H, bits: u64, kind: work_mod.Kind) Mine {
            const slot = h.work.find(bits, kind) orelse return .{ .refused = .invalid_handle };
            const running = h.caller() orelse Mod.none;
            return if (running.eql(slot.owner)) .{ .slot = slot } else .{ .refused = .refused };
        }

        fn stateCode(state: work_mod.State) u32 {
            return switch (state) {
                .pending => work_types.pending,
                .succeeded => work_types.succeeded,
                .failed => work_types.failed,
            };
        }
    };
}
