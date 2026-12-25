//! Every word the belfry's code draws, from the `belfry:strings` tables in the chosen language
//! (ADR-0099). The source holds none.
//!
//! The layouts name most words by key and `app` resolves those. The rest carry a value, and are
//! formatted here each frame into the frame's arena. A key the tables lack is drawn
//! `⟦belfry:strings/key⟧` and counted in `locale.Strings.report`, which fails a scripted run.
const std = @import("std");
const core = @import("core");
const locale = @import("locale");

const Allocator = std.mem.Allocator;
pub const Arg = locale.Arg;

pub const domain = locale.Domain.of("belfry:strings");

/// Words formatted into one frame's arena.
pub const Text = struct {
    arena: Allocator,
    strings: *locale.Strings,

    pub fn word(self: Text, key: []const u8) Allocator.Error![]const u8 {
        return self.with(key, &.{});
    }

    pub fn with(self: Text, key: []const u8, args: []const Arg) Allocator.Error![]const u8 {
        var out: std.Io.Writer.Allocating = .init(self.arena);
        self.strings.format(&out.writer, domain, key, args) catch return error.OutOfMemory;
        return out.toOwnedSlice();
    }

    /// `prefix` and `name` as one key: a word for each of an engine's enum, `skip.cycle`.
    pub fn of(self: Text, comptime prefix: []const u8, name: []const u8) Allocator.Error![]const u8 {
        return self.word(try std.mem.concat(self.arena, u8, &.{ prefix, name }));
    }
};

/// Where a save was made, as a slot's header holds it: a string key. The header is untrusted, so
/// only one of these is looked up, and anything else reads as `unknown`.
pub const Place = enum {
    yard,
    ground,
    loft,
    lamp_room,
    balcony,
    buttress,
    chamber,
    unknown,

    pub fn key(self: Place) []const u8 {
        return switch (self) {
            inline else => |p| "place." ++ @tagName(p),
        };
    }

    pub fn fromKey(text: []const u8) Place {
        const prefix = "place.";
        if (!std.mem.startsWith(u8, text, prefix)) return .unknown;
        return std.meta.stringToEnum(Place, text[prefix.len..]) orelse .unknown;
    }
};

/// How long a game was played, from its ticks at 60 a second.
pub fn played(t: Text, ticks: u64) Allocator.Error![]const u8 {
    const minutes = ticks / (60 * 60);
    // A shared file may say anything: a number too large to be a time is shown as the largest.
    const hours: i64 = @intCast(@min(minutes / 60, 9999));
    const rest: i64 = @intCast(minutes % 60);
    if (hours == 0) return t.with("saves.minutes", &.{.int("minutes", rest)});
    return t.with("saves.hours", &.{ .int("hours", hours), .int("minutes", rest) });
}

/// `text` cut to at most `max` bytes on a whole character, for a name a file supplied.
pub fn cut(text: []const u8, max: usize) []const u8 {
    if (text.len <= max) return text;
    var n = max;
    while (n > 0 and (text[n] & 0xC0) == 0x80) n -= 1;
    return text[0..n];
}

/// The sources a binding names that the belfry gives a word (`source.<name>`). One not listed is
/// shown by its own name and never looked up, so it is not counted missing.
const source_names = [_][]const u8{
    "mouse.left",           "mouse.right",           "mouse.middle",      "mouse.back",
    "mouse.forward",        "mouse.wheel_up",        "mouse.wheel_down",  "mouse.wheel_left",
    "mouse.wheel_right",    "pad.south",             "pad.east",          "pad.west",
    "pad.north",            "pad.back",              "pad.guide",         "pad.start",
    "pad.left_stick_press", "pad.right_stick_press", "pad.left_shoulder", "pad.right_shoulder",
    "pad.dpad_up",          "pad.dpad_down",         "pad.dpad_left",     "pad.dpad_right",
    "pad.misc1",            "pad.touchpad_press",    "pad.left_paddle1",  "pad.left_paddle2",
    "pad.right_paddle1",    "pad.right_paddle2",     "pad.left_stick",    "pad.right_stick",
    "pad.left_x",           "pad.left_y",            "pad.right_x",       "pad.right_y",
    "pad.left_trigger",     "pad.right_trigger",
};
const face_labels = [_][]const u8{ "a", "b", "x", "y", "cross", "circle", "square", "triangle" };

/// The word for a source, or null when the belfry gives it none.
pub fn sourceWord(t: Text, name: []const u8) Allocator.Error!?[]const u8 {
    for (source_names) |n| if (std.mem.eql(u8, n, name)) return try t.of("source.", name);
    return null;
}

/// The word for what a pad prints on a face button, or null.
pub fn faceWord(t: Text, label: []const u8) Allocator.Error!?[]const u8 {
    for (face_labels) |n| if (std.mem.eql(u8, n, label)) return try t.of("face.", label);
    return null;
}

const testing = std.testing;

test "belfry: a slot's place is one of ours or unknown, whatever its file says" {
    for (std.enums.values(Place)) |p| try testing.expectEqual(p, Place.fromKey(p.key()));
    for ([_][]const u8{ "", "place.", "place.cellar", "yard", "title.play", "place.yard " }) |bad| {
        try testing.expectEqual(Place.unknown, Place.fromKey(bad));
    }
}

test "belfry: a name is cut on a whole character" {
    try testing.expectEqualStrings("wie", cut("wieża", 3));
    try testing.expectEqualStrings("wie", cut("wieża", 4));
    try testing.expectEqualStrings("wież", cut("wieża", 5));
    try testing.expectEqualStrings("wieża", cut("wieża", 6));
}
