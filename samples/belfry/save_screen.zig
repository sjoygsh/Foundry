//! Saves: the screen over `app.Slots`, the pictures its rows show, what happens to a save made
//! with other mods, and the write of a new one.
//!
//! **The files are untrusted.** A slot that cannot be used is shown with its reason, and is never
//! deleted but by the player's own yes. A save is loaded only after its own package set, not its
//! header's, has been compared with what is running.
const std = @import("std");
const app = @import("app");
const asset = @import("asset");
const core = @import("core");
const data = @import("data");
const locale = @import("locale");
const render2d = @import("render2d");
const render3d = @import("render3d");
const scene = @import("scene");
const ui = @import("ui");
const kit = @import("kit.zig");
const text_mod = @import("text.zig");
const Env = kit.Env;
const Place = text_mod.Place;

const Allocator = std.mem.Allocator;
const saves = app.saves;
const log = core.log.scoped(.belfry);
pub const Package = data.package_set.Package;

/// The slots a player saves into, beside the autosave. A save under a later key, copied in from
/// elsewhere, is listed and loaded like any other.
pub const player_slots = 8;

/// The size a save's picture is asked for (`second3d.md` §8).
pub const picture_width = 320;
pub const picture_height = 180;

// -- writing ---------------------------------------------------------------------------

/// One save on its way to disk: it waits for the frame's picture, then for the write.
///
/// The host gives it the world's bytes, asks the renderer for a picture, and hands each frame's
/// `takeCapture` answer to `update`. A picture that does not come does not cost the save.
pub const Saver = struct {
    gpa: Allocator,
    waiting: ?Waiting = null,
    tickets: [saves.max_writes]saves.Ticket = undefined,
    ticket_count: usize = 0,
    /// Moves when a write starts or settles, so a screen lists the slots again.
    generation: u64 = 0,
    /// How the last write ended: null for well, or a string key.
    failure: ?[]const u8 = null,
    settled: bool = false,

    /// Frames to wait for a picture, as while the window is hidden and nothing is drawn.
    const patience = 60;

    const Waiting = struct {
        arena: std.heap.ArenaAllocator,
        key: u32,
        details: saves.Details,
        save: []const u8,
        frames: u32 = 0,
    };

    pub fn init(gpa: Allocator) Saver {
        return .{ .gpa = gpa };
    }

    /// A save still waiting for its picture is dropped: call `finish` first.
    pub fn deinit(self: *Saver) void {
        if (self.waiting) |*w| w.arena.deinit();
        self.* = undefined;
    }

    /// Copies everything it is given. One save waits at a time, for the few frames a picture takes.
    pub fn start(self: *Saver, key: u32, details: saves.Details, save: []const u8) (error{Busy} || Allocator.Error)!void {
        if (self.waiting != null) return error.Busy;
        var arena: std.heap.ArenaAllocator = .init(self.gpa);
        errdefer arena.deinit();
        const a = arena.allocator();
        const packages = try a.dupe(Package, details.packages);
        for (packages) |*p| p.name = try a.dupe(u8, p.name);
        const kept: saves.Details = .{
            .label = try a.dupe(u8, details.label),
            .place = try a.dupe(u8, details.place),
            .ticks_played = details.ticks_played,
            .packages = packages,
        };
        const bytes = try a.dupe(u8, save);
        self.waiting = .{ .arena = arena, .key = key, .details = kept, .save = bytes };
        self.failure = null;
        self.settled = false;
    }

    /// Whether the host should take a capture for this save this frame.
    pub fn wantsPicture(self: *const Saver) bool {
        return self.waiting != null;
    }

    /// Whether a save is under way: the HUD's mark.
    pub fn busy(self: *const Saver) bool {
        return self.waiting != null or self.ticket_count != 0;
    }

    /// Once a frame. `capture` is borrowed: the host frees its picture after.
    pub fn update(self: *Saver, slots: *app.Slots, capture: render3d.Capture) void {
        if (self.waiting) |*w| switch (capture) {
            .picture => |p| self.write(slots, .{ .width = p.image.width, .height = p.image.height, .pixels = p.image.pixels }),
            .no_picture => |why| {
                log.info("this save has no picture ({t})", .{why});
                self.write(slots, null);
            },
            .idle, .pending => {
                w.frames += 1;
                if (w.frames >= patience) self.write(slots, null);
            },
        };
        slots.update();
        var i: usize = 0;
        while (i < self.ticket_count) {
            switch (slots.poll(self.tickets[i])) {
                .saving => {
                    i += 1;
                    continue;
                },
                .done, .unknown => self.settle(null),
                .failed => |err| {
                    log.warn("a save could not be written ({t})", .{err});
                    self.settle(errorKey(err));
                },
            }
            self.ticket_count -= 1;
            self.tickets[i] = self.tickets[self.ticket_count];
        }
    }

    /// On the way out: a save still waiting for its picture is written without one, and every write
    /// ends. The player asked for it.
    pub fn finish(self: *Saver, slots: *app.Slots) void {
        if (self.waiting != null) self.write(slots, null);
        slots.finishWrites();
        self.update(slots, .idle);
    }

    fn write(self: *Saver, slots: *app.Slots, picture: ?saves.Picture) void {
        var w = self.waiting.?;
        defer w.arena.deinit();
        self.waiting = null;
        self.generation += 1;
        if (self.ticket_count == self.tickets.len) return self.settle(errorKey(error.Busy));
        const ticket = slots.begin(w.key, w.details, picture, w.save) catch |err| {
            log.warn("slot {d} could not be saved ({t})", .{ w.key, err });
            return self.settle(errorKey(err));
        };
        self.tickets[self.ticket_count] = ticket;
        self.ticket_count += 1;
    }

    fn settle(self: *Saver, failure: ?[]const u8) void {
        self.failure = failure;
        self.settled = true;
        self.generation += 1;
    }
};

