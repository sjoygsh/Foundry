//! Foundry `ui` — layer L1. Depends on **`core` and `platform`, and nothing else**.
//!
//! An immediate-mode UI kernel that **draws nothing**. It reads input, decides what is hot,
//! lays out, clips — and then *describes* what should appear as a list of rectangles, text
//! runs and clip rectangles. Something above walks that list into renderer calls (ADR-0024).
//!
//! **Why it is below the renderer rather than above it.** The deciding argument was that
//! `render2d.BitmapFont` has six fields of which exactly one is a renderer thing and the
//! rest is arithmetic, so measuring text needs no renderer at all. What that buys is the
//! whole interaction model being testable with no device, no window and no frame — the
//! same reason the null RHI backend and the stepped null audio device exist. What it costs
//! is two draw vocabularies and a walker in `app`, whose one real hazard is the kernel
//! measuring text differently from the renderer drawing it; `ui.md` §8 answers that with a
//! single sanctioned conversion and a test that measures a corpus both ways.
//!
//! **One kernel, two widget sets** (ADR-0024). A debug panel and a game's HUD differ in
//! presentation and authoring, not in mechanism, so the identity/hot-active/layout/clip core
//! is written once. The rule that keeps the second widget set possible is that **no colour,
//! font, metric or string here is a literal**: style is a value passed in, text is a slice
//! the caller supplies. A kernel that obeys that can be given a content-driven theme later
//! without being rewritten; one that does not would violate I5 the moment a game used it.
//!
//! **Identity and display text are separate parameters, always** — see `id.zig` for the
//! localisation bug that rule exists to prevent.
//!
//! Everything reaching this module comes from a game, and from M7 from a mod, so ids,
//! labels, rectangles and style values are **validated and reported, never asserted**
//! (CLAUDE.md §7). `core.assert` is for kernel-internal invariants only.
//!
//! Design: `docs/design/ui.md`

pub const anchored = @import("anchored.zig");
pub const box = @import("box.zig");
pub const context = @import("context.zig");
pub const controls = @import("controls.zig");
pub const draw = @import("draw.zig");
pub const edit = @import("edit.zig");
pub const game = @import("game.zig");
pub const id = @import("id.zig");
pub const input = @import("input.zig");
pub const layout = @import("layout.zig");
pub const motion = @import("motion.zig");
pub const popup = @import("popup.zig");
pub const screen = @import("screen.zig");
pub const skin = @import("skin.zig");
pub const state = @import("state.zig");
pub const style = @import("style.zig");
pub const tree = @import("tree.zig");
pub const widget = @import("widget.zig");

// The names reached for most often. These are seen by people we do not control — a game
// today, compiled mods from M7 — so renaming one is a compatibility decision rather than a
// tidy-up (CLAUDE.md §7).
pub const Axis = layout.Axis;
pub const Color = style.Color;
pub const Command = draw.Command;
pub const Context = context.Context;
pub const DrawList = draw.DrawList;
pub const FontMetrics = style.FontMetrics;
/// How a text wraps and aligns, and where its lines sit (`game-ui.md` §3, ADR-0098).
pub const Wrap = style.Wrap;
pub const TextAlignment = style.Alignment;
/// Where a line ends and the next resumes, by the drawing walk's break rule.
pub const LineBreak = style.LineBreak;
/// A widget's identity. **Not a `ContentId`** — see `id.zig` for why the resemblance is a
/// trap and why this deliberately does not call `core.id.fnv1a64`.
pub const Id = id.Id;
pub const Input = input.Input;
/// Which keys the editors' shortcuts are on (`game-ui.md` §8).
pub const Shortcuts = input.Shortcuts;
pub const Interaction = context.Interaction;
/// One frame's navigation intents, filled by the host (`game-ui.md` §5, ADR-0097).
pub const Nav = input.Nav;
pub const Focus = context.Focus;
pub const NavIntent = context.NavIntent;
/// Where a command paints: the screen, its popups, or the tooltip over both (ADR-0097).
pub const Layer = draw.Layer;
pub const Region = layout.Region;
/// A screen's layout as content describes it (ADR-0096): `app` resolves a `foundry:ui_layout`
/// into one, and code may build one.
pub const Layout = tree.Layout;
pub const LayoutNode = tree.Node;
pub const LayoutKind = tree.Kind;
pub const LayoutSize = tree.Size;
pub const LayoutText = tree.Text;
/// A layout run one frame at a time, bound by node name (ADR-0096, `game-ui.md` §10).
pub const Screen = screen.Screen;
pub const ScreenValue = screen.Value;
pub const ScreenReport = screen.Report;
pub const Style = style.Style;
/// A theme's images and extra colours for the game widget set (ADR-0041).
pub const Skin = skin.Skin;
pub const SkinPart = skin.Part;
pub const SkinPatch = skin.Patch;
pub const SkinIcon = skin.Icon;
/// What the kernel remembers between frames for the few widgets that need it. Not a
/// caller's storage: see `state.zig` for where that line is drawn and why.
pub const WidgetState = state.State;
pub const TextRef = draw.TextRef;
/// An image the caller numbers, a rectangle of it, and a nine-slice's borders: what the
/// `image` and `nine_slice` commands carry instead of textures (ADR-0041).
pub const ImageRef = draw.ImageRef;
pub const ImageSource = draw.Source;
pub const Insets = draw.Insets;
pub const nineSlice = draw.nineSlice;

