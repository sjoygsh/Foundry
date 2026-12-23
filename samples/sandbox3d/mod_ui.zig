//! The screen mods draw in (`public-api-v10.md` §4.2, ADR-0107): a UI kernel of its own, in
//! `sandbox3d:ui.theme`, open between the sample's 2D and the debug overlay's.
//!
//! **Not the debug overlay's kernel.** The overlay is described before a key is read, so that its
//! filter box takes a key before the walk does, and it is drawn in the engine's bitmap font. A
//! mod's turn comes once the frame's 2D is open, in a face with the letters its languages need.
//!
//! Its keys are Tab and Shift-Tab to move between a panel's controls and Enter to press one, so a
//! panel can be used while the pointer is captured; a run nobody watches presses the same three
//! through `FOUNDRY_SANDBOX3D_KEYS`. The arrows and space stay the walk's.
const std = @import("std");
const app = @import("app");
const core = @import("core");
const data = @import("data");
const render2d = @import("render2d");
const ui = @import("ui");
const log = core.log.scoped(.sandbox3d);

const theme_id = "sandbox3d:ui.theme";
/// Over whatever a mod draws, whose sprites may name any layer below it.
pub const overlay_layer: i16 = 1000;

pub const ModUi = struct {
    gpa: std.mem.Allocator,
    ctx: ui.Context,
    theme: ?app.UiTheme = null,
    /// What the theme was last resolved for: the content, the window's pixels per point, and the
    /// language, whose fonts its face falls back to.
    generation: ?u64 = null,
    scale: f32 = 1,
    strings: u64 = 0,

    pub fn init(gpa: std.mem.Allocator, style: ui.Style) ModUi {
        return .{ .gpa = gpa, .ctx = .init(gpa, style) };
    }

    /// Before the renderer and the texture loader its theme came through.
    pub fn deinit(self: *ModUi, engine: *app.Engine) void {
        if (self.theme) |*theme| theme.deinit(&engine.assets);
        self.theme = null;
        self.ctx.deinit();
    }

    /// Before a frame is described, so what is measured is what is drawn.
    fn follow(self: *ModUi, engine: *app.Engine, overlay: *render2d.Renderer, scale: f32) void {
        const usable = if (std.math.isFinite(scale) and scale > 0) scale else 1;
        if (self.generation == null or self.generation.? != engine.contentGeneration() or usable != self.scale) {
            self.generation = engine.contentGeneration();
            self.scale = usable;
            var diags: data.Diagnostics = .init(self.gpa, .default);
            defer diags.deinit(self.gpa);
            const fresh = app.resolveUiThemeAt(self.gpa, &engine.store, &engine.assets, overlay, .fromString(theme_id), usable, &diags) catch |err| blk: {
                log.warn("{s} could not be resolved ({t}); mods draw in the overlay's font", .{ theme_id, err });
                break :blk null;
            };
            for (diags.items.items) |d| log.warn("{s}", .{d.message});
            // The new one first, so a texture both hold is not unloaded and loaded again.
            self.ctx.skin = null;
            if (self.theme) |*old| old.deinit(&engine.assets);
            self.theme = fresh;
        } else if (self.strings == engine.stringGeneration()) return;
        self.strings = engine.stringGeneration();
        if (self.theme) |*theme| theme.useFallbacks(self.gpa, &engine.assets, engine.localeFonts());
    }

    /// Opens the frame's screen. `plain` is what it looks like when the theme cannot be used.
    pub fn begin(self: *ModUi, engine: *app.Engine, overlay: *render2d.Renderer, size: core.math.Vec2, scale: f32, plain: ui.Style, input: ui.Input) void {
        self.follow(engine, overlay, scale);
        self.ctx.style = if (self.theme) |*theme| theme.style else plain;
        self.ctx.skin = if (self.theme) |*theme| theme.skin else null;
        self.ctx.begin(input, .init(0, 0, size.x, size.y));
    }

    /// Closes it and draws what was described.
    pub fn finish(self: *ModUi, overlay: *render2d.Renderer, plain: app.UiFont) !void {
        self.ctx.end();
        if (self.theme) |*theme| {
            try app.drawUi(&self.ctx.list, overlay, theme.font, .screen, theme.drawOptions(0));
        } else try app.drawUi(&self.ctx.list, overlay, plain, .screen, .{});
    }
};
