//! The mod set: what is installed, what the player chose, in what order, and what that
//! order does to the content.
//!
//! **One object for every question** a mod screen, the public ABI and startup ask, so the
//! three can never disagree (`mod-management.md` §4). Beneath it is `mod`, which already
//! computes each answer from files alone; this is where a host's roots, its required
//! packages, a player's profiles and their pending changes meet.
//!
//! **A changed selection applies at the next start** (ADR-0040). `start` resolves the
//! order this session loads, once, and nothing here changes it afterwards. What the player
//! edits is `pending`, whose resolution is `preview` and whose overrides are `conflicts`,
//! each cached until the selection changes again. `apply` writes it to the pending profile
//! for the next start; `revert` throws it away.
//!
//! **Origins are host authority.** The host says which root holds installed content and
//! which the player's own mods; a package cannot say it about itself (ADR-0031). The
//! duplicate rules that follow from it live in `mod.resolve`.
//!
//! **So is native consent, and so is every grant.** What a player allows is recorded per
//! package version, in the profile, and only through this object, whose half of it the public
//! ABI never exposes (ADR-0040 decision 5, ADR-0114).
//!
//! **An answer has two times it can be given.** On a mod screen it is pending like any other
//! edit (`setConsent`, `setAnswer`), and counts from the next start. Between `start` and the
//! first line of a mod's code it is about this one: `unanswered` lists what to ask,
//! `answerNow` settles it, `allowsNative` and `grantsFor` are what the host then acts on, and
//! `saveAnswers` writes it. Those five read the selection as it was started, never the
//! player's later edits, because a running mod has what it was given.
//!
//! **Profiles are optional.** A host that attaches `profiles.Store` starts from its active
//! profile and can create, copy, rename, delete and select them. A host that keeps no
//! profiles restores a selection itself and never applies one.
//!
//! Design: `docs/design/mod-management.md` §§4, 5, 7 and 8, `docs/design/second3d.md` §9.

const std = @import("std");
const core = @import("core");
const data = @import("data");
const mod = @import("mod");
const platform = @import("platform");

const engine_mod = @import("engine.zig");
const profiles = @import("profiles.zig");

const Allocator = std.mem.Allocator;
const ContentId = core.ContentId;
const Diagnostics = data.Diagnostics;
const Os = platform.os.Os;

const log = core.log.scoped(.mods);

pub const Origin = mod.Origin;

/// The directory under an application's user data where a player puts packages
/// (`distribution.md` §7). Players see it, so it is fixed.
pub const user_dir_name = "mods";

/// How many packages a selection may enable, and consents and answers it may hold: a
/// profile's bounds.
pub const max_enabled = profiles.max_enabled;
pub const max_consents = profiles.max_consents;
pub const max_answers = profiles.max_grants;

/// A directory the host grants for discovery, and whose it is.
pub const Root = struct {
    dir: []const u8,
    origin: Origin,
};

pub const Options = struct {
    /// Loaded always, first and in this order, and never part of a selection:
    /// `foundry:core` and the application's own package. A missing or skipped one is fatal.
    required: []const ContentId,
    /// Bounds on each package read. The origin is each root's.
    discover: mod.discover_mod.Options = .{},
};

/// One installed package, as discovery found it.
pub const Installed = struct {
    candidate: mod.Candidate,
    /// Host bootstrap: always loads and is never part of a selection.
    required: bool,
};

/// Permission to load one version of one package's native library.
pub const Consent = struct {
    id: ContentId,
    version: u32,
};

/// What the player said about the grants one version of a package wants. A grant in neither
/// set has not been asked about.
pub const Answer = struct {
    allowed: mod.GrantSet = .initEmpty(),
    refused: mod.GrantSet = .initEmpty(),
};

/// What the player said on a question screen. Null `native` leaves that as it was; no screen
/// should send null for a question whose `native` is set, since any reply marks the package
/// as asked.
pub const Reply = struct {
    native: ?bool = null,
    grants: Answer = .{},
};

/// One package the player still has to be asked about before its code runs. Borrowed from
/// the session, which lives as long as the set.
pub const Question = struct {
    entry: *const mod.Entry,
    /// It has a native library nobody has said yes or no to.
    native: bool,
    /// The grants it wants that this version has no answer for.
    wants: mod.GrantSet,

    /// Names it wants that this build does not have, to be shown as unknown. They are not
    /// part of the question: no answer can grant one, and none is recorded, so a build that
    /// has the grant asks about it then.
    pub fn unknown(self: Question) []const []const u8 {
        return self.entry.wants_unknown;
    }
};

pub const Error = error{
    /// A required package is not a choice.
    Required,
    /// `move` names a package the pending selection does not enable.
    NotEnabled,
    /// An id with no known spelling: nothing installed has it and no profile named it.
    NotInstalled,
    /// A spelling that is not a content id.
    InvalidId,
    /// More than `max_enabled` packages, or `max_consents` consents.
    SelectionFull,
    /// A profile operation on a set with no profiles attached.
    NoProfiles,
    /// No profile has this key.
    UnknownProfile,
    /// The profile's file cannot be used; it is left as it is.
    ProfileUnreadable,
    /// The profile is the one saved for the next start, or the one pending: never deleted.
    ProfileInUse,
    /// Empty, too long, not UTF-8, or holding control characters.
    InvalidName,
    /// All `profiles.max_profiles` keys are taken.
    TooManyProfiles,
} || profiles.WriteError || Allocator.Error;

pub const AnswerError = error{
    /// One grant both allowed and refused in a single answer.
    BothWays,
    /// `answerNow` names a package whose code this session does not load.
    NotLoaded,
} || Error;

/// `<user data>/mods`, or null with a warning when this machine has no user-data location.
/// A missing directory is the ordinary first-run state, and discovery reports it as empty.
pub fn userRoot(gpa: Allocator, os: *Os) Allocator.Error!?[]u8 {
    const user_data = os.userDataDirAlloc(gpa) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        else => {
            log.warn("user packages are unavailable ({t})", .{err});
            return null;
        },
    };
    defer gpa.free(user_data);
    return platform.os.joinPath(gpa, &.{ user_data, user_dir_name }) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        else => {
            log.warn("user packages are unavailable ({t})", .{err});
            return null;
        },
    };
}

/// One package version's answer as a selection holds it. An entry with nothing in it still
/// says the player was asked.
const Answered = struct {
    id: ContentId,
    version: u32,
    answer: Answer = .{},
    /// Names from the profile that this build lacks: never granted, always written back.
    /// Owned by the set's `strings`.
    unknown_allowed: []const []const u8 = &.{},
    unknown_refused: []const []const u8 = &.{},

    fn eql(a: Answered, b: Answered) bool {
        return a.id.eql(b.id) and a.version == b.version and
            a.answer.allowed.eql(b.answer.allowed) and a.answer.refused.eql(b.answer.refused) and
            namesEql(a.unknown_allowed, b.unknown_allowed) and namesEql(a.unknown_refused, b.unknown_refused);
    }
};

/// One selection: what it enables in the player's order, what native code it allows, and what
/// it answered.
const Selection = struct {
    enabled: std.ArrayList(ContentId) = .empty,
    consents: std.ArrayList(Consent) = .empty,
    answers: std.ArrayList(Answered) = .empty,

    fn deinit(self: *Selection, gpa: Allocator) void {
        self.enabled.deinit(gpa);
        self.consents.deinit(gpa);
        self.answers.deinit(gpa);
    }

    fn copyFrom(self: *Selection, gpa: Allocator, other: *const Selection) Allocator.Error!void {
        self.enabled.clearRetainingCapacity();
        try self.enabled.appendSlice(gpa, other.enabled.items);
        self.consents.clearRetainingCapacity();
        try self.consents.appendSlice(gpa, other.consents.items);
        self.answers.clearRetainingCapacity();
        try self.answers.appendSlice(gpa, other.answers.items);
    }

    fn eql(self: *const Selection, other: *const Selection) bool {
        if (self.enabled.items.len != other.enabled.items.len) return false;
        for (self.enabled.items, other.enabled.items) |a, b| if (!a.eql(b)) return false;
        if (self.consents.items.len != other.consents.items.len) return false;
        for (self.consents.items, other.consents.items) |a, b| {
            if (!a.id.eql(b.id) or a.version != b.version) return false;
        }
        if (self.answers.items.len != other.answers.items.len) return false;
        for (self.answers.items, other.answers.items) |a, b| if (!a.eql(b)) return false;
        return true;
    }

    fn consentAt(self: *const Selection, id: ContentId, version: u32) ?usize {
        for (self.consents.items, 0..) |c, i| if (c.id.eql(id) and c.version == version) return i;
        return null;
    }

    fn answerAt(self: *const Selection, id: ContentId, version: u32) ?usize {
        for (self.answers.items, 0..) |a, i| if (a.id.eql(id) and a.version == version) return i;
        return null;
    }

    /// Whether `reply` leaves something only an answer entry can say. Consent says yes by
    /// itself; a refusal, or a grant, needs an entry.
    fn needsEntry(reply: Reply) bool {
        return reply.native == false or reply.grants.allowed.count() != 0 or reply.grants.refused.count() != 0;
    }

    /// Makes room for `settle` with the same arguments, or changes nothing and says why not.
    fn reserve(self: *Selection, gpa: Allocator, id: ContentId, version: u32, reply: Reply) error{ SelectionFull, OutOfMemory }!void {
        const consents = reply.native == true and self.consentAt(id, version) == null;
        const entries = needsEntry(reply) and self.answerAt(id, version) == null;
        if (consents and self.consents.items.len == max_consents) return error.SelectionFull;
        if (entries and self.answers.items.len == max_answers) return error.SelectionFull;
        if (consents) try self.consents.ensureUnusedCapacity(gpa, 1);
        if (entries) try self.answers.ensureUnusedCapacity(gpa, 1);
    }

    /// Records an answer `reserve` made room for. Each grant named moves to the side it was
    /// given; the ones not named, and names this build lacks, stay as they were.
    fn settle(self: *Selection, id: ContentId, version: u32, reply: Reply) void {
        if (reply.native) |allow| {
            if (!allow) self.withdraw(id, version) else if (self.consentAt(id, version) == null) {
                self.consents.appendAssumeCapacity(.{ .id = id, .version = version });
            }
        }
        if (!needsEntry(reply)) return;
        const at = self.answerAt(id, version) orelse blk: {
            self.answers.appendAssumeCapacity(.{ .id = id, .version = version });
            break :blk self.answers.items.len - 1;
        };
        const answer = &self.answers.items[at].answer;
        answer.allowed = answer.allowed.differenceWith(reply.grants.refused).unionWith(reply.grants.allowed);
        answer.refused = answer.refused.differenceWith(reply.grants.allowed).unionWith(reply.grants.refused);
    }

    fn withdraw(self: *Selection, id: ContentId, version: u32) void {
        if (self.consentAt(id, version)) |at| _ = self.consents.orderedRemove(at);
    }

    /// Makes one version's consent and answer here what they are in `other`.
    fn take(self: *Selection, gpa: Allocator, other: *const Selection, id: ContentId, version: u32) error{ SelectionFull, OutOfMemory }!void {
        const given = if (other.answerAt(id, version)) |at| other.answers.items[at] else null;
        const reply: Reply = .{
            .native = if (other.consentAt(id, version) != null) true else if (given != null) false else null,
        };
        try self.reserve(gpa, id, version, reply);
        self.settle(id, version, reply);
        const whole = given orelse return;
        if (self.answerAt(id, version)) |at| {
            self.answers.items[at] = whole;
        } else {
            if (self.answers.items.len == max_answers) return error.SelectionFull;
            try self.answers.append(gpa, whole);
        }
    }
};

