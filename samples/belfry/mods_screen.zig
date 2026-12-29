//! Mods, on `app.ModSet` directly: profiles, what is on and in which order, who overrides whom,
//! what is wrong, and what each mod may do.
//!
//! **Nothing here changes the game that is running** (ADR-0040): edits are pending, Apply writes
//! them, and they count from the next start, which the screen says. Consent to native code is the
//! host's alone and is never in the public table, so this screen is the belfry's and not a mod's.
const std = @import("std");
const app = @import("app");
const core = @import("core");
const mod = @import("mod");
const ui = @import("ui");
const kit = @import("kit.zig");
const text_mod = @import("text.zig");
const save_screen = @import("save_screen.zig");
const Env = kit.Env;
const Text = text_mod.Text;

const Allocator = std.mem.Allocator;
const ContentId = core.ContentId;
const log = core.log.scoped(.belfry);
const errorKey = save_screen.modsErrorKey;

pub const View = struct {
    mods: ?*app.ModSet,
    mods_dir: []const u8 = "",
};

pub const Event = union(enum) {
    none,
    back,
    /// Written: note the profile for the next start.
    applied: save_screen.Applied,
};

/// One mod in the list: installed, or on and missing.
const Row = struct {
    id: ContentId,
    /// Null for one the profile names and this machine lacks.
    manifest: ?*const mod.Manifest,
    enabled: bool,
};

