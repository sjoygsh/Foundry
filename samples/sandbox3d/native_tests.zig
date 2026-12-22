const std = @import("std");
const abi = @import("abi");
const app = @import("app");
const asset = @import("asset");
const core = @import("core");
const data = @import("data");
const mod = @import("mod");
const platform = @import("platform");
const render3d = @import("render3d");
const native_mod = @import("native.zig");
const Native = native_mod.Native;
const Consent = native_mod.Consent;
const Orrery = @import("orrery.zig").Orrery;
const Walk = @import("walk.zig").Walk;
const Tour = @import("tour.zig").Tour;
const options = @import("walk_test_options");
const testing = std.testing;

test "native3d: consent is bounded, per package, deduplicated and refuses malformed input whole" {
    try testing.expectEqual(@as(usize, 0), (try Consent.parse(null)).len);
    const granted = try Consent.parse(" orbiter:content, ,orbiter:content,plinth:content ");
    try testing.expectEqual(@as(usize, 2), granted.len);
    try testing.expect(granted.contains(Native.orbiter_id));
    try testing.expect(!granted.contains(.fromString("other:content")));
    try testing.expectError(error.InvalidConsent, Consent.parse("orbiter:content,../bad"));
    var text: std.ArrayList(u8) = .empty;
    defer text.deinit(testing.allocator);
    for (0..65) |i| {
        var buf: [64]u8 = undefined;
        try text.appendSlice(testing.allocator, try std.fmt.bufPrint(&buf, "extra:p{d},", .{i}));
    }
    try testing.expectError(error.TooManyConsents, Consent.parse(text.items));
}

