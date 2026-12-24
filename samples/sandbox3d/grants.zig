//! What each mod with code, native or Lua, may do here (ADR-0105): the player's grants and limits, asked for in the
//! environment as consent is.
//!
//! - `FOUNDRY_SANDBOX3D_GRANTS=tinker:content=camera+look,other:content=all` grants by content ID.
//!   A mod not named, or a grant not listed, is not granted: a mod's `wants` asks, and only this
//!   answers.
//! - `FOUNDRY_SANDBOX3D_LIMITS=tinker:content=instances:2+voices:1` lowers or raises what one mod
//!   may own at once; what it does not name keeps the ABI's default.
//!
//! **Malformed input refuses the whole list, never a part of it**, as `native.Consent` does: a
//! player who mistyped one name must not be left with a different set from the one they wrote.
const std = @import("std");
const abi = @import("abi");
const core = @import("core");
const data = @import("data");
const mod = @import("mod");

pub const Error = error{ InvalidGrants, InvalidLimits, TooManyMods };

pub const Policies = struct {
    entries: [max_mods]Entry = undefined,
    len: usize = 0,

    pub const max_mods = 64;
    const Entry = struct { id: core.ContentId, policy: abi.Policy };

    pub fn parse(grants: ?[]const u8, limits: ?[]const u8) Error!Policies {
        var out: Policies = .{};
        var mods = Mods.of(grants);
        while (try mods.next(error.InvalidGrants)) |item| {
            const entry = try out.slot(item.id);
            if (std.mem.eql(u8, item.rest, "all")) {
                entry.policy.grants = .initFull();
                continue;
            }
            var names = std.mem.splitScalar(u8, item.rest, '+');
            while (names.next()) |raw| {
                const grant = mod.Grant.fromName(std.mem.trim(u8, raw, " ")) orelse return error.InvalidGrants;
                entry.policy.grants.insert(grant);
            }
        }
        mods = Mods.of(limits);
        while (try mods.next(error.InvalidLimits)) |item| {
            const entry = try out.slot(item.id);
            var parts = std.mem.splitScalar(u8, item.rest, '+');
            while (parts.next()) |raw| try setLimit(&entry.policy.limits, std.mem.trim(u8, raw, " "));
        }
        return out;
    }

    /// Nothing granted and the default limits, unless the player said otherwise.
    pub fn of(self: *const Policies, id: core.ContentId) abi.Policy {
        for (self.entries[0..self.len]) |*e| if (e.id.eql(id)) return e.policy;
        return .{};
    }

    /// The host's, over `self` at its final address.
    pub fn source(self: *Policies) abi.PolicySource {
        return .{ .ctx = self, .of = answer };
    }

    fn answer(ctx: ?*anyopaque, id: core.ContentId) abi.Policy {
        const self: *const Policies = @ptrCast(@alignCast(ctx.?));
        return self.of(id);
    }

    fn slot(self: *Policies, id: core.ContentId) Error!*Entry {
        for (self.entries[0..self.len]) |*e| if (e.id.eql(id)) return e;
        if (self.len == max_mods) return error.TooManyMods;
        self.entries[self.len] = .{ .id = id, .policy = .{} };
        self.len += 1;
        return &self.entries[self.len - 1];
    }
};

/// `id=rest` items between commas. A content ID holds no `=` or `,`.
const Mods = struct {
    items: std.mem.SplitIterator(u8, .scalar),
    const Item = struct { id: core.ContentId, rest: []const u8 };

    fn of(text: ?[]const u8) Mods {
        return .{ .items = std.mem.splitScalar(u8, text orelse "", ',') };
    }
    fn next(self: *Mods, comptime refusal: Error) Error!?Item {
        while (self.items.next()) |raw| {
            const item = std.mem.trim(u8, raw, " ");
            if (item.len == 0) continue;
            const at = std.mem.indexOfScalar(u8, item, '=') orelse return refusal;
            const id = data.contentId(std.mem.trim(u8, item[0..at], " ")) catch return refusal;
            return .{ .id = id, .rest = std.mem.trim(u8, item[at + 1 ..], " ") };
        }
        return null;
    }
};

fn setLimit(limits: *abi.Limits, text: []const u8) Error!void {
    const at = std.mem.indexOfScalar(u8, text, ':') orelse return error.InvalidLimits;
    const value = std.fmt.parseInt(u64, text[at + 1 ..], 10) catch return error.InvalidLimits;
    inline for (std.meta.fields(abi.Limits)) |field| if (std.mem.eql(u8, field.name, text[0..at])) {
        @field(limits, field.name) = value;
        return;
    };
    return error.InvalidLimits;
}

const testing = std.testing;
const tinker = core.ContentId.fromString("tinker:content");
const other = core.ContentId.fromString("other:content");

test "grants: a mod has what the player listed, by content ID, and nothing is granted by default" {
    const p = try Policies.parse(" tinker:content = camera + look , other:content=all,", "tinker:content=instances:2+voices:1");
    try testing.expectEqual(@as(usize, 2), p.of(tinker).grants.count());
    try testing.expect(p.of(tinker).grants.contains(.camera) and p.of(tinker).grants.contains(.look));
    try testing.expectEqual(std.enums.values(mod.Grant).len, p.of(other).grants.count());
    try testing.expectEqual(@as(u64, 2), p.of(tinker).limits.instances);
    try testing.expectEqual(@as(u64, 1), p.of(tinker).limits.voices);
    try testing.expectEqual((abi.Limits{}).lights, p.of(tinker).limits.lights);
    try testing.expectEqual(abi.Limits{}, p.of(other).limits);
    const none = try Policies.parse(null, null);
    try testing.expectEqual(@as(usize, 0), none.of(tinker).grants.count());
}

test "grants: a mistake refuses the whole list" {
    for ([_][]const u8{ "tinker:content", "tinker:content=", "tinker:content=camera+flight", "tinker:content=camera+", "../bad=camera", "other:content=all,tinker:content=Camera" }) |text|
        try testing.expectError(error.InvalidGrants, Policies.parse(text, null));
    for ([_][]const u8{ "tinker:content", "tinker:content=", "tinker:content=voices", "tinker:content=voices:-1", "tinker:content=ears:2", "tinker:content=voices:1+" }) |text|
        try testing.expectError(error.InvalidLimits, Policies.parse(null, text));
    var many: std.ArrayList(u8) = .empty;
    defer many.deinit(testing.allocator);
    for (0..Policies.max_mods + 1) |i| try many.print(testing.allocator, "m{d}:content=look,", .{i});
    try testing.expectError(error.TooManyMods, Policies.parse(many.items, null));
}
