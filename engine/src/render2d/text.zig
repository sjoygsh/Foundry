//! Bitmap text: where each glyph goes, and which part of the font it comes from.
//!
//! **Text is not a separate pipeline.** A glyph is a sprite cut from the font's texture,
//! so it goes through the same batcher, the same sort key and the same draw call as
//! everything else (`docs/design/render2d.md` §10). Text and sprites in the same layer
//! drawn from the same atlas are one draw call, and that is not a special case — it falls
//! out of a glyph being a sprite.
//!
//! **M2 supports fixed-grid fonts only.** A fixed grid needs no metrics file, and that is
//! the whole reason it was chosen: the authoring text syntax is a decision deliberately
//! postponed to M3 (CLAUDE.md §9), and inventing a font-metrics format here would resolve
//! part of it by accident. Variable-width fonts, kerning and fonts as real content-system
//! assets arrive in M3 alongside the format that can describe them.
//!
//! **The font is an asset the game supplies.** `render2d` ships no glyphs (I5). The M6
//! debug overlay will need to say where its font comes from, and the answer has to be
//! "the same place a game's font comes from", not "a private one" (I3, I4).

const std = @import("std");
const core = @import("core");
const asset = @import("asset");

const atlas_mod = @import("atlas.zig");
const color_mod = @import("color.zig");
const texture_mod = @import("texture.zig");
const view_mod = @import("view.zig");

const BlendMode = color_mod.BlendMode;
const Color = color_mod.Color;
const Extent2D = texture_mod.Extent2D;
const Region = atlas_mod.Region;
const Vec2 = core.math.Vec2;
const YAxis = view_mod.YAxis;
const Font = asset.font.Font;

/// A font whose glyphs sit on a fixed grid, in codepoint order.
pub const BitmapFont = struct {
    /// Where the grid lives.
    ///
    /// A `Region` rather than a `TextureHandle`, so a font packed into a shared atlas and
    /// a font on a texture of its own are the same thing to everything downstream. That is
    /// what makes "text and sprites in one draw call" reachable rather than aspirational.
    glyphs: Region,
    /// One cell, in pixels. Glyphs are drawn at this size times `TextOptions.scale`,
    /// including whatever blank margin the cell has — a 5x7 glyph in an 8x8 cell spaces
    /// itself, which is how a fixed grid gets away with having no metrics.
    cell: Extent2D,
    /// Cells per row of the grid.
    columns: u32,
    /// The codepoint of cell zero. 32 (space) for an ASCII font, which is the usual
    /// arrangement and therefore the default.
    first_codepoint: u21 = ' ',
    /// How many cells actually hold glyphs. Separate from `columns` because the last row
    /// is usually partial.
    glyph_count: u32,
    /// Drawn in place of a codepoint the font does not have, and in place of a byte that
    /// is not valid UTF-8.
    ///
    /// Null draws nothing and still advances, so a missing glyph leaves a gap rather than
    /// shifting the rest of the line. Either behaviour is defensible; silently dropping
    /// the character *and* its space is not, because it makes a translation file look
    /// subtly mis-typed rather than obviously missing a glyph.
    substitute: ?u21 = '?',

    /// The region for one codepoint, or null if the font has neither it nor a substitute.
    ///
    /// **Never recurses.** A substitute the font does not have yields null rather than a
    /// second lookup, because a font whose substitute is itself missing is a font that
    /// would otherwise loop.
    pub fn glyph(self: BitmapFont, codepoint: u21) ?Region {
        return self.cellRegion(codepoint) orelse
            if (self.substitute) |sub| self.cellRegion(sub) else null;
    }

    fn cellRegion(self: BitmapFont, codepoint: u21) ?Region {
        // A font is a struct a game fills in, and at M3 it will be a struct a *file* fills
        // in. Zero columns is a divide by zero and an empty cell is an empty draw, so both
        // are refused here rather than asserted.
        if (self.columns == 0 or self.cell.isEmpty() or self.glyph_count == 0) return null;
        if (codepoint < self.first_codepoint) return null;

        const index = @as(u32, codepoint) - @as(u32, self.first_codepoint);
        if (index >= self.glyph_count) return null;

        const col = index % self.columns;
        const row = index / self.columns;
        return self.glyphs.sub(
            col * self.cell.width,
            row * self.cell.height,
            self.cell.width,
            self.cell.height,
        );
    }

    /// One cell's size in world units at `scale`. The advance between glyphs, and the
    /// size each glyph is drawn at.
    pub fn cellSize(self: BitmapFont, scale: f32) Vec2 {
        return .init(
            @as(f32, @floatFromInt(self.cell.width)) * scale,
            @as(f32, @floatFromInt(self.cell.height)) * scale,
        );
    }
};

pub const TextOptions = struct {
    /// The **top-left** of the first glyph's cell, in world units.
    ///
    /// Top-left rather than the centre or the baseline: text reads from there, a fixed
    /// grid has no baseline to speak of, and a caller placing a line of statistics in a
    /// corner knows where the corner is and not where the baseline would be.
    position: Vec2,
    /// World units per font pixel.
    scale: f32 = 1,
    tint: Color = .white,
    layer: i16 = 0,
    blend: BlendMode = .alpha,
    /// Extra world units between cells, and between lines. Zero means the cells touch,
    /// which is what a font with built-in margin wants.
    letter_spacing: f32 = 0,
    line_spacing: f32 = 0,
    /// The width lines wrap to, in world units; zero (or anything not a positive number) wraps
    /// nothing (`game-ui.md` §3, ADR-0098). A line breaks at a space, consuming the run of
    /// spaces, or after a hyphen; a word wider than the width breaks between glyphs; `\n`
    /// always breaks; no kerning is applied across a break.
    wrap_width: f32 = 0,
    /// Where each line sits: within `wrap_width`, or within the widest line when nothing wraps.
    /// Offsets are whole font pixels, rounded down, so every glyph stays on the pixel grid it
    /// was rasterized for and no line leaves its box.
    alignment: Alignment = .left,
    /// Draws a face's glyphs from distance fields whatever the size (`game-ui.md` §11.2), for
    /// text whose scale changes every frame and would otherwise rasterize a size a frame.
    /// Above `Config.distance_above` pixels a face takes that path anyway. Bitmap text has no
    /// distance path and ignores it.
    distance: bool = false,
};

pub const Alignment = enum { left, center, right };

/// One line of a wrapped or aligned walk: where its glyphs stop, where the next line resumes
/// (past a consumed run of spaces or a `\n`), and its right edge from the line's start.
const Line = struct {
    end: usize,
    next: usize,
    width: f32,
};

fn wrapOf(options: TextOptions) f32 {
    const w = options.wrap_width;
    return if (std.math.isFinite(w) and w > 0) w else 0;
}

/// Whether a walk plans its lines. A walk that neither wraps nor aligns keeps its single pass,
/// byte for byte what it was before M44.
fn plans(options: TextOptions) bool {
    return wrapOf(options) > 0 or options.alignment != .left;
}

