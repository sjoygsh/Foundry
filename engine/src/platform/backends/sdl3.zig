//! The SDL3 platform backend.
//!
//! **This is the only file in Foundry that may name an SDL type** (ADR-0002, I7). The
//! build graph enforces it: no other module is linked against SDL, so no other module
//! can reference it even by accident.
//!
//! Its job is translation, not abstraction. Foundry's interface was designed against
//! the question *"would this still be the right shape if it were hand-written Cocoa and
//! Win32?"*, and this file's role is to answer it in SDL's terms — mapping SDL's
//! scancodes to Foundry's keys, SDL's several resize events to Foundry's one, SDL's
//! button numbering to Foundry's. Where SDL offers something Foundry does not model,
//! it is dropped here rather than passed upward to be ignored.
//!
//! Everything reachable through this file is deliberate. SDL's renderer, its GPU
//! abstraction, `SDL_image`, `SDL_ttf` and `SDL_mixer` are all excluded: the renderer is
//! Foundry's own (ADR-0003) and assets are Foundry's (ADR-0006).
//!
//! Design: `docs/design/platform-interface.md`

const std = @import("std");
const builtin = @import("builtin");
const core = @import("core");

const audio = @import("../audio.zig");
const event = @import("../event.zig");
const gamepad = @import("../gamepad.zig");
const input = @import("../input.zig");
const interface = @import("../interface.zig");
const key = @import("../key.zig");
const locales = @import("../locales.zig");
const win = @import("../window.zig");

const Allocator = std.mem.Allocator;
const log = core.log.scoped(.platform);

const c = @cImport({
    // An optimized Windows build defines _FORTIFY_SOURCE, and MinGW's string headers then
    // declare checked inline wrappers that Zig 0.16.0 translates into Zig it rejects (an
    // unused local constant). This import only declares; SDL's own C keeps its flags.
    @cUndef("_FORTIFY_SOURCE");
    @cInclude("SDL3/SDL.h");
});

/// The last error SDL recorded, for logging. Never surfaced to callers as a string:
/// Foundry's error sets are narrow on purpose, and an SDL message in an engine
/// signature would be exactly the leak this layer exists to prevent.
fn sdlError() []const u8 {
    return std.mem.span(c.SDL_GetError());
}

const WindowState = struct {
    ptr: *c.SDL_Window,
    id: c.SDL_WindowID,
    surface_kind: win.SurfaceKind,
    /// Owned by us, and destroyed *before* the window, as SDL requires.
    metal_view: c.SDL_MetalView = null,
    /// The OS handles behind a native window kind, copied out of SDL's window properties
    /// when the window opened. A separate allocation because pool slots move as the pool
    /// grows, and a `NativeSurfaceHandle` points here until the window closes.
    native: ?*NativeWindow = null,
    /// Whether this window holds the pointer in SDL's relative mode.
    pointer_captured: bool = false,

    /// What was last reported upward, so that SDL's several overlapping resize events
    /// collapse into one Foundry event only when something actually changed.
    reported_logical: win.Size = .{},
    reported_pixel: win.Size = .{},

    fn logicalSize(self: WindowState) win.Size {
        var w: c_int = 0;
        var h: c_int = 0;
        _ = c.SDL_GetWindowSize(self.ptr, &w, &h);
        return .{ .width = @intCast(@max(0, w)), .height = @intCast(@max(0, h)) };
    }

    fn pixelSize(self: WindowState) win.Size {
        var w: c_int = 0;
        var h: c_int = 0;
        _ = c.SDL_GetWindowSizeInPixels(self.ptr, &w, &h);
        return .{ .width = @intCast(@max(0, w)), .height = @intCast(@max(0, h)) };
    }

    fn info(self: WindowState) win.WindowInfo {
        const logical = self.logicalSize();
        const pixels = self.pixelSize();
        const flags = c.SDL_GetWindowFlags(self.ptr);
        return .{
            .logical_size = logical,
            .pixel_size = pixels,
            .scale = scaleOf(logical, pixels),
            .focused = (flags & c.SDL_WINDOW_INPUT_FOCUS) != 0,
            .minimized = (flags & c.SDL_WINDOW_MINIMIZED) != 0,
        };
    }
};

/// Derived from the two sizes rather than from `SDL_GetWindowPixelDensity`, so that the
/// reported scale is always exactly the ratio a caller would compute itself. A window
/// with a zero dimension (minimized on some systems) reports 1 instead of dividing by it.
fn scaleOf(logical: win.Size, pixels: win.Size) f32 {
    if (logical.width == 0) return 1.0;
    return @as(f32, @floatFromInt(pixels.width)) / @as(f32, @floatFromInt(logical.width));
}

/// One open output device: SDL's stream, the logical device it is bound to, and what the
/// device thread reads.
///
/// **A Foundry device is the stream, not the SDL device under it** (`input.md` §5). The stream
/// is created on its own and bound to a logical device opened on the default or on one
/// output, so a move opens another logical device, rebinds the stream to it and closes the
/// old one. `SDL_OpenAudioDeviceStream`, which M5 used, makes a "simplified" stream SDL refuses
/// to rebind, which is why it is gone.
const AudioState = struct {
    stream: *c.SDL_AudioStream,
    /// The logical device the stream is bound to now.
    logical: c.SDL_AudioDeviceID,
    /// What the device thread reads. Its own allocation, so a second device growing
    /// `audio_devices` never moves memory a callback holds a pointer to.
    feed: *Feed,
    info: audio.AudioInfo,
    /// The output asked for; null follows the system default.
    chosen: ?audio.OutputId,
    /// Carried across a move, since pausing is per logical device in SDL.
    paused: bool = false,
};

/// The device thread's whole view of a device: the callback and the scratch buffer it fills.
/// Allocated once, at open, on the game thread, because the only thread that touches it
/// afterwards is the device's, and that one may not allocate.
const Feed = struct {
    config: audio.AudioConfig,
    scratch: []f32,
};

/// How many `Platform`s are alive. SDL is initialised and quit on the main thread only, so
/// this needs no atomics.
var live_platforms: u32 = 0;

