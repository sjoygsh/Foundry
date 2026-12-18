//! M26's playable 3D sample: a court, three beacons, a gate and a warden (playable3d.md).
//! The build grants no RHI or ABI import; rendering uses the same public renderers a game has.
//!
//! The frame draws, mixes sound and describes UI; everything that decides the outcome runs in
//! fixed ticks from one `Intent`. A menu's choice reaches the game as that intent's action.
//!
//! Host bootstrap: `--msaa=1|4`, `--shadows=on|off`, and for scripted runs
//! `FOUNDRY_COURT_FRAMES`, `FOUNDRY_COURT_PLAY=win|caught|fell|soundtrack|menus`, `FOUNDRY_COURT_WORKERS`,
//! `FOUNDRY_COURT_SAVE_DIR` (a disposable preferences root), `FOUNDRY_COURT_OVERLAY=1`
//! (the debug overlay, also F1), `FOUNDRY_COURT_NAV=show|off` (M32's warden navigation mesh drawn, or
//! not built at all as a measured baseline; `nav.zig`), `FOUNDRY_COURT_MUSIC_LOG=on|off` (`music.zig`'s
//! evidence: every scheduled start, and the counters every ten seconds) and
//! `FOUNDRY_COURT_LOCALE=<tag>` (M46: the language for this run, over the player's, never saved;
//! `qps-ploc` is the pseudo-locale, offered nowhere else).
const std = @import("std");
const anim = @import("anim");
const app = @import("app");
const asset = @import("asset");
const audio = @import("audio");
const core = @import("core");
const data = @import("data");
// The in-process debug overlay (ADR-0025): a game opts in by importing it.
const debug = @import("debug");
const platform = @import("platform");
const render2d = @import("render2d");
const render3d = @import("render3d");
const ui = @import("ui");
const nav = @import("nav");
const physics = @import("physics3d");
const nav_mod = @import("nav.zig");
const walk_mod = @import("walk.zig");
const game_mod = @import("game.zig");
const menus_mod = @import("menus.zig");
const hud = @import("hud.zig");
const scripted = @import("scripted.zig");
const sounds_mod = @import("sounds.zig");
const music_mod = @import("music.zig");
const Preferences = @import("prefs.zig").Preferences;
const text_mod = @import("text.zig");
const locale = @import("locale");
const Settings = @import("settings.zig").Settings;
// M45 (`input.md` §11): the court on actions, Controls, prompts, rumble and Output.
const input = @import("input");
const controls = @import("controls.zig");
const rebinding = @import("rebinding.zig");
const Outputs = @import("outputs.zig").Outputs;
const build_options = @import("build_options");
const packages_mod = @import("packages.zig");
const Costs = @import("timing.zig").Costs;
const log = core.log.scoped(.court);
pub const std_options = app.std_options;

const theme_id = "court:ui.theme";

const Options = struct {
    sample_count: u32 = 4,
    shadows: bool = true,
    fn parse(self: *Options, arg: []const u8) bool {
        if (std.mem.eql(u8, arg, "--msaa=1")) self.sample_count = 1 else if (std.mem.eql(u8, arg, "--msaa=4")) self.sample_count = 4 else if (std.mem.eql(u8, arg, "--shadows=on")) self.shadows = true else if (std.mem.eql(u8, arg, "--shadows=off")) self.shadows = false else return false;
        return true;
    }
};

/// The 2D half of the frame: the overlay renderer, the UI kernel, the theme and the font.
/// The overlay's remembered layout, in the court's user data directory.
const panels_file = "overlay-panels.txt";