/// Find the line starting at `start`, placing glyphs on a copy of a walk's line state (`probe`,
/// whose `place` returns the right edge after a codepoint). This is the whole break rule, and
/// both walks and nothing else use it, so a line measures exactly as it draws.
fn scanLine(comptime Probe: type, fresh: Probe, text: []const u8, start: usize, wrap: f32) Line {
    var probe = fresh;
    var byte = start;
    var right: f32 = 0;
    // A non-space glyph is on the line: only then may a space be a break, or a glyph overflow.
    var inked = false;
    var opportunity: ?Line = null;
    var space: ?struct { end: usize, width: f32 } = null;
    while (byte < text.len) {
        const at = byte;
        switch (step(text, &byte)) {
            .newline => return .{ .end = at, .next = byte, .width = right },
            .skipped => continue,
            .codepoint => |c| {
                var trial = probe;
                const edge = trial.place(c);
                if (c == ' ') {
                    if (space == null and inked) space = .{ .end = at, .width = right };
                    probe = trial;
                    right = @max(right, edge);
                    continue;
                }
                if (space) |s| {
                    opportunity = .{ .end = s.end, .next = at, .width = s.width };
                    space = null;
                }
                if (wrap > 0 and inked and edge > wrap) {
                    return opportunity orelse .{ .end = at, .next = at, .width = right };
                }
                probe = trial;
                right = @max(right, edge);
                inked = true;
                if (c == '-') opportunity = .{ .end = byte, .next = byte, .width = right };
            },
        }
    }
    return .{ .end = text.len, .next = text.len, .width = right };
}

/// The widest line of a walk that aligns without wrapping: the box its lines are placed in.
fn widestLine(comptime Probe: type, fresh: Probe, text: []const u8) f32 {
    var widest: f32 = 0;
    var start: usize = 0;
    while (true) {
        const line = scanLine(Probe, fresh, text, start, 0);
        widest = @max(widest, line.width);
        if (line.end >= text.len) return widest;
        start = line.next;
    }
}

/// How far a line of `width` moves right in a box of `box`, in whole `unit`s, rounded down.
fn alignOffset(alignment: Alignment, box: f32, width: f32, unit: f32) f32 {
    const room = box - width;
    if (!(room > 0)) return 0;
    const raw = switch (alignment) {
        .left => 0,
        .center => room / 2,
        .right => room,
    };
    if (!(std.math.isFinite(unit) and unit > 0)) return raw;
    return @floor(raw / unit) * unit;
}

/// One glyph, placed.
pub const Placement = struct {
    codepoint: u21,
    /// Top-left of the cell, in world units.
    position: Vec2,
    /// Cell size in world units.
    size: Vec2,
    /// Null when the font has no glyph and no substitute: advance, draw nothing.
    region: ?Region,
};

/// Walks a string and says where each glyph goes.
///
/// **Drawing and measuring share this**, for the same reason `writeQuad` and
/// `containsPoint` share `localExtents`: a measurement that disagreed with the drawing
/// would be a bug you could only find by looking at a screenshot.
///
/// The bytes are untrusted — a mod's translation file is text from a stranger — so invalid
/// UTF-8 produces a substitution glyph and advances by one byte, and iteration stops at the
/// slice's end rather than at any terminator.
pub const Layout = struct {
    font: BitmapFont,
    text: []const u8,
    options: TextOptions,
    /// Which way the space this is laid out in grows. Successive lines go *down* in both,
    /// which means subtracting in a Y-up world and adding on a Y-down screen. Set by the
    /// renderer from the current view; `measure` does not care, because a bounding box is
    /// two magnitudes and has no direction.
    y_axis: YAxis = .up,

    byte: usize = 0,
    column: u32 = 0,
    line: u32 = 0,

    /// The furthest right any cell has reached, relative to `position`. Grows as the
    /// layout is walked, so it is final only once `next` has returned null.
    max_right: f32 = 0,
    /// Line breaks so far, plus one, or zero before anything has been laid out.
    lines: u32 = 0,

    /// A planned walk's current line (`plans`): where its glyphs stop, where the next resumes,
    /// and how far it moves right.
    end: usize = 0,
    resume_at: usize = 0,
    offset: f32 = 0,
    open: bool = false,
    /// The width lines are aligned in, once the first line has been opened.
    box: f32 = 0,

    pub fn init(font: BitmapFont, text: []const u8, options: TextOptions) Layout {
        return .{ .font = font, .text = text, .options = options };
    }

    pub fn initIn(font: BitmapFont, text: []const u8, options: TextOptions, y_axis: YAxis) Layout {
        return .{ .font = font, .text = text, .options = options, .y_axis = y_axis };
    }

    /// A line's state, for `scanLine`: the next column, and each cell's right edge.
    const Probe = struct {
        column: u32 = 0,
        advance: f32,
        width: f32,

        fn place(self: *Probe, _: u21) f32 {
            const x = @as(f32, @floatFromInt(self.column)) * self.advance;
            self.column += 1;
            return x + self.width;
        }
    };

    fn probe(self: *const Layout) Probe {
        const size = self.font.cellSize(self.options.scale);
        return .{ .advance = size.x + self.options.letter_spacing, .width = size.x };
    }

    pub fn next(self: *Layout) ?Placement {
        if (!plans(self.options)) return self.place(self.text.len);
        while (true) {
            if (!self.open) {
                if (self.lines == 0 and self.byte == 0) {
                    const wrap = wrapOf(self.options);
                    self.box = if (wrap > 0) wrap else widestLine(Probe, self.probe(), self.text);
                }
                const line = scanLine(Probe, self.probe(), self.text, self.byte, wrapOf(self.options));
                self.end = line.end;
                self.resume_at = line.next;
                self.offset = alignOffset(self.options.alignment, self.box, line.width, self.options.scale);
                self.open = true;
            }
            if (self.place(self.end)) |p| return p;
            if (self.end >= self.text.len) return null;
            self.byte = self.resume_at;
            self.column = 0;
            self.line += 1;
            self.lines = @max(self.lines, 1) + 1;
            self.open = false;
        }
    }

    /// The next glyph before byte `limit`.
    fn place(self: *Layout, limit: usize) ?Placement {
        const size = self.font.cellSize(self.options.scale);

        while (self.byte < limit) {
            const codepoint = self.decode() orelse continue;

            const x = @as(f32, @floatFromInt(self.column)) *
                (size.x + self.options.letter_spacing) + self.offset;
            const y = @as(f32, @floatFromInt(self.line)) *
                (size.y + self.options.line_spacing);
            self.column += 1;
            if (self.lines == 0) self.lines = 1;
            self.max_right = @max(self.max_right, x + size.x);

            return .{
                .codepoint = codepoint,
                // The second line is *below* the first in both spaces, which is a
                // subtraction in one and an addition in the other.
                .position = .init(
                    self.options.position.x + x,
                    switch (self.y_axis) {
                        .up => self.options.position.y - y,
                        .down => self.options.position.y + y,
                    },
                ),
                .size = size,
                .region = self.font.glyph(codepoint),
            };
        }
        return null;
    }

    /// One codepoint, or null for a byte that produced no glyph — a line break, which has
    /// already moved the cursor, or a carriage return, which is ignored so that a file
    /// with CRLF endings does not draw a substitute at the end of every line.
    fn decode(self: *Layout) ?u21 {
        switch (step(self.text, &self.byte)) {
            .newline => {
                self.column = 0;
                self.line += 1;
                self.lines = @max(self.lines, 1) + 1;
                return null;
            },
            .skipped => return null,
            .codepoint => |c| return c,
        }
    }
};

/// What one step through a string found. Bitmap and scalable text walk strings by the same
/// rules, so they share this.
const Step = union(enum) {
    newline,
    /// A carriage return, ignored.
    skipped,
    /// A codepoint, or U+FFFD for bytes that are not valid UTF-8.
    codepoint: u21,
};

/// U+FFFD REPLACEMENT CHARACTER, for bytes that are not valid UTF-8. A bitmap font will not
/// have it and returns its substitute, so malformed input and a missing glyph take the same
/// path, and there is one behaviour to reason about instead of two.
const replacement_codepoint: u21 = 0xFFFD;