fn proof(consented: bool) !u64 {
    const gpa = testing.allocator;
    const engine = try app.Engine.init(gpa, .{ .headless = true, .workers = 0, .content_dir = options.generated, .content = &.{
        .{ .base_dir = std.fs.path.dirname(options.core_package).?, .file = std.fs.path.basename(options.core_package), .root = "core-assets" },
        .{ .base_dir = std.fs.path.dirname(options.package).?, .file = std.fs.path.basename(options.package), .root = "sandbox3d-assets" },
        .{ .base_dir = std.fs.path.dirname(options.orbiter_package).?, .file = std.fs.path.basename(options.orbiter_package), .root = "orbiter-assets" },
    } });
    defer engine.deinit();
    // Mount generated fixtures exactly as install does, under the loaded package handles.
    try engine.assets.mount(gpa, engine.store.findPackage(Native.orbiter_id).?, options.orbiter_generated);
    try engine.assets.registerLoader(gpa, asset.collisionMeshLoader());
    var renderer = try render3d.Renderer.init(gpa, engine.gpu, .{ .cull = false });
    defer renderer.deinit();
    var content = render3d.Content.init(gpa, &renderer, &engine.assets, .default);
    defer content.deinit();
    var walk = Walk.init(gpa);
    defer walk.deinit(&engine.assets);
    const dt = engine.step_delta.toSecondsF32();
    walk.refresh(&engine.store, &engine.assets, dt);
    var orrery: Orrery = undefined;
    try orrery.init(gpa, engine.jobs());
    defer orrery.deinit();
    var native: Native = undefined;
    try native.init(engine, &orrery.world, &content, &walk.world);
    var live = true;
    defer if (live) native.deinit();
    var scratch = testing.tmpDir(.{});
    defer scratch.cleanup();
    const root = try scratch.dir.realPathFileAlloc(std.testing.io, ".", gpa);
    defer gpa.free(root);
    try scratch.dir.createDir(std.testing.io, "orbiter", .default_dir);
    const name = try abi.libraryFileNameAlloc(gpa, "orbiter");
    defer gpa.free(name);
    const destination = try platform.os.joinPath(gpa, &.{ root, "orbiter", name });
    defer gpa.free(destination);
    const library = try engine.os.readFile(gpa, options.orbiter_library, 16 * 1024 * 1024);
    defer gpa.free(library);
    try engine.os.writeFile(destination, library);
    const entry: mod.Entry = .{ .id = Native.orbiter_id, .name = "orbiter:content", .base_dir = root, .file = "orbiter.fpk", .root = "orbiter", .version = 2, .abi = .{ .min = 9, .max = 9 }, .native = "orbiter" };
    var diags: data.Diagnostics = .init(gpa, .default);
    defer diags.deinit(gpa);
    const consent = try Consent.parse(if (consented) "orbiter:content" else null);
    // Consent alone is never selection. No entry supplied means no library opened.
    try native.load(&.{}, consent, &diags);
    try testing.expectEqual(@as(usize, 0), native.loader.loaded.items.len);
    const baseline_bodies = walk.world.bodies.count();
    const baseline_systems = orrery.world.systemCount();
    try native.load(&.{entry}, consent, &diags);
    // After the native load, as the sample does it: a mod's types come before any entity.
    orrery.populate(&engine.store);
    const baseline_entities = orrery.world.entityCount();
    try testing.expectEqual(@as(usize, 0), diags.items.items.len);
    try testing.expect(engine.store.lookup(.fromString("orbiter:models.orbiter")) != null);
    if (!consented) {
        try testing.expectEqual(@as(usize, 0), native.loader.loaded.items.len);
        try testing.expectEqual(@as(u32, 0), native.instances.instances.count());
        try testing.expectEqual(@as(u32, 0), native.instances.lights.count());
        try testing.expectEqual(baseline_bodies, walk.world.bodies.count());
        try testing.expectEqual(baseline_systems, orrery.world.systemCount());
        return 0;
    }
    try testing.expect(native.orbiter_owner != null);
    try testing.expectEqual(@as(u32, 1), native.instances.instances.count());
    try testing.expectEqual(@as(u32, 1), native.instances.lights.count());
    // The pair is made on the orbiter's first tick, not at its init (`saves.md`, Step 6).
    try testing.expectEqual(baseline_entities, orrery.world.entityCount());
    orrery.step(.{ .tick = 0, .delta = engine.step_delta });
    try testing.expectEqual(baseline_entities + 2, orrery.world.entityCount());
    try testing.expectEqual(baseline_systems + 1, orrery.world.systemCount());
    const solid = walk.world.body(native.body().?).?;
    try testing.expectEqualDeep(core.math.Vec3.init(0.4, 0.5, 0.25), solid.shape.box.half_extents);
    try testing.expectError(error.OrbiterNotDrawn, native.proveBlocking(&walk, dt));
    const solid_handle = native.body().?;
    const healthy_pose = walk.world.body(solid_handle).?.pose;
    var wrong_pose = healthy_pose;
    wrong_pose.rotation = .fromAxisAngle(.up, 0.4);
    _ = try walk.world.setPose(gpa, solid_handle, wrong_pose);
    try testing.expectError(error.OrbiterStateMismatch, native.record());
    _ = try walk.world.setPose(gpa, solid_handle, healthy_pose);
    // A stationary native writer cannot pass merely because it has live objects.
    for (0..Native.proof_ticks - 1) |_| try native.record();
    try testing.expectError(error.OrbiterDidNotMove, native.record());
    native.ticks = 0;
    native.hash = 0xcbf29ce484222325;
    native.first = null;
    for (0..Native.proof_ticks) |tick| {
        orrery.step(.{ .tick = tick, .delta = engine.step_delta });
        try native.record();
    }
    var retained = native.instances.instances.iterator();
    const instance = retained.next().?.id;
    try native.instances.setVisible(instance, false);
    try renderer.begin(.{ .camera = .{}, .target_size = .{ .width = 64, .height = 64 } });
    try native.submit(&content, &renderer);
    try testing.expect(!native.submitted); // A light alone is not a model submission.
    try testing.expectError(error.OrbiterNotDrawn, native.proveBlocking(&walk, dt));
    try native.instances.setVisible(instance, true);
    try renderer.begin(.{ .camera = .{}, .target_size = .{ .width = 64, .height = 64 } });
    try native.submit(&content, &renderer);
    try testing.expectEqual(@as(usize, 1), renderer.draws.items.len);
    try testing.expectEqual(@as(u32, 1), renderer.light_count);
    const material = renderer.materials.getConst(renderer.draws.items[0].material).?.desc;
    try testing.expect(material.shading.eql(render3d.lit_id));
    try testing.expectEqual(@as(f32, 0.7), material.base_color[2]);
    try testing.expect(native.submitted);
    try native.proveBlocking(&walk, dt);
    try testing.expect(native.blocked);
    var tour: Tour = .{ .emit = false };
    while (!tour.done()) try tour.advance(&walk, dt);
    try testing.expect(tour.failed == null);
    try testing.expectEqual(@as(u64, 0xb85b52c97d259db4), tour.hash);
    const fingerprint = native.hash;
    // The cost-mode bound uses actual plinth content, not a synthetic renderer object.
    const plinth_bytes = try engine.os.readFile(gpa, options.plinth_package, 16 * 1024 * 1024);
    defer gpa.free(plinth_bytes);
    const plinth = try engine.store.add(gpa, "plinth:content", plinth_bytes, &engine.schemas, &diags);
    try engine.assets.mount(gpa, plinth, options.plinth_generated);
    try native.fillStress();
    try testing.expectEqual(@as(u32, 1024), native.instances.instances.count());
    try testing.expectError(error.TooManyInstances, native.instances.create(&content, 0, .fromString("plinth:models.plinth"), .identity));
    try renderer.begin(.{ .camera = .{}, .target_size = .{ .width = 64, .height = 64 } });
    try native.submit(&content, &renderer);
    try testing.expectEqual(@as(usize, 1024), renderer.draws.items.len);
    native.deinit();
    live = false;
    try testing.expectEqual(baseline_bodies, walk.world.bodies.count());
    try testing.expectEqual(baseline_entities, orrery.world.entityCount());
    try testing.expectEqual(@as(u32, 0), content.models.count());
    // Unbound, inactive registered trampoline remains safe while its image stays mapped.
    orrery.step(.{ .tick = Native.proof_ticks + 1, .delta = engine.step_delta });
    return fingerprint;
}

