//! Colour, font metrics and the style value the kernel reads and never writes.
//!
//! ADR-0024 asks one thing of the kernel so that the content-driven game widget layer can
//! arrive later without a rewrite: **no colour, font, metric or string in it is a literal.**
//! Everything a widget needs to decide how big it is or what colour it draws comes from a
//! `Style` the caller supplies. The debug widget set ships a value; the game layer will
//! build one from content. Neither is the kernel's business.
//!
//! Design: `docs/design/ui.md` §7.

const std = @import("std");
const core = @import("core");

const Vec2 = core.math.Vec2;

/// A colour in **linear** light, not sRGB — the same convention and the same field layout
/// as `render2d.Color`, so the walker converts field for field.
///
/// It is a separate type because `ui` cannot see `render2d` (ADR-0024), and that is the
/// seam's smallest and most irritating cost. It is stated here so nobody spends an
/// afternoon looking for a way to share the declaration that does not break the layering.
///
/// **There is deliberately no `srgb8` here.** Duplicating the transfer function would be a
/// second thing that can silently disagree with the renderer, and the kernel has no need
/// for one: whoever builds a `Style` is above the seam and can convert there.
pub const Color = extern struct {
    r: f32 = 1,
    g: f32 = 1,
    b: f32 = 1,
    a: f32 = 1,

    pub const white: Color = .{ .r = 1, .g = 1, .b = 1, .a = 1 };
    pub const black: Color = .{ .r = 0, .g = 0, .b = 0, .a = 1 };
    pub const transparent: Color = .{ .r = 0, .g = 0, .b = 0, .a = 0 };

    pub fn linear(r: f32, g: f32, b: f32, a: f32) Color {
        return .{ .r = r, .g = g, .b = b, .a = a };
    }

    /// The same colour at a different opacity. The one operation a widget genuinely needs
    /// — a disabled control is its enabled colour, dimmed — and doing it by hand at call
    /// sites is how a style stops being one value.
    pub fn withAlpha(self: Color, a: f32) Color {
        return .{ .r = self.r, .g = self.g, .b = self.b, .a = a };
    }
};

/// How a proportional font is measured, by whoever can see it (`text.md` §8, ADR-0095).
///
/// The kernel cannot read a font file or see a renderer (ADR-0024), so a font whose glyphs
/// are not a grid is measured through this: a context and a function from the layer that
/// draws it, which walks the same layout its drawing does. A function pointer, not an import,
/// so the kernel stays on `core` and `platform`.
pub const Measurer = struct {
    context: *const anyopaque,
    /// The box `text` occupies at `scale`, wrapped and aligned as `wrap` says, in the kernel's
    /// units, exactly as it will draw.
    measure: *const fn (context: *const anyopaque, text: []const u8, scale: f32, wrap: Wrap) Vec2,
    /// One line's height before `scale`.
    line_height: f32,
    /// Where the line of `text` from `start` ends at `scale` when wrapped at `width` (zero for
    /// none), by the break rule the drawing walk uses: what a text area puts its caret on
    /// (`game-ui.md` §8). Null measures lines to their newlines only.
    line: ?*const fn (context: *const anyopaque, text: []const u8, start: usize, scale: f32, width: f32) LineBreak = null,
};

/// Where one line ends and where the next resumes (`render2d.LineBreak`, declared again because
/// `ui` cannot see `render2d`).
pub const LineBreak = struct { end: usize, next: usize };

/// Where each line of a text sits (`game-ui.md` §3): `render2d.TextOptions.alignment`'s three
/// cases, declared again because `ui` cannot see `render2d`.
pub const Alignment = enum { left, center, right };

/// How a text wraps and aligns: the width lines break at, in the kernel's units (zero for
/// none), and where each line sits within it, or within the widest line when nothing wraps.
/// The break rule is `render2d`'s, restated in `FontMetrics.measureIn` for a grid and walked by
/// the renderer itself for a face (ADR-0098).
pub const Wrap = struct {
    width: f32 = 0,
    alignment: Alignment = .left,

    fn widthOf(self: Wrap) f32 {
        return if (std.math.isFinite(self.width) and self.width > 0) self.width else 0;
    }

    fn plans(self: Wrap) bool {
        return self.widthOf() > 0 or self.alignment != .left;
    }
};

