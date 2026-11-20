//! Glyph pages: the rasterized glyphs a frame draws, packed into pages of one texture array
//! (`docs/design/text.md` §6, ADR-0095).
//!
//! **This file is the bookkeeping, with no device in it.** It decides where a glyph goes, keeps
//! each page's CPU shadow, and says which rectangles changed; the renderer owns the `d2_array`
//! texture and uploads those rectangles in `prepare`. Kept apart so every reuse and drop rule is
//! a plain test with no frame around it.
//!
//! The rules, in the order a miss meets them:
//! - **A glyph is keyed** by its font's identity and revision (so a reloaded font never matches
//!   its old glyphs), the glyph index and a whole pixel size, 4 to 256.
//! - **It is rasterized at its origin snapped to a whole pixel** (§7) and packed onto a shelf in
//!   the first page with room, in a cell one texel larger on every side than its coverage, so
//!   bilinear sampling at its edge reads zero and never a neighbour.
//! - **When no page has room,** the page drawn from least recently is cleared and its glyphs
//!   forgotten — but **never a page drawn from this frame**, whose texels the frame's draws are
//!   about to sample.
//! - **When every page has been drawn from this frame and none has room,** the glyph is dropped
//!   for this frame: `lookup` answers null and counts it.
//! - **A glyph with no outline** (a space) is remembered as empty and takes no room.
//! - **A page holds one kind,** coverage or distance (`game-ui.md` §11.2): it takes its kind
//!   from its first glyph and loses it when cleared, so reuse by recency is the same for both.
//!   A distance glyph is keyed at `raster.distance_size` alone, so every scale shares it.

const std = @import("std");
const asset = @import("asset");

const Allocator = std.mem.Allocator;
const Font = asset.font.Font;
const Placement = asset.raster.Placement;

/// One page's side, in texels.
pub const page_size: u32 = 1024;
pub const default_pages: u32 = 4;
/// ADR-0084 allows 256 layers; 64 pages is 64 MiB of coverage, more than any sample needs.
pub const max_pages: u32 = 64;
pub const min_pixel_size: u16 = 4;
pub const max_pixel_size: u16 = 256;
/// Texels of zero around every glyph.
pub const padding: u32 = 1;

pub const Error = error{
    /// A pixel size outside `min_pixel_size` to `max_pixel_size`.
    InvalidPixelSize,
    /// A page count of zero or more than `max_pages`.
    InvalidPageCount,
} || Allocator.Error;

/// A font as the cache sees it: whose it is, which version of it, and its outlines.
pub const FontRef = struct {
    /// Stable for as long as the font is held: its asset handle's bits.
    id: u64,
    /// The asset registry's revision, so a reload is a different font (`Registry.revisionOf`).
    revision: u32,
    font: *const Font,
};

/// What a page's texels are: coverage at a pixel size, or a signed distance field at
/// `raster.distance_size` that any size draws from (ADR-0098).
pub const Kind = enum(u1) { coverage, distance };

pub const Key = struct {
    id: u64,
    revision: u32,
    glyph: u16,
    size: u16,
    kind: Kind = .coverage,
};

/// Where a cached glyph is: its page, the texel its coverage starts at, and how its coverage
/// sits against the pen (`raster.Placement`). An empty glyph has a zero-sized placement.
pub const Entry = struct {
    layer: u16 = 0,
    x: u16 = 0,
    y: u16 = 0,
    placement: Placement = .{},

    pub fn isEmpty(self: Entry) bool {
        return self.placement.texels() == 0;
    }
};

/// A rectangle of a page, in texels.
pub const Rect = struct {
    x: u32,
    y: u32,
    width: u32,
    height: u32,

    fn merge(a: Rect, b: Rect) Rect {
        const x0 = @min(a.x, b.x);
        const y0 = @min(a.y, b.y);
        const x1 = @max(a.x + a.width, b.x + b.width);
        const y1 = @max(a.y + a.height, b.y + b.height);
        return .{ .x = x0, .y = y0, .width = x1 - x0, .height = y1 - y0 };
    }
};

