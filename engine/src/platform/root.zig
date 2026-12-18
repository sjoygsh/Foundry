//! Foundry `platform` — layer L1. Depends on `core` and nothing else.
//!
//! The only module in Foundry that may reference SDL3 (I7, enforced by the build
//! graph). Nothing above this layer knows what a window library is, and nothing here
//! knows what a renderer is.
//!
//! This module exists because of a risk named in ADR-0002: *"Foundry's platform
//! interface will initially be shaped by what SDL provides. Watch for SDL concepts
//! leaking into the interface's design, not just its implementation."* A wrapper that
//! renames SDL's types and calls it abstraction is worse than using SDL directly,
//! because it pays the indirection cost without buying replaceability.
//!
//! The test applied to every open design choice here: *would this interface still be
//! the right shape if it were implemented by hand-written Cocoa and Win32, with no SDL
//! anywhere?*
//!
//! ## Two objects, on purpose
//!
//! * `Platform` — window, surface, events, input, monotonic clock. Backend-specific,
//!   selected at build time.
//! * `Os` — filesystem, base directories, dynamic libraries, wall clock. The same code
//!   under every backend, so it is not behind the backend seam. See `os.zig`.
//!
//! And one pool beside them: `Workers`, the threads behind `core.Jobs`, which `Os` starts so
//! that its I/O instance never leaves this module. See `workers.zig`.
//!
//! And a second pool beside that one (M27): `Background`, the threads behind `core.Tasks`, for
//! work that outlives a frame. `Os` starts it too. See `background.zig`.
//!
//! And, since M16 Step 2, `Transport`: TCP listeners and connections carrying TLS 1.3 with
//! mandatory mutual authentication. Like `Os`, it does not vary with the window backend, so
//! a headless server has it too. Its sockets and the TLS provider stay in this module
//! (ADR-0045). See `transport.zig`.
//!
//! `app` owns both, initialises `platform` first and tears it down last, and no
//! platform resource requires another subsystem to still be alive in order to be
//! destroyed.
//!
//! Design: `docs/design/platform-interface.md`

const std = @import("std");
const build_options = @import("build_options");

pub const audio = @import("audio.zig");
pub const event = @import("event.zig");
pub const gamepad = @import("gamepad.zig");
pub const input = @import("input.zig");
pub const interface = @import("interface.zig");
pub const key = @import("key.zig");
pub const library = @import("library.zig");
pub const locales = @import("locales.zig");
pub const os = @import("os.zig");
pub const transport = @import("transport.zig");
pub const watch = @import("watch.zig");
pub const window = @import("window.zig");
pub const workers = @import("workers.zig");
pub const background = @import("background.zig");

/// The platform backends Foundry can be built against.
///
/// A backend is an *engine port*, not a registry entry: it is chosen when the build
/// graph is constructed and cannot change at runtime. That is deliberately unlike
/// component types and asset loaders, which I6 requires be runtime-registered so mods
/// can add them. Mods do not add platform backends.
pub const Backend = enum {
    /// Headless. No window, no real input, a synthetic clock.
    null,
    /// SDL3, confined entirely to `backends/sdl3.zig` (ADR-0002, I7).
    sdl3,
};

pub const backend: Backend = std.meta.stringToEnum(Backend, build_options.platform_backend) orelse
    @compileError("unknown platform backend '" ++ build_options.platform_backend ++ "'");

/// The headless backend, reachable by name as well as by selection.
///
/// Exposed for two reasons: `app`'s tests instantiate the engine against it so that the
/// frame loop is tested against a synthetic clock whatever backend the build selected,
/// and a genuinely headless application — a content compiler, a dedicated server — can
/// ask for it directly rather than being given a window it does not want.
pub const null_backend = @import("backends/null.zig");

const selected = switch (backend) {
    .null => null_backend,
    .sdl3 => @import("backends/sdl3.zig"),
};

comptime {
    // The selected backend must satisfy the interface...
    interface.check(selected, @tagName(backend));
    // ...and so must the null backend, always. A second implementation is what makes
    // this an interface rather than a description of one implementation, so an
    // interface change that only suits the windowing backend of the day fails here.
    interface.check(null_backend, "null");
}

/// The selected platform backend. One implementation per binary, no vtable.
pub const Platform = selected.Platform;

/// The selected backend's own file, for the desktop tests that drive its test affordances
/// (`zig build gamepad-test`'s virtual pads). Not for engine code, which sees only `Platform`.
pub const selected_backend = selected;

// The types a caller reaches for, re-exported so `platform.Event` reads better than
// `platform.event.Event` at every call site.
pub const AudioConfig = audio.AudioConfig;
pub const AudioDeviceHandle = audio.AudioDeviceHandle;
pub const AudioInfo = audio.AudioInfo;
pub const OutputId = audio.OutputId;
pub const OutputInfo = audio.OutputInfo;
pub const Event = event.Event;
pub const GamepadAxis = gamepad.GamepadAxis;
pub const GamepadButton = gamepad.GamepadButton;
pub const GamepadHandle = gamepad.GamepadHandle;
pub const GamepadKind = gamepad.GamepadKind;
pub const GamepadState = gamepad.GamepadState;
pub const ButtonLabel = gamepad.ButtonLabel;
pub const max_gamepads = gamepad.max_gamepads;
pub const InputSnapshot = input.InputSnapshot;
pub const Key = key.Key;
pub const LocaleTag = locales.Tag;
pub const Modifiers = key.Modifiers;
pub const MotionMode = input.MotionMode;
pub const MotionUnit = input.MotionUnit;
pub const MouseButton = key.MouseButton;
pub const NativeSurfaceHandle = window.NativeSurfaceHandle;
pub const Os = os.Os;
pub const Size = window.Size;
pub const SurfaceKind = window.SurfaceKind;
pub const Transport = transport.Transport;
pub const WaylandSurface = window.WaylandSurface;
pub const Win32Window = window.Win32Window;
pub const WindowConfig = window.WindowConfig;
pub const WindowHandle = window.WindowHandle;
pub const WindowIcon = window.WindowIcon;
pub const WindowInfo = window.WindowInfo;
pub const Workers = workers.Workers;
pub const Background = background.Background;
pub const XlibWindow = window.XlibWindow;

pub const AudioError = interface.AudioError;
pub const GamepadRumbleError = interface.GamepadRumbleError;
pub const InitError = interface.InitError;
pub const InitOptions = interface.InitOptions;
pub const WindowError = interface.WindowError;
pub const WindowIconError = interface.WindowIconError;
pub const WindowTitleError = interface.WindowTitleError;
pub const PointerCaptureError = interface.PointerCaptureError;
pub const validWindowTitle = interface.validWindowTitle;
pub const ClipboardError = interface.ClipboardError;
pub const max_clipboard_bytes = interface.max_clipboard_bytes;
pub const validClipboardText = interface.validClipboardText;
pub const FileError = os.FileError;
pub const PathError = os.PathError;
pub const LibraryError = os.LibraryError;

test {
    // Every file, listed explicitly. A file imported only for its *types* contributes
    // no tests: Zig collects tests from files reached through a test block, and
    // `os.zig` importing `library.zig` for `Library` does not reach it. Discovered by
    // breaking the Windows loader on purpose and watching the suite stay green.
    _ = audio;
    _ = event;
    _ = gamepad;
    _ = input;
    _ = interface;
    _ = key;
    _ = library;
    _ = locales;
    _ = os;
    _ = transport;
    _ = watch;
    _ = window;
    _ = workers;
    _ = background;
    // Always tested, whichever backend is selected — it is the reference
    // implementation of the interface and the one CI can always run.
    _ = null_backend;
}
