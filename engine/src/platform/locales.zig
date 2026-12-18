//! The user's preferred languages, as the OS lists them (`docs/design/localization.md` §3.3).
//!
//! A backend fills `Tag`s, best first, into the caller's buffer: SDL3 from
//! `SDL_GetPreferredLocales`, the null backend from a list a test scripts. `platform` checks
//! only that a tag is bounded and spelled like one (letters, digits and `-`, with SDL's `_`
//! turned into `-`). Whether it names a language anything installs is `locale`'s question,
//! asked above, since `platform` cannot see it.
//!
//! Presentation only (I9): nothing in simulation reads a language.

const std = @import("std");

/// The most languages read from the OS. A list rarely holds more than three.
pub const max_preferred: usize = 8;

/// BCP 47's recommended bound on a tag, which `locale.tag` also uses.
pub const max_tag_len: usize = 35;

/// One preferred language, held by value.
pub const Tag = struct {
    bytes: [max_tag_len]u8 = undefined,
    len: u8 = 0,

    /// `text` as a tag, `_` read as `-`, or null when it is empty, too long, or holds anything
    /// but ASCII letters, digits and separators.
    pub fn init(text: []const u8) ?Tag {
        if (text.len == 0 or text.len > max_tag_len) return null;
        var out: Tag = .{ .len = @intCast(text.len) };
        for (text, 0..) |c, i| {
            out.bytes[i] = switch (c) {
                'a'...'z', 'A'...'Z', '0'...'9', '-' => c,
                '_' => '-',
                else => return null,
            };
        }
        return out;
    }

    /// A language and an optional region, as SDL reports them: `en` and `US` are `en-US`.
    pub fn fromParts(language: []const u8, region: []const u8) ?Tag {
        if (region.len == 0) return init(language);
        var buf: [max_tag_len]u8 = undefined;
        const joined = std.fmt.bufPrint(&buf, "{s}-{s}", .{ language, region }) catch return null;
        return init(joined);
    }

    pub fn slice(self: *const Tag) []const u8 {
        return self.bytes[0..self.len];
    }
};

const testing = std.testing;

test "a tag is bounded and spelled like one, with SDL's underscore made a hyphen" {
    try testing.expectEqualStrings("pt-BR", Tag.init("pt_BR").?.slice());
    try testing.expectEqualStrings("en-US", Tag.fromParts("en", "US").?.slice());
    try testing.expectEqualStrings("pl", Tag.fromParts("pl", "").?.slice());
    try testing.expectEqualStrings("zh-Hant-TW", Tag.init("zh-Hant-TW").?.slice());
    try testing.expect(Tag.init("") == null);
    try testing.expect(Tag.init("en US") == null);
    try testing.expect(Tag.init("pl\x00") == null);
    try testing.expect(Tag.init("a" ** 36) == null);
    try testing.expect(Tag.fromParts("a" ** 30, "abcdefgh") == null);
}