/// The durations of the kernel's own transitions, in seconds: a control's colour toward hot and
/// back, toward pressed and back, a popup, modal or tooltip fading in, and a screen entering.
/// Closing is never animated, so a closed popup can never take a click while it fades.
pub const Transitions = struct {
    hover: f32 = 0.08,
    press: f32 = 0.05,
    popup: f32 = 0.12,
    screen: f32 = 0.18,
};

/// Everything the kernel needs to know about a font in order to lay text out.
///
/// **This is the piece that decided ADR-0024's module edge.** `render2d.BitmapFont` has six
/// fields and exactly one of them — `glyphs: Region` — is a renderer thing; the rest is the
/// arithmetic below. So the kernel can measure without seeing a renderer, and the walker
/// draws. The one hazard that creates is the two disagreeing, and `ui.md` §8 answers it
/// with a single sanctioned conversion and a test that measures a corpus both ways.
///
/// There is no default: a metric invented here would be exactly the literal ADR-0024 asked
/// the kernel not to contain.
pub const FontMetrics = struct {
    /// One glyph cell in pixels, before `scale`. Glyphs advance by this, including
    /// whatever blank margin the cell has, which is how a fixed grid needs no metrics file.
    cell: Vec2,
    /// Extra units between cells and between lines. Zero means the cells touch.
    letter_spacing: f32 = 0,
    line_spacing: f32 = 0,
    /// Set for a proportional font: `measure` and `lineHeight` then ask it, and `cell` and the
    /// spacing above are not read. Null is a grid, measured by the arithmetic below.
    measurer: ?Measurer = null,

    /// One line's height before scale: the cell's, or the measurer's.
    pub fn lineHeight(self: FontMetrics) f32 {
        return if (self.measurer) |m| m.line_height else self.cell.y;
    }

    /// The bounding box `text` would occupy at `scale`.
    ///
    /// **This mirrors `render2d.text.Layout` exactly and deliberately**, including the
    /// parts that look like details: `\r` is skipped without advancing a column so a CRLF
    /// file does not measure a trailing glyph on every line; a `\n` starts a line even at
    /// the very end, because a caller stacking blocks wants the space it asked for; and an
    /// invalid byte advances one byte and counts as one glyph, because that is what the
    /// renderer will draw a substitute for. Empty text measures zero.
    pub fn measure(self: FontMetrics, text: []const u8, scale: f32) Vec2 {
        return self.measureIn(text, scale, .{});
    }

    /// The box `text` occupies at `scale`, wrapped and aligned. For a grid this is
    /// `render2d.text`'s break rule by arithmetic: a line breaks at a space (the run consumed)
    /// or after a hyphen once a later glyph would pass the width, a word wider than the width
    /// breaks between glyphs, and `\n` always breaks. The width is the widest line, or, when it
    /// aligns, the box the lines sit in. `engine/tests/ui_text.zig` pins the two together.
    pub fn measureIn(self: FontMetrics, text: []const u8, scale: f32, wrap: Wrap) Vec2 {
        if (self.measurer) |m| return m.measure(m.context, text, scale, wrap);
        if (wrap.plans()) return self.measureLines(text, scale, wrap);
        const size = self.cell.scale(scale);

        var byte: usize = 0;
        var column: u32 = 0;
        var lines: u32 = 0;
        var max_right: f32 = 0;

        while (byte < text.len) {
            const first = text[byte];
            if (first == '\n') {
                byte += 1;
                column = 0;
                lines = @max(lines, 1) + 1;
                continue;
            }
            if (first == '\r') {
                byte += 1;
                continue;
            }
            byte += glyphLength(text, byte);

            const x = @as(f32, @floatFromInt(column)) * (size.x + self.letter_spacing);
            column += 1;
            if (lines == 0) lines = 1;
            max_right = @max(max_right, x + size.x);
        }

        if (lines == 0) return .zero;
        return .init(
            max_right,
            @as(f32, @floatFromInt(lines)) * size.y +
                @as(f32, @floatFromInt(lines - 1)) * self.line_spacing,
        );
    }

    /// The line of `text` from `start` at `scale`, wrapped at `width` (zero for none): a
    /// grid's by `render2d.text`'s rule restated below, a measurer's by its own `line`.
    pub fn lineAt(self: FontMetrics, text: []const u8, start: usize, scale: f32, width: f32) LineBreak {
        const from = @min(start, text.len);
        const limit = (Wrap{ .width = width }).widthOf();
        if (self.measurer) |m| {
            if (m.line) |f| {
                const got = f(m.context, text, from, scale, limit);
                // A measurer is above the seam and trusted no further than a caller: a line
                // that runs backwards or past the text is a line to the newline.
                if (got.end >= from and got.next >= got.end and got.next <= text.len) return got;
            }
            const newline = std.mem.indexOfScalarPos(u8, text, from, '\n') orelse return .{ .end = text.len, .next = text.len };
            return .{ .end = newline, .next = newline + 1 };
        }
        const line = self.scanLine(text, from, self.cell.scale(scale), limit);
        return .{ .end = line.end, .next = line.next };
    }

    fn measureLines(self: FontMetrics, text: []const u8, scale: f32, wrap: Wrap) Vec2 {
        const size = self.cell.scale(scale);
        const limit = wrap.widthOf();
        var widest: f32 = 0;
        var breaks: u32 = 0;
        var glyphs = false;
        var start: usize = 0;
        while (true) {
            const line = self.scanLine(text, start, size, limit);
            widest = @max(widest, line.width);
            glyphs = glyphs or line.glyphs;
            if (line.end >= text.len) break;
            breaks += 1;
            start = line.next;
        }
        if (breaks == 0 and !glyphs) return .zero;
        const lines = breaks + 1;
        const box = if (limit > 0) limit else widest;
        return .init(
            if (wrap.alignment == .left) widest else @max(box, widest),
            @as(f32, @floatFromInt(lines)) * size.y + @as(f32, @floatFromInt(lines - 1)) * self.line_spacing,
        );
    }

    const Line = struct { end: usize, next: usize, width: f32, glyphs: bool };

    /// One line of a grid from `start`: `render2d.text.scanLine` with a cell's arithmetic.
    fn scanLine(self: FontMetrics, text: []const u8, start: usize, size: Vec2, limit: f32) Line {
        var byte = start;
        var column: u32 = 0;
        var right: f32 = 0;
        var inked = false;
        var glyphs = false;
        var opportunity: ?Line = null;
        var space: ?struct { end: usize, width: f32 } = null;
        while (byte < text.len) {
            const at = byte;
            const first = text[byte];
            if (first == '\n') return .{ .end = at, .next = byte + 1, .width = right, .glyphs = glyphs };
            if (first == '\r') {
                byte += 1;
                continue;
            }
            byte += glyphLength(text, byte);
            const edge = @as(f32, @floatFromInt(column)) * (size.x + self.letter_spacing) + size.x;
            if (first == ' ') {
                if (space == null and inked) space = .{ .end = at, .width = right };
                column += 1;
                right = @max(right, edge);
                glyphs = true;
                continue;
            }
            if (space) |s| {
                opportunity = .{ .end = s.end, .next = at, .width = s.width, .glyphs = true };
                space = null;
            }
            if (limit > 0 and inked and edge > limit) {
                return opportunity orelse .{ .end = at, .next = at, .width = right, .glyphs = true };
            }
            column += 1;
            right = @max(right, edge);
            inked = true;
            glyphs = true;
            if (first == '-') opportunity = .{ .end = byte, .next = byte, .width = right, .glyphs = true };
        }
        return .{ .end = text.len, .next = text.len, .width = right, .glyphs = glyphs };
    }

    /// How many bytes one glyph consumes. A malformed sequence consumes exactly one, so a
    /// stray lead byte cannot swallow what follows it — the renderer's rule, restated
    /// because the two must agree.
    fn glyphLength(text: []const u8, at: usize) usize {
        const len = std.unicode.utf8ByteSequenceLength(text[at]) catch return 1;
        if (at + len > text.len) return 1;
        _ = std.unicode.utf8Decode(text[at..][0..len]) catch return 1;
        return len;
    }
};