/// What a player reads for a write that failed.
pub fn errorKey(err: anyerror) []const u8 {
    return switch (err) {
        error.ReadOnly => "save_error.read_only",
        error.DiskFull => "save_error.disk_full",
        error.Unwritable => "save_error.denied",
        error.Busy => "save_error.busy",
        error.InvalidDetails => "save_error.name",
        error.Unusable => "save_error.unusable",
        error.Absent => "save_error.absent",
        else => "save_error.failed",
    };
}

// -- pictures --------------------------------------------------------------------------

/// Where a slot's picture becomes a texture. An interface so that a test makes none.
pub const Textures = struct {
    context: *anyopaque,
    make: *const fn (context: *anyopaque, image: asset.Image) ?render2d.TextureHandle,
    drop: *const fn (context: *anyopaque, texture: render2d.TextureHandle) void,

    pub fn of(renderer: *render2d.Renderer) Textures {
        const S = struct {
            fn make(context: *anyopaque, image: asset.Image) ?render2d.TextureHandle {
                const r: *render2d.Renderer = @ptrCast(@alignCast(context));
                return r.createTexture(image, .{}) catch |err| {
                    log.warn("a save's picture could not be shown ({t})", .{err});
                    return null;
                };
            }
            fn drop(context: *anyopaque, texture: render2d.TextureHandle) void {
                const r: *render2d.Renderer = @ptrCast(@alignCast(context));
                r.destroyTexture(texture);
            }
        };
        return .{ .context = renderer, .make = S.make, .drop = S.drop };
    }
};

/// The pictures of the rows on screen, read one a frame as they are first shown, and no more than
/// `capacity` kept.
pub const Pictures = struct {
    entries: [capacity]Entry = @splat(.{}),
    frame: u64 = 1,
    wanted: ?Want = null,

    /// More rows than a window shows.
    pub const capacity = 12;

    const Want = struct { key: u32, stamp: i64 };
    const Entry = struct {
        /// The slot and the write this is of, or null when the entry is free.
        of: ?Want = null,
        /// Null when the slot's picture could not be read or shown, so it is not tried each frame.
        texture: ?render2d.TextureHandle = null,
        width: u32 = 0,
        height: u32 = 0,
        used: u64 = 0,
    };

    pub fn deinit(self: *Pictures, textures: ?Textures) void {
        if (textures) |t| for (self.entries) |e| if (e.texture) |texture| t.drop(t.context, texture);
        self.* = .{};
    }

    /// The table a frame's draw list indexes: the theme's atlas, then these.
    pub fn table(self: *const Pictures, atlas: render2d.TextureHandle) [capacity + 1]render2d.TextureHandle {
        var out: [capacity + 1]render2d.TextureHandle = @splat(atlas);
        for (self.entries, out[1..]) |e, *slot| if (e.texture) |texture| {
            slot.* = texture;
        };
        return out;
    }

    /// The picture of slot `key` as written at `stamp`, or null while it is not here: the row shows
    /// the theme's `no_picture`.
    pub fn source(self: *Pictures, key: u32, stamp: i64) ?ui.ImageSource {
        for (&self.entries, 1..) |*e, i| {
            const have = e.of orelse continue;
            if (have.key != key or have.stamp != stamp) continue;
            e.used = self.frame;
            if (e.texture == null) return null;
            return .{ .image = .of(@intCast(i)), .x = 0, .y = 0, .w = e.width, .h = e.height };
        }
        if (self.wanted == null) self.wanted = .{ .key = key, .stamp = stamp };
        return null;
    }

    /// Before a frame is described: reads the one picture the last frame missed first.
    pub fn update(self: *Pictures, gpa: Allocator, slots: *app.Slots, textures: ?Textures) void {
        self.frame += 1;
        const want = self.wanted orelse return;
        self.wanted = null;
        const t = textures orelse return;
        var oldest: ?*Entry = null;
        for (&self.entries) |*e| {
            // One the last frame drew is on screen still: a page never shows more than this holds.
            if (e.of != null and e.used + 1 >= self.frame) continue;
            if (oldest == null or e.used < oldest.?.used or e.of == null) oldest = e;
            if (e.of == null) break;
        }
        const entry = oldest orelse return;
        if (entry.texture) |old| t.drop(t.context, old);
        entry.* = .{ .of = want, .used = self.frame };
        var stored = slots.readPicture(gpa, want.key) catch |err| {
            log.warn("slot {d}'s picture could not be read ({t})", .{ want.key, err });
            return;
        } orelse return;
        defer stored.deinit();
        const p = stored.picture;
        // `app.Slots` has bounded it and checked its bytes against its size.
        entry.texture = t.make(t.context, .{ .width = p.width, .height = p.height, .pixels = @constCast(p.pixels) });
        entry.width = p.width;
        entry.height = p.height;
    }
};