/// What this frame cost, for `render2d.Stats`.
pub const Counters = struct {
    rasterized: u32 = 0,
    evictions: u32 = 0,
    dropped: u32 = 0,
};

const Shelf = struct { y: u32, height: u32, used: u32 };

const Page = struct {
    shelves: std.ArrayList(Shelf) = .empty,
    /// What its glyphs are; null while it holds none.
    kind: ?Kind = null,
    /// The first row no shelf occupies.
    bottom: u32 = 0,
    glyphs: u32 = 0,
    /// The frame that last drew from this page; zero is never.
    last_frame: u64 = 0,
    /// What changed since the last upload, cells and their padding included.
    dirty: ?Rect = null,

    /// A cell `width` by `height`, if this page has room for one.
    fn fit(self: *Page, gpa: Allocator, width: u32, height: u32) Allocator.Error!?[2]u32 {
        // An existing shelf no more than a quarter taller than the cell, so a page of small
        // text does not fill with rows sized for one tall glyph.
        for (self.shelves.items) |*shelf| {
            if (shelf.height >= height and shelf.height <= height + height / 4 + 2 and page_size - shelf.used >= width) {
                const at: [2]u32 = .{ shelf.used, shelf.y };
                shelf.used += width;
                return at;
            }
        }
        if (page_size - self.bottom < height) return null;
        try self.shelves.append(gpa, .{ .y = self.bottom, .height = height, .used = width });
        const at: [2]u32 = .{ 0, self.bottom };
        self.bottom += height;
        return at;
    }

    fn clear(self: *Page) void {
        self.shelves.clearRetainingCapacity();
        self.kind = null;
        self.bottom = 0;
        self.glyphs = 0;
        self.dirty = null;
    }
};

