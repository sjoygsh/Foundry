//! M43 Step 6: the court's text is a font in its package, and `serif` changes it with no code
//! (`text.md` §10). Against the compiled packages, with no window or device: the font is
//! resolved and measured as the screens measure it.
const std = @import("std");
const core = @import("core");
const data = @import("data");
const asset = @import("asset");
const platform = @import("platform");
const render2d = @import("render2d");
const options = @import("court_test_options");
const t = std.testing;

/// The court's packages, `serif` after them when asked, and a registry that loads fonts.
const Fonts = struct {
    os: *platform.os.Os,
    diags: data.Diagnostics,
    schemas: data.Registry,
    store: data.Store,
    assets: asset.Registry,
    bytes: [3]?[]u8 = .{ null, null, null },

    fn init(gpa: std.mem.Allocator, serif: bool) !*Fonts {
        const self = try gpa.create(Fonts);
        errdefer gpa.destroy(self);
        self.* = .{
            .os = try platform.os.Os.init(gpa, .{}),
            .diags = .init(gpa, .default),
            .schemas = .init(gpa, .default),
            .store = .init(gpa, .default),
            .assets = undefined,
        };
        self.assets = .init(gpa, self.os, &self.store, .{});
        errdefer self.deinit(gpa);
        try asset.schemas.registerAll(gpa, &self.schemas);
        try asset.nav_mesh.registerAll(gpa, &self.schemas);
        try self.assets.registerLoader(gpa, asset.font.fontLoader());
        const packages = [_]struct { path: []const u8, name: []const u8, generated: ?[]const u8 }{
            .{ .path = options.core_package, .name = "foundry:core", .generated = null },
            .{ .path = options.package, .name = "court:content", .generated = options.generated },
            .{ .path = options.serif_package, .name = "serif:content", .generated = options.serif_generated },
        };
        for (packages[0..if (serif) 3 else 2], 0..) |p, i| {
            self.bytes[i] = try self.os.readFile(gpa, p.path, 16 * 1024 * 1024);
            const handle = try self.store.add(gpa, p.name, self.bytes[i].?, &self.schemas, &self.diags);
            if (p.generated) |dir| try self.assets.mount(gpa, handle, dir);
        }
        return self;
    }

    fn deinit(self: *Fonts, gpa: std.mem.Allocator) void {
        self.assets.deinit(gpa);
        self.store.deinit(gpa);
        self.schemas.deinit(gpa);
        self.diags.deinit(gpa);
        for (self.bytes) |b| if (b) |bytes| gpa.free(bytes);
        self.os.deinit();
        gpa.destroy(self);
    }
};

/// The body font's kerning of a pair, the pair's measured width, and its letters' measured
/// one at a time.
fn pair(font: *const asset.font.Font, face: render2d.Face, text: []const u8) struct { kern: i16, width: f32, apart: f32 } {
    const left = font.glyphFor(text[0]);
    const right = font.glyphFor(text[1]);
    const together = render2d.measureFace(.one(font), face, text, .{ .position = .zero }).x;
    const one = render2d.measureFace(.one(font), face, text[0..1], .{ .position = .zero }).x;
    const two = render2d.measureFace(.one(font), face, text[1..2], .{ .position = .zero }).x;
    return .{ .kern = font.kerning(left, right), .width = together, .apart = one + two };
}

test "court: the theme names the court's own font, and serif replaces it with no code" {
    if (comptime !options.available) return error.SkipZigTest;
    const gpa = t.allocator;
    const body = core.ContentId.fromString("court:fonts.body");

    // The theme asks for `court:fonts.body` at 14 points, a face (version 2), compiled against
    // the schema the engine has now (version 3, M44).
    {
        const fonts = try Fonts.init(gpa, false);
        defer fonts.deinit(gpa);
        const theme = fonts.store.lookup(core.ContentId.fromString("court:ui.theme")).?;
        try t.expectEqual(@as(u32, 3), theme.schema.version);
    }

    var widths: [2]f32 = undefined;
    for ([_]bool{ false, true }, 0..) |serif, i| {
        const fonts = try Fonts.init(gpa, serif);
        defer fonts.deinit(gpa);
        const handle = try fonts.assets.acquire(gpa, body);
        defer fonts.assets.release(handle);
        const font = render2d.resolveFont(&fonts.assets, handle).?.font;
        const face: render2d.Face = .{ .font = handle, .pixel_size = 14 };
        // Every character the court's text record uses is in either font.
        for ("The Court of Lamps, 0123456789: beacons lit, Esc pause.") |c| try t.expect(font.glyphFor(c) != 0);
        widths[i] = render2d.measureFace(.one(font), face, "The Court of Lamps", .{ .position = .zero }).x;
        for ([_][]const u8{ "AV", "To", "Wa" }) |text| {
            // At 64 pixels, where a pair's kerning is several pixels and not lost to the
            // whole-pixel origins a measurement rounds to.
            const p = pair(font, .{ .font = handle, .pixel_size = 64 }, text);
            if (serif) {
                // Roboto Slab is kerned: each pair closes up, narrower than its letters ("Wa"
                // by about a pixel, "AV" by nine).
                try t.expect(p.kern < 0);
                try t.expect(p.width < p.apart);
            } else {
                // Go Regular has no kerning at all: a pair is its letters, to the pixel its
                // origins round to.
                try t.expectEqual(@as(usize, 0), font.pairs.len);
                try t.expectEqual(@as(i16, 0), p.kern);
                try t.expect(p.width + 1 >= p.apart);
            }
        }
    }
    // The same ID, two typefaces: the title measures differently in each.
    try t.expect(widths[0] != widths[1]);
}