// The debug widget set of `ui.md` §10, complete. These are names a game sees today and a
// mod sees from M7, so renaming one is a compatibility decision (CLAUDE.md §7).
pub const beginPanel = widget.beginPanel;
pub const endPanel = widget.endPanel;
pub const beginRow = widget.beginRow;
pub const endRow = widget.endRow;
pub const beginScroll = widget.beginScroll;
pub const endScroll = widget.endScroll;
pub const button = widget.button;
pub const buttonIn = widget.buttonIn;
pub const checkbox = widget.checkbox;
pub const checkboxIn = widget.checkboxIn;
pub const collapsingHeader = widget.collapsingHeader;
pub const label = widget.label;
pub const paragraph = widget.paragraph;
pub const paragraphIn = widget.paragraphIn;
pub const plot = widget.plot;
pub const PlotOptions = widget.PlotOptions;
pub const separator = widget.separator;
pub const slider = widget.slider;
pub const sliderStepped = widget.sliderStepped;
pub const sliderIn = widget.sliderIn;
pub const sliderInt = widget.sliderInt;
pub const sliderIntIn = widget.sliderIntIn;
pub const spacer = widget.spacer;
pub const textField = widget.textField;
pub const textFieldIn = widget.textFieldIn;
pub const textArea = widget.textArea;
pub const textAreaIn = widget.textAreaIn;

// The additions the content-skinned game widget set needs (ADR-0041). Existing controls
// above use the same functions and become skinned when `Context.skin` is non-null; these
// are new interactions rather than a parallel implementation of buttons or fields.
pub const tabs = game.tabs;
pub const selectable = game.selectable;
pub const selectableIn = game.selectableIn;
pub const image = game.image;
pub const imageIn = game.imageIn;
pub const icon = game.icon;
pub const iconIn = game.iconIn;
pub const reorderList = game.reorderList;
pub const reorderButton = game.reorderButton;
pub const ReorderMove = game.ReorderMove;
pub const ReorderDirection = game.ReorderDirection;

// The game screens' remaining widgets (`game-ui.md` §7), each with its `In` form.
pub const dropdown = controls.dropdown;
pub const dropdownIn = controls.dropdownIn;
pub const radioGroup = controls.radioGroup;
pub const radioGroupIn = controls.radioGroupIn;
pub const stepper = controls.stepper;
pub const stepperIn = controls.stepperIn;
pub const progress = controls.progress;
pub const progressIn = controls.progressIn;
pub const imageButton = controls.imageButton;
pub const imageButtonIn = controls.imageButtonIn;

// What floats over a screen (`game-ui.md` §4, ADR-0097): popups opened from a rectangle,
// modals that hold everything under them, and tooltips attached to the widget before them.
pub const beginPopup = popup.beginPopup;
pub const endPopup = popup.endPopup;
pub const beginModal = popup.beginModal;
pub const endModal = popup.endModal;
pub const tooltip = popup.tooltip;
pub const PopupPlacement = popup.Placement;
pub const max_popups = context.max_popups;

// Motion stepped by the caller's `Input.dt` (`game-ui.md` §6, ADR-0097): the eases, the
// durations a theme sets, and how a screen enters.
pub const Ease = motion.Ease;
pub const Transitions = style.Transitions;
pub const Enter = popup.Enter;
pub const Entering = popup.Entering;
pub const beginEnter = popup.beginEnter;
pub const endEnter = popup.endEnter;

// Labels over the world at a point the game projects (`game-ui.md` §11.3, ADR-0098).
pub const beginAnchored = anchored.beginAnchored;
pub const endAnchored = anchored.endAnchored;
pub const Anchored = anchored.Anchored;

/// Step a game's own value toward `target` over `seconds` by this frame's `Input.dt`, a HUD
/// counter's pulse for example. `Context.animateFrom` names a start.
pub fn animate(ctx: *Context, id_: Id, target: f32, seconds: f32, ease: Ease) f32 {
    return ctx.animate(id_, target, seconds, ease);
}

test {
    _ = anchored;
    _ = box;
    _ = context;
    _ = controls;
    _ = draw;
    _ = edit;
    _ = game;
    _ = id;
    _ = input;
    _ = layout;
    _ = motion;
    _ = popup;
    _ = screen;
    _ = @import("screen_tests.zig");
    _ = skin;
    _ = state;
    _ = style;
    _ = tree;
    _ = widget;
    _ = @import("nav_tests.zig");
    _ = @import("motion_tests.zig");
    _ = @import("controls_tests.zig");
    _ = @import("edit_tests.zig");
}
