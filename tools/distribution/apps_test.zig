//! What each application `zig build dist -Dapp=` stages holds (`docs/design/second3d.md` §12):
//! `core`, its own content package, and nothing else. `build.zig` hands over every description's
//! packages, whichever application was asked for, so a wrong one fails `zig build test` and not
//! only a release somebody happens to stage.

const std = @import("std");
const dist_apps = @import("dist_apps");

test "every application's release holds core and its own content, and nothing else" {
    try std.testing.expect(dist_apps.names.len != 0);
    for (dist_apps.names, dist_apps.packages) |name, packages| {
        errdefer std.debug.print("dist -Dapp={s} stages {s}\n", .{ name, packages });
        var it = std.mem.tokenizeScalar(u8, packages, ';');
        try std.testing.expectEqualStrings("core=content/core", it.next() orelse "");
        const own = it.next() orelse "";
        // `<name>=<samples or tools>/<name>/content`: the stem is its own, and so is the directory.
        var buf: [128]u8 = undefined;
        try std.testing.expect(std.mem.startsWith(u8, own, try std.fmt.bufPrint(&buf, "{s}=", .{name})));
        try std.testing.expect(std.mem.endsWith(u8, own, try std.fmt.bufPrint(&buf, "/{s}/content", .{name})));
        try std.testing.expectEqual(null, it.next());
    }
}
