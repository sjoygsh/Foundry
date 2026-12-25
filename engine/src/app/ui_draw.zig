//! The walker: one `ui.DrawList`, turned into `render2d` calls.
//!
//! `ui` is L1 and cannot see a renderer; `render2d` is L3 and has never heard of a widget
//! (ADR-0024). `app` is the only layer that can see both, so this is where the two
//! vocabularies meet — and it is deliberately the *only* place, because a second translator
//! is a second thing that can disagree with the kernel about where a rectangle goes.
//!
//! It is small on purpose: a switch over six commands, a clip stack, a colour conversion,
//! and a table lookup that turns the kernel's image numbers into textures. That smallness is
//! the argument for the seam. What the seam costs is named below and answered with `Font`.
//! The image commands measure no text, so they cost nothing there; their hazard is a number
//! that names nothing, and the answer is to draw nothing (ADR-0041).
//!
//! **The hazard is measurement drift** (`ui.md` §8). The kernel lays text out with
//! `ui.FontMetrics.measure`; the renderer draws it with `render2d.measureText`. Neither can
//! see the other, so nothing in the type system stops them disagreeing about how wide a
//! string is — and when they do, the UI clips text it thought would fit and the symptom
//! appears nowhere near the cause. `Font` is the answer: it holds the renderer's font and
//! the spacing *once*, produces the kernel's metrics from them, and is what the walker
//! draws with, so the measuring and the drawing cannot be given different numbers. The
//! arithmetic underneath is still two implementations, and that is what
//! `engine/tests/ui_text.zig` pins across a fixed corpus.
//!
//! Design: `docs/design/ui.md` §8.

const std = @import("std");
const core = @import("core");
const asset = @import("asset");
const render2d = @import("render2d");
const ui = @import("ui");

const Rect = core.math.Rect;
const log = core.log.scoped(.app);

/// How deep clipping may nest before the walker stops narrowing it.
///
/// A UI three panels deep with a scrolling list in each is nowhere near this. Past it the
/// walker keeps *counting* depth so that pops stay balanced, and simply leaves the clip
/// where it was — too little clipping is a cosmetic bug, while losing the balance would
/// leave the rest of the frame clipped to a panel.
const max_clip_depth = 16;

/// The font the kernel measures with and the walker draws with, in one value: a bitmap grid
/// or a scalable face (`text.md` §8).
///
/// **This is the only sanctioned way to build a `ui.FontMetrics`.** The kernel needs a font's
/// measurements; the renderer needs the same font and spacing to draw. Deriving both from one
/// value is what makes them agree by construction rather than by everyone remembering to pass
/// the same numbers twice.
pub const Font = union(enum) {
    bitmap: Bitmap,
    /// Borrowed, and **it must not move** while a style built from it is in use: the
    /// measurer `metrics` returns points at it. A resolved theme keeps its own in its arena.
    face: *const Face,

    /// A bitmap font with its spacing.
    pub fn ofBitmap(font: render2d.BitmapFont, letter_spacing: f32, line_spacing: f32) Font {
        return .{ .bitmap = .{ .font = font, .letter_spacing = letter_spacing, .line_spacing = line_spacing } };
    }

    /// What `ui.Style.font` should be set to.
    pub fn metrics(self: Font) ui.FontMetrics {
        return switch (self) {
            .bitmap => |b| b.metrics(),
            .face => |f| f.metrics(),
        };
    }
};

/// A `render2d` bitmap font and the spacing it is laid out with.
///
/// The pairing exists because `render2d.BitmapFont` has no spacing fields: spacing is a
/// property of how a font is *used*, so it lives with the style, and this is the value the
/// style is built from.
pub const Bitmap = struct {
    font: render2d.BitmapFont,
    /// Extra units between cells and between lines, exactly as `render2d.TextOptions`
    /// means them: not scaled, so a bigger `text_scale` does not spread the letters.
    letter_spacing: f32 = 0,
    line_spacing: f32 = 0,

    /// `BitmapFont.cell` is in pixels and `FontMetrics.cell` is in pixels before scale, so
    /// this is a widening and nothing more — which is the point: a conversion with arithmetic
    /// in it is a conversion that can be wrong.
    pub fn metrics(self: Bitmap) ui.FontMetrics {
        return .{
            .cell = .init(
                @floatFromInt(self.font.cell.width),
                @floatFromInt(self.font.cell.height),
            ),
            .letter_spacing = self.letter_spacing,
            .line_spacing = self.line_spacing,
        };
    }
};