pub const Cache = struct {
    gpa: Allocator,
    pages: []Page,
    /// Every page's coverage, page after page, rows top first.
    shadow: []u8,
    map: std.AutoHashMapUnmanaged(Key, Entry) = .empty,
    frame: u64 = 0,
    counters: Counters = .{},
    /// The rasterizer's buffer, reused miss to miss.
    scratch: std.ArrayList(u8) = .empty,

    pub fn init(gpa: Allocator, page_count: u32) Error!Cache {
        if (page_count == 0 or page_count > max_pages) return error.InvalidPageCount;
        const pages = try gpa.alloc(Page, page_count);
        errdefer gpa.free(pages);
        for (pages) |*p| p.* = .{};
        const shadow = try gpa.alloc(u8, @as(usize, page_count) * page_size * page_size);
        @memset(shadow, 0);
        return .{ .gpa = gpa, .pages = pages, .shadow = shadow };
    }

    pub fn deinit(self: *Cache) void {
        for (self.pages) |*p| p.shelves.deinit(self.gpa);
        self.gpa.free(self.pages);
        self.gpa.free(self.shadow);
        self.map.deinit(self.gpa);
        self.scratch.deinit(self.gpa);
        self.* = undefined;
    }

    /// Starts a frame: what it draws from is what it may not evict.
    pub fn beginFrame(self: *Cache) void {
        self.frame += 1;
        self.counters = .{};
    }

    /// One page's coverage, for the renderer to upload from.
    pub fn layer(self: *const Cache, index: u32) []const u8 {
        return self.shadow[@as(usize, index) * page_size * page_size ..][0 .. page_size * page_size];
    }

    /// What changed on a page since it was last uploaded, cells and padding included.
    pub fn dirty(self: *const Cache, index: u32) ?Rect {
        return self.pages[index].dirty;
    }

    /// Forgets a page's changes, once their upload is recorded.
    pub fn clearDirty(self: *Cache, index: u32) void {
        self.pages[index].dirty = null;
    }

    /// Pages holding at least one glyph.
    pub fn pagesUsed(self: *const Cache) u32 {
        var n: u32 = 0;
        for (self.pages) |p| {
            if (p.glyphs != 0) n += 1;
        }
        return n;
    }

    /// Where `glyph` of `font` at `size` pixels is, rasterizing it on a miss. Null when it is
    /// dropped for this frame (counted); an entry with an empty placement draws nothing.
    pub fn lookup(self: *Cache, font: FontRef, glyph: u16, size: u16) Error!?Entry {
        if (size < min_pixel_size or size > max_pixel_size) return error.InvalidPixelSize;
        return self.lookupKind(font, glyph, size, .coverage);
    }

    /// Where `glyph`'s distance field is, generated at `raster.distance_size` on a miss: one
    /// raster for every size it is drawn at. Its placement is the field's box at that size,
    /// spread included. Null and empty as for `lookup`.
    pub fn lookupDistance(self: *Cache, font: FontRef, glyph: u16) Error!?Entry {
        return self.lookupKind(font, glyph, asset.raster.distance_size, .distance);
    }

    fn lookupKind(self: *Cache, font: FontRef, glyph: u16, size: u16, kind: Kind) Error!?Entry {
        const key: Key = .{ .id = font.id, .revision = font.revision, .glyph = glyph, .size = size, .kind = kind };
        if (self.map.get(key)) |entry| {
            if (!entry.isEmpty()) self.pages[entry.layer].last_frame = self.frame;
            return entry;
        }

        const metrics = font.font.glyph(glyph);
        const scale = @as(f32, @floatFromInt(size)) / @as(f32, @floatFromInt(font.font.metrics.units_per_em));
        const placement = switch (kind) {
            .coverage => asset.raster.place(metrics, scale, 0, 0),
            .distance => asset.raster.placeDistance(metrics, scale),
        };
        if (placement.texels() == 0) {
            try self.map.put(self.gpa, key, .{});
            return .{};
        }
        const cell_w = placement.width + 2 * padding;
        const cell_h = placement.height + 2 * padding;
        if (cell_w > page_size or cell_h > page_size) {
            self.counters.dropped += 1;
            return null;
        }
        try self.map.ensureUnusedCapacity(self.gpa, 1);

        const found = try self.place(kind, cell_w, cell_h) orelse {
            self.counters.dropped += 1;
            return null;
        };
        const page = &self.pages[found.layer];

        try self.scratch.resize(self.gpa, placement.texels());
        const made = switch (kind) {
            .coverage => asset.raster.rasterize(self.gpa, font.font.outline(glyph), scale, 0, 0, placement, self.scratch.items),
            .distance => asset.raster.distanceField(self.gpa, font.font.outline(glyph), scale, placement, self.scratch.items),
        };
        made catch |err| switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            // `scratch` was just sized to the placement.
            error.WrongSize => unreachable,
        };
        const shadow = self.shadow[@as(usize, found.layer) * page_size * page_size ..];
        for (0..placement.height) |row| {
            const dst = (found.y + padding + row) * page_size + found.x + padding;
            @memcpy(shadow[dst..][0..placement.width], self.scratch.items[row * placement.width ..][0..placement.width]);
        }
        const cell: Rect = .{ .x = found.x, .y = found.y, .width = cell_w, .height = cell_h };
        page.dirty = if (page.dirty) |d| d.merge(cell) else cell;
        page.glyphs += 1;
        page.kind = kind;
        page.last_frame = self.frame;
        self.counters.rasterized += 1;

        const entry: Entry = .{
            .layer = found.layer,
            .x = @intCast(found.x + padding),
            .y = @intCast(found.y + padding),
            .placement = placement,
        };
        self.map.putAssumeCapacity(key, entry);
        return entry;
    }

    const Spot = struct { layer: u16, x: u32, y: u32 };

    /// A cell's place: the first page of `kind`, or holding nothing, with room; else the least
    /// recently drawn page not drawn this frame, cleared. Null when neither exists.
    fn place(self: *Cache, kind: Kind, width: u32, height: u32) Allocator.Error!?Spot {
        for (self.pages, 0..) |*p, i| {
            if (p.kind != null and p.kind.? != kind) continue;
            if (try p.fit(self.gpa, width, height)) |at| return .{ .layer = @intCast(i), .x = at[0], .y = at[1] };
        }
        var victim: ?usize = null;
        for (self.pages, 0..) |p, i| {
            if (p.last_frame == self.frame) continue;
            if (victim == null or p.last_frame < self.pages[victim.?].last_frame) victim = i;
        }
        const index = victim orelse return null;
        try self.evict(index);
        const at = (try self.pages[index].fit(self.gpa, width, height)).?;
        return .{ .layer = @intCast(index), .x = at[0], .y = at[1] };
    }

    fn evict(self: *Cache, index: usize) Allocator.Error!void {
        // Collected first: a map cannot lose entries while it is being walked.
        var doomed: std.ArrayList(Key) = .empty;
        defer doomed.deinit(self.gpa);
        var it = self.map.iterator();
        while (it.next()) |e| {
            if (!e.value_ptr.isEmpty() and e.value_ptr.layer == index) try doomed.append(self.gpa, e.key_ptr.*);
        }
        for (doomed.items) |k| _ = self.map.remove(k);
        // Zeroed, so a new glyph's padding uploads as zero over whatever the old one left.
        @memset(self.shadow[index * page_size * page_size ..][0 .. page_size * page_size], 0);
        self.pages[index].clear();
        self.counters.evictions += 1;
    }
};

