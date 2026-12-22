//! The grants a host can give one mod, by the number and the name each is published under.
//!
//! **Here, below the engine loop, because a manifest names them.** `foundry:mod`'s `wants` is
//! read before any code runs, by a host that may load no code at all, and `abi` publishes the
//! same list as `FOUNDRY_GRANT_*`. One list, so a manifest and the table cannot disagree.
//!
//! **Append only.** A number and a name are in compiled mods and shipped manifests from the
//! day a release carries them.
//!
//! Design: `docs/design/public-api-v10.md` §3.1 and §3.3, ADR-0105.

const std = @import("std");

/// The tag's name is what a manifest writes; its value is what crosses the ABI. Zero is no
/// grant, so a zeroed argument never names one.
pub const Grant = enum(u32) {
    camera = 1,
    pointer = 2,
    look = 3,
    music = 4,
    mix = 5,
    shadows = 6,
    input_contexts = 7,
    bindings = 8,
    rumble = 9,
    audio_outputs = 10,
    language = 11,

    /// Whether at most one consumer has it at a time (ADR-0105, decision 5).
    pub fn isHeld(self: Grant) bool {
        return switch (self) {
            .camera, .pointer, .look, .music, .mix => true,
            .shadows, .input_contexts, .bindings, .rumble, .audio_outputs, .language => false,
        };
    }

    /// The grant a manifest or an operator spelled, or null for a name this build lacks.
    pub fn fromName(name: []const u8) ?Grant {
        return std.meta.stringToEnum(Grant, name);
    }

    /// The grant a number names, or null. What crosses the ABI is untrusted.
    pub fn fromNumber(number: u32) ?Grant {
        return std.enums.fromInt(Grant, number);
    }
};

pub const GrantSet = std.EnumSet(Grant);

test "grants keep the numbers and names they were published with" {
    const published = [_]struct { u32, []const u8, bool }{
        .{ 1, "camera", true },          .{ 2, "pointer", true },
        .{ 3, "look", true },            .{ 4, "music", true },
        .{ 5, "mix", true },             .{ 6, "shadows", false },
        .{ 7, "input_contexts", false }, .{ 8, "bindings", false },
        .{ 9, "rumble", false },         .{ 10, "audio_outputs", false },
        .{ 11, "language", false },
    };
    try std.testing.expectEqual(published.len, @typeInfo(Grant).@"enum".fields.len);
    for (published) |p| {
        const grant = Grant.fromNumber(p[0]).?;
        try std.testing.expectEqual(grant, Grant.fromName(p[1]).?);
        try std.testing.expectEqual(p[2], grant.isHeld());
    }
    try std.testing.expect(Grant.fromNumber(0) == null);
    try std.testing.expect(Grant.fromNumber(12) == null);
    try std.testing.expect(Grant.fromName("Camera") == null);
    try std.testing.expect(Grant.fromName("") == null);
}
