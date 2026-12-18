//! A test's menus, driven as the court's host drives them (`game-ui.md` §12): each frame the
//! screen's real layout run by `hud.describe` through a kernel, the presses as `Nav`, and the
//! command read from what the screen reported. With no window or device, against the compiled
//! packages, so a scripted play-through in a test takes exactly the path a run takes.
const std = @import("std");
const core = @import("core");
const data = @import("data");
const asset = @import("asset");
const platform = @import("platform");
const ui = @import("ui");
const app = @import("app");
const options = @import("court_test_options");
const menus_mod = @import("menus.zig");
const hud = @import("hud.zig");
const controls = @import("controls.zig");
const rebinding = @import("rebinding.zig");
const text_mod = @import("text.zig");
const game_mod = @import("game.zig");

pub const size: core.math.Vec2 = .init(1280, 720);

/// The fallback look, enough to lay a screen out and hit-test it.
pub fn testStyle() ui.Style {
    return .{
        .font = .{ .cell = .init(8, 8) },
        .text_scale = 2,
        .line_height = 34,
        .padding = .init(14, 8),
        .spacing = 6,
        .text = .white,
        .text_dim = .linear(0.6, 0.6, 0.6, 1),
        .surface = .linear(0, 0, 0, 0.85),
        .control = .linear(0.1, 0.1, 0.1, 1),
        .control_hot = .linear(0.2, 0.2, 0.2, 1),
        .control_active = .linear(0.8, 0.8, 0.8, 1),
        .accent = .linear(0.5, 0.9, 0.7, 1),
    };
}

pub const Driver = struct {
    gpa: std.mem.Allocator,
    os: *platform.os.Os,
    schemas: data.Registry,
    store: data.Store,
    diags: data.Diagnostics,
    bytes: [2][]u8,
    ctx: ui.Context,
    arena: std.heap.ArenaAllocator,
    layouts: std.EnumArray(menus_mod.Screen, ?app.UiLayoutHeld),
    text: text_mod.Text = .{},
    controls_text: text_mod.ControlsText = .{},
    menus: menus_mod.Menus = .{},
    chosen: menus_mod.Options = .{},
    frame: u64 = 0,
    /// The most any frame left unbound, over the run.
    missing: u32 = 0,

    pub fn init(gpa: std.mem.Allocator) !*Driver {
        const self = try gpa.create(Driver);
        errdefer gpa.destroy(self);
        self.* = .{
            .gpa = gpa,
            .os = try platform.os.Os.init(gpa, .{}),
            .schemas = .init(gpa, .default),
            .store = .init(gpa, .default),
            .diags = .init(gpa, .default),
            .bytes = undefined,
            .ctx = .init(gpa, testStyle()),
            .arena = .init(gpa),
            .layouts = .initFill(null),
        };
        try asset.schemas.registerAll(gpa, &self.schemas);
        try asset.ui_layout.registerAll(gpa, &self.schemas);
        for ([_][]const u8{ options.core_package, options.package }, [_][]const u8{ "foundry:core", "court:content" }, 0..) |path, name, i| {
            self.bytes[i] = try self.os.readFile(gpa, path, 16 * 1024 * 1024);
            _ = try self.store.add(gpa, name, self.bytes[i], &self.schemas, &self.diags);
        }
        self.text = .read(&self.store);
        self.controls_text = .read(&self.store);
        for (std.enums.values(menus_mod.Screen)) |s| if (s.layout()) |name| self.layouts.set(s, .init(.fromString(name)));
        return self;
    }

    pub fn deinit(self: *Driver) void {
        const gpa = self.gpa;
        for (&self.layouts.values) |*h| if (h.*) |*held| held.deinit();
        self.arena.deinit();
        self.ctx.deinit();
        self.store.deinit(gpa);
        for (self.bytes) |b| gpa.free(b);
        self.diags.deinit(gpa);
        self.schemas.deinit(gpa);
        self.os.deinit();
        gpa.destroy(self);
    }

    pub const Step = struct { command: menus_mod.Command, result: hud.Result };

    /// One frame of the menus over `phase`: `keys` pressed, and `input`'s pointer if a test
    /// gives one (none, a script's, otherwise).
    pub fn step(self: *Driver, phase: game_mod.Phase, keys: menus_mod.Keys, input: ?ui.Input) !Step {
        self.frame += 1;
        const screen = self.menus.screen(phase);
        const layout: ?*const ui.Layout = if (self.layouts.getPtr(screen).*) |*held| try held.get(self.gpa, &self.store, null, 1, 0, &self.diags) else null;
        var in: ui.Input = input orelse .{ .pointer = .init(-1, -1) };
        if (input == null) in.nav = controls.keysNav(keys);
        in.frame = self.frame;
        _ = self.arena.reset(.retain_capacity);
        self.ctx.begin(in, .init(0, 0, size.x, size.y));
        var result = try hud.describe(&self.ctx, .{
            .phase = phase,
            .menus = &self.menus,
            .text = &self.text,
            .controls_text = &self.controls_text,
            .layout = layout,
            .size = size,
            .outputs = &.{self.controls_text.system_default},
        }, &self.chosen, self.arena.allocator(), self.menus.takeRefocus());
        self.ctx.end();
        if (result.answer == null) result.back = self.ctx.backRequested();
        if (result.opened) self.menus.confirm_opened = true;
        self.missing = @max(self.missing, result.report.missing);

        var command: menus_mod.Command = .none;
        if (screen == .controls) {
            // Browsing only: a test does not capture a binding through here.
            const closed = result.back or if (result.controls_clicked) |c| c.row == rebinding.back_row else false;
            if (closed) self.menus.closeControls();
        } else if (result.answer) |yes| {
            command = self.menus.answer(yes);
        } else command = self.menus.update(phase, result.picked, result.back);
        return .{ .command = command, .result = result };
    }
};