pub const ModSet = struct {
    gpa: Allocator,
    /// Borrowed from the host, which outlives this: conflicts reread package tables.
    os: *Os,
    read_options: mod.discover_mod.Options,
    discoveries: []mod.Discovery = &.{},
    /// Every candidate of every root, in root order.
    candidates: []mod.Candidate = &.{},
    list: []Installed = &.{},
    required: []ContentId = &.{},

    /// Every id's spelling this set has seen, from discovery or a selection. A profile
    /// names packages by spelling, and an uninstalled one still has to be written back.
    spellings: std.AutoHashMapUnmanaged(u64, []const u8) = .empty,
    /// Owns the spellings discovery does not: those only a selection named.
    strings: core.Arena,

    /// As last saved: what the next start uses if nothing changes.
    saved: Selection = .{},
    /// Being edited, in the player's order.
    edited: Selection = .{},
    /// The pending profile as last read or written: what `apply` compares against, so it
    /// writes only the fields this process changed (`mod-management.md` §6).
    base: Selection = .{},
    /// This session's developer override: after the selection, and never saved.
    extra: std.ArrayList(ContentId) = .empty,

    store: ?profiles.Store = null,
    listing: ?profiles.Listing = null,
    /// The listing, plus the saved profile when it is not on disk yet.
    entries: std.ArrayList(profiles.Entry) = .empty,
    saved_key: ?u32 = null,
    pending_key: ?u32 = null,
    /// The saved profile is a fresh one no file holds yet: the first run, or every
    /// profile unusable. Written by `apply`, `rename` or a copy, never by starting.
    fresh_name: ?[]const u8 = null,

    /// The selection and the profile this session started with, and the answers given since
    /// for this session. The player's edits never reach it.
    started: Selection = .{},
    started_key: ?u32 = null,
    /// What `answerNow` settled and `saveAnswers` has not yet written.
    unsaved: std.ArrayList(Consent) = .empty,

    session: ?mod.Resolution = null,
    preview_cache: ?mod.Resolution = null,
    conflicts_cache: ?mod.Conflicts = null,

    /// Discovers every root. A root that cannot be listed is a diagnostic and contributes
    /// nothing, as it always has for one.
    pub fn init(gpa: Allocator, os: *Os, roots: []const Root, options: Options, diags: *Diagnostics) Allocator.Error!ModSet {
        const required = try gpa.dupe(ContentId, options.required);
        errdefer gpa.free(required);

        var discoveries: std.ArrayList(mod.Discovery) = try .initCapacity(gpa, roots.len);
        errdefer {
            for (discoveries.items) |*d| d.deinit();
            discoveries.deinit(gpa);
        }
        var total: usize = 0;
        for (roots) |root| {
            var read = options.discover;
            read.origin = root.origin;
            discoveries.appendAssumeCapacity(try mod.discover(gpa, os, root.dir, read, diags));
            total += discoveries.items[discoveries.items.len - 1].candidates.len;
        }

        const candidates = try gpa.alloc(mod.Candidate, total);
        errdefer gpa.free(candidates);
        const list = try gpa.alloc(Installed, total);
        errdefer gpa.free(list);
        var spellings: std.AutoHashMapUnmanaged(u64, []const u8) = .empty;
        errdefer spellings.deinit(gpa);
        var at: usize = 0;
        for (discoveries.items) |d| {
            for (d.candidates) |c| {
                candidates[at] = c;
                list[at] = .{ .candidate = c, .required = contains(required, c.manifest.id) };
                try spellings.put(gpa, c.manifest.id.hash, c.manifest.id_name);
                at += 1;
            }
        }
        return .{
            .gpa = gpa,
            .os = os,
            .read_options = options.discover,
            .discoveries = try discoveries.toOwnedSlice(gpa),
            .candidates = candidates,
            .list = list,
            .required = required,
            .spellings = spellings,
            .strings = .init(gpa),
        };
    }

    pub fn deinit(self: *ModSet) void {
        const gpa = self.gpa;
        self.invalidate();
        if (self.session) |*s| s.deinit();
        self.entries.deinit(gpa);
        if (self.listing) |*l| l.deinit();
        if (self.store) |*s| s.deinit(gpa);
        self.extra.deinit(gpa);
        self.unsaved.deinit(gpa);
        self.started.deinit(gpa);
        self.base.deinit(gpa);
        self.edited.deinit(gpa);
        self.saved.deinit(gpa);
        self.strings.deinit();
        self.spellings.deinit(gpa);
        gpa.free(self.list);
        gpa.free(self.candidates);
        for (self.discoveries) |*d| d.deinit();
        gpa.free(self.discoveries);
        gpa.free(self.required);
        self.* = undefined;
    }

    /// Every package found in every root, duplicates included, with its origin.
    pub fn installed(self: *const ModSet) []const Installed {
        return self.list;
    }

    /// An id's spelling, when anything installed or selected has named it.
    pub fn spelling(self: *const ModSet, id: ContentId) ?[]const u8 {
        return self.spellings.get(id.hash);
    }

    /// Sets the saved selection, and the pending one to it, for a host that keeps no
    /// profiles. The order is the player's: kept as given, first occurrence of a repeat
    /// winning, never sorted (ADR-0040). Required packages are dropped, since they are not
    /// a choice.
    pub fn restore(self: *ModSet, selection: []const []const u8) Error!void {
        try self.fill(&self.saved, .{ .name = "", .enabled = selection });
        try self.revert();
    }

    /// Resolves the order this session loads: the saved selection, then `extra`, the
    /// developer override, which is never saved. Called once, before the engine exists.
    ///
    /// Errors are `mod.resolve`'s fatal ones: a required package missing or skipped, or two
    /// installed packages sharing an id.
    pub fn start(self: *ModSet, extra: []const ContentId, diags: *Diagnostics) mod.resolve_mod.Error!*const mod.Resolution {
        std.debug.assert(self.session == null);
        self.extra.clearRetainingCapacity();
        for (extra) |id| {
            if (self.isRequired(id) or contains(self.saved.enabled.items, id) or contains(self.extra.items, id)) continue;
            try self.extra.append(self.gpa, id);
        }
        self.invalidate();

        const request = try self.gpa.alloc(ContentId, self.saved.enabled.items.len + self.extra.items.len);
        defer self.gpa.free(request);
        @memcpy(request[0..self.saved.enabled.items.len], self.saved.enabled.items);
        @memcpy(request[self.saved.enabled.items.len..], self.extra.items);
        try self.started.copyFrom(self.gpa, &self.saved);
        self.started_key = self.saved_key;
        self.session = try mod.resolve(self.gpa, self.candidates, .{ .required = self.required, .enabled = request }, diags);
        return &self.session.?;
    }

    /// What this session loaded, once `start` has run.
    pub fn loaded(self: *const ModSet) ?*const mod.Resolution {
        return if (self.session) |*s| s else null;
    }

    /// The packages the environment enabled for this session alone.
    pub fn environment(self: *const ModSet) []const ContentId {
        return self.extra.items;
    }

    /// The selection the next start will use, in the player's order.
    pub fn pending(self: *const ModSet) []const ContentId {
        return self.edited.enabled.items;
    }

    /// Whether anything pending differs from what is saved: the profile, the order, a
    /// consent or an answer.
    pub fn changed(self: *const ModSet) bool {
        return self.pending_key != self.saved_key or !self.saved.eql(&self.edited);
    }

    pub fn isEnabled(self: *const ModSet, id: ContentId) bool {
        return contains(self.edited.enabled.items, id);
    }

    /// Enables a package at the end of the player's order, or disables it. Either is
    /// idempotent; neither affects this session (ADR-0040).
    pub fn setEnabled(self: *ModSet, id: ContentId, on: bool) Error!void {
        if (self.isRequired(id)) return error.Required;
        const at = indexOf(self.edited.enabled.items, id);
        if (on) {
            if (at != null) return;
            if (self.spelling(id) == null) return error.NotInstalled;
            if (self.edited.enabled.items.len == max_enabled) return error.SelectionFull;
            try self.edited.enabled.append(self.gpa, id);
        } else {
            _ = self.edited.enabled.orderedRemove(at orelse return);
        }
        self.invalidate();
    }

    /// Moves an enabled package to `to` in the player's order, clamped to its end. Any
    /// position is accepted: the resolver keeps dependencies first, and `preview` shows
    /// where the package actually lands (`mod-management.md` §4).
    pub fn move(self: *ModSet, id: ContentId, to: u32) Error!void {
        const enabled = &self.edited.enabled;
        const from = indexOf(enabled.items, id) orelse return error.NotEnabled;
        const target = @min(to, enabled.items.len - 1);
        if (target == from) return;
        _ = enabled.orderedRemove(from);
        enabled.insertAssumeCapacity(target, id);
        self.invalidate();
    }

    /// Whether the pending selection allows this version of this package's native code.
    pub fn consented(self: *const ModSet, id: ContentId, version: u32) bool {
        return self.edited.consentAt(id, version) != null;
    }

    /// Gives or refuses consent for one version, pending like any other change. A refusal is
    /// remembered, so the next start does not ask again; with no room to remember it, the
    /// consent is withdrawn all the same and the call says `SelectionFull`. **The host's
    /// alone**: nothing a mod can reach calls this (ADR-0040 decision 5).
    pub fn setConsent(self: *ModSet, id: ContentId, version: u32, on: bool) Error!void {
        if (!on) self.edited.withdraw(id, version);
        return self.edit(id, version, .{ .native = on });
    }

    /// What the pending selection answers about one version's grants, or null when the player
    /// was never asked about it.
    pub fn answer(self: *const ModSet, id: ContentId, version: u32) ?Answer {
        const at = self.edited.answerAt(id, version) orelse return null;
        return self.edited.answers.items[at].answer;
    }

    /// Allows and refuses grants for one version, pending like any other change. A grant in
    /// neither set keeps the answer it had. **The host's alone**, as `setConsent` is
    /// (ADR-0114 decision 5).
    ///
    /// It marks the package as asked, native code included, so a screen that offers this for
    /// a native mod shows its consent beside it.
    pub fn setAnswer(self: *ModSet, id: ContentId, version: u32, given: Answer) AnswerError!void {
        if (given.allowed.intersectWith(given.refused).count() != 0) return error.BothWays;
        return self.edit(id, version, .{ .grants = given });
    }

    fn edit(self: *ModSet, id: ContentId, version: u32, reply: Reply) Error!void {
        if (self.spelling(id) == null) return error.NotInstalled;
        try self.edited.reserve(self.gpa, id, version, reply);
        self.edited.settle(id, version, reply);
    }

    // -- this start's questions --------------------------------------------------

    /// What the player has to be asked before this session runs any mod's code, in load
    /// order: native code with neither consent nor a refusal, and grants wanted with no
    /// answer, for the version loaded. The caller frees the slice.
    ///
    /// Not asked about: a required package, which is the host's own choice and whose policy is
    /// the host's; a package with no code to use a grant, or with both kinds, which no loader
    /// runs; and the grants of a mod whose native code was refused. A package the environment
    /// enabled is asked about like any other.
    pub fn unanswered(self: *const ModSet, gpa: Allocator) Allocator.Error![]Question {
        var out: std.ArrayList(Question) = .empty;
        errdefer out.deinit(gpa);
        for (self.session.?.order) |*entry| {
            if (!self.isAsked(entry)) continue;
            const at = self.started.answerAt(entry.id, entry.version);
            const unconsented = entry.native != null and self.started.consentAt(entry.id, entry.version) == null;
            if (unconsented and at != null) continue;
            var wants = entry.wants;
            if (at) |i| {
                const given = self.started.answers.items[i].answer;
                wants = wants.differenceWith(given.allowed).differenceWith(given.refused);
            }
            if (!unconsented and wants.count() == 0) continue;
            try out.append(gpa, .{ .entry = entry, .native = unconsented, .wants = wants });
        }
        return out.toOwnedSlice(gpa);
    }

    /// Answers one package's question for this session, before the host loads its code, and
    /// for the player's selection too when it is still the one this session started from.
    /// Nothing is written until `saveAnswers`, and what cannot be written still holds for
    /// this session.
    pub fn answerNow(self: *ModSet, id: ContentId, reply: Reply) AnswerError!void {
        if (reply.grants.allowed.intersectWith(reply.grants.refused).count() != 0) return error.BothWays;
        const entry = self.sessionEntry(id) orelse return error.NotLoaded;
        if (!self.isAsked(entry)) return error.NotLoaded;
        const version = entry.version;

        // Room everywhere first, so a full list changes nothing anywhere.
        const mirrored = self.pending_key == self.started_key;
        try self.started.reserve(self.gpa, id, version, reply);
        if (mirrored) try self.edited.reserve(self.gpa, id, version, reply);
        const listed = for (self.unsaved.items) |u| {
            if (u.id.eql(id)) break true;
        } else false;
        if (!listed) try self.unsaved.append(self.gpa, .{ .id = id, .version = version });

        self.started.settle(id, version, reply);
        if (mirrored) self.edited.settle(id, version, reply);
    }

    /// Writes what `answerNow` settled to the profile this session started from, and nothing
    /// else: the player's other pending edits stay pending. Entry by entry over the file as it
    /// is now, so an answer another instance gave about another mod is kept. A fresh profile
    /// is written for the first time by this.
    pub fn saveAnswers(self: *ModSet) Error!void {
        if (self.unsaved.items.len == 0) return;
        const store = if (self.store) |*s| s else return error.NoProfiles;
        const key = self.started_key orelse return error.NoProfiles;
        const fresh = key == self.saved_key and self.fresh_name != null;
        var arena: std.heap.ArenaAllocator = .init(self.gpa);
        defer arena.deinit();

        var file: Selection = .{};
        defer file.deinit(self.gpa);
        var name: []const u8 = undefined;
        if (fresh) {
            name = self.fresh_name.?;
            try file.copyFrom(self.gpa, &self.saved);
        } else {
            var profile = try self.readProfile(key);
            defer profile.deinit();
            name = try arena.allocator().dupe(u8, profile.contents.name);
            try self.fill(&file, profile.contents);
        }
        // Both sides are said the same way, so they differ by the answers alone and the merge
        // writes no other field.
        const baseline = if (fresh) null else try self.contentsOf(arena.allocator(), &file, name);
        try self.layUnsaved(&file);
        const ours = try self.contentsOf(arena.allocator(), &file, name);

        // What this process holds of that file follows the write, prepared before it so that
        // nothing can fail in between.
        var saved: Selection = .{};
        defer saved.deinit(self.gpa);
        try saved.copyFrom(self.gpa, &self.saved);
        if (key == self.saved_key) try self.layUnsaved(&saved);
        var base: Selection = .{};
        defer base.deinit(self.gpa);
        try base.copyFrom(self.gpa, &self.base);
        if (key == self.pending_key) try self.layUnsaved(&base);

        try store.write(self.gpa, key, ours, baseline);
        std.mem.swap(Selection, &saved, &self.saved);
        std.mem.swap(Selection, &base, &self.base);
        if (fresh) self.fresh_name = null;
        self.unsaved.clearRetainingCapacity();
        try self.refresh();
    }

    fn layUnsaved(self: *const ModSet, onto: *Selection) Error!void {
        for (self.unsaved.items) |u| try onto.take(self.gpa, &self.started, u.id, u.version);
    }

    /// Whether the player allows the native library this session's copy of `id` names. A host
    /// opens no library this is false for.
    pub fn allowsNative(self: *const ModSet, id: ContentId) bool {
        const entry = self.sessionEntry(id) orelse return false;
        return entry.native != null and self.started.consentAt(id, entry.version) != null;
    }

    /// The grants to put in the policy a host gives this session's copy of `id`: what its
    /// manifest wants and the player allowed, for the version loaded, and nothing for a
    /// package nobody was asked about.
    pub fn grantsFor(self: *const ModSet, id: ContentId) mod.GrantSet {
        const entry = self.sessionEntry(id) orelse return .initEmpty();
        const at = self.started.answerAt(id, entry.version) orelse return .initEmpty();
        return self.started.answers.items[at].answer.allowed.intersectWith(entry.wants);
    }

    /// Discards every pending change, the profile selected included.
    pub fn revert(self: *ModSet) Allocator.Error!void {
        try self.edited.copyFrom(self.gpa, &self.saved);
        try self.base.copyFrom(self.gpa, &self.saved);
        self.pending_key = self.saved_key;
        self.invalidate();
    }

    /// What the next start would load: the pending selection resolved, with this session's
    /// environment override, which the next start in the same environment applies too.
    ///
    /// Its diagnostics are discarded: they say again what its skips already carry, and
    /// `start` logged them once for the session.
    pub fn preview(self: *ModSet) mod.resolve_mod.Error!*const mod.Resolution {
        if (self.preview_cache) |*cached| return cached;
        var diags: Diagnostics = .init(self.gpa, .default);
        defer diags.deinit(self.gpa);

        const enabled = self.edited.enabled.items;
        const request = try self.gpa.alloc(ContentId, enabled.len + self.extra.items.len);
        defer self.gpa.free(request);
        @memcpy(request[0..enabled.len], enabled);
        var n = enabled.len;
        for (self.extra.items) |id| {
            if (contains(enabled, id)) continue;
            request[n] = id;
            n += 1;
        }
        self.preview_cache = try mod.resolve(self.gpa, self.candidates, .{ .required = self.required, .enabled = request[0..n] }, &diags);
        return &self.preview_cache.?;
    }

    /// Who overrides whom in `preview`'s order, from each package's record table.
    pub fn conflicts(self: *ModSet) mod.resolve_mod.Error!*const mod.Conflicts {
        if (self.conflicts_cache) |*cached| return cached;
        const order = (try self.preview()).order;
        var diags: Diagnostics = .init(self.gpa, .default);
        defer diags.deinit(self.gpa);
        self.conflicts_cache = try mod.conflicts(self.gpa, self.os, order, self.read_options, &diags);
        // Rare, and not carried by the report beyond `readable`: a package gone or damaged
        // since discovery.
        for (diags.items.items) |d| log.warn("{s}", .{d.message});
        return &self.conflicts_cache.?;
    }

    /// This session's load order as `app.Config.content` takes it. The strings are
    /// borrowed from this set, which outlives the call to `Engine.init` that copies them;
    /// the caller frees the slice alone.
    pub fn contentPackages(self: *const ModSet, gpa: Allocator) Allocator.Error![]engine_mod.ContentPackage {
        const order = self.session.?.order;
        const out = try gpa.alloc(engine_mod.ContentPackage, order.len);
        for (out, order) |*p, entry| p.* = .{ .base_dir = entry.base_dir, .file = entry.file, .root = entry.root };
        return out;
    }

    // -- profiles ----------------------------------------------------------------

    /// Takes `store` and starts from profile `active`, the key the host saved.
    ///
    /// A key that is missing or unusable falls back to the first usable profile, then to a
    /// fresh one holding `fresh`, with a warning; a first run with no key and no profiles
    /// takes the fresh one silently (ADR-0040 decision 1). A fresh profile is not written
    /// until the player changes something or the host calls `saveFresh`: starting writes
    /// nothing.
    ///
    /// `fresh` is the host's. Its name is a string a player reads. Its selection is empty,
    /// unless the host is moving a selection out of older settings: then the move happens
    /// only when no profile exists yet, so doing it twice creates nothing twice
    /// (`mod-management.md` §6).
    pub fn attachProfiles(self: *ModSet, store: profiles.Store, active: ?u32, fresh: profiles.Contents) Error!void {
        std.debug.assert(self.store == null);
        // Owned from here, whatever follows: `deinit` closes it.
        self.store = store;
        if (!profiles.validName(fresh.name)) return error.InvalidName;
        try self.refresh();

        var tried: ?u32 = null;
        if (active) |key| {
            tried = key;
            if (try self.useProfile(key)) return;
            log.warn("profile {d} cannot be used; starting from another", .{key});
        }
        for (self.listing.?.entries) |entry| {
            if (entry.problem != null or entry.key == tried) continue;
            if (try self.useProfile(entry.key)) return;
        }

        const key = self.nextKey() orelse return error.TooManyProfiles;
        if (active != null or self.listing.?.entries.len != 0) {
            log.warn("no profile could be used; starting from a fresh one", .{});
        }
        self.fresh_name = try self.strings.allocator().dupe(u8, fresh.name);
        self.saved_key = key;
        try self.fill(&self.saved, fresh);
        try self.revert();
        try self.rebuildEntries();
    }

    /// Whether the saved profile is a fresh one no file holds yet.
    pub fn savedIsFresh(self: *const ModSet) bool {
        return self.fresh_name != null;
    }

    /// Writes the saved profile when it is a fresh one, and does nothing otherwise. A host
    /// that moved a selection into it calls this, so the next start finds it on disk.
    pub fn saveFresh(self: *ModSet) Error!void {
        const name = self.fresh_name orelse return;
        const store = if (self.store) |*s| s else return error.NoProfiles;
        var arena: std.heap.ArenaAllocator = .init(self.gpa);
        defer arena.deinit();
        try store.write(self.gpa, self.saved_key.?, try self.contentsOf(arena.allocator(), &self.saved, name), null);
        self.fresh_name = null;
        try self.refresh();
    }

    /// Every profile, by key: the files found, with any problem, and the saved profile
    /// when it is still a fresh one no file holds.
    pub fn profileList(self: *const ModSet) []const profiles.Entry {
        return self.entries.items;
    }

    /// The profile the next start uses, as saved. The host keeps this key in its settings.
    pub fn savedProfile(self: *const ModSet) ?u32 {
        return self.saved_key;
    }

    /// The profile the player has selected, which `apply` saves.
    pub fn pendingProfile(self: *const ModSet) ?u32 {
        return self.pending_key;
    }

    /// Makes profile `key` the pending one, and its selection the pending selection. Edits
    /// not applied are dropped, as switching away from them says; selecting the saved
    /// profile is `revert`.
    pub fn selectProfile(self: *ModSet, key: u32) Error!void {
        _ = self.store orelse return error.NoProfiles;
        if (key == self.saved_key) return self.revert();
        var profile = try self.readProfile(key);
        defer profile.deinit();
        try self.fill(&self.base, profile.contents);
        try self.edited.copyFrom(self.gpa, &self.base);
        self.pending_key = key;
        self.invalidate();
    }

    /// Writes a new profile under the smallest unused key and returns the key: empty, or a
    /// copy of `copy_of` as the player sees it, pending edits included when it is the
    /// pending one. Selects nothing.
    pub fn createProfile(self: *ModSet, name: []const u8, copy_of: ?u32) Error!u32 {
        if (self.store == null) return error.NoProfiles;
        if (!profiles.validName(name)) return error.InvalidName;
        const key = self.nextKey() orelse return error.TooManyProfiles;

        var arena: std.heap.ArenaAllocator = .init(self.gpa);
        defer arena.deinit();
        const contents: profiles.Contents = if (copy_of) |source| blk: {
            if (source == self.pending_key) break :blk try self.contentsOf(arena.allocator(), &self.edited, name);
            if (source == self.saved_key and self.fresh_name != null) break :blk try self.contentsOf(arena.allocator(), &self.saved, name);
            var profile = try self.readProfile(source);
            defer profile.deinit();
            var copied = try copyContents(arena.allocator(), profile.contents);
            copied.name = name;
            break :blk copied;
        } else .{ .name = name };
        try self.store.?.write(self.gpa, key, contents, null);
        try self.refresh();
        return key;
    }

    /// Writes a new profile that enables `packages` in their order, and returns its key: a
    /// save's package set, for a player who wants to play it as it was made. Selects nothing.
    ///
    /// **`packages` is untrusted, and is taken for its ids and their order alone** (ADR-0114
    /// decision 4). A package that is not installed keeps its place; a required one is left
    /// out, and a repeat keeps its first place. Consents and answers are the player's own,
    /// copied from the pending selection for each package named, and only for the version
    /// installed here. A spelling that is no content id, or more packages than a selection
    /// may enable, refuses the whole list.
    pub fn createProfileFrom(self: *ModSet, name: []const u8, packages: []const []const u8) Error!u32 {
        if (self.store == null) return error.NoProfiles;
        if (!profiles.validName(name)) return error.InvalidName;
        const key = self.nextKey() orelse return error.TooManyProfiles;

        var made: Selection = .{};
        defer made.deinit(self.gpa);
        try self.fill(&made, .{ .name = name, .enabled = packages });
        for (made.enabled.items) |id| {
            const version = self.installedVersion(id) orelse continue;
            if (self.edited.consentAt(id, version)) |at| try made.consents.append(self.gpa, self.edited.consents.items[at]);
            if (self.edited.answerAt(id, version)) |at| try made.answers.append(self.gpa, self.edited.answers.items[at]);
        }
        var arena: std.heap.ArenaAllocator = .init(self.gpa);
        defer arena.deinit();
        try self.store.?.write(self.gpa, key, try self.contentsOf(arena.allocator(), &made, name), null);
        try self.refresh();
        return key;
    }

    /// Gives profile `key` a new display name, written at once. A fresh profile is written
    /// for the first time by this.
    pub fn renameProfile(self: *ModSet, key: u32, name: []const u8) Error!void {
        const store = if (self.store) |*s| s else return error.NoProfiles;
        if (!profiles.validName(name)) return error.InvalidName;
        var arena: std.heap.ArenaAllocator = .init(self.gpa);
        defer arena.deinit();

        if (key == self.saved_key and self.fresh_name != null) {
            try store.write(self.gpa, key, try self.contentsOf(arena.allocator(), &self.saved, name), null);
            self.fresh_name = null;
        } else {
            // Merged over the file: only the name is this process's change.
            var profile = try self.readProfile(key);
            defer profile.deinit();
            var contents = profile.contents;
            contents.name = name;
            try store.write(self.gpa, key, contents, profile.contents);
        }
        try self.refresh();
    }

    /// Deletes profile `key`'s file, unusable ones included. Never the saved profile or the
    /// pending one, so never the last.
    pub fn deleteProfile(self: *ModSet, key: u32) Error!void {
        const store = if (self.store) |*s| s else return error.NoProfiles;
        if (key == self.saved_key or key == self.pending_key) return error.ProfileInUse;
        if (self.listing.?.find(key) == null) return error.UnknownProfile;
        try store.remove(key);
        try self.refresh();
    }

    /// Writes the pending selection to the pending profile, which the next start uses.
    /// This session is unchanged (ADR-0040): `loaded` still says what it started with.
    ///
    /// Merged over the file as it is now: the enabled list, the consents and the answers are
    /// written only when this process changed them, and the name never is.
    pub fn apply(self: *ModSet) Error!void {
        const store = if (self.store) |*s| s else return error.NoProfiles;
        const key = self.pending_key.?;
        const name = self.nameOf(key) orelse return error.UnknownProfile;
        const fresh = key == self.saved_key and self.fresh_name != null;
        var arena: std.heap.ArenaAllocator = .init(self.gpa);
        defer arena.deinit();
        const ours = try self.contentsOf(arena.allocator(), &self.edited, name);
        const baseline = if (fresh) null else try self.contentsOf(arena.allocator(), &self.base, name);
        try store.write(self.gpa, key, ours, baseline);

        // Also when a written profile takes over from a fresh one nothing ever wrote: the name
        // was that one's, and kept, it would make this one read as unwritten.
        self.fresh_name = null;
        self.saved_key = key;
        try self.saved.copyFrom(self.gpa, &self.edited);
        try self.base.copyFrom(self.gpa, &self.edited);
        // The player's later word on the profile this session's answers were for.
        if (key == self.started_key) self.unsaved.clearRetainingCapacity();
        try self.refresh();
    }

    // -- inside ------------------------------------------------------------------

    fn isRequired(self: *const ModSet, id: ContentId) bool {
        return contains(self.required, id);
    }

    fn sessionEntry(self: *const ModSet, id: ContentId) ?*const mod.Entry {
        const session = if (self.session) |*s| s else return null;
        for (session.order) |*entry| if (entry.id.eql(id)) return entry;
        return null;
    }

    /// Whether what `entry` may do is a player's to answer: it is theirs to enable, and it
    /// has one kind of code, which is what a loader runs.
    fn isAsked(self: *const ModSet, entry: *const mod.Entry) bool {
        return !self.isRequired(entry.id) and (entry.native != null) != (entry.script != null);
    }

    /// The version of `id` that would load: the installed copy's, or the player's when it is
    /// the only one. Two of the player's copies load neither (`mod.resolve`).
    fn installedVersion(self: *const ModSet, id: ContentId) ?u32 {
        var user: ?u32 = null;
        var copies: u32 = 0;
        for (self.list) |item| {
            const manifest = item.candidate.manifest;
            if (!manifest.id.eql(id)) continue;
            if (item.candidate.origin == .installed) return manifest.version;
            user = manifest.version;
            copies += 1;
        }
        return if (copies == 1) user else null;
    }

    fn invalidate(self: *ModSet) void {
        if (self.conflicts_cache) |*c| c.deinit();
        self.conflicts_cache = null;
        if (self.preview_cache) |*p| p.deinit();
        self.preview_cache = null;
    }

    /// An id for a spelling, remembering the spelling.
    fn learn(self: *ModSet, text: []const u8) Error!ContentId {
        const id = data.contentId(text) catch return error.InvalidId;
        const gop = try self.spellings.getOrPut(self.gpa, id.hash);
        if (!gop.found_existing) gop.value_ptr.* = try self.strings.allocator().dupe(u8, text);
        return id;
    }

    /// Replaces `selection` with `contents`, in its order, without repeats or required ids.
    fn fill(self: *ModSet, selection: *Selection, contents: profiles.Contents) Error!void {
        selection.enabled.clearRetainingCapacity();
        for (contents.enabled) |text| {
            const id = try self.learn(text);
            if (self.isRequired(id) or contains(selection.enabled.items, id)) continue;
            if (selection.enabled.items.len == max_enabled) return error.SelectionFull;
            try selection.enabled.append(self.gpa, id);
        }
        selection.consents.clearRetainingCapacity();
        for (contents.consents) |c| {
            if (selection.consents.items.len == max_consents) return error.SelectionFull;
            try selection.consents.append(self.gpa, .{ .id = try self.learn(c.id), .version = c.version });
        }
        selection.answers.clearRetainingCapacity();
        for (contents.grants) |g| {
            if (selection.answers.items.len == max_answers) return error.SelectionFull;
            var entry: Answered = .{ .id = try self.learn(g.id), .version = g.version };
            entry.unknown_allowed = try self.sortNames(g.allowed, &entry.answer.allowed);
            entry.unknown_refused = try self.sortNames(g.refused, &entry.answer.refused);
            try selection.answers.append(self.gpa, entry);
        }
    }

    /// Puts the names this build has in `known`, and returns the others, kept.
    fn sortNames(self: *ModSet, list: []const []const u8, known: *mod.GrantSet) Allocator.Error![]const []const u8 {
        var unknown: std.ArrayList([]const u8) = .empty;
        const strings = self.strings.allocator();
        for (list) |name| {
            if (mod.Grant.fromName(name)) |grant| known.insert(grant) else try unknown.append(strings, try strings.dupe(u8, name));
        }
        return unknown.items;
    }

    /// A selection as a profile's contents, its strings borrowed from this set.
    fn contentsOf(self: *const ModSet, arena: Allocator, selection: *const Selection, name: []const u8) Allocator.Error!profiles.Contents {
        const enabled = try arena.alloc([]const u8, selection.enabled.items.len);
        for (enabled, selection.enabled.items) |*text, id| text.* = self.spelling(id).?;
        const consents = try arena.alloc(profiles.Consent, selection.consents.items.len);
        for (consents, selection.consents.items) |*out, c| out.* = .{ .id = self.spelling(c.id).?, .version = c.version };
        const grants = try arena.alloc(profiles.Grants, selection.answers.items.len);
        for (grants, selection.answers.items) |*out, a| out.* = .{
            .id = self.spelling(a.id).?,
            .version = a.version,
            .allowed = try grantNames(arena, a.answer.allowed, a.unknown_allowed),
            .refused = try grantNames(arena, a.answer.refused, a.unknown_refused),
        };
        return .{ .name = name, .enabled = enabled, .consents = consents, .grants = grants };
    }

    /// Reads profile `key` and makes it the saved and pending one. False when it cannot be
    /// used.
    fn useProfile(self: *ModSet, key: u32) Error!bool {
        var profile = self.readProfile(key) catch |err| switch (err) {
            error.UnknownProfile, error.ProfileUnreadable => return false,
            else => return err,
        };
        defer profile.deinit();
        self.fill(&self.saved, profile.contents) catch |err| switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            else => return false,
        };
        self.saved_key = key;
        try self.revert();
        return true;
    }

    fn readProfile(self: *ModSet, key: u32) Error!profiles.Profile {
        const store = if (self.store) |*s| s else return error.NoProfiles;
        return store.read(self.gpa, key) catch |err| switch (err) {
            error.OutOfMemory => error.OutOfMemory,
            error.Absent => error.UnknownProfile,
            else => error.ProfileUnreadable,
        };
    }

    /// The smallest key neither a file nor a fresh profile holds.
    fn nextKey(self: *const ModSet) ?u32 {
        var key: u32 = 1;
        while (key <= profiles.max_profiles) : (key += 1) {
            if (self.listing.?.find(key) != null) continue;
            if (self.fresh_name != null and key == self.saved_key) continue;
            return key;
        }
        return null;
    }

    fn nameOf(self: *const ModSet, key: u32) ?[]const u8 {
        for (self.entries.items) |e| if (e.key == key and e.problem == null) return e.name;
        return null;
    }

    fn refresh(self: *ModSet) Allocator.Error!void {
        const listing = try self.store.?.list(self.gpa);
        if (self.listing) |*old| old.deinit();
        self.listing = listing;
        try self.rebuildEntries();
    }

    fn rebuildEntries(self: *ModSet) Allocator.Error!void {
        self.entries.clearRetainingCapacity();
        try self.entries.appendSlice(self.gpa, self.listing.?.entries);
        if (self.fresh_name) |name| {
            var at: usize = 0;
            while (at < self.entries.items.len and self.entries.items[at].key < self.saved_key.?) at += 1;
            try self.entries.insert(self.gpa, at, .{ .key = self.saved_key.?, .name = name });
        }
    }
};

