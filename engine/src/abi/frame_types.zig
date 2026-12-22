//! v10's frame callback (`docs/design/public-api-v10.md` §4.3), exactly as `foundry.h` states it.

const std = @import("std");
const render_types = @import("render_types.zig");

/// `FoundryFrame`, 32 bytes. The host fills it, `size` included.
pub const Frame = extern struct {
    size: u32 = @sizeOf(Frame),
    delta: f32 = 0,
    alpha: f32 = 0,
    reserved: u32 = 0,
    extent: render_types.Vec2 = .{},
    index: u64 = 0,
};

pub const FrameFn = *const fn (ctx: ?*anyopaque, frame: ?*const Frame) callconv(.c) void;

/// `FoundryFrameCallbackDesc`, 24 bytes.
pub const FrameCallbackDesc = extern struct {
    size: u32 = @sizeOf(FrameCallbackDesc),
    reserved: u32 = 0,
    ctx: ?*anyopaque = null,
    run: ?FrameFn = null,
};