const Screens = struct {
    gpa: std.mem.Allocator,
    overlay: render2d.Renderer,
    ctx: ui.Context,
    theme: ?app.UiTheme = null,
    font_asset: asset.AssetHandle = .none,
    /// The debug overlay, in a kernel of its own: its look is not the court's theme.
    panels: *debug.Overlay,
    panels_ctx: ui.Context,
    panels_open: bool = false,
    /// Whether the overlay's open panels are kept between runs: a person's windowed session
    /// only, never a headless or scripted one, which must write nothing of a player's.
    remembers_panels: bool = false,
    /// The window's pixels per point the theme was resolved at: its face's pixel size is
    /// whole at this scale, so a window moved to another display resolves it again.
    theme_scale: f32 = 1,
    /// What the theme's face drew over the run (`text.md` §10), for its last line and the
    /// check a headless run makes of it.
    text: TextTally = .{},

    fn init(gpa: std.mem.Allocator, engine: *app.Engine) !Screens {
        var overlay = try render2d.Renderer.init(gpa, engine.gpu, .{ .jobs = engine.jobs() });
        errdefer overlay.deinit();
        const panels = try debug.Overlay.init(gpa, .{});
        return .{
            .gpa = gpa,
            .overlay = overlay,
            .ctx = .init(gpa, fallbackStyle(.{ .bitmap = .{ .font = placeholderFont() } })),
            .panels = panels,
            .panels_ctx = .init(gpa, panelStyle(.{ .bitmap = .{ .font = placeholderFont() } })),
        };
    }

    /// After `self` has its final address: the texture loader borrows the renderer.
    fn load(self: *Screens, engine: *app.Engine) !void {
        try engine.assets.registerLoader(self.gpa, render2d.textureLoader(&self.overlay));
        self.font_asset = engine.assets.acquire(self.gpa, core.ContentId.fromString("foundry:fonts.debug")) catch |err| blk: {
            log.warn("the fallback font is unavailable ({t})", .{err});
            break :blk .none;
        };
        self.resolveTheme(engine);
    }

    /// The screens' look, from content. Resolved again at the content seam, as the room's is: a
    /// theme holds textures and regions of what a reload replaced.
    fn resolveTheme(self: *Screens, engine: *app.Engine) void {
        var diags: data.Diagnostics = .init(self.gpa, .default);
        defer diags.deinit(self.gpa);
        const fresh = app.resolveUiThemeAt(self.gpa, &engine.store, &engine.assets, &self.overlay, core.ContentId.fromString(theme_id), self.theme_scale, &diags) catch |err| blk: {
            log.warn("the ui theme could not be resolved ({t})", .{err});
            break :blk null;
        };
        for (diags.items.items) |d| log.warn("{s}", .{d.message});
        if (fresh) |theme| switch (theme.font) {
            .face => |f| {
                // The font's name and the package whose definition won, which is `serif`'s
                // when that mod is selected.
                const record = if (engine.assets.idOf(f.face.font)) |id| engine.store.lookup(id) else null;
                const name = if (record) |r| r.name else "?";
                const from = if (record) |r| if (engine.store.package(r.package)) |p| p.name else "?" else "?";
                log.info("the screens are drawn from {s}, in {s} from {s} at {d} pixels", .{ theme_id, name, from, f.face.pixel_size });
            },
            .bitmap => log.info("the screens are drawn from {s}", .{theme_id}),
        };
        // The new theme first and then the old one released, so a texture both hold is not
        // unloaded and loaded again in between.
        self.ctx.skin = null;
        if (self.theme) |*old| old.deinit(&engine.assets);
        self.theme = fresh;
        self.useLanguageFonts(engine);
    }

    /// The chosen language's fonts after the theme's face (`localization.md` §7): after each
    /// resolve and whenever the language changes.
    fn useLanguageFonts(self: *Screens, engine: *app.Engine) void {
        const theme = if (self.theme) |*t| t else return;
        theme.useFallbacks(self.gpa, &engine.assets, engine.localeFonts());
        if (theme.fallback_count != 0) log.info("the screens' face falls back to {d} font(s) of {s}", .{ theme.fallback_count, if (engine.chosenLocale()) |l| l.tag else "?" });
    }

    fn deinit(self: *Screens, engine: *app.Engine) void {
        self.ctx.skin = null;
        if (self.theme) |*theme| theme.deinit(&engine.assets);
        self.theme = null;
        if (!self.font_asset.isNone()) engine.assets.release(self.font_asset);
        _ = engine.assets.unregisterLoader(self.gpa, asset.schemas.texture.id);
        if (self.remembers_panels) {
            if (self.panels.encodeState(self.gpa)) |bytes| {
                defer self.gpa.free(bytes);
                engine.writeUserFile(panels_file, bytes);
            } else |err| log.warn("the overlay's panels are not remembered ({t})", .{err});
        }
        self.panels.deinit();
        self.panels_ctx.deinit();
        self.ctx.deinit();
        self.overlay.deinit();
    }

    /// Opens the panels the last session left open (`debug-overlay.md` §15), and keeps them
    /// at exit.
    fn rememberPanels(self: *Screens, engine: *app.Engine) void {
        self.remembers_panels = true;
        const bytes = engine.readUserFile(self.gpa, panels_file, 4096) orelse return;
        defer self.gpa.free(bytes);
        self.panels.applyState(bytes) catch |err| log.info("the remembered panels are not this build's ({t}); using the defaults", .{err});
    }

    /// Resolves the theme again when the window's scale is not the one it was resolved at:
    /// before the frame is described, so what is measured is what is drawn.
    fn followScale(self: *Screens, engine: *app.Engine, scale: f32) void {
        if (!(std.math.isFinite(scale) and scale > 0) or scale == self.theme_scale) return;
        log.info("the window's scale is {d:.2} pixels a point; the screens' face follows it", .{scale});
        self.theme_scale = scale;
        self.resolveTheme(engine);
    }

    /// `localization.md` §11.2's second budget: an all-Latin measure through the face and the
    /// language's fonts, against the face alone, within 5%. Timed in interleaved batches, the
    /// median of each kind compared, so a clock-down or a busy moment lands on both. Only when
    /// the language has fonts (`kartuli`), and measurement only.
    fn timeChain(self: *Screens, engine: *app.Engine) void {
        const theme = if (self.theme) |*t| t else return;
        const face = theme.face orelse return;
        const chain = face.face.fallbacks;
        if (chain.len == 0) return;
        defer face.face.fallbacks = chain;
        const latin = [_][]const u8{
            "Master volume",                                                             "Look sensitivity",                                     "Keyboard and mouse", "Changes apply at once and are saved.",
            "Walk through the gate to leave. Keep clear of the warden, and of the gap.", "Up/Down  Choose     Left/Right  Change     Esc  Back",
        };
        const batches = 31;
        const rounds = 200;
        var times: [2][batches]i64 = undefined;
        var sink: f32 = 0;
        for (0..batches) |b| for ([_]usize{ 0, 1 }) |kind| {
            face.face.fallbacks = if (kind == 0) &.{} else chain;
            const started = engine.os.monotonicNanos();
            for (0..rounds) |_| for (latin) |words| {
                sink += theme.style.font.measure(words, 1).x;
            };
            times[kind][b] = @intCast(engine.os.monotonicNanos() - started);
        };
        std.mem.doNotOptimizeAway(sink);
        for (&times) |*t| std.mem.sort(i64, t, {}, std.sort.asc(i64));
        const one = times[0][batches / 2];
        const two = times[1][batches / 2];
        const ratio = @as(f64, @floatFromInt(two)) / @as(f64, @floatFromInt(@max(one, 1)));
        log.info("cost text through {d} font(s): an all-Latin measure takes {d:.3} of the face's alone ({d:.4}ms against {d:.4}ms a batch); budget 1.050", .{
            chain.len + 1, ratio, @as(f64, @floatFromInt(two)) / core.time.ns_per_ms, @as(f64, @floatFromInt(one)) / core.time.ns_per_ms,
        });
    }

    /// Counts what the last completed frame's face text cost, when the theme is a face.
    fn tally(self: *Screens) void {
        const theme = self.theme orelse return;
        if (theme.font != .face) return;
        const stats = self.overlay.frameStats();
        self.text.frames += 1;
        self.text.glyphs += stats.glyphs;
        self.text.rasterized += stats.glyphs_rasterized;
        self.text.dropped += stats.glyphs_dropped;
        self.text.pages = @max(self.text.pages, stats.glyph_pages_used);
    }

    /// The font the frame is measured and drawn with: the theme's, or the plain fallback.
    fn font(self: *Screens, engine: *app.Engine) app.UiFont {
        if (self.theme) |*theme| return theme.font;
        var fallback = placeholderFont();
        if (engine.assets.payloadOf(self.font_asset)) |payload| {
            if (self.overlay.textureRegion(payload.asHandle(render2d.TextureHandle))) |glyphs| fallback.glyphs = glyphs;
        }
        return .{ .bitmap = .{ .font = fallback } };
    }

    /// The engine's plain font, which the debug overlay always uses.
    fn plainFont(self: *Screens, engine: *app.Engine) app.UiFont {
        var plain = placeholderFont();
        if (engine.assets.payloadOf(self.font_asset)) |payload| {
            if (self.overlay.textureRegion(payload.asHandle(render2d.TextureHandle))) |glyphs| plain.glyphs = glyphs;
        }
        return .{ .bitmap = .{ .font = plain } };
    }

    /// The debug overlay's frame, over the court's own. The renderers and the mixer are the
    /// game's, so the game hands them over.
    fn describePanels(self: *Screens, engine: *app.Engine, size: core.math.Vec2, renderer: *const render3d.Renderer, mixer: ?*const audio.Mixer, navigation: *const nav.Report, animation: ?*const anim.Report, collision: *const physics.Report) !void {
        if (!self.panels_open) return;
        self.panels_ctx.style = panelStyle(self.plainFont(engine));
        self.panels_ctx.begin(.{
            .keys = engine.input,
            .pointer = if (engine.input.mouse.captured) .init(-1, -1) else engine.input.mouse.position,
            .wheel = engine.input.mouse.wheel,
            .frame = engine.frame_index,
        }, .init(0, 0, size.x, size.y));
        defer self.panels_ctx.end();
        try self.panels.describe(&self.panels_ctx, engine, .{ .renderer = &self.overlay, .world3d = renderer, .mixer = mixer, .navigation = navigation, .animation = animation, .physics = collision });
    }

    /// Describes the HUD or the menu for this frame and reports what was picked. `nav` is the
    /// frame's menu intents, `dt` the seconds its motion steps by, and `pointer` false for a
    /// script, whose run the mouse resting on the window must not steer.
    fn describe(self: *Screens, engine: *app.Engine, view: hud.View, options: *menus_mod.Options, arena: std.mem.Allocator, menu_nav: ui.Nav, dt: f32, pointer: bool, refocus: ?menus_mod.Item) !hud.Result {
        self.ctx.style = if (self.theme) |*theme| theme.style else fallbackStyle(self.font(engine));
        self.ctx.skin = if (self.theme) |*theme| theme.skin else null;
        self.ctx.begin(.{
            .keys = engine.input,
            // A captured pointer has no position (§4.4): the kernel is given one outside
            // every row.
            .pointer = if (engine.input.mouse.captured or !pointer) .init(-1, -1) else engine.input.mouse.position,
            .wheel = engine.input.mouse.wheel,
            .frame = engine.frame_index,
            .nav = menu_nav,
            .dt = dt,
        }, .init(0, 0, view.size.x, view.size.y));
        errdefer self.ctx.end();
        var result = try hud.describe(&self.ctx, view, options, arena, refocus);
        self.ctx.end();
        // The kernel decides at `end` whether `back` closed something or reached the game.
        if (result.answer == null) result.back = self.ctx.backRequested();
        return result;
    }

    fn draw(self: *Screens, engine: *app.Engine, logical: platform.Size, scale: f32) !void {
        try self.overlay.begin(.{
            .camera = .{ .viewport = .init(0, 0, @floatFromInt(logical.width), @floatFromInt(logical.height)) },
            .pixel_scale = scale,
        });
        try self.overlay.setView(.screen);
        const options: app.UiDrawOptions = if (self.theme) |*theme| theme.drawOptions(0) else .{};
        try app.drawUi(&self.ctx.list, &self.overlay, self.font(engine), .screen, options);
        if (self.panels_open) try app.drawUi(&self.panels_ctx.list, &self.overlay, self.plainFont(engine), .screen, .{ .layer = 1 });
    }
};

/// The Language row's options: "System", then each installed language's own name, in tag order.
/// The pseudo-locale is listed last, by its tag, only in a run started in it
/// (`FOUNDRY_COURT_LOCALE=qps-ploc`), so that run can choose away and back; no other run
/// offers it (§6.3).
fn languageNames(out: []([]const u8), engine: *app.Engine, system: []const u8, pseudo: bool) []const []const u8 {
    out[0] = system;
    var n: usize = 1;
    for (engine.strings().locales) |l| {
        if (n == out.len - 1) break;
        out[n] = l.name;
        n += 1;
    }
    if (pseudo) {
        out[n] = locale.strings.pseudo_tag;
        n += 1;
    }
    return out[0..n];
}