fn copyContents(arena: Allocator, contents: profiles.Contents) Allocator.Error!profiles.Contents {
    const enabled = try arena.alloc([]const u8, contents.enabled.len);
    for (enabled, contents.enabled) |*out, text| out.* = try arena.dupe(u8, text);
    const consents = try arena.alloc(profiles.Consent, contents.consents.len);
    for (consents, contents.consents) |*out, c| out.* = .{ .id = try arena.dupe(u8, c.id), .version = c.version };
    const grants = try arena.alloc(profiles.Grants, contents.grants.len);
    for (grants, contents.grants) |*out, g| out.* = .{
        .id = try arena.dupe(u8, g.id),
        .version = g.version,
        .allowed = try copyNames(arena, g.allowed),
        .refused = try copyNames(arena, g.refused),
    };
    return .{ .name = contents.name, .enabled = enabled, .consents = consents, .grants = grants };
}

fn copyNames(arena: Allocator, list: []const []const u8) Allocator.Error![]const []const u8 {
    const out = try arena.alloc([]const u8, list.len);
    for (out, list) |*to, name| to.* = try arena.dupe(u8, name);
    return out;
}

/// A set's names as a profile stores them: this build's in published order, then the ones it
/// does not have, as they were found.
fn grantNames(arena: Allocator, known: mod.GrantSet, unknown: []const []const u8) Allocator.Error![]const []const u8 {
    const out = try arena.alloc([]const u8, known.count() + unknown.len);
    var n: usize = 0;
    var it = known.iterator();
    while (it.next()) |grant| : (n += 1) out[n] = @tagName(grant);
    @memcpy(out[n..], unknown);
    return out;
}