pub const ModsScreen = struct {
    page: enum { list, mod, conflicts, problems, rename } = .list,
    list: kit.List = .{},
    grants: kit.List = .{},
    lines: kit.Lines = .{},
    selected: ?ContentId = null,
    edit: kit.NameEdit = .{},
    question: ?enum { delete, leave } = null,
    confirm: kit.Confirm = .{},
    note: ?[]const u8 = null,
    /// Permissions changed and applied: they too count from the next start.
    permissions: enum { same, edited, applied } = .same,
    focus: ?[]const u8 = null,

    pub fn enter(self: *ModsScreen) void {
        const permissions = self.permissions;
        self.* = .{ .list = .{ .page = self.list.page }, .grants = .{ .page = self.grants.page }, .permissions = permissions };
    }

    pub fn frame(self: *ModsScreen, env: *const Env, view: View) Allocator.Error!Event {
        const set = view.mods orelse return self.empty(env, view);
        return switch (self.page) {
            .list => self.listFrame(env, view, set),
            .mod => self.modFrame(env, set),
            .conflicts, .problems => self.reportFrame(env, set),
            .rename => self.renameFrame(env, set),
        };
    }

    /// Back, once the kernel had nothing of its own to close.
    pub fn back(self: *ModsScreen, view: View) Allocator.Error!Event {
        if (self.page == .list) {
            const set = view.mods orelse return .back;
            if (!self.edited(set)) return .back;
            self.question = .leave;
            return .none;
        }
        self.focus = switch (self.page) {
            .mod => if (self.selected != null) "mod" else null,
            .conflicts => "conflicts",
            .problems => "problems",
            .rename => "rename",
            .list => unreachable,
        };
        self.page = .list;
        return .none;
    }

    fn edited(self: *const ModsScreen, set: *const app.ModSet) bool {
        return set.changed() or self.permissions == .edited;
    }

    fn refuse(self: *ModsScreen, err: anyerror) void {
        log.info("the mods screen refused a change ({t})", .{err});
        self.note = errorKey(err);
    }

    // -- the list --

    /// Where `id` stands in the list as the player has it now.
    pub fn placeOf(arena: Allocator, set: *const app.ModSet, id: ContentId) Allocator.Error!?usize {
        for (try rowsOf(arena, set), 0..) |row, i| if (row.id.eql(id)) return i;
        return null;
    }

    /// The pending order first, then what is off, by name.
    fn rowsOf(arena: Allocator, set: *const app.ModSet) Allocator.Error![]const Row {
        var rows: std.ArrayList(Row) = .empty;
        for (set.pending()) |id| try rows.append(arena, .{ .id = id, .manifest = manifestOf(set, id), .enabled = true });
        const on = rows.items.len;
        for (set.installed()) |*i| {
            const id = i.candidate.manifest.id;
            if (i.required or set.isEnabled(id)) continue;
            // Two copies of one mod are one row, and a problem.
            for (rows.items[on..]) |r| {
                if (r.id.eql(id)) break;
            } else try rows.append(arena, .{ .id = id, .manifest = &i.candidate.manifest, .enabled = false });
        }
        std.sort.insertion(Row, rows.items[on..], {}, struct {
            fn before(_: void, a: Row, b: Row) bool {
                return switch (std.ascii.orderIgnoreCase(a.manifest.?.name, b.manifest.?.name)) {
                    .lt => true,
                    .gt => false,
                    .eq => std.mem.lessThan(u8, a.manifest.?.id_name, b.manifest.?.id_name),
                };
            }
        }.before);
        return rows.items;
    }

    fn listFrame(self: *ModsScreen, env: *const Env, view: View, set: *app.ModSet) Allocator.Error!Event {
        const t = env.t;
        const arena = t.arena;
        var s = try env.open(.mods) orelse return .none;
        const rows = try rowsOf(arena, set);
        const total = rows.len;
        const wide = @min(env.size.x, 1160) - 32;
        self.list.steer(env, &s, .init((env.size.x - wide) / 2, 0, wide, env.size.y), "rows", "mod", total);
        if (self.page == .list and self.focus != null and std.mem.eql(u8, self.focus.?, "mod")) {
            for (rows, 0..) |r, i| if (self.selected != null and r.id.eql(self.selected.?)) self.list.reveal(i);
        }
        const n = self.list.shown(total);
        const window = rows[self.list.first..][0..n];
        s.count("rows", n);
        s.visible("rows", n != 0);

        // The mods' part of the resolution the next start would make, and what is wrong with it.
        const problems = try problemsOf(t, set);
        const pad = env.ctx.style.padding.x * 2;
        // The row's two flexible cells share what its fixed ones and four gaps leave, 3 to 4.
        const flexible = wide - 56 - 150 - 18;
        const on = try arena.alloc(bool, n);
        for (window, on, 0..) |row, *checked, i| {
            checked.* = row.enabled;
            try s.valueAt("enabled", i, .{ .checkbox = checked });
            try s.textAt("enabled_state", i, try t.word(if (row.enabled) "mods.on" else "mods.off"));
            try s.textAt("place", i, if (row.enabled) try t.with("mods.place", &.{.int("place", @intCast(self.list.first + i + 1))}) else try t.word("mods.no_place"));
            try s.textAt("mod_name", i, try env.fit(nameOf(set, row), flexible * 3 / 7 - pad));
            const wrong: []const u8 = for (problems) |p| {
                if (p.id.eql(row.id)) break p.reason;
            } else if (row.enabled and asksAbout(set, row)) try t.word("mods.wants_answer") else if (codeWord(row.manifest)) |key| try t.word(key) else "";
            try s.textAt("mod_note", i, try env.fit(wrong, flexible * 4 / 7));
        }
        s.visible("none", total == 0);
        if (total == 0) try s.text("none", try t.with("mods.none", &.{.string("folder", view.mods_dir)}));
        const more = try kit.range(t, &self.list, total);
        s.visible("more", more != null);
        if (more) |words| try s.text("more", words);

        // Profiles. One whose file cannot be used is listed, and cannot be chosen.
        const profiles = set.profileList();
        const names = try arena.alloc([]const u8, profiles.len);
        const choice = try arena.create(usize);
        choice.* = 0;
        for (profiles, names, 0..) |p, *name, i| {
            name.* = if (p.problem == null) p.name else try t.with("mods.profile_unusable", &.{.int("number", p.key)});
            if (p.key == set.pendingProfile()) choice.* = i;
        }
        try s.choices("profile", names, choice);
        s.enable("delete", profiles.len > 1);

        const conflicts = set.conflicts() catch |err| return self.broken(err);
        try s.text("conflicts", try t.with("mods.conflicts", &.{.int("count", @intCast((try contestedByMods(arena, set, conflicts)).len))}));
        try s.text("problems", try t.with("mods.problems", &.{.int("count", @intCast(problems.len))}));
        const changed = self.edited(set);
        s.enable("apply", changed);
        s.enable("revert", changed);
        try s.text("status", try t.word(try self.statusOf(set)));
        s.visible("note", self.note != null);
        if (self.note) |key| try s.text("note", try t.word(key));

        const focus = self.focus;
        self.focus = null;
        try env.run(.mods, &s, null);
        // A row's own id, since `focus` alone names the first row's.
        if (focus) |node| {
            const at: ?usize = if (std.mem.eql(u8, node, "mod")) for (window, 0..) |r, i| {
                if (self.selected != null and r.id.eql(self.selected.?)) break i;
            } else null else null;
            if (at) |i| env.ctx.setFocus(kit.rowId(&s, "rows", i, "mod")) else _ = s.focus(node);
        }
        self.list.measure(&s, "list", "rows", "row", env.ctx.style.line_height, 4);

        if (s.changed("enabled")) if (s.item("enabled")) |i| if (i < n) {
            self.note = null;
            const id = window[i].id;
            set.setEnabled(id, on[i]) catch |err| self.refuse(err);
            // The row moves to its new place: the focus goes with it.
            self.selected = id;
            self.focus = "mod";
        };
        if (s.clicked("mod")) if (s.item("mod")) |i| if (i < n) {
            self.selected = window[i].id;
            self.grants.first = 0;
            self.note = null;
            self.page = .mod;
        };
        if (s.changed("profile")) self.choose(set, profiles[choice.*].key);
        if (s.clicked("new")) try self.create(t, set, false);
        if (s.clicked("copy")) try self.create(t, set, true);
        if (s.clicked("rename")) {
            const key = set.pendingProfile();
            const old = for (set.profileList()) |p| {
                if (p.key == key) break p.name;
            } else "";
            self.edit = .begin("rename.heading_profile", old, app.profiles.max_name_bytes);
            self.page = .rename;
        }
        if (s.clicked("delete")) self.question = .delete;
        if (s.clicked("conflicts") or s.clicked("problems")) {
            self.page = if (s.clicked("conflicts")) .conflicts else .problems;
            self.lines = .{};
        }
        if (s.clicked("revert")) {
            try set.revert();
            self.permissions = .same;
            self.note = null;
            self.focus = "back";
        }
        if (s.clicked("apply")) {
            set.apply() catch |err| {
                self.refuse(err);
                return .none;
            };
            self.note = null;
            if (self.permissions == .edited) self.permissions = .applied;
            self.focus = "back";
            if (set.savedProfile()) |key| return .{ .applied = .{ .profile = key } };
        }
        if (self.question) |q| return self.ask(env, set, q);
        return if (s.clicked("back")) self.back(view) else .none;
    }

    /// With no mod set at all, as in a run that keeps nothing: what the folder is, and Back.
    fn empty(self: *ModsScreen, env: *const Env, view: View) Allocator.Error!Event {
        self.page = .list;
        var s = try env.open(.mods) orelse return .none;
        s.visible("rows", false);
        try s.text("none", try env.t.with("mods.none", &.{.string("folder", view.mods_dir)}));
        inline for (.{ "profiles", "more", "status", "note", "apply", "revert", "conflicts", "problems" }) |node| s.visible(node, false);
        try env.run(.mods, &s, null);
        return if (s.clicked("back")) .back else .none;
    }

    fn broken(self: *ModsScreen, err: anyerror) Allocator.Error!Event {
        if (err == error.OutOfMemory) return error.OutOfMemory;
        self.refuse(err);
        return .back;
    }

    fn choose(self: *ModsScreen, set: *app.ModSet, key: u32) void {
        self.note = null;
        set.selectProfile(key) catch |err| return self.refuse(err);
        self.permissions = .same;
        self.list.first = 0;
    }

    fn create(self: *ModsScreen, t: Text, set: *app.ModSet, copy: bool) Allocator.Error!void {
        const pending = set.pendingProfile();
        var name: []const u8 = undefined;
        if (copy) {
            const old = for (set.profileList()) |p| {
                if (p.key == pending) break p.name;
            } else "";
            name = try t.with("mods.copy_name", &.{.string("name", text_mod.cut(old, 48))});
        } else name = try t.with("mods.new_name", &.{.int("number", @intCast(set.profileList().len + 1))});
        const key = set.createProfile(text_mod.cut(name, app.profiles.max_name_bytes), if (copy) pending else null) catch |err| return self.refuse(err);
        self.choose(set, key);
    }

    fn ask(self: *ModsScreen, env: *const Env, set: *app.ModSet, q: @typeInfo(@FieldType(ModsScreen, "question")).optional.child) Allocator.Error!Event {
        const t = env.t;
        const pending = set.pendingProfile();
        const words = switch (q) {
            .leave => try t.word("confirm.leave_mods"),
            .delete => blk: {
                const name = for (set.profileList()) |p| {
                    if (p.key == pending) break p.name;
                } else "";
                break :blk try t.with("confirm.delete_profile", &.{.string("name", try env.fit(name, 420))});
            },
        };
        const yes = try self.confirm.ask(env, words) orelse return .none;
        self.question = null;
        if (!yes) return .none;
        switch (q) {
            .leave => {
                try set.revert();
                self.permissions = .same;
                return .back;
            },
            .delete => {
                const key = pending orelse return .none;
                // The profile the next start uses is never deleted: another is applied first.
                if (key == set.savedProfile()) {
                    self.refuse(error.ProfileInUse);
                    return .none;
                }
                self.choose(set, set.savedProfile().?);
                set.deleteProfile(key) catch |err| self.refuse(err);
                self.focus = "back";
            },
        }
        return .none;
    }

    fn statusOf(self: *const ModsScreen, set: *app.ModSet) Allocator.Error![]const u8 {
        if (self.edited(set)) return "mods.status_changed";
        if (self.permissions == .applied) return "mods.status_next";
        const next = set.preview() catch |err| return if (err == error.OutOfMemory) error.OutOfMemory else "mods.status_next";
        const now = set.loaded() orelse return "mods.status_next";
        if (next.order.len != now.order.len) return "mods.status_next";
        for (next.order, now.order) |a, b| if (!a.id.eql(b.id)) return "mods.status_next";
        return "mods.status_same";
    }

    // -- one mod --

    fn modFrame(self: *ModsScreen, env: *const Env, set: *app.ModSet) Allocator.Error!Event {
        const t = env.t;
        const arena = t.arena;
        const id = self.selected orelse return self.back(.{ .mods = set });
        const row: Row = .{ .id = id, .manifest = manifestOf(set, id), .enabled = set.isEnabled(id) };
        var s = try env.open(.mod) orelse return .none;
        const wide = @min(env.size.x, 1160) - 32;
        const half = (wide - 24) / 2;
        const pad = env.ctx.style.padding.x * 2;

        // The heading is 1.75 times the size `fit` measures.
        try s.text("heading", try env.fit(nameOf(set, row), wide / 1.75));
        const m = row.manifest;
        s.visible("about", m != null);
        if (m) |x| try s.text("about", try env.fit(try t.with("mod.about", &.{
            .string("id", x.id_name),
            .int("version", x.version),
            .string("license", x.license),
        }), wide));
        const summary = if (m) |x| x.summary orelse "" else "";
        s.visible("summary", m != null);
        if (m != null) try s.text("summary", if (summary.len == 0) try t.word("mod.no_summary") else text_mod.cut(summary, 240));

        const on = try arena.create(bool);
        on.* = row.enabled;
        try s.checkbox("enabled", on);
        try s.text("enabled_state", try t.word(if (row.enabled) "mods.on" else "mods.off"));
        const pending = set.pending();
        const at = for (pending, 0..) |p, i| {
            if (p.eql(id)) break i;
        } else null;
        try s.text("place", if (at) |i| try t.with("mod.place", &.{ .int("place", @intCast(i + 1)), .int("total", @intCast(pending.len)) }) else try t.word("mod.off"));
        s.enable("earlier", at != null and at.? > 0);
        s.enable("later", at != null and at.? + 1 < pending.len);

        const conflicts = set.conflicts() catch |err| return self.broken(err);
        const tally = for (conflicts.packages) |p| {
            if (p.id.eql(id)) break p;
        } else null;
        s.visible("overrides", tally != null);
        if (tally) |p| try s.text("overrides", try t.with("mod.overrides", &.{ .int("wins", p.wins), .int("loses", p.loses), .int("provides", p.provides) }));
        const problem = for (try problemsOf(t, set)) |p| {
            if (p.id.eql(id)) break p.reason;
        } else null;
        s.visible("problem", problem != null);
        if (problem) |words| try s.text("problem", words);

        // What it may do: its own code, and each thing it wants, beside each other.
        const code = if (m) |x| x.hasCode() else false;
        const native = if (m) |x| x.native != null else false;
        // A program's own line says it, with what running one means.
        s.visible("code", m != null and !native);
        if (m) |x| if (!native) try s.text("code", try t.word(if (x.script != null) "mod.script" else "mod.no_code"));
        s.visible("may", m != null);
        s.visible("native", native);
        s.visible("native_words", native);
        const allowed = try arena.create(bool);
        allowed.* = if (m) |x| set.consented(id, x.version) else false;
        if (native) {
            try s.checkbox("native", allowed);
            try s.text("native_state", try t.word(if (allowed.*) "mod.native_on" else "mod.native_off"));
        }
        var wants: std.ArrayList(mod.Grant) = .empty;
        if (code) {
            var each = m.?.wants.iterator();
            while (each.next()) |g| try wants.append(arena, g);
        }
        const total = wants.items.len;
        const right = (env.size.x - wide) / 2 + half + 24;
        self.grants.steer(env, &s, .init(right, 0, half, env.size.y), "grants", "grant", total);
        const n = self.grants.shown(total);
        s.count("grants", n);
        s.visible("grants", n != 0);
        const answer = if (m) |x| set.answer(id, x.version) else null;
        const ticks = try arena.alloc(bool, n);
        for (wants.items[self.grants.first..][0..n], ticks, 0..) |g, *tick, i| {
            const yes = if (answer) |a| a.allowed.contains(g) else false;
            const asked = yes or if (answer) |a| a.refused.contains(g) else false;
            tick.* = yes;
            try s.valueAt("grant", i, .{ .checkbox = tick });
            const what = try t.of("grant.", @tagName(g));
            try s.textAt("grant", i, try env.fit(try t.with(if (yes) "mod.grant_on" else if (asked) "mod.grant_off" else "mod.grant_unasked", &.{.string("what", what)}), half - pad - 30));
        }
        const more = try kit.range(t, &self.grants, total);
        s.visible("more", more != null);
        if (more) |words| try s.text("more", words);
        const strange = if (m) |x| x.wants_unknown else &.{};
        s.visible("unknown", strange.len != 0);
        if (strange.len != 0) try s.text("unknown", try unknownWords(t, "mod.unknown", strange));

        s.visible("note", self.note != null);
        if (self.note) |key| try s.text("note", try t.word(key));
        try s.text("status", try t.word(try self.statusOf(set)));
        const focus = self.focus;
        self.focus = null;
        try env.run(.mod, &s, focus);
        self.grants.measure(&s, "list", "grants", "grant", env.ctx.style.line_height, 2);

        if (s.changed("enabled")) {
            self.note = null;
            set.setEnabled(id, on.*) catch |err| self.refuse(err);
        }
        if (at) |i| {
            if (s.clicked("earlier")) set.move(id, @intCast(i - 1)) catch |err| self.refuse(err);
            if (s.clicked("later")) set.move(id, @intCast(i + 1)) catch |err| self.refuse(err);
            // The button at an end is disabled, and the focus must not be left on it.
            if (s.clicked("earlier") and i == 1) self.focus = if (pending.len > 1) "later" else "back";
            if (s.clicked("later") and i + 2 == pending.len) self.focus = "earlier";
        }
        if (s.changed("native")) {
            self.note = null;
            if (set.setConsent(id, m.?.version, allowed.*)) |_| {
                self.permissions = .edited;
            } else |err| self.refuse(err);
        }
        if (s.changed("grant")) if (s.item("grant")) |i| if (i < n) {
            self.note = null;
            const g = wants.items[self.grants.first + i];
            var given: app.mods.Answer = answer orelse .{};
            given.allowed.setPresent(g, ticks[i]);
            given.refused.setPresent(g, !ticks[i]);
            if (set.setAnswer(id, m.?.version, given)) |_| {
                self.permissions = .edited;
            } else |err| self.refuse(err);
        };
        return if (s.clicked("back")) self.back(.{ .mods = set }) else .none;
    }

    // -- conflicts and problems --

    fn reportFrame(self: *ModsScreen, env: *const Env, set: *app.ModSet) Allocator.Error!Event {
        const t = env.t;
        const arena = t.arena;
        var s = try env.open(.report) orelse return .none;
        var lines: std.ArrayList([]const u8) = .empty;
        const about_conflicts = self.page == .conflicts;
        if (about_conflicts) {
            const conflicts = set.conflicts() catch |err| return self.broken(err);
            for (try contestedByMods(arena, set, conflicts)) |r| {
                var others: std.ArrayList(u8) = .empty;
                for (r.providers[0 .. r.providers.len - 1]) |p| {
                    if (others.items.len != 0) try others.appendSlice(arena, ", ");
                    try others.appendSlice(arena, idName(set, conflicts.packages[p].id));
                }
                try lines.append(arena, try t.with("mods.winner", &.{
                    .string("record", r.name),
                    .string("winner", idName(set, conflicts.packages[r.winner()].id)),
                    .string("others", others.items),
                }));
            }
        } else for (try problemsOf(t, set)) |p| {
            try lines.append(arena, try t.with("mods.problem", &.{ .string("name", p.name), .string("reason", p.reason) }));
        }
        try s.text("heading", try t.word(if (about_conflicts) "mods.conflicts_heading" else "mods.problems_heading"));
        s.visible("none", lines.items.len == 0);
        if (lines.items.len == 0) try s.text("none", try t.word(if (about_conflicts) "mods.no_conflicts" else "mods.no_problems"));
        try self.lines.bind(env, &s, lines.items, @min(env.size.x, 1160) - 40);
        try env.run(.report, &s, null);
        self.lines.finish(&s, lines.items.len);
        return if (s.clicked("back")) self.back(.{ .mods = set }) else .none;
    }

    fn renameFrame(self: *ModsScreen, env: *const Env, set: *app.ModSet) Allocator.Error!Event {
        switch (try self.edit.frame(env)) {
            .editing => {},
            .back => return self.back(.{ .mods = set }),
            .done => {
                const key = set.pendingProfile() orelse return self.back(.{ .mods = set });
                set.renameProfile(key, self.edit.name()) catch |err| {
                    if (err == error.OutOfMemory) return error.OutOfMemory;
                    self.edit.note = errorKey(err);
                    return .none;
                };
                return self.back(.{ .mods = set });
            },
        }
        return .none;
    }
};