fn step(text: []const u8, byte: *usize) Step {
    const first = text[byte.*];
    if (first == '\n') {
        byte.* += 1;
        return .newline;
    }
    if (first == '\r') {
        byte.* += 1;
        return .skipped;
    }

    const len = std.unicode.utf8ByteSequenceLength(first) catch {
        byte.* += 1;
        return .{ .codepoint = replacement_codepoint };
    };
    if (byte.* + len > text.len) {
        // Truncated at the end of the slice. One byte, so that a stray lead byte does
        // not swallow whatever follows it.
        byte.* += 1;
        return .{ .codepoint = replacement_codepoint };
    }
    const decoded = std.unicode.utf8Decode(text[byte.*..][0..len]) catch {
        byte.* += 1;
        return .{ .codepoint = replacement_codepoint };
    };
    byte.* += len;
    return .{ .codepoint = decoded };
}

/// A walk's measured width: the widest line, or, when it aligns, the box its lines sit in
/// (wider only when one glyph is wider than the wrap).
fn boxWidth(max_right: f32, box: f32, options: TextOptions) f32 {
    return if (options.alignment == .left) max_right else @max(box, max_right);
}

/// The bounding box of the text, in world units.
///
/// Runs the same `Layout` the drawing does, so the two cannot disagree. Empty text
/// measures zero; a trailing newline counts as a line, because a caller stacking blocks of
/// text wants the space it asked for.
pub fn measure(font: BitmapFont, text: []const u8, options: TextOptions) Vec2 {
    var layout: Layout = .init(font, text, options);
    while (layout.next()) |_| {}

    if (layout.lines == 0) return .zero;
    const size = font.cellSize(options.scale);
    const height = @as(f32, @floatFromInt(layout.lines)) * size.y +
        @as(f32, @floatFromInt(layout.lines - 1)) * options.line_spacing;
    return .init(boxWidth(layout.max_right, layout.box, options), height);
}

// -- scalable text ----------------------------------------------------------------------

/// A font at a size: a value, not a resource, so drawing at a new size needs no creation call
/// (`text.md` §7). `font` is a `foundry:font` asset; `pixel_size` is its em in face pixels,
/// drawn at `glyphs.min_pixel_size` to `glyphs.max_pixel_size`.
///
/// `fallbacks` are the fonts a codepoint the face lacks is drawn from, in order
/// (`localization.md` §7, ADR-0100): borrowed, at most `max_fallbacks` of them, and a handle
/// that does not resolve is skipped.
pub const Face = struct {
    font: asset.AssetHandle,
    pixel_size: u16,
    fallbacks: []const asset.AssetHandle = &.{},
};

/// The most fonts after a face's own. `foundry:locale` names at most four (`locale`'s
/// `max_fonts`), and `app` checks that the two agree.
pub const max_fallbacks = 4;

/// A face's fonts, resolved: its own first, then its fallbacks in order. A glyph is drawn from
/// the first font with a glyph other than `.notdef` for its codepoint, or from the first
/// font's `.notdef` when none has one (ADR-0100). The line height and baseline are the first
/// font's; each font's glyphs are scaled to the same pixel size by its own em; and no pair is
/// kerned across two fonts, since a pair's adjustment is one font's.
pub const Fonts = struct {
    first: *const Font,
    /// Borrowed, at most `max_fallbacks`; any past that are not consulted.
    fallbacks: []const *const Font = &.{},

    /// A chain of one font, which walks exactly as a lone font did before M46.
    pub fn one(font: *const Font) Fonts {
        return .{ .first = font };
    }

    /// The font at `index` in the chain: 0 is the face's own.
    pub fn at(self: Fonts, index: u8) *const Font {
        return if (index == 0) self.first else self.fallbacks[index - 1];
    }

    /// Which font draws `codepoint`, and its glyph there. A hit in the first font costs what a
    /// lone font did; only a miss asks the fallbacks.
    pub fn pick(self: Fonts, codepoint: u21) Pick {
        const glyph = self.first.glyphFor(codepoint);
        if (glyph != 0) return .{ .font = 0, .glyph = glyph };
        const n = @min(self.fallbacks.len, max_fallbacks);
        for (self.fallbacks[0..n], 1..) |f, i| {
            const g = f.glyphFor(codepoint);
            if (g != 0) return .{ .font = @intCast(i), .glyph = g };
        }
        return .{ .font = 0, .glyph = 0 };
    }

    /// Face pixels per font unit for the font at `index`, at `pixel_size`; `first` is the first
    /// font's, already worked out.
    fn units(self: Fonts, index: u8, pixel_size: u16, first: f32) f32 {
        if (index == 0) return first;
        return @as(f32, @floatFromInt(pixel_size)) / @as(f32, @floatFromInt(self.at(index).metrics.units_per_em));
    }
};

/// A glyph and the font in the chain it is from.
pub const Pick = struct {
    font: u8,
    glyph: u16,
};

/// A face's vertical measures, in whole face pixels, and its scale.
pub const FaceMetrics = struct {
    /// Face pixels per font unit.
    scale: f32,
    /// `ascender − descender + line_gap`, rounded up.
    line_height: f32,
    /// How far the baseline sits below a line's top: the ascender, rounded.
    baseline: f32,

    pub fn of(font: *const Font, pixel_size: u16) FaceMetrics {
        const m = font.metrics;
        const scale = @as(f32, @floatFromInt(pixel_size)) / @as(f32, @floatFromInt(m.units_per_em));
        const height = @as(f32, @floatFromInt(@as(i32, m.ascender) - m.descender + m.line_gap));
        return .{
            .scale = scale,
            .line_height = @max(0, @ceil(height * scale)),
            .baseline = @round(@as(f32, @floatFromInt(m.ascender)) * scale),
        };
    }
};

/// One glyph of scalable text, placed.
pub const FacePlacement = struct {
    codepoint: u21,
    /// The font in the chain the glyph is from (`Fonts.at`); 0 is the face's own.
    font: u8 = 0,
    glyph: u16,
    /// Top-left of the glyph's coverage, in world units.
    position: Vec2,
    /// The coverage's size, in world units.
    size: Vec2,
    /// The coverage's box against its pen, in face pixels, as the glyph pages rasterize it
    /// (`raster.place` at no shift). Empty for a glyph with no outline, which only advances.
    placement: asset.raster.Placement,
};