/// A scalable face as the kernel and the walker use it (`text.md` §8).
///
/// The face's pixel size is whole **device** pixels; the kernel works in points. `pixel_scale`
/// is the window's pixels per point, so a glyph drawn at `1 / pixel_scale` points a face pixel
/// lands one to one on the display, and a theme that names 14 points is sharp at any scale.
pub const Face = struct {
    /// The registry the font is resolved in, on every measure and draw, so a reloaded font is
    /// the one used.
    assets: *asset.Registry,
    /// `face.fallbacks` are the fonts a glyph the face lacks is drawn from (ADR-0100): the
    /// chosen language's, borrowed, and set again when the language changes
    /// (`Theme.useFallbacks`).
    face: render2d.Face,
    pixel_scale: f32 = 1,
    /// In points, unscaled, as `Bitmap`'s are.
    letter_spacing: f32 = 0,
    line_spacing: f32 = 0,

    /// The kernel's metrics: a measurer that walks `render2d.measureFace`, the walk drawing
    /// uses. A font that does not resolve measures zero and has no line height, and draws
    /// nothing.
    pub fn metrics(self: *const Face) ui.FontMetrics {
        // The first font's alone: a line of mixed scripts keeps the face's height (ADR-0100).
        const line_height = if (render2d.resolveFont(self.assets, self.face.font)) |font|
            render2d.text.FaceMetrics.of(font.font, self.face.pixel_size).line_height / self.pixel_scale
        else
            0;
        return .{
            .cell = .zero,
            .measurer = .{ .context = self, .measure = measureThrough, .line_height = line_height, .line = lineThrough },
        };
    }

    /// The face and options `drawFaceText` and `measureFace` are both given for text at
    /// `scale`, the kernel's text scale.
    ///
    /// **Each scale is rasterized at its own whole pixel size**, not magnified from the
    /// theme's: text at 1.5 times a 14-pixel face is drawn from 21-pixel glyphs, one texel to
    /// one display pixel, so a heading is as sharp as the body. Past the pages' range the
    /// nearest size they hold is scaled, which is the only case a glyph is magnified.
    pub fn at(self: *const Face, position: core.math.Vec2, scale: f32) Placed {
        const base: f32 = @floatFromInt(self.face.pixel_size);
        const want = if (std.math.isFinite(scale) and scale > 0) base * scale else base;
        const pixels = std.math.clamp(@round(want), @as(f32, @floatFromInt(render2d.glyphs.min_pixel_size)), @as(f32, @floatFromInt(render2d.glyphs.max_pixel_size)));
        const magnify = if (pixels == @round(want)) 1 else want / pixels;
        return .{
            .face = .{ .font = self.face.font, .pixel_size = @intFromFloat(pixels), .fallbacks = self.face.fallbacks },
            .options = .{
                .position = position,
                .scale = magnify / self.pixel_scale,
                .letter_spacing = self.letter_spacing,
                .line_spacing = self.line_spacing,
            },
        };
    }

    pub const Placed = struct {
        face: render2d.Face,
        options: render2d.TextOptions,
    };

    fn lineThrough(context: *const anyopaque, text: []const u8, start: usize, scale: f32, width: f32) ui.LineBreak {
        const self: *const Face = @ptrCast(@alignCast(context));
        const fonts = render2d.resolveFace(self.assets, self.face) orelse return .{ .end = text.len, .next = text.len };
        var placed = self.at(.zero, scale);
        placed.options.wrap_width = width;
        const line = render2d.faceLineAt(fonts.fonts(), placed.face, text, start, placed.options);
        return .{ .end = line.end, .next = line.next };
    }

    fn measureThrough(context: *const anyopaque, text: []const u8, scale: f32, wrap: ui.Wrap) core.math.Vec2 {
        const self: *const Face = @ptrCast(@alignCast(context));
        const fonts = render2d.resolveFace(self.assets, self.face) orelse return .zero;
        var placed = self.at(.zero, scale);
        wrapInto(&placed.options, wrap);
        return render2d.measureFace(fonts.fonts(), placed.face, text, placed.options);
    }
};

pub const Options = struct {
    /// The sort layer every command in the list is submitted at.
    ///
    /// **One layer for the whole list, deliberately.** The kernel's order *is* paint
    /// order (`ui.draw`), and the batcher breaks ties on submission order within a layer,
    /// so walking the list in order reproduces it exactly. Spreading commands across
    /// layers would sort the UI against itself.
    ///
    /// It is a parameter because the UI shares a view with whatever else the caller draws
    /// in screen space; this is how the caller says which is on top.
    layer: i16 = 0,
    /// Where solid rectangles come from, or null for the renderer's blank patch.
    ///
    /// **A region of the font's own texture is the point.** The batcher breaks a batch
    /// whenever the texture changes, so a rectangle from the blank followed by a glyph from the
    /// font is two batches however close they are. A patch of solid colour inside the font's
    /// texture — `solidRegion` finds one — puts both in one texture without changing the order
    /// anything is drawn in (`hardening.md` §8).
    ///
    /// A region whose texture no longer resolves, or that names no part of it, is not used:
    /// the blank is, without a word, because this runs every frame. The warning belongs to
    /// `solidRegion`, which runs when content changes.
    solid: ?render2d.Region = null,
    /// What each `ui.ImageRef` means: the texture at that index. The caller's table, built
    /// with the numbers it gave the kernel; a theme builds one from its atlas (Step 5). A game
    /// with pictures of its own (`ui.Screen.imageAt`) gives a longer one, whose first entry is
    /// still the theme's (`Theme.images`).
    ///
    /// A reference past the table's end, to a texture no longer loaded, or to a rectangle not
    /// wholly inside its texture draws nothing, without a word, because this runs every
    /// frame. Whoever builds the table checks it when content changes, as `solidRegion` does.
    images: []const render2d.TextureHandle = &.{},
};

/// A patch of solid colour inside a texture, in texels from its top-left: what content
/// declares, before it is checked against the texture actually loaded.
pub const SolidPatch = struct {
    x: u32,
    y: u32,
    width: u32,
    height: u32,
};

/// The region `patch` names in `texture`, for `Options.solid`, or null with a warning when the
/// texture is not loaded or the patch is empty or does not lie wholly inside it.
///
/// **Resolve it again whenever the texture may have been replaced** — a content or asset
/// reload — and hold no result across one: a region names the texture it was cut from, and a
/// font a mod replaced may be another size with nothing solid where the old patch was. Nothing
/// here can see whether the texels really are solid; content that moves the patch has to say
/// so where it points at the font.
pub fn solidRegion(
    r: *render2d.Renderer,
    texture: render2d.TextureHandle,
    patch: SolidPatch,
) ?render2d.Region {
    const size = r.textureSize(texture) orelse {
        log.warn("ui solid patch: the font texture is not loaded; using the renderer's blank", .{});
        return null;
    };
    const right = @as(u64, patch.x) + patch.width;
    const bottom = @as(u64, patch.y) + patch.height;
    if (patch.width == 0 or patch.height == 0 or right > size.width or bottom > size.height) {
        log.warn("ui solid patch at {d},{d}, {d}x{d}, is not inside the {d}x{d} font texture; using the renderer's blank", .{
            patch.x, patch.y, patch.width, patch.height, size.width, size.height,
        });
        return null;
    }
    return render2d.Region.whole(texture, size).sub(patch.x, patch.y, patch.width, patch.height);
}