/// What a widget is allowed to know about how it looks.
///
/// Held on the `Context`, replaceable between frames, **read and never written** by the
/// kernel. That last property is what makes the content-driven theme a new producer later
/// rather than a rewrite.
pub const Style = struct {
    font: FontMetrics,
    /// World units per font pixel, for every string the kernel draws.
    text_scale: f32 = 1,
    /// The height of one row of controls.
    line_height: f32,
    /// Inset from a container's edge to its contents.
    padding: Vec2,
    /// Between one widget and the next.
    spacing: f32,
    /// How thick a separator's line is. A metric rather than a literal in `separator`,
    /// because ADR-0024 asks the kernel to contain neither, and because a HUD's divider and
    /// a debug panel's are not the same weight.
    separator_thickness: f32 = 1,
    /// How wide a scroll region's bar is, and therefore how much width its contents lose.
    scrollbar: f32 = 12,
    /// How many frames a text field's caret spends visible, and then hidden.
    ///
    /// **Frames, not milliseconds.** The kernel reads no clock (I9), so anything that has
    /// to animate counts the frame number the caller passes in — which is what makes a
    /// hundred frames of a test blink the same way on every machine.
    caret_blink_frames: u32 = 30,
    /// How opaque a widget in a disabled scope is, as a fraction of its own colours' alpha
    /// (`Context.beginDisabled`). The one look every disabled widget shares, so a skin
    /// changes it in one place.
    disabled_alpha: f32 = 0.5,
    /// How long a widget must be hovered before its tooltip shows, in `Input.dt` seconds, and
    /// how wide a tooltip wraps (`game-ui.md` §4). A theme sets both from version 3.
    tooltip_delay: f32 = 0.5,
    tooltip_width: f32 = 280,
    /// What a text editor's selection is drawn under, when there is no skin to say (a skin's
    /// `selection` otherwise).
    selection: Color = .{ .r = 0.25, .g = 0.45, .b = 0.9, .a = 0.45 },
    /// What a modal dims everything under it with.
    scrim: Color = .{ .r = 0, .g = 0, .b = 0, .a = 0.5 },
    /// The focus ring's colour when the skin has no `focus` part; the accent when null.
    focus: ?Color = null,
    /// How long each transition takes, in `Input.dt` seconds (`game-ui.md` §6). A theme sets
    /// them from version 3; zero turns one off, and a `dt` of zero turns them all off.
    transitions: Transitions = .{},
    /// How far a popup or tooltip rises into place as it fades in, and how far a screen
    /// entering by `slide_up` travels, in points.
    popup_rise: f32 = 6,
    screen_rise: f32 = 24,

    text: Color,
    text_dim: Color,
    surface: Color,
    control: Color,
    control_hot: Color,
    control_active: Color,
    accent: Color,
};