const Problem = struct { id: ContentId, name: []const u8, reason: []const u8 };

/// Everything wrong with the pending selection, and each profile file that cannot be used.
fn problemsOf(t: Text, set: *app.ModSet) Allocator.Error![]const Problem {
    var out: std.ArrayList(Problem) = .empty;
    const next = set.preview() catch |err| {
        if (err == error.OutOfMemory) return error.OutOfMemory;
        // A required package is missing, which stopped this start already.
        log.warn("the mods could not be put in order ({t})", .{err});
        return &.{};
    };
    skips: for (next.skipped) |skip| {
        const spelled = if (skip.name.len != 0) skip.name else set.spelling(skip.id) orelse "?";
        // Two copies are two skips with one thing to say.
        if (skip.reason == .duplicate) for (out.items) |p| if (p.id.eql(skip.id)) continue :skips;
        // A mod that is not here is known by its hash alone, unless a profile spells it.
        const known = kit.modName(set, skip.other, if (skip.other_name.len != 0) skip.other_name else set.spelling(skip.other) orelse "");
        const other = if (known.len != 0) known else try t.word("skip.other_mod");
        try out.append(t.arena, .{
            .id = skip.id,
            .name = kit.modName(set, skip.id, spelled),
            .reason = try t.with(try std.mem.concat(t.arena, u8, &.{ "skip.", @tagName(skip.reason) }), switch (skip.reason) {
                .missing_dependency, .dependency_version, .dependency_skipped => &.{.string("other", other)},
                else => &.{},
            }),
        });
    }
    for (set.profileList()) |p| if (p.problem) |why| try out.append(t.arena, .{
        .id = .none,
        .name = try t.with("mods.new_name", &.{.int("number", p.key)}),
        .reason = try t.of("profile_problem.", @tagName(why)),
    });
    return out.items;
}