pub const Platform = struct {
    gpa: Allocator,
    windows: core.HandlePool(win.Window, WindowState) = .empty,
    audio_devices: core.HandlePool(audio.AudioDevice, AudioState) = .empty,

    ready: std.ArrayList(event.Event) = .empty,
    cursor: usize = 0,
    accumulator: input.Accumulator = .init,

    /// How captured motion is measured, as last applied to SDL's hints.
    motion_mode: input.MotionMode = .raw,
    /// Whether the running window system delivers the device's counts in relative mode
    /// (`rawMotionOfDriver`). Fixed at `init`, because SDL picks its video driver once.
    raw_motion_available: bool = false,

    /// Whether this platform holds a reference to SDL's gamepad subsystem
    /// (`InitOptions.gamepads`, and SDL agreeing to start it).
    gamepads_on: bool = false,
    /// Which SDL joystick sits in which slot, by the rule every backend shares. Pads are known
    /// here by SDL's instance IDs, which never leave this file.
    slots: gamepad.Slots = .empty,
    /// The open gamepad in each slot. A waiting pad is not opened until it is seated.
    pads: [gamepad.max_gamepads]?*c.SDL_Gamepad = @splat(null),
    /// Joysticks SDL found but cannot map as a gamepad: ignored, and counted, until M146.
    unmapped_joysticks: u32 = 0,

    /// Whether this platform holds a reference to SDL's audio subsystem. Taken by the first
    /// `openAudio` or `audioOutputs` and held until `deinit`, so a game that never plays a sound
    /// or lists an output costs no audio thread, and one that does keeps hearing about outputs
    /// between devices.
    audio_on: bool = false,
    /// An output was added or removed this frame; one `audio_outputs_changed` goes out at the
    /// pump's end, however many SDL reported.
    outputs_dirty: bool = false,
    /// The system default's name as last seen, since SDL reports no event when the default
    /// moves: the pump compares it each frame (`input.md` §5, Step 3's Resolution).
    default_name: [audio.max_output_name]u8 = undefined,
    default_name_len: usize = 0,

    pub fn init(gpa: Allocator, options: interface.InitOptions) interface.InitError!*Platform {
        // Video implies events. Audio is not requested here: `openAudio` initialises it on
        // first use, so a game that plays no sound costs no device and no thread.
        if (!c.SDL_Init(c.SDL_INIT_VIDEO)) {
            log.err("SDL_Init failed: {s}", .{sdlError()});
            return error.PlatformInitFailed;
        }
        live_platforms += 1;
        errdefer releaseSdl(false);

        // Gamepads, unless the host turned them off. SDL's built-in mapping database, and no
        // external file (`input.md` §4.3). A machine where SDL cannot start them still has a
        // keyboard: it is said, and the platform carries on with no pads.
        const gamepads_on = options.gamepads and c.SDL_InitSubSystem(c.SDL_INIT_GAMEPAD);
        if (options.gamepads and !gamepads_on) log.warn("SDL could not start gamepads: {s}", .{sdlError()});
        errdefer if (gamepads_on) c.SDL_QuitSubSystem(c.SDL_INIT_GAMEPAD);

        const self = try gpa.create(Platform);
        self.* = .{
            .gpa = gpa,
            .raw_motion_available = rawMotionOfDriver(currentVideoDriver()),
            .gamepads_on = gamepads_on,
        };
        // `raw` is the default on every backend, applied rather than assumed: an environment
        // variable could otherwise have set SDL's hints for this process before it started.
        if (!applyMotionHints(.raw)) log.warn("could not set the captured-motion hints: {s}", .{sdlError()});
        self.syncMotionUnit();

        log.info("platform backend: SDL3 {d}.{d}.{d}, video driver '{s}'", .{
            c.SDL_VERSIONNUM_MAJOR(c.SDL_GetVersion()),
            c.SDL_VERSIONNUM_MINOR(c.SDL_GetVersion()),
            c.SDL_VERSIONNUM_MICRO(c.SDL_GetVersion()),
            c.SDL_GetCurrentVideoDriver(),
        });
        return self;
    }

    pub fn deinit(self: *Platform) void {
        const gpa = self.gpa;

        // Windows first, then SDL: no platform resource may require another subsystem
        // to still be alive in order to be destroyed, and that applies within this one.
        // Audio first: a stream still bound to a device is a thread still calling into
        // memory this function is about to free.
        var devices = self.audio_devices.iterator();
        while (devices.next()) |entry| destroyAudio(gpa, entry.value);
        self.audio_devices.deinit(gpa);

        var it = self.windows.iterator();
        while (it.next()) |entry| destroyWindow(gpa, entry.value);
        self.windows.deinit(gpa);

        for (&self.pads) |*pad| if (pad.*) |open| {
            c.SDL_CloseGamepad(open);
            pad.* = null;
        };

        self.ready.deinit(gpa);
        if (self.audio_on) c.SDL_QuitSubSystem(c.SDL_INIT_AUDIO);
        releaseSdl(self.gamepads_on);
        gpa.destroy(self);
    }

    /// SDL is one per process, and each `Platform` holds a reference to its video. SDL counts
    /// `SDL_Init` but `SDL_Quit` ignores the count, so a platform releases only its own
    /// reference and the last one closes SDL. Quitting outright while another platform lived
    /// closed the Wayland connection under its windows, and its swapchain's destruction then
    /// crashed in the compositor's client library (M18).
    fn releaseSdl(gamepads_on: bool) void {
        if (gamepads_on) c.SDL_QuitSubSystem(c.SDL_INIT_GAMEPAD);
        c.SDL_QuitSubSystem(c.SDL_INIT_VIDEO);
        live_platforms -= 1;
        if (live_platforms == 0) c.SDL_Quit();
    }

    fn destroyWindow(gpa: Allocator, state: *WindowState) void {
        // SDL requires the Metal view to go before the window it belongs to.
        if (state.metal_view != null) c.SDL_Metal_DestroyView(state.metal_view);
        c.SDL_DestroyWindow(state.ptr);
        // Copies of handles that died with the window; nothing reads them after this.
        if (state.native) |native| gpa.destroy(native);
    }

    pub fn openWindow(self: *Platform, config: win.WindowConfig) interface.WindowError!win.WindowHandle {
        var flags: c.SDL_WindowFlags = 0;
        if (config.resizable) flags |= c.SDL_WINDOW_RESIZABLE;
        if (config.high_dpi) flags |= c.SDL_WINDOW_HIGH_PIXEL_DENSITY;

        var native_kind: win.SurfaceKind = .none;
        switch (config.surface) {
            .none => {},
            .metal_layer => {
                // A Metal window is not a window that later grows a CAMetalLayer, which
                // is why the surface kind is part of the window's configuration.
                if (!metal_supported) return error.SurfaceUnavailable;
                flags |= c.SDL_WINDOW_METAL;
            },
            // Decided before a window exists: once SDL is initialised it knows which window
            // system it runs on, and a request that system cannot answer is a configuration
            // mistake to report, not a window to create and then throw away. No graphics
            // flag is added — `SDL_WINDOW_VULKAN` would have SDL load the Vulkan loader
            // itself, and that belongs to `rhi` (ADR-0038).
            .native_window, .win32_hwnd, .xlib_window, .wayland_surface => {
                native_kind = try nativeKindFor(config.surface, currentVideoDriver());
            },
        }

        // SDL wants a NUL-terminated title; Foundry's strings are not.
        const title = self.gpa.dupeZ(u8, config.title) catch return error.OutOfMemory;
        defer self.gpa.free(title);

        const ptr = c.SDL_CreateWindow(
            title.ptr,
            @intCast(config.logical_width),
            @intCast(config.logical_height),
            flags,
        ) orelse {
            log.err("SDL_CreateWindow failed: {s}", .{sdlError()});
            return error.WindowCreationFailed;
        };
        errdefer c.SDL_DestroyWindow(ptr);

        var state: WindowState = .{
            .ptr = ptr,
            .id = c.SDL_GetWindowID(ptr),
            .surface_kind = config.surface,
        };

        if (config.surface == .metal_layer) {
            state.metal_view = c.SDL_Metal_CreateView(ptr) orelse {
                log.err("SDL_Metal_CreateView failed: {s}", .{sdlError()});
                return error.SurfaceUnavailable;
            };
        }
        errdefer if (state.metal_view != null) c.SDL_Metal_DestroyView(state.metal_view);

        if (native_kind != .none) {
            const native = try self.gpa.create(NativeWindow);
            errdefer self.gpa.destroy(native);
            native.* = try nativeWindowFrom(native_kind, nativeProperties(ptr));
            state.native = native;
            state.surface_kind = native_kind;
        }
        errdefer if (state.native) |native| self.gpa.destroy(native);

        state.reported_logical = state.logicalSize();
        state.reported_pixel = state.pixelSize();

        // Text input is enabled for the window's lifetime. SDL3 requires it explicitly,
        // and without it `text_input` events never arrive at all. Per-window IME control
        // — enabling it only while a text field has focus — is a UI concern that arrives
        // with the UI system (M6); until then, always-on is the behaviour that makes the
        // event variant real rather than dead.
        _ = c.SDL_StartTextInput(ptr);

        return self.windows.add(self.gpa, state);
    }

    pub fn closeWindow(self: *Platform, handle: win.WindowHandle) void {
        const state = self.windows.get(handle) orelse return;
        destroyWindow(self.gpa, state);
        _ = self.windows.remove(handle);
        self.syncPointerCapture();
    }

    pub fn windowInfo(self: *Platform, handle: win.WindowHandle) ?win.WindowInfo {
        const state = self.windows.getConst(handle) orelse return null;
        return state.info();
    }

    /// Asks the window manager for a new **logical** size.
    ///
    /// SDL applies this asynchronously on some platforms and synchronously on others, so
    /// the size is deliberately *not* read back here. The window manager's
    /// `SDL_EVENT_WINDOW_RESIZED` is what `pumpEvents` turns into Foundry's
    /// `window_resized`, and that is the one path a resize takes whether it came from
    /// here or from a user dragging an edge. A caller that trusted a read-back instead
    /// would work on this machine and desynchronise on the next one.
    pub fn setWindowSize(self: *Platform, handle: win.WindowHandle, logical: win.Size) interface.WindowError!void {
        if (logical.isEmpty()) return error.InvalidWindowSize;
        const state = self.windows.getConst(handle) orelse return error.InvalidWindow;
        if (!c.SDL_SetWindowSize(state.ptr, @intCast(logical.width), @intCast(logical.height))) {
            // The window manager declining is not a programmer error — a tiling
            // compositor may simply refuse — so it is reported and the caller carries on.
            log.warn("SDL_SetWindowSize({d}x{d}) failed: {s}", .{ logical.width, logical.height, sdlError() });
            return error.WindowResizeRefused;
        }
    }

    pub fn setWindowTitle(self: *Platform, handle: win.WindowHandle, title: []const u8) interface.WindowTitleError!void {
        const state = self.windows.getConst(handle) orelse return error.InvalidWindow;
        if (!interface.validWindowTitle(title)) return error.InvalidWindowTitle;
        // SDL wants a NUL-terminated copy, and keeps its own.
        const z = self.gpa.dupeZ(u8, title) catch return error.OutOfMemory;
        defer self.gpa.free(z);
        // A window manager that ignores a title is not an error worth stopping for.
        if (!c.SDL_SetWindowTitle(state.ptr, z.ptr)) log.warn("SDL_SetWindowTitle failed: {s}", .{sdlError()});
    }

    /// SDL's relative mouse mode: the cursor hidden, the pointer held in the window, and
    /// `xrel`/`yrel` no longer stopped by an edge.
    pub fn setPointerCapture(self: *Platform, handle: win.WindowHandle, captured: bool) interface.PointerCaptureError!void {
        const state = self.windows.get(handle) orelse return error.InvalidWindow;
        if (state.pointer_captured == captured) return;
        if (!c.SDL_SetWindowRelativeMouseMode(state.ptr, captured)) {
            log.warn("SDL_SetWindowRelativeMouseMode({}) failed: {s}", .{ captured, sdlError() });
            return error.Unsupported;
        }
        state.pointer_captured = captured;
        self.syncPointerCapture();
    }

    /// The accumulator's flag is whether *any* window holds the pointer, recomputed rather
    /// than toggled so that closing a window or its losing focus cannot leave it stale.
    fn syncPointerCapture(self: *Platform) void {
        var any = false;
        var it = self.windows.iterator();
        while (it.next()) |entry| any = any or entry.value.pointer_captured;
        self.accumulator.captured = any;
    }

    /// Losing keyboard focus ends a capture, and it is not taken back when focus returns.
    /// SDL would re-enter relative mode by itself on the next focus; a player who alt-tabbed
    /// back into a paused game does not want the cursor gone, so the mode is cleared here and
    /// the game asks again when it wants it (`playable3d.md` §4.2).
    fn releasePointerOnFocusLoss(self: *Platform, id: c.SDL_WindowID) void {
        const state = self.windows.get(self.handleForId(id)) orelse return;
        if (!state.pointer_captured) return;
        if (!c.SDL_SetWindowRelativeMouseMode(state.ptr, false)) {
            log.warn("SDL_SetWindowRelativeMouseMode(false) on focus loss failed: {s}", .{sdlError()});
        }
        state.pointer_captured = false;
        self.syncPointerCapture();
    }

    /// SDL's `MOUSE_RELATIVE_SYSTEM_SCALE` hint: `0` passes the window system's relative deltas
    /// on unscaled, `1` runs them through SDL's model of the OS's ballistics. What each window
    /// system's unscaled deltas are is `rawMotionOfDriver`'s.
    ///
    /// Motion SDL has queued but this platform has not pumped was measured in the old mode, so
    /// it is flushed, as SDL itself flushes motion when relative mode changes.
    pub fn setCapturedMotion(self: *Platform, mode: input.MotionMode) void {
        if (mode == self.motion_mode) return;
        if (!applyMotionHints(mode)) {
            // The old mode is still SDL's, so the unit reported stays true.
            log.warn("could not set the captured-motion hints: {s}", .{sdlError()});
            return;
        }
        c.SDL_FlushEvent(c.SDL_EVENT_MOUSE_MOTION);
        self.motion_mode = mode;
        self.syncMotionUnit();
    }

    fn syncMotionUnit(self: *Platform) void {
        self.accumulator.captured_unit = input.capturedUnit(self.motion_mode, self.raw_motion_available);
    }

    /// SDL's clipboard text, copied into `buf` and freed; nothing when there is none, when it
    /// is not UTF-8, or when it does not fit.
    pub fn getClipboard(self: *Platform, buf: []u8) []const u8 {
        _ = self;
        if (!c.SDL_HasClipboardText()) return buf[0..0];
        const raw = c.SDL_GetClipboardText() orelse return buf[0..0];
        defer c.SDL_free(raw);
        const text = std.mem.span(@as([*:0]const u8, @ptrCast(raw)));
        if (text.len > buf.len or !std.unicode.utf8ValidateSlice(text)) return buf[0..0];
        @memcpy(buf[0..text.len], text);
        return buf[0..text.len];
    }

    /// Validated as every backend validates, then given to SDL as a NUL-terminated copy it keeps.
    pub fn setClipboard(self: *Platform, text: []const u8) interface.ClipboardError!void {
        if (!interface.validClipboardText(text)) return error.InvalidClipboardText;
        const z = self.gpa.dupeZ(u8, text) catch return error.OutOfMemory;
        defer self.gpa.free(z);
        if (!c.SDL_SetClipboardText(z.ptr)) {
            log.warn("SDL_SetClipboardText failed: {s}", .{sdlError()});
            return error.Unavailable;
        }
    }

    /// SDL's list of the user's languages, best first (`SDL_GetPreferredLocales`): on macOS the
    /// system's language list, on Windows the user's display languages, on Linux `LANGUAGE`
    /// and `LANG`. An entry `Tag` refuses is skipped; a failure is an empty list, which leaves
    /// every domain's base.
    pub fn preferredLocales(self: *Platform, out: []locales.Tag) usize {
        _ = self;
        var count: c_int = 0;
        const list = c.SDL_GetPreferredLocales(&count) orelse return 0;
        defer c.SDL_free(@ptrCast(list));
        var n: usize = 0;
        for (list[0..@intCast(@max(count, 0))]) |maybe| {
            if (n == out.len) break;
            const entry = maybe orelse continue;
            const language: []const u8 = if (entry.*.language) |l| std.mem.span(l) else continue;
            const region: []const u8 = if (entry.*.country) |r| std.mem.span(r) else "";
            out[n] = locales.Tag.fromParts(language, region) orelse continue;
            n += 1;
        }
        return n;
    }

    /// The layout's own character for a physical key: the keycode the current layout puts on
    /// its scancode, with no modifiers held, then SDL's name for that keycode (an engraving such
    /// as `A` or `É`, or a word such as `Left Shift`). A key the layout gives no name falls
    /// back to its physical name, so a prompt is never blank for a key that can be bound.
    pub fn keyLabel(self: *Platform, k: key.Key, buf: *[key.label_capacity]u8) []const u8 {
        _ = self;
        if (k == .unknown) return buf[0..0];
        const keycode = c.SDL_GetKeyFromScancode(scancode_of_key[@intFromEnum(k)], c.SDL_KMOD_NONE, false);
        if (keycode != c.SDLK_UNKNOWN) {
            // SDL's string, valid until its next call; copied into the caller's buffer here.
            const name = c.SDL_GetKeyName(keycode);
            if (name != null) {
                const label = key.boundedLabel(std.mem.span(name), buf);
                if (label.len != 0) return label;
            }
        }
        return key.boundedLabel(k.name(), buf);
    }

    /// `SDL_RumbleGamepad`, with Foundry's strengths as 16-bit motor levels. SDL stops the motors
    /// itself when the duration ends.
    pub fn setGamepadRumble(self: *Platform, pad: gamepad.GamepadHandle, low: f32, high: f32, duration_ms: u32) interface.GamepadRumbleError!void {
        _ = self.slots.deviceOf(pad) orelse return error.InvalidGamepad;
        if (!gamepad.rumbleValid(low, high, duration_ms)) return error.InvalidRumble;
        const open = self.pads[pad.index] orelse return error.InvalidGamepad;
        if (!c.SDL_RumbleGamepad(open, gamepad.rumbleLevel(low), gamepad.rumbleLevel(high), duration_ms)) {
            // A pad without motors, or a driver that declined: said at debug only, since a game
            // that rumbles on every hit would otherwise fill the log.
            log.debug("SDL_RumbleGamepad failed: {s}", .{sdlError()});
            return error.Unsupported;
        }
    }

    /// A pad SDL announced. Seated by `gamepad.Slots`, opened, and announced upward with what it
    /// is; one arriving with every slot taken waits, unopened.
    fn gamepadAdded(self: *Platform, id: c.SDL_JoystickID) void {
        switch (self.slots.connect(id)) {
            .seated => |pad| self.seatGamepad(id, pad),
            .waiting => log.info("a gamepad connected with every slot taken; it waits for one to free", .{}),
            .overflowed => log.warn("a gamepad connected with every slot and the queue full; it is ignored", .{}),
            .already => {},
        }
    }

    fn gamepadRemoved(self: *Platform, id: c.SDL_JoystickID) void {
        const left = self.slots.disconnect(id);
        if (left.removed) |pad| {
            if (self.pads[pad.index]) |open| c.SDL_CloseGamepad(open);
            self.pads[pad.index] = null;
            self.emit(.{ .gamepad_removed = .{ .pad = pad } });
        }
        if (left.promoted) |next| self.seatGamepad(next.device, next.pad);
    }

    /// Opens the pad SDL calls `id` into the slot `pad` names. A pad SDL then refuses to open is
    /// unseated again, and the next waiting pad, if any, is offered the slot in its place.
    fn seatGamepad(self: *Platform, first_id: c.SDL_JoystickID, first_pad: gamepad.GamepadHandle) void {
        var id = first_id;
        var pad = first_pad;
        while (true) {
            if (c.SDL_OpenGamepad(id)) |open| {
                self.pads[pad.index] = open;
                self.emit(.{ .gamepad_added = .{
                    .pad = pad,
                    .kind = kindFromSdl(c.SDL_GetGamepadType(open)),
                    .face = .{
                        labelFromSdl(c.SDL_GetGamepadButtonLabel(open, c.SDL_GAMEPAD_BUTTON_SOUTH)),
                        labelFromSdl(c.SDL_GetGamepadButtonLabel(open, c.SDL_GAMEPAD_BUTTON_EAST)),
                        labelFromSdl(c.SDL_GetGamepadButtonLabel(open, c.SDL_GAMEPAD_BUTTON_WEST)),
                        labelFromSdl(c.SDL_GetGamepadButtonLabel(open, c.SDL_GAMEPAD_BUTTON_NORTH)),
                    },
                } });
                return;
            }
            log.warn("SDL_OpenGamepad failed: {s}", .{sdlError()});
            const next = self.slots.disconnect(id).promoted orelse return;
            id = next.device;
            pad = next.pad;
        }
    }

    pub fn setWindowIcon(self: *Platform, handle: win.WindowHandle, icon: win.WindowIcon) interface.WindowIconError!void {
        try icon.validate();
        const state = self.windows.getConst(handle) orelse return error.InvalidWindow;
        // A surface over the caller's bytes, not a copy of them. `SDL_SetWindowIcon` converts it
        // into a surface SDL owns before returning, so the borrow ends with this call. SDL never
        // writes through the pointer. `RGBA32` names the byte order on either endianness.
        const surface = c.SDL_CreateSurfaceFrom(
            @intCast(icon.width),
            @intCast(icon.height),
            c.SDL_PIXELFORMAT_RGBA32,
            @constCast(icon.pixels.ptr),
            @intCast(icon.stride),
        ) orelse {
            log.warn("SDL_CreateSurfaceFrom for a {d}x{d} icon failed: {s}", .{ icon.width, icon.height, sdlError() });
            return error.WindowIconRefused;
        };
        defer c.SDL_DestroySurface(surface);
        if (!c.SDL_SetWindowIcon(state.ptr, surface)) {
            // Not a programmer error: a window system may simply have no way to take one.
            log.warn("SDL_SetWindowIcon failed: {s}", .{sdlError()});
            return error.WindowIconRefused;
        }
    }

    pub fn nativeSurface(self: *Platform, handle: win.WindowHandle) ?win.NativeSurfaceHandle {
        const state = self.windows.getConst(handle) orelse return null;
        return switch (state.surface_kind) {
            .metal_layer => .{
                .kind = .metal_layer,
                // The CAMetalLayer. `rhi` interprets this; `platform` never does, and
                // has no idea what Metal is (ADR-0002, ADR-0012).
                .ptr = c.SDL_Metal_GetLayer(state.metal_view),
            },
            // Payloads this backend owns, at addresses that outlive any pool growth. The
            // handle points at them; `rhi` copies the values it needs (`vulkan.md` §4).
            .win32_hwnd => .{ .kind = .win32_hwnd, .ptr = &state.native.?.win32 },
            .xlib_window => .{ .kind = .xlib_window, .ptr = &state.native.?.xlib },
            .wayland_surface => .{ .kind = .wayland_surface, .ptr = &state.native.?.wayland },
            .none, .native_window => .none,
        };
    }

    /// Looks up the Foundry handle for an SDL window id.
    ///
    /// A linear scan: there is one window, and the editor (M6+) might make it a few.
    /// An index would be more code than the scan costs.
    fn handleForId(self: *Platform, id: c.SDL_WindowID) win.WindowHandle {
        var it = self.windows.iterator();
        while (it.next()) |entry| {
            if (entry.value.id == id) return entry.id;
        }
        return .none;
    }

    pub fn pumpEvents(self: *Platform) void {
        self.ready.clearRetainingCapacity();
        self.cursor = 0;

        var raw: c.SDL_Event = undefined;
        while (c.SDL_PollEvent(&raw)) {
            self.translate(raw);
        }

        // SDL says when an output comes or goes, but not when the default moves, so the
        // default's name is compared each frame. Either way, one event: a consumer lists again.
        if (self.audio_on) {
            if (self.defaultMoved()) self.outputs_dirty = true;
            if (self.outputs_dirty) self.emit(.audio_outputs_changed);
        }
        self.outputs_dirty = false;
    }

    fn emit(self: *Platform, ev: event.Event) void {
        self.accumulator.apply(ev);
        self.ready.append(self.gpa, ev) catch {
            // Dropping input silently would be worse than saying so: a lost key-up
            // leaves the game holding a key forever, which is exactly the class of bug
            // the accumulator's focus handling exists to prevent.
            log.err("dropped a platform event: out of memory", .{});
        };
    }

    fn translate(self: *Platform, raw: c.SDL_Event) void {
        switch (raw.type) {
            c.SDL_EVENT_QUIT => self.emit(.quit_requested),

            c.SDL_EVENT_WINDOW_CLOSE_REQUESTED => self.emit(.{
                .window_closed = .{ .window = self.handleForId(raw.window.windowID) },
            }),
            c.SDL_EVENT_WINDOW_FOCUS_GAINED => self.emit(.{
                .window_focus_gained = .{ .window = self.handleForId(raw.window.windowID) },
            }),
            c.SDL_EVENT_WINDOW_FOCUS_LOST => {
                self.releasePointerOnFocusLoss(raw.window.windowID);
                self.emit(.{
                    .window_focus_lost = .{ .window = self.handleForId(raw.window.windowID) },
                });
            },

            // SDL reports a logical resize, a pixel-size change and a display-scale
            // change separately, and a single drag between monitors can produce all
            // three. Foundry has one event carrying both sizes, because every consumer
            // reacts identically — so these collapse, and only when something moved.
            c.SDL_EVENT_WINDOW_RESIZED,
            c.SDL_EVENT_WINDOW_PIXEL_SIZE_CHANGED,
            c.SDL_EVENT_WINDOW_DISPLAY_SCALE_CHANGED,
            => self.emitResizeIfChanged(raw.window.windowID),

            c.SDL_EVENT_KEY_DOWN, c.SDL_EVENT_KEY_UP => {
                const k = keyFromScancode(raw.key.scancode);
                const payload: event.KeyEvent = .{
                    .key = k,
                    .modifiers = modifiersFromSdl(raw.key.mod),
                    .repeat = raw.key.repeat,
                };
                self.emit(if (raw.key.down)
                    .{ .key_down = payload }
                else
                    .{ .key_up = payload });
            },

            c.SDL_EVENT_TEXT_INPUT => {
                // SDL owns this string and it expires; Foundry's event carries its own
                // copy. Invalid UTF-8 is dropped rather than propagated — text from an
                // input method is external input, validated, not asserted.
                const text = std.mem.span(raw.text.text);
                if (event.TextInput.fromSlice(text)) |payload| {
                    self.emit(.{ .text_input = payload });
                } else {
                    log.warn("dropped text input that was not valid UTF-8", .{});
                }
            },

            c.SDL_EVENT_MOUSE_MOTION => {
                const density = self.pixelDensity(raw.motion.windowID);
                self.emit(.{ .mouse_moved = .{
                    .position = .init(raw.motion.x, raw.motion.y),
                    .position_pixels = .init(raw.motion.x * density, raw.motion.y * density),
                    .delta = .init(raw.motion.xrel, raw.motion.yrel),
                } });
            },

            c.SDL_EVENT_MOUSE_BUTTON_DOWN, c.SDL_EVENT_MOUSE_BUTTON_UP => {
                const button = mouseButtonFromSdl(raw.button.button) orelse return;
                const payload: event.MouseButtonEvent = .{
                    .button = button,
                    .modifiers = modifiersFromSdl(c.SDL_GetModState()),
                    .position = .init(raw.button.x, raw.button.y),
                    .clicks = if (raw.button.down) raw.button.clicks else 0,
                };
                self.emit(if (raw.button.down)
                    .{ .mouse_button_down = payload }
                else
                    .{ .mouse_button_up = payload });
            },

            c.SDL_EVENT_MOUSE_WHEEL => {
                // SDL may report the axes inverted depending on OS settings, and says so
                // rather than normalising. Foundry's contract is fixed — positive y
                // scrolls away from the user — so it is normalised here.
                const sign: f32 = if (raw.wheel.direction == c.SDL_MOUSEWHEEL_FLIPPED) -1 else 1;
                self.emit(.{ .mouse_wheel = .{
                    .delta = .init(raw.wheel.x * sign, raw.wheel.y * sign),
                } });
            },

            c.SDL_EVENT_LOCALE_CHANGED => self.emit(.locales_changed),

            c.SDL_EVENT_GAMEPAD_ADDED => self.gamepadAdded(raw.gdevice.which),
            c.SDL_EVENT_GAMEPAD_REMOVED => self.gamepadRemoved(raw.gdevice.which),

            c.SDL_EVENT_GAMEPAD_BUTTON_DOWN, c.SDL_EVENT_GAMEPAD_BUTTON_UP => {
                const pad = self.slots.handleOf(raw.gbutton.which) orelse return;
                // SDL's `MISC2` to `MISC6` have no Foundry name yet (M146), and are dropped.
                const button = buttonFromSdl(raw.gbutton.button) orelse return;
                const payload: event.GamepadButtonEvent = .{ .pad = pad, .button = button };
                self.emit(if (raw.gbutton.down)
                    .{ .gamepad_button_down = payload }
                else
                    .{ .gamepad_button_up = payload });
            },

            c.SDL_EVENT_GAMEPAD_AXIS_MOTION => {
                const pad = self.slots.handleOf(raw.gaxis.which) orelse return;
                const axis = axisFromSdl(raw.gaxis.axis) orelse return;
                self.emit(.{ .gamepad_axis = .{
                    .pad = pad,
                    .axis = axis,
                    .value = gamepad.normalizeAxis(axis, raw.gaxis.value),
                } });
            },

            // Outputs only; recording devices are M132's. A removal naming one of our logical
            // devices is a chosen output lost: SDL sends one for each logical device opened on
            // an output that went, and none for one following the default, which it migrates.
            c.SDL_EVENT_AUDIO_DEVICE_ADDED => if (!raw.adevice.recording) {
                self.outputs_dirty = true;
            },
            c.SDL_EVENT_AUDIO_DEVICE_REMOVED => if (!raw.adevice.recording) {
                if (c.SDL_IsAudioDevicePhysical(raw.adevice.which)) {
                    self.outputs_dirty = true;
                } else self.outputLost(raw.adevice.which);
            },

            // A joystick SDL cannot map as a gamepad, such as a wheel or a flight stick. A gamepad
            // arrives as both this and `GAMEPAD_ADDED`, and is counted here only when it is not one.
            c.SDL_EVENT_JOYSTICK_ADDED => if (!c.SDL_IsGamepad(raw.jdevice.which)) {
                self.unmapped_joysticks += 1;
                log.info("ignored a joystick SDL cannot map as a gamepad ({d} so far)", .{self.unmapped_joysticks});
            },

            // Everything else SDL reports, Foundry has no use for yet: raw joystick events, a
            // gamepad's remapping, touchpads and sensors (M146), an output's format changing
            // (SDL converts, and `AudioInfo` is the source's), recording devices (M132), touch
            // (M139), pen, camera devices, clipboard, drop, render targets reset. Dropped here
            // rather than passed upward to be ignored.
            else => {},
        }
    }

    fn emitResizeIfChanged(self: *Platform, id: c.SDL_WindowID) void {
        const handle = self.handleForId(id);
        const state = self.windows.get(handle) orelse return;

        const logical = state.logicalSize();
        const pixels = state.pixelSize();
        if (logical.eql(state.reported_logical) and pixels.eql(state.reported_pixel)) return;

        state.reported_logical = logical;
        state.reported_pixel = pixels;
        self.emit(.{ .window_resized = .{
            .window = handle,
            .logical_size = logical,
            .pixel_size = pixels,
            .scale = scaleOf(logical, pixels),
        } });
    }

    fn pixelDensity(self: *Platform, id: c.SDL_WindowID) f32 {
        const state = self.windows.getConst(self.handleForId(id)) orelse return 1.0;
        return scaleOf(state.logicalSize(), state.pixelSize());
    }

    pub fn nextEvent(self: *Platform) ?event.Event {
        if (self.cursor >= self.ready.items.len) return null;
        defer self.cursor += 1;
        return self.ready.items[self.cursor];
    }

    pub fn captureInput(self: *Platform) input.InputSnapshot {
        return self.accumulator.capture();
    }

    /// Opens a device on the system default, or on `config.output`, and starts it.
    ///
    /// **The subsystem is initialised on first use rather than in `init`**, because a game
    /// that never plays a sound should not cost a device and a thread. The platform then holds
    /// it until `deinit`.
    ///
    /// **The output's own sample rate wins over the requested one.** Foundry's voices
    /// already resample — that machinery exists for pitch and cannot be avoided
    /// (ADR-0023) — so adopting the hardware rate costs nothing and removes SDL's
    /// resampler from the path entirely. The channel count is the requested one: SDL
    /// maps two channels onto whatever the hardware has, and a mixer that had to know
    /// about 5.1 to be heard on a 5.1 machine would be a worse trade. A later move keeps
    /// the rate it opened with, and SDL converts to the new output's.
    pub fn openAudio(self: *Platform, config: audio.AudioConfig) interface.AudioError!audio.AudioDeviceHandle {
        if (!audio.supportable(config)) return error.AudioFormatUnsupported;
        if (!self.ensureAudio()) return error.AudioUnavailable;
        if (config.output) |output| if (!outputPresent(output)) return error.InvalidAudioOutput;
        const target = sdlTarget(config.output);

        var device_spec: c.SDL_AudioSpec = undefined;
        const rate: u32 = if (c.SDL_GetAudioDeviceFormat(target, &device_spec, null) and device_spec.freq > 0)
            @intCast(device_spec.freq)
        else
            // No device to ask, or SDL declined to say. The request is as good an answer
            // as exists, and `SDL_OpenAudioDevice` below will fail if there is genuinely
            // nothing there.
            config.sample_rate;

        const info: audio.AudioInfo = .{
            .sample_rate = rate,
            .channels = config.channels,
            .buffer_frames = config.buffer_frames,
        };

        const feed = try self.gpa.create(Feed);
        errdefer self.gpa.destroy(feed);
        feed.* = .{ .config = config, .scratch = try self.gpa.alloc(f32, info.bufferSamples()) };
        errdefer self.gpa.free(feed.scratch);

        // The source spec, which is what Foundry produces. SDL converts to whatever the
        // hardware wants, which is how `f32` interleaved stays a promise rather than a
        // switch in the mixer.
        const spec = sourceSpec(info);
        const stream = c.SDL_CreateAudioStream(&spec, null) orelse {
            log.err("SDL_CreateAudioStream failed: {s}", .{sdlError()});
            return error.AudioUnavailable;
        };
        errdefer c.SDL_DestroyAudioStream(stream);
        // The callback before the binding, so the device thread's first pull finds it.
        if (!c.SDL_SetAudioStreamGetCallback(stream, streamCallback, feed)) {
            log.err("SDL_SetAudioStreamGetCallback failed: {s}", .{sdlError()});
            return error.AudioUnavailable;
        }

        // A logical device opens running. A backend that left it paused would be an engine
        // that ships with no sound until someone noticed.
        const logical = c.SDL_OpenAudioDevice(target, &spec);
        if (logical == 0) {
            log.err("SDL_OpenAudioDevice failed: {s}", .{sdlError()});
            return error.AudioUnavailable;
        }
        errdefer c.SDL_CloseAudioDevice(logical);
        if (!c.SDL_BindAudioStream(logical, stream)) {
            log.err("SDL_BindAudioStream failed: {s}", .{sdlError()});
            return error.AudioUnavailable;
        }

        const handle = try self.audio_devices.add(self.gpa, .{
            .stream = stream,
            .logical = logical,
            .feed = feed,
            .info = info,
            .chosen = config.output,
        });

        log.info("audio device: {d} Hz, {d} channel(s), {d}-frame buffer", .{
            info.sample_rate,
            info.channels,
            info.buffer_frames,
        });
        self.logChoice(config.output);
        return handle;
    }

    pub fn closeAudio(self: *Platform, device: audio.AudioDeviceHandle) void {
        const state = self.audio_devices.get(device) orelse return;
        destroyAudio(self.gpa, state);
        _ = self.audio_devices.remove(device);
    }

    pub fn audioInfo(self: *Platform, device: audio.AudioDeviceHandle) ?audio.AudioInfo {
        const state = self.audio_devices.getConst(device) orelse return null;
        return state.info;
    }

    pub fn setAudioPaused(self: *Platform, device: audio.AudioDeviceHandle, paused: bool) void {
        const state = self.audio_devices.get(device) orelse return;
        state.paused = paused;
        const ok = if (paused)
            c.SDL_PauseAudioDevice(state.logical)
        else
            c.SDL_ResumeAudioDevice(state.logical);
        // Nothing above can act on this, and a game asking twice for the same state is
        // not an error. Said once, in the log, rather than pushed into a signature.
        if (!ok) log.warn("audio pause({}) failed: {s}", .{ paused, sdlError() });
    }

    /// The machine's outputs, in SDL's order, which is the OS's. The default is marked by name,
    /// since SDL names the default's device but not its ID: of two outputs with one name, the
    /// first is marked (Step 3's Resolution).
    pub fn audioOutputs(self: *Platform, out: []audio.OutputInfo) usize {
        if (out.len == 0 or !self.ensureAudio()) return 0;
        var count: c_int = 0;
        const ids = c.SDL_GetAudioPlaybackDevices(&count) orelse return 0;
        defer c.SDL_free(ids);

        var default_buf: [audio.max_output_name]u8 = undefined;
        const default_name = defaultName(&default_buf);
        var marked = false;
        var n: usize = 0;
        for (ids[0..@intCast(@max(count, 0))]) |id| {
            if (n == out.len) break;
            const name: []const u8 = if (c.SDL_GetAudioDeviceName(id)) |text| std.mem.span(text) else "";
            var info = audio.OutputInfo.init(.fromInt(id), name, false);
            if (!marked and default_name != null and std.mem.eql(u8, info.name(), default_name.?)) {
                info.is_default = true;
                marked = true;
            }
            out[n] = info;
            n += 1;
        }
        return n;
    }

    /// Moves a running device to an output, or back to following the default, by binding its
    /// stream to a new logical device and closing the old one. **Not a reopen**: the stream,
    /// its callback, `AudioInfo` and the mixer's clock carry on, and what the stream had queued
    /// plays on the new output. If SDL refuses the new binding, the old one stays and the
    /// answer is `AudioUnavailable`.
    pub fn setAudioOutput(self: *Platform, device: audio.AudioDeviceHandle, output: ?audio.OutputId) interface.AudioError!void {
        const state = self.audio_devices.get(device) orelse return error.InvalidAudioDevice;
        if (output) |o| if (!outputPresent(o)) return error.InvalidAudioOutput;
        if (!rebind(state, sdlTarget(output))) return error.AudioUnavailable;
        state.chosen = output;
        self.logChoice(output);
    }

    pub fn audioOutput(self: *Platform, device: audio.AudioDeviceHandle) interface.AudioError!?audio.OutputId {
        const state = self.audio_devices.getConst(device) orelse return error.InvalidAudioDevice;
        return state.chosen;
    }

    /// Takes the audio subsystem once, for the platform's life.
    fn ensureAudio(self: *Platform) bool {
        if (self.audio_on) return true;
        if (!c.SDL_InitSubSystem(c.SDL_INIT_AUDIO)) {
            log.err("SDL_InitSubSystem(AUDIO) failed: {s}", .{sdlError()});
            return false;
        }
        self.audio_on = true;
        // The default as it is now, so the first frame does not report it as moved.
        self.default_name_len = if (defaultName(&self.default_name)) |name| name.len else 0;
        return true;
    }

    /// Whether the default's name differs from the one last seen, remembering the new one.
    fn defaultMoved(self: *Platform) bool {
        var buf: [audio.max_output_name]u8 = undefined;
        const now_name: []const u8 = defaultName(&buf) orelse "";
        if (std.mem.eql(u8, now_name, self.default_name[0..self.default_name_len])) return false;
        @memcpy(self.default_name[0..now_name.len], now_name);
        self.default_name_len = now_name.len;
        return true;
    }

    /// SDL reported a logical device's output gone. If it is one of ours, it falls back to the
    /// default, keeping its handle, and the game hears `audio_output_lost`. Until then SDL keeps
    /// pulling its stream into a zombie device, so the callback, and the clock, never stopped.
    fn outputLost(self: *Platform, logical: c.SDL_AudioDeviceID) void {
        var it = self.audio_devices.iterator();
        while (it.next()) |entry| {
            if (entry.value.logical != logical) continue;
            if (!rebind(entry.value, c.SDL_AUDIO_DEVICE_DEFAULT_PLAYBACK)) {
                log.warn("could not move a lost output's device to the default: {s}", .{sdlError()});
            }
            entry.value.chosen = null;
            self.logChoice(null);
            self.outputs_dirty = true;
            self.emit(.{ .audio_output_lost = .{ .device = entry.id } });
            return;
        }
    }

    fn logChoice(self: *Platform, chosen: ?audio.OutputId) void {
        _ = self;
        var count: c_int = 0;
        const ids = c.SDL_GetAudioPlaybackDevices(&count);
        defer if (ids) |list| c.SDL_free(list);
        const n: usize = @intCast(@max(count, 0));
        const index: ?usize = if (chosen) |want| blk: {
            const list = ids orelse break :blk null;
            for (list[0..n], 0..) |id, i| if (id == want.toInt()) break :blk i;
            break :blk null;
        } else null;
        var buf: [96]u8 = undefined;
        log.info("{s}", .{audio.describeChoice(&buf, n, index)});
    }

    /// Monotonic time since SDL was initialised.
    ///
    /// `SDL_GetTicksNS` and not the wall clock: the origin is arbitrary and it never
    /// goes backwards, which is what `core.time.Instant` promises. Wall-clock time is a
    /// different call on a different object, returning a different type (`Os`), so the
    /// two cannot be mixed up (I9).
    pub fn now(self: *Platform) core.time.Instant {
        _ = self;
        return .{ .ns = @intCast(c.SDL_GetTicksNS()) };
    }

    // -- test affordances ----------------------------------------------------------
    //
    // SDL's virtual joysticks, for `zig build gamepad-test` (`input.md` §4.3). Not part of the
    // backend interface, and not reachable from engine code above `platform`. A virtual pad goes
    // through SDL's own discovery, mapping and event path, so what it proves is this file's
    // translation; a person with a real pad proves the drivers beneath it.

    /// Attaches a virtual pad that reports itself as `family`, through the same SDL path a
    /// plugged-in pad takes. Its events arrive at the next `pumpEvents`. `pad` must stay where it
    /// is until `detachVirtualGamepad`, because SDL calls back into it for rumble.
    pub fn attachVirtualGamepad(self: *Platform, pad: *VirtualGamepad, family: VirtualFamily) error{Unsupported}!void {
        if (!self.gamepads_on) return error.Unsupported;
        const ids: [2]u16 = switch (family) {
            // An Xbox One pad and a DualSense, by their USB vendor and product IDs, which is how
            // SDL decides a pad's type and so its labels.
            .xbox => .{ 0x045e, 0x02ea },
            .playstation => .{ 0x054c, 0x0ce6 },
        };
        pad.* = .{};
        // `SDL_INIT_INTERFACE`, which is a macro: zeroed, with its own size as its version.
        var desc = std.mem.zeroes(c.SDL_VirtualJoystickDesc);
        desc.version = @sizeOf(c.SDL_VirtualJoystickDesc);
        desc.type = c.SDL_JOYSTICK_TYPE_GAMEPAD;
        desc.vendor_id = ids[0];
        desc.product_id = ids[1];
        desc.naxes = c.SDL_GAMEPAD_AXIS_COUNT;
        desc.nbuttons = c.SDL_GAMEPAD_BUTTON_COUNT;
        // Every button and axis, so SDL's automatic mapping numbers them as its enums do.
        desc.button_mask = (@as(u32, 1) << c.SDL_GAMEPAD_BUTTON_COUNT) - 1;
        desc.axis_mask = (@as(u32, 1) << c.SDL_GAMEPAD_AXIS_COUNT) - 1;
        desc.name = "Foundry virtual gamepad";
        desc.userdata = pad;
        desc.Rumble = VirtualGamepad.rumble;
        const id = c.SDL_AttachVirtualJoystick(&desc);
        if (id == 0) {
            log.warn("SDL_AttachVirtualJoystick failed: {s}", .{sdlError()});
            return error.Unsupported;
        }
        // A virtual joystick takes its input through an open joystick of its own.
        pad.joystick = c.SDL_OpenJoystick(id) orelse {
            log.warn("SDL_OpenJoystick on a virtual pad failed: {s}", .{sdlError()});
            _ = c.SDL_DetachVirtualJoystick(id);
            return error.Unsupported;
        };
        pad.id = id;
    }

    /// Sets a virtual button, seen at the next `pumpEvents`.
    pub fn setVirtualGamepadButton(self: *Platform, pad: *const VirtualGamepad, button: gamepad.GamepadButton, down: bool) bool {
        _ = self;
        return c.SDL_SetJoystickVirtualButton(pad.joystick, sdl_button_of[@intFromEnum(button)], down);
    }

    /// Sets a virtual axis to a raw reading, in SDL's convention (a stick's down is positive).
    pub fn setVirtualGamepadAxis(self: *Platform, pad: *const VirtualGamepad, axis: gamepad.GamepadAxis, raw: i16) bool {
        _ = self;
        const sdl_axis: c_int = switch (axis) {
            .left_x => c.SDL_GAMEPAD_AXIS_LEFTX,
            .left_y => c.SDL_GAMEPAD_AXIS_LEFTY,
            .right_x => c.SDL_GAMEPAD_AXIS_RIGHTX,
            .right_y => c.SDL_GAMEPAD_AXIS_RIGHTY,
            .left_trigger => c.SDL_GAMEPAD_AXIS_LEFT_TRIGGER,
            .right_trigger => c.SDL_GAMEPAD_AXIS_RIGHT_TRIGGER,
        };
        return c.SDL_SetJoystickVirtualAxis(pad.joystick, sdl_axis, raw);
    }

    /// Unplugs a virtual pad. Its removal arrives at the next `pumpEvents`.
    pub fn detachVirtualGamepad(self: *Platform, pad: *VirtualGamepad) void {
        _ = self;
        if (pad.joystick) |joystick| c.SDL_CloseJoystick(joystick);
        if (pad.id != 0 and !c.SDL_DetachVirtualJoystick(pad.id)) log.warn("SDL_DetachVirtualJoystick failed: {s}", .{sdlError()});
        pad.* = .{};
    }

    /// Joysticks SDL found but could not map as a gamepad.
    pub fn unmappedJoysticks(self: *const Platform) u32 {
        return self.unmapped_joysticks;
    }
};