const testing = std.testing;

fn testMetrics() FontMetrics {
    return .{ .cell = .init(8, 8) };
}

test "empty text measures zero" {
    try testing.expectEqual(Vec2.zero, testMetrics().measure("", 1));
}

test "one line is glyphs wide and one cell tall" {
    const m = testMetrics();
    try testing.expectEqual(Vec2.init(24, 8), m.measure("abc", 1));
    try testing.expectEqual(Vec2.init(48, 16), m.measure("abc", 2));
}

test "spacing falls between cells, not after the last one" {
    const m: FontMetrics = .{ .cell = .init(8, 8), .letter_spacing = 2 };
    // Three cells and two gaps: 8 + 2 + 8 + 2 + 8.
    try testing.expectEqual(@as(f32, 28), m.measure("abc", 1).x);
    // One cell and no gap.
    try testing.expectEqual(@as(f32, 8), m.measure("a", 1).x);
}

test "lines stack, and the widest one sets the width" {
    const m: FontMetrics = .{ .cell = .init(8, 8), .line_spacing = 4 };
    const size = m.measure("ab\nlonger", 1);
    try testing.expectEqual(@as(f32, 48), size.x);
    // Two lines and one gap: 8 + 4 + 8.
    try testing.expectEqual(@as(f32, 20), size.y);
}