/// Walks a string in a face and says where each glyph goes: `Layout`'s rules for UTF-8, `\r`
/// and `\n`, advancing by each glyph's advance plus its kerning with the glyph before it, in
/// font units scaled to the face. The pen stays fractional and each glyph's origin is rounded
/// to a whole face pixel, so a glyph rasterized once at its origin draws the same everywhere.
///
/// **Drawing and measuring share this** (`drawFaceText`, `measureFace`), as they do for bitmap
/// text. A codepoint no font in the chain has draws the first font's `.notdef`, glyph 0, its
/// own answer to "missing"; malformed bytes are U+FFFD, which takes the same path unless a
/// font has it. Kerning applies only between two glyphs of one font.
pub const FaceLayout = struct {
    fonts: Fonts,
    pixel_size: u16,
    /// The first font's: every line's height and baseline, whichever font a glyph is from.
    metrics: FaceMetrics,
    text: []const u8,
    options: TextOptions,
    y_axis: YAxis = .up,

    byte: usize = 0,
    line: u32 = 0,
    /// Glyphs placed on this line so far, which is how much letter spacing precedes the next.
    column: u32 = 0,
    /// Face pixels from the line's start.
    pen: f32 = 0,
    previous: ?Pick = null,

    /// The furthest right a line's advance has reached, relative to `position`, in world
    /// units. Final once `next` has returned null.
    max_right: f32 = 0,
    /// Line breaks so far, plus one, or zero before anything has been laid out.
    lines: u32 = 0,

    /// A planned walk's current line, as `Layout` has it.
    end: usize = 0,
    resume_at: usize = 0,
    offset: f32 = 0,
    open: bool = false,
    box: f32 = 0,
    /// Only the extent is wanted (`measureFace`): each glyph's pen advance, kerning and
    /// spacing are walked exactly as drawing walks them, and its coverage box is not found.
    measuring: bool = false,

    /// A line's state, for `scanLine`: the pen, the glyph before it and the column, advanced
    /// exactly as `place` advances them.
    const Probe = struct {
        fonts: Fonts,
        pixel_size: u16,
        units: f32,
        scale: f32,
        letter_spacing: f32,
        pen: f32 = 0,
        previous: ?Pick = null,
        column: u32 = 0,

        fn place(self: *Probe, codepoint: u21) f32 {
            const chosen = self.fonts.pick(codepoint);
            self.pen += advanceOf(self.fonts, self.pixel_size, self.units, self.previous, chosen).advance;
            const spacing = @as(f32, @floatFromInt(self.column)) * self.letter_spacing;
            self.column += 1;
            self.previous = chosen;
            return @round(self.pen) * self.scale + spacing;
        }
    };

    /// How far `chosen` moves the pen after `previous`, in face pixels: its kerning against the
    /// glyph before, only when both are from one font, then its advance. `kern` is the first
    /// part alone, so a caller can round the origin between them.
    fn advanceOf(fonts: Fonts, pixel_size: u16, first_units: f32, previous: ?Pick, chosen: Pick) struct { kern: f32, advance: f32, units: f32 } {
        const font = fonts.at(chosen.font);
        const units = fonts.units(chosen.font, pixel_size, first_units);
        var kern: f32 = 0;
        if (previous) |left| {
            if (left.font == chosen.font) kern = @as(f32, @floatFromInt(font.kerning(left.glyph, chosen.glyph))) * units;
        }
        return .{ .kern = kern, .advance = kern + @as(f32, @floatFromInt(font.glyph(chosen.glyph).advance)) * units, .units = units };
    }

    fn probe(self: *const FaceLayout) Probe {
        return .{
            .fonts = self.fonts,
            .pixel_size = self.pixel_size,
            .units = self.metrics.scale,
            .scale = self.options.scale,
            .letter_spacing = self.options.letter_spacing,
        };
    }

    pub fn init(fonts: Fonts, pixel_size: u16, text: []const u8, options: TextOptions) FaceLayout {
        return .{ .fonts = fonts, .pixel_size = pixel_size, .metrics = .of(fonts.first, pixel_size), .text = text, .options = options };
    }

    pub fn initIn(fonts: Fonts, pixel_size: u16, text: []const u8, options: TextOptions, y_axis: YAxis) FaceLayout {
        var layout: FaceLayout = .init(fonts, pixel_size, text, options);
        layout.y_axis = y_axis;
        return layout;
    }

    pub fn next(self: *FaceLayout) ?FacePlacement {
        if (!plans(self.options)) return self.place(self.text.len);
        while (true) {
            if (!self.open) {
                if (self.lines == 0 and self.byte == 0) {
                    const wrap = wrapOf(self.options);
                    self.box = if (wrap > 0) wrap else widestLine(Probe, self.probe(), self.text);
                }
                const line = scanLine(Probe, self.probe(), self.text, self.byte, wrapOf(self.options));
                self.end = line.end;
                self.resume_at = line.next;
                self.offset = alignOffset(self.options.alignment, self.box, line.width, self.options.scale);
                self.open = true;
            }
            if (self.place(self.end)) |p| return p;
            if (self.end >= self.text.len) return null;
            // A break: a new line at the left, with nothing kerned against the line before.
            self.byte = self.resume_at;
            self.line += 1;
            self.lines = @max(self.lines, 1) + 1;
            self.column = 0;
            self.pen = 0;
            self.previous = null;
            self.open = false;
        }
    }

    /// The next glyph before byte `limit`.
    fn place(self: *FaceLayout, limit: usize) ?FacePlacement {
        const m = self.metrics;
        const scale = self.options.scale;
        while (self.byte < limit) {
            const codepoint = switch (step(self.text, &self.byte)) {
                .newline => {
                    self.line += 1;
                    self.lines = @max(self.lines, 1) + 1;
                    self.column = 0;
                    self.pen = 0;
                    self.previous = null;
                    continue;
                },
                .skipped => continue,
                .codepoint => |c| c,
            };
            const chosen = self.fonts.pick(codepoint);
            const moved = advanceOf(self.fonts, self.pixel_size, m.scale, self.previous, chosen);
            const origin = @round(self.pen + moved.kern);
            self.pen += moved.advance;

            const spacing = @as(f32, @floatFromInt(self.column)) * self.options.letter_spacing;
            self.column += 1;
            self.previous = chosen;
            if (self.lines == 0) self.lines = 1;
            self.max_right = @max(self.max_right, @round(self.pen) * scale + spacing + self.offset);
            if (self.measuring) return .{ .codepoint = codepoint, .font = chosen.font, .glyph = chosen.glyph, .position = .zero, .size = .zero, .placement = .{} };
            // Each font's coverage at its own em, set on the first font's baseline.
            const placement = asset.raster.place(self.fonts.at(chosen.font).glyph(chosen.glyph), moved.units, 0, 0);

            const x = (origin + @as(f32, @floatFromInt(placement.left))) * scale + spacing + self.offset;
            // Down from the first line's top, in world units: whole lines, then the baseline,
            // then the coverage's top against it (negative above the baseline).
            const down = @as(f32, @floatFromInt(self.line)) * (m.line_height * scale + self.options.line_spacing) +
                (m.baseline + @as(f32, @floatFromInt(placement.top))) * scale;
            return .{
                .codepoint = codepoint,
                .font = chosen.font,
                .glyph = chosen.glyph,
                .position = .init(self.options.position.x + x, switch (self.y_axis) {
                    .up => self.options.position.y - down,
                    .down => self.options.position.y + down,
                }),
                .size = .init(
                    @as(f32, @floatFromInt(placement.width)) * scale,
                    @as(f32, @floatFromInt(placement.height)) * scale,
                ),
                .placement = placement,
            };
        }
        return null;
    }
};

/// Where one line of a wrapped walk ends and where the next resumes, past a consumed run of
/// spaces or a `\n` (`game-ui.md` §8): what a multi-line editor needs to put its caret on the
/// lines that are drawn.
pub const LineBreak = struct { end: usize, next: usize };

/// The line of `text` starting at `start`, broken at `options.wrap_width` by the one rule both
/// walks use (`scanLine`), for a bitmap font. A line drawn alone from `start` to `end` measures
/// and draws exactly as it does inside the whole walk.
pub fn lineAt(font: BitmapFont, text: []const u8, start: usize, options: TextOptions) LineBreak {
    const layout: Layout = .init(font, text, options);
    const line = scanLine(Layout.Probe, layout.probe(), text, @min(start, text.len), wrapOf(options));
    return .{ .end = line.end, .next = line.next };
}