/// A texture the caller's table names, and its size, or null when nothing usable is there.
const Resolved = struct { texture: render2d.TextureHandle, size: render2d.Extent2D };

fn resolveImage(r: *render2d.Renderer, images: []const render2d.TextureHandle, ref: ui.ImageRef) ?Resolved {
    if (ref.index() >= images.len) return null;
    const texture = images[ref.index()];
    const size = r.textureSize(texture) orelse return null;
    return .{ .texture = texture, .size = size };
}

/// The texels at `x, y, w, h`, or null unless the rectangle is non-empty and wholly inside.
fn cut(image: Resolved, x: u32, y: u32, w: u32, h: u32) ?render2d.Region {
    if (w == 0 or h == 0) return null;
    if (@as(u64, x) + w > image.size.width or @as(u64, y) + h > image.size.height) return null;
    return render2d.Region.whole(image.texture, image.size).sub(x, y, w, h);
}

/// Whether `region` still names a non-empty part of a live texture. Cheap enough to ask every
/// frame: one handle lookup and a few comparisons.
fn usableSolid(r: *render2d.Renderer, region: render2d.Region) bool {
    if (r.textureSize(region.texture) == null or region.size_px.isEmpty()) return false;
    const uv = region.uv;
    for ([_]f32{ uv.x, uv.y, uv.w, uv.h }) |v| if (!std.math.isFinite(v)) return false;
    // A little slack past 1: a patch flush with the far edge of a texture whose size is not a
    // power of two can land a rounding step beyond it.
    const slack = 1e-5;
    return uv.x >= 0 and uv.y >= 0 and uv.w > 0 and uv.h > 0 and
        uv.x + uv.w <= 1 + slack and uv.y + uv.h <= 1 + slack;
}

/// Draws `list` into `view`.
///
/// `view` must be a **screen-space, +Y down** space — `render2d.ViewId.screen` is the one
/// every caller already has. The kernel's rectangles are in the points the pointer is
/// reported in, with the origin at the top-left, and drawing them through a Y-up camera
/// would mirror the whole UI vertically. That is left as a documented precondition rather
/// than a check: the renderer does not expose a view's axis, and the failure is a UI that
/// is visibly upside down rather than one that is subtly wrong.
///
/// The renderer's view and clip are **restored on the way out**, so this composes with a
/// caller that was in the middle of its own frame.
pub fn draw(
    list: *const ui.DrawList,
    r: *render2d.Renderer,
    font: Font,
    view: render2d.ViewId,
    options: Options,
) render2d.RendererError!void {
    const previous_view = r.currentView();
    const previous_clip = r.currentClip();
    try r.setView(view);
    defer {
        // Both can only fail with `NotRecording`, and a frame that ended underneath the
        // walker has nothing left to restore.
        r.setClip(previous_clip) catch {};
        r.setView(previous_view) catch {};
    }

    // The blank is on the renderer precisely so that every UI does not grow its own.
    const solid = if (options.solid) |s| (if (usableSolid(r, s)) s else r.blankRegion()) else r.blankRegion();

    // What to restore to when each open clip is popped.
    var open: [max_clip_depth]?Rect = undefined;
    var depth: usize = 0;

    for (list.items()) |command| switch (command) {
        .rect => |c| try r.drawSprite(.{
            .texture = solid.texture,
            .uv = solid.uv,
            // The kernel's rectangles are top-left anchored, which is `origin` zero in a
            // Y-down space — the same convention `drawText` uses for its own positions.
            .position = .init(c.bounds.x, c.bounds.y),
            .size = .init(c.bounds.w, c.bounds.h),
            .origin = .init(0, 0),
            .tint = tintOf(c.color),
            .layer = options.layer,
        }),
        .image => |c| {
            const image = resolveImage(r, options.images, c.source.image) orelse continue;
            const region = cut(image, c.source.x, c.source.y, c.source.w, c.source.h) orelse continue;
            try r.drawSprite(.{
                .texture = region.texture,
                .uv = region.uv,
                .position = .init(c.bounds.x, c.bounds.y),
                .size = .init(c.bounds.w, c.bounds.h),
                .origin = .init(0, 0),
                .tint = tintOf(c.tint),
                .layer = options.layer,
            });
        },
        .nine_slice => |c| {
            const image = resolveImage(r, options.images, c.source.image) orelse continue;
            // The whole source first: a nine-slice that reaches past its image draws none of
            // itself rather than the pieces that happen to fit.
            _ = cut(image, c.source.x, c.source.y, c.source.w, c.source.h) orelse continue;
            const pieces = ui.nineSlice(c);
            for (pieces.slice()) |piece| {
                const region = cut(image, piece.x, piece.y, piece.w, piece.h) orelse continue;
                try r.drawSprite(.{
                    .texture = region.texture,
                    .uv = region.uv,
                    .position = .init(piece.dest.x, piece.dest.y),
                    .size = .init(piece.dest.w, piece.dest.h),
                    .origin = .init(0, 0),
                    .tint = tintOf(c.tint),
                    .layer = options.layer,
                });
            }
        },
        .text => |c| switch (font) {
            .bitmap => |b| {
                var text_options: render2d.TextOptions = .{
                    .position = c.at,
                    .scale = c.scale,
                    .tint = tintOf(c.color),
                    .layer = options.layer,
                    .letter_spacing = b.letter_spacing,
                    .line_spacing = b.line_spacing,
                };
                wrapInto(&text_options, c.wrap);
                try r.drawText(b.font, list.textOf(c.text), text_options);
            },
            .face => |f| {
                const placed = f.at(c.at, c.scale);
                var text_options = placed.options;
                wrapInto(&text_options, c.wrap);
                text_options.tint = tintOf(c.color);
                text_options.layer = options.layer;
                // Text whose scale changes every frame draws from distance glyphs (ADR-0098).
                text_options.distance = c.distance;
                // A font that no longer resolves draws nothing, without a word, because this
                // runs every frame: whoever resolved the face reports it when content changes.
                r.drawFaceText(f.assets, placed.face, list.textOf(c.text), text_options) catch |err| switch (err) {
                    error.InvalidFont => {},
                    else => |e| return e,
                };
            },
        },
        // Already intersected with everything outside it by the kernel, so the walker
        // applies the rectangle it is given rather than doing the arithmetic twice.
        .clip_push => |bounds| {
            if (depth < max_clip_depth) {
                open[depth] = r.currentClip();
                try r.setClip(bounds);
            } else if (depth == max_clip_depth) {
                log.warn("ui clip nesting deeper than {d}; not narrowing further", .{max_clip_depth});
            }
            depth += 1;
        },
        .clip_pop => {
            // A list is data, and from M7 a list a mod described, so an unbalanced one is
            // reported rather than asserted (CLAUDE.md §7).
            if (depth == 0) {
                log.warn("ui draw list popped a clip it never pushed", .{});
            } else {
                depth -= 1;
                if (depth < max_clip_depth) try r.setClip(open[depth]);
            }
        },
    };
}

