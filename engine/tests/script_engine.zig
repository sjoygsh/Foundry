//! Scripts against a host that lends the table every subsystem it can: `whole_host.zig`'s
//! (`docs/design/lua-3d.md` §13). A binary of its own, since a host that runs no script links none.

test {
    _ = @import("script_things.zig");
    _ = @import("script_look.zig");
    _ = @import("script_bodies.zig");
    _ = @import("script_jobs.zig");
    _ = @import("script_moving.zig");
    _ = @import("script_panels.zig");
    _ = @import("script_net.zig");
}
