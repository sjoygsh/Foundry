//! Foundry `app` — layer L4.
//!
//! Depends on every module below it; nothing depends on it except games, samples, tools,
//! and eventually `abi` (L5).
//!
//! Short by design. `app` owns the **shape of a frame** and the **order subsystems come
//! up and go down**, and almost nothing else. Both are decisions every future subsystem
//! has to fit into, which is why they live in one place rather than being rediscovered
//! per subsystem.
//!
//! Design: `docs/design/app-and-frame-loop.md`

const engine = @import("engine.zig");

pub const log_sink = @import("log_sink.zig");

/// The user's own preferences, on disk, and the resolution that decides which of a
/// built-in fallback, a content default and a saved preference wins (`distribution.md`
/// §§4-6, ADR-0031). **Opt-in**: an application that keeps no preferences constructs none
/// of this, and the engine owns no `Storage`, because the engine does not own an
/// application's configuration.
/// Local evidence a session leaves behind: a bounded log, and whether the last one closed
/// cleanly. Opt-in, and not crash recovery (`distribution.md` §10).
pub const diagnostics = @import("diagnostics.zig");
/// A player's bindings on disk, `<user data>/bindings.fset` (ADR-0088): overrides keyed by
/// action, merged by action, never content. `Engine` reads it after content loads and writes
/// it through `saveBindings`.
pub const input_bindings = @import("input_bindings.zig");
/// The logic of a controls screen, with none of the screen (`second3d.md` §12): hear a press,
/// refuse a clash and say with what, swap, clear, put the defaults back, and save.
pub const rebinding = @import("rebinding.zig");
pub const Rebinding = rebinding.Rebinding;
/// What the public table publishes input from: the frame and tick views, the map, the enabled
/// contexts and the overrides, borrowed (`input.md` §10, ADR-0090).
pub const InputSources = @import("input_sources.zig").InputSources;
/// What a mod may learn about the program it is in (ADR-0108); `Engine.hostInfo` fills one.
pub const HostInfo = host_info.HostInfo;
/// Foundry's own version, from `build.zig.zon`.
pub const version = host_info.version;
const host_info = @import("host_info.zig");
/// What is installed, what the player chose and in what order, and what that order
/// overrides (`mod-management.md` §4, ADR-0040). Opt-in, like settings: a host that loads
/// only its own packages constructs none of it.
pub const mods = @import("mods.zig");
/// A player's named, ordered selections, one file each (ADR-0040). What `mods` restores from
/// and applies to.
pub const profiles = @import("profiles.zig");
/// A player's save slots, one `.fslot` file each: a label, a picture and a save this layer
/// never looks inside (ADR-0115). Opt-in, like settings.
pub const saves = @import("saves.zig");
pub const settings = @import("settings.zig");
pub const ui_draw = @import("ui_draw.zig");
pub const ui_nav = @import("ui_nav.zig");
pub const ui_clipboard = @import("ui_clipboard.zig");
/// A `foundry:ui_theme` record resolved into a style, a skin, a font and the walker's image
/// table, or one warning and the host's fallback (ADR-0041).
pub const ui_theme = @import("ui_theme.zig");
pub const UiTheme = ui_theme.Theme;
pub const resolveUiTheme = ui_theme.resolve;
pub const resolveUiThemeAt = ui_theme.resolveAt;
/// A `foundry:ui_layout` record resolved into a `ui.Layout`, or one warning and nothing to draw
/// (ADR-0096); `UiLayoutHeld` resolves it again when content or the chosen language changes.
pub const ui_layout = @import("ui_layout.zig");
pub const UiLayout = ui_layout.Layout;
pub const UiLayoutHeld = ui_layout.Held;
pub const resolveUiLayout = ui_layout.resolve;

/// A `foundry:nav_mesh` record read into what `nav` builds from (ADR-0109).
pub const NavRecipe = @import("nav_recipe.zig").NavRecipe;

pub const ModSet = mods.ModSet;
pub const Slots = saves.Slots;
pub const Engine = engine.Engine;
pub const EngineOf = engine.EngineOf;
pub const Config = engine.Config;
pub const ContentPackage = engine.ContentPackage;
pub const InitError = engine.InitError;
pub const Step = engine.Step;
pub const InputConfig = engine.InputConfig;
pub const BindingsSaved = engine.BindingsSaved;
pub const MemoryHandle = engine.MemoryHandle;
pub const MemoryReport = engine.MemoryReport;
/// The names the engine gives its own timing spans (`debug-overlay.md` §4.3).
pub const span = engine.span;
pub const environment = engine.environment;
/// The surface a game's window asks for: whichever one the selected graphics backend presents
/// to. A game sets `WindowConfig.surface` to this rather than naming Metal or Vulkan, which it
/// has no business knowing (`CLAUDE.md` §4.2).
pub const window_surface = engine.window_surface;
/// Which graphics backend this build draws with, by name, for logs and overlays.
pub const graphics_backend = engine.graphics_backend;
/// Where content lives, answerable before an `Engine` exists — which is when a host that
/// discovers its packages needs it (`public-abi.md` §13).
pub const contentDirOf = engine.contentDirOf;

/// The UI walker (ADR-0024, `docs/design/ui.md` §8). `ui` describes a frame and cannot see
/// a renderer; this is the only thing that sees both, and `UiFont` is the only sanctioned
/// way to build the `ui.FontMetrics` the kernel measures with.
pub const drawUi = ui_draw.draw;
/// `ui.Nav` from the actions a game names (`game-ui.md` §5).
pub const uiNav = ui_nav.uiNav;
pub const UiNavActions = ui_nav.UiNavActions;
/// The system clipboard for the UI's editors (`game-ui.md` §8).
pub const uiPaste = ui_clipboard.uiPaste;
pub const uiCopy = ui_clipboard.uiCopy;
pub const UiFont = ui_draw.Font;
pub const UiFace = ui_draw.Face;
pub const UiDrawOptions = ui_draw.Options;
/// A solid patch in a font's texture, and the check that turns one into `UiDrawOptions.solid`.
pub const UiSolidPatch = ui_draw.SolidPatch;
pub const uiSolidRegion = ui_draw.solidRegion;

/// One line from the in-memory log ring (`debug-overlay.md` §6), and what a reader asks
/// for. The ring itself is `log_sink`, which is ambient because `std.log` reaches it from
/// code that has no engine pointer to ask.
pub const LogRecord = log_sink.Record;
pub const LogFilter = log_sink.Filter;
pub const LogView = log_sink.View;

/// Drop this into a game's root source file to route Foundry's logging:
///
///     pub const std_options = app.std_options;
pub const std_options = log_sink.std_options;

test {
    _ = engine;
    _ = log_sink;
    _ = diagnostics;
    _ = input_bindings;
    _ = rebinding;
    _ = @import("input_sources.zig");
    _ = mods;
    _ = @import("nav_recipe.zig");
    _ = profiles;
    _ = saves;
    _ = settings;
    _ = ui_draw;
    _ = ui_nav;
    _ = ui_clipboard;
    _ = ui_theme;
    _ = ui_layout;
}
