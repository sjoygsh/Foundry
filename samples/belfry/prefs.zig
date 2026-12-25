//! The player's preferences: `settings.fset` under the belfry's user data (ADR-0031). The window's
//! size, the volumes, the look, the audio output by name, the language by tag, the mod profile in
//! use, and a save to open at the next start, each bounded and validated on read. Content supplies the defaults; a missing, damaged or newer file leaves
//! them standing. Only what the player chose is written back.
const std = @import("std");
const app = @import("app");
const core = @import("core");
const data = @import("data");
const platform = @import("platform");
const locale = @import("locale");

const settings = app.settings;
const log = core.log.scoped(.belfry);

/// What the Options screen edits in place.
pub const Options = struct {
    volume: f32 = 1,
    music: f32 = 1,
    effects: f32 = 1,
    sensitivity: f32 = 1,
    invert: bool = false,

    pub const volume_min: f32 = 0;
    pub const volume_max: f32 = 1;
    pub const sensitivity_min: f32 = 0.2;
    pub const sensitivity_max: f32 = 3;
};

pub const Preferences = struct {
    file: settings.File = .{},
    width: settings.Resolved(u32) = .{ .value = fallback_width, .origin = .fallback },
    height: settings.Resolved(u32) = .{ .value = fallback_height, .origin = .fallback },
    volume: settings.Resolved(f32) = .{ .value = fallback_volume, .origin = .fallback },
    music: settings.Resolved(f32) = .{ .value = fallback_volume, .origin = .fallback },
    effects: settings.Resolved(f32) = .{ .value = fallback_volume, .origin = .fallback },
    sensitivity: settings.Resolved(f32) = .{ .value = fallback_sensitivity, .origin = .fallback },
    invert: settings.Resolved(bool) = .{ .value = false, .origin = .fallback },
    /// The chosen audio output's name, or empty for the system default. Only
    /// ever the player's, so it has no content layer: the file's, or nothing.
    output_buffer: [max_output]u8 = undefined,
    output_len: usize = 0,
    output_chosen: bool = false,
    /// The chosen language's tag, or empty for the system's (ADR-0099). Only
    /// ever the player's, like the output. A tag whose language is no longer installed is kept
    /// and written back, and the engine skips it until the language returns.
    locale_buffer: [locale.tag.max_len]u8 = undefined,
    locale_len: usize = 0,
    locale_chosen: bool = false,

    /// The mod profile the next start uses, or null for the first usable one.
    active_profile: ?u32 = null,
    /// A save to open at the next start, chosen with its mods. Taken once (`takeSlot`).
    open_slot: ?u32 = null,

    /// The file's own schema. Not content: it carries no manifest and is never merged. A field is
    /// added at the end with the next version and a migration, as the court's file has done (I8).
    pub const schema: data.Schema = .{
        .id = data.SchemaId.parse("belfry:preferences") catch unreachable,
        .version = 1,
        .fields = &.{
            .{ .name = "window_width", .type = .u32, .presence = .optional },
            .{ .name = "window_height", .type = .u32, .presence = .optional },
            .{ .name = "master_volume", .type = .f32, .presence = .optional },
            .{ .name = "music_volume", .type = .f32, .presence = .optional },
            .{ .name = "effects_volume", .type = .f32, .presence = .optional },
            .{ .name = "look_sensitivity", .type = .f32, .presence = .optional },
            .{ .name = "invert_look", .type = .bool, .presence = .optional },
            .{ .name = "audio_output", .type = .string, .presence = .optional },
            .{ .name = "locale", .type = .string, .presence = .optional },
            .{ .name = "active_profile", .type = .u32, .presence = .optional },
            .{ .name = "open_slot", .type = .u32, .presence = .optional },
        },
    };

    pub const max_output = @import("outputs.zig").max_name;

    /// The package's defaults, in an ordinary record a mod can override.
    pub const record_id = "belfry:options.main";

    /// What the sample knows with no content at all.
    pub const fallback_width: u32 = 1280;
    pub const fallback_height: u32 = 720;
    pub const fallback_volume: f32 = 1;
    pub const fallback_sensitivity: f32 = 1;
    pub const min_size: u32 = 320;
    pub const max_size: u32 = 8192;

    /// Headless runs read and write nothing; a frame-budgeted run reads and does not write
    /// (the rule the other samples follow). `dir` replaces the user data directory, for a
    /// disposable root (`FOUNDRY_BELFRY_SAVE_DIR`).
    pub fn open(gpa: std.mem.Allocator, os: *platform.os.Os, headless: bool, budgeted: bool, dir: ?[]const u8) std.mem.Allocator.Error!Preferences {
        if (headless) return .{};
        const override = dir orelse return .{ .file = try settings.File.open(gpa, os, schema, .{ .persist = !budgeted }) };
        return .{ .file = try openIn(gpa, os, override, !budgeted) };
    }

    /// `settings.File.open` over a named directory instead of the user's.
    pub fn openIn(gpa: std.mem.Allocator, os: *platform.os.Os, dir: []const u8, persist: bool) std.mem.Allocator.Error!settings.File {
        const owned = try gpa.dupe(u8, dir);
        errdefer gpa.free(owned);
        const storage = settings.Storage.open(os, owned, settings.default_leaf) catch |err| {
            log.warn("preferences: '{s}' cannot hold them ({t})", .{ dir, err });
            gpa.free(owned);
            return .{};
        };
        var opened = storage;
        const loaded = try opened.load(gpa, schema);
        // No baseline: every chosen value is written, which is the safe answer.
        return .{ .dir = owned, .storage = opened, .loaded = loaded, .persist = persist and opened.writable };
    }

    pub fn deinit(self: *Preferences, gpa: std.mem.Allocator) void {
        self.file.deinit(gpa);
        self.* = .{};
    }

    /// Resolves every value the player has not chosen in this session: the file over the
    /// content record over the fallback. Called after content loads and after it reloads.
    pub fn resolve(self: *Preferences, store: *const data.Store) void {
        const record = store.lookup(core.ContentId.fromString(record_id));
        const content: ?settings.Layer = if (record) |r| .{ .schema = r.schema, .fields = r.fields, .origin = .content } else null;
        self.resolveFrom(content);
    }

    pub fn resolveFrom(self: *Preferences, content: ?settings.Layer) void {
        const layers = [_]?settings.Layer{ content, self.file.layer(schema) };
        if (!self.width.isUser())
            self.width = settings.resolveInt(u32, "window_width", fallback_width, min_size, max_size, &layers);
        if (!self.height.isUser())
            self.height = settings.resolveInt(u32, "window_height", fallback_height, min_size, max_size, &layers);
        if (!self.volume.isUser())
            self.volume = settings.resolveFloat(f32, "master_volume", fallback_volume, Options.volume_min, Options.volume_max, &layers);
        if (!self.music.isUser())
            self.music = settings.resolveFloat(f32, "music_volume", fallback_volume, Options.volume_min, Options.volume_max, &layers);
        if (!self.effects.isUser())
            self.effects = settings.resolveFloat(f32, "effects_volume", fallback_volume, Options.volume_min, Options.volume_max, &layers);
        if (!self.sensitivity.isUser())
            self.sensitivity = settings.resolveFloat(f32, "look_sensitivity", fallback_sensitivity, Options.sensitivity_min, Options.sensitivity_max, &layers);
        if (!self.invert.isUser()) self.invert = resolveBool("invert_look", false, &layers);
        if (!self.output_chosen) self.readOutput(self.file.layer(schema));
        if (!self.locale_chosen) self.readLocale();
    }

    /// The file's language, before content loads, so the engine starts in it. A value that is
    /// not a tag's shape came from a damaged or hostile file: the system's language stands.
    pub fn readLocale(self: *Preferences) void {
        self.locale_len = 0;
        const l = self.file.layer(schema) orelse return;
        const index = l.schema.fieldIndex("locale") orelse return;
        const value = (l.fields.stringAt(index) catch null) orelse return;
        if (value.len == 0 or value.len > locale.tag.max_len or !locale.tag.valid(value)) return;
        @memcpy(self.locale_buffer[0..value.len], value);
        self.locale_len = value.len;
        self.locale_chosen = true;
    }

    /// The chosen language's tag, or empty for the system's.
    pub fn localeTag(self: *const Preferences) []const u8 {
        return self.locale_buffer[0..self.locale_len];
    }

    /// The player chose a language on the Language row: a tag, or empty for the system's.
    pub fn noteLocale(self: *Preferences, tag: []const u8) void {
        if (tag.len > locale.tag.max_len) return;
        if (self.locale_chosen and std.mem.eql(u8, tag, self.localeTag())) return;
        @memcpy(self.locale_buffer[0..tag.len], tag);
        self.locale_len = tag.len;
        self.locale_chosen = true;
        self.file.touch();
    }

    /// The file's profile and waiting save, before the mods are chosen and content loads. A key no
    /// profile or slot may have is a damaged file's, and is dropped.
    pub fn readStart(self: *Preferences) void {
        const layer = self.file.layer(schema) orelse return;
        self.active_profile = keyAt(layer, "active_profile", 1, app.profiles.max_profiles);
        self.open_slot = keyAt(layer, "open_slot", 0, app.saves.max_slots - 1);
    }

    fn keyAt(layer: settings.Layer, name: []const u8, min: u32, max: u32) ?u32 {
        const index = layer.schema.fieldIndex(name) orelse return null;
        const value = (layer.fields.intAt(index) catch null) orelse return null;
        const key = std.math.cast(u32, value) orelse return null;
        return if (key >= min and key <= max) key else null;
    }

    /// The mods the next start loads, and the save it opens (`Command.mods_applied`). Written with
    /// the next `flush`, which a host calls at once: the player is about to quit.
    pub fn noteStart(self: *Preferences, profile: ?u32, slot: ?u32) void {
        self.active_profile = profile;
        if (slot) |key| self.open_slot = key;
        self.file.touch();
    }

    /// The save this start was asked to open, once: a save that cannot be opened is not tried
    /// again at every start.
    pub fn takeSlot(self: *Preferences) ?u32 {
        const key = self.open_slot orelse return null;
        self.open_slot = null;
        self.file.touch();
        return key;
    }

    fn readOutput(self: *Preferences, layer: ?settings.Layer) void {
        self.output_len = 0;
        const l = layer orelse return;
        const index = l.schema.fieldIndex("audio_output") orelse return;
        const value = (l.fields.stringAt(index) catch null) orelse return;
        // A name this build could not have written is no output's: the default stands.
        if (value.len > max_output or !std.unicode.utf8ValidateSlice(value)) return;
        @memcpy(self.output_buffer[0..value.len], value);
        self.output_len = value.len;
        // The file's is the player's choice, so it is written back with the rest.
        self.output_chosen = true;
    }

    /// The chosen output's name, or empty for the system default.
    pub fn output(self: *const Preferences) []const u8 {
        return self.output_buffer[0..self.output_len];
    }

    /// The player chose an output on the Output row. A lost output is not a choice: the name
    /// stays until the player picks another.
    pub fn noteOutput(self: *Preferences, name: []const u8) void {
        if (self.output_chosen and std.mem.eql(u8, name, self.output())) return;
        const n = @min(name.len, max_output);
        @memcpy(self.output_buffer[0..n], name[0..n]);
        self.output_len = n;
        self.output_chosen = true;
        self.file.touch();
    }

    /// The values the options screen edits.
    pub fn options(self: *const Preferences) Options {
        return .{ .volume = self.volume.value, .music = self.music.value, .effects = self.effects.value, .sensitivity = self.sensitivity.value, .invert = self.invert.value };
    }

    /// What the options screen changed. A value the player did not move stays the
    /// content's, so a package can still change its default later.
    pub fn noteOptions(self: *Preferences, chosen: Options) void {
        var changed = false;
        inline for (.{ "volume", "music", "effects" }) |name| {
            const chosen_value = @field(chosen, name);
            if (std.math.isFinite(chosen_value)) {
                const value = std.math.clamp(chosen_value, Options.volume_min, Options.volume_max);
                if (value != @field(self, name).value) {
                    @field(self, name) = .{ .value = value, .origin = .user };
                    changed = true;
                }
            }
        }
        if (std.math.isFinite(chosen.sensitivity)) {
            const value = std.math.clamp(chosen.sensitivity, Options.sensitivity_min, Options.sensitivity_max);
            if (value != self.sensitivity.value) {
                self.sensitivity = .{ .value = value, .origin = .user };
                changed = true;
            }
        }
        if (chosen.invert != self.invert.value) {
            self.invert = .{ .value = chosen.invert, .origin = .user };
            changed = true;
        }
        if (changed) self.file.touch();
    }

    /// A resize the user performed. The echo of the sample's own resize changes nothing.
    pub fn noteResize(self: *Preferences, size: platform.Size) void {
        const width = std.math.cast(u32, size.width) orelse return;
        const height = std.math.cast(u32, size.height) orelse return;
        if (width == self.width.value and height == self.height.value) return;
        if (width < min_size or width > max_size or height < min_size or height > max_size) return;
        self.width = .{ .value = width, .origin = .user };
        self.height = .{ .value = height, .origin = .user };
        self.file.touch();
    }

    /// The player's own choices and nothing else.
    pub fn values(self: *const Preferences) [schema.fields.len]?data.Value {
        return .{
            if (self.width.isUser()) data.Value{ .int = self.width.value } else null,
            if (self.height.isUser()) data.Value{ .int = self.height.value } else null,
            if (self.volume.isUser()) data.Value{ .float = self.volume.value } else null,
            if (self.music.isUser()) data.Value{ .float = self.music.value } else null,
            if (self.effects.isUser()) data.Value{ .float = self.effects.value } else null,
            if (self.sensitivity.isUser()) data.Value{ .float = self.sensitivity.value } else null,
            if (self.invert.isUser()) data.Value{ .bool = self.invert.value } else null,
            if (self.output_chosen) data.Value{ .string = self.output() } else null,
            if (self.locale_chosen) data.Value{ .string = self.localeTag() } else null,
            if (self.active_profile) |key| data.Value{ .int = key } else null,
            if (self.open_slot) |key| data.Value{ .int = key } else null,
        };
    }

    /// Once per frame: writes after the changes have settled.
    pub fn tick(self: *Preferences, gpa: std.mem.Allocator) void {
        const chosen = self.values();
        self.file.tick(gpa, schema, &chosen);
    }

    pub fn flush(self: *Preferences, gpa: std.mem.Allocator) void {
        const chosen = self.values();
        self.file.flush(gpa, schema, &chosen);
    }
};