/// The kernel's wrap, as `render2d` takes it: the same width in the same units, and the same
/// three alignments, passed through and never recomputed, so a line breaks where it was
/// measured to (`game-ui.md` §3).
fn wrapInto(options: *render2d.TextOptions, wrap: ui.Wrap) void {
    options.wrap_width = wrap.width;
    options.alignment = switch (wrap.alignment) {
        .left => .left,
        .center => .center,
        .right => .right,
    };
}

/// `ui.Color` and `render2d.Color` are the same four linear components in the same order,
/// declared twice because `ui` cannot see `render2d`. This function is the whole of what
/// that costs, and it is here rather than on either type because neither may name the
/// other (`ui/style.zig`).
fn tintOf(c: ui.Color) render2d.Color {
    return .{ .r = c.r, .g = c.g, .b = c.b, .a = c.a };
}

// -- tests ---------------------------------------------------------------------------

const testing = std.testing;
const rhi = @import("rhi");

/// A renderer on the current backend, plus a font whose texture actually exists.
const Fixture = struct {
    device: *rhi.Device,
    renderer: render2d.Renderer,
    font: Font,
    ctx: ui.Context,

    fn init() !Fixture {
        const gpa = testing.allocator;

        const device = try rhi.Device.init(gpa, .{});
        errdefer device.deinit();

        var renderer = try render2d.Renderer.init(gpa, device, .{ .quads_per_buffer = 256 });
        errdefer renderer.deinit();

        // A 128x48 sheet of 8x8 cells, which is the shape both samples' fonts have.
        var image = try asset.Image.alloc(gpa, 128, 48);
        defer image.deinit(gpa);
        @memset(image.pixels, 0xFF);
        const texture = try renderer.createTexture(image, .{ .label = "walker font" });

        const font: Font = .{ .bitmap = .{
            .font = .{
                .glyphs = .whole(texture, .{ .width = 128, .height = 48 }),
                .cell = .{ .width = 8, .height = 8 },
                .columns = 16,
                .glyph_count = 96,
            },
            .line_spacing = 4,
        } };

        return .{
            .device = device,
            .renderer = renderer,
            .font = font,
            .ctx = .init(gpa, testStyle(font)),
        };
    }

    fn deinit(self: *Fixture) void {
        self.ctx.deinit();
        self.renderer.deinit();
        self.device.deinit();
    }

    fn beginFrame(self: *Fixture) !void {
        try self.renderer.begin(.{ .camera = .{ .viewport = .init(0, 0, 800, 600) } });
    }

    /// Everything after the game has submitted, which is where the batches are counted.
    fn endFrame(self: *Fixture) !void {
        const frame = try self.device.beginFrame();
        const cmd = try self.device.beginCommandBuffer();
        try self.renderer.prepare(cmd, frame);

        const pass = try cmd.beginRenderPass(.{
            .label = "walker",
            .color = &.{.{
                .texture = frame.surface_texture,
                .load = .{ .clear = .{ .color = .{ 0, 0, 0, 1 } } },
                .store = .store,
                .initial_state = .undefined,
                .final_state = .present,
            }},
        });
        try self.renderer.record(pass);
        pass.end();
        try cmd.submit();
        try self.device.endFrame();
    }
};

fn testStyle(font: Font) ui.Style {
    return .{
        .font = font.metrics(),
        .text_scale = 2,
        .line_height = 20,
        .padding = .init(4, 4),
        .spacing = 2,
        .text = .white,
        .text_dim = .{ .r = 0.5, .g = 0.5, .b = 0.5, .a = 1 },
        .surface = .{ .r = 0, .g = 0, .b = 0, .a = 0.6 },
        .control = .{ .r = 0.2, .g = 0.2, .b = 0.2, .a = 1 },
        .control_hot = .{ .r = 0.3, .g = 0.3, .b = 0.3, .a = 1 },
        .control_active = .{ .r = 0.4, .g = 0.4, .b = 0.4, .a = 1 },
        .accent = .{ .r = 0.2, .g = 0.5, .b = 0.9, .a = 1 },
    };
}

test "the metrics a font produces are the font's own numbers" {
    const font: Font = .{ .bitmap = .{
        .font = .{
            .glyphs = .whole(.none, .{ .width = 128, .height = 48 }),
            .cell = .{ .width = 6, .height = 11 },
            .columns = 16,
            .glyph_count = 96,
        },
        .letter_spacing = 1.5,
        .line_spacing = 3,
    } };

    const metrics = font.metrics();
    try testing.expectEqual(core.math.Vec2.init(6, 11), metrics.cell);
    try testing.expectEqual(@as(f32, 1.5), metrics.letter_spacing);
    try testing.expectEqual(@as(f32, 3), metrics.line_spacing);
}