// -- tests -------------------------------------------------------------------------

const testing = std.testing;

/// The fixture font compiled as `fpack` would, and read back as a game would.
const TestFont = struct {
    font: Font,

    fn init() !TestFont {
        const gpa = testing.allocator;
        const ttf = try asset.sfnt_fixture.build(gpa, asset.sfnt_fixture.basic());
        defer gpa.free(ttf);
        var failure: asset.sfnt.ParseFailure = undefined;
        var compiled = try asset.sfnt.compile(gpa, ttf, &failure);
        defer compiled.deinit(gpa);
        const bytes = try asset.font.write(gpa, compiled.description());
        defer gpa.free(bytes);
        return .{ .font = try asset.font.read(gpa, bytes) };
    }

    fn deinit(self: *TestFont) void {
        self.font.deinit(testing.allocator);
    }

    fn ref(self: *const TestFont, revision: u32) FontRef {
        return .{ .id = 7, .revision = revision, .font = &self.font };
    }
};

test "a glyph is rasterized once, padded with zero, and its cell is the dirty rectangle" {
    var f = try TestFont.init();
    defer f.deinit();
    var cache = try Cache.init(testing.allocator, 1);
    defer cache.deinit();
    cache.beginFrame();

    const a = (try cache.lookup(f.ref(0), 2, 32)).?;
    try testing.expectEqual(@as(u32, 1), cache.counters.rasterized);
    const again = (try cache.lookup(f.ref(0), 2, 32)).?;
    try testing.expectEqual(a, again);
    try testing.expectEqual(@as(u32, 1), cache.counters.rasterized);
    try testing.expectEqual(@as(u32, 1), cache.pagesUsed());

    // The triangle at 32 px: its coverage at (x, y) in the page, one texel in from its cell.
    try testing.expectEqual(@as(u16, padding), a.x);
    try testing.expectEqual(@as(u16, padding), a.y);
    const p = a.placement;
    try testing.expectEqual(Rect{ .x = 0, .y = 0, .width = p.width + 2, .height = p.height + 2 }, cache.dirty(0).?);
    cache.clearDirty(0);
    try testing.expectEqual(@as(?Rect, null), cache.dirty(0));

    const page = cache.layer(0);
    var ink: u32 = 0;
    for (0..p.height + 2) |row| for (0..p.width + 2) |col| {
        const texel = page[row * page_size + col];
        const border = row == 0 or col == 0 or row == p.height + 1 or col == p.width + 1;
        if (border) try testing.expectEqual(@as(u8, 0), texel) else ink += texel;
    };
    try testing.expect(ink > 0);

    // The coverage is exactly the rasterizer's.
    const out = try testing.allocator.alloc(u8, p.texels());
    defer testing.allocator.free(out);
    const scale: f32 = 32.0 / 1000.0;
    try asset.raster.rasterize(testing.allocator, f.font.outline(2), scale, 0, 0, p, out);
    for (0..p.height) |row| try testing.expectEqualSlices(u8, out[row * p.width ..][0..p.width], page[(row + 1) * page_size + 1 ..][0..p.width]);
}