// -- the screen ------------------------------------------------------------------------

/// What the screen is given each frame.
pub const View = struct {
    slots: ?*app.Slots,
    saver: ?*const Saver = null,
    /// A game is being played: it can be saved, and a load would lose it.
    in_game: bool,
    /// Where the keeper is, for a new save's name.
    place: Place = .unknown,
    /// The packages loaded now, in load order, as the host writes them into a save.
    packages: []const Package = &.{},
    mods: ?*app.ModSet = null,
    /// Shown to a player whose mod is not installed. Never logged: it often holds their name.
    mods_dir: []const u8 = "",
};

pub const Event = union(enum) {
    none,
    back,
    save: Save,
    /// `takeSlot` has the save, already read.
    load: u32,
    /// The save's mods are the next start's: note both, and `quit` when it follows.
    mods_applied: Applied,
    quit,
};

/// The label is the screen's, and stands until its next frame.
pub const Save = struct { key: u32, label: []const u8 };
pub const Applied = struct { profile: u32, slot: ?u32 = null };

const Row = struct {
    key: u32,
    kind: enum { saving, usable, unusable, empty },
    problem: ?saves.Problem = null,
};

const Question = union(enum) { overwrite: u32, replace: u32, delete: u32, load: u32 };

/// A save read whole, waiting for the player to say how to load it.
const Opened = struct {
    key: u32,
    slot: saves.Slot,
    packages: scene.save.SavedPackages,
    arena: std.heap.ArenaAllocator,
    report: scene.PackageReport,

    fn deinit(self: *Opened) void {
        self.arena.deinit();
        self.packages.deinit();
        self.slot.deinit();
    }
};