test "a solid patch in the font's own texture puts a fill and its label in one batch" {
    var fx = try Fixture.init();
    defer fx.deinit();

    const solid = solidRegion(&fx.renderer, fx.font.bitmap.font.glyphs.texture, .{ .x = 122, .y = 42, .width = 4, .height = 4 }).?;

    // A button: a fill and then its label. From the blank that is two textures, so two batches.
    for ([_]?render2d.Region{ null, solid }, [_]u32{ 2, 1 }) |choice, batches| {
        try fx.beginFrame();
        fx.ctx.begin(.at(.init(-1, -1), .up), .init(0, 0, 800, 600));
        _ = try ui.widget.buttonIn(&fx.ctx, ui.Id.root.child("ok"), "Save", .init(10, 10, 100, 20));
        fx.ctx.end();
        try draw(&fx.ctx.list, &fx.renderer, fx.font, .screen, .{ .solid = choice });
        try fx.endFrame();

        const stats = fx.renderer.frameStats();
        try testing.expectEqual(@as(u32, 5), stats.sprites);
        try testing.expectEqual(batches, stats.batches);
    }
}

test "a solid region whose texture is gone, or that names nothing, draws from the blank" {
    var fx = try Fixture.init();
    defer fx.deinit();
    const gpa = testing.allocator;

    var image = try asset.Image.alloc(gpa, 8, 8);
    defer image.deinit(gpa);
    @memset(image.pixels, 0xFF);
    const doomed = try fx.renderer.createTexture(image, .{ .label = "doomed" });
    const stale = solidRegion(&fx.renderer, doomed, .{ .x = 2, .y = 2, .width = 4, .height = 4 }).?;
    fx.renderer.destroyTexture(doomed);

    const font_texture = fx.font.bitmap.font.glyphs.texture;
    const empty: render2d.Region = .{ .texture = font_texture, .uv = .{}, .size_px = .{} };
    const beyond: render2d.Region = .{
        .texture = font_texture,
        .uv = .{ .x = 0.9, .y = 0, .w = 0.5, .h = 0.1 },
        .size_px = .{ .width = 4, .height = 4 },
    };

    var list: ui.DrawList = .{};
    defer list.deinit(gpa);
    try list.addRect(gpa, .init(0, 0, 10, 10), .white);

    for ([_]render2d.Region{ stale, empty, beyond }) |bad| {
        try fx.beginFrame();
        try draw(&list, &fx.renderer, fx.font, .screen, .{ .solid = bad });
        try fx.endFrame();
        // Still drawn, and drawn exactly as it would be with no region at all.
        try testing.expectEqual(@as(u32, 1), fx.renderer.frameStats().sprites);
        const drawn = fx.renderer.batcher.items.items[0].sprite;
        try testing.expect(drawn.texture.eql(fx.renderer.blankRegion().texture));
        try testing.expectEqual(fx.renderer.blankRegion().uv, drawn.uv);
    }
}

test "a solid patch is refused unless it is non-empty and wholly inside the texture as loaded" {
    var fx = try Fixture.init();
    defer fx.deinit();
    const texture = fx.font.bitmap.font.glyphs.texture;

    // Flush with the far corner of the 128x48 sheet is inside.
    const corner = solidRegion(&fx.renderer, texture, .{ .x = 124, .y = 44, .width = 4, .height = 4 }).?;
    try testing.expectEqual(render2d.Extent2D{ .width = 4, .height = 4 }, corner.size_px);
    try testing.expectEqual(@as(f32, 124.0 / 128.0), corner.uv.x);
    try testing.expectEqual(@as(f32, 44.0 / 48.0), corner.uv.y);

    for ([_]SolidPatch{
        .{ .x = 125, .y = 0, .width = 4, .height = 4 },
        .{ .x = 0, .y = 45, .width = 4, .height = 4 },
        .{ .x = 0, .y = 0, .width = 0, .height = 4 },
        .{ .x = std.math.maxInt(u32), .y = 0, .width = 2, .height = 2 },
    }) |bad| {
        try testing.expect(solidRegion(&fx.renderer, texture, bad) == null);
    }

    // A font a mod replaced with a smaller sheet has nothing where the old patch was, and a
    // font that has been unloaded has nothing at all.
    var small = try asset.Image.alloc(testing.allocator, 64, 24);
    defer small.deinit(testing.allocator);
    @memset(small.pixels, 0xFF);
    const replacement = try fx.renderer.createTexture(small, .{ .label = "smaller font" });
    try testing.expect(solidRegion(&fx.renderer, replacement, .{ .x = 122, .y = 42, .width = 4, .height = 4 }) == null);
    fx.renderer.destroyTexture(replacement);
    try testing.expect(solidRegion(&fx.renderer, replacement, .{ .x = 2, .y = 2, .width = 4, .height = 4 }) == null);
}

test "an empty list draws nothing and disturbs nothing" {
    var fx = try Fixture.init();
    defer fx.deinit();

    try fx.beginFrame();
    fx.ctx.begin(.at(.init(-1, -1), .up), .init(0, 0, 800, 600));
    fx.ctx.end();

    try draw(&fx.ctx.list, &fx.renderer, fx.font, .screen, .{});
    // The walker put the renderer back where it found it, which is what makes it safe to
    // call halfway through a frame the game is still submitting.
    try testing.expectEqual(render2d.ViewId.world, fx.renderer.currentView());
    try testing.expectEqual(@as(?Rect, null), fx.renderer.currentClip());

    try fx.endFrame();
    try testing.expectEqual(@as(u32, 0), fx.renderer.frameStats().sprites);
}