/// What a virtual pad pretends to be (`Platform.attachVirtualGamepad`).
pub const VirtualFamily = enum { xbox, playstation };

/// A virtual pad's SDL identity, and the last rumble SDL handed it, which is what a real pad's
/// driver would have received.
pub const VirtualGamepad = struct {
    id: c.SDL_JoystickID = 0,
    joystick: ?*c.SDL_Joystick = null,
    low: u16 = 0,
    high: u16 = 0,
    rumbles: u32 = 0,

    fn rumble(userdata: ?*anyopaque, low: u16, high: u16) callconv(.c) bool {
        const self: *VirtualGamepad = @ptrCast(@alignCast(userdata.?));
        self.low = low;
        self.high = high;
        self.rumbles += 1;
        return true;
    }
};

/// Destroys a stream and frees what was allocated for it. **The stream goes first**: it
/// is what the device thread holds, and `SDL_DestroyAudioStream` unbinds it, not returning
/// until that thread is no longer inside the callback. Then its logical device.
fn destroyAudio(gpa: Allocator, state: *AudioState) void {
    c.SDL_DestroyAudioStream(state.stream);
    c.SDL_CloseAudioDevice(state.logical);
    gpa.free(state.feed.scratch);
    gpa.destroy(state.feed);
}

/// The spec Foundry's stream produces: `f32`, interleaved, at the device's rate.
fn sourceSpec(info: audio.AudioInfo) c.SDL_AudioSpec {
    return .{
        .format = c.SDL_AUDIO_F32,
        .channels = @intCast(info.channels),
        .freq = @intCast(info.sample_rate),
    };
}

