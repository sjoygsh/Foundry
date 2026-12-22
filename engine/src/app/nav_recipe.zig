//! A `foundry:nav_mesh` record turned into what `nav` builds from (`docs/design/navigation.md` §7,
//! ADR-0109).
//!
//! **The one place both are seen.** `asset` decodes the recipe and cannot name `nav`; `nav` builds
//! from triangles and cannot name a record. M32 left the glue between them to each game, and two
//! samples and every mod would have written it alike.
//!
//! **A source that will not load is said and left out,** as a walk's collision is, so one missing
//! file does not take a level's navigation with it. `omitted` counts them. A recipe that is itself
//! wrong is refused, because there is no sensible mesh to build from it.

const std = @import("std");
const asset = @import("asset");
const core = @import("core");
const data = @import("data");
const nav = @import("nav");

const Allocator = std.mem.Allocator;
const ContentId = core.ContentId;
const log = core.log.scoped(.app);

/// A recipe's volumes and links as `nav` takes them, and which area each index is.
const Features = struct {
    costs: [nav.max_areas]f32 = undefined,
    cost_count: usize = 0,
    /// `areas[i]` is the area of index `i + 1`; index 0 is unmarked floor.
    areas: [asset.nav_mesh.max_areas]ContentId = @splat(.none),
    volumes: [nav.max_volumes]nav.Volume = undefined,
    volume_count: usize = 0,
    links: [nav.max_links]nav.LinkInput = undefined,
    link_count: usize = 0,

    fn read(self: *Features, settings: *const asset.nav_mesh.Settings, store: *const data.Store) asset.nav_mesh.DecodeError!void {
        self.cost_count = try asset.nav_mesh.resolveAreas(settings, store, self.costs[0..nav.max_areas]);
        const areas = settings.areas(&self.areas);
        for (settings.volumes(), self.volumes[0..settings.volumes().len]) |v, *out| {
            var at: u8 = 0;
            for (areas, 1..) |id, i| {
                if (id.eql(v.area)) at = @intCast(i);
            }
            out.* = .{ .area = at, .min = v.min, .max = v.max };
        }
        self.volume_count = settings.volumes().len;
        for (settings.links(), self.links[0..settings.links().len]) |l, *out| {
            out.* = .{ .kind = @enumFromInt(@intFromEnum(l.kind)), .from = l.from, .to = l.to, .two_way = l.two_way, .cost = l.cost, .snap = l.snap, .arc = l.arc };
        }
        self.link_count = settings.links().len;
    }
};

pub const Error = error{
    /// No record has this ID.
    MissingRecipe,
    /// The record is not a `foundry:nav_mesh`.
    WrongKind,
    /// It does not read, or names something that is not what it should be. The log says which.
    InvalidRecipe,
    OutOfMemory,
};

/// A recipe read and its sources loaded, ready to build. The sources borrow the loaded assets, so
/// it lives until the build has copied them (`nav.Build.start` returns having done so).
pub const NavRecipe = struct {
    config: nav.Config,
    sources: std.ArrayList(nav.Source) = .empty,
    held: std.ArrayList(asset.AssetHandle) = .empty,
    /// Sources named and left out, because they did not load.
    omitted: u32 = 0,
    parts: Features = .{},

    /// Reads the record and acquires its sources, in recipe order.
    pub fn read(gpa: Allocator, store: *const data.Store, assets: *asset.Registry, id: ContentId) Error!NavRecipe {
        const record = store.lookup(id) orelse return error.MissingRecipe;
        if (!record.schema.id.eql(asset.nav_mesh.nav_mesh.id)) return error.WrongKind;
        const settings = asset.nav_mesh.decode(record.fields) catch |err| return refused(id, err);
        asset.nav_mesh.checkSources(&settings, store, asset.schemas.collision_mesh.id) catch |err| return refused(id, err);
        var self: NavRecipe = .{ .config = configOf(&settings) };
        errdefer self.deinit(gpa, assets);
        self.parts.read(&settings, store) catch |err| return refused(id, err);
        for (settings.sources()) |source| {
            try self.held.ensureUnusedCapacity(gpa, 1);
            const handle = assets.acquire(gpa, source) catch |err| {
                log.warn("navigation source {f} omitted ({t})", .{ source, err });
                self.omitted += 1;
                continue;
            };
            self.held.appendAssumeCapacity(handle);
            const product = assets.getIfLoader(handle, asset.collisionMeshLoader()) orelse {
                log.warn("navigation source {f} omitted (not collision)", .{source});
                self.omitted += 1;
                continue;
            };
            const geometry = asset.collision_mesh.fromPayload(product.payload);
            try self.sources.append(gpa, .{ .positions = geometry.positions, .indices = geometry.indices });
        }
        return self;
    }

    fn refused(id: ContentId, err: asset.nav_mesh.DecodeError) Error {
        log.warn("{f}: navigation mesh {s}", .{ id, asset.nav_mesh.describe(err) });
        return error.InvalidRecipe;
    }

    /// Lets the assets go.
    pub fn deinit(self: *NavRecipe, gpa: Allocator, assets: *asset.Registry) void {
        for (self.held.items) |handle| assets.release(handle);
        self.held.deinit(gpa);
        self.sources.deinit(gpa);
        self.* = undefined;
    }

    /// Something of the caller's own, after the recipe's. What it borrows is the caller's to keep.
    pub fn append(self: *NavRecipe, gpa: Allocator, source: nav.Source) Allocator.Error!void {
        try self.sources.append(gpa, source);
    }

    /// Its volumes and links, borrowed.
    pub fn features(self: *const NavRecipe) nav.Features {
        const p = &self.parts;
        if (p.volume_count == 0) return .{ .links = p.links[0..p.link_count] };
        return .{ .costs = p.costs[0..p.cost_count], .volumes = p.volumes[0..p.volume_count], .links = p.links[0..p.link_count] };
    }

    /// Which `foundry:nav_area` each of a built mesh's area indices is, from index 1.
    pub fn areas(self: *const NavRecipe) []const ContentId {
        return self.parts.areas[0 .. self.parts.cost_count - 1];
    }
};

/// The recipe as `nav` takes it, field for field.
fn configOf(s: *const asset.nav_mesh.Settings) nav.Config {
    var out: nav.Config = undefined;
    inline for (std.meta.fields(nav.Config)) |f| @field(out, f.name) = @field(s, f.name);
    return out;
}

test {
    _ = NavRecipe;
}
