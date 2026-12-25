//! A test's menus, driven as the host drives them, with no window or device: the compiled packages'
//! layouts, words, actions and font; a pad's or a mouse's snapshot each frame; a real `app.Slots`
//! and a real `app.ModSet` over a temporary folder; and each command carried out as the belfry
//! carries it out. What a script reaches here, a player's pad reaches.
const std = @import("std");
const app = @import("app");
const asset = @import("asset");
const core = @import("core");
const data = @import("data");
const input = @import("input");
const locale = @import("locale");
const mod = @import("mod");
const platform = @import("platform");
const render2d = @import("render2d");
const scene = @import("scene");
const ui = @import("ui");
const options = @import("belfry_test_options");
const controls = @import("controls.zig");
const kit = @import("kit.zig");
const menus_mod = @import("menus.zig");
const prefs = @import("prefs.zig");
const save_screen = @import("save_screen.zig");
const state = @import("state.zig");

const Allocator = std.mem.Allocator;
const Vec2 = core.math.Vec2;
const Rect = core.math.Rect;
const Package = data.package_set.Package;
pub const Button = platform.GamepadButton;

/// A folder with an installation's packages, a player's mods and a player's data in it.
pub const Folder = struct {
    gpa: Allocator,
    tmp: std.testing.TmpDir,
    installed: []u8,
    mods: []u8,
    data_dir: []u8,
    os: *platform.os.Os,
    registry: data.Registry,
    diags: data.Diagnostics,

    pub fn init(gpa: Allocator) !Folder {
        var tmp = std.testing.tmpDir(.{});
        errdefer tmp.cleanup();
        var buf: [std.Io.Dir.max_path_bytes]u8 = undefined;
        const root = buf[0..try tmp.dir.realPath(std.testing.io, &buf)];
        const os = try platform.os.Os.init(gpa, .{});
        errdefer os.deinit();
        var self: Folder = .{
            .gpa = gpa,
            .tmp = tmp,
            .installed = try platform.os.joinPath(gpa, &.{ root, "install" }),
            .mods = try platform.os.joinPath(gpa, &.{ root, "mods" }),
            .data_dir = try platform.os.joinPath(gpa, &.{ root, "data" }),
            .os = os,
            .registry = .init(gpa, .default),
            .diags = .init(gpa, .default),
        };
        try os.createDirPath(self.installed);
        try os.createDirPath(self.mods);
        try mod.schemas.registerAll(gpa, &self.registry);
        // Two packages under the real ones' IDs, so the base is what `kit.isBase` says it is.
        try self.write(self.installed, "core.fpk", "foundry:core",
            \\foundry:mod foundry:core { name "Core" version 1 license "MIT" }
        );
        try self.write(self.installed, "belfry.fpk", "belfry:content",
            \\foundry:mod belfry:content { name "Belfry" version 1 license "MIT" requires [ { id foundry:core } ] }
            \\@schema belfry:thing { v u32 }
            \\belfry:thing belfry:lamp { v 1 }
            \\belfry:thing belfry:floor { v 2 }
        );
        return self;
    }

    pub fn deinit(self: *Folder) void {
        self.diags.deinit(self.gpa);
        self.registry.deinit(self.gpa);
        self.os.deinit();
        self.gpa.free(self.data_dir);
        self.gpa.free(self.mods);
        self.gpa.free(self.installed);
        self.tmp.cleanup();
    }

    /// Compiles one package from text into `dir`.
    pub fn write(self: *Folder, dir: []const u8, file: []const u8, name: []const u8, source: []const u8) !void {
        const gpa = self.gpa;
        const colon = std.mem.indexOfScalar(u8, name, ':').?;
        var doc = try data.parser.parse(gpa, "test.fdt", source, .{ .namespace = name[0..colon] }, &self.diags);
        defer doc.deinit(gpa);
        const digit = std.mem.indexOf(u8, source, " version ").? + " version ".len;
        var compiled = try data.check.Package.init(gpa, name, source[digit] - '0', .default);
        defer compiled.deinit(gpa);
        try compiled.addDocument(gpa, &doc, &self.registry, &self.diags);
        var bytes: std.ArrayList(u8) = .empty;
        defer bytes.deinit(gpa);
        try data.fpk.write(gpa, &compiled, &self.registry, &bytes);
        const path = try platform.os.joinPath(gpa, &.{ dir, file });
        defer gpa.free(path);
        try self.os.writeFile(path, bytes.items);
        try std.testing.expect(!self.diags.failed);
    }

    /// Five mods a player might have: two that change the same lamp, one native, one a script, and
    /// one that needs a mod that is not there.
    pub fn standardMods(self: *Folder) !void {
        try self.write(self.mods, "night.fpk", "night:content",
            \\foundry:mod night:content { name "Night" version 1 license "MIT" summary "The tower after dark." requires [ { id belfry:content } ] }
            \\belfry:thing belfry:lamp { v 20 }
            \\belfry:thing belfry:floor { v 21 }
        );
        try self.write(self.mods, "rug.fpk", "rug:content",
            \\foundry:mod rug:content { name "Rug" version 1 license "MIT" requires [ { id belfry:content } ] }
            \\belfry:thing belfry:floor { v 30 }
        );
        try self.write(self.mods, "gull.fpk", "gull:content",
            \\foundry:mod gull:content { name "Gull" version 1 license "MIT" native "gull" abi { min 10 } wants [ "camera" "audio_outputs" "time_travel" ] }
        );
        try self.write(self.mods, "wisp.fpk", "wisp:content",
            \\foundry:mod wisp:content { name "Wisp" version 4 license "MIT" abi { min 10 } script { entry wisp:main binding 3 } wants [ "shadows" ] }
        );
        try self.write(self.mods, "needy.fpk", "needy:content",
            \\foundry:mod needy:content { name "Needy" version 1 license "MIT" requires [ { id absent:content } ] }
        );
    }

    /// The set a start makes, over the folder and profile `active`.
    pub fn open(self: *Folder, active: ?u32) !*app.ModSet {
        const gpa = self.gpa;
        const set = try gpa.create(app.ModSet);
        errdefer gpa.destroy(set);
        const roots = [_]app.mods.Root{
            .{ .dir = self.installed, .origin = .installed },
            .{ .dir = self.mods, .origin = .user },
        };
        set.* = try app.ModSet.init(gpa, self.os, &roots, .{
            .required = &.{ .fromString("foundry:core"), .fromString("belfry:content") },
        }, &self.diags);
        errdefer set.deinit();
        const store = try app.profiles.Store.open(gpa, self.os, self.data_dir, true);
        try set.attachProfiles(store, active, .{ .name = "Default" });
        _ = try set.start(&.{}, &self.diags);
        return set;
    }

    pub fn close(self: *Folder, set: *app.ModSet) void {
        set.deinit();
        self.gpa.destroy(set);
    }

    /// Profile `key` as a start before this one left it.
    pub fn seed(self: *Folder, key: u32, contents: app.profiles.Contents) !void {
        var store = try app.profiles.Store.open(self.gpa, self.os, self.data_dir, true);
        defer store.deinit(self.gpa);
        try store.write(self.gpa, key, contents, null);
    }

    /// A real save of an empty world, made with `packages`.
    pub fn saveOf(self: *Folder, packages: ?[]const Package) ![]u8 {
        var schemas: data.Registry = .init(self.gpa, .default);
        defer schemas.deinit(self.gpa);
        var world: scene.World = .init(self.gpa, &schemas, .default);
        defer world.deinit();
        var out: std.ArrayList(u8) = .empty;
        errdefer out.deinit(self.gpa);
        try scene.save.writeWith(&world, self.gpa, .{ .packages = packages }, &out);
        return out.toOwnedSlice(self.gpa);
    }
};