/// The SDL device a logical device is opened on: the default, which SDL migrates when the
/// system's moves, or one output, which it does not.
fn sdlTarget(output: ?audio.OutputId) c.SDL_AudioDeviceID {
    return if (output) |o| o.toInt() else c.SDL_AUDIO_DEVICE_DEFAULT_PLAYBACK;
}

/// Whether an ID names an output present now. SDL would open a stale physical ID only to fail,
/// and `InvalidAudioOutput` is the better sentence.
fn outputPresent(output: audio.OutputId) bool {
    var count: c_int = 0;
    const ids = c.SDL_GetAudioPlaybackDevices(&count) orelse return false;
    defer c.SDL_free(ids);
    for (ids[0..@intCast(@max(count, 0))]) |id| if (id == output.toInt()) return true;
    return false;
}

/// The default output's name, bounded, or null if SDL knows of none.
fn defaultName(buf: *[audio.max_output_name]u8) ?[]const u8 {
    const text = c.SDL_GetAudioDeviceName(c.SDL_AUDIO_DEVICE_DEFAULT_PLAYBACK) orelse return null;
    return audio.boundedName(std.mem.span(text), buf);
}

/// Binds a device's stream to a new logical device on `target` and closes the old one: the
/// move, and the fallback. The stream is unbound and bound again under one game-thread call,
/// so the device thread misses at most the one pull in between, and what the stream had
/// queued is kept. On failure the old binding is restored and nothing changes.
fn rebind(state: *AudioState, target: c.SDL_AudioDeviceID) bool {
    const spec = sourceSpec(state.info);
    const next = c.SDL_OpenAudioDevice(target, &spec);
    if (next == 0) return false;
    if (state.paused) _ = c.SDL_PauseAudioDevice(next);
    c.SDL_UnbindAudioStream(state.stream);
    if (!c.SDL_BindAudioStream(next, state.stream)) {
        _ = c.SDL_BindAudioStream(state.logical, state.stream);
        c.SDL_CloseAudioDevice(next);
        return false;
    }
    c.SDL_CloseAudioDevice(state.logical);
    state.logical = next;
    return true;
}