test "a rectangle becomes one sprite and a label becomes its glyphs" {
    var fx = try Fixture.init();
    defer fx.deinit();

    try fx.beginFrame();
    fx.ctx.begin(.at(.init(-1, -1), .up), .init(0, 0, 800, 600));
    _ = try ui.widget.buttonIn(&fx.ctx, ui.Id.root.child("ok"), "Save", .init(10, 10, 100, 20));
    fx.ctx.end();

    try draw(&fx.ctx.list, &fx.renderer, fx.font, .screen, .{});
    try fx.endFrame();

    const stats = fx.renderer.frameStats();
    try testing.expectEqual(@as(u32, 4), stats.glyphs);
    // The fill, plus one sprite per glyph: a glyph is a sprite, here as everywhere.
    try testing.expectEqual(@as(u32, 5), stats.sprites);
}

test "a wrapped, aligned text command draws where the kernel measured it" {
    var fx = try Fixture.init();
    defer fx.deinit();

    try fx.beginFrame();
    // Eight-unit cells in 40: "aa bb" fills the first line, "cc" is centred on the second.
    try fx.ctx.list.addTextIn(testing.allocator, .init(10, 10), "aa bb cc", .white, 1, .{ .width = 40, .alignment = .center });
    try draw(&fx.ctx.list, &fx.renderer, fx.font, .screen, .{});
    // Against the first glyph, whatever point of a glyph's sprite its position names: the last
    // 'c' is one line down (a cell and the fixture's 4 of line spacing), and 12 + 8 to the
    // right of where the first 'a' began.
    const items = fx.renderer.batcher.items.items;
    const first = items[0].sprite.position;
    const last = items[items.len - 1].sprite.position;
    try testing.expectEqual(core.math.Vec2.init(first.x + 12 + 8, first.y + 8 + 4), last);
    try fx.endFrame();
}

test "a clip in the list becomes a batch break" {
    var fx = try Fixture.init();
    defer fx.deinit();
    const gpa = testing.allocator;

    // Three rectangles, all from the blank texture at one layer. Nothing else about them
    // differs, so whether that is one batch or three is entirely the clip's doing — which
    // is what makes this a test of step 3's batch break rather than of texture changes.
    var plain: ui.DrawList = .{};
    defer plain.deinit(gpa);
    try plain.addRect(gpa, .init(0, 0, 10, 10), .white);
    try plain.addRect(gpa, .init(5, 5, 10, 10), .white);
    try plain.addRect(gpa, .init(20, 20, 10, 10), .white);

    var clipped: ui.DrawList = .{};
    defer clipped.deinit(gpa);
    try clipped.addRect(gpa, .init(0, 0, 10, 10), .white);
    try clipped.pushClip(gpa, .init(0, 0, 50, 50));
    try clipped.addRect(gpa, .init(5, 5, 10, 10), .white);
    _ = try clipped.popClip(gpa);
    try clipped.addRect(gpa, .init(20, 20, 10, 10), .white);

    try fx.beginFrame();
    try draw(&plain, &fx.renderer, fx.font, .screen, .{});
    try fx.endFrame();
    try testing.expectEqual(@as(u32, 1), fx.renderer.frameStats().batches);

    try fx.beginFrame();
    try draw(&clipped, &fx.renderer, fx.font, .screen, .{});
    try fx.endFrame();
    try testing.expectEqual(@as(u32, 3), fx.renderer.frameStats().batches);
}

test "a panel clips the widgets described inside it" {
    var fx = try Fixture.init();
    defer fx.deinit();

    // Straight through the widget set this time: what the walker sees is whatever
    // `beginPanel` decided, and the clip it applies is the panel's own rectangle.
    try fx.beginFrame();
    fx.ctx.begin(.at(.init(-1, -1), .up), .init(0, 0, 800, 600));
    try ui.widget.beginPanel(&fx.ctx, fx.ctx.childId("stats"), .init(10, 10, 200, 100));
    try ui.widget.label(&fx.ctx, "hello");
    try ui.widget.endPanel(&fx.ctx);
    fx.ctx.end();

    try draw(&fx.ctx.list, &fx.renderer, fx.font, .screen, .{});
    try fx.endFrame();

    const stats = fx.renderer.frameStats();
    // The surface, then five glyphs; the surface is drawn before the clip is pushed and
    // the glyphs after it, so they cannot share a batch.
    try testing.expectEqual(@as(u32, 5), stats.glyphs);
    try testing.expectEqual(@as(u32, 6), stats.sprites);
    try testing.expectEqual(@as(u32, 2), stats.batches);
}

test "an unbalanced list is walked anyway, and leaves no clip behind" {
    var fx = try Fixture.init();
    defer fx.deinit();
    const gpa = testing.allocator;

    // Not something the widget set can produce — `endPanel` always pops — but a list is
    // data, and from M7 it is data a mod described.
    var list: ui.DrawList = .{};
    defer list.deinit(gpa);
    try list.pushClip(gpa, .init(0, 0, 50, 50));
    try list.addRect(gpa, .init(0, 0, 10, 10), .white);
    // A pop with nothing open. The kernel refuses to record one, so it is appended here.
    try list.commands.append(gpa, .clip_pop);
    try list.commands.append(gpa, .clip_pop);

    try fx.beginFrame();
    try fx.renderer.setClip(Rect.init(1, 2, 3, 4));
    try draw(&list, &fx.renderer, fx.font, .screen, .{});

    // The clip the caller had is back, unpushed rectangles and stray pops notwithstanding.
    try testing.expectEqual(Rect.init(1, 2, 3, 4), fx.renderer.currentClip().?);
    try fx.endFrame();
    try testing.expectEqual(@as(u32, 1), fx.renderer.frameStats().sprites);
}