fn namesEql(a: []const []const u8, b: []const []const u8) bool {
    if (a.len != b.len) return false;
    for (a, b) |x, y| if (!std.mem.eql(u8, x, y)) return false;
    return true;
}

fn indexOf(ids: []const ContentId, id: ContentId) ?usize {
    for (ids, 0..) |each, i| if (each.eql(id)) return i;
    return null;
}

fn contains(ids: []const ContentId, id: ContentId) bool {
    return indexOf(ids, id) != null;
}

// -- tests -------------------------------------------------------------------------

const testing = std.testing;

fn cid(name: []const u8) ContentId {
    return ContentId.fromString(name);
}

/// Two roots on disk, an installation and a player's `mods/`, filled with compiled
/// packages.
const Fixture = struct {
    tmp: testing.TmpDir,
    installed_dir: []u8,
    user_dir: []u8,
    /// The application's user data, where profiles live. Not created until written.
    data_dir: []u8,
    os: *Os,
    registry: data.Registry,
    diags: Diagnostics,

    fn init() !Fixture {
        const gpa = testing.allocator;
        var tmp = testing.tmpDir(.{});
        errdefer tmp.cleanup();
        var path_buf: [std.Io.Dir.max_path_bytes]u8 = undefined;
        const len = try tmp.dir.realPath(testing.io, &path_buf);
        const installed_dir = try platform.os.joinPath(gpa, &.{ path_buf[0..len], "install" });
        errdefer gpa.free(installed_dir);
        const user_dir = try platform.os.joinPath(gpa, &.{ path_buf[0..len], "mods" });
        errdefer gpa.free(user_dir);
        const data_dir = try platform.os.joinPath(gpa, &.{ path_buf[0..len], "data" });
        errdefer gpa.free(data_dir);
        const os = try Os.init(gpa, .{});
        errdefer os.deinit();
        try os.createDirPath(installed_dir);
        try os.createDirPath(user_dir);
        var registry: data.Registry = .init(gpa, .default);
        errdefer registry.deinit(gpa);
        try mod.schemas.registerAll(gpa, &registry);
        return .{
            .tmp = tmp,
            .installed_dir = installed_dir,
            .user_dir = user_dir,
            .data_dir = data_dir,
            .os = os,
            .registry = registry,
            .diags = .init(gpa, .default),
        };
    }

    fn deinit(self: *Fixture) void {
        const gpa = testing.allocator;
        self.diags.deinit(gpa);
        self.registry.deinit(gpa);
        self.os.deinit();
        gpa.free(self.data_dir);
        gpa.free(self.user_dir);
        gpa.free(self.installed_dir);
        self.tmp.cleanup();
    }

    fn write(self: *Fixture, dir: []const u8, file: []const u8, name: []const u8, source: []const u8) !void {
        const gpa = testing.allocator;
        const colon = std.mem.indexOfScalar(u8, name, ':').?;
        var doc = try data.parser.parse(gpa, "test.fdt", source, .{ .namespace = name[0..colon] }, &self.diags);
        defer doc.deinit(gpa);
        // The header's version and the manifest's have to agree.
        const digit = std.mem.indexOf(u8, source, " version ").? + " version ".len;
        var package = try data.check.Package.init(gpa, name, source[digit] - '0', .default);
        defer package.deinit(gpa);
        try package.addDocument(gpa, &doc, &self.registry, &self.diags);
        var bytes: std.ArrayList(u8) = .empty;
        defer bytes.deinit(gpa);
        try data.fpk.write(gpa, &package, &self.registry, &bytes);
        const path = try platform.os.joinPath(gpa, &.{ dir, file });
        defer gpa.free(path);
        try self.os.writeFile(path, bytes.items);
    }

    /// The game's two required packages installed with a mod of its own, and in `mods/`:
    /// a copy of that mod, two more mods, and one mod twice.
    fn standard(self: *Fixture) !void {
        try self.write(self.installed_dir, "core.fpk", "foundry:core",
            \\foundry:mod foundry:core { name "Core" version 1 license "MIT" }
        );
        try self.write(self.installed_dir, "game.fpk", "game:content",
            \\foundry:mod game:content { name "Game" version 1 license "MIT" requires [ { id foundry:core } ] }
            \\@schema game:thing { v u32 }
            \\game:thing game:lamp { v 1 }
            \\game:thing game:floor { v 2 }
        );
        try self.write(self.installed_dir, "lamps.fpk", "lamps:content",
            \\foundry:mod lamps:content { name "Lamps" version 1 license "MIT" requires [ { id game:content } ] }
            \\game:thing game:lamp { v 10 }
        );
        try self.write(self.user_dir, "lamps.fpk", "lamps:content",
            \\foundry:mod lamps:content { name "Lamps, again" version 1 license "MIT" }
        );
        try self.write(self.user_dir, "night.fpk", "night:content",
            \\foundry:mod night:content { name "Night" version 1 license "MIT" requires [ { id game:content } ] }
            \\game:thing game:lamp { v 20 }
            \\game:thing game:floor { v 21 }
        );
        try self.write(self.user_dir, "rug.fpk", "rug:content",
            \\foundry:mod rug:content { name "Rug" version 1 license "MIT" requires [ { id game:content } ] }
            \\game:thing game:floor { v 30 }
        );
        try self.write(self.user_dir, "twice.fpk", "twice:content",
            \\foundry:mod twice:content { name "Twice" version 1 license "MIT" }
        );
        try self.write(self.user_dir, "twice-copy.fpk", "twice:content",
            \\foundry:mod twice:content { name "Twice" version 1 license "MIT" }
        );
        try testing.expect(!self.diags.failed);
    }

    /// `standard`, with code in `mods/` to be asked about: `gull`, native, `wisp`, a script,
    /// and three the player is never asked about.
    fn withCode(self: *Fixture, gull: []const u8) !void {
        try self.standard();
        try self.write(self.user_dir, "gull.fpk", "gull:content", gull);
        try self.write(self.user_dir, "wisp.fpk", "wisp:content",
            \\foundry:mod wisp:content { name "Wisp" version 4 license "MIT" abi { min 10 } script { entry wisp:main binding 3 } wants [ "shadows" ] }
        );
        try self.write(self.user_dir, "still.fpk", "still:content",
            \\foundry:mod still:content { name "No code" version 1 license "MIT" wants [ "camera" ] }
        );
        try self.write(self.user_dir, "both.fpk", "both:content",
            \\foundry:mod both:content { name "Both" version 1 license "MIT" native "both" abi { min 10 } script { entry both:main binding 3 } wants [ "camera" ] }
        );
        try self.write(self.user_dir, "plain.fpk", "plain:content",
            \\foundry:mod plain:content { name "Wants nothing" version 1 license "MIT" abi { min 10 } script { entry plain:main binding 3 } wants [ "time_travel" ] }
        );
        try testing.expect(!self.diags.failed);
    }

    fn open(self: *Fixture, roots: []const Root) !ModSet {
        return ModSet.init(testing.allocator, self.os, roots, .{
            .required = &.{ cid("foundry:core"), cid("game:content") },
        }, &self.diags);
    }

    fn storeAt(self: *Fixture, persist: bool) !profiles.Store {
        return profiles.Store.open(testing.allocator, self.os, self.data_dir, persist);
    }

    /// A set over both roots, started from profile `active`.
    fn withProfiles(self: *Fixture, active: ?u32, persist: bool) !ModSet {
        const roots = self.grants();
        var set = try self.open(&roots);
        errdefer set.deinit();
        try set.attachProfiles(try self.storeAt(persist), active, .{ .name = "Default" });
        return set;
    }

    fn seed(self: *Fixture, key: u32, contents: profiles.Contents) !void {
        var store = try self.storeAt(true);
        defer store.deinit(testing.allocator);
        try store.write(testing.allocator, key, contents, null);
    }

    fn stored(self: *Fixture, key: u32) !profiles.Profile {
        var store = try self.storeAt(false);
        defer store.deinit(testing.allocator);
        return store.read(testing.allocator, key);
    }

    fn grants(self: *const Fixture) [2]Root {
        return .{
            .{ .dir = self.installed_dir, .origin = .installed },
            .{ .dir = self.user_dir, .origin = .user },
        };
    }
};