/// SDL asking for more audio. **This is the device thread**, and everything
/// `audio.AudioCallback` forbids is forbidden from here down: no allocation, no lock, no
/// logging, no error return.
///
/// Foundry's callback always receives exactly the buffer it was promised, whatever SDL
/// asks for, because a stream is a queue: filling one whole block and handing it over
/// costs at most one block of extra latency, and buys the mixer a block size that never
/// changes. Overshoot is not waste — it is simply what the next callback does not have
/// to ask for.
fn streamCallback(
    userdata: ?*anyopaque,
    stream: ?*c.SDL_AudioStream,
    additional_amount: c_int,
    total_amount: c_int,
) callconv(.c) void {
    _ = total_amount;
    if (additional_amount <= 0) return;

    const feed: *Feed = @ptrCast(@alignCast(userdata.?));
    const block_bytes: c_int = @intCast(feed.scratch.len * @sizeOf(f32));

    var remaining = additional_amount;
    while (remaining > 0) {
        feed.config.callback(feed.config.ctx, feed.scratch);
        _ = c.SDL_PutAudioStreamData(stream, feed.scratch.ptr, block_bytes);
        remaining -= block_bytes;
    }
}

/// Whether this build can produce a `CAMetalLayer`. Compile-time, because the answer is
/// a property of the target rather than of the machine.
const metal_supported = switch (builtin.os.tag) {
    .macos, .ios, .tvos, .visionos => true,
    else => false,
};

/// A native window's OS handles, in whichever form its window system uses.
const NativeWindow = union {
    win32: win.Win32Window,
    xlib: win.XlibWindow,
    wayland: win.WaylandSurface,
};

/// SDL's name for the window system it is running on: `windows`, `x11`, `wayland`, `cocoa`.
fn currentVideoDriver() []const u8 {
    const name = c.SDL_GetCurrentVideoDriver();
    if (name == null) return "";
    return std.mem.span(name);
}

/// The native window kind a window system provides, or null for one that provides none a
/// renderer can take: `cocoa`, whose surface is Metal's, or `offscreen` and `dummy`, which
/// have no window to hand over at all.
fn nativeKindOfDriver(driver: []const u8) ?win.SurfaceKind {
    if (std.mem.eql(u8, driver, "windows")) return .win32_hwnd;
    if (std.mem.eql(u8, driver, "x11")) return .xlib_window;
    if (std.mem.eql(u8, driver, "wayland")) return .wayland_surface;
    return null;
}

/// Whether a window system's relative-mode deltas are the device's counts when SDL is told not
/// to scale them, read from SDL 3.4.14's sources (`input.md`, Step 1's Resolution):
/// - `windows`: raw input's `lLastX`/`lLastY`, the mouse's counts;
/// - `x11`: XInput2's raw events, `raw_values` rather than the accelerated `valuators`;
/// - `wayland`: relative-pointer's `dx_unaccel`/`dy_unaccel`;
/// - `cocoa`: **no**. SDL reads `-[NSEvent deltaX]`, which macOS has already run through its
///   pointer acceleration, and installs no system-scale model there, so the hint changes
///   nothing and captured motion is points in both modes.
/// Anything else (`offscreen`, `dummy`, a driver this table has never met) is assumed not to,
/// because calling points counts would be the one wrong answer.
fn rawMotionOfDriver(driver: []const u8) bool {
    for ([_][]const u8{ "windows", "x11", "wayland" }) |name| {
        if (std.mem.eql(u8, driver, name)) return true;
    }
    return false;
}

/// Sets SDL's two relative-motion hints for `mode`, above any environment variable, so that what
/// `motion_unit` reports is what SDL does. The speed scale, an extra factor SDL would apply after
/// either mode, is cleared: sensitivity is the game's (`input.md` §3).
fn applyMotionHints(mode: input.MotionMode) bool {
    const system_scale: [*:0]const u8 = switch (mode) {
        .raw => "0",
        .system => "1",
    };
    return c.SDL_SetHintWithPriority(c.SDL_HINT_MOUSE_RELATIVE_SYSTEM_SCALE, system_scale, c.SDL_HINT_OVERRIDE) and
        c.SDL_SetHintWithPriority(c.SDL_HINT_MOUSE_RELATIVE_SPEED_SCALE, "", c.SDL_HINT_OVERRIDE);
}

