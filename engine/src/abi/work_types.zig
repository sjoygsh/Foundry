//! v10's jobs and asynchronous acquisitions (`docs/design/public-api-v10.md` §4.1, §4.2), exactly
//! as `foundry.h` states them. `agreement.zig` and `agreement.c` hold both to the same layout.

const types = @import("types.zig");

pub const Job = types.Opaque("job");
pub const AssetRequest = types.Opaque("asset request");

/// A result code, not a `Result`: it is a mod's answer, and a mod may answer anything.
pub const JobFn = *const fn (
    input: ?*const anyopaque,
    input_size: u64,
    output: ?*anyopaque,
    output_size: u64,
) callconv(.c) i32;

pub const pending: u32 = 0;
pub const succeeded: u32 = 1;
pub const failed: u32 = 2;

/// `FoundryJobDesc`, 40 bytes.
pub const JobDesc = extern struct {
    size: u32 = @sizeOf(JobDesc),
    after_ticks: u32 = 0,
    run: ?JobFn = null,
    input: ?*const anyopaque = null,
    input_size: u64 = 0,
    output_size: u64 = 0,
};

/// `FoundryJobStatus`, 32 bytes.
pub const JobStatus = extern struct {
    size: u32 = @sizeOf(JobStatus),
    state: u32 = pending,
    result: i32 = 0,
    reserved: u32 = 0,
    output: ?*const anyopaque = null,
    output_size: u64 = 0,
};

/// `FoundryAssetStatus`, 24 bytes.
pub const AssetStatus = extern struct {
    size: u32 = @sizeOf(AssetStatus),
    state: u32 = pending,
    result: i32 = 0,
    reserved: u32 = 0,
    asset: types.Asset = .none,
};