pub const SaveScreen = struct {
    gpa: Allocator,
    page: enum { list, rename, other, next } = .list,
    listing: ?saves.Listing = null,
    /// The saver's generation the listing was made at.
    seen: u64 = 0,
    rows: [saves.max_slots]Row = undefined,
    row_count: usize = 0,
    list: kit.List = .{},
    selected: ?u32 = null,
    question: ?Question = null,
    confirm: kit.Confirm = .{},
    edit: kit.NameEdit = .{},
    /// A string key, for the line under the list.
    note: ?[]const u8 = null,
    opened: ?Opened = null,
    ready: ?saves.Slot = null,
    lines: kit.Lines = .{},
    profile_name: [app.profiles.max_name_bytes]u8 = undefined,
    profile_len: usize = 0,
    pictures: Pictures = .{},
    label: [saves.max_label_bytes]u8 = undefined,
    /// A node to give the focus to after the next frame's run.
    focus: ?[]const u8 = null,

    pub fn init(gpa: Allocator) SaveScreen {
        return .{ .gpa = gpa };
    }

    /// `textures` is what the pictures were made with.
    pub fn deinit(self: *SaveScreen, textures: ?Textures) void {
        self.pictures.deinit(textures);
        self.drop();
        if (self.ready) |*slot| slot.deinit();
        if (self.listing) |*l| l.deinit();
        self.* = undefined;
    }

    fn drop(self: *SaveScreen) void {
        if (self.opened) |*o| o.deinit();
        self.opened = null;
    }

    /// The save a `load` event named. The caller's to free; null once taken.
    pub fn takeSlot(self: *SaveScreen) ?saves.Slot {
        defer self.ready = null;
        return self.ready;
    }

    /// The player came to this screen.
    pub fn enter(self: *SaveScreen, view: View) Allocator.Error!void {
        self.page = .list;
        self.note = null;
        self.question = null;
        self.list = .{ .page = self.list.page };
        self.selected = null;
        try self.refresh(view);
        if (self.row_count != 0) self.selected = self.rows[0].key else self.focus = "back";
    }

    /// Lists the slots again. Reads each file's front, never a world.
    pub fn refresh(self: *SaveScreen, view: View) Allocator.Error!void {
        const slots = view.slots orelse {
            self.row_count = 0;
            return;
        };
        const found = try slots.list(self.gpa);
        if (self.listing) |*l| l.deinit();
        self.listing = found;
        if (view.saver) |s| self.seen = s.generation;
        self.arrange(view.in_game);
    }

    /// Lists again when a save has started or ended since.
    pub fn follow(self: *SaveScreen, view: View) Allocator.Error!void {
        const saver = view.saver orelse return;
        if (saver.generation == self.seen and self.listing != null) return;
        try self.refresh(view);
        if (saver.settled) self.note = saver.failure orelse "saves.saved";
    }

    /// Newest first; then what cannot be used, with its reason; then, for saving, what is empty.
    fn arrange(self: *SaveScreen, with_empty: bool) void {
        const entries = self.listing.?.entries;
        var n: usize = 0;
        for (entries) |e| {
            self.rows[n] = .{ .key = e.key, .kind = if (e.saving) .saving else if (e.problem != null) .unusable else .usable, .problem = e.problem };
            n += 1;
        }
        std.sort.insertion(Row, self.rows[0..n], &self.listing.?, newerFirst);
        if (with_empty) for (1..player_slots + 1) |key| {
            if (self.listing.?.find(@intCast(key)) != null) continue;
            self.rows[n] = .{ .key = @intCast(key), .kind = .empty };
            n += 1;
        };
        self.row_count = n;
    }

    fn newerFirst(listing: *const saves.Listing, a: Row, b: Row) bool {
        if (a.kind != b.kind) return @intFromEnum(a.kind) < @intFromEnum(b.kind);
        const x = listing.find(a.key).?.header.saved_at_ns;
        const y = listing.find(b.key).?.header.saved_at_ns;
        return if (x != y) x > y else a.key < b.key;
    }

    /// The newest save that can be loaded, for Continue and for the end screen's offer.
    pub fn latest(self: *const SaveScreen) ?u32 {
        const listing = if (self.listing) |*l| l else return null;
        var best: ?*const saves.Entry = null;
        for (listing.entries) |*e| {
            if (e.saving or e.problem != null) continue;
            if (best == null or e.header.saved_at_ns > best.?.header.saved_at_ns) best = e;
        }
        return if (best) |e| e.key else null;
    }

    pub fn rowOf(self: *const SaveScreen, key: u32) ?usize {
        for (self.rows[0..self.row_count], 0..) |r, i| if (r.key == key) return i;
        return null;
    }

    fn header(self: *const SaveScreen, key: u32) saves.Header {
        const listing = if (self.listing) |*l| l else return .{};
        return if (listing.find(key)) |e| e.header else .{};
    }

    /// Reads slot `key` and compares the mods it was made with against those running. `load` when
    /// they are the same; otherwise the screen asks, and this answers `none`.
    pub fn open(self: *SaveScreen, view: View, key: u32) Allocator.Error!Event {
        self.drop();
        // Asked again from the question about another save: that question is gone with it.
        self.page = .list;
        const slots = view.slots orelse return .none;
        var slot = slots.read(self.gpa, key) catch |err| {
            if (err == error.OutOfMemory) return error.OutOfMemory;
            log.warn("slot {d} could not be read ({t})", .{ key, err });
            return self.refused(view, if (saves.problemOf(err)) |p| problemKey(p) else "save_error.absent");
        };
        // The save's own set, which `scene` validates, and not the header's copy of it.
        var packages = scene.save.readPackages(self.gpa, slot.save, .default) catch |err| {
            slot.deinit();
            if (err == error.OutOfMemory) return error.OutOfMemory;
            log.warn("slot {d}'s save is refused ({t})", .{ key, err });
            return self.refused(view, "slot.save_damaged");
        };
        errdefer slot.deinit();
        errdefer packages.deinit();
        var arena: std.heap.ArenaAllocator = .init(self.gpa);
        errdefer arena.deinit();
        const saved: scene.save.Saved = .{ .arena = undefined, .packages = packages.packages };
        const report = try scene.save.compare(arena.allocator(), &saved, view.packages);
        self.opened = .{ .key = key, .slot = slot, .packages = packages, .arena = arena, .report = report };
        if (report.same()) return self.accept();
        self.page = .other;
        self.lines = .{};
        self.note = null;
        return .none;
    }

    fn refused(self: *SaveScreen, view: View, key: []const u8) Allocator.Error!Event {
        try self.refresh(view);
        self.note = key;
        return .none;
    }

    /// Hands the opened save over.
    fn accept(self: *SaveScreen) Event {
        const o = &self.opened.?;
        if (self.ready) |*old| old.deinit();
        self.ready = o.slot;
        const key = o.key;
        o.arena.deinit();
        o.packages.deinit();
        self.opened = null;
        self.page = .list;
        return .{ .load = key };
    }

    pub fn frame(self: *SaveScreen, env: *const Env, view: View) Allocator.Error!Event {
        try self.follow(view);
        return switch (self.page) {
            .list => self.listFrame(env, view),
            .rename => self.renameFrame(env, view),
            .other => self.otherFrame(env, view),
            .next => self.nextFrame(env),
        };
    }

    /// Back, once the kernel had nothing of its own to close.
    pub fn back(self: *SaveScreen) Event {
        switch (self.page) {
            .list => return .back,
            .rename => {
                self.page = .list;
                self.focus = "rename";
            },
            .other, .next => {
                self.drop();
                self.page = .list;
                self.note = null;
            },
        }
        return .none;
    }

    // -- the list --

    fn listFrame(self: *SaveScreen, env: *const Env, view: View) Allocator.Error!Event {
        const t = env.t;
        var s = try env.open(.saves) orelse return .none;
        const total = self.row_count;
        // What is under the pointer is known from the last frame's layout, like `page` itself.
        const wide = @min(env.size.x, 1120) - 40;
        const list_width = wide - 20 - 340;
        const left = (env.size.x - wide) / 2;
        self.list.steer(env, &s, .init(left, 0, list_width, env.size.y), "rows", "slot", total);
        const n = self.list.shown(total);
        for (self.rows[self.list.first..][0..n], 0..) |row, i| {
            if (env.ctx.isFocused(kit.rowId(&s, "rows", i, "slot"))) self.selected = row.key;
        }

        try s.text("heading", try t.word(if (view.in_game) "saves.heading_save" else "saves.heading_load"));
        s.visible("none", total == 0);
        s.count("rows", n);
        s.visible("rows", n != 0);
        const pad = env.ctx.style.padding.x * 2;
        const words_width = list_width - 112 - 10;
        for (self.rows[self.list.first..][0..n], 0..) |row, i| {
            try s.textAt("slot_name", i, try env.fit(try self.nameOf(t, row), words_width - pad));
            try s.textAt("slot_line", i, try env.fit(try self.lineOf(t, row), words_width));
            if (self.pictureOf(row)) |source| try s.imageAt("thumb", i, source);
        }
        const more = try kit.range(t, &self.list, total);
        s.visible("more", more != null);
        if (more) |words| try s.text("more", words);

        const chosen: ?Row = if (self.selected) |key| if (self.rowOf(key)) |i| self.rows[i] else null else null;
        try self.bindSide(env, &s, view, chosen);
        s.visible("note", self.note != null);
        if (self.note) |key| try s.text("note", try t.word(key));

        const focus = self.focus;
        self.focus = null;
        try env.run(.saves, &s, focus);
        self.list.measure(&s, "list", "rows", "row", env.ctx.style.line_height, 6);

        if (s.clicked("slot")) if (s.item("slot")) |i| if (i < n) {
            const row = self.rows[self.list.first + i];
            self.selected = row.key;
            self.note = null;
            // On to what can be done with it, so a pad need not cross the list to get there.
            self.focus = switch (row.kind) {
                .usable => if (view.in_game and row.key != saves.autosave_key) "save_here" else "load",
                .unusable => "delete",
                .empty => "save_here",
                .saving => null,
            };
        };
        if (chosen) |row| {
            if (s.clicked("load")) {
                if (!view.in_game) return self.open(view, row.key);
                self.question = .{ .load = row.key };
            }
            if (s.clicked("save_here")) switch (row.kind) {
                .empty => return self.save(t, view, row.key),
                .usable => self.question = .{ .overwrite = row.key },
                .unusable => self.question = .{ .replace = row.key },
                .saving => {},
            };
            if (s.clicked("rename")) {
                self.edit = .begin("rename.heading_save", self.header(row.key).details.label, saves.max_label_bytes);
                self.page = .rename;
            }
            if (s.clicked("delete")) self.question = .{ .delete = row.key };
        }
        if (self.question) |q| return self.ask(env, view, q);
        return if (s.clicked("back")) .back else .none;
    }

    /// The right-hand side: what is chosen, and what can be done with it.
    fn bindSide(self: *SaveScreen, env: *const Env, s: *ui.Screen, view: View, chosen: ?Row) Allocator.Error!void {
        const t = env.t;
        const pad = env.ctx.style.padding.x * 2;
        inline for (.{ "picture", "chosen" }) |node| s.visible(node, chosen != null);
        const row = chosen orelse {
            inline for (.{ "chosen_line", "problem", "load", "save_here", "rename", "delete" }) |node| s.visible(node, false);
            return;
        };
        try s.text("chosen", try env.fit(try self.nameOf(t, row), 340 - pad));
        if (self.pictureOf(row)) |source| try s.image("picture", source);
        const mods = if (row.kind == .usable) try self.modsOf(t, view, row.key) else null;
        s.visible("chosen_line", mods != null);
        if (mods) |words| try s.text("chosen_line", words);
        s.visible("problem", row.problem != null);
        if (row.problem) |p| try s.text("problem", try t.word(problemKey(p)));
        // What cannot be done is left out, not dimmed: a dimmed button cannot take the focus, and a
        // pad's down would step past the hole into the list.
        s.visible("load", row.kind == .usable);
        // The autosave is the belfry's to write, and to name.
        const own = row.key != saves.autosave_key;
        s.visible("save_here", view.in_game and own and row.kind != .saving);
        s.visible("rename", row.kind == .usable and own);
        s.visible("delete", row.kind == .usable or row.kind == .unusable);
    }

    fn ask(self: *SaveScreen, env: *const Env, view: View, q: Question) Allocator.Error!Event {
        const t = env.t;
        const key, const words = switch (q) {
            .load => |key| .{ key, "confirm.load" },
            .replace => |key| .{ key, "confirm.replace" },
            .overwrite => |key| .{ key, "confirm.overwrite" },
            .delete => |key| .{ key, "confirm.delete_save" },
        };
        const i = self.rowOf(key) orelse {
            // Gone from the list while it was asked about.
            self.question = null;
            return .none;
        };
        const name = try env.fit(try self.nameOf(t, self.rows[i]), 420);
        const yes = try self.confirm.ask(env, try t.with(words, switch (q) {
            .overwrite, .delete => &.{.string("name", name)},
            else => &.{},
        })) orelse return .none;
        self.question = null;
        if (!yes) return .none;
        const slots = view.slots orelse return .none;
        switch (q) {
            .load => return self.open(view, key),
            .overwrite => return self.save(t, view, key),
            .replace, .delete => {
                slots.remove(key) catch |err| {
                    log.warn("slot {d} could not be deleted ({t})", .{ key, err });
                    self.note = errorKey(err);
                    return .none;
                };
                // Slots are not listed again before the save starts, so the row reads as empty.
                try self.refresh(view);
                if (q == .replace) return self.save(t, view, key);
                self.note = "saves.deleted";
                if (self.row_count == 0) {
                    self.selected = null;
                    self.focus = "back";
                } else {
                    const at = @min(i, self.row_count - 1);
                    self.selected = self.rows[at].key;
                    self.list.reveal(at);
                    self.focus = "slot";
                }
            },
        }
        return .none;
    }

    /// Saves into `key` under the name it has, or a new one from where the keeper is.
    fn save(self: *SaveScreen, t: text_mod.Text, view: View, key: u32) Allocator.Error!Event {
        const old = self.header(key).details.label;
        const label = if (old.len != 0) old else try t.with("saves.default_name", &.{
            .string("place", try t.word(view.place.key())),
            .int("number", key),
        });
        const kept = text_mod.cut(label, self.label.len);
        @memcpy(self.label[0..kept.len], kept);
        self.note = null;
        self.selected = key;
        self.focus = "back";
        return .{ .save = .{ .key = key, .label = self.label[0..kept.len] } };
    }

    /// Shown on the list when the host could not make the save at all.
    pub fn failed(self: *SaveScreen, err: anyerror) void {
        self.note = errorKey(err);
    }

    fn nameOf(self: *const SaveScreen, t: text_mod.Text, row: Row) Allocator.Error![]const u8 {
        if (row.key == saves.autosave_key) return t.word("saves.autosave");
        if (row.kind == .empty) return t.word("saves.empty");
        const label = self.header(row.key).details.label;
        if (label.len != 0) return label;
        return t.with("saves.unnamed", &.{.int("number", row.key)});
    }

    fn lineOf(self: *const SaveScreen, t: text_mod.Text, row: Row) Allocator.Error![]const u8 {
        switch (row.kind) {
            .empty => return "",
            .saving => return t.word("saves.saving"),
            .unusable => return t.word(problemKey(row.problem.?)),
            .usable => {},
        }
        const d = self.header(row.key).details;
        var count: i64 = 0;
        for (d.packages) |p| count += @intFromBool(p.loaded and !kit.isBase(p.id));
        return t.with("saves.line", &.{
            .string("place", try t.word(Place.fromKey(d.place).key())),
            .string("time", try text_mod.played(t, d.ticks_played)),
            .string("mods", if (count == 0) try t.word("saves.no_mods") else try t.with("saves.mods", &.{.int("count", count)})),
        });
    }

    /// The mods a save says it was made with, by name, the first few of them.
    fn modsOf(self: *const SaveScreen, t: text_mod.Text, view: View, key: u32) Allocator.Error!?[]const u8 {
        var names: std.ArrayList(u8) = .empty;
        var shown: usize = 0;
        var rest: i64 = 0;
        for (self.header(key).details.packages) |p| {
            if (!p.loaded or kit.isBase(p.id)) continue;
            if (shown == 3) {
                rest += 1;
                continue;
            }
            if (shown != 0) try names.appendSlice(t.arena, ", ");
            try names.appendSlice(t.arena, text_mod.cut(kit.modName(view.mods, p.id, p.name), 60));
            shown += 1;
        }
        if (shown == 0) return null;
        const all = if (rest == 0) names.items else try t.with("saves.and_more", &.{ .string("names", names.items), .int("count", rest) });
        return try t.with("saves.mods_named", &.{.string("names", all)});
    }

    fn pictureOf(self: *SaveScreen, row: Row) ?ui.ImageSource {
        if (row.kind != .usable) return null;
        const h = self.header(row.key);
        if (h.picture_width == 0) return null;
        return self.pictures.source(row.key, h.saved_at_ns);
    }

    // -- its name --

    fn renameFrame(self: *SaveScreen, env: *const Env, view: View) Allocator.Error!Event {
        switch (try self.edit.frame(env)) {
            .editing => {},
            .back => return self.back(),
            .done => {
                const name = self.edit.name();
                const key = self.selected orelse return self.back();
                if (name.len == 0 or !saves.validLabel(name)) {
                    self.edit.note = "save_error.name";
                    return .none;
                }
                view.slots.?.rename(key, name) catch |err| {
                    log.warn("slot {d} could not be renamed ({t})", .{ key, err });
                    self.edit.note = errorKey(err);
                    return .none;
                };
                try self.refresh(view);
                return self.back();
            },
        }
        return .none;
    }

    // -- a save made with other mods --

    fn otherFrame(self: *SaveScreen, env: *const Env, view: View) Allocator.Error!Event {
        const t = env.t;
        const o = &self.opened.?;
        var s = try env.open(.other_mods) orelse return .none;
        var absent: i64 = 0;
        const lines = try self.differences(t, view, o.report, &absent);
        try self.lines.bind(env, &s, lines, 860 - 40);
        s.visible("folder", absent != 0 and view.mods_dir.len != 0);
        if (absent != 0 and view.mods_dir.len != 0) try s.text("folder", try t.with("other.folder", &.{
            .int("count", absent),
            .string("folder", view.mods_dir),
        }));
        // Only when a profile of the save's mods would differ from what runs now.
        const helps = o.report.missing.len != 0 or o.report.added.len != 0 or o.report.reordered;
        s.visible("with_mods", view.mods != null and helps);
        s.visible("note", self.note != null);
        if (self.note) |key| try s.text("note", try t.word(key));
        const focus = self.focus;
        self.focus = null;
        try env.run(.other_mods, &s, focus);
        self.lines.finish(&s, lines.len);
        if (s.clicked("load_anyway")) return self.accept();
        if (s.clicked("with_mods")) return self.withMods(t, view.mods.?);
        if (s.clicked("back")) return self.back();
        return .none;
    }

    fn differences(self: *const SaveScreen, t: text_mod.Text, view: View, r: scene.PackageReport, absent: *i64) Allocator.Error![]const []const u8 {
        _ = self;
        var out: std.ArrayList([]const u8) = .empty;
        const a = t.arena;
        if (!r.known) try out.append(a, try t.word("other.unknown"));
        for (r.missing) |m| {
            const here = if (view.mods) |set| isInstalled(set, m.package.id) else false;
            absent.* += @intFromBool(!here);
            try out.append(a, try line(t, view, if (here) "other.missing" else "other.not_installed", m.package));
        }
        for (r.changed) |c| try out.append(a, try t.with("other.changed", &.{
            .string("name", kit.modName(view.mods, c.package.id, c.package.name)),
            .int("now", c.package.version),
            .int("saved", c.saved_version),
        }));
        for (r.added) |p| try out.append(a, try line(t, view, "other.added", p));
        for (r.carried) |p| try out.append(a, try line(t, view, "other.carried", p));
        if (r.reordered) try out.append(a, try t.word("other.reordered"));
        return out.items;
    }

    fn line(t: text_mod.Text, view: View, key: []const u8, p: Package) Allocator.Error![]const u8 {
        // Cut, so that a long ID leaves room for what is said about it.
        return t.with(key, &.{ .string("name", text_mod.cut(kit.modName(view.mods, p.id, p.name), 60)), .int("version", p.version) });
    }

    /// A profile of the save's mods, in its order, applied for the next start. Consents and answers
    /// are the player's own and never the save's (ADR-0114).
    fn withMods(self: *SaveScreen, t: text_mod.Text, mods: *app.ModSet) Allocator.Error!Event {
        const o = &self.opened.?;
        const key = self.profileFor(t, mods, o) catch |err| {
            if (err == error.OutOfMemory) return error.OutOfMemory;
            log.warn("a profile of the save's mods could not be made ({t})", .{err});
            self.note = modsErrorKey(err);
            return .none;
        };
        const slot = o.key;
        self.drop();
        self.note = null;
        self.page = .next;
        return .{ .mods_applied = .{ .profile = key, .slot = slot } };
    }

    fn profileFor(self: *SaveScreen, t: text_mod.Text, mods: *app.ModSet, o: *const Opened) !u32 {
        var spelled: std.ArrayList([]const u8) = .empty;
        // The save's own list, and not the mods it carries storage for without having run them.
        for (o.packages.packages orelse &.{}) |p| if (p.loaded) try spelled.append(t.arena, p.name);
        const label = o.slot.header.details.label;
        const shown = if (label.len != 0) label else if (o.key == saves.autosave_key) try t.word("saves.autosave") else try t.with("saves.unnamed", &.{.int("number", o.key)});
        const name = text_mod.cut(try t.with("other.profile", &.{.string("name", shown)}), self.profile_name.len);
        const key = try mods.createProfileFrom(name, spelled.items);
        try mods.selectProfile(key);
        try mods.apply();
        @memcpy(self.profile_name[0..name.len], name);
        self.profile_len = name.len;
        return key;
    }

    fn nextFrame(self: *SaveScreen, env: *const Env) Allocator.Error!Event {
        var s = try env.open(.next_start) orelse return .none;
        try s.text("words", try env.t.with("next.words", &.{.string("profile", self.profile_name[0..self.profile_len])}));
        try env.run(.next_start, &s, null);
        if (s.clicked("quit_now")) return .quit;
        return if (s.clicked("later")) self.back() else .none;
    }
};

fn isInstalled(set: *const app.ModSet, id: core.ContentId) bool {
    for (set.installed()) |*i| if (i.candidate.manifest.id.eql(id)) return true;
    return false;
}

fn problemKey(p: saves.Problem) []const u8 {
    return switch (p) {
        inline else => |tag| "slot." ++ @tagName(tag),
    };
}

/// What a player reads when a profile could not be made, changed or written.
pub fn modsErrorKey(err: anyerror) []const u8 {
    return switch (err) {
        error.InvalidName => "mods_error.name",
        error.SelectionFull => "mods_error.full",
        error.TooManyProfiles => "mods_error.too_many",
        error.ProfileInUse => "mods_error.in_use",
        error.ProfileUnreadable, error.UnknownProfile, error.OtherBuild, error.InvalidId => "mods_error.unusable",
        else => "mods_error.failed",
    };
}
