//! The 2D half of a frame: the kernel the menus are described into, the theme they are drawn in, and the
//! debug overlay in a kernel of its own (ADR-0025, ADR-0041).
const std = @import("std");
const app = @import("app");
const asset = @import("asset");
const core = @import("core");
const data = @import("data");
const debug = @import("debug");
const platform = @import("platform");
const render2d = @import("render2d");
const ui = @import("ui");
const log = core.log.scoped(.belfry);

const theme_id = core.ContentId.fromString("belfry:ui.theme");

/// The menus' kernel and look, from `belfry:ui.theme`.
pub const Screens = struct {
    gpa: std.mem.Allocator,
    renderer: *render2d.Renderer,
    ctx: ui.Context,
    theme: ?app.UiTheme = null,
    /// The window's pixels a point the theme was resolved at, since its face is a whole number of pixels
    /// high at one scale.
    scale: f32 = 1,
    /// Which content and which words `theme` was made from.
    content_generation: u64 = 0,
    string_generation: u64 = 0,
    /// What the face could not draw, over the run.
    dropped: u64 = 0,

    pub fn init(gpa: std.mem.Allocator, renderer: *render2d.Renderer) Screens {
        return .{ .gpa = gpa, .renderer = renderer, .ctx = .init(gpa, fallback()) };
    }
    pub fn deinit(self: *Screens, engine: *app.Engine) void {
        self.ctx.skin = null;
        if (self.theme) |*theme| theme.deinit(&engine.assets);
        self.ctx.deinit();
        self.* = undefined;
    }

    /// Once a frame, before anything is measured: the theme again when content or the display changed,
    /// and the language's fonts when it did.
    pub fn follow(self: *Screens, engine: *app.Engine, scale: f32) void {
        const rescaled = std.math.isFinite(scale) and scale > 0 and scale != self.scale;
        if (rescaled) self.scale = scale;
        const reworded = self.string_generation != engine.stringGeneration();
        if (self.theme == null or rescaled or self.content_generation != engine.contentGeneration()) {
            if (self.content_generation == engine.contentGeneration() and !rescaled) return;
            self.resolve(engine);
        } else if (!reworded) return;
        self.content_generation = engine.contentGeneration();
        self.string_generation = engine.stringGeneration();
        if (self.theme) |*theme| theme.useFallbacks(self.gpa, &engine.assets, engine.localeFonts());
    }

    fn resolve(self: *Screens, engine: *app.Engine) void {
        var diags: data.Diagnostics = .init(self.gpa, .default);
        defer diags.deinit(self.gpa);
        const fresh = app.resolveUiThemeAt(self.gpa, &engine.store, &engine.assets, self.renderer, theme_id, self.scale, &diags) catch |err| blk: {
            log.warn("the screens' theme could not be used ({t})", .{err});
            break :blk null;
        };
        for (diags.items.items) |d| log.warn("{s}", .{d.message});
        self.ctx.skin = null;
        // The old one after the new, so that a texture both hold is not loaded twice.
        if (self.theme) |*old| old.deinit(&engine.assets);
        self.theme = fresh;
    }

    /// Before the menus describe a frame.
    pub fn dress(self: *Screens) void {
        self.dressAs(&self.ctx);
    }
    /// The same look for a kernel that is not the menus': mods'.
    pub fn dressAs(self: *Screens, ctx: *ui.Context) void {
        ctx.style = if (self.theme) |*theme| theme.style else fallback();
        ctx.skin = if (self.theme) |*theme| theme.skin else null;
    }
    pub fn kernel(self: *const Screens) ui.Context {
        return .init(self.gpa, fallback());
    }
    /// Draws what `dressAs` dressed, once it is described.
    pub fn drawFor(self: *Screens, ctx: *ui.Context) !void {
        const theme = if (self.theme) |*t| t else return;
        try app.drawUi(&ctx.list, self.renderer, theme.font, .screen, theme.drawOptions(0));
    }
    pub fn atlas(self: *const Screens) render2d.TextureHandle {
        return if (self.theme) |*theme| theme.images[0] else .none;
    }
    /// `images` is `Menus.images`.
    pub fn draw(self: *Screens, images: []const render2d.TextureHandle) !void {
        const theme = if (self.theme) |*t| t else return;
        var options = theme.drawOptions(0);
        options.images = images;
        try app.drawUi(&self.ctx.list, self.renderer, theme.font, .screen, options);
    }

    /// Measures only, while there is no theme: the frame is not drawn.
    fn fallback() ui.Style {
        return Panels.style(.{ .bitmap = .{ .font = Panels.plain() } });
    }
};