test "native3d: unconsented package retains content and creates no code registrations or objects" {
    if (comptime !options.available) return error.SkipZigTest;
    try testing.expectEqual(@as(u64, 0), try proof(false));
}

test "native3d: real C99 orbiter moves, submits lit, blocks player, replays and cleans up" {
    if (comptime !options.available) return error.SkipZigTest;
    const first = try proof(true);
    try testing.expect(first != 0);
    try testing.expectEqual(first, try proof(true));
}

// -- the orbiter's save (`saves.md` §1, M47 Step 6) ----------------------------------------

/// One run of the sample's world, as `main` builds it: the packages, the walk world the orbiter
/// stands its body in, the orrery and the native host, the orbiter loaded or not, and the
/// orrery populated after it, so the orbiter's component type comes before any entity.
const Session = struct {
    gpa: std.mem.Allocator,
    engine: *app.Engine,
    renderer: render3d.Renderer,
    content: render3d.Content,
    walk: Walk,
    orrery: Orrery,
    native: Native,
    scratch: std.testing.TmpDir,

    fn init(self: *Session, orbiter: bool) !void {
        const gpa = testing.allocator;
        const all = [_]app.ContentPackage{
            .{ .base_dir = std.fs.path.dirname(options.core_package).?, .file = std.fs.path.basename(options.core_package), .root = "core-assets" },
            .{ .base_dir = std.fs.path.dirname(options.package).?, .file = std.fs.path.basename(options.package), .root = "sandbox3d-assets" },
            .{ .base_dir = std.fs.path.dirname(options.orbiter_package).?, .file = std.fs.path.basename(options.orbiter_package), .root = "orbiter-assets" },
        };
        self.gpa = gpa;
        self.engine = try app.Engine.init(gpa, .{ .headless = true, .workers = 0, .content_dir = options.generated, .content = all[0..if (orbiter) 3 else 2] });
        errdefer self.engine.deinit();
        if (orbiter) try self.engine.assets.mount(gpa, self.engine.store.findPackage(Native.orbiter_id).?, options.orbiter_generated);
        try self.engine.assets.registerLoader(gpa, asset.collisionMeshLoader());
        self.renderer = try render3d.Renderer.init(gpa, self.engine.gpu, .{ .cull = false });
        self.content = render3d.Content.init(gpa, &self.renderer, &self.engine.assets, .default);
        self.walk = Walk.init(gpa);
        self.walk.refresh(&self.engine.store, &self.engine.assets, self.engine.step_delta.toSecondsF32());
        try self.orrery.init(gpa, self.engine.jobs());
        try self.native.init(self.engine, &self.orrery.world, &self.content, &self.walk.world);
        self.scratch = testing.tmpDir(.{});
        if (orbiter) {
            const root = try self.scratch.dir.realPathFileAlloc(std.testing.io, ".", gpa);
            defer gpa.free(root);
            try self.scratch.dir.createDir(std.testing.io, "orbiter", .default_dir);
            const name = try abi.libraryFileNameAlloc(gpa, "orbiter");
            defer gpa.free(name);
            const destination = try platform.os.joinPath(gpa, &.{ root, "orbiter", name });
            defer gpa.free(destination);
            const library = try self.engine.os.readFile(gpa, options.orbiter_library, 16 * 1024 * 1024);
            defer gpa.free(library);
            try self.engine.os.writeFile(destination, library);
            const entry: mod.Entry = .{ .id = Native.orbiter_id, .name = "orbiter:content", .base_dir = root, .file = "orbiter.fpk", .root = "orbiter", .version = 2, .abi = .{ .min = 9, .max = 9 }, .native = "orbiter" };
            var diags: data.Diagnostics = .init(gpa, .default);
            defer diags.deinit(gpa);
            try self.native.load(&.{entry}, try Consent.parse("orbiter:content"), &diags);
            try testing.expect(self.native.orbiter_owner != null);
        }
        self.orrery.populate(&self.engine.store);
    }

    fn deinit(self: *Session) void {
        self.native.deinit();
        self.orrery.deinit();
        self.walk.deinit(&self.engine.assets);
        self.content.deinit();
        self.renderer.deinit();
        self.scratch.cleanup();
        self.engine.deinit();
    }

    fn step(self: *Session, ticks: u64) void {
        for (0..ticks) |i| self.orrery.step(.{ .tick = i, .delta = self.engine.step_delta });
    }

    fn save(self: *Session) !std.ArrayList(u8) {
        var arena: std.heap.ArenaAllocator = .init(self.gpa);
        defer arena.deinit();
        var out: std.ArrayList(u8) = .empty;
        errdefer out.deinit(self.gpa);
        _ = try self.orrery.saveWith(try self.native.extras(arena.allocator(), self.engine), &out);
        return out;
    }

    const Loaded = struct { report: *const @import("scene").PackageReport, restored: @import("scene").storage.Restored };

    fn load(self: *Session, bytes: []const u8) !Loaded {
        var saved: @import("scene").save.Saved = .init(self.gpa);
        defer saved.deinit();
        _ = self.orrery.load(bytes, &saved) orelse return error.SaveRefused;
        const after = try self.native.loaded(self.engine, &saved);
        return .{ .report = after.report, .restored = after.restored };
    }

    /// The orbiter's `orbiter:spin` on its parent: `turns` and `spun`, by the struct's layout.
    fn spin(self: *Session) ?struct { turns: i64, spun: u32 } {
        const t = self.orrery.world.findComponent(.fromStringUnchecked("orbiter:spin")) orelse return null;
        var it = self.orrery.world.liveEntities();
        while (it.next()) |e| {
            const bytes = self.orrery.world.readComponent(e, t) orelse continue;
            return .{ .turns = std.mem.readInt(i64, bytes[0..8], .little), .spun = std.mem.readInt(u32, bytes[8..12], .little) };
        }
        return null;
    }
};