/// The window sizes Options offers, from `belfry:options.main`: "display" is the window's size,
/// since the engine has no full screen. Sizes past the preferences' bounds are left out.
pub fn windowSizes(arena: std.mem.Allocator, store: *const data.Store) std.mem.Allocator.Error![]const platform.Size {
    var out: std.ArrayList(platform.Size) = .empty;
    const record = store.lookup(core.ContentId.fromString(Preferences.record_id)) orelse return &.{};
    const at = record.schema.fieldIndex("window_sizes") orelse return &.{};
    const list = (record.fields.listAt(at) catch null) orelse return &.{};
    var i: u32 = 0;
    while (i < list.len and out.items.len < 16) : (i += 1) {
        const entry = (list.nestedAt(i) catch null) orelse continue;
        const width = (entry.intAt(0) catch null) orelse continue;
        const height = (entry.intAt(1) catch null) orelse continue;
        const range = [_]i64{ Preferences.min_size, Preferences.max_size };
        if (width < range[0] or width > range[1] or height < range[0] or height > range[1]) continue;
        try out.append(arena, .{ .width = @intCast(width), .height = @intCast(height) });
    }
    return out.items;
}

/// `settings.resolveInt`'s rule for a flag: the last layer that states it wins.
fn resolveBool(name: []const u8, fallback: bool, layers: []const ?settings.Layer) settings.Resolved(bool) {
    var i = layers.len;
    while (i > 0) {
        i -= 1;
        const layer = layers[i] orelse continue;
        const index = layer.schema.fieldIndex(name) orelse continue;
        const value = (layer.fields.boolAt(index) catch null) orelse continue;
        return .{ .value = value, .origin = layer.origin };
    }
    return .{ .value = fallback, .origin = .fallback };
}

