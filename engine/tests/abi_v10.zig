//! `zig build abi-v10-test`: v10's behaviour tests alone. All of them are in `root.zig` too.

test {
    _ = @import("abi_policy.zig");
    _ = @import("abi_frame.zig");
    _ = @import("abi_geometry.zig");
    _ = @import("abi_effects.zig");
    _ = @import("abi_bodies.zig");
    _ = @import("abi_nav.zig");
}