test "native3d: the orbiter's turn and storage survive a fresh session, and re-save byte for byte" {
    if (comptime !options.available) return error.SkipZigTest;
    var first: Session = undefined;
    try first.init(true);
    defer first.deinit();
    first.step(40);
    const turned = first.spin().?;
    try testing.expect(turned.turns > 30);
    var bytes = try first.save();
    defer bytes.deinit(testing.allocator);

    var second: Session = undefined;
    try second.init(true);
    defer second.deinit();
    second.step(3);
    const after = try second.load(bytes.items);
    try testing.expect(after.report.same());
    try testing.expectEqual(@as(u32, 1), after.restored.filled);
    try testing.expectEqual(turned.turns, second.spin().?.turns);
    var again = try second.save();
    defer again.deinit(testing.allocator);
    try testing.expectEqualSlices(u8, bytes.items, again.items);
    // And it goes on from there, through the handles its storage kept.
    second.step(10);
    try testing.expectEqual(turned.turns + 10, second.spin().?.turns);
}

test "native3d: without the orbiter, its save reports it missing, loads the rest and keeps its storage" {
    if (comptime !options.available) return error.SkipZigTest;
    var first: Session = undefined;
    try first.init(true);
    defer first.deinit();
    first.step(20);
    var bytes = try first.save();
    defer bytes.deinit(testing.allocator);

    var bare: Session = undefined;
    try bare.init(false);
    defer bare.deinit();
    const after = try bare.load(bytes.items);
    try testing.expect(after.report.known);
    try testing.expectEqual(@as(usize, 1), after.report.missing.len);
    const missing = after.report.missing[0];
    try testing.expect(missing.package.id.eql(Native.orbiter_id));
    try testing.expectEqual(@as(u32, 2), missing.package.version);
    try testing.expectEqual(@as(u32, 1), missing.types);
    try testing.expectEqual(@as(u32, 1), missing.components);
    try testing.expectEqual(@as(u32, 1), after.restored.kept);
    try testing.expectEqual(first.orrery.world.entityCount(), bare.orrery.world.entityCount());

    // Saved again without it, the orbiter's storage goes with the save, its package listed as
    // not loaded, and the orbiter finds it there when it comes back.
    var carried = try bare.save();
    defer carried.deinit(testing.allocator);
    var back: Session = undefined;
    try back.init(true);
    defer back.deinit();
    const returned = try back.load(carried.items);
    try testing.expectEqual(@as(u32, 1), returned.restored.filled);
    try testing.expectEqual(@as(usize, 1), returned.report.added.len);
    // Its pair is there; its turn was dropped by the save made without it, and comes back
    // from the start on its next tick.
    try testing.expect(back.spin() == null);
    back.step(1);
    try testing.expectEqual(@as(i64, 1), back.spin().?.turns);
}

test "native3d: a save from the orbiter's first component version migrates through its converter" {
    if (comptime !options.available) return error.SkipZigTest;
    // Written by the sample with the orbiter at package version 1, whose `orbiter:spin` held
    // only `turn` (`saves.md`, Step 6's resolution). Its pair had turned 35 ticks.
    const v1 = @embedFile("testdata/saves/orbiter_v1.fsav");
    var s: Session = undefined;
    try s.init(true);
    defer s.deinit();
    s.step(2);
    const after = try s.load(v1);
    try testing.expectEqual(@as(usize, 1), after.report.changed.len);
    try testing.expectEqual(@as(u32, 1), after.report.changed[0].saved_version);
    try testing.expectEqual(@as(u32, 2), after.report.changed[0].package.version);
    try testing.expectEqual(@as(u32, 1), after.restored.filled);
    const spun = s.spin().?;
    try testing.expectEqual(@as(i64, 35), spun.turns);
    try testing.expectEqual(@as(u32, 0), spun.spun);
    s.step(5);
    try testing.expectEqual(@as(i64, 40), s.spin().?.turns);
}