/// `lineAt` for a scalable face, through its whole chain.
pub fn faceLineAt(fonts: Fonts, face: Face, text: []const u8, start: usize, options: TextOptions) LineBreak {
    const layout: FaceLayout = .init(fonts, face.pixel_size, text, options);
    const line = scanLine(FaceLayout.Probe, layout.probe(), text, @min(start, text.len), wrapOf(options));
    return .{ .end = line.end, .next = line.next };
}

/// The box scalable text occupies, in world units: the widest line's advance, and its lines'
/// heights with `line_spacing` between them. Walks the same `FaceLayout` drawing does, so the
/// two cannot disagree; empty text measures zero and a trailing newline counts as a line, as
/// `measure` has it. Measures through the whole chain, as drawing draws through it.
pub fn measureFace(fonts: Fonts, face: Face, text: []const u8, options: TextOptions) Vec2 {
    var layout: FaceLayout = .init(fonts, face.pixel_size, text, options);
    layout.measuring = true;
    while (layout.next()) |_| {}
    if (layout.lines == 0) return .zero;
    const lines = @as(f32, @floatFromInt(layout.lines));
    return .init(boxWidth(layout.max_right, layout.box, options), lines * layout.metrics.line_height * options.scale + (lines - 1) * options.line_spacing);
}

const testing = std.testing;

/// A 16-column ASCII font on a texture of its own: 96 cells of 8x8, starting at space.
fn testFont() BitmapFont {
    return .{
        .glyphs = .whole(.none, .{ .width = 128, .height = 48 }),
        .cell = .{ .width = 8, .height = 8 },
        .columns = 16,
        .first_codepoint = ' ',
        .glyph_count = 96,
    };
}

test "a codepoint maps to its cell in the grid" {
    const font = testFont();

    // Space is cell zero: the top-left of the grid.
    const space = font.glyph(' ').?;
    try testing.expectApproxEqAbs(@as(f32, 0), space.uv.x, 1e-6);
    try testing.expectApproxEqAbs(@as(f32, 0), space.uv.y, 1e-6);

    // 'A' is 65 - 32 = 33: row 2, column 1.
    const a = font.glyph('A').?;
    try testing.expectApproxEqAbs(@as(f32, 8.0 / 128.0), a.uv.x, 1e-6);
    try testing.expectApproxEqAbs(@as(f32, 16.0 / 48.0), a.uv.y, 1e-6);
    try testing.expectEqual(@as(u32, 8), a.size_px.width);
}

test "a codepoint the font does not have draws the substitute" {
    const font = testFont();

    // Below the range and above it both fall back.
    try testing.expectEqual(font.glyph('?').?.uv.x, font.glyph(0x2603).?.uv.x);
    try testing.expectEqual(font.glyph('?').?.uv.y, font.glyph(0x0001).?.uv.y);
}

test "a font whose substitute is missing yields nothing rather than looping" {
    var font = testFont();
    font.substitute = 0x2603; // Not in the font either.
    try testing.expect(font.glyph(0x2604) == null);

    font.substitute = null;
    try testing.expect(font.glyph(0x2604) == null);
    // The glyphs it does have are unaffected.
    try testing.expect(font.glyph('A') != null);
}

test "a malformed font is refused rather than dividing by zero" {
    var font = testFont();
    font.columns = 0;
    try testing.expect(font.glyph('A') == null);

    font = testFont();
    font.cell = .{};
    try testing.expect(font.glyph('A') == null);

    font = testFont();
    font.glyph_count = 0;
    try testing.expect(font.glyph('A') == null);
}

test "glyphs advance across and lines advance down" {
    const font = testFont();
    var layout: Layout = .init(font, "ab\ncd", .{ .position = .init(100, 200), .scale = 2 });

    const a = layout.next().?;
    try testing.expectEqual(@as(u21, 'a'), a.codepoint);
    try testing.expectApproxEqAbs(@as(f32, 100), a.position.x, 1e-6);
    try testing.expectApproxEqAbs(@as(f32, 200), a.position.y, 1e-6);

    const b = layout.next().?;
    try testing.expectApproxEqAbs(@as(f32, 116), b.position.x, 1e-6);
    try testing.expectApproxEqAbs(@as(f32, 200), b.position.y, 1e-6);

    // The world is Y-up, so the second line is *below* the first: y decreases.
    const c = layout.next().?;
    try testing.expectEqual(@as(u21, 'c'), c.codepoint);
    try testing.expectApproxEqAbs(@as(f32, 100), c.position.x, 1e-6);
    try testing.expectApproxEqAbs(@as(f32, 184), c.position.y, 1e-6);
}

test "measuring runs the same layout the drawing does" {
    const font = testFont();
    const options: TextOptions = .{ .position = .zero, .scale = 1 };

    // Two lines, the longer being five cells.
    const size = measure(font, "hello\nhi", options);
    try testing.expectApproxEqAbs(@as(f32, 40), size.x, 1e-6);
    try testing.expectApproxEqAbs(@as(f32, 16), size.y, 1e-6);

    try testing.expectEqual(Vec2.zero, measure(font, "", options));

    // Spacing lands in the measurement too, and not on the trailing edge.
    const spaced = measure(font, "ab", .{ .position = .zero, .letter_spacing = 4 });
    try testing.expectApproxEqAbs(@as(f32, 20), spaced.x, 1e-6);
}

test "invalid utf-8 draws a substitute and never runs off the end" {
    const font = testFont();

    // A lone continuation byte, a truncated three-byte sequence, and an overlong lead
    // byte at the very end of the slice. None of these may read past `text.len`.
    const nasty = [_]u8{ 'a', 0x80, 0xE2, 0x82, 'b', 0xF0 };
    var layout: Layout = .init(font, &nasty, .{ .position = .zero });

    var seen: usize = 0;
    var substitutes: usize = 0;
    while (layout.next()) |p| {
        seen += 1;
        if (p.codepoint == 0xFFFD) substitutes += 1;
        try testing.expect(p.region != null);
    }
    // Six bytes in, six glyphs out: nothing was swallowed and nothing was invented.
    try testing.expectEqual(@as(usize, 6), seen);
    try testing.expectEqual(@as(usize, 4), substitutes);
}

test "text stops at the slice's end, not at a terminator" {
    const font = testFont();
    // An embedded NUL is a codepoint like any other: it draws a substitute, and the 'b'
    // after it is still drawn. A C-style loop would have stopped.
    var layout: Layout = .init(font, "a\x00b", .{ .position = .zero });
    var count: usize = 0;
    while (layout.next()) |_| count += 1;
    try testing.expectEqual(@as(usize, 3), count);
}

test "a multi-byte codepoint advances one cell, not one per byte" {
    const font = testFont();
    // 'é' is two bytes and one glyph. Getting this wrong shifts every subsequent
    // character on the line, which is the classic way text layout goes wrong.
    var layout: Layout = .init(font, "é!", .{ .position = .zero });
    _ = layout.next().?;
    const bang = layout.next().?;
    try testing.expectEqual(@as(u21, '!'), bang.codepoint);
    try testing.expectApproxEqAbs(@as(f32, 8), bang.position.x, 1e-6);
}

test "carriage returns are ignored so CRLF text does not gain a glyph per line" {
    const font = testFont();
    var layout: Layout = .init(font, "a\r\nb", .{ .position = .zero });
    const a = layout.next().?;
    const b = layout.next().?;
    try testing.expectEqual(@as(u21, 'a'), a.codepoint);
    try testing.expectEqual(@as(u21, 'b'), b.codepoint);
    try testing.expectApproxEqAbs(@as(f32, 0), b.position.x, 1e-6);
    try testing.expect(layout.next() == null);
}