/// The concrete kind a native request receives from the running window system. An automatic
/// request takes whatever it provides; an explicit one must name exactly that, because a
/// Wayland session hands out no X11 window however it is asked.
fn nativeKindFor(requested: win.SurfaceKind, driver: []const u8) error{SurfaceUnavailable}!win.SurfaceKind {
    const provided = nativeKindOfDriver(driver) orelse {
        log.warn("surface kind '{t}' was requested, but video driver '{s}' provides no native window", .{ requested, driver });
        return error.SurfaceUnavailable;
    };
    if (requested != .native_window and requested != provided) {
        log.warn("surface kind '{t}' was requested, but video driver '{s}' provides '{t}'", .{ requested, driver, provided });
        return error.SurfaceUnavailable;
    }
    return provided;
}

/// What SDL's window properties report about a window's OS handles. Absent values stay null
/// or zero; `nativeWindowFrom` decides whether what is present is enough.
const NativeProperties = struct {
    win32_hwnd: ?*anyopaque = null,
    win32_instance: ?*anyopaque = null,
    x11_display: ?*anyopaque = null,
    x11_window: i64 = 0,
    wayland_display: ?*anyopaque = null,
    wayland_surface: ?*anyopaque = null,
};

fn nativeProperties(window: *c.SDL_Window) NativeProperties {
    const props = c.SDL_GetWindowProperties(window);
    return .{
        .win32_hwnd = c.SDL_GetPointerProperty(props, c.SDL_PROP_WINDOW_WIN32_HWND_POINTER, null),
        .win32_instance = c.SDL_GetPointerProperty(props, c.SDL_PROP_WINDOW_WIN32_INSTANCE_POINTER, null),
        .x11_display = c.SDL_GetPointerProperty(props, c.SDL_PROP_WINDOW_X11_DISPLAY_POINTER, null),
        .x11_window = c.SDL_GetNumberProperty(props, c.SDL_PROP_WINDOW_X11_WINDOW_NUMBER, 0),
        .wayland_display = c.SDL_GetPointerProperty(props, c.SDL_PROP_WINDOW_WAYLAND_DISPLAY_POINTER, null),
        .wayland_surface = c.SDL_GetPointerProperty(props, c.SDL_PROP_WINDOW_WAYLAND_SURFACE_POINTER, null),
    };
}

/// The payload for `kind`, built from a window's properties and refused if incomplete. Only
/// a whole set is a usable surface: a window ID without its display connection, or a surface
/// without its display, would reach `rhi` as a handle nothing can use.
fn nativeWindowFrom(kind: win.SurfaceKind, props: NativeProperties) error{SurfaceUnavailable}!NativeWindow {
    switch (kind) {
        .win32_hwnd => if (props.win32_hwnd) |hwnd| {
            if (props.win32_instance) |instance| return .{ .win32 = .{ .hinstance = instance, .hwnd = hwnd } };
        },
        .xlib_window => if (props.x11_display) |display| {
            const id = std.math.cast(usize, props.x11_window) orelse 0;
            if (id != 0) return .{ .xlib = .{ .display = display, .window = id } };
        },
        .wayland_surface => if (props.wayland_display) |display| {
            if (props.wayland_surface) |surface| return .{ .wayland = .{ .display = display, .surface = surface } };
        },
        else => {},
    }
    log.warn("the window's properties lack the handles a '{t}' surface needs", .{kind});
    return error.SurfaceUnavailable;
}

fn modifiersFromSdl(mod: c.SDL_Keymod) key.Modifiers {
    return .{
        .shift = (mod & c.SDL_KMOD_SHIFT) != 0,
        .ctrl = (mod & c.SDL_KMOD_CTRL) != 0,
        .alt = (mod & c.SDL_KMOD_ALT) != 0,
        .super = (mod & c.SDL_KMOD_GUI) != 0,
        .caps_lock = (mod & c.SDL_KMOD_CAPS) != 0,
        .num_lock = (mod & c.SDL_KMOD_NUM) != 0,
    };
}

/// SDL numbers buttons from 1, in the order left, **middle**, right — not the order the
/// names are usually said in. Getting this wrong swaps right-click and middle-click,
/// which is the sort of bug that survives a long time because both still "work".
fn mouseButtonFromSdl(button: u8) ?key.MouseButton {
    return switch (button) {
        c.SDL_BUTTON_LEFT => .left,
        c.SDL_BUTTON_MIDDLE => .middle,
        c.SDL_BUTTON_RIGHT => .right,
        c.SDL_BUTTON_X1 => .back,
        c.SDL_BUTTON_X2 => .forward,
        // Mice with more buttons than Foundry names. Dropped, not invented.
        else => null,
    };
}

/// SDL's gamepad buttons are positional, as Foundry's are, so this is a renaming. SDL orders its
/// paddles right before left, and its `MISC2` to `MISC6` have no Foundry name yet.
fn buttonFromSdl(button: u8) ?gamepad.GamepadButton {
    return switch (button) {
        c.SDL_GAMEPAD_BUTTON_SOUTH => .south,
        c.SDL_GAMEPAD_BUTTON_EAST => .east,
        c.SDL_GAMEPAD_BUTTON_WEST => .west,
        c.SDL_GAMEPAD_BUTTON_NORTH => .north,
        c.SDL_GAMEPAD_BUTTON_BACK => .back,
        c.SDL_GAMEPAD_BUTTON_GUIDE => .guide,
        c.SDL_GAMEPAD_BUTTON_START => .start,
        c.SDL_GAMEPAD_BUTTON_LEFT_STICK => .left_stick_press,
        c.SDL_GAMEPAD_BUTTON_RIGHT_STICK => .right_stick_press,
        c.SDL_GAMEPAD_BUTTON_LEFT_SHOULDER => .left_shoulder,
        c.SDL_GAMEPAD_BUTTON_RIGHT_SHOULDER => .right_shoulder,
        c.SDL_GAMEPAD_BUTTON_DPAD_UP => .dpad_up,
        c.SDL_GAMEPAD_BUTTON_DPAD_DOWN => .dpad_down,
        c.SDL_GAMEPAD_BUTTON_DPAD_LEFT => .dpad_left,
        c.SDL_GAMEPAD_BUTTON_DPAD_RIGHT => .dpad_right,
        c.SDL_GAMEPAD_BUTTON_MISC1 => .misc1,
        c.SDL_GAMEPAD_BUTTON_LEFT_PADDLE1 => .left_paddle1,
        c.SDL_GAMEPAD_BUTTON_LEFT_PADDLE2 => .left_paddle2,
        c.SDL_GAMEPAD_BUTTON_RIGHT_PADDLE1 => .right_paddle1,
        c.SDL_GAMEPAD_BUTTON_RIGHT_PADDLE2 => .right_paddle2,
        c.SDL_GAMEPAD_BUTTON_TOUCHPAD => .touchpad_press,
        else => null,
    };
}

/// `buttonFromSdl` run backwards, built from it at compile time so the two cannot disagree. Used
/// by the virtual pads `gamepad-test` drives.
const sdl_button_of: [gamepad.GamepadButton.count]u8 = blk: {
    var table: [gamepad.GamepadButton.count]u8 = undefined;
    var filled = [_]bool{false} ** gamepad.GamepadButton.count;
    for (0..c.SDL_GAMEPAD_BUTTON_COUNT) |sdl| {
        const b = buttonFromSdl(@intCast(sdl)) orelse continue;
        table[@intFromEnum(b)] = @intCast(sdl);
        filled[@intFromEnum(b)] = true;
    }
    for (filled) |f| if (!f) @compileError("a Foundry gamepad button that no SDL button maps to");
    break :blk table;
};

fn axisFromSdl(axis: u8) ?gamepad.GamepadAxis {
    return switch (axis) {
        c.SDL_GAMEPAD_AXIS_LEFTX => .left_x,
        c.SDL_GAMEPAD_AXIS_LEFTY => .left_y,
        c.SDL_GAMEPAD_AXIS_RIGHTX => .right_x,
        c.SDL_GAMEPAD_AXIS_RIGHTY => .right_y,
        c.SDL_GAMEPAD_AXIS_LEFT_TRIGGER => .left_trigger,
        c.SDL_GAMEPAD_AXIS_RIGHT_TRIGGER => .right_trigger,
        else => null,
    };
}

/// SDL's pad types, folded into the families a prompt draws differently.
fn kindFromSdl(kind: c.SDL_GamepadType) gamepad.GamepadKind {
    return switch (kind) {
        c.SDL_GAMEPAD_TYPE_STANDARD => .standard,
        c.SDL_GAMEPAD_TYPE_XBOX360, c.SDL_GAMEPAD_TYPE_XBOXONE => .xbox,
        c.SDL_GAMEPAD_TYPE_PS3, c.SDL_GAMEPAD_TYPE_PS4, c.SDL_GAMEPAD_TYPE_PS5 => .playstation,
        c.SDL_GAMEPAD_TYPE_NINTENDO_SWITCH_PRO,
        c.SDL_GAMEPAD_TYPE_NINTENDO_SWITCH_JOYCON_LEFT,
        c.SDL_GAMEPAD_TYPE_NINTENDO_SWITCH_JOYCON_RIGHT,
        c.SDL_GAMEPAD_TYPE_NINTENDO_SWITCH_JOYCON_PAIR,
        c.SDL_GAMEPAD_TYPE_GAMECUBE,
        => .nintendo,
        else => .other,
    };
}

fn labelFromSdl(label: c.SDL_GamepadButtonLabel) gamepad.ButtonLabel {
    return switch (label) {
        c.SDL_GAMEPAD_BUTTON_LABEL_A => .a,
        c.SDL_GAMEPAD_BUTTON_LABEL_B => .b,
        c.SDL_GAMEPAD_BUTTON_LABEL_X => .x,
        c.SDL_GAMEPAD_BUTTON_LABEL_Y => .y,
        c.SDL_GAMEPAD_BUTTON_LABEL_CROSS => .cross,
        c.SDL_GAMEPAD_BUTTON_LABEL_CIRCLE => .circle,
        c.SDL_GAMEPAD_BUTTON_LABEL_SQUARE => .square,
        c.SDL_GAMEPAD_BUTTON_LABEL_TRIANGLE => .triangle,
        else => .none,
    };
}