test "clipping deeper than the walker tracks still balances" {
    var fx = try Fixture.init();
    defer fx.deinit();
    const gpa = testing.allocator;

    var list: ui.DrawList = .{};
    defer list.deinit(gpa);
    for (0..max_clip_depth + 4) |i| {
        const edge: f32 = @floatFromInt(i);
        try list.pushClip(gpa, .init(edge, edge, 400, 400));
    }
    for (0..max_clip_depth + 4) |_| _ = try list.popClip(gpa);

    try fx.beginFrame();
    try draw(&list, &fx.renderer, fx.font, .screen, .{});
    try testing.expectEqual(@as(?Rect, null), fx.renderer.currentClip());
    try fx.endFrame();
}

/// A 64x32 atlas beside the fixture's font, and the table that names both.
fn withAtlas(fx: *Fixture) !render2d.TextureHandle {
    var image = try asset.Image.alloc(testing.allocator, 64, 32);
    defer image.deinit(testing.allocator);
    @memset(image.pixels, 0xFF);
    return fx.renderer.createTexture(image, .{ .label = "walker atlas" });
}

test "an image draws one sprite from the rectangle of the texture its number names" {
    var fx = try Fixture.init();
    defer fx.deinit();
    const gpa = testing.allocator;
    const atlas = try withAtlas(&fx);
    const table = [_]render2d.TextureHandle{ fx.font.bitmap.font.glyphs.texture, atlas };

    var list: ui.DrawList = .{};
    defer list.deinit(gpa);
    const tint: ui.Color = .{ .r = 1, .g = 0.5, .b = 0.25, .a = 0.75 };
    try list.addImage(gpa, .init(10, 20, 32, 16), .{ .image = .of(1), .x = 16, .y = 8, .w = 8, .h = 8 }, tint);

    try fx.beginFrame();
    try draw(&list, &fx.renderer, fx.font, .screen, .{ .images = &table });
    try fx.endFrame();

    try testing.expectEqual(@as(u32, 1), fx.renderer.frameStats().sprites);
    const drawn = fx.renderer.batcher.items.items[0].sprite;
    try testing.expect(drawn.texture.eql(atlas));
    try testing.expectEqual(Rect{ .x = 16.0 / 64.0, .y = 8.0 / 32.0, .w = 8.0 / 64.0, .h = 8.0 / 32.0 }, drawn.uv);
    try testing.expectEqual(core.math.Vec2.init(10, 20), drawn.position);
    try testing.expectEqual(core.math.Vec2.init(32, 16), drawn.size);
    try testing.expectEqual(render2d.Color{ .r = 1, .g = 0.5, .b = 0.25, .a = 0.75 }, drawn.tint);
}

test "a nine-slice draws its nine pieces from its texture, in one batch" {
    var fx = try Fixture.init();
    defer fx.deinit();
    const gpa = testing.allocator;
    const atlas = try withAtlas(&fx);
    const table = [_]render2d.TextureHandle{ fx.font.bitmap.font.glyphs.texture, atlas };

    var list: ui.DrawList = .{};
    defer list.deinit(gpa);
    try list.addNineSlice(gpa, .init(0, 0, 100, 40), .{ .image = .of(1), .x = 32, .y = 0, .w = 16, .h = 16 }, .all(4), 2, .white);

    try fx.beginFrame();
    try draw(&list, &fx.renderer, fx.font, .screen, .{ .images = &table });
    try fx.endFrame();

    const stats = fx.renderer.frameStats();
    try testing.expectEqual(@as(u32, 9), stats.sprites);
    try testing.expectEqual(@as(u32, 1), stats.batches);
    // The top-left corner: its own four texels, drawn at twice their size.
    const corner = fx.renderer.batcher.items.items[0].sprite;
    try testing.expectEqual(Rect{ .x = 32.0 / 64.0, .y = 0, .w = 4.0 / 64.0, .h = 4.0 / 32.0 }, corner.uv);
    try testing.expectEqual(core.math.Vec2.init(8, 8), corner.size);
    // The centre, stretched both ways.
    const centre = fx.renderer.batcher.items.items[4].sprite;
    try testing.expectEqual(core.math.Vec2.init(84, 24), centre.size);
}

test "an image from the font's own texture shares the text's batch" {
    var fx = try Fixture.init();
    defer fx.deinit();
    const gpa = testing.allocator;
    // One texture for glyphs and icons is the reason a theme names a single atlas.
    const table = [_]render2d.TextureHandle{fx.font.bitmap.font.glyphs.texture};

    var list: ui.DrawList = .{};
    defer list.deinit(gpa);
    try list.addText(gpa, .init(0, 0), "a", .white, 1);
    try list.addImage(gpa, .init(10, 0, 8, 8), .{ .image = .of(0), .x = 120, .y = 40, .w = 8, .h = 8 }, .white);
    try list.addText(gpa, .init(20, 0), "b", .white, 1);

    try fx.beginFrame();
    try draw(&list, &fx.renderer, fx.font, .screen, .{ .images = &table });
    try fx.endFrame();
    try testing.expectEqual(@as(u32, 3), fx.renderer.frameStats().sprites);
    try testing.expectEqual(@as(u32, 1), fx.renderer.frameStats().batches);
}