pub fn package(comptime name: []const u8, version: u32) Package {
    return .{ .id = .fromString(name), .name = name, .version = version };
}

/// The packages of a belfry with no mods.
pub const base = [_]Package{ package("foundry:core", 1), package("belfry:content", 1) };

/// Counts the textures made and dropped, and makes none.
pub const FakeTextures = struct {
    made: u32 = 0,
    dropped: u32 = 0,

    pub fn textures(self: *FakeTextures) save_screen.Textures {
        return .{ .context = self, .make = make, .drop = drop };
    }
    fn make(context: *anyopaque, image: asset.Image) ?render2d.TextureHandle {
        const self: *FakeTextures = @ptrCast(@alignCast(context));
        std.debug.assert(image.pixels.len == @as(usize, image.width) * image.height * 4);
        self.made += 1;
        return .{ .index = self.made, .generation = 1 };
    }
    fn drop(context: *anyopaque, _: render2d.TextureHandle) void {
        const self: *FakeTextures = @ptrCast(@alignCast(context));
        self.dropped += 1;
    }
};

pub const Driver = struct {
    gpa: Allocator,
    os: *platform.os.Os,
    schemas: data.Registry,
    store: data.Store,
    diags: data.Diagnostics,
    assets: asset.Registry,
    bytes: [2][]u8,
    face: app.UiFace,
    strings: locale.Strings,
    string_generation: u64 = 1,
    map: input.Map,
    actions: input.Actions,
    guard: controls.Guard = .{},
    device: controls.LastDevice = .{},
    ctx: ui.Context,
    menus: menus_mod.Menus,
    sizes: []const platform.Size,
    arena: std.heap.ArenaAllocator,
    size: Vec2 = .init(1280, 720),
    frames: u64 = 0,
    pointer: Vec2 = .init(-1, -1),

    // What the host holds, as the belfry's does.
    phase: state.Phase = .title,
    folder: ?*Folder = null,
    slots: ?*app.Slots = null,
    saver: save_screen.Saver,
    mods: ?*app.ModSet = null,
    packages: []const Package = &base,
    fake: FakeTextures = .{},
    hud: @import("hud.zig").Hud = .{ .fitted = 1 },
    outputs: []const []const u8 = &.{ "System default", "Headphones" },
    output: usize = 0,
    language: usize = 0,
    window: platform.Size = .{ .width = 1280, .height = 720 },
    last: menus_mod.Command = .none,
    applied: ?menus_mod.Applied = null,
    loaded: ?u32 = null,
    rebound: u32 = 0,
    quit: bool = false,
    asked: bool = false,
    /// The worst any frame reported, and the first thing found off the screen.
    worst: kit.Report = .{},
    outside: ?kit.Name = null,
    /// Every layout a frame drew.
    drawn: std.EnumSet(kit.Name) = .initEmpty(),

    pub fn init(gpa: Allocator) !*Driver {
        const self = try gpa.create(Driver);
        errdefer gpa.destroy(self);
        self.* = .{
            .gpa = gpa,
            .os = try platform.os.Os.init(gpa, .{}),
            .schemas = .init(gpa, .default),
            .store = .init(gpa, .default),
            .diags = .init(gpa, .default),
            .assets = undefined,
            .bytes = undefined,
            .face = undefined,
            .strings = undefined,
            .map = undefined,
            .actions = undefined,
            .ctx = undefined,
            .menus = .init(gpa),
            .sizes = undefined,
            .arena = .init(gpa),
            .saver = .init(gpa),
        };
        self.assets = .init(gpa, self.os, &self.store, .{});
        try asset.schemas.registerAll(gpa, &self.schemas);
        try asset.ui_layout.registerAll(gpa, &self.schemas);
        try input.schemas.registerAll(gpa, &self.schemas);
        try self.assets.registerLoader(gpa, asset.font.fontLoader());
        for ([_][]const u8{ options.core_package, options.package }, [_][]const u8{ "foundry:core", "belfry:content" }, 0..) |path, name, i| {
            self.bytes[i] = try self.os.readFile(gpa, path, 16 << 20);
            const handle = try self.store.add(gpa, name, self.bytes[i], &self.schemas, &self.diags);
            if (i == 1) try self.assets.mount(gpa, handle, options.generated);
        }
        // The theme's own face at its own size, so that what fits here fits on screen.
        const font = try self.assets.acquire(gpa, .fromString("belfry:fonts.body"));
        self.face = .{ .assets = &self.assets, .face = .{ .font = font, .pixel_size = 14 } };
        self.strings = try locale.Strings.build(gpa, &self.store);
        self.choose("");
        self.map = try input.Map.build(gpa, &self.store);
        self.actions = .init(&self.map);
        self.ctx = .init(gpa, self.style());
        // The theme's own icons, as `app.UiTheme` makes them, so a layout that names one it lacks
        // is found here.
        const theme = self.store.lookup(.fromString("belfry:ui.theme")) orelse return error.TestUnexpectedResult;
        const list = (try theme.fields.listAt(theme.schema.fieldIndex("icons").?)).?;
        const icons = try self.arena.allocator().alloc(ui.SkinIcon, list.len);
        for (icons, 0..) |*icon, i| {
            const f = (try list.nestedAt(@intCast(i))).?;
            icon.* = .{ .name = (try f.stringAt(0)).?, .source = .{
                .image = .of(0),
                .x = @intCast((try f.intAt(1)).?),
                .y = @intCast((try f.intAt(2)).?),
                .w = @intCast((try f.intAt(3)).?),
                .h = @intCast((try f.intAt(4)).?),
            } };
        }
        self.ctx.skin = .{ .icons = icons };
        self.sizes = try prefs.windowSizes(self.arena.allocator(), &self.store);
        return self;
    }

    pub fn deinit(self: *Driver) void {
        const gpa = self.gpa;
        if (self.slots) |s| {
            self.saver.finish(s);
            s.deinit();
            gpa.destroy(s);
        }
        self.saver.deinit();
        self.menus.deinit(self.fake.textures());
        std.debug.assert(self.fake.made == self.fake.dropped);
        self.ctx.deinit();
        self.map.deinit(gpa);
        self.strings.deinit(gpa);
        self.arena.deinit();
        self.assets.deinit(gpa);
        self.store.deinit(gpa);
        for (self.bytes) |b| gpa.free(b);
        self.schemas.deinit(gpa);
        self.diags.deinit(gpa);
        self.os.deinit();
        gpa.destroy(self);
    }

    /// The theme's measures, which are what a layout is sized by. Its colours change nothing here.
    fn style(self: *const Driver) ui.Style {
        return .{
            .font = self.face.metrics(),
            .text_scale = 1,
            .line_height = 34,
            .padding = .init(14, 8),
            .spacing = 6,
            .text = .white,
            .text_dim = .white,
            .surface = .black,
            .control = .black,
            .control_hot = .black,
            .control_active = .black,
            .accent = .white,
        };
    }

    /// Slots and mods over `folder`.
    pub fn attach(self: *Driver, folder: *Folder, set: ?*app.ModSet) !void {
        self.folder = folder;
        if (self.slots == null) {
            self.slots = try self.gpa.create(app.Slots);
            self.slots.?.* = try app.Slots.init(self.gpa, folder.os, folder.data_dir, .{});
        }
        self.mods = set;
    }

    pub fn choose(self: *Driver, tag: []const u8) void {
        const wanted: []const []const u8 = if (tag.len == 0) &.{} else &.{tag};
        self.strings.choose(locale.Chain.negotiate(&self.strings, wanted));
        self.string_generation += 1;
    }

    pub fn view(self: *Driver, snapshot: *const platform.InputSnapshot) !menus_mod.View {
        const a = self.arena.allocator();
        const languages = try a.alloc([]const u8, self.strings.locales.len + 1);
        languages[0] = "System";
        for (self.strings.locales, languages[1..]) |l, *name| name.* = l.name;
        return .{
            .phase = self.phase,
            .size = self.size,
            .strings = &self.strings,
            .store = &self.store,
            .content_generation = 1,
            .string_generation = self.string_generation,
            .diags = &self.diags,
            .snapshot = snapshot,
            .map = &self.map,
            .device = self.device,
            .hud = self.hud,
            .place = .loft,
            .slots = self.slots,
            .saver = &self.saver,
            .textures = self.fake.textures(),
            .packages = self.packages,
            .mods = self.mods,
            .mods_dir = if (self.folder) |f| f.mods else "",
            .outputs = self.outputs,
            .output = self.output,
            .languages = languages,
            .language = self.language,
            .window_sizes = self.sizes,
            .window_size = self.window,
        };
    }

    /// One frame of the host's loop.
    pub fn step(self: *Driver, snapshot: platform.InputSnapshot, typed: []const platform.event.TextInput) !menus_mod.Command {
        var s = snapshot;
        s.mouse.position = self.pointer;
        self.frames += 1;
        self.ctx.style = self.style();
        if (controls.syncContexts(&self.actions, self.phase == .playing and !self.menus.questions.pending())) self.guard.arm(&self.map, &s);
        const frame = self.actions.evaluate(&s, .{});
        self.guard.update(frame);
        self.device.note(&s);
        if (self.slots) |slots| self.saver.update(slots, .{ .no_picture = .frame_failed });
        const in: ui.Input = .{
            .keys = s,
            .pointer = self.pointer,
            .wheel = s.mouse.wheel,
            .text = typed,
            .frame = self.frames,
            .nav = controls.menuNav(frame, &s, &self.guard, self.ctx.wantsKeyboard(), typed.len != 0),
        };
        const command = try self.menus.frame(&self.ctx, in, try self.view(&s));
        try self.inspect();
        self.last = command;
        try self.carryOut(command);
        return command;
    }

    fn carryOut(self: *Driver, command: menus_mod.Command) !void {
        switch (command) {
            .none, .options => {},
            .play, .restart, .resume_game => self.phase = .playing,
            .pause => self.phase = .paused,
            .to_title => self.phase = .title,
            .quit => self.quit = true,
            .save => |s| {
                const bytes = try self.folder.?.saveOf(self.packages);
                defer self.gpa.free(bytes);
                try self.saver.start(s.key, .{ .label = s.label, .place = "place.loft", .ticks_played = 60 * 60 * 75, .packages = self.packages }, bytes);
            },
            .load => |slot_key| {
                var slot = self.menus.saves.takeSlot() orelse return error.TestUnexpectedResult;
                defer slot.deinit();
                self.loaded = slot_key;
                self.phase = .playing;
            },
            .mods_applied => |a| self.applied = a,
            .questions_done => self.asked = true,
            .output => |at| self.output = at,
            .language => |at| {
                self.language = at;
                self.choose(if (at == 0) "" else self.strings.locales[at - 1].tag);
            },
            .window_size => |size| self.window = size,
            .rebind => |change| {
                var set = try change.over(self.gpa, &.empty);
                defer set.deinit(self.gpa);
                self.rebound += 1;
            },
        }
    }

    /// What the frame drew, held to the screen: nothing missing, unused or cut, and nothing that can
    /// be chosen or read below or beside the window.
    fn inspect(self: *Driver) !void {
        const r = self.menus.report;
        if (!r.clean() and self.worst.clean()) {
            self.worst = r;
            std.debug.print("belfry: {any} on layout {?t}, widest node '{s}', language {s}\n", .{ .{ r.missing, r.unused, r.overflowing }, r.layout, r.widest orelse "", if (self.strings.chain.pseudo) "pseudo" else "chosen" });
            for (self.ctx.list.commands.items) |c| switch (c) {
                .text => |text| if (std.mem.startsWith(u8, self.ctx.list.textOf(text.text), "@")) std.debug.print("belfry: unbound {s}\n", .{self.ctx.list.textOf(text.text)}),
                else => {},
            };
        }
        const name = self.current();
        self.drawn.insert(name);
        const all: Rect = .init(-0.5, -0.5, self.size.x + 1, self.size.y + 1);
        for (self.ctx.focusables.items) |f| {
            const b = f.bounds;
            if (b.x < all.x or b.y < all.y or b.x + b.w > all.x + all.w or b.y + b.h > all.y + all.h) try self.astray(name, b);
        }
        for (self.ctx.list.commands.items) |c| switch (c) {
            .text => |t| {
                const box = self.ctx.style.font.measureIn(self.ctx.list.textOf(t.text), t.scale, t.wrap);
                const b: Rect = .init(t.at.x, t.at.y, box.x, box.y);
                if (b.x < all.x or b.y < all.y or b.x + b.w > all.x + all.w or b.y + b.h > all.y + all.h) try self.astray(name, b);
            },
            else => {},
        };
    }

    fn astray(self: *Driver, name: kit.Name, at: Rect) !void {
        if (self.outside == null) std.debug.print("belfry: {t} draws at {any}, outside {any}\n", .{ name, at, self.size });
        self.outside = self.outside orelse name;
    }

    /// The layout the menus show now.
    pub fn current(self: *const Driver) kit.Name {
        return self.menus.current(self.phase);
    }

    // -- a pad --

    fn padSnapshot(button: ?Button) platform.InputSnapshot {
        var s: platform.InputSnapshot = .{};
        s.gamepads[0].connected = true;
        s.gamepads[0].handle = .{ .index = 0, .generation = 1 };
        if (button) |b| {
            s.gamepads[0].buttons_held.set(@intFromEnum(b));
            s.gamepads[0].buttons_pressed.set(@intFromEnum(b));
        }
        return s;
    }

    /// Presses `button` for a frame and lets it go for two: a screen a press opens is laid out by
    /// the first, and knows how many rows it has room for by the second.
    pub fn pad(self: *Driver, button: Button) !menus_mod.Command {
        const command = try self.step(padSnapshot(button), &.{});
        try self.wait(2);
        return command;
    }

    pub fn wait(self: *Driver, frames: usize) !void {
        for (0..frames) |_| _ = try self.step(padSnapshot(null), &.{});
    }

    /// The id of `node` on the screen that is up; `row` when it is in a repeat.
    pub fn idOf(self: *const Driver, node: []const u8, row: ?struct { []const u8, usize }) ui.Id {
        const seed: ui.Id = .ofContent(self.current().id());
        return if (row) |r| seed.child(r[0]).childIndex(r[1]).child(node) else seed.child(node);
    }

    pub fn boundsOf(self: *const Driver, id: ui.Id) ?Rect {
        for (self.ctx.focusables.items) |f| if (f.id == id) return f.bounds;
        return null;
    }

    /// Walks the focus to `id` with the pad's own arrows, and fails if they do not lead there.
    pub fn walk(self: *Driver, id: ui.Id) !void {
        var seen: [60]ui.Id = undefined;
        for (0..60) |n| {
            if (self.ctx.focus == id) return;
            // Somewhere it has been: a person who got nowhere by going up goes sideways.
            const again = std.mem.indexOfScalar(ui.Id, seen[0..n], self.ctx.focus) != null;
            seen[n] = self.ctx.focus;
            const to = self.boundsOf(id) orelse {
                std.debug.print("belfry: nothing to focus on {t}\n", .{self.current()});
                return error.TestUnexpectedResult;
            };
            const from = self.boundsOf(self.ctx.focus) orelse {
                _ = try self.pad(.dpad_down);
                continue;
            };
            const dx = (to.x + to.w / 2) - (from.x + from.w / 2);
            const dy = (to.y + to.h / 2) - (from.y + from.h / 2);
            const across = again or @abs(dy) < (from.h + to.h) / 2;
            const before = self.ctx.focus;
            _ = try self.pad(if (across) (if (dx > 0) .dpad_right else .dpad_left) else if (dy > 0) .dpad_down else .dpad_up);
            // A row that spans both columns can hold the focus against one arrow: try the other.
            if (self.ctx.focus == before) _ = try self.pad(if (dx > 0) .dpad_right else .dpad_left);
        }
        std.debug.print("belfry: the pad cannot reach {any} from {any} on {t}\n", .{ self.boundsOf(id), self.boundsOf(self.ctx.focus), self.current() });
        return error.TestUnexpectedResult;
    }

    /// Walks to `node` and presses the pad's south button.
    pub fn pick(self: *Driver, node: []const u8) !menus_mod.Command {
        try self.walk(self.idOf(node, null));
        return self.pad(.south);
    }

    pub fn pickRow(self: *Driver, repeat: []const u8, i: usize, node: []const u8) !menus_mod.Command {
        try self.walk(self.idOf(node, .{ repeat, i }));
        return self.pad(.south);
    }

    /// Answers the question that is open. The focus must be on No when it opens.
    pub fn answer(self: *Driver, yes: bool) !menus_mod.Command {
        const id: ui.Id = ui.Id.root.child("belfry").child("confirm");
        try std.testing.expect(self.ctx.isPopupOpen(id));
        try std.testing.expect(self.ctx.focus == id.child("no"));
        if (yes) try self.walk(id.child("yes"));
        return self.pad(.south);
    }

    // -- a mouse and a keyboard --

    /// Presses and lets go of the left button in the middle of `id`.
    pub fn click(self: *Driver, id: ui.Id) !menus_mod.Command {
        const b = self.boundsOf(id) orelse return error.TestUnexpectedResult;
        self.pointer = .init(b.x + b.w / 2, b.y + b.h / 2);
        defer self.pointer = .init(-1, -1);
        _ = try self.step(.{}, &.{});
        const left = @intFromEnum(platform.MouseButton.left);
        var down: platform.InputSnapshot = .{};
        down.mouse.buttons_held.set(left);
        down.mouse.buttons_pressed.set(left);
        const first = try self.step(down, &.{});
        var up: platform.InputSnapshot = .{};
        up.mouse.buttons_released.set(left);
        const command = try self.step(up, &.{});
        _ = try self.step(.{}, &.{});
        _ = try self.step(.{}, &.{});
        return if (command != .none) command else first;
    }

    pub fn key(self: *Driver, k: platform.Key, typed: []const u8) !menus_mod.Command {
        var s: platform.InputSnapshot = .{};
        platform.key.setKey(&s.keys_pressed, k, true);
        platform.key.setKey(&s.keys_held, k, true);
        const text = [_]platform.event.TextInput{platform.event.TextInput.fromSlice(typed).?};
        const command = try self.step(s, text[0..@intFromBool(typed.len != 0)]);
        _ = try self.step(.{}, &.{});
        return command;
    }

    /// Whether the last frame drew `words` somewhere, whole or within a line.
    pub fn shows(self: *const Driver, words: []const u8) bool {
        for (self.ctx.list.commands.items) |c| switch (c) {
            .text => |t| if (std.mem.indexOf(u8, self.ctx.list.textOf(t.text), words) != null) return true,
            else => {},
        };
        return false;
    }

    /// Nothing any frame drew was missing, unused, cut or off the screen.
    pub fn expectClean(self: *const Driver) !void {
        try std.testing.expect(self.worst.clean());
        try std.testing.expectEqual(null, self.outside);
        try std.testing.expectEqual(0, self.diags.count());
    }
};