test "a space is empty and takes no room, and a size out of range is refused" {
    var f = try TestFont.init();
    defer f.deinit();
    var cache = try Cache.init(testing.allocator, 1);
    defer cache.deinit();
    cache.beginFrame();
    const space = (try cache.lookup(f.ref(0), 1, 16)).?;
    try testing.expect(space.isEmpty());
    try testing.expectEqual(@as(u32, 0), cache.pagesUsed());
    try testing.expectEqual(@as(u32, 0), cache.counters.rasterized);
    try testing.expectEqual(@as(?Rect, null), cache.dirty(0));
    try testing.expectError(error.InvalidPixelSize, cache.lookup(f.ref(0), 2, min_pixel_size - 1));
    try testing.expectError(error.InvalidPixelSize, cache.lookup(f.ref(0), 2, max_pixel_size + 1));
    _ = (try cache.lookup(f.ref(0), 2, min_pixel_size)).?;
    _ = (try cache.lookup(f.ref(0), 2, max_pixel_size)).?;
    try testing.expectError(error.InvalidPageCount, Cache.init(testing.allocator, 0));
    try testing.expectError(error.InvalidPageCount, Cache.init(testing.allocator, max_pages + 1));
}

test "a reloaded font's glyphs are new glyphs, and the old ones are never matched" {
    var f = try TestFont.init();
    defer f.deinit();
    var cache = try Cache.init(testing.allocator, 1);
    defer cache.deinit();
    cache.beginFrame();
    const before = (try cache.lookup(f.ref(0), 2, 24)).?;
    const after = (try cache.lookup(f.ref(1), 2, 24)).?;
    try testing.expectEqual(@as(u32, 2), cache.counters.rasterized);
    try testing.expect(before.x != after.x or before.y != after.y);
    _ = (try cache.lookup(f.ref(1), 2, 24)).?;
    try testing.expectEqual(@as(u32, 2), cache.counters.rasterized);
}

/// Fills page after page with 256-pixel squares, each a distinct key by revision, until a
/// lookup does not rasterize into a page that already had glyphs. Returns how many fit.
fn glyphsPerPage(cache: *Cache, f: *const TestFont, first_revision: u32) !u32 {
    var n: u32 = 0;
    while (true) : (n += 1) {
        const used = cache.pagesUsed();
        const evictions = cache.counters.evictions;
        const dropped = cache.counters.dropped;
        const entry = try cache.lookup(f.ref(first_revision + n), 0, 256);
        if (entry == null or cache.counters.evictions != evictions or cache.counters.dropped != dropped or (used != 0 and cache.pagesUsed() != used)) return n;
    }
}

test "a full array never evicts a page drawn this frame: the glyph is dropped and counted" {
    var f = try TestFont.init();
    defer f.deinit();
    var cache = try Cache.init(testing.allocator, 1);
    defer cache.deinit();
    cache.beginFrame();
    const fits = try glyphsPerPage(&cache, &f, 0);
    // A 256-pixel square is 131 by 182 texels with its padding: seven to a shelf, five shelves.
    try testing.expectEqual(@as(u32, 35), fits);
    try testing.expectEqual(@as(u32, 1), cache.counters.dropped);
    try testing.expectEqual(@as(u32, 0), cache.counters.evictions);
    // The page's glyphs are still there, in the same frame.
    try testing.expect((try cache.lookup(f.ref(0), 0, 256)) != null);
    try testing.expectEqual(@as(u32, 35), cache.counters.rasterized);

    // The next frame may clear it, and does, because the glyph it needs fits nowhere else.
    cache.beginFrame();
    const fresh = (try cache.lookup(f.ref(1000), 0, 256)).?;
    try testing.expectEqual(@as(u32, 1), cache.counters.evictions);
    try testing.expectEqual(@as(u16, 0), fresh.layer);
    try testing.expectEqual(@as(u16, padding), fresh.x);
    // What it held is forgotten, so drawing it again rasterizes it again.
    try testing.expectEqual(@as(u32, 1), cache.counters.rasterized);
    _ = (try cache.lookup(f.ref(0), 0, 256)).?;
    try testing.expectEqual(@as(u32, 2), cache.counters.rasterized);
    // The cleared page uploads its new glyphs' cells, padding zeroed from the shadow.
    try testing.expect(cache.dirty(0) != null);
}