/// Where the preference is in `languageNames`: "System" for none, and for a tag no installed
/// language has (a mod removed).
fn languagePosition(engine: *app.Engine, pseudo: bool) usize {
    const pref = engine.localePreference();
    if (pref.len == 0) return 0;
    const locales = engine.strings().locales;
    for (locales, 1..) |l, i| if (locale.tag.eql(l.tag, pref)) return i;
    if (pseudo and locale.tag.eql(pref, locale.strings.pseudo_tag)) return locales.len + 1;
    return 0;
}

/// The player chose a language: applied at once, with no restart and no reload (§3.5), and
/// kept in their preferences.
fn chooseLanguage(engine: *app.Engine, prefs: *Preferences, at: usize, pseudo: bool) void {
    const locales = engine.strings().locales;
    if (at > locales.len + @intFromBool(pseudo)) return;
    var buffer: [locale.tag.max_len]u8 = undefined;
    const tag: []const u8 = if (at == 0) "" else if (at == locales.len + 1) locale.strings.pseudo_tag else blk: {
        const t = locales[at - 1].tag;
        @memcpy(buffer[0..t.len], t);
        break :blk buffer[0..t.len];
    };
    engine.setLocale(tag) catch |err| {
        log.warn("language: '{s}' could not be chosen ({t})", .{ tag, err });
        return;
    };
    prefs.noteLocale(tag);
    log.info("language: {s} chosen at frame {d}; the screens are worded again on the next", .{ if (tag.len == 0) "the system's" else tag, engine.frame_index });
}

const TextTally = struct {
    frames: u64 = 0,
    glyphs: u64 = 0,
    rasterized: u64 = 0,
    dropped: u64 = 0,
    pages: u32 = 0,
};

/// The glyph layout of `foundry:fonts.debug`, before its texture is resident.
fn placeholderFont() render2d.BitmapFont {
    return .{
        .glyphs = .{ .texture = .none, .uv = .{}, .size_px = .{} },
        .cell = .{ .width = 8, .height = 8 },
        .columns = 16,
        .glyph_count = 95,
    };
}

/// What the screens look like when `court:ui.theme` cannot be used (§6.1): plain, legible,
/// and the same layout. The theme states the real look; this is not a second one.
fn fallbackStyle(font: app.UiFont) ui.Style {
    return .{
        .font = font.metrics(),
        .text_scale = 2,
        .line_height = 34,
        .padding = .init(14, 8),
        .spacing = 6,
        .separator_thickness = 1,
        .text = .linear(1, 1, 1, 1),
        .text_dim = .linear(0.6, 0.6, 0.6, 1),
        .surface = .linear(0, 0, 0, 0.85),
        .control = .linear(0.1, 0.1, 0.1, 1),
        .control_hot = .linear(0.2, 0.2, 0.2, 1),
        .control_active = .linear(0.8, 0.8, 0.8, 1),
        .accent = .linear(0.8, 0.8, 0.8, 1),
    };
}