test "lines stack downward in both spaces" {
    const font = testFont();
    const options: TextOptions = .{ .position = .init(0, 0) };

    var up: Layout = .initIn(font, "a\nb", options, .up);
    _ = up.next().?;
    // Y-up world: the second line is below, so y decreases.
    try testing.expectApproxEqAbs(@as(f32, -8), up.next().?.position.y, 1e-6);

    var down: Layout = .initIn(font, "a\nb", options, .down);
    _ = down.next().?;
    // Y-down screen: below is a larger y. Getting this backwards puts the second line of
    // a HUD above the first, which reads as the whole readout being upside down.
    try testing.expectApproxEqAbs(@as(f32, 8), down.next().?.position.y, 1e-6);
}

test "measuring is the same in both spaces" {
    // A bounding box is two magnitudes and has no direction, so `measure` needs no axis —
    // which is why right-aligning a HUD works with the same call that centres a label.
    const font = testFont();
    const options: TextOptions = .{ .position = .zero };
    const size = measure(font, "hello\\nhi", options);

    var down: Layout = .initIn(font, "hello\\nhi", options, .down);
    while (down.next()) |_| {}
    try testing.expectApproxEqAbs(size.x, down.max_right, 1e-6);
}

/// `asset.sfnt_fixture`'s font, with "AA" kerned by −100 units: compiled and read as a game's
/// would be. 1000 units an em, ascender 800, descender −200, no line gap.
fn kernedFont() !Font {
    const gpa = testing.allocator;
    var spec = asset.sfnt_fixture.basic();
    spec.kern = &.{.{ .left = 2, .right = 2, .adjust = -100 }};
    const ttf = try asset.sfnt_fixture.build(gpa, spec);
    defer gpa.free(ttf);
    var failure: asset.sfnt.ParseFailure = undefined;
    var compiled = try asset.sfnt.compile(gpa, ttf, &failure);
    defer compiled.deinit(gpa);
    const bytes = try asset.font.write(gpa, compiled.description());
    defer gpa.free(bytes);
    return asset.font.read(gpa, bytes);
}

fn facePlacements(font: *const Font, text: []const u8, options: TextOptions, y_axis: YAxis, out: []FacePlacement) []FacePlacement {
    var layout: FaceLayout = .initIn(.one(font), 20, text, options, y_axis);
    var n: usize = 0;
    while (layout.next()) |p| : (n += 1) out[n] = p;
    return out[0..n];
}

test "scalable text advances by advance and kerning, with each origin on a whole pixel" {
    var font = try kernedFont();
    defer font.deinit(testing.allocator);
    // 20 pixels an em: 0.02 pixels a unit. 'A' advances 12.8, and "AA" kerns by −2, so the
    // second origin is round(10.8) = 11, not round(12.8) = 13.
    const m: FaceMetrics = .of(&font, 20);
    try testing.expectEqual(@as(f32, 20), m.line_height);
    try testing.expectEqual(@as(f32, 16), m.baseline);

    var buf: [8]FacePlacement = undefined;
    const placed = facePlacements(&font, "AA\nA", .{ .position = .init(0, 0) }, .down, &buf);
    try testing.expectEqual(@as(usize, 3), placed.len);
    try testing.expectEqual(@as(u16, 2), placed[0].glyph);
    // The triangle's box at 20 px: 13 wide, 15 tall, its top 15 above the baseline, so one
    // pixel below the line's top.
    try testing.expectEqual(asset.raster.Placement{ .left = 0, .top = -15, .width = 13, .height = 15 }, placed[0].placement);
    try testing.expectEqual(Vec2.init(0, 1), placed[0].position);
    try testing.expectEqual(Vec2.init(13, 15), placed[0].size);
    try testing.expectEqual(Vec2.init(11, 1), placed[1].position);
    // A new line starts at the left with no kerning against the line before, one line
    // height down.
    try testing.expectEqual(Vec2.init(0, 21), placed[2].position);

    // In a Y-up space the lines go the other way, and nothing else changes.
    const up = facePlacements(&font, "AA\nA", .{ .position = .init(0, 100) }, .up, &buf);
    try testing.expectEqual(Vec2.init(11, 99), up[1].position);
    try testing.expectEqual(Vec2.init(0, 79), up[2].position);
}

test "scalable text takes bitmap text's rules for spaces, returns, breaks and bad bytes" {
    var font = try kernedFont();
    defer font.deinit(testing.allocator);
    var buf: [8]FacePlacement = undefined;

    // A space advances 6 and draws nothing; the glyph after it is not kerned against 'A'.
    const spaced = facePlacements(&font, "A A", .{ .position = .init(0, 0) }, .down, &buf);
    try testing.expectEqual(@as(u16, 1), spaced[1].glyph);
    try testing.expectEqual(@as(usize, 0), spaced[1].placement.texels());
    try testing.expectEqual(@as(f32, 19), spaced[2].position.x);

    // A carriage return is ignored, kerning included.
    const returned = facePlacements(&font, "A\rA", .{ .position = .init(0, 0) }, .down, &buf);
    try testing.expectEqual(@as(usize, 2), returned.len);
    try testing.expectEqual(@as(f32, 11), returned[1].position.x);

    // A codepoint the font lacks, and a byte that is not UTF-8, draw `.notdef`.
    const missing = facePlacements(&font, "Z\xFFA", .{ .position = .init(0, 0) }, .down, &buf);
    try testing.expectEqual(@as(usize, 3), missing.len);
    try testing.expectEqual(@as(u16, 0), missing[0].glyph);
    try testing.expectEqual(@as(u16, 0), missing[1].glyph);
    try testing.expectEqual(@as(u21, 0xFFFD), missing[1].codepoint);
    try testing.expectEqual(@as(u16, 2), missing[2].glyph);
}

test "a face's measurement is the layout's: widest advance, lines and spacing" {
    var font = try kernedFont();
    defer font.deinit(testing.allocator);
    const face: Face = .{ .font = .none, .pixel_size = 20 };

    try testing.expectEqual(Vec2.init(24, 40), measureFace(.one(&font), face, "AA\nA", .{ .position = .init(0, 0) }));
    try testing.expectEqual(Vec2.zero, measureFace(.one(&font), face, "", .{ .position = .init(0, 0) }));
    // A trailing newline is a line.
    try testing.expectEqual(Vec2.init(13, 40), measureFace(.one(&font), face, "A\n", .{ .position = .init(0, 0) }));

    // Two world units a face pixel, a unit between glyphs and three between lines: the first
    // line's right edge is 24 · 2 + 1, and its height 2 · 20 · 2 + 3.
    const options: TextOptions = .{ .position = .init(0, 0), .scale = 2, .letter_spacing = 1, .line_spacing = 3 };
    try testing.expectEqual(Vec2.init(49, 83), measureFace(.one(&font), face, "AA\nA", options));
    var buf: [8]FacePlacement = undefined;
    var layout: FaceLayout = .initIn(.one(&font), 20, "AA\nA", options, .down);
    var n: usize = 0;
    while (layout.next()) |p| : (n += 1) buf[n] = p;
    try testing.expectEqual(Vec2.init(23, 2), buf[1].position);
    try testing.expectEqual(Vec2.init(0, 45), buf[2].position);
}

fn linesOf(font: BitmapFont, text: []const u8, options: TextOptions, out: []Placement) []Placement {
    var layout: Layout = .initIn(font, text, options, .down);
    var n: usize = 0;
    while (layout.next()) |p| : (n += 1) out[n] = p;
    return out[0..n];
}