/// The contested records a player's mod is part of: what the belfry overrides of the engine's is
/// no player's business.
fn contestedByMods(arena: Allocator, set: *const app.ModSet, conflicts: *const mod.Conflicts) Allocator.Error![]const mod.conflicts_mod.Record {
    _ = set;
    var out: std.ArrayList(mod.conflicts_mod.Record) = .empty;
    for (conflicts.contested) |r| for (r.providers) |p| if (!kit.isBase(conflicts.packages[p].id)) {
        try out.append(arena, r);
        break;
    };
    return out.items;
}

/// Whether the next start would ask the player about it.
fn asksAbout(set: *const app.ModSet, row: Row) bool {
    const m = row.manifest orelse return false;
    // Both tiers at once is refused by the loader, and nothing is asked.
    if (!m.hasCode() or (m.native != null and m.script != null)) return false;
    const answer = set.answer(m.id, m.version);
    if (m.native != null and answer == null and !set.consented(m.id, m.version)) return true;
    const given: app.mods.Answer = answer orelse .{};
    return m.wants.differenceWith(given.allowed).differenceWith(given.refused).count() != 0;
}

/// What of a mod's runs, or null for one with content alone.
fn codeWord(manifest: ?*const mod.Manifest) ?[]const u8 {
    const m = manifest orelse return null;
    return if (m.native != null) "mods.runs_program" else if (m.script != null) "mods.runs_script" else null;
}