/// Maps SDL's physical scancode to Foundry's key.
///
/// Both are physical-position models, so this is a renaming rather than a translation —
/// which is the point: Foundry's enum is smaller and stable, and SDL's is neither
/// Foundry's to version nor safe to persist. Anything Foundry does not name becomes
/// `unknown`, which the input accumulator discards.
fn keyFromScancode(scancode: c.SDL_Scancode) key.Key {
    return switch (scancode) {
        c.SDL_SCANCODE_A => .a,
        c.SDL_SCANCODE_B => .b,
        c.SDL_SCANCODE_C => .c,
        c.SDL_SCANCODE_D => .d,
        c.SDL_SCANCODE_E => .e,
        c.SDL_SCANCODE_F => .f,
        c.SDL_SCANCODE_G => .g,
        c.SDL_SCANCODE_H => .h,
        c.SDL_SCANCODE_I => .i,
        c.SDL_SCANCODE_J => .j,
        c.SDL_SCANCODE_K => .k,
        c.SDL_SCANCODE_L => .l,
        c.SDL_SCANCODE_M => .m,
        c.SDL_SCANCODE_N => .n,
        c.SDL_SCANCODE_O => .o,
        c.SDL_SCANCODE_P => .p,
        c.SDL_SCANCODE_Q => .q,
        c.SDL_SCANCODE_R => .r,
        c.SDL_SCANCODE_S => .s,
        c.SDL_SCANCODE_T => .t,
        c.SDL_SCANCODE_U => .u,
        c.SDL_SCANCODE_V => .v,
        c.SDL_SCANCODE_W => .w,
        c.SDL_SCANCODE_X => .x,
        c.SDL_SCANCODE_Y => .y,
        c.SDL_SCANCODE_Z => .z,

        c.SDL_SCANCODE_0 => .digit_0,
        c.SDL_SCANCODE_1 => .digit_1,
        c.SDL_SCANCODE_2 => .digit_2,
        c.SDL_SCANCODE_3 => .digit_3,
        c.SDL_SCANCODE_4 => .digit_4,
        c.SDL_SCANCODE_5 => .digit_5,
        c.SDL_SCANCODE_6 => .digit_6,
        c.SDL_SCANCODE_7 => .digit_7,
        c.SDL_SCANCODE_8 => .digit_8,
        c.SDL_SCANCODE_9 => .digit_9,

        c.SDL_SCANCODE_GRAVE => .grave,
        c.SDL_SCANCODE_MINUS => .minus,
        c.SDL_SCANCODE_EQUALS => .equal,
        c.SDL_SCANCODE_LEFTBRACKET => .left_bracket,
        c.SDL_SCANCODE_RIGHTBRACKET => .right_bracket,
        c.SDL_SCANCODE_BACKSLASH => .backslash,
        c.SDL_SCANCODE_SEMICOLON => .semicolon,
        c.SDL_SCANCODE_APOSTROPHE => .apostrophe,
        c.SDL_SCANCODE_COMMA => .comma,
        c.SDL_SCANCODE_PERIOD => .period,
        c.SDL_SCANCODE_SLASH => .slash,

        c.SDL_SCANCODE_ESCAPE => .escape,
        c.SDL_SCANCODE_RETURN => .enter,
        c.SDL_SCANCODE_TAB => .tab,
        c.SDL_SCANCODE_SPACE => .space,
        c.SDL_SCANCODE_BACKSPACE => .backspace,
        c.SDL_SCANCODE_DELETE => .delete,
        c.SDL_SCANCODE_INSERT => .insert,

        c.SDL_SCANCODE_LEFT => .left,
        c.SDL_SCANCODE_RIGHT => .right,
        c.SDL_SCANCODE_UP => .up,
        c.SDL_SCANCODE_DOWN => .down,
        c.SDL_SCANCODE_HOME => .home,
        c.SDL_SCANCODE_END => .end,
        c.SDL_SCANCODE_PAGEUP => .page_up,
        c.SDL_SCANCODE_PAGEDOWN => .page_down,

        c.SDL_SCANCODE_LSHIFT => .left_shift,
        c.SDL_SCANCODE_RSHIFT => .right_shift,
        c.SDL_SCANCODE_LCTRL => .left_ctrl,
        c.SDL_SCANCODE_RCTRL => .right_ctrl,
        c.SDL_SCANCODE_LALT => .left_alt,
        c.SDL_SCANCODE_RALT => .right_alt,
        c.SDL_SCANCODE_LGUI => .left_super,
        c.SDL_SCANCODE_RGUI => .right_super,
        c.SDL_SCANCODE_CAPSLOCK => .caps_lock,

        c.SDL_SCANCODE_F1 => .f1,
        c.SDL_SCANCODE_F2 => .f2,
        c.SDL_SCANCODE_F3 => .f3,
        c.SDL_SCANCODE_F4 => .f4,
        c.SDL_SCANCODE_F5 => .f5,
        c.SDL_SCANCODE_F6 => .f6,
        c.SDL_SCANCODE_F7 => .f7,
        c.SDL_SCANCODE_F8 => .f8,
        c.SDL_SCANCODE_F9 => .f9,
        c.SDL_SCANCODE_F10 => .f10,
        c.SDL_SCANCODE_F11 => .f11,
        c.SDL_SCANCODE_F12 => .f12,

        c.SDL_SCANCODE_KP_0 => .kp_0,
        c.SDL_SCANCODE_KP_1 => .kp_1,
        c.SDL_SCANCODE_KP_2 => .kp_2,
        c.SDL_SCANCODE_KP_3 => .kp_3,
        c.SDL_SCANCODE_KP_4 => .kp_4,
        c.SDL_SCANCODE_KP_5 => .kp_5,
        c.SDL_SCANCODE_KP_6 => .kp_6,
        c.SDL_SCANCODE_KP_7 => .kp_7,
        c.SDL_SCANCODE_KP_8 => .kp_8,
        c.SDL_SCANCODE_KP_9 => .kp_9,
        c.SDL_SCANCODE_KP_DIVIDE => .kp_divide,
        c.SDL_SCANCODE_KP_MULTIPLY => .kp_multiply,
        c.SDL_SCANCODE_KP_MINUS => .kp_minus,
        c.SDL_SCANCODE_KP_PLUS => .kp_plus,
        c.SDL_SCANCODE_KP_ENTER => .kp_enter,
        c.SDL_SCANCODE_KP_PERIOD => .kp_period,
        c.SDL_SCANCODE_KP_EQUALS => .kp_equal,
        c.SDL_SCANCODE_NUMLOCKCLEAR => .num_lock,

        c.SDL_SCANCODE_PRINTSCREEN => .print_screen,
        c.SDL_SCANCODE_SCROLLLOCK => .scroll_lock,
        c.SDL_SCANCODE_PAUSE => .pause,
        c.SDL_SCANCODE_APPLICATION => .menu,

        else => .unknown,
    };
}

/// `keyFromScancode` run backwards, built from it at compile time so the two cannot disagree.
/// `unknown`'s entry is SDL's unknown scancode, which `keyLabel` never asks about.
const scancode_of_key: [key.Key.count]c.SDL_Scancode = blk: {
    @setEvalBranchQuota(200_000);
    var table = [_]c.SDL_Scancode{c.SDL_SCANCODE_UNKNOWN} ** key.Key.count;
    var scancode: c.SDL_Scancode = 0;
    while (scancode < c.SDL_SCANCODE_COUNT) : (scancode += 1) {
        const k = keyFromScancode(scancode);
        if (k != .unknown) table[@intFromEnum(k)] = scancode;
    }
    break :blk table;
};

// -- tests ---------------------------------------------------------------------------
//
// These run headlessly: nothing here calls SDL_Init, so the suite does not need a
// display. Anything that would need a window belongs in a sample, not a unit test.

const testing = std.testing;

test "the SDL3 backend satisfies the interface" {
    comptime interface.check(@This(), "sdl3");
}

test "every Foundry key is reachable from some scancode" {
    // The mapping is only useful if it is total in the direction that matters. Without
    // this, adding a key to `key.Key` and forgetting the scancode arm would leave a key
    // that can be bound in a config file but never actually pressed.
    var reached = key.empty_keys;
    var scancode: c.SDL_Scancode = 0;
    while (scancode < c.SDL_SCANCODE_COUNT) : (scancode += 1) {
        key.setKey(&reached, keyFromScancode(scancode), true);
    }

    var missing: usize = 0;
    for (std.enums.values(key.Key)) |k| {
        if (k == .unknown) continue;
        if (!key.keyIsSet(reached, k)) {
            std.debug.print("no scancode maps to key '{s}'\n", .{k.name()});
            missing += 1;
        }
    }
    try testing.expectEqual(@as(usize, 0), missing);
}

test "the scancode mapping is injective" {
    // Two scancodes mapping to one key would make a physical key un-bindable and its
    // twin fire twice. Only `unknown` may be produced more than once.
    var seen = key.empty_keys;
    var scancode: c.SDL_Scancode = 0;
    while (scancode < c.SDL_SCANCODE_COUNT) : (scancode += 1) {
        const k = keyFromScancode(scancode);
        if (k == .unknown) continue;
        try testing.expect(!key.keyIsSet(seen, k));
        key.setKey(&seen, k, true);
    }
}

test "every key's label is asked of the scancode that key came from" {
    for (std.enums.values(key.Key)) |k| {
        if (k == .unknown) continue;
        try testing.expectEqual(k, keyFromScancode(scancode_of_key[@intFromEnum(k)]));
    }
    try testing.expectEqual(@as(c.SDL_Scancode, c.SDL_SCANCODE_UNKNOWN), scancode_of_key[@intFromEnum(key.Key.unknown)]);
}

test "only the window systems whose relative deltas are counts are said to deliver them" {
    try testing.expect(rawMotionOfDriver("windows"));
    try testing.expect(rawMotionOfDriver("x11"));
    try testing.expect(rawMotionOfDriver("wayland"));
    // macOS's deltas are already accelerated, and the headless drivers have no mouse.
    for ([_][]const u8{ "cocoa", "offscreen", "dummy", "kmsdrm", "" }) |driver| {
        try testing.expect(!rawMotionOfDriver(driver));
    }
    // And what that means for a snapshot: a capture on macOS says points in either mode.
    try testing.expectEqual(input.MotionUnit.points, input.capturedUnit(.raw, rawMotionOfDriver("cocoa")));
    try testing.expectEqual(input.MotionUnit.counts, input.capturedUnit(.raw, rawMotionOfDriver("windows")));
    try testing.expectEqual(input.MotionUnit.points, input.capturedUnit(.system, rawMotionOfDriver("wayland")));
}

test "unmapped scancodes become unknown, not a wrong key" {
    // SDL_SCANCODE_UNKNOWN, and a scancode Foundry deliberately does not name.
    try testing.expectEqual(key.Key.unknown, keyFromScancode(c.SDL_SCANCODE_UNKNOWN));
    try testing.expectEqual(key.Key.unknown, keyFromScancode(c.SDL_SCANCODE_KP_EQUALSAS400));
}

test "WASD is the physical cluster, whatever the layout prints on it" {
    // The whole reason keys are physical: these four scancodes are the same four
    // positions on QWERTY, AZERTY and Dvorak.
    try testing.expectEqual(key.Key.w, keyFromScancode(c.SDL_SCANCODE_W));
    try testing.expectEqual(key.Key.a, keyFromScancode(c.SDL_SCANCODE_A));
    try testing.expectEqual(key.Key.s, keyFromScancode(c.SDL_SCANCODE_S));
    try testing.expectEqual(key.Key.d, keyFromScancode(c.SDL_SCANCODE_D));
}

test "mouse buttons keep SDL's numbering straight" {
    // SDL orders them left, middle, right. Swapping the last two is a bug that survives
    // a long time, because both buttons still do something.
    try testing.expectEqual(key.MouseButton.left, mouseButtonFromSdl(c.SDL_BUTTON_LEFT).?);
    try testing.expectEqual(key.MouseButton.middle, mouseButtonFromSdl(c.SDL_BUTTON_MIDDLE).?);
    try testing.expectEqual(key.MouseButton.right, mouseButtonFromSdl(c.SDL_BUTTON_RIGHT).?);
    try testing.expectEqual(key.MouseButton.back, mouseButtonFromSdl(c.SDL_BUTTON_X1).?);
    try testing.expectEqual(key.MouseButton.forward, mouseButtonFromSdl(c.SDL_BUTTON_X2).?);
    try testing.expectEqual(@as(?key.MouseButton, null), mouseButtonFromSdl(9));
}

test "modifier translation" {
    try testing.expect(modifiersFromSdl(c.SDL_KMOD_NONE).eql(.none));

    // Either side of a modifier reports the same flag.
    try testing.expect(modifiersFromSdl(c.SDL_KMOD_LSHIFT).shift);
    try testing.expect(modifiersFromSdl(c.SDL_KMOD_RSHIFT).shift);
    try testing.expect(modifiersFromSdl(c.SDL_KMOD_LGUI).super);

    const both = modifiersFromSdl(c.SDL_KMOD_LCTRL | c.SDL_KMOD_CAPS);
    try testing.expect(both.ctrl);
    try testing.expect(both.caps_lock);
    try testing.expect(!both.alt);
}

test "each window system names the native kind it provides" {
    try testing.expectEqual(@as(?win.SurfaceKind, .win32_hwnd), nativeKindOfDriver("windows"));
    try testing.expectEqual(@as(?win.SurfaceKind, .xlib_window), nativeKindOfDriver("x11"));
    try testing.expectEqual(@as(?win.SurfaceKind, .wayland_surface), nativeKindOfDriver("wayland"));
    // Metal's window system, and the ones with no window to hand over.
    for ([_][]const u8{ "cocoa", "offscreen", "dummy", "" }) |driver| {
        try testing.expectEqual(@as(?win.SurfaceKind, null), nativeKindOfDriver(driver));
    }
}