test "a line wraps at a space, consuming the run, and the next starts at the left" {
    const font = testFont();
    var buf: [32]Placement = undefined;
    // Eight-unit cells in a 40-unit width: "aa bb" is exactly 40 and fits, "cc" wraps.
    const placed = linesOf(font, "aa bb   cc", .{ .position = .zero, .wrap_width = 40 }, &buf);
    try testing.expectEqual(@as(usize, 7), placed.len);
    try testing.expectEqual(@as(u21, 'c'), placed[5].codepoint);
    try testing.expectEqual(Vec2.init(0, 8), placed[5].position);
    try testing.expectEqual(Vec2.init(40, 16), measure(font, "aa bb   cc", .{ .position = .zero, .wrap_width = 40 }));
    // Unwrapped, the same text is one line, unchanged.
    try testing.expectEqual(Vec2.init(80, 8), measure(font, "aa bb   cc", .{ .position = .zero }));
}

test "a word wider than the width breaks between glyphs, and a hyphen is a break" {
    const font = testFont();
    var buf: [32]Placement = undefined;
    const long = linesOf(font, "abcdefg", .{ .position = .zero, .wrap_width = 24 }, &buf);
    try testing.expectEqual(Vec2.init(0, 8), long[3].position);
    try testing.expectEqual(Vec2.init(0, 16), long[6].position);
    try testing.expectEqual(Vec2.init(24, 24), measure(font, "abcdefg", .{ .position = .zero, .wrap_width = 24 }));

    // After the hyphen, not before it: "ab-" stays on the first line.
    const hyphen = linesOf(font, "ab-cd", .{ .position = .zero, .wrap_width = 32 }, &buf);
    try testing.expectEqual(@as(u21, '-'), hyphen[2].codepoint);
    try testing.expectEqual(Vec2.init(16, 0), hyphen[2].position);
    try testing.expectEqual(Vec2.init(0, 8), hyphen[3].position);

    // One glyph wider than the width still draws, one a line.
    try testing.expectEqual(Vec2.init(8, 16), measure(font, "ab", .{ .position = .zero, .wrap_width = 4 }));
    // A hard break still breaks, and a width that is not a positive number wraps nothing.
    try testing.expectEqual(Vec2.init(16, 16), measure(font, "ab\ncd", .{ .position = .zero, .wrap_width = 400 }));
    for ([_]f32{ 0, -5, std.math.nan(f32), std.math.inf(f32) }) |w| {
        try testing.expectEqual(Vec2.init(40, 8), measure(font, "ab cd", .{ .position = .zero, .wrap_width = w }));
    }
}

test "leading spaces stay, and are never a break" {
    const font = testFont();
    var buf: [32]Placement = undefined;
    // The paragraph's indent is kept; the long word after it breaks inside itself.
    const placed = linesOf(font, "  abcd", .{ .position = .zero, .wrap_width = 32 }, &buf);
    try testing.expectEqual(Vec2.init(16, 0), placed[2].position);
    try testing.expectEqual(Vec2.init(0, 8), placed[4].position);
}

test "lines align within the wrap, or within the widest line, on whole font pixels" {
    const font = testFont();
    var buf: [32]Placement = undefined;
    // Centred in 40: "ab" is 16 wide, so it moves 12; "abcd" fills its line.
    const centred = linesOf(font, "ab\nabcd", .{ .position = .zero, .wrap_width = 40, .alignment = .center }, &buf);
    try testing.expectEqual(Vec2.init(12, 0), centred[0].position);
    try testing.expectEqual(Vec2.init(4, 8), centred[2].position);
    try testing.expectEqual(Vec2.init(40, 16), measure(font, "ab\nabcd", .{ .position = .zero, .wrap_width = 40, .alignment = .center }));

    // Right in the widest line when nothing wraps; scale 2 makes a font pixel 2 units.
    const right = linesOf(font, "a\nabc", .{ .position = .zero, .scale = 2, .alignment = .right }, &buf);
    try testing.expectEqual(Vec2.init(32, 0), right[0].position);
    try testing.expectEqual(Vec2.init(48, 32), measure(font, "a\nabc", .{ .position = .zero, .scale = 2, .alignment = .right }));
    // An odd room centres rounded down to a whole font pixel: 7 units of room at scale 1
    // moves 3, never 3.5.
    const odd = linesOf(font, "a", .{ .position = .zero, .wrap_width = 15, .alignment = .center }, &buf);
    try testing.expectEqual(@as(f32, 3), odd[0].position.x);
}

test "wrapped scalable text breaks the same way, with no kerning across a break" {
    var font = try kernedFont();
    defer font.deinit(testing.allocator);
    const face: Face = .{ .font = .none, .pixel_size = 20 };
    var buf: [16]FacePlacement = undefined;

    // "AA" is 24 wide kerned; in a width of 23 the second 'A' wraps, and on its new line it is
    // not kerned against the first, so it starts at the left.
    const placed = facePlacements(&font, "AA", .{ .position = .init(0, 0), .wrap_width = 23 }, .down, &buf);
    try testing.expectEqual(Vec2.init(0, 21), placed[1].position);
    try testing.expectEqual(Vec2.init(13, 40), measureFace(.one(&font), face, "AA", .{ .position = .init(0, 0), .wrap_width = 23 }));
    // At 24 they fit, kerned, exactly as unwrapped.
    try testing.expectEqual(Vec2.init(24, 20), measureFace(.one(&font), face, "AA", .{ .position = .init(0, 0), .wrap_width = 24 }));

    // A space breaks: "A A" at 20 is "A" then "A", the space consumed.
    const spaced = facePlacements(&font, "A A", .{ .position = .init(0, 0), .wrap_width = 20 }, .down, &buf);
    try testing.expectEqual(@as(usize, 2), spaced.len);
    try testing.expectEqual(Vec2.init(0, 21), spaced[1].position);

    // Centred in 40, the 13-wide line moves 13 face pixels (27 of room, rounded down).
    const centred = facePlacements(&font, "A", .{ .position = .init(0, 0), .wrap_width = 40, .alignment = .center }, .down, &buf);
    try testing.expectEqual(Vec2.init(13, 1), centred[0].position);
    try testing.expectEqual(Vec2.init(40, 20), measureFace(.one(&font), face, "A", .{ .position = .init(0, 0), .wrap_width = 40, .alignment = .center }));
}

test "a line found alone is the line the walk draws" {
    const font = testFont();
    const text = "aa bb   cc dd-ee\nff";
    const options: TextOptions = .{ .position = .zero, .wrap_width = 40 };
    // "aa bb" fills 40 and the spaces after it are consumed; "cc" breaks at its space because
    // "dd-" would pass the width; "dd-ee" fits and ends at the newline.
    try testing.expectEqual(LineBreak{ .end = 5, .next = 8 }, lineAt(font, text, 0, options));
    try testing.expectEqual(LineBreak{ .end = 10, .next = 11 }, lineAt(font, text, 8, options));
    try testing.expectEqual(LineBreak{ .end = 16, .next = 17 }, lineAt(font, text, 11, options));
    try testing.expectEqual(LineBreak{ .end = text.len, .next = text.len }, lineAt(font, text, 17, options));
    // Narrower, "dd-ee" breaks after its hyphen.
    try testing.expectEqual(LineBreak{ .end = 14, .next = 14 }, lineAt(font, text, 11, .{ .position = .zero, .wrap_width = 32 }));
    // Without a width, a line is up to its newline.
    try testing.expectEqual(LineBreak{ .end = 16, .next = 17 }, lineAt(font, text, 0, .{ .position = .zero }));
}