fn names(buf: [][]const u8, order: []const mod.Entry) [][]const u8 {
    for (order, 0..) |e, i| buf[i] = e.name;
    return buf[0..order.len];
}

test "two roots keep their origins, and a player's duplicates no longer stop the game" {
    var f = try Fixture.init();
    defer f.deinit();
    try f.standard();
    const roots = f.grants();
    var set = try f.open(&roots);
    defer set.deinit();

    try testing.expectEqual(@as(usize, 8), set.installed().len);
    var user: usize = 0;
    var required: usize = 0;
    for (set.installed()) |each| {
        if (each.candidate.origin == .user) user += 1;
        if (each.required) required += 1;
    }
    try testing.expectEqual(@as(usize, 5), user);
    try testing.expectEqual(@as(usize, 2), required);

    // A required package in a selection is dropped: it is not a choice.
    try set.restore(&.{ "night:content", "game:content", "lamps:content", "night:content" });
    try testing.expectEqualDeep(@as([]const ContentId, &.{ cid("night:content"), cid("lamps:content") }), set.pending());

    const loaded = try set.start(&.{}, &f.diags);
    var buf: [8][]const u8 = undefined;
    try testing.expectEqualDeep(
        @as([]const []const u8, &.{ "foundry:core", "game:content", "night:content", "lamps:content" }),
        names(&buf, loaded.order),
    );
    // The installed copy of `lamps` loads; the player's copy and both of `twice` do not,
    // and the game starts anyway.
    try testing.expectEqualStrings(f.installed_dir, loaded.order[3].base_dir);
    try testing.expectEqual(@as(usize, 3), loaded.skipped.len);
    try testing.expect(!f.diags.failed);

    const packages = try set.contentPackages(testing.allocator);
    defer testing.allocator.free(packages);
    try testing.expectEqual(@as(usize, 4), packages.len);
    try testing.expectEqualStrings("night.fpk", packages[2].file);
    try testing.expectEqualStrings(f.user_dir, packages[2].base_dir.?);
}

test "editing the selection changes the preview and the conflicts, never what loaded" {
    var f = try Fixture.init();
    defer f.deinit();
    try f.standard();
    const roots = f.grants();
    var set = try f.open(&roots);
    defer set.deinit();
    try set.restore(&.{"night:content"});
    _ = try set.start(&.{}, &f.diags);
    try testing.expect(!set.changed());

    var report = try set.conflicts();
    try testing.expectEqual(@as(usize, 2), report.contested.len);

    // `rug` enabled at the end wins the floor; moved to the front, `night` takes it back.
    try set.setEnabled(cid("rug:content"), true);
    try testing.expect(set.changed());
    var preview = try set.preview();
    var buf: [8][]const u8 = undefined;
    try testing.expectEqualDeep(
        @as([]const []const u8, &.{ "foundry:core", "game:content", "night:content", "rug:content" }),
        names(&buf, preview.order),
    );
    report = try set.conflicts();
    const floor = report.providers(cid("game:floor"));
    try testing.expectEqualStrings("rug:content", preview.order[floor[floor.len - 1]].name);

    try set.move(cid("rug:content"), 0);
    preview = try set.preview();
    report = try set.conflicts();
    const floor_again = report.providers(cid("game:floor"));
    try testing.expectEqualStrings("night:content", preview.order[floor_again[floor_again.len - 1]].name);

    // Past the end is the end.
    try set.move(cid("rug:content"), 99);
    try testing.expectEqualDeep(@as([]const ContentId, &.{ cid("night:content"), cid("rug:content") }), set.pending());

    // What loaded is untouched by any of it.
    try testing.expectEqual(@as(usize, 3), set.loaded().?.order.len);

    try set.revert();
    try testing.expect(!set.changed());
    try testing.expectEqualDeep(@as([]const ContentId, &.{cid("night:content")}), set.pending());

    try testing.expectError(error.Required, set.setEnabled(cid("game:content"), false));
    try testing.expectError(error.NotEnabled, set.move(cid("rug:content"), 0));
    try set.setEnabled(cid("night:content"), false);
    try set.setEnabled(cid("night:content"), false);
    try testing.expectEqual(@as(usize, 0), set.pending().len);
}