test "an image number that names nothing, or a rectangle outside its texture, draws nothing" {
    var fx = try Fixture.init();
    defer fx.deinit();
    const gpa = testing.allocator;
    const atlas = try withAtlas(&fx);
    const gone = try withAtlas(&fx);
    fx.renderer.destroyTexture(gone);
    const table = [_]render2d.TextureHandle{ atlas, gone, .none };

    var list: ui.DrawList = .{};
    defer list.deinit(gpa);
    // Past the table, a destroyed texture, a handle that was never one, and two rectangles
    // reaching past the atlas's edges.
    for ([_]u32{ 3, 1, 2 }) |n| try list.addImage(gpa, .init(0, 0, 8, 8), .{ .image = .of(n), .w = 8, .h = 8 }, .white);
    try list.addImage(gpa, .init(0, 0, 8, 8), .{ .image = .of(0), .x = 60, .w = 8, .h = 8 }, .white);
    try list.addNineSlice(gpa, .init(0, 0, 40, 40), .{ .image = .of(0), .x = 0, .y = 24, .w = 16, .h = 16 }, .all(4), 1, .white);
    try list.addNineSlice(gpa, .init(0, 0, 40, 40), .{ .image = .of(7), .w = 16, .h = 16 }, .all(4), 1, .white);
    // And one that is fine, so the frame is known to have been walked.
    try list.addImage(gpa, .init(0, 0, 8, 8), .{ .image = .of(0), .w = 8, .h = 8 }, .white);

    try fx.beginFrame();
    try draw(&list, &fx.renderer, fx.font, .screen, .{ .images = &table });
    try fx.endFrame();
    try testing.expectEqual(@as(u32, 1), fx.renderer.frameStats().sprites);

    // With no table at all, every image is a number that names nothing.
    try fx.beginFrame();
    try draw(&list, &fx.renderer, fx.font, .screen, .{});
    try fx.endFrame();
    try testing.expectEqual(@as(u32, 0), fx.renderer.frameStats().sprites);
}

test "two rows of a screen show two pictures beside the theme's atlas, in the pictures' own colours" {
    var fx = try Fixture.init();
    defer fx.deinit();
    const gpa = testing.allocator;

    // Three textures of one sRGB colour each: the atlas, and two pictures as `takeCapture` gives
    // them, made into textures with the default colour space.
    const colors = [3][4]u8{ .{ 40, 200, 90, 255 }, .{ 200, 60, 20, 255 }, .{ 30, 70, 160, 255 } };
    var table: [3]render2d.TextureHandle = undefined;
    for (&table, colors) |*handle, color| {
        var image = try asset.Image.alloc(gpa, 32, 18);
        defer image.deinit(gpa);
        for (0..32 * 18) |i| image.pixels[i * 4 ..][0..4].* = color;
        handle.* = try fx.renderer.createTexture(image, .{ .label = "picture" });
    }

    var nodes = [_]ui.LayoutNode{
        .{ .name = "rows", .kind = .repeat },
        .{ .name = "shot", .kind = .image, .parent = 0, .icon = "place" },
    };
    ui.tree.link(&nodes);
    const layout: ui.Layout = .{ .nodes = &nodes, .root = 0, .seed = ui.Id.root.child("slots") };
    const icons = [_]ui.SkinIcon{.{ .name = "place", .source = .{ .image = .of(0), .w = 32, .h = 18 } }};
    fx.ctx.skin = .{ .icons = &icons };
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    fx.ctx.begin(.at(.init(-1, -1), .up), .init(0, 0, 800, 600));
    var screen = try ui.Screen.begin(&fx.ctx, &layout, arena.allocator());
    screen.count("rows", 3);
    try screen.imageAt("shot", 0, .{ .image = .of(1), .w = 32, .h = 18 });
    try screen.imageAt("shot", 1, .{ .image = .of(2), .w = 32, .h = 18 });
    try screen.run();
    fx.ctx.end();

    var centres: [3]core.math.Vec2 = undefined;
    var n: usize = 0;
    for (fx.ctx.list.items()) |c| switch (c) {
        .image => |i| {
            centres[n] = .init(i.bounds.x + i.bounds.w / 2, i.bounds.y + i.bounds.h / 2);
            n += 1;
        },
        else => {},
    };
    try testing.expectEqual(@as(usize, 3), n);

    // One pixel a point, so a point names its pixel.
    const surface: render2d.Extent2D = .{ .width = 1280, .height = 720 };
    try fx.renderer.begin(.{ .camera = .{ .viewport = .init(0, 0, @floatFromInt(surface.width), @floatFromInt(surface.height)) } });
    try draw(&fx.ctx.list, &fx.renderer, fx.font, .screen, .{ .images = &table });
    const frame = try fx.device.beginFrame();
    const cmd = try fx.device.beginCommandBuffer();
    try fx.renderer.prepare(cmd, frame);
    const readback = try fx.device.createBuffer(.{ .size = @as(u64, surface.width) * surface.height * 4, .usage = .{ .copy_dst = true }, .memory = .readback });
    defer fx.device.destroyBuffer(readback);
    const pass = try cmd.beginRenderPass(.{ .color = &.{.{ .texture = frame.surface_texture, .load = .{ .clear = .{ .color = .{ 0, 0, 0, 1 } } }, .store = .store, .initial_state = .undefined, .final_state = .copy_src }} });
    try fx.renderer.record(pass);
    pass.end();
    try cmd.copyTextureToBuffer(.{ .src = frame.surface_texture, .size = .{ .width = surface.width, .height = surface.height }, .dst = readback });
    try cmd.textureBarrier(&.{.{ .texture = frame.surface_texture, .from = .copy_src, .to = .present }});
    try cmd.submit();
    try fx.device.endFrame();
    fx.device.waitIdle();
    try testing.expectEqual(@as(u32, 3), fx.renderer.frameStats().sprites);
    if (rhi.backend == .null) return;
    const bytes = try fx.device.mapBuffer(readback);
    defer fx.device.unmapBuffer(readback);
    // The first row's picture, the second's, and the theme's icon for the third.
    for (centres, [_]usize{ 1, 2, 0 }) |c, which| {
        const at = (@as(usize, @intFromFloat(c.y)) * surface.width + @as(usize, @intFromFloat(c.x))) * 4;
        var read = bytes[at..][0..4].*;
        const format = fx.device.capabilities().surface_format;
        if (format == .bgra8_unorm or format == .bgra8_unorm_srgb) std.mem.swap(u8, &read[0], &read[2]);
        // An sRGB texture drawn to an sRGB surface is itself again: decoded once, encoded once.
        for (colors[which], read) |want, got| try testing.expect(@abs(@as(i16, want) - @as(i16, got)) <= 1);
    }
}