test "the page drawn from least recently is the one cleared" {
    var f = try TestFont.init();
    defer f.deinit();
    var cache = try Cache.init(testing.allocator, 3);
    defer cache.deinit();
    // Frames 1, 2 and 3 each fill one page with 35 squares.
    for (0..3) |page| {
        cache.beginFrame();
        for (page * 35..page * 35 + 35) |r| try testing.expectEqual(@as(u16, @intCast(page)), (try cache.lookup(f.ref(@intCast(r)), 0, 256)).?.layer);
    }
    try testing.expectEqual(@as(u32, 0), cache.counters.evictions);
    // Frame 4 draws from page 2, so pages 0 and 1 may be cleared, and page 0, last drawn in
    // frame 1, is the older.
    cache.beginFrame();
    try testing.expectEqual(@as(u16, 2), (try cache.lookup(f.ref(70), 0, 256)).?.layer);
    const fresh = (try cache.lookup(f.ref(5000), 0, 256)).?;
    try testing.expectEqual(@as(u16, 0), fresh.layer);
    try testing.expectEqual(@as(u32, 1), cache.counters.evictions);
    try testing.expectEqual(@as(u32, 3), cache.pagesUsed());
    // Page 1's glyphs survived; page 0's did not.
    _ = (try cache.lookup(f.ref(40), 0, 256)).?;
    try testing.expectEqual(@as(u32, 1), cache.counters.rasterized);
    _ = (try cache.lookup(f.ref(3), 0, 256)).?;
    try testing.expectEqual(@as(u32, 2), cache.counters.rasterized);
}

test "a distance glyph is generated once at its base size, on a page of its own kind" {
    var f = try TestFont.init();
    defer f.deinit();
    var cache = try Cache.init(testing.allocator, 2);
    defer cache.deinit();
    cache.beginFrame();

    // Coverage at the base size itself: the one size where only the kind tells the two apart.
    const coverage = (try cache.lookup(f.ref(0), 2, asset.raster.distance_size)).?;
    const field = (try cache.lookupDistance(f.ref(0), 2)).?;
    try testing.expectEqual(@as(u32, 2), cache.counters.rasterized);
    // A page holds one kind: the field goes on the second page, not beside the coverage.
    try testing.expectEqual(@as(u16, 0), coverage.layer);
    try testing.expectEqual(@as(u16, 1), field.layer);
    // Drawn at any size, it is the one field: no second raster.
    _ = (try cache.lookupDistance(f.ref(0), 2)).?;
    try testing.expectEqual(@as(u32, 2), cache.counters.rasterized);

    // It is `raster.distanceField`'s, at the base size with the spread around it.
    const scale = @as(f32, asset.raster.distance_size) / 1000.0;
    const p = asset.raster.placeDistance(f.font.glyph(2), scale);
    try testing.expectEqual(p, field.placement);
    const out = try testing.allocator.alloc(u8, p.texels());
    defer testing.allocator.free(out);
    try asset.raster.distanceField(testing.allocator, f.font.outline(2), scale, p, out);
    const page = cache.layer(1);
    for (0..p.height) |row| try testing.expectEqualSlices(u8, out[row * p.width ..][0..p.width], page[(row + field.y) * page_size + field.x ..][0..p.width]);

    // With both pages of their kinds, a third kind of need has nowhere this frame: a page is
    // never mixed. The next frame clears the older to make room.
    var one = try Cache.init(testing.allocator, 1);
    defer one.deinit();
    one.beginFrame();
    _ = (try one.lookup(f.ref(0), 2, 32)).?;
    try testing.expectEqual(@as(?Entry, null), try one.lookupDistance(f.ref(0), 2));
    try testing.expectEqual(@as(u32, 1), one.counters.dropped);
    one.beginFrame();
    try testing.expectEqual(@as(u16, 0), (try one.lookupDistance(f.ref(0), 2)).?.layer);
    try testing.expectEqual(@as(u32, 1), one.counters.evictions);
}