// -- fallback fonts (`localization.md` §7) ------------------------------------------------

/// `asset.sfnt_fixture.georgian()`, compiled: a fallback with its own em (2048 units), taller
/// metrics than the face, an 'A', two Georgian letters (ა, ბ) and "აა" kerned by −205 units,
/// −2 pixels at 20.
fn georgianFont() !Font {
    const gpa = testing.allocator;
    const ttf = try asset.sfnt_fixture.build(gpa, asset.sfnt_fixture.georgian());
    defer gpa.free(ttf);
    var failure: asset.sfnt.ParseFailure = undefined;
    var compiled = try asset.sfnt.compile(gpa, ttf, &failure);
    defer compiled.deinit(gpa);
    const bytes = try asset.font.write(gpa, compiled.description());
    defer gpa.free(bytes);
    return asset.font.read(gpa, bytes);
}

fn chainPlacements(fonts: Fonts, text: []const u8, options: TextOptions, out: []FacePlacement) []FacePlacement {
    var layout: FaceLayout = .initIn(fonts, 20, text, options, .down);
    var n: usize = 0;
    while (layout.next()) |p| : (n += 1) out[n] = p;
    return out[0..n];
}

test "a glyph the face lacks comes from the first fallback that has it, at its own em" {
    var face_font = try kernedFont();
    defer face_font.deinit(testing.allocator);
    var georgian = try georgianFont();
    defer georgian.deinit(testing.allocator);
    const fallbacks = [_]*const Font{&georgian};
    const fonts: Fonts = .{ .first = &face_font, .fallbacks = &fallbacks };
    var buf: [8]FacePlacement = undefined;

    // "Aა Z": 'A' is the face's even though the fallback has one; 'ა' is the fallback's glyph 2;
    // the space is the face's; 'Z' is nobody's, so the face's `.notdef`.
    const placed = chainPlacements(fonts, "A\u{10D0} Z", .{ .position = .zero }, &buf);
    try testing.expectEqual(@as(usize, 4), placed.len);
    try testing.expectEqual(Pick{ .font = 0, .glyph = 2 }, Pick{ .font = placed[0].font, .glyph = placed[0].glyph });
    try testing.expectEqual(Pick{ .font = 1, .glyph = 2 }, Pick{ .font = placed[1].font, .glyph = placed[1].glyph });
    try testing.expectEqual(Pick{ .font = 0, .glyph = 1 }, Pick{ .font = placed[2].font, .glyph = placed[2].glyph });
    try testing.expectEqual(Pick{ .font = 0, .glyph = 0 }, Pick{ .font = placed[3].font, .glyph = placed[3].glyph });

    // The fallback's coverage is at its own em, 20/2048 pixels a unit, and sits on the face's
    // baseline (16), not the fallback's taller one.
    const want = asset.raster.place(georgian.glyph(2), 20.0 / 2048.0, 0, 0);
    try testing.expectEqual(want, placed[1].placement);
    // 'A' advances 12.8 and nothing is kerned across the two fonts, though the face kerns its
    // glyph 2 against glyph 2: the origin is round(12.8) = 13, not round(10.8) = 11.
    try testing.expectEqual(Vec2.init(13 + @as(f32, @floatFromInt(want.left)), 16 + @as(f32, @floatFromInt(want.top))), placed[1].position);
    // ა advances 1024 units, 10 pixels: the space starts at round(22.8) = 23.
    try testing.expectEqual(@as(f32, 23), placed[2].position.x);
}

test "a fallback's pairs kern within it, and nothing is kerned across fonts" {
    var face_font = try kernedFont();
    defer face_font.deinit(testing.allocator);
    var georgian = try georgianFont();
    defer georgian.deinit(testing.allocator);
    const fallbacks = [_]*const Font{&georgian};
    const fonts: Fonts = .{ .first = &face_font, .fallbacks = &fallbacks };
    var buf: [8]FacePlacement = undefined;

    // "აა": the fallback's own pair, −2 pixels, so the second is at round(10 − 2) = 8.
    const within = chainPlacements(fonts, "\u{10D0}\u{10D0}", .{ .position = .zero }, &buf);
    try testing.expectEqual(@as(f32, 8), within[1].position.x - @as(f32, @floatFromInt(within[1].placement.left)));
    // "აA": the face's 'A' after the fallback's glyph 2 is not kerned by the face's (2, 2) pair.
    const across = chainPlacements(fonts, "\u{10D0}A", .{ .position = .zero }, &buf);
    try testing.expectEqual(@as(f32, 10), across[1].position.x);
    // "AA" in the face still kerns, chain or not.
    const face_pair = chainPlacements(fonts, "AA", .{ .position = .zero }, &buf);
    try testing.expectEqual(@as(f32, 11), face_pair[1].position.x);
}

test "a mixed line measures as it draws, on the face's line height, and breaks the same way" {
    var face_font = try kernedFont();
    defer face_font.deinit(testing.allocator);
    var georgian = try georgianFont();
    defer georgian.deinit(testing.allocator);
    const fallbacks = [_]*const Font{&georgian};
    const fonts: Fonts = .{ .first = &face_font, .fallbacks = &fallbacks };
    const face: Face = .{ .font = .none, .pixel_size = 20 };
    const text = "A\u{10D0}\u{10D1} \u{10D0}A\nA";

    // The drawn walk's right edge is the measured width; the height is two of the face's
    // 20-pixel lines, never the fallback's taller 24.
    var layout: FaceLayout = .initIn(fonts, 20, text, .{ .position = .zero }, .down);
    while (layout.next()) |_| {}
    const measured = measureFace(fonts, face, text, .{ .position = .zero });
    try testing.expectEqual(Vec2.init(layout.max_right, 40), measured);
    // 12.8 + 10 + 10 + 6 + 10 + 12.8, nothing kerned across fonts: 61.6, so 62.
    try testing.expectEqual(@as(f32, 62), measured.x);

    // Wrapped at 40, the line breaks at the space by the same rule, through the chain.
    const options: TextOptions = .{ .position = .zero, .wrap_width = 40 };
    try testing.expectEqual(LineBreak{ .end = 7, .next = 8 }, faceLineAt(fonts, face, text, 0, options));
    var buf: [8]FacePlacement = undefined;
    const wrapped = chainPlacements(fonts, text, options, &buf);
    try testing.expectEqual(@as(f32, 0), wrapped[3].position.x - @as(f32, @floatFromInt(wrapped[3].placement.left)));
    try testing.expectEqual(Vec2.init(33, 60), measureFace(fonts, face, text, options));
}

test "a chain consults at most `max_fallbacks` fonts after the face" {
    var face_font = try kernedFont();
    defer face_font.deinit(testing.allocator);
    var georgian = try georgianFont();
    defer georgian.deinit(testing.allocator);
    const lacking = [_]*const Font{ &face_font, &face_font, &face_font, &face_font, &georgian };
    // The fifth fallback has ა, but only four are asked: the face's `.notdef` is drawn.
    try testing.expectEqual(Pick{ .font = 0, .glyph = 0 }, (Fonts{ .first = &face_font, .fallbacks = &lacking }).pick(0x10D0));
    try testing.expectEqual(Pick{ .font = 4, .glyph = 2 }, (Fonts{ .first = &face_font, .fallbacks = lacking[1..] }).pick(0x10D0));
}
