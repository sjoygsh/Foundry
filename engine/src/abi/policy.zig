//! What a host lets one consumer do, and how much of it (ADR-0105, `public-api-v10.md` §3).
//!
//! **Consent, not security.** A native mod shares the process, so a grant keeps an honest mod
//! inside what the player agreed to and contains nothing hostile.
//!
//! **A limit counts what is owned now, and the count is never kept.** `Host.used` walks the
//! slots a consumer owns each time it is asked, so no release path has to remember to uncount
//! and a mod that did nothing wrong cannot be starved by one that forgot. The walk is over
//! fixed arrays of at most a thousand entries and happens at creation, never per frame.

const std = @import("std");
const core = @import("core");
const mod = @import("mod");

/// How much one consumer may own at once. The defaults are half of each bound v6 already
/// shares between consumers, so one mod cannot take everything; the rest are the design's.
///
/// `policy_types.ModLimits` carries every field in this order, and a test there holds the two
/// together.
pub const Limits = struct {
    instances: u64 = 512,
    /// Half of the retained set's default eight, itself half of a frame's sixteen.
    lights: u64 = 4,
    casting_lights: u64 = 2,
    bodies: u64 = 128,
    characters: u64 = 8,
    /// Mesh, index and texture bytes at full size.
    geometry_bytes: u64 = 32 << 20,
    meshes: u64 = 64,
    textures: u64 = 32,
    materials: u64 = 64,
    /// Each emitter's declared capacity, not its live count.
    particles: u64 = 8192,
    emitters: u64 = 32,
    nav_meshes: u64 = 2,
    crowds: u64 = 2,
    agents: u64 = 32,
    animated_instances: u64 = 16,
    voices: u64 = 16,
    screens: u64 = 8,
    jobs: u64 = 4,
    /// Input and output together.
    job_bytes: u64 = 16 << 20,
};

/// One countable thing, named as its limit is.
pub const Resource = std.meta.FieldEnum(Limits);

/// One consumer's rights. The default grants nothing and gives the default limits.
pub const Policy = struct {
    grants: mod.GrantSet = .initEmpty(),
    limits: Limits = .{},

    pub fn limit(self: *const Policy, resource: Resource) u64 {
        return switch (resource) {
            inline else => |r| @field(self.limits, @tagName(r)),
        };
    }
};

/// Asked once for each mod, when it is given its identity. A later change of mind takes a hold
/// back (`Host.endHold`); it does not rewrite what a running mod was told it has.
pub const PolicySource = struct {
    ctx: ?*anyopaque = null,
    of: *const fn (ctx: ?*anyopaque, id: core.ContentId) Policy,
};

test "a policy grants nothing until a host says so" {
    const policy: Policy = .{};
    try std.testing.expectEqual(@as(usize, 0), policy.grants.count());
    try std.testing.expectEqual(@as(u64, 512), policy.limit(.instances));
    try std.testing.expectEqual(@as(u64, 16 << 20), policy.limit(.job_bytes));
}