/// The debug overlay, in a kernel of its own and the engine's plain font.
pub const Panels = struct {
    overlay: *debug.Overlay,
    ctx: ui.Context,
    font_asset: asset.AssetHandle,
    open: bool = false,

    pub fn init(gpa: std.mem.Allocator, engine: *app.Engine) !Panels {
        const overlay = try debug.Overlay.init(gpa, .{});
        return .{
            .overlay = overlay,
            .ctx = .init(gpa, style(.{ .bitmap = .{ .font = plain() } })),
            .font_asset = engine.assets.acquire(gpa, core.ContentId.fromString("foundry:fonts.debug")) catch |err| blk: {
                log.warn("the debug font is unavailable ({t})", .{err});
                break :blk .none;
            },
        };
    }
    pub fn deinit(self: *Panels, engine: *app.Engine) void {
        if (!self.font_asset.isNone()) engine.assets.release(self.font_asset);
        self.ctx.deinit();
        self.overlay.deinit();
    }

    fn font(self: *const Panels, engine: *app.Engine, renderer: *render2d.Renderer) app.UiFont {
        var out = plain();
        if (engine.assets.payloadOf(self.font_asset)) |payload| {
            if (renderer.textureRegion(payload.asHandle(render2d.TextureHandle))) |glyphs| out.glyphs = glyphs;
        }
        return .{ .bitmap = .{ .font = out } };
    }

    pub fn describe(self: *Panels, engine: *app.Engine, size: platform.Size, renderer: *render2d.Renderer, sources: debug.Sources) !void {
        if (!self.open) return;
        self.ctx.style = style(self.font(engine, renderer));
        self.ctx.begin(.{
            .keys = engine.input,
            .pointer = if (engine.input.mouse.captured) .init(-1, -1) else engine.input.mouse.position,
            .wheel = engine.input.mouse.wheel,
            .frame = engine.frame_index,
        }, .init(0, 0, @floatFromInt(size.width), @floatFromInt(size.height)));
        defer self.ctx.end();
        var all = sources;
        all.renderer = renderer;
        try self.overlay.describe(&self.ctx, engine, all);
    }
    pub fn draw(self: *Panels, engine: *app.Engine, renderer: *render2d.Renderer) !void {
        if (self.open) try app.drawUi(&self.ctx.list, renderer, self.font(engine, renderer), .screen, .{ .layer = 1 });
    }

    /// `foundry:fonts.debug`'s glyph layout, before its texture is resident.
    fn plain() render2d.BitmapFont {
        return .{ .glyphs = .{ .texture = .none, .uv = .{}, .size_px = .{} }, .cell = .{ .width = 8, .height = 8 }, .columns = 16, .glyph_count = 95 };
    }
    fn style(f: app.UiFont) ui.Style {
        return .{
            .font = f.metrics(),
            .text_scale = 1,
            .line_height = 14,
            .padding = .init(6, 4),
            .spacing = 3,
            .separator_thickness = 1,
            .text = .linear(0.5, 0.83, 1, 1),
            .text_dim = .linear(0.19, 0.3, 0.4, 1),
            .surface = .linear(0, 0, 0, 0.67),
            .control = .linear(0.013, 0.021, 0.038, 0.86),
            .control_hot = .linear(0.032, 0.061, 0.115, 0.92),
            .control_active = .linear(0.08, 0.155, 0.283, 1),
            .accent = .linear(0.188, 0.578, 1, 1),
        };
    }
};