test "the environment's packages load for this session, and are never part of the selection" {
    var f = try Fixture.init();
    defer f.deinit();
    try f.standard();
    const roots = f.grants();
    var set = try f.open(&roots);
    defer set.deinit();
    try set.restore(&.{"night:content"});

    const loaded = try set.start(&.{ cid("rug:content"), cid("night:content"), cid("foundry:core") }, &f.diags);
    try testing.expectEqual(@as(usize, 4), loaded.order.len);
    try testing.expectEqualDeep(@as([]const ContentId, &.{cid("rug:content")}), set.environment());
    try testing.expectEqualDeep(@as([]const ContentId, &.{cid("night:content")}), set.pending());
    // So the preview carries it too, and nothing reads as a pending change.
    try testing.expectEqual(@as(usize, 4), (try set.preview()).order.len);
    try testing.expect(!set.changed());
}

test "roots in either order give byte-identical previews and conflicts" {
    var f = try Fixture.init();
    defer f.deinit();
    try f.standard();

    const forward = f.grants();
    const backward = [_]Root{ forward[1], forward[0] };
    var reference: ?[]u8 = null;
    defer if (reference) |r| testing.allocator.free(r);
    for ([_][]const Root{ &forward, &backward }) |roots| {
        var set = try f.open(roots);
        defer set.deinit();
        try set.restore(&.{ "rug:content", "twice:content", "night:content", "lamps:content" });
        _ = try set.start(&.{}, &f.diags);
        const text = try describe(&set);
        if (reference) |expected| {
            defer testing.allocator.free(text);
            try testing.expectEqualStrings(expected, text);
        } else reference = text;
    }
}

fn describe(set: *ModSet) ![]u8 {
    var out: std.Io.Writer.Allocating = .init(testing.allocator);
    errdefer out.deinit();
    const w = &out.writer;
    const preview = try set.preview();
    for (preview.order) |e| try w.print("load {s} {s}\n", .{ e.name, e.file });
    for (preview.skipped) |s| try w.print("skip {s} {t} {s}\n", .{ s.name, s.reason, s.file });
    const report = try set.conflicts();
    for (report.packages) |p| try w.print("{d} {d} {d}\n", .{ p.provides, p.wins, p.loses });
    for (report.contested) |r| {
        try w.print("{s}:", .{r.name});
        for (r.providers) |p| try w.print(" {s}", .{preview.order[p].name});
        try w.writeByte('\n');
    }
    return out.toOwnedSlice();
}

test "the mod set starts from the active profile, in the player's order, and falls back when it cannot" {
    var f = try Fixture.init();
    defer f.deinit();
    try f.standard();
    try f.seed(1, .{ .name = "Default", .enabled = &.{"night:content"} });
    try f.seed(2, .{ .name = "Rugs first", .enabled = &.{ "rug:content", "night:content" } });

    {
        var set = try f.withProfiles(2, true);
        defer set.deinit();
        try testing.expectEqual(@as(?u32, 2), set.savedProfile());
        try testing.expectEqualDeep(@as([]const ContentId, &.{ cid("rug:content"), cid("night:content") }), set.pending());
        // The player's order loads, not the alphabet's.
        const loaded = try set.start(&.{}, &f.diags);
        var buf: [8][]const u8 = undefined;
        try testing.expectEqualDeep(
            @as([]const []const u8, &.{ "foundry:core", "game:content", "rug:content", "night:content" }),
            names(&buf, loaded.order),
        );
    }
    {
        // A key whose file is gone falls back to the first profile that can be used.
        var set = try f.withProfiles(7, true);
        defer set.deinit();
        try testing.expectEqual(@as(?u32, 1), set.savedProfile());
        try testing.expectEqualDeep(@as([]const ContentId, &.{cid("night:content")}), set.pending());
    }
    {
        // So does one that cannot be read, which is listed with its problem and left alone.
        const path = try platform.os.joinPath(testing.allocator, &.{ f.data_dir, profiles.dir_name, "3.fset" });
        defer testing.allocator.free(path);
        try f.os.writeFile(path, "FSET, but not really");
        var set = try f.withProfiles(3, true);
        defer set.deinit();
        try testing.expectEqual(@as(?u32, 1), set.savedProfile());
        const list = set.profileList();
        try testing.expectEqual(@as(usize, 3), list.len);
        try testing.expectEqual(@as(?profiles.Problem, .damaged), list[2].problem);
        const after = try f.os.readFile(testing.allocator, path, 1024);
        defer testing.allocator.free(after);
        try testing.expectEqualStrings("FSET, but not really", after);
    }
}

test "a first run starts from a fresh profile, and writes nothing until the player does" {
    var f = try Fixture.init();
    defer f.deinit();
    try f.standard();
    var set = try f.withProfiles(null, true);
    defer set.deinit();

    try testing.expectEqual(@as(?u32, 1), set.savedProfile());
    try testing.expectEqual(@as(usize, 1), set.profileList().len);
    try testing.expectEqualStrings("Default", set.profileList()[0].name);
    try testing.expectEqual(@as(usize, 0), set.pending().len);
    try testing.expect(!f.os.exists(f.data_dir));

    try set.setEnabled(cid("night:content"), true);
    try set.apply();
    try testing.expect(!set.changed());
    var profile = try f.stored(1);
    defer profile.deinit();
    try testing.expectEqualStrings("Default", profile.contents.name);
    try testing.expectEqual(@as(usize, 1), profile.contents.enabled.len);
    try testing.expectEqual(@as(?profiles.Problem, null), set.profileList()[0].problem);
}

test "selecting, applying and reverting profiles; the order survives a round trip" {
    var f = try Fixture.init();
    defer f.deinit();
    try f.standard();
    try f.seed(1, .{ .name = "Default", .enabled = &.{"night:content"} });
    try f.seed(2, .{ .name = "Rugs first", .enabled = &.{ "rug:content", "night:content" } });

    {
        var set = try f.withProfiles(1, true);
        defer set.deinit();
        _ = try set.start(&.{}, &f.diags);

        try set.selectProfile(2);
        try testing.expectEqual(@as(?u32, 2), set.pendingProfile());
        try testing.expectEqualDeep(@as([]const ContentId, &.{ cid("rug:content"), cid("night:content") }), set.pending());
        try testing.expect(set.changed());
        try set.revert();
        try testing.expectEqual(@as(?u32, 1), set.pendingProfile());
        try testing.expect(!set.changed());

        try set.selectProfile(2);
        try set.setEnabled(cid("lamps:content"), true);
        try set.move(cid("lamps:content"), 0);
        try set.apply();
        try testing.expectEqual(@as(?u32, 2), set.savedProfile());
        try testing.expect(!set.changed());
        // This session still runs what it started with.
        try testing.expectEqual(@as(usize, 3), set.loaded().?.order.len);
    }

    // Written in the player's order, unsorted, and read back the same way.
    var profile = try f.stored(2);
    defer profile.deinit();
    const want = [_][]const u8{ "lamps:content", "rug:content", "night:content" };
    try testing.expectEqual(want.len, profile.contents.enabled.len);
    for (want, profile.contents.enabled) |a, b| try testing.expectEqualStrings(a, b);
    var untouched = try f.stored(1);
    defer untouched.deinit();
    try testing.expectEqual(@as(usize, 1), untouched.contents.enabled.len);

    var set = try f.withProfiles(2, true);
    defer set.deinit();
    try testing.expectEqualDeep(@as([]const ContentId, &.{ cid("lamps:content"), cid("rug:content"), cid("night:content") }), set.pending());
}

test "profiles are created, copied, renamed and deleted by key, and the ones in use are kept" {
    var f = try Fixture.init();
    defer f.deinit();
    try f.standard();
    try f.seed(1, .{ .name = "Default", .enabled = &.{"night:content"} });
    var set = try f.withProfiles(1, true);
    defer set.deinit();

    // A copy of the pending profile is what the player sees, edits included.
    try set.setEnabled(cid("rug:content"), true);
    try testing.expectEqual(@as(u32, 2), try set.createProfile("Empty", null));
    try testing.expectEqual(@as(u32, 3), try set.createProfile("Copy", 1));
    var copy = try f.stored(3);
    defer copy.deinit();
    try testing.expectEqual(@as(usize, 2), copy.contents.enabled.len);
    try testing.expectEqualStrings("rug:content", copy.contents.enabled[1]);
    var original = try f.stored(1);
    defer original.deinit();
    try testing.expectEqual(@as(usize, 1), original.contents.enabled.len);

    try set.renameProfile(3, "Renamed");
    try testing.expectEqualStrings("Renamed", set.profileList()[2].name);

    try testing.expectError(error.ProfileInUse, set.deleteProfile(1));
    try set.selectProfile(2);
    try testing.expectError(error.ProfileInUse, set.deleteProfile(2));
    try set.deleteProfile(3);
    try testing.expectEqual(@as(u32, 3), try set.createProfile("Again", null));

    try testing.expectError(error.InvalidName, set.createProfile("", null));
    try testing.expectError(error.InvalidName, set.renameProfile(1, "tab\there"));
    try testing.expectError(error.UnknownProfile, set.createProfile("From nothing", 42));
    try testing.expectError(error.UnknownProfile, set.renameProfile(9, "Nine"));
    try testing.expectError(error.UnknownProfile, set.deleteProfile(9));
}

test "consent is kept per version, and only a set with profiles applies" {
    var f = try Fixture.init();
    defer f.deinit();
    try f.standard();
    {
        var set = try f.withProfiles(null, true);
        defer set.deinit();
        try set.setConsent(cid("night:content"), 1, true);
        try testing.expect(set.consented(cid("night:content"), 1));
        try testing.expect(!set.consented(cid("night:content"), 2));
        try testing.expect(set.changed());
        try testing.expectError(error.NotInstalled, set.setConsent(cid("never:installed"), 1, true));
        try set.apply();
    }
    {
        var set = try f.withProfiles(1, true);
        defer set.deinit();
        try testing.expect(set.consented(cid("night:content"), 1));
        try testing.expect(!set.consented(cid("night:content"), 2));
        try set.setConsent(cid("night:content"), 1, false);
        try testing.expect(!set.consented(cid("night:content"), 1));
    }

    const roots = f.grants();
    var bare = try f.open(&roots);
    defer bare.deinit();
    try bare.restore(&.{"night:content"});
    try testing.expectError(error.NoProfiles, bare.apply());
    try testing.expectError(error.NoProfiles, bare.createProfile("P", null));
}

test "a run that may not write keeps every change in memory" {
    var f = try Fixture.init();
    defer f.deinit();
    try f.standard();
    try f.seed(1, .{ .name = "Default", .enabled = &.{"night:content"} });
    var set = try f.withProfiles(1, false);
    defer set.deinit();

    try set.setEnabled(cid("rug:content"), true);
    try testing.expectError(error.ReadOnly, set.apply());
    try testing.expectError(error.ReadOnly, set.createProfile("P", null));
    try testing.expect(set.changed());
    var profile = try f.stored(1);
    defer profile.deinit();
    try testing.expectEqual(@as(usize, 1), profile.contents.enabled.len);
}