const testing = std.testing;

test "belfry: preferences survive a restart, and a save to open is taken once" {
    const gpa = testing.allocator;
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    var buf: [std.Io.Dir.max_path_bytes]u8 = undefined;
    const dir = buf[0..try tmp.dir.realPath(testing.io, &buf)];
    const os = try platform.os.Os.init(gpa, .{});
    defer os.deinit();
    {
        var p = try Preferences.open(gpa, os, false, false, dir);
        defer p.deinit(gpa);
        p.resolveFrom(null);
        p.noteOptions(.{ .volume = 0.5, .music = 1, .effects = 1, .sensitivity = 9, .invert = true });
        p.noteLocale("pl");
        p.noteStart(3, 0);
        p.flush(gpa);
    }
    {
        var p = try Preferences.open(gpa, os, false, false, dir);
        defer p.deinit(gpa);
        p.readStart();
        p.resolveFrom(null);
        try testing.expectEqual(0.5, p.volume.value);
        try testing.expectEqual(Options.sensitivity_max, p.sensitivity.value);
        try testing.expect(p.invert.value);
        try testing.expect(!p.music.isUser());
        try testing.expectEqualStrings("pl", p.localeTag());
        try testing.expectEqual(3, p.active_profile.?);
        // The autosave's key is zero, and a slot like any other.
        try testing.expectEqual(0, p.takeSlot().?);
        try testing.expectEqual(null, p.takeSlot());
        p.flush(gpa);
    }
    var p = try Preferences.open(gpa, os, false, false, dir);
    defer p.deinit(gpa);
    p.readStart();
    try testing.expectEqual(null, p.open_slot);
    try testing.expectEqual(3, p.active_profile.?);
}

test "belfry: a file's keys that no profile or slot may have are dropped" {
    const gpa = testing.allocator;
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    var buf: [std.Io.Dir.max_path_bytes]u8 = undefined;
    const dir = buf[0..try tmp.dir.realPath(testing.io, &buf)];
    const os = try platform.os.Os.init(gpa, .{});
    defer os.deinit();
    {
        var p = try Preferences.open(gpa, os, false, false, dir);
        defer p.deinit(gpa);
        p.noteStart(0, app.saves.max_slots);
        p.flush(gpa);
    }
    var p = try Preferences.open(gpa, os, false, false, dir);
    defer p.deinit(gpa);
    p.readStart();
    try testing.expectEqual(null, p.active_profile);
    try testing.expectEqual(null, p.open_slot);
}
