//! BCP 47 language tags, checked for shape and never against a registry
//! (`docs/design/localization.md` §3.2).
//!
//! A tag is subtags joined by `-`: a language of two, three or five to eight letters, then any
//! number of subtags of one to eight letters or digits (`pt-BR`, `sr-Latn-RS`, `qps-ploc`). A
//! registry would decide which languages exist, and that is content's business: a mod may add
//! one the registry has never heard of.
//!
//! **Case is not meaning.** BCP 47 tags compare without case, so `eql` does, and a record's
//! tag is kept as written.

const std = @import("std");

/// BCP 47's recommended bound on a tag's length, which every registered tag meets.
pub const max_len: usize = 35;

/// Whether `text` has a language tag's shape.
pub fn valid(text: []const u8) bool {
    if (text.len == 0 or text.len > max_len) return false;
    var it = std.mem.splitScalar(u8, text, '-');
    const lang = it.first();
    if (!(lang.len >= 2 and lang.len <= 3) and !(lang.len >= 5 and lang.len <= 8)) return false;
    for (lang) |c| if (!std.ascii.isAlphabetic(c)) return false;
    while (it.next()) |subtag| {
        if (subtag.len == 0 or subtag.len > 8) return false;
        for (subtag) |c| if (!std.ascii.isAlphanumeric(c)) return false;
    }
    return true;
}

/// Whether two tags name the same language, ignoring case.
pub fn eql(a: []const u8, b: []const u8) bool {
    return std.ascii.eqlIgnoreCase(a, b);
}

/// The language subtag alone: `pt` of `pt-BR`.
pub fn language(text: []const u8) []const u8 {
    return text[0 .. std.mem.indexOfScalar(u8, text, '-') orelse text.len];
}

const testing = std.testing;

test "a tag is checked for shape, not against a registry" {
    for ([_][]const u8{ "en", "pl", "ka", "pt-BR", "sr-Latn-RS", "qps-ploc", "fil", "zh-Hant-TW", "de-CH-1996", "en-x-a", "tlhingan" }) |good| {
        testing.expect(valid(good)) catch |err| {
            std.debug.print("tag \"{s}\"\n", .{good});
            return err;
        };
    }
    for ([_][]const u8{ "", "e", "engl", "en_GB", "en-", "-en", "en--GB", "en-GB-toolongsubtag", "e1", "en GB", "pl-ł", "a" ** 36, "abcdefghi" }) |bad| {
        testing.expect(!valid(bad)) catch |err| {
            std.debug.print("tag \"{s}\"\n", .{bad});
            return err;
        };
    }
    try testing.expect(eql("pt-BR", "PT-br"));
    try testing.expect(!eql("pt", "pt-BR"));
    try testing.expectEqualStrings("pt", language("pt-BR"));
    try testing.expectEqualStrings("en", language("en"));
}