test "a selection moved out of older settings becomes the first profile, once" {
    var f = try Fixture.init();
    defer f.deinit();
    try f.standard();
    const carried: profiles.Contents = .{ .name = "Default", .enabled = &.{ "night:content", "rug:content" } };
    const roots = f.grants();

    {
        var set = try f.open(&roots);
        defer set.deinit();
        try set.attachProfiles(try f.storeAt(true), null, carried);
        try testing.expect(set.savedIsFresh());
        try testing.expectEqualDeep(@as([]const ContentId, &.{ cid("night:content"), cid("rug:content") }), set.pending());
        try set.saveFresh();
        try testing.expect(!set.savedIsFresh());
        try set.saveFresh();
    }
    {
        // The same move again, as a second start before settings were ever saved: the
        // profile exists now, so it is used and nothing is created.
        var set = try f.open(&roots);
        defer set.deinit();
        try set.attachProfiles(try f.storeAt(true), null, carried);
        try testing.expect(!set.savedIsFresh());
        try testing.expectEqual(@as(usize, 1), set.profileList().len);
        try testing.expectEqualDeep(@as([]const ContentId, &.{ cid("night:content"), cid("rug:content") }), set.pending());
    }
}

test "two instances editing one profile keep each other's changes to different fields" {
    var f = try Fixture.init();
    defer f.deinit();
    try f.standard();
    try f.seed(1, .{ .name = "Default", .enabled = &.{"night:content"} });
    var a = try f.withProfiles(1, true);
    defer a.deinit();
    var b = try f.withProfiles(1, true);
    defer b.deinit();

    try a.setEnabled(cid("rug:content"), true);
    try a.apply();
    // `b` read the profile before `a` wrote it, and changes other fields.
    try b.renameProfile(1, "Renamed");
    try b.setConsent(cid("night:content"), 1, true);
    try b.apply();

    var profile = try f.stored(1);
    defer profile.deinit();
    try testing.expectEqualStrings("Renamed", profile.contents.name);
    try testing.expectEqual(@as(usize, 2), profile.contents.enabled.len);
    try testing.expectEqualStrings("rug:content", profile.contents.enabled[1]);
    try testing.expectEqual(@as(usize, 1), profile.contents.consents.len);

    // The same field changed in both is the last writer's.
    try a.setEnabled(cid("lamps:content"), true);
    try a.apply();
    try b.setEnabled(cid("night:content"), false);
    try b.apply();
    var last = try f.stored(1);
    defer last.deinit();
    try testing.expectEqual(@as(usize, 0), last.contents.enabled.len);
}

const gull_v1 =
    \\foundry:mod gull:content { name "Gull" version 1 license "MIT" native "gull" wants [ "camera" "rumble" "teleport" ] }
;
const gull_v2 =
    \\foundry:mod gull:content { name "Gull" version 2 license "MIT" native "gull" wants [ "camera" "rumble" "teleport" ] }
;
const gull_v1_more =
    \\foundry:mod gull:content { name "Gull" version 1 license "MIT" native "gull" wants [ "camera" "rumble" "mix" ] }
;
const coded = [_][]const u8{ "gull:content", "wisp:content", "still:content", "both:content", "plain:content" };

fn expectQuestions(set: *const ModSet, comptime want: []const struct { []const u8, bool, []const mod.Grant }) !void {
    const got = try set.unanswered(testing.allocator);
    defer testing.allocator.free(got);
    try testing.expectEqual(want.len, got.len);
    inline for (want, 0..) |w, i| {
        try testing.expectEqualStrings(w[0], got[i].entry.name);
        try testing.expectEqual(w[1], got[i].native);
        try testing.expect(got[i].wants.eql(.initMany(w[2])));
    }
}

test "the player is asked before this start's code runs, and the answers survive a restart" {
    var f = try Fixture.init();
    defer f.deinit();
    try f.withCode(gull_v1);
    try f.seed(1, .{ .name = "Default", .enabled = &coded });
    {
        var set = try f.withProfiles(1, true);
        defer set.deinit();
        _ = try set.start(&.{}, &f.diags);
        try expectQuestions(&set, &.{
            .{ "gull:content", true, &.{ .camera, .rumble } },
            .{ "wisp:content", false, &.{.shadows} },
        });
        // A name this build lacks is shown and is no part of the question.
        const asked = try set.unanswered(testing.allocator);
        defer testing.allocator.free(asked);
        try testing.expectEqual(@as(usize, 1), asked[0].unknown().len);
        try testing.expectEqualStrings("teleport", asked[0].unknown()[0]);
        try testing.expect(!set.allowsNative(cid("gull:content")));
        try testing.expectEqual(@as(usize, 0), set.grantsFor(cid("gull:content")).count());

        // An edit made elsewhere and not applied stays out of the file, and stays pending.
        try set.setEnabled(cid("rug:content"), true);
        try set.answerNow(cid("gull:content"), .{ .native = true, .grants = .{ .allowed = .initOne(.camera), .refused = .initOne(.rumble) } });
        try set.answerNow(cid("wisp:content"), .{ .grants = .{ .allowed = .initMany(&.{ .shadows, .mix }) } });
        try expectQuestions(&set, &.{});
        try testing.expect(set.allowsNative(cid("gull:content")));
        try testing.expect(set.grantsFor(cid("gull:content")).eql(.initOne(.camera)));
        // Allowed and never wanted is not granted.
        try testing.expect(set.grantsFor(cid("wisp:content")).eql(.initOne(.shadows)));

        var unwritten = try f.stored(1);
        defer unwritten.deinit();
        try testing.expectEqual(@as(usize, 0), unwritten.contents.grants.len);
        try set.saveAnswers();
        try testing.expect(set.changed());
        try testing.expect(set.isEnabled(cid("rug:content")));
        try set.setEnabled(cid("rug:content"), false);
        try testing.expect(!set.changed());
    }
    var profile = try f.stored(1);
    defer profile.deinit();
    try testing.expectEqual(coded.len, profile.contents.enabled.len);
    try testing.expectEqualDeep(@as([]const profiles.Consent, &.{.{ .id = "gull:content", .version = 1 }}), profile.contents.consents);
    try testing.expectEqualDeep(@as([]const profiles.Grants, &.{
        .{ .id = "gull:content", .version = 1, .allowed = &.{"camera"}, .refused = &.{"rumble"} },
        .{ .id = "wisp:content", .version = 4, .allowed = &.{ "mix", "shadows" } },
    }), profile.contents.grants);

    var set = try f.withProfiles(1, true);
    defer set.deinit();
    _ = try set.start(&.{}, &f.diags);
    try expectQuestions(&set, &.{});
    try testing.expect(set.allowsNative(cid("gull:content")));
    try testing.expect(set.grantsFor(cid("gull:content")).eql(.initOne(.camera)));
    try testing.expect(set.answer(cid("gull:content"), 1).?.refused.eql(.initOne(.rumble)));
    try testing.expect(set.answer(cid("gull:content"), 2) == null);
}

test "a new version asks again, a new name asks for that name, and a refusal is not asked twice" {
    const allowed: profiles.Contents = .{
        .name = "Default",
        .enabled = &.{"gull:content"},
        .consents = &.{.{ .id = "gull:content", .version = 1 }},
        .grants = &.{.{ .id = "gull:content", .version = 1, .allowed = &.{"camera"}, .refused = &.{"rumble"} }},
    };
    const Case = struct { gull: []const u8, native: bool, wants: mod.GrantSet, granted: mod.GrantSet };
    for ([_]Case{
        .{ .gull = gull_v2, .native = true, .wants = .initMany(&.{ .camera, .rumble }), .granted = .initEmpty() },
        .{ .gull = gull_v1_more, .native = false, .wants = .initOne(.mix), .granted = .initOne(.camera) },
    }) |case| {
        var f = try Fixture.init();
        defer f.deinit();
        try f.withCode(case.gull);
        try f.seed(1, allowed);
        var set = try f.withProfiles(1, true);
        defer set.deinit();
        _ = try set.start(&.{}, &f.diags);
        const asked = try set.unanswered(testing.allocator);
        defer testing.allocator.free(asked);
        try testing.expectEqual(@as(usize, 1), asked.len);
        try testing.expectEqual(case.native, asked[0].native);
        try testing.expect(asked[0].wants.eql(case.wants));
        try testing.expect(set.grantsFor(cid("gull:content")).eql(case.granted));
        try testing.expectEqual(!case.native, set.allowsNative(cid("gull:content")));
    }

    // Refused native code: nothing more is asked about it, at this start or the next.
    var f = try Fixture.init();
    defer f.deinit();
    try f.withCode(gull_v1);
    try f.seed(1, .{ .name = "Default", .enabled = &.{"gull:content"} });
    for (0..2) |start| {
        var set = try f.withProfiles(1, true);
        defer set.deinit();
        _ = try set.start(&.{}, &f.diags);
        if (start == 0) {
            try set.answerNow(cid("gull:content"), .{ .native = false });
            try set.saveAnswers();
        }
        try expectQuestions(&set, &.{});
        try testing.expect(!set.allowsNative(cid("gull:content")));
    }
    // Refused on a mod screen is refused too, and allowed there asks about the grants next.
    {
        var set = try f.withProfiles(1, true);
        defer set.deinit();
        try set.setConsent(cid("gull:content"), 1, true);
        try set.apply();
        _ = try set.start(&.{}, &f.diags);
        try expectQuestions(&set, &.{.{ "gull:content", false, &.{ .camera, .rumble } }});
    }
}

test "a start's questions and answers never read the player's later edits" {
    var f = try Fixture.init();
    defer f.deinit();
    try f.withCode(gull_v1);
    try f.seed(1, .{ .name = "Default", .enabled = &coded });
    try f.seed(2, .{ .name = "Risky", .enabled = &coded });
    var set = try f.withProfiles(1, true);
    defer set.deinit();
    _ = try set.start(&.{}, &f.diags);

    try set.setConsent(cid("gull:content"), 1, true);
    try set.setAnswer(cid("gull:content"), 1, .{ .allowed = .initMany(&.{ .camera, .rumble }) });
    try set.setAnswer(cid("gull:content"), 1, .{ .refused = .initOne(.rumble) });
    const given = set.answer(cid("gull:content"), 1).?;
    try testing.expect(given.allowed.eql(.initOne(.camera)) and given.refused.eql(.initOne(.rumble)));
    try testing.expect(!set.allowsNative(cid("gull:content")));
    try testing.expectEqual(@as(usize, 0), set.grantsFor(cid("gull:content")).count());
    try expectQuestions(&set, &.{
        .{ "gull:content", true, &.{ .camera, .rumble } },
        .{ "wisp:content", false, &.{.shadows} },
    });
    // Revert drops them, and an answer given now stays with the profile this start used.
    try testing.expect(set.changed());
    try set.revert();
    try testing.expect(set.answer(cid("gull:content"), 1) == null);
    try set.selectProfile(2);
    try set.answerNow(cid("gull:content"), .{ .native = true, .grants = .{ .refused = .initOne(.camera) } });
    try testing.expect(set.answer(cid("gull:content"), 1) == null);
    try testing.expect(!set.consented(cid("gull:content"), 1));
    try set.saveAnswers();
    try testing.expect(set.answer(cid("gull:content"), 1) == null);
    var risky = try f.stored(2);
    defer risky.deinit();
    try testing.expectEqual(@as(usize, 0), risky.contents.grants.len + risky.contents.consents.len);
    // And back on the first profile, by revert and by its key alike, it is there.
    try set.selectProfile(1);
    try testing.expect(set.consented(cid("gull:content"), 1));
    try testing.expect(set.answer(cid("gull:content"), 1).?.refused.eql(.initOne(.camera)));
    try testing.expect(!set.changed());

    // A copy carries both, and so does what is applied to another profile.
    const copy = try set.createProfile("Copy", 1);
    try set.selectProfile(copy);
    try testing.expect(set.consented(cid("gull:content"), 1));
    try testing.expect(set.answer(cid("gull:content"), 1).?.refused.eql(.initOne(.camera)));

    // So does a copy of a profile that is only on disk.
    try set.selectProfile(1);
    const again = try set.createProfile("Again", copy);
    var from_disk = try f.stored(again);
    defer from_disk.deinit();
    try testing.expectEqualDeep(@as([]const profiles.Grants, &.{
        .{ .id = "gull:content", .version = 1, .refused = &.{"camera"} },
    }), from_disk.contents.grants);
    // One grant answered differently is a change, with nothing else edited.
    try set.setAnswer(cid("gull:content"), 1, .{ .allowed = .initOne(.camera) });
    try testing.expect(set.changed());
    try set.revert();
    try testing.expect(!set.changed());

    // An apply after an unsaved answer is the later word on it.
    try set.answerNow(cid("wisp:content"), .{ .grants = .{ .allowed = .initOne(.shadows) } });
    try set.setAnswer(cid("wisp:content"), 4, .{ .refused = .initOne(.shadows) });
    try set.apply();
    try set.saveAnswers();
    var last = try f.stored(1);
    defer last.deinit();
    try testing.expectEqualStrings("shadows", last.contents.grants[1].refused[0]);
    try testing.expect(set.grantsFor(cid("wisp:content")).contains(.shadows));
}

