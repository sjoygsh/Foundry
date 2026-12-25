//! What a mod may do, asked before any mod's code is opened (ADR-0114).
//!
//! One question at a time, from `ModSet.unanswered`: whether a mod may run its own program code,
//! in plain words, then each thing it wants, by name. The answer with the focus is never Allow, no
//! button allows everything, and Allow does nothing for the first moments a question stands, so a
//! second press meant for the last one cannot answer it. A thing this build does not know is named
//! as such and never granted.
//!
//! A mod refused still loads as content, and each answer can be changed on the Mods screen.
const std = @import("std");
const app = @import("app");
const core = @import("core");
const mod = @import("mod");
const kit = @import("kit.zig");
const text_mod = @import("text.zig");
const mods_screen = @import("mods_screen.zig");
const Env = kit.Env;

const Allocator = std.mem.Allocator;
const log = core.log.scoped(.belfry);

/// Frames before Allow works: a third of a second.
pub const settle_frames = 20;

pub const Questions = struct {
    gpa: Allocator,
    asked: []app.mods.Question = &.{},
    /// Which mod, and which of its questions: its code first when that is asked, then its wants.
    at: usize = 0,
    step: usize = 0,
    native: ?bool = null,
    grants: app.mods.Answer = .{},
    /// Frames this question has stood.
    stood: u32 = 0,
    note: ?[]const u8 = null,

    pub const Step = union(enum) { native, want: mod.Grant };

    pub fn init(gpa: Allocator) Questions {
        return .{ .gpa = gpa };
    }

    pub fn deinit(self: *Questions) void {
        self.gpa.free(self.asked);
        self.* = undefined;
    }

    /// Finds what must be asked. False when nothing is: the host may load code at once.
    pub fn begin(self: *Questions, set: *const app.ModSet) Allocator.Error!bool {
        const asked = try set.unanswered(self.gpa);
        self.gpa.free(self.asked);
        self.* = .{ .gpa = self.gpa, .asked = asked };
        return asked.len != 0;
    }

    pub fn pending(self: *const Questions) bool {
        return self.at < self.asked.len;
    }

    /// What the screen asks now. Only while `pending`.
    pub fn asking(self: *const Questions) Step {
        return stepAt(self.asked[self.at], self.step);
    }

    fn stepsOf(q: app.mods.Question) usize {
        return @intFromBool(q.native) + q.wants.count();
    }

    fn stepAt(q: app.mods.Question, i: usize) Step {
        if (q.native and i == 0) return .native;
        var left = i - @intFromBool(q.native);
        var each = q.wants.iterator();
        while (each.next()) |g| : (left -= 1) if (left == 0) return .{ .want = g };
        unreachable;
    }

    /// One frame. True when the last question was answered.
    pub fn frame(self: *Questions, env: *const Env, set: *app.ModSet) Allocator.Error!bool {
        if (!self.pending()) return true;
        const t = env.t;
        const q = self.asked[self.at];
        const step = stepAt(q, self.step);
        var s = try env.open(.question) orelse {
            // Nothing can be asked, so nothing is allowed. Not written: the next start asks again.
            log.warn("the question screen has no layout; every mod's code is refused for this session", .{});
            for (self.asked[self.at..]) |each| set.answerNow(each.entry.id, .{ .native = if (each.native) false else null, .grants = .{ .refused = each.wants } }) catch |err| {
                log.warn("'{s}' could not be answered ({t})", .{ each.entry.name, err });
            };
            self.at = self.asked.len;
            return true;
        };
        const width = 760 - env.ctx.style.padding.x * 2;
        var total: usize = 0;
        var before: usize = self.step;
        for (self.asked, 0..) |each, i| {
            total += stepsOf(each);
            if (i < self.at) before += stepsOf(each);
        }
        try s.text("progress", try t.with("ask.progress", &.{ .int("number", @intCast(before + 1)), .int("total", @intCast(total)) }));
        // The heading is half as large again as `fit` measures.
        const name = kit.modName(set, q.entry.id, q.entry.name);
        try s.text("heading", try env.fit(try t.with("ask.heading", &.{.string("name", text_mod.cut(name, 40))}), width / 1.5));
        // Its ID beside the name it gives itself, which may be another's.
        try s.text("who", try env.fit(try t.with("ask.who", &.{ .string("id", q.entry.name), .int("version", q.entry.version) }), width));
        switch (step) {
            .native => {
                try s.text("ask", try t.word("ask.native"));
                try s.text("detail", try t.word("ask.native_detail"));
            },
            .want => |g| {
                try s.text("ask", try t.with("ask.grant", &.{.string("what", try t.of("grant.", @tagName(g)))}));
                try s.text("detail", try t.of("grant_detail.", @tagName(g)));
            },
        }
        const strange = q.unknown();
        s.visible("unknown", strange.len != 0);
        if (strange.len != 0) try s.text("unknown", try mods_screen.unknownWords(t, "mod.unknown", strange));
        s.visible("note", self.note != null);
        if (self.note) |key| try s.text("note", try t.word(key));
        s.enable("allow", self.stood >= settle_frames);
        try env.run(.question, &s, if (self.stood == 0) "refuse" else null);
        self.stood +|= 1;

        const yes = s.clicked("allow");
        if (!yes and !s.clicked("refuse")) return false;
        self.stood = 0;
        switch (step) {
            .native => self.native = yes,
            .want => |g| {
                self.grants.allowed.setPresent(g, yes);
                self.grants.refused.setPresent(g, !yes);
            },
        }
        self.step += 1;
        if (step == .native and !yes) {
            // Its code will not run, so nothing it wants can matter: refused, and not asked.
            self.grants = .{ .refused = q.wants };
            self.step = stepsOf(q);
        }
        if (self.step < stepsOf(q)) return false;
        self.settle(set, q);
        return !self.pending();
    }

    /// Back: the question before this one, within the same mod. The first has nothing before it.
    pub fn back(self: *Questions) void {
        if (self.step == 0) return;
        self.step -= 1;
        self.stood = 0;
    }

    fn settle(self: *Questions, set: *app.ModSet, q: app.mods.Question) void {
        set.answerNow(q.entry.id, .{ .native = self.native, .grants = self.grants }) catch |err| {
            // Unanswered is refused: `allowsNative` and `grantsFor` answer no.
            log.warn("the answer about '{s}' was not taken ({t})", .{ q.entry.name, err });
        };
        // After each mod, so that quitting half way keeps what was answered.
        self.note = null;
        set.saveAnswers() catch |err| {
            log.warn("the answers hold for this session, and could not be written ({t})", .{err});
            self.note = "ask.not_saved";
        };
        self.at += 1;
        self.step = 0;
        self.native = null;
        self.grants = .{};
    }
};