/// The debug overlay's look: small and plain, as the other samples have it (ADR-0024).
fn panelStyle(font: app.UiFont) ui.Style {
    return .{
        .font = font.metrics(),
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

pub fn main(init: std.process.Init) !void {
    var args = try init.minimal.args.iterateAllocator(init.gpa);
    defer args.deinit();
    _ = args.next();
    var options: Options = .{};
    while (args.next()) |arg| if (!options.parse(arg)) {
        log.warn("usage: court [--msaa=1|4] [--shadows=on|off]", .{});
        std.process.exit(2);
    };
    const env = try app.environment(init.gpa, init);
    defer init.gpa.free(env);
    try run(init.gpa, env, options);
}

fn run(gpa: std.mem.Allocator, env: []const platform.os.EnvVar, options: Options) !void {
    const headless = platform.backend == .null;
    var os = try platform.os.Os.init(gpa, .{ .env = env, .app_name = "foundry-court" });
    defer os.deinit();
    const content_dir = try packages_mod.contentDir(gpa, os, build_options.bundle_layout);
    defer gpa.free(content_dir);
    var diags: data.Diagnostics = .init(gpa, .default);
    defer diags.deinit(gpa);
    // Installed package zero uses the ordinary discovery/resolution path (I3).
    const selected_text = os.envVar("FOUNDRY_COURT_PACKAGES");
    const selected = try packages_mod.Selection.parse(selected_text orelse "");
    const user_dir = if (!headless or selected_text != null) try app.mods.userRoot(gpa, os) else null;
    defer if (user_dir) |dir| gpa.free(dir);
    const roots = [_]app.mods.Root{
        .{ .dir = content_dir, .origin = .installed },
        .{ .dir = user_dir orelse "", .origin = .user },
    };
    var mods = try app.ModSet.init(gpa, os, roots[0..if (user_dir != null) @as(usize, 2) else 1], .{
        .required = &.{ try data.contentId("foundry:core"), try data.contentId("court:content") },
    }, &diags);
    defer mods.deinit();
    _ = try mods.start(selected.ids[0..selected.len], &diags);
    for (diags.items.items) |d| log.warn("content: {s}", .{d.message});
    const packages = try mods.contentPackages(gpa);
    defer gpa.free(packages);
    const music_log = if (os.envVar("FOUNDRY_COURT_MUSIC_LOG")) |val| blk: {
        if (std.mem.eql(u8, val, "on")) break :blk true;
        if (std.mem.eql(u8, val, "off")) break :blk false;
        log.err("unknown FOUNDRY_COURT_MUSIC_LOG '{s}' (expected on|off)", .{val});
        return error.InvalidMusicLog;
    } else false;
    const workers = if (os.envVar("FOUNDRY_COURT_WORKERS")) |s| std.fmt.parseInt(u16, s, 10) catch return error.InvalidWorkers else null;

    // A scripted play-through is a proof: an unknown name, a wrong ending or a run that
    // does not finish fails the process instead of leaving a window walking nowhere.
    const play_mode: ?scripted.ScriptKind = if (os.envVar("FOUNDRY_COURT_PLAY")) |val|
        scripted.ScriptKind.parse(val) orelse {
            log.err("unknown FOUNDRY_COURT_PLAY '{s}' (expected win|caught|fell|soundtrack|menus)", .{val});
            return error.InvalidPlayScript;
        }
    else
        null;
    const frame_budget: ?u64 = if (os.envVar("FOUNDRY_COURT_FRAMES")) |s| blk: {
        const n = std.fmt.parseInt(u64, s, 10) catch return error.InvalidFrameLimit;
        if (n == 0) return error.InvalidFrameLimit;
        break :blk n;
    } else null;
    // Headless and budgeted runs leave the player's file alone (§8); so does a script.
    var prefs = try Preferences.open(gpa, os, headless, frame_budget != null or play_mode != null, os.envVar("FOUNDRY_COURT_SAVE_DIR"));
    defer prefs.deinit(gpa);
    prefs.readLocale();
    // M46: the run's language, over the player's for this run only; the menu changes it after.
    const run_locale = os.envVar("FOUNDRY_COURT_LOCALE");
    const pseudo_run = if (run_locale) |tag| locale.tag.eql(tag, locale.strings.pseudo_tag) else false;

    var engine = try app.Engine.init(gpa, .{
        .env = env,
        .app_name = "foundry-court",
        .log_level = .info,
        .headless = headless,
        .workers = workers,
        .tick_rate_hz = 60,
        .profiler = true,
        .window = .{ .title = "court", .logical_width = Preferences.fallback_width, .logical_height = Preferences.fallback_height, .surface = app.window_surface },
        .content_dir = content_dir,
        .content = packages,
        // A run nobody is watching leaves the player's bindings as it found them.
        .input = .{ .persist_bindings = frame_budget == null and play_mode == null },
        .locale = run_locale orelse prefs.localeTag(),
    });
    defer engine.deinit();
    const record = engine.store.lookup(core.ContentId.fromString("court:config.main")) orelse return error.MissingConfig;
    const settings = Settings.read(&engine.store, record) catch |err| {
        log.warn("invalid court:config.main; court cannot start ({t})", .{err});
        return err;
    };
    prefs.resolve(&engine.store);
    try engine.setWindowTitle(settings.title);
    if (!headless) engine.setWindowSize(.{ .width = prefs.width.value, .height = prefs.height.value }) catch |err| {
        log.info("the window manager kept its own size ({t})", .{err});
    };
    var renderer = try render3d.Renderer.init(gpa, engine.gpu, .{
        .jobs = engine.jobs(),
        .sample_count = options.sample_count,
        .shadow_size = if (options.shadows) 2048 else 0,
    });
    defer renderer.deinit();
    var screens = try Screens.init(gpa, engine);
    defer screens.deinit(engine);
    if (!headless and frame_budget == null and play_mode == null) screens.rememberPanels(engine);
    try screens.load(engine);
    screens.panels_open = engine.os.envVar("FOUNDRY_COURT_OVERLAY") != null;

    // The mixer is the game's (audio.md §7). No device is a configuration, not a fault.
    // Its streams decode on the engine's background pool, beside the frame (music.md §6.2).
    const mixer: ?*audio.Mixer = audio.Mixer.init(gpa, engine.platform, &engine.assets, .{ .tasks = engine.tasks(), .streams = music_mod.streams }) catch |err| blk: {
        log.warn("no audio device ({t}); the court is silent", .{err});
        break :blk null;
    };
    // audio.md's three-call teardown: voices give their assets back, then the loader goes.
    defer if (mixer) |m| {
        m.shutdown();
        _ = engine.assets.unregisterLoader(gpa, asset.schemas.sound.id);
        m.deinit();
    };
    if (mixer) |m| try engine.assets.registerLoader(gpa, m.soundLoader());
    var sounds: sounds_mod.Sounds = .{ .mixer = mixer, .set = sounds_mod.SoundSet.find(&engine.store), .store = &engine.store };
    // The court's buses and effects (mixing.md §11), and the player's three volumes on them.
    sounds.useMix(&engine.store, sounds_mod.MixSet.find(&engine.store));
    sounds.applyVolumes(prefs.options());
    log.info("volumes: master {d:.2} ({t}), music {d:.2} ({t}), effects {d:.2} ({t})", .{
        prefs.volume.value, prefs.volume.origin, prefs.music.value, prefs.music.origin, prefs.effects.value, prefs.effects.origin,
    });
    // Torn down before the mixer, whose voices it fades.
    // The output the player chose, by name, found again among this session's outputs.
    var outputs: Outputs = .{};
    outputs.setWanted(prefs.output());
    outputs.refresh(engine.platform, mixer);
    var soundtrack = music_mod.Soundtrack.init(gpa, mixer, &engine.assets, music_mod.MusicSet.find(&engine.store), engine.step_delta.toSecondsF32(), music_log);
    defer soundtrack.deinit();

    var content = render3d.Content.init(gpa, &renderer, &engine.assets, .default);
    defer content.deinit();
    // M41 (`environment.md` §11): the night, the court's sky and its indirect light, prefiltered
    // on the pool. A frame names it only once it is ready, so none waits for it.
    const environment: render3d.EnvironmentHandle = if (settings.environment.isNone()) .none else content.requestEnvironment(settings.environment) catch |err| blk: {
        log.warn("the court's environment is not lighting anything ({t})", .{err});
        break :blk .none;
    };
    defer if (!environment.isNone()) content.releaseEnvironment(environment);
    var sky_frames: u64 = 0;
    // M42 (`tone.md` §10): the night's tone, acquired whole, and the exposure it adapts by,
    // stepped by simulation time so a scripted run's EV trace is the same every time (I9).
    var tone = Tone.init(&content, &engine.store, settings);
    defer tone.deinit(&content);
    try engine.assets.registerLoader(gpa, asset.collisionMeshLoader());
    const level = try content.acquireModel(settings.level);
    defer content.releaseModel(level);
    // The game and its replay read these meshes; they outlive both.
    var navigation = nav_mod.Navigation.init(gpa);
    defer navigation.deinit(engine.tasks(), &renderer, &content);
    var game = game_mod.Game.init(gpa);
    defer game.deinit(&engine.assets, &content);
    game.meshes = &navigation.meshes;
    game.refresh(&engine.store, &engine.assets, &content, engine.step_delta.toSecondsF32());
    if (game.walk.character.isNone() or game.walk.collisions[0].body.isNone()) return error.MissingLevelCollision;
    measureLevelMesh(gpa, engine, &game.walk);
    if (sounds.set) |set| {
        game.stride = set.step_distance;
    }
    // M32: the warden's navigation mesh, built on the pool from the level it just loaded.
    if (engine.os.envVar("FOUNDRY_COURT_NAV")) |value| {
        if (std.mem.eql(u8, value, "show")) {
            navigation.shown = true;
        } else if (std.mem.eql(u8, value, "off")) {
            navigation.off = true;
        } else log.warn("FOUNDRY_COURT_NAV='{s}' is neither show nor off; the mesh is built and not drawn", .{value});
    }
    {
        const asked = engine.os.monotonicNanos(); // Measurement only.
        navigation.request(engine.tasks(), &engine.store, &engine.assets, gateBox(&game), asked);
        log.info("navigation: the request took {d:.3}ms on the main thread", .{@as(f64, @floatFromInt(engine.os.monotonicNanos() - asked)) / core.time.ns_per_ms});
    }
    // M46: every word code draws, in the chosen language, formatted again when the string
    // generation moves (a language chosen, the system's changed, content reloaded).
    var words: text_mod.Words = .init(gpa);
    defer words.deinit();
    try words.update(engine.strings(), engine.stringGeneration());
    var fonts_generation = engine.stringGeneration();
    // The Language row's names: "System", then each installed language's own name.
    var language_names: [locale.strings.max_locales + 2][]const u8 = undefined;
    const rumble = controls.Rumble.read(&engine.store);
    const goal_ticks: u64 = @intFromFloat(@round(settings.goal_seconds / engine.step_delta.toSecondsF32()));

    // The proof replays every admitted tick against a fresh simulation in this binary.
    // It borrows the same merged content, not the presentation's pose or state.
    var replay: ?game_mod.Game = if (play_mode != null) game_mod.Game.init(gpa) else null;
    defer if (replay) |*fresh| fresh.deinit(&engine.assets, null);
    if (replay) |*fresh| {
        fresh.meshes = &navigation.meshes;
        fresh.refresh(&engine.store, &engine.assets, null, engine.step_delta.toSecondsF32());
        fresh.stride = game.stride;
    }
    var replay_ticks: u64 = 0;
    const costs = try gpa.create(Costs);
    defer gpa.destroy(costs);
    costs.* = .{};

    var content_generation = engine.contentGeneration();
    var script_driver = if (play_mode) |m| scripted.ScriptDriver.init(m) else null;
    var menus: menus_mod.Menus = .{};
    // Each menu screen's layout, resolved once a content generation (`game-ui.md` §9.3), and
    // the most any frame of it left unbound, reported at exit.
    var layouts: std.EnumArray(menus_mod.Screen, ?app.UiLayoutHeld) = .initFill(null);
    for (std.enums.values(menus_mod.Screen)) |s| if (s.layout()) |name| layouts.set(s, .init(core.ContentId.fromString(name)));
    defer for (&layouts.values) |*h| if (h.*) |*held| held.deinit();
    var reports: std.EnumArray(menus_mod.Screen, ?ui.ScreenReport) = .initFill(null);
    var widest = [_]struct { name: [64]u8 = undefined, len: usize = 0, by: f32 = 0 }{.{}} ** std.enums.values(menus_mod.Screen).len;
    var screen_arena: std.heap.ArenaAllocator = .init(gpa);
    defer screen_arena.deinit();
    var last_frame_ns: u64 = 0;
    var output_names: [@import("platform").audio.max_outputs + 1][]const u8 = undefined;
    var chosen = prefs.options();
    var owed: walk_mod.Owed = .{};
    var guard: controls.Guard = .{};
    var last_device: controls.LastDevice = .{};
    var bindings_screen: rebinding.Controls = .{};
    const table = try gpa.create(rebinding.Table);
    defer gpa.destroy(table);
    table.* = .{};
    // A script's hands reach its ticks through a tick view of their own, as a person's
    // actions reach theirs through the engine's (`controls.handsFrame`).
    const hands = try gpa.create(input.TickView);
    defer gpa.destroy(hands);
    hands.* = .empty;
    _ = controls.syncContexts(&engine.actions, false);
    // `FOUNDRY_COURT_PAD=xbox|playstation`: a virtual pad for runs nobody plays (`pad.zig`).
    const virtual_pad = try gpa.create(@import("pad.zig").Pad);
    defer gpa.destroy(virtual_pad);
    virtual_pad.* = .fromEnv(engine);
    virtual_pad.attach(engine);
    defer virtual_pad.deinit(engine);
    var nav_report: nav.Report = .{};
    var quit_by_menu = false;
    var captured_for: ?game_mod.Phase = null;
    var skin_dropped: u32 = 0;
    // M40 (`shadows-local.md` §12): the most beacon lights casting in one frame, and their tiles.
    var local_peak: render3d.Stats = .{};

    log.info("WASD walk, Space jump, E light a beacon, mouse or arrows look, Escape pause; menus: arrows, Enter, Escape or the pointer", .{});
    log.info("content: '{s}', exposure {d:.1}, warden speed {d:.2}; {d} selected package(s)", .{
        settings.title, settings.lighting.exposure_ev100 orelse 0, if (game.warden) |w| if (w.settings) |s| s.speed else 0 else 0, selected.len,
    });
    // Headless with neither a budget nor a script would run for ever.
    const limit: ?u64 = frame_budget orelse if (headless and play_mode == null) @as(u64, 120) else null;
    if (headless) engine.platform.setClockStep(engine.step_delta);
    var skipped: u64 = 0;
    var pace_next: u64 = 0;
    while (!engine.shouldQuit()) {
        const started = if (!headless) engine.os.monotonicNanos() else 0;
        engine.beginFrame();
        // Before any tick: a reload replaced what the warden's rig borrows, here and in its replay.
        if (engine.contentGeneration() != content_generation) {
            content_generation = engine.contentGeneration();
            screens.resolveTheme(engine);
            fonts_generation = engine.stringGeneration();
            game.contentChanged(&engine.assets) catch |err| log.warn("the warden's rig could not follow a content change ({t})", .{err});
            if (replay) |*fresh| fresh.contentChanged(&engine.assets) catch |err| log.warn("the replay's rig could not follow a content change ({t})", .{err});
        }
        {
            const scope = engine.beginScope("navigation.pump");
            defer scope.end();
            navigation.pump(engine.frame_index, engine.os.monotonicNanos(), if (game.gate) |*g| g.progress >= 1 else false);
        }
        var lost_focus = false;
        while (engine.nextEvent()) |event| switch (event) {
            .window_resized => |resized| prefs.noteResize(resized.logical_size),
            .window_focus_lost => {
                lost_focus = true;
                log.info("the window lost focus at tick {d}", .{engine.stepper.tick});
            },
            // The list changed: a chosen output that came back is followed again.
            .audio_outputs_changed => outputs.refresh(engine.platform, mixer),
            .audio_output_lost => log.info("audio: the chosen output went away; following the system default", .{}),
            else => {},
        };

        // The words, again when they may differ, and the chosen language's fonts with them.
        try words.update(engine.strings(), engine.stringGeneration());
        if (fonts_generation != engine.stringGeneration()) {
            fonts_generation = engine.stringGeneration();
            screens.useLanguageFonts(engine);
        }

        const info = engine.windowInfo();
        const logical: platform.Size = if (info) |i| i.logical_size else .{ .width = prefs.width.value, .height = prefs.height.value };
        if (info) |i| screens.followScale(engine, i.scale);

        // 1. What the hands did: a person's devices, or the script's.
        // Play waits for the first mesh (`agents.md` §9), and so do a script's hands.
        // A person's are the frame's actions (`input.md` §11); the walk reads its own in each tick.
        const actions_now = engine.actionFrame();
        guard.update(actions_now);
        last_device.note(&engine.input);
        var frame: scripted.Frame = if (script_driver) |*d|
            (if (navigation.ready) d.next(&game) else scripted.Frame{})
        else
            .{ .keys = controls.menuKeys(actions_now, &guard) };
        if (script_driver != null) {
            const pressed = controls.handsFrame(engine.inputMap(), frame.intent);
            hands.feed(&pressed, &engine.input);
        }

        // 2. The screen, described from last frame's menu state, and what was picked on it.
        var use_buffer: [controls.label_capacity]u8 = undefined;
        const labels = engine.inputSources().labels;
        const pad_in_use: ?platform.GamepadState = if (last_device.pad) |slot| engine.input.gamepads[slot] else null;
        const showing = menus.screen(game.phase);
        if (showing == .controls) table.fill(&bindings_screen, engine.inputMap(), &words.controls, labels, words.sourceNames(), pad_in_use, engine.strings());
        var layout_diags: data.Diagnostics = .init(gpa, .default);
        defer layout_diags.deinit(gpa);
        const layout: ?*const ui.Layout = if (layouts.getPtr(showing).*) |*held| try held.get(gpa, &engine.store, engine.strings(), engine.contentGeneration(), engine.stringGeneration(), &layout_diags) else null;
        for (layout_diags.items.items) |d| log.warn("{s}", .{d.message});
        // The kernel's intents: a person's menu actions, or a script's presses. While Controls
        // listens for a binding, the keys are the capture's and the kernel takes none.
        const listening = showing == .controls and bindings_screen.mode != .browse;
        const menu_nav: ui.Nav = if (listening) .{} else if (script_driver != null) controls.keysNav(frame.keys) else controls.menuNav(actions_now, &engine.input, &guard);
        // Motion steps by the frame's own time; a script's by none, so its replay stays exact.
        const frame_ns = engine.os.monotonicNanos();
        const frame_dt: f32 = if (script_driver != null or last_frame_ns == 0) 0 else @min(0.1, @as(f32, @floatFromInt(frame_ns -| last_frame_ns)) / 1e9);
        last_frame_ns = frame_ns;
        var beacon_labels: [game_mod.Game.max_beacons]hud.Label = undefined;
        _ = screen_arena.reset(.retain_capacity);
        // The HUD's counted lines, in the chosen language with its plural rules, timed as
        // `hud.lines` (`localization.md` §5.2).
        const lines = lines: {
            const scope = engine.beginScope("hud.lines");
            defer scope.end();
            break :lines try text_mod.hudLines(screen_arena.allocator(), engine.strings(), game.litCount(), game.beacon_count);
        };
        const chosen_language = languagePosition(engine, pseudo_run);
        const shown = shown: {
            const scope = engine.beginScope(if (showing == .options) "ui.options" else "ui.screen");
            defer scope.end();
            break :shown try screens.describe(engine, .{
                .controls_text = &words.controls,
                .use_label = controls.useLabel(&use_buffer, engine.inputMap(), last_device, &engine.input, labels, words.sourceNames()),
                .outputs = outputs.names(words.controls.system_default, &output_names),
                .strings = engine.strings(),
                .count_line = lines.count,
                .beacons_line = lines.beacons,
                .objective_line = lines.objective,
                .goal_line = lines.goal,
                .languages = languageNames(&language_names, engine, words.controls.language_system, pseudo_run),
                .language = chosen_language,
                .output = outputs.position(mixer),
                .table = table,
                .phase = game.phase,
                .menus = &menus,
                .text = &words.text,
                .layout = layout,
                .lit = game.litCount(),
                .beacons = game.beacon_count,
                .aimed = game.aimed != null,
                .gate_open = if (game.gate) |*g| g.opening else false,
                .has_gate = game.gate != null,
                .show_goal = game.tick < goal_ticks,
                .size = .init(@floatFromInt(logical.width), @floatFromInt(logical.height)),
                .labels = if (game.phase == .playing) beaconLabels(&beacon_labels, &game, logical) else &.{},
            }, &chosen, screen_arena.allocator(), menu_nav, frame_dt, script_driver == null, menus.takeRefocus());
        };
        if (showing != .hud) {
            const seen = reports.get(showing) orelse ui.ScreenReport{};
            reports.set(showing, .{
                .missing = @max(seen.missing, shown.report.missing),
                .unused = @max(seen.unused, shown.report.unused),
                .overflowing = @max(seen.overflowing, shown.report.overflowing),
            });
            // The node cut the most, kept by name past the frame that borrowed it.
            if (shown.report.widest) |name| if (shown.report.widest_by > widest[@intFromEnum(showing)].by) {
                const w = &widest[@intFromEnum(showing)];
                w.len = @min(name.len, w.name.len);
                @memcpy(w.name[0..w.len], name[0..w.len]);
                w.by = shown.report.widest_by;
            };
        }
        if (shown.opened) menus.confirm_opened = true;

        // The debug overlay declares no key of its own; F1 is the court's choice for it.
        if (actions_now.state(walk_mod.actions.panels).pressed) screens.panels_open = !screens.panels_open;
        nav_report = .{};
        if (navigation.mesh()) |mesh| nav_report.readMesh(mesh);
        nav_report.readMeshes(&navigation.meshes, navigation.current);
        if (game.crowd) |*crowd| nav_report.readCrowd(crowd);
        // What the court's world holds, and the frame's work, for the physics panel
        // (`collision-scale.md` §12). Nothing else reads the counters, so the frame takes them.
        const physics_report = game.walk.world.report().withCounters(game.walk.world.takeCounters());
        try screens.describePanels(engine, .init(@floatFromInt(logical.width), @floatFromInt(logical.height)), &renderer, mixer, &nav_report, if (game.warden) |*w| &w.report else null, &physics_report);

        // 3. The menu's answer. Only a phase change travels to the tick.
        const was_controls = showing == .controls;
        var command: menus_mod.Command = .none;
        if (was_controls) {
            // Browsing, the kernel moves the focus and a cell is pressed through the screen; while
            // it listens, the keys are the capture's own.
            const keys: menus_mod.Keys = if (listening) frame.keys else .{ .back = shown.back };
            const r = bindings_screen.update(keys, &engine.input, engine.inputMap(), null, if (listening) null else shown.controls_clicked);
            if (r.moved) sounds.click();
            if (r.closed) menus.closeControls();
            if (r.change) |*change| saveControls(gpa, engine, change);
        } else if (shown.answer) |yes| {
            command = menus.answer(yes);
        } else command = menus.update(game.phase, shown.picked, shown.back);
        if (!was_controls and menus.screen(game.phase) == .controls) bindings_screen.open();
        if (shown.output) |at| {
            if (outputs.choose(mixer, at)) prefs.noteOutput(outputs.wantedName());
        }
        if (shown.language) |at| chooseLanguage(engine, &prefs, at, pseudo_run);
        if (command == .play and !navigation.ready) command = .none;
        // Losing the window pauses a game in play: the capture is gone, and is asked for
        // again only when the player resumes (§4.2).
        if (lost_focus and game.phase == .playing and command == .none) command = .pause;
        switch (command) {
            .none => {},
            .quit => {
                quit_by_menu = true;
                engine.requestQuit();
            },
            else => sounds.click(),
        }
        if (shown.options_changed) {
            prefs.noteOptions(chosen);
            sounds.applyVolumes(chosen);
        }
        frame.intent.action = command.action();
        frame.intent.navigation = navigation.takeOwed();
        owed.feed(frame.intent);

        // 4. The ticks. Each reads its own tick view: a press reaches exactly one tick.
        while (engine.nextStep()) |step| {
            var intent = if (script_driver != null) walk_mod.actionIntent(hands.take().actions, .{}) else person: {
                // Sensitivity and invert are the player's (§8); the arrows stay as they are.
                var read = walk_mod.actionIntent(step.actions, .{
                    .sensitivity = chosen.sensitivity,
                    .invert = chosen.invert,
                    .captured = step.tick_input.mouse.captured,
                });
                guard.apply(step.actions, &read);
                break :person read;
            };
            const choice = owed.take();
            intent.action = choice.action;
            intent.navigation = choice.navigation;
            {
                // Conservative upper bound: the move plus the other gameplay and audio work.
                const scope = engine.beginScope("character");
                defer scope.end();
                try game.step(intent, step.delta.toSecondsF32());
                tone.pending_dt += step.delta.toSecondsF32();
                sounds.onEvents(&game);
                soundtrack.onEvents(&game);
            }
            if (replay) |*fresh| {
                const scope = engine.beginScope("court.replay");
                defer scope.end();
                try fresh.step(intent, step.delta.toSecondsF32());
                try verifyReplay(game.hashTick(), fresh.hashTick());
                replay_ticks += 1;
            }
            if (game.gate_rested) if (gateBox(&game)) |gate| navigation.gateOpened(engine.tasks(), &engine.store, &engine.assets, gate, engine.os.monotonicNanos());
        }
        navigation.noteAdopted(game.generation);

        // 5. Captured while playing, released in every menu (§4.4). Asked once per change.
        if (captured_for != game.phase) {
            captured_for = game.phase;
            // One line per change, so a run that went somewhere else says where and when.
            log.info("phase {s} at tick {d}, feet ({d:.2}, {d:.2}, {d:.2})", .{
                @tagName(game.phase), engine.stepper.tick, game.walk.result.feet.x, game.walk.result.feet.y, game.walk.result.feet.z,
            });
            capture(engine, game.phase == .playing);
            if (game.phase == .caught) rumble.play(engine);
        }
        // The walk's context in play and the menus' otherwise, from the next frame's evaluation.
        if (controls.syncContexts(&engine.actions, game.phase == .playing)) guard.arm(engine.inputMap(), &engine.input);

        const extent: render3d.Extent2D = if (info) |i| .{ .width = i.pixel_size.width, .height = i.pixel_size.height } else .{ .width = logical.width, .height = logical.height };
        navigation.prepare(&renderer, &content);
        const ev = tone.exposure(renderer.measurement(), settings.lighting.exposure_ev100);
        const drew = draw(engine, &renderer, &content, &screens, level, readyEnvironment(&content, environment), tone.handle, ev, &game, &navigation, settings, extent, logical, if (info) |i| i.scale else 1) catch |err| blk: {
            if (!app.Engine.frameSkippable(err)) return err;
            break :blk false;
        };
        if (drew and renderer.frameStats().sky_drawn) sky_frames += 1;
        if (drew) tone.noteFrame(renderer.frameStats());
        skin_dropped += renderer.frameStats().skin_budget_dropped;
        if (renderer.frameStats().shadow_local_lights > local_peak.shadow_local_lights) local_peak = renderer.frameStats();
        {
            // Criterion 4's measure (music.md §1), and mixing.md's criterion 6: the main
            // thread's audio work, now with the listener, each spatial voice's ray and its
            // placement, which `update` does.
            const scope = engine.beginScope("audio");
            defer scope.end();
            sounds.frame(&game);
            sounds.setPaused(game.phase == .paused);
            if (mixer) |m| m.update();
            soundtrack.update();
        }
        soundtrack.frame(&game);
        // Every ten seconds at the court's 60 Hz.
        if (music_log and engine.frame_index % 600 == 0) soundtrack.report("so far");
        // The null device has no thread: a frame's worth of audio is mixed here, so voices
        // end and a long headless run plays every sound it starts.
        if (comptime platform.backend == .null) if (mixer) |m| {
            _ = engine.platform.stepAudio(m.device, 48_000 / 60) catch |err| log.warn("the null device did not step ({t})", .{err});
        };
        prefs.tick(gpa);
        // The profiler measures frame work, not the deliberate 60 Hz idle below.
        engine.endFrame();
        if (engine.profiler()) |recorder| {
            costs.add(recorder);
            navigation.noteFrame(recorder);
        }
        if (!drew) {
            skipped += 1;
            engine.os.sleep(engine.step_delta);
            pace_next = 0;
        } else if (!headless) {
            const budget: u64 = @intCast(engine.step_delta.ns);
            pace_next = if (pace_next == 0) started + budget else pace_next + budget;
            const now = engine.os.monotonicNanos();
            if (now < pace_next) engine.os.sleep(.fromNanos(@intCast(pace_next - now))) else if (now - pace_next > 250 * core.time.ns_per_ms) pace_next = now;
        }
        if (limit) |n| if (engine.frame_index >= n) break;
        if (script_driver) |d| if (d.done) break;
    }
    prefs.flush(gpa);
    sounds.silence();
    const stats = renderer.frameStats();
    const commands_dropped = if (mixer) |m| m.commandsDropped() else 0;
    costs.report();
    screens.timeChain(engine);
    log.info("stopped after {d} frames ({d} skipped), {d} ticks; {d} draws, {d} lights; phase {s}; feet ({d:.3}, {d:.3}, {d:.3})", .{
        engine.frame_index, skipped, engine.stepper.tick, stats.draws, stats.lights, @tagName(game.phase), game.walk.result.feet.x, game.walk.result.feet.y, game.walk.result.feet.z,
    });
    log.info("sounds: {d} asked for, {d} played, {d} dropped; {d} mixer command(s) and {d} event(s) dropped", .{
        sounds.requested, sounds.played, sounds.dropped, commands_dropped, game.events_dropped,
    });
    log.info("footsteps: {d} by their surface, {d} by the sound set's own", .{ sounds.surfaced, sounds.unsurfaced });
    log.info("local shadows: at most {d} beacon lights casting, {d} tiles, {d} local draws, {d} dropped", .{ local_peak.shadow_local_lights, local_peak.shadow_tiles, local_peak.shadow_local_draws, local_peak.shadow_lights_dropped });
    if (settings.environment.isNone()) log.info("environment: none named; no sky", .{}) else log.info("environment: {d} of {d} frames drew {f}'s sky", .{ sky_frames, engine.frame_index, settings.environment });
    if (tone.ev_range) |r| {
        log.info("tone: {d} of {d} frames drew with {f}; EV100 {d:.2} to {d:.2}, {d} bloom levels", .{ tone.frames, engine.frame_index, settings.tone, r[0], r[1], stats.bloom_levels });
    } else if (settings.tone.isNone()) log.info("tone: none named; the config's EV100", .{}) else log.info("tone: no frame drew with {f}", .{settings.tone});
    soundtrack.report("at exit");
    const t = screens.text;
    if (t.frames == 0) log.info("text: the screens drew no face", .{}) else log.info("text: {d} frames in the theme's face, {d} glyphs drawn, {d} rasterized, at most {d} page(s), {d} dropped", .{ t.frames, t.glyphs, t.rasterized, t.pages, t.dropped });
    // `text.md` §10: a run whose theme names a face must have drawn glyphs from it and
    // dropped none, because a dropped glyph is a page count too small for the court's text.
    // A face the theme names and no frame drew is a theme that did not resolve, which the
    // fallback style would otherwise hide.
    const names_face = if (engine.store.lookup(core.ContentId.fromString(theme_id))) |r| if (r.schema.fieldIndex("face")) |i| r.fields.present(@intCast(i)) else false else false;
    if (names_face and t.frames == 0) {
        log.err("text: {s} names a face, and no frame drew in it", .{theme_id});
        return error.TextDropped;
    }
    if (t.frames != 0 and (t.glyphs == 0 or t.dropped != 0)) {
        log.err("text: the theme's face drew {d} glyphs and dropped {d}", .{ t.glyphs, t.dropped });
        return error.TextDropped;
    }
    // `game-ui.md` §12: every layout a run showed, and what it left unbound. A scripted run
    // fails on a word or value the court did not give.
    var unbound: u32 = 0;
    var overflowing: u32 = 0;
    for (std.enums.values(menus_mod.Screen)) |s| if (reports.get(s)) |r| {
        log.info("layout {s}: {d} missing, {d} unused, {d} overflowing", .{ s.layout().?, r.missing, r.unused, r.overflowing });
        const w = &widest[@intFromEnum(s)];
        if (w.by > 0) log.info("layout {s}: its node '{s}' is the most cut, by {d:.1} points", .{ s.layout().?, w.name[0..w.len], w.by });
        unbound += r.missing;
        overflowing += r.overflowing;
    };
    // M46 (`localization.md` §11.2): what the language left out. A key missing from every
    // table fails a scripted run; a key drawn from the base is a partial translation, counted.
    const words_report = engine.strings().report();
    const language_tag = if (engine.chosenLocale()) |l| l.tag else if (std.mem.eql(u8, engine.localePreference(), locale.strings.pseudo_tag)) locale.strings.pseudo_tag else "base";
    log.info("strings: in {s}, {d} missing, {d} fallen back to the base, {d} argument(s) missing, {d} warning(s)", .{
        language_tag, words_report.missing, words_report.fallen_back, words_report.arguments, words_report.warnings.len,
    });
    if (script_driver) |d| {
        if (unbound != 0) {
            log.err("play '{s}': the screens left {d} binding(s) missing", .{ @tagName(play_mode.?), unbound });
            return error.PlayScriptFailed;
        }
        if (words_report.missing != 0 or words_report.arguments != 0) {
            log.err("play '{s}': {d} word(s) missing from every table and {d} argument(s) missing", .{ @tagName(play_mode.?), words_report.missing, words_report.arguments });
            return error.PlayScriptFailed;
        }
        if (overflowing != 0) {
            log.err("play '{s}': {d} node(s) drew words wider than their box", .{ @tagName(play_mode.?), overflowing });
            return error.PlayScriptFailed;
        }
        log.info("replay: {d} tick hashes matched a fresh simulation", .{replay_ticks});
        log.info("play '{s}': {d} of {d} step(s) in {d} frames", .{ @tagName(play_mode.?), d.step, d.script.steps.len, d.ticks });
        if (!d.succeeded()) {
            if (d.failure) |why| log.err("play '{s}' failed: {s}", .{ @tagName(play_mode.?), @tagName(why) }) else log.err("play '{s}' stopped before it finished", .{@tagName(play_mode.?)});
            return error.PlayScriptFailed;
        }
        if (d.script.quits and !quit_by_menu) {
            log.err("play '{s}' did not quit through the menu", .{@tagName(play_mode.?)});
            return error.PlayScriptFailed;
        }
        // M41: a court that names an environment draws its sky; a run that drew none lit nothing
        // by it either.
        if (!settings.environment.isNone() and sky_frames == 0) {
            log.err("play '{s}' drew no sky of {f}", .{ @tagName(play_mode.?), settings.environment });
            return error.PlayScriptFailed;
        }
        // M42: a court that names a tone draws with it, and one that names none draws with none.
        if (if (settings.tone.isNone()) tone.frames != 0 else tone.frames == 0) {
            log.err("play '{s}' drew {d} frame(s) with a tone; the config names {s}", .{ @tagName(play_mode.?), tone.frames, if (settings.tone.isNone()) "none" else "one" });
            return error.PlayScriptFailed;
        }
        // §10.2: nothing a run asked for was dropped for capacity, and no frame failed.
        if (sounds.dropped != 0 or commands_dropped != 0 or game.events_dropped != 0 or skin_dropped != 0 or skipped != 0) {
            log.err("play '{s}' dropped something: {d} sound(s), {d} mixer command(s), {d} event(s), {d} skinned draw(s), {d} frame(s)", .{
                @tagName(play_mode.?), sounds.dropped, commands_dropped, game.events_dropped, skin_dropped, skipped,
            });
            return error.PlayScriptFailed;
        }
        // Criteria 2 and 3: every start on its frame, and nothing late, underrun or refused.
        if (!soundtrack.clean()) {
            log.err("play '{s}': the music was not clean (see the line above)", .{@tagName(play_mode.?)});
            return error.PlayScriptFailed;
        }
    }
}

/// `collision-extras.md` §16's `addMesh` budget, read from the level the walk holds: its
/// collision, surfaces and one-sided flags, added to a scratch world and removed, 32 times.
/// Measurement only, at load; no simulation sees the scratch world or the clock.
fn measureLevelMesh(gpa: std.mem.Allocator, engine: *app.Engine, walk: *const walk_mod.Walk) void {
    const product = engine.assets.getIfLoader(walk.collisions[0].handle, asset.collisionMeshLoader()) orelse return;
    const geometry = asset.collision_mesh.fromPayload(product.payload);
    var world: physics.World = .{};
    defer world.deinit(gpa);
    var times: [32]i64 = undefined;
    var scratch: [32]i64 = undefined;
    for (&times) |*t| {
        const started = engine.os.monotonicNanos();
        const mesh = walk_mod.addCollisionMesh(gpa, &world, geometry) catch |err| {
            log.warn("collision: the level's mesh was not measured ({t})", .{err});
            return;
        };
        t.* = @intCast(engine.os.monotonicNanos() - started);
        _ = world.removeMesh(gpa, mesh) catch unreachable; // No body holds it.
    }
    const summary = core.profile.summarise(&times, &scratch);
    log.info("collision: addMesh of the level, {d} triangles and {d} surface(s), version {d}: median {d:.4}ms p95 {d:.4}ms over 32; budget 5.00ms", .{
        geometry.indices.len / 3,                                         geometry.surfaces.len,                                         @as(u8, if (geometry.triangle_attributes.len == 0) 1 else 2),
        @as(f64, @floatFromInt(summary.median_ns)) / core.time.ns_per_ms, @as(f64, @floatFromInt(summary.p95_ns)) / core.time.ns_per_ms,
    });
}

/// The Controls screen's choice, made the player's bindings: written to `bindings.fset` and in
/// force from the next frame (ADR-0088).
fn saveControls(gpa: std.mem.Allocator, engine: *app.Engine, change: *const rebinding.Change) void {
    var next = rebinding.overridesWith(gpa, engine.bindings(), change) catch |err| {
        log.warn("controls: the new bindings were refused ({t})", .{err});
        return;
    };
    defer next.deinit(gpa);
    const saved = engine.saveBindings(&next) catch |err| {
        log.warn("controls: the bindings were not saved ({t})", .{err});
        return;
    };
    log.info("controls: {d} action(s) rebound, bindings {t}", .{ next.slice().len, saved });
}

fn capture(engine: *app.Engine, want: bool) void {
    if (engine.input.mouse.captured == want) return;
    engine.setPointerCapture(want) catch |err| {
        // Said once per phase change, and only when it matters: releasing cannot fail a
        // player, and headless has no pointer to capture.
        if (want) log.info("pointer capture unavailable ({t}); the arrows still look", .{err});
    };
}

/// The gate as a box where it stands now, for a navigation build.
fn gateBox(game: *const game_mod.Game) ?nav_mod.GateBox {
    const g = game.gate orelse return null;
    return .{ .half_extents = g.settings.half_extents, .position = g.current_pos };
}

fn verifyReplay(actual: u64, expected: u64) !void {
    if (actual != expected) return error.ReplayMismatch;
}

test "court: scripted runtime refuses a different replay hash" {
    try verifyReplay(1, 1);
    try std.testing.expectError(error.ReplayMismatch, verifyReplay(1, 2));
}

/// The environment a frame names: null when none is named or its prefilter is not yet ready.
/// Settled here, outside the frame's window, so a finished prefilter is written before it.
fn readyEnvironment(content: *render3d.Content, handle: render3d.EnvironmentHandle) ?render3d.EnvironmentHandle {
    if (handle.isNone()) return null;
    const state = (content.environmentState(handle) catch return null) orelse return null;
    return if (state == .ready) handle else null;
}

/// The court's tone (M42, `tone.md` §10): the config's, acquired whole, and its exposure, a fixed
/// record's EV or an automatic one's `render3d.Exposure`. None named, or none that loads, draws
/// at the config's EV with no tone.
const Tone = struct {
    handle: ?render3d.ToneHandle = null,
    fixed: ?f32 = null,
    adapting: ?render3d.Exposure = null,
    /// Simulation time since the last frame stepped the exposure.
    pending_dt: f32 = 0,
    /// Frames drawn with the tone, and the EV100s they drew at.
    frames: u64 = 0,
    ev_range: ?[2]f32 = null,

    fn init(content: *render3d.Content, store: *const data.Store, settings: Settings) Tone {
        if (settings.tone.isNone()) return .{};
        const handle = content.acquireTone(settings.tone) catch |err| {
            log.warn("the court's tone is not drawing anything ({t})", .{err});
            return .{};
        };
        var out: Tone = .{ .handle = handle };
        // `acquireTone` read the record whole, so it decodes here too.
        const record = store.lookup(settings.tone).?;
        if ((asset.tone.decodeTone(record.fields) catch unreachable).exposure) |e| switch (e.mode) {
            .fixed => out.fixed = e.ev100,
            .auto => out.adapting = .init(e),
        };
        return out;
    }

    fn deinit(self: *Tone, content: *render3d.Content) void {
        if (self.handle) |h| content.releaseTone(h);
        self.handle = null;
    }

    /// The EV100 the next frame draws at, stepping an automatic exposure by the time since the
    /// last.
    fn exposure(self: *Tone, measured: ?render3d.Measurement, config: ?f32) ?f32 {
        const dt = self.pending_dt;
        self.pending_dt = 0;
        if (self.handle == null) return config;
        if (self.adapting) |*e| {
            e.step(measured, dt);
            return e.ev100();
        }
        return self.fixed orelse config;
    }

    fn noteFrame(self: *Tone, stats: render3d.Stats) void {
        if (stats.curve == null) return;
        self.frames += 1;
        const ev = stats.exposure_ev100 orelse return;
        self.ev_range = if (self.ev_range) |r| .{ @min(r[0], ev), @max(r[1], ev) } else .{ ev, ev };
    }
};

/// The player's eye, as the frame draws it and as the beacons' labels are projected through.
fn courtCamera(game: *const game_mod.Game) render3d.Camera {
    return .{ .position = game.walk.eye(), .rotation = game.walk.rotation(), .vertical_fov = std.math.pi / 3.2, .near = 0.1, .far = 80 };
}

/// Each unlit beacon's place on the screen, a little above its top, and how far it is: the
/// game projects, and the kernel only draws there (`game-ui.md` §11.3). A beacon behind the eye
/// has none.
fn beaconLabels(out: []hud.Label, game: *const game_mod.Game, logical: platform.Size) []const hud.Label {
    if (logical.width == 0 or logical.height == 0) return out[0..0];
    const camera = courtCamera(game);
    const vp = camera.viewProjection(logical.width, logical.height);
    const w: f32 = @floatFromInt(logical.width);
    const h: f32 = @floatFromInt(logical.height);
    var n: usize = 0;
    for (game.beacons[0..game.beacon_count]) |*b| {
        if (b.lit or n == out.len) continue;
        const at = b.lightPosition().add(.init(0, 0.35, 0));
        const clip = vp.mulVec4(.init(at.x, at.y, at.z, 1));
        if (!(clip.w > camera.near)) continue;
        const x = (clip.x / clip.w * 0.5 + 0.5) * w;
        const y = (0.5 - clip.y / clip.w * 0.5) * h;
        out[n] = .{ .point = .init(x, y), .distance = at.sub(camera.position).length() };
        n += 1;
    }
    return out[0..n];
}

fn draw(engine: *app.Engine, renderer: *render3d.Renderer, content: *render3d.Content, screens: *Screens, level: render3d.ModelHandle, environment: ?render3d.EnvironmentHandle, tone: ?render3d.ToneHandle, exposure_ev100: ?f32, game: *game_mod.Game, navigation: *const nav_mod.Navigation, settings: Settings, extent: render3d.Extent2D, logical: platform.Size, scale: f32) !bool {
    if (extent.isEmpty()) return false;
    try renderer.begin(.{
        .camera = courtCamera(game),
        .target_size = extent,
        .clear_color = settings.clear,
        .ambient = settings.lighting.ambient,
        .exposure_ev100 = exposure_ev100,
        .environment = environment,
        .tone = tone,
        // M39 (`shadows-cascaded.md` §8): four cascades reach twice M22's 20 m across the court.
        .shadow_distance = 40,
    });
    for (settings.lighting.lights[0..settings.lighting.len]) |light| try renderer.addLight(light);
    for (game.beacons[0..game.beacon_count]) |*b| {
        if (b.lit) {
            try renderer.addLight(b.light());
        }
    }
    try content.drawModel(.{ .model = level, .world = .identity });
    for (game.beacons[0..game.beacon_count]) |b| {
        if (!b.model.isNone()) {
            try content.drawModel(.{ .model = b.model, .world = core.math.Mat4.trs(b.settings.position, .identity, .one) });
        }
    }
    if (game.gate) |g| {
        if (!g.model.isNone()) {
            try content.drawModel(.{ .model = g.model, .world = core.math.Mat4.trs(g.current_pos, .identity, .one) });
        }
    }
    if (game.warden) |*w| {
        // A warden whose set does not resolve is left undrawn; it still patrols. Its pose was made
        // on its last tick, with its feet and its gaze (`warden.zig`).
        try w.draw(content);
    }
    try navigation.draw(renderer);
    try screens.draw(engine, logical, scale);
    try engine.renderScene(.{}, renderer, &screens.overlay);
    screens.tally();
    return true;
}

test {
    _ = @import("walk.zig");
    _ = @import("light_settings.zig");
    _ = @import("light_tests.zig");
    _ = @import("walk_tests.zig");
    _ = @import("game.zig");
    _ = @import("game_tests.zig");
    _ = @import("menus.zig");
    _ = @import("sounds.zig");
    _ = @import("music.zig");
    _ = @import("music_tests.zig");
    _ = @import("prefs.zig");
    _ = @import("text.zig");
    _ = @import("hud.zig");
    _ = @import("screen_tests.zig");
    _ = @import("packages.zig");
    _ = @import("timing.zig");
    _ = @import("mod_tests.zig");
    _ = @import("nav_tests.zig");
    _ = @import("controls_tests.zig");
    _ = @import("font_tests.zig");
    _ = @import("layout_tests.zig");
    _ = @import("menu_driver.zig");
}