test "a trailing newline is a line, because a caller stacking blocks wants the space" {
    const m = testMetrics();
    try testing.expectEqual(@as(f32, 16), m.measure("a\n", 1).y);
}

test "carriage returns do not occupy a column" {
    const m = testMetrics();
    try testing.expectEqual(m.measure("ab\ncd", 1), m.measure("ab\r\ncd", 1));
}

test "a multi-byte codepoint is one glyph, and an invalid byte is one glyph" {
    const m = testMetrics();
    // Three bytes, one cell.
    try testing.expectEqual(@as(f32, 8), m.measure("\u{4e00}", 1).x);
    // A lone continuation byte is one substitute, and does not eat its neighbour.
    try testing.expectEqual(@as(f32, 16), m.measure("\x80a", 1).x);
    // A truncated sequence substitutes **per byte** rather than swallowing what follows a
    // stray lead byte — two glyphs here, not one. The renderer decodes it the same way, and
    // that agreement is the point: this is the arithmetic `ui.md` §8's drift test pins.
    try testing.expectEqual(@as(f32, 16), m.measure("\xe4\xb8", 1).x);
}

test "a measurer, when set, measures and sets the line height, and the grid is not read" {
    const Fake = struct {
        width: f32,
        fn measure(context: *const anyopaque, text: []const u8, scale: f32, _: Wrap) Vec2 {
            const self: *const @This() = @ptrCast(@alignCast(context));
            return .init(self.width * @as(f32, @floatFromInt(text.len)) * scale, 13 * scale);
        }
    };
    const fake: Fake = .{ .width = 3 };
    const m: FontMetrics = .{ .cell = .init(8, 8), .measurer = .{ .context = &fake, .measure = Fake.measure, .line_height = 13 } };
    try testing.expectEqual(Vec2.init(18, 26), m.measure("abc", 2));
    try testing.expectEqual(@as(f32, 13), m.lineHeight());
    try testing.expectEqual(@as(f32, 8), testMetrics().lineHeight());
}

test "a grid wraps and aligns by render2d's rule" {
    const m = testMetrics();
    // "aa bb" fills 40 exactly; "cc" wraps, the run of spaces consumed.
    try testing.expectEqual(Vec2.init(40, 16), m.measureIn("aa bb   cc", 1, .{ .width = 40 }));
    // A long word breaks inside itself; one glyph wider than the width still takes a line.
    try testing.expectEqual(Vec2.init(24, 24), m.measureIn("abcdefg", 1, .{ .width = 24 }));
    try testing.expectEqual(Vec2.init(8, 16), m.measureIn("ab", 1, .{ .width = 4 }));
    // Aligned, the box is the wrap, or the widest line when nothing wraps.
    try testing.expectEqual(Vec2.init(40, 16), m.measureIn("ab\nabcd", 1, .{ .width = 40, .alignment = .center }));
    try testing.expectEqual(Vec2.init(48, 32), m.measureIn("a\nabc", 2, .{ .alignment = .right }));
    // Neither wrapping nor aligning is the measure that was always there.
    try testing.expectEqual(m.measure("ab cd\nef", 1), m.measureIn("ab cd\nef", 1, .{ .width = -1 }));
    try testing.expectEqual(Vec2.zero, m.measureIn("", 1, .{ .width = 10 }));
    try testing.expectEqual(Vec2.init(0, 16), m.measureIn("\n", 1, .{ .width = 10 }));
}
