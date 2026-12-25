//! Native mods: the libraries the player allowed, opened in load order (`second3d.md` §9).
//!
//! **Nothing here opens a library the player did not allow.** A refused mod keeps its content, and is
//! said once. A library stays mapped until the process ends (`public-abi.md` §14).
const std = @import("std");
const abi = @import("abi");
const app = @import("app");
const core = @import("core");
const data = @import("data");
const mod = @import("mod");
const log = core.log.scoped(.belfry);

pub const Native = struct {
    loader: abi.NativeLoaderOf(abi.Host),

    pub fn init(gpa: std.mem.Allocator, host: *abi.Host) Native {
        return .{ .loader = .init(gpa, host) };
    }

    /// Before the world has an entity, since a library registers its components as it starts. One
    /// that cannot start is logged by the loader, and stops nobody else.
    pub fn load(self: *Native, mods: *const app.ModSet, entry: mod.Entry, diags: *data.Diagnostics) !void {
        if (entry.native == null) return;
        if (!mods.allowsNative(entry.id)) {
            log.info("native {s}: its content is loaded and its code is not, as the player chose", .{entry.name});
            return;
        }
        try self.loader.load(&.{entry}, diags);
    }

    /// Whether a library's code is running: opened, and not refused by its own start.
    pub fn running(self: *const Native, id: core.ContentId) bool {
        for (self.loader.loaded.items) |item| if (item.id.eql(id)) return self.loader.host.modId(item.self) != null;
        return false;
    }

    /// Each library's own shutdown, last first, with the host and the world still there.
    pub fn deinit(self: *Native) void {
        self.loader.deinit();
    }
};