test "answers are refused by name: both ways, not loaded, unknown, and past the bound" {
    var f = try Fixture.init();
    defer f.deinit();
    try f.withCode(gull_v1);
    var full: [profiles.max_grants]profiles.Grants = undefined;
    for (&full, 0..) |*g, i| g.* = .{ .id = "night:content", .version = @intCast(i + 10), .allowed = &.{"teleport"} };
    try f.seed(1, .{
        .name = "Default",
        .enabled = &coded,
        .consents = &.{.{ .id = "gull:content", .version = 1 }},
        .grants = &full,
    });
    var set = try f.withProfiles(1, true);
    defer set.deinit();
    _ = try set.start(&.{}, &f.diags);
    const both: Answer = .{ .allowed = .initMany(&.{ .camera, .mix }), .refused = .initOne(.mix) };
    try testing.expectError(error.BothWays, set.setAnswer(cid("gull:content"), 1, both));
    try testing.expectError(error.BothWays, set.answerNow(cid("gull:content"), .{ .grants = both }));
    try testing.expectError(error.NotInstalled, set.setAnswer(cid("never:installed"), 1, .{ .allowed = .initOne(.mix) }));
    for ([_][]const u8{ "game:content", "still:content", "both:content", "rug:content", "never:installed" }) |name| {
        try testing.expectError(error.NotLoaded, set.answerNow(cid(name), .{ .native = true }));
    }
    try testing.expectError(error.SelectionFull, set.setAnswer(cid("gull:content"), 1, .{ .allowed = .initOne(.mix) }));
    try testing.expectError(error.SelectionFull, set.answerNow(cid("gull:content"), .{ .grants = .{ .allowed = .initOne(.camera) } }));
    try testing.expect(!set.changed());
    // Taking consent back works even with no room to remember that it was.
    try testing.expectError(error.SelectionFull, set.setConsent(cid("gull:content"), 1, false));
    try testing.expect(!set.consented(cid("gull:content"), 1));
    // A later build's names are kept through an edit, and grant nothing here.
    try set.setAnswer(cid("night:content"), 10, .{ .refused = .initOne(.camera) });
    try testing.expectEqual(@as(usize, 0), set.answer(cid("night:content"), 10).?.allowed.count());
    try set.apply();
    var profile = try f.stored(1);
    defer profile.deinit();
    try testing.expectEqualDeep(
        profiles.Grants{ .id = "night:content", .version = 10, .allowed = &.{"teleport"}, .refused = &.{"camera"} },
        profile.contents.grants[0],
    );
}

test "two instances answering at once keep both answers, and a run that may not write keeps its own" {
    var f = try Fixture.init();
    defer f.deinit();
    try f.withCode(gull_v1);
    try f.seed(1, .{ .name = "Default", .enabled = &coded });
    var a = try f.withProfiles(1, true);
    defer a.deinit();
    var b = try f.withProfiles(1, true);
    defer b.deinit();
    var watching = try f.withProfiles(1, false);
    defer watching.deinit();
    for ([_]*ModSet{ &a, &b, &watching }) |set| _ = try set.start(&.{}, &f.diags);

    try a.answerNow(cid("gull:content"), .{ .native = false, .grants = .{ .refused = .initMany(&.{ .camera, .rumble }) } });
    try b.answerNow(cid("wisp:content"), .{ .grants = .{ .allowed = .initOne(.shadows) } });
    try a.saveAnswers();
    try a.renameProfile(1, "Renamed");
    try b.saveAnswers();
    // An apply of another field, from before either answer, keeps them both.
    try b.setEnabled(cid("rug:content"), true);
    try b.apply();
    var profile = try f.stored(1);
    defer profile.deinit();
    try testing.expectEqualStrings("Renamed", profile.contents.name);
    try testing.expectEqual(coded.len + 1, profile.contents.enabled.len);
    try testing.expectEqual(@as(usize, 2), profile.contents.grants.len);

    try watching.answerNow(cid("gull:content"), .{ .native = true, .grants = .{ .allowed = .initMany(&.{ .camera, .rumble }) } });
    try testing.expectError(error.ReadOnly, watching.saveAnswers());
    try testing.expect(watching.allowsNative(cid("gull:content")));
    try testing.expect(watching.grantsFor(cid("gull:content")).contains(.rumble));
}

test "a profile made from a save's list takes its order, and only the player's own answers for what is installed" {
    var f = try Fixture.init();
    defer f.deinit();
    try f.withCode(gull_v2);
    try f.seed(1, .{
        .name = "Default",
        .enabled = &.{"wisp:content"},
        .consents = &.{
            .{ .id = "gull:content", .version = 1 },
            .{ .id = "twice:content", .version = 1 },
            .{ .id = "gone:mod", .version = 1 },
            .{ .id = "both:content", .version = 1 },
        },
        .grants = &.{
            .{ .id = "gull:content", .version = 1, .allowed = &.{"camera"} },
            .{ .id = "wisp:content", .version = 4, .allowed = &.{ "shadows", "teleport" } },
            .{ .id = "wisp:content", .version = 3, .allowed = &.{"mix"} },
            .{ .id = "both:content", .version = 1, .allowed = &.{"camera"} },
        },
    });
    var set = try f.withProfiles(1, true);
    defer set.deinit();
    const list = [_][]const u8{ "foundry:core", "game:content", "gull:content", "gone:mod", "wisp:content", "twice:content", "gone:mod" };
    const key = try set.createProfileFrom("From a save", &list);
    try testing.expectEqual(@as(?u32, 1), set.pendingProfile());
    {
        var made = try f.stored(key);
        defer made.deinit();
        try testing.expectEqualDeep(@as([]const []const u8, &.{ "gull:content", "gone:mod", "wisp:content", "twice:content" }), made.contents.enabled);
        // `gull` is version 2 here and was allowed at 1; `twice` is two copies and loads
        // neither; `gone` is not installed; `both` was not in the list.
        try testing.expectEqual(@as(usize, 0), made.contents.consents.len);
        try testing.expectEqualDeep(@as([]const profiles.Grants, &.{
            .{ .id = "wisp:content", .version = 4, .allowed = &.{ "shadows", "teleport" } },
        }), made.contents.grants);
    }
    // Consent for the installed version does come along, from the player's pending edits too.
    try set.setConsent(cid("gull:content"), 2, true);
    const second = try set.createProfileFrom("Again", &list);
    var again = try f.stored(second);
    defer again.deinit();
    try testing.expectEqualDeep(@as([]const profiles.Consent, &.{.{ .id = "gull:content", .version = 2 }}), again.contents.consents);

    // Refused whole, with nothing written.
    const profile_count = set.profileList().len;
    try testing.expectError(error.InvalidId, set.createProfileFrom("Bad", &.{ "gull:content", "../../etc" }));
    try testing.expectError(error.InvalidName, set.createProfileFrom("", &list));
    var bytes: [max_enabled + 1][16]u8 = undefined;
    var many: [max_enabled + 1][]const u8 = undefined;
    for (&many, &bytes, 0..) |*m, *b, i| m.* = std.fmt.bufPrint(b, "many:m{d}", .{i}) catch unreachable;
    try testing.expectError(error.SelectionFull, set.createProfileFrom("Many", &many));
    try testing.expectEqual(profile_count, set.profileList().len);
    try set.refresh();
    try testing.expectEqual(profile_count, set.profileList().len);
}

test "a first run that switches to a made profile keeps it, and its answers write a fresh one" {
    var f = try Fixture.init();
    defer f.deinit();
    try f.withCode(gull_v1);
    {
        // The environment's packages are asked about too, and answering writes the profile.
        var set = try f.withProfiles(null, true);
        defer set.deinit();
        _ = try set.start(&.{cid("wisp:content")}, &f.diags);
        try expectQuestions(&set, &.{.{ "wisp:content", false, &.{.shadows} }});
        try set.saveAnswers();
        try testing.expect(set.savedIsFresh());
        try set.answerNow(cid("wisp:content"), .{ .grants = .{ .refused = .initOne(.shadows) } });
        try set.saveAnswers();
        try testing.expect(!set.savedIsFresh());
        var profile = try f.stored(1);
        defer profile.deinit();
        try testing.expectEqualStrings("Default", profile.contents.name);
        try testing.expectEqual(@as(usize, 0), profile.contents.enabled.len);
        try testing.expectEqual(@as(usize, 1), profile.contents.grants.len);
    }
    {
        var store = try f.storeAt(true);
        defer store.deinit(testing.allocator);
        try store.remove(1);
    }
    var set = try f.withProfiles(null, true);
    defer set.deinit();
    const key = try set.createProfileFrom("From a save", &.{"wisp:content"});
    try set.selectProfile(key);
    try set.apply();
    try testing.expect(!set.savedIsFresh());
    try testing.expectEqual(@as(?u32, key), set.savedProfile());
    try testing.expectEqual(@as(usize, 1), set.profileList().len);
    try testing.expectEqualStrings("From a save", set.profileList()[0].name);
}

test "a version 1 profile starts as it did, keeps its consents, and asks about grants" {
    var f = try Fixture.init();
    defer f.deinit();
    try f.standard();
    const dir = try platform.os.joinPath(testing.allocator, &.{ f.data_dir, profiles.dir_name });
    defer testing.allocator.free(dir);
    try f.os.createDirPath(dir);
    const path = try platform.os.joinPath(testing.allocator, &.{ dir, "1.fset" });
    defer testing.allocator.free(path);
    try f.os.writeFile(path, @embedFile("testdata/profile-v1.fset"));
    // The fixture consents to `night` at 1, which is now native and wants something.
    try f.write(f.user_dir, "night.fpk", "night:content",
        \\foundry:mod night:content { name "Night" version 1 license "MIT" native "night" wants [ "look" ] }
    );

    var set = try f.withProfiles(1, true);
    defer set.deinit();
    try testing.expectEqualStrings("Night run ✨", set.profileList()[0].name);
    const loaded = try set.start(&.{}, &f.diags);
    var buf: [8][]const u8 = undefined;
    try testing.expectEqualDeep(
        @as([]const []const u8, &.{ "foundry:core", "game:content", "rug:content", "night:content", "lamps:content" }),
        names(&buf, loaded.order),
    );
    try testing.expect(set.allowsNative(cid("night:content")));
    try expectQuestions(&set, &.{.{ "night:content", false, &.{.look} }});
    try set.answerNow(cid("night:content"), .{ .grants = .{ .allowed = .initOne(.look) } });
    try set.saveAnswers();
    var profile = try f.stored(1);
    defer profile.deinit();
    try testing.expectEqual(@as(usize, 4), profile.contents.enabled.len);
    try testing.expectEqual(@as(usize, 3), profile.contents.consents.len);
    try testing.expectEqual(@as(usize, 1), profile.contents.grants.len);
}
