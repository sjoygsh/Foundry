//! One package a save was written under, as a host describes it (`docs/design/saves.md` §8,
//! ADR-0102).
//!
//! It lives in `data` for the reason `migration` does: `app` knows the loaded packages and
//! `scene` writes and compares them, and neither may see the other. Only what a manifest
//! already publishes: no path, and nothing about where the package was found, because a save
//! is shared.

const std = @import("std");
const core = @import("core");

pub const Package = struct {
    id: core.ContentId,
    /// The ID's spelling, `namespace:name`. A save's reader checks that it hashes to `id`.
    name: []const u8,
    version: u32,
    /// Whether the package carried a native library.
    native: bool = false,
    /// False for a package the save carries storage for but which was not loaded when it
    /// was written: a mod disabled for an evening, whose progress is kept (`saves.md` §7).
    /// Such a package is not part of the set the save was written under.
    loaded: bool = true,

    /// The namespace of the package's ID, which its own schemas share: `orbiter` for
    /// `orbiter:content`. Empty when the spelling has no colon, which a checked set never
    /// holds.
    pub fn namespace(self: Package) []const u8 {
        const colon = std.mem.indexOfScalar(u8, self.name, ':') orelse return "";
        return self.name[0..colon];
    }
};

test "a package's namespace is its ID's" {
    const p: Package = .{ .id = .{ .hash = 1 }, .name = "orbiter:content", .version = 1 };
    try std.testing.expectEqualStrings("orbiter", p.namespace());
}