test "an automatic request takes the window system's kind, and an explicit one must match it" {
    try testing.expectEqual(win.SurfaceKind.wayland_surface, try nativeKindFor(.native_window, "wayland"));
    try testing.expectEqual(win.SurfaceKind.xlib_window, try nativeKindFor(.xlib_window, "x11"));
    try testing.expectEqual(win.SurfaceKind.win32_hwnd, try nativeKindFor(.native_window, "windows"));
    try testing.expectError(error.SurfaceUnavailable, nativeKindFor(.xlib_window, "wayland"));
    try testing.expectError(error.SurfaceUnavailable, nativeKindFor(.win32_hwnd, "x11"));
    try testing.expectError(error.SurfaceUnavailable, nativeKindFor(.native_window, "offscreen"));
    try testing.expectError(error.SurfaceUnavailable, nativeKindFor(.native_window, "cocoa"));
}

test "a native payload is built only from a whole set of handles" {
    const hwnd: *anyopaque = @ptrFromInt(0x1000);
    const instance: *anyopaque = @ptrFromInt(0x2000);
    const display: *anyopaque = @ptrFromInt(0x3000);
    const surface: *anyopaque = @ptrFromInt(0x4000);

    const win32 = try nativeWindowFrom(.win32_hwnd, .{ .win32_hwnd = hwnd, .win32_instance = instance });
    try testing.expectEqual(hwnd, win32.win32.hwnd);
    try testing.expectEqual(instance, win32.win32.hinstance);
    try testing.expectError(error.SurfaceUnavailable, nativeWindowFrom(.win32_hwnd, .{ .win32_hwnd = hwnd }));
    try testing.expectError(error.SurfaceUnavailable, nativeWindowFrom(.win32_hwnd, .{ .win32_instance = instance }));

    const xlib = try nativeWindowFrom(.xlib_window, .{ .x11_display = display, .x11_window = 0x5a00007 });
    try testing.expectEqual(display, xlib.xlib.display);
    try testing.expectEqual(@as(usize, 0x5a00007), xlib.xlib.window);
    try testing.expectError(error.SurfaceUnavailable, nativeWindowFrom(.xlib_window, .{ .x11_display = display }));
    try testing.expectError(error.SurfaceUnavailable, nativeWindowFrom(.xlib_window, .{ .x11_display = display, .x11_window = -1 }));
    try testing.expectError(error.SurfaceUnavailable, nativeWindowFrom(.xlib_window, .{ .x11_window = 0x5a00007 }));

    const wayland = try nativeWindowFrom(.wayland_surface, .{ .wayland_display = display, .wayland_surface = surface });
    try testing.expectEqual(display, wayland.wayland.display);
    try testing.expectEqual(surface, wayland.wayland.surface);
    try testing.expectError(error.SurfaceUnavailable, nativeWindowFrom(.wayland_surface, .{ .wayland_surface = surface }));

    // Another window system's handles do not stand in for this one's.
    try testing.expectError(error.SurfaceUnavailable, nativeWindowFrom(.wayland_surface, .{ .x11_display = display, .x11_window = 7 }));
}

test "a native surface points at its window's payload through pool growth, and nowhere once closed" {
    // No SDL here: the pool and the payloads are this file's, so a platform value with no SDL
    // initialised behind it is enough, provided nothing below calls into SDL.
    var p: Platform = .{ .gpa = testing.allocator };
    defer p.windows.deinit(testing.allocator);

    var payloads: [9]NativeWindow = undefined;
    var handles: [9]win.WindowHandle = undefined;
    for (&payloads, &handles, 0..) |*payload, *handle, i| {
        payload.* = .{ .wayland = .{ .display = @ptrFromInt(0x1000), .surface = @ptrFromInt(0x2000 + i) } };
        handle.* = try p.windows.add(testing.allocator, .{
            .ptr = @ptrFromInt(0x8000),
            .id = @intCast(i + 1),
            .surface_kind = .wayland_surface,
            .native = payload,
        });
        // The first window's surface is unchanged however far the pool has grown.
        const first = p.nativeSurface(handles[0]).?;
        try testing.expectEqual(@as(?*anyopaque, &payloads[0].wayland), first.ptr);
        try testing.expectEqual(@as(usize, 0x2000), @intFromPtr(first.wayland().?.surface));
    }

    _ = p.windows.remove(handles[0]);
    try testing.expectEqual(@as(?win.NativeSurfaceHandle, null), p.nativeSurface(handles[0]));
}

test "every Foundry pad button comes from exactly one SDL button, and SDL's extras from none" {
    var seen = [_]bool{false} ** gamepad.GamepadButton.count;
    for (0..c.SDL_GAMEPAD_BUTTON_COUNT) |sdl| {
        const b = buttonFromSdl(@intCast(sdl)) orelse continue;
        try testing.expect(!seen[@intFromEnum(b)]);
        seen[@intFromEnum(b)] = true;
        try testing.expectEqual(@as(u8, @intCast(sdl)), sdl_button_of[@intFromEnum(b)]);
    }
    for (seen) |s| try testing.expect(s);
    // Positions, not labels: SDL's south is Foundry's south on every pad.
    try testing.expectEqual(gamepad.GamepadButton.south, buttonFromSdl(c.SDL_GAMEPAD_BUTTON_SOUTH).?);
    // SDL orders its paddles right before left; the names must not follow the numbers.
    try testing.expectEqual(gamepad.GamepadButton.left_paddle1, buttonFromSdl(c.SDL_GAMEPAD_BUTTON_LEFT_PADDLE1).?);
    try testing.expectEqual(gamepad.GamepadButton.right_paddle2, buttonFromSdl(c.SDL_GAMEPAD_BUTTON_RIGHT_PADDLE2).?);
    try testing.expectEqual(@as(?gamepad.GamepadButton, null), buttonFromSdl(c.SDL_GAMEPAD_BUTTON_MISC2));
    for (0..c.SDL_GAMEPAD_AXIS_COUNT) |sdl| try testing.expect(axisFromSdl(@intCast(sdl)) != null);
    try testing.expectEqual(gamepad.GamepadAxis.left_y, axisFromSdl(c.SDL_GAMEPAD_AXIS_LEFTY).?);
}

test "SDL's pad types fold into families, and its labels into Foundry's" {
    try testing.expectEqual(gamepad.GamepadKind.xbox, kindFromSdl(c.SDL_GAMEPAD_TYPE_XBOX360));
    try testing.expectEqual(gamepad.GamepadKind.playstation, kindFromSdl(c.SDL_GAMEPAD_TYPE_PS5));
    try testing.expectEqual(gamepad.GamepadKind.nintendo, kindFromSdl(c.SDL_GAMEPAD_TYPE_GAMECUBE));
    try testing.expectEqual(gamepad.GamepadKind.nintendo, kindFromSdl(c.SDL_GAMEPAD_TYPE_NINTENDO_SWITCH_JOYCON_PAIR));
    try testing.expectEqual(gamepad.GamepadKind.standard, kindFromSdl(c.SDL_GAMEPAD_TYPE_STANDARD));
    try testing.expectEqual(gamepad.GamepadKind.other, kindFromSdl(c.SDL_GAMEPAD_TYPE_UNKNOWN));
    try testing.expectEqual(gamepad.ButtonLabel.triangle, labelFromSdl(c.SDL_GAMEPAD_BUTTON_LABEL_TRIANGLE));
    try testing.expectEqual(gamepad.ButtonLabel.none, labelFromSdl(c.SDL_GAMEPAD_BUTTON_LABEL_UNKNOWN));
}

test "SDL's pad events reach the snapshot by slot, with a stick's y turned up" {
    // No SDL here: a seated pad is only the slots' record, and translating its events calls
    // nothing in SDL, so a platform value with no SDL initialised behind it is enough.
    var p: Platform = .{ .gpa = testing.allocator };
    defer p.ready.deinit(testing.allocator);
    const id: c.SDL_JoystickID = 77;
    const pad = p.slots.connect(id).seated;
    p.emit(.{ .gamepad_added = .{ .pad = pad, .kind = .xbox } });

    var axis: c.SDL_Event = .{ .gaxis = std.mem.zeroes(c.SDL_GamepadAxisEvent) };
    axis.gaxis.type = c.SDL_EVENT_GAMEPAD_AXIS_MOTION;
    axis.gaxis.which = id;
    axis.gaxis.axis = c.SDL_GAMEPAD_AXIS_LEFTY;
    // Pushed away from the player, which SDL reports as negative.
    axis.gaxis.value = -32768;
    p.translate(axis);

    var button: c.SDL_Event = .{ .gbutton = std.mem.zeroes(c.SDL_GamepadButtonEvent) };
    button.gbutton.type = c.SDL_EVENT_GAMEPAD_BUTTON_DOWN;
    button.gbutton.which = id;
    button.gbutton.button = c.SDL_GAMEPAD_BUTTON_EAST;
    button.gbutton.down = true;
    p.translate(button);
    // An extra button Foundry does not name, and a pad that is not seated: neither arrives.
    button.gbutton.button = c.SDL_GAMEPAD_BUTTON_MISC3;
    p.translate(button);
    button.gbutton.which = id + 1;
    button.gbutton.button = c.SDL_GAMEPAD_BUTTON_NORTH;
    p.translate(button);

    const snap = p.accumulator.capture();
    const state = snap.gamepadState(pad).?;
    try testing.expectEqual(@as(f32, 1), state.axis(.left_y));
    try testing.expect(state.isHeld(.east));
    try testing.expect(!state.isHeld(.north));
    try testing.expectEqual(@as(usize, 3), p.ready.items.len);
}

test "SDL's output events mark the list changed, a stranger's loss is not ours, and recording is ignored" {
    // No SDL here either: these events, for devices this platform never opened, call nothing in
    // SDL but its ID arithmetic.
    var p: Platform = .{ .gpa = testing.allocator };
    defer p.ready.deinit(testing.allocator);

    // SDL's IDs carry their kind in the low bits: 1 << 0 playback, 1 << 1 physical.
    const physical_playback: c.SDL_AudioDeviceID = (5 << 2) | 0b11;
    const logical_playback: c.SDL_AudioDeviceID = (6 << 2) | 0b01;
    const physical_recording: c.SDL_AudioDeviceID = (7 << 2) | 0b10;

    var ev: c.SDL_Event = .{ .adevice = std.mem.zeroes(c.SDL_AudioDeviceEvent) };
    ev.adevice.type = c.SDL_EVENT_AUDIO_DEVICE_ADDED;
    ev.adevice.which = physical_recording;
    ev.adevice.recording = true;
    p.translate(ev);
    try testing.expect(!p.outputs_dirty);

    ev.adevice.recording = false;
    ev.adevice.which = physical_playback;
    p.translate(ev);
    try testing.expect(p.outputs_dirty);

    // A logical device's removal that names none of ours: nothing is lost, nothing emitted.
    p.outputs_dirty = false;
    ev.adevice.type = c.SDL_EVENT_AUDIO_DEVICE_REMOVED;
    ev.adevice.which = logical_playback;
    p.translate(ev);
    try testing.expect(!p.outputs_dirty);
    try testing.expectEqual(@as(usize, 0), p.ready.items.len);

    ev.adevice.which = physical_playback;
    p.translate(ev);
    try testing.expect(p.outputs_dirty);
    // The list's event waits for the pump's end, so a frame's several changes are one.
    try testing.expectEqual(@as(usize, 0), p.ready.items.len);

    try testing.expectEqual(c.SDL_AUDIO_DEVICE_DEFAULT_PLAYBACK, sdlTarget(null));
    try testing.expectEqual(physical_playback, sdlTarget(.fromInt(physical_playback)));
}

test "scale is the ratio of the two sizes, and never divides by zero" {
    try testing.expectEqual(@as(f32, 2.0), scaleOf(.{ .width = 800, .height = 600 }, .{ .width = 1600, .height = 1200 }));
    try testing.expectEqual(@as(f32, 1.0), scaleOf(.{ .width = 800, .height = 600 }, .{ .width = 800, .height = 600 }));
    try testing.expectEqual(@as(f32, 1.0), scaleOf(.{ .width = 0, .height = 0 }, .{ .width = 0, .height = 0 }));
}