fn manifestOf(set: *const app.ModSet, id: ContentId) ?*const mod.Manifest {
    for (set.installed()) |*i| if (i.candidate.manifest.id.eql(id)) return &i.candidate.manifest;
    return null;
}

fn idName(set: *const app.ModSet, id: ContentId) []const u8 {
    return kit.modName(set, id, set.spelling(id) orelse "?");
}

fn nameOf(set: *const app.ModSet, row: Row) []const u8 {
    return idName(set, row.id);
}

/// The names a manifest wants that this build does not know, the first few of them.
pub fn unknownWords(t: Text, key: []const u8, names: []const []const u8) Allocator.Error![]const u8 {
    var out: std.ArrayList(u8) = .empty;
    for (names[0..@min(names.len, 4)], 0..) |name, i| {
        if (i != 0) try out.appendSlice(t.arena, ", ");
        try out.appendSlice(t.arena, text_mod.cut(name, 40));
    }
    return t.with(key, &.{.string("names", out.items)});
}

test "belfry: a mod's row says what of it runs, and one of content alone says nothing" {
    const t = std.testing;
    var m: mod.Manifest = .{ .id = .fromString("t:content"), .id_name = "t:content", .name = "T", .version = 1, .license = "MIT" };
    try t.expect(codeWord(null) == null and codeWord(&m) == null);
    m.script = .{ .entry = .fromString("t:main"), .binding = 3 };
    try t.expectEqualStrings("mods.runs_script", codeWord(&m).?);
    m.script = null;
    m.native = "t";
    try t.expectEqualStrings("mods.runs_program", codeWord(&m).?);
}
