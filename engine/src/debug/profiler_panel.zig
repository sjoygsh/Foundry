//! Where the frame went, and what it drew (`debug-overlay.md` §4, §10.3).

const std = @import("std");
const Allocator = std.mem.Allocator;

const core = @import("core");
const render3d = @import("render3d");
const ui = @import("ui");

const overlay = @import("overlay.zig");
const View = overlay.View;

/// How many frame totals the plot holds. The recorder's default history, so the plot shows
/// everything the recorder kept and nothing it did not.
pub const plot_samples = 240;

/// How many spans are listed. A frame with more than this has a nesting problem the list
/// would not have helped with anyway.
pub const max_spans = 32;

pub const State = struct {
    /// The plot's samples. Fixed and allocated with the overlay, because the panel must not
    /// allocate outside the frame arena while describing (§12) and `ui.plot` draws a
    /// caller's samples rather than keeping its own.
    samples: [plot_samples]f32 = @splat(0),
    /// Set when there is no profiler, so the plot keeps working off `frameDelta` instead.
    head: usize = 0,

    pub fn describe(ctx: ?*anyopaque, view: *View) anyerror!void {
        const self: *State = @ptrCast(@alignCast(ctx.?));

        const recorder = view.frame.profiler orelse {
            // An answer, not an absence: the profiler is a `Config` field and off in release
            // builds by default, and a panel that showed an empty plot instead of saying so
            // would send somebody hunting for a bug in the engine.
            try view.line("profiler off (Config.profiler)", .{});
            try self.plotDelta(view);
            try describeRenderer(view);
            try describeRenderer3d(view);
            try describeAssets(view);
            try describeAudio(view);
            return;
        };

        if (view.frame.save_profile) |save| {
            if (try ui.button(view.ui, view.ui.childId("save profile"), "save profile")) save.invoke();
        }
        const frame = recorder.latest() orelse {
            try view.line("profiler on, no frame recorded yet", .{});
            return;
        };

        // p95 over the history rather than over the last frame, because the number a person
        // is hunting is the hitch and the last frame is almost never it. `summarise`
        // allocates nothing; the scratch is the frame arena's.
        const totals = try view.arena.alloc(i64, recorder.frameCount());
        const scratch = try view.arena.alloc(i64, totals.len);
        var count: usize = 0;
        var frames = recorder.frames();
        while (frames.next()) |f| : (count += 1) {
            if (count == totals.len) break;
            totals[count] = f.total_ns;
        }
        const summary = core.profile.summarise(totals[0..count], scratch);

        try view.line("frame {d}  {d:.2}ms  p95 {d:.2}ms  max {d:.2}ms", .{
            frame.index,
            millis(frame.total_ns),
            millis(summary.p95_ns),
            millis(summary.max_ns),
        });

        // The recorder's own totals rather than `frameDelta`: a recorded frame is what this
        // program spent, measured by the engine that owns the frame, while `frameDelta` is
        // how long the previous frame took to come round.
        const plotted = recorder.totalsMs(&self.samples);
        try ui.plot(view.ui, plotted, .{ .height = view.ui.style.line_height * 2, .min = 0 });

        if (frame.dropped != 0 or frame.unbalanced != 0) {
            try view.line("{d} span(s) dropped, {d} unbalanced", .{ frame.dropped, frame.unbalanced });
        }

        // **Nothing here is measured by a subsystem timing itself.** `scene` and `physics2d`
        // cannot read a clock at all (§4.1), so every span was opened by a caller that had
        // one — the engine around its own frame, the game around the code it owns.
        var shown: usize = 0;
        for (frame.spans) |s| {
            if (shown == max_spans) break;
            shown += 1;
            const indent = @min(s.depth, 4) * 2;
            try view.line("{s}{s} {d:.2}ms", .{
                "        "[0..indent],
                recorder.nameOf(s.name),
                millis(@intCast(s.durationNs())),
            });
        }

        try describeRenderer(view);
        try describeRenderer3d(view);
        try describeAssets(view);
        try describeAudio(view);
    }

    /// The plot, when there is no recorder to plot. A ring written at the head, which is
    /// what `PlotOptions.first` exists for.
    fn plotDelta(self: *State, view: *View) Allocator.Error!void {
        self.samples[self.head] = view.frame.delta.toSecondsF32() * 1000;
        self.head = (self.head + 1) % self.samples.len;
        try ui.plot(view.ui, &self.samples, .{
            .height = view.ui.style.line_height * 2,
            .first = self.head,
            .min = 0,
        });
    }
};

/// The renderer's statistics, and **the batch count in particular**.
///
/// §10.3 asks for this one to be visible whenever the profiler panel is open, because the
/// overlay is known to inflate it and "known to" is not a diagnosis. `render2d.Stats` has
/// carried these numbers since M2 and this is the first thing that reads them out of a
/// panel rather than a log line.
fn describeRenderer(view: *View) Allocator.Error!void {
    const renderer = view.sources.renderer orelse return;
    const stats = renderer.frameStats();
    try view.line("{d} sprites  {d} glyphs  {d} tiles", .{ stats.sprites, stats.glyphs, stats.tiles });
    try view.line("{d} batches  {d} draw calls  {d} views", .{ stats.batches, stats.draw_calls, stats.views });
    try view.line("{d} KiB vertices  {d} buffers  {d} textures", .{
        stats.vertex_bytes / 1024,
        stats.buffers_used,
        stats.textures_resident,
    });
    // `text.md` §7: the glyph pages, and what this frame cost them.
    try view.line("{d} glyph pages  {d} rasterized  {d} evicted  {d} dropped", .{
        stats.glyph_pages_used,
        stats.glyphs_rasterized,
        stats.glyph_evictions,
        stats.glyphs_dropped,
    });
}

/// `render3d`'s counts for the last frame it drew, beside `render2d`'s (`hierarchy.md` §7).
/// Said to be absent rather than left out, because a 3D game whose line is missing would
/// look like a 3D game that drew nothing.
fn describeRenderer3d(view: *View) Allocator.Error!void {
    const renderer = view.sources.world3d orelse {
        try view.line("no 3D renderer (Sources.world3d)", .{});
        return;
    };
    try describeStats3d(view, renderer.frameStats());
}

fn describeStats3d(view: *View, stats: render3d.Stats) Allocator.Error!void {
    try view.line("3D: {d} draws  {d} culled  {d} blended", .{ stats.draws, stats.culled, stats.blended });
    try view.line("3D: {d} triangles  {d} pipeline binds", .{ stats.triangles, stats.pipeline_binds });
    // `shadows-cascaded.md` §7: each fitted cascade's draws in parentheses, nearest first.
    var per_cascade: [64]u8 = undefined;
    var used: usize = 0;
    for (stats.shadow_cascade_draws[0..@min(stats.shadow_cascades, stats.shadow_cascade_draws.len)], 0..) |draws, i| {
        const part = std.fmt.bufPrint(per_cascade[used..], "{s}{d}", .{ if (i == 0) " (" else " ", draws }) catch break;
        used += part.len;
    }
    if (used != 0) {
        per_cascade[used] = ')';
        used += 1;
    }
    try view.line("3D: {d} lights  {d} cascades  {d} shadow draws{s}  {d} shadow culled", .{ stats.lights, stats.shadow_cascades, stats.shadow_draws, per_cascade[0..used], stats.shadow_culled });
    // `shadows-local.md` §11: point and spot shadows, the tiles they took and what was left out.
    try view.line("3D: {d} local lights  {d} tiles  {d} local draws  {d} translucent  {d} dropped", .{ stats.shadow_local_lights, stats.shadow_tiles, stats.shadow_local_draws, stats.shadow_translucent_draws, stats.shadow_lights_dropped });
    try view.line("3D: {d} skinned draws  {d} skinned vertices  {d} skin budget dropped", .{ stats.skinned_draws, stats.skinned_vertices, stats.skin_budget_dropped });
    try view.line("3D: {d} models pending", .{stats.pending_models});
    // `environment.md` §10: the frame's environment by its content ID, and whether its sky drew.
    if (stats.environment) |id| {
        try view.line("3D: environment {f}  sky {s}", .{ id, if (stats.sky_drawn) "drawn" else "not drawn" });
    } else {
        try view.line("3D: no environment  sky {s}", .{if (stats.sky_drawn) "drawn" else "not drawn"});
    }
    try describeTone(view, stats);
    try view.line("3D: {d} mesh updates  {d} texture writes  {d} KiB uploaded", .{ stats.mesh_updates, stats.texture_writes, stats.uploaded_bytes / 1024 });
    try view.line("3D: {d} particles in {d} emitters  {d} culled  {d} dropped  {d} refused", .{ stats.particles, stats.particle_emitters, stats.particle_emitters_culled, stats.particles_dropped, stats.particle_emitters_refused });
}

/// `tone.md` §9: the frame's tone beside its environment, the EV100 it drew with, its bloom
/// levels, and the latest measurement with its age.
fn describeTone(view: *View, stats: render3d.Stats) Allocator.Error!void {
    const curve = stats.curve orelse {
        try view.line("3D: no tone", .{});
        return;
    };
    var name_buffer: [80]u8 = undefined;
    const name = if (stats.tone) |id| std.fmt.bufPrint(&name_buffer, "{f}", .{id}) catch "?" else "unnamed";
    var ev_buffer: [24]u8 = undefined;
    const ev = if (stats.exposure_ev100) |e| std.fmt.bufPrint(&ev_buffer, "EV100 {d:.2}", .{e}) catch "?" else "unexposed";
    try view.line("3D: tone {s}  {s}  {s}  {d} bloom levels", .{ name, @tagName(curve), ev, stats.bloom_levels });
    if (stats.measured_luminance) |l| {
        try view.line("3D: measured {d:.3} cd/m2  {d} frames ago", .{ l, stats.measurement_age orelse 0 });
    } else {
        try view.line("3D: not measured", .{});
    }
}

/// The frame's `assets.pump` (`background.md` §8): what background loading finished on the
/// main thread this frame, and what is still on its way.
fn describeAssets(view: *View) Allocator.Error!void {
    const pump = view.frame.asset_pump orelse return;
    try view.line("assets: {d} pending  {d} finished  {d} reloaded  {d} failed  {d} KiB uploaded", .{
        pump.pending, pump.finished, pump.reloaded, pump.failed, pump.bytes / 1024,
    });
}

fn describeAudio(view: *View) Allocator.Error!void {
    const mixer = view.sources.mixer orelse return;
    try view.line("{d} voices  {d} sounds  {d} commands dropped", .{
        mixer.activeVoices(),
        mixer.soundCount(),
        mixer.commandsDropped(),
    });
}

/// Nanoseconds as milliseconds, for display only. Never fed back into anything (§3).
fn millis(ns: i64) f32 {
    return @as(f32, @floatFromInt(ns)) / @as(f32, @floatFromInt(core.time.ns_per_ms));
}

// -- tests -----------------------------------------------------------------------------

const testing = std.testing;

test "the panel says the profiler is off rather than showing an empty plot" {
    var test_arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer test_arena.deinit();
    var state: State = .{};
    var ctx = ui.Context.init(testing.allocator, overlay.testStyle());
    defer ctx.deinit();
    ctx.begin(.{}, .init(0, 0, 400, 300));
    var view: View = .{ .ui = &ctx, .arena = test_arena.allocator(), .frame = .{ .asset_pump = .{ .pending = 4 } }, .sources = .{} };
    try State.describe(&state, &view);
    ctx.end();

    try testing.expect(overlay.findText(&ctx, "profiler off"));
    try testing.expect(overlay.findText(&ctx, "no 3D renderer"));
    // The pump's line does not depend on the profiler.
    try testing.expect(overlay.findText(&ctx, "assets: 4 pending"));
}

test "render3d's frame counts are a line beside render2d's" {
    var test_arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer test_arena.deinit();
    var ctx = ui.Context.init(testing.allocator, overlay.testStyle());
    defer ctx.deinit();
    ctx.begin(.{}, .init(0, 0, 400, 300));
    var view: View = .{ .ui = &ctx, .arena = test_arena.allocator(), .frame = .{}, .sources = .{} };
    // A renderer needs a device, which `debug` has no way to make; the line is its stats.
    try describeStats3d(&view, .{ .draws = 12, .culled = 3, .blended = 2, .triangles = 4096, .pipeline_binds = 5, .lights = 3, .shadow_draws = 41, .shadow_culled = 17, .shadow_cascades = 4, .shadow_cascade_draws = .{ 12, 9, 11, 9 }, .shadow_tiles = 13, .shadow_local_lights = 2, .shadow_local_draws = 210, .shadow_translucent_draws = 4, .skinned_draws = 2, .skinned_vertices = 600, .skin_budget_dropped = 1, .mesh_updates = 1, .texture_writes = 3, .uploaded_bytes = 5 * 1024, .particles = 900, .particle_emitters = 4, .particle_emitters_culled = 1, .particles_dropped = 6, .particle_emitters_refused = 2, .environment = .fromString("test:yard"), .sky_drawn = true, .tone = .fromString("test:tones.day"), .curve = .agx, .exposure_ev100 = 11.5, .measured_luminance = 312.25, .measurement_age = 2, .bloom_levels = 6 });
    try describeStats3d(&view, .{ .lights = 1 });
    ctx.end();

    try testing.expect(overlay.findText(&ctx, "3D: 1 lights  0 cascades  0 shadow draws  0 shadow culled"));
    try testing.expect(overlay.findText(&ctx, "3D: 12 draws  3 culled  2 blended"));
    try testing.expect(overlay.findText(&ctx, "3D: 4096 triangles  5 pipeline binds"));
    try testing.expect(overlay.findText(&ctx, "3D: 3 lights  4 cascades  41 shadow draws (12 9 11 9)  17 shadow culled"));
    try testing.expect(overlay.findText(&ctx, "3D: 2 local lights  13 tiles  210 local draws  4 translucent  0 dropped"));
    try testing.expect(overlay.findText(&ctx, "3D: 0 local lights  0 tiles  0 local draws  0 translucent  0 dropped"));
    try testing.expect(overlay.findText(&ctx, "3D: 2 skinned draws  600 skinned vertices  1 skin budget dropped"));
    try testing.expect(overlay.findText(&ctx, "3D: 0 models pending"));
    try testing.expect(overlay.findText(&ctx, "3D: 1 mesh updates  3 texture writes  5 KiB uploaded"));
    try testing.expect(overlay.findText(&ctx, "3D: 900 particles in 4 emitters  1 culled  6 dropped  2 refused"));
    var expected: [128]u8 = undefined;
    try testing.expect(overlay.findText(&ctx, try std.fmt.bufPrint(&expected, "3D: environment {f}  sky drawn", .{core.ContentId.fromString("test:yard")})));
    try testing.expect(overlay.findText(&ctx, "3D: no environment  sky not drawn"));
    try testing.expect(overlay.findText(&ctx, try std.fmt.bufPrint(&expected, "3D: tone {f}  agx  EV100 11.50  6 bloom levels", .{core.ContentId.fromString("test:tones.day")})));
    try testing.expect(overlay.findText(&ctx, "3D: measured 312.250 cd/m2  2 frames ago"));
    try testing.expect(overlay.findText(&ctx, "3D: no tone"));
}

test "the frame's asset pump is a line of counts, and absent without an answer" {
    var test_arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer test_arena.deinit();
    var ctx = ui.Context.init(testing.allocator, overlay.testStyle());
    defer ctx.deinit();
    ctx.begin(.{}, .init(0, 0, 400, 300));
    var view: View = .{ .ui = &ctx, .arena = test_arena.allocator(), .frame = .{}, .sources = .{} };
    try describeAssets(&view);
    view.frame.asset_pump = .{ .pending = 7, .finished = 2, .reloaded = 1, .failed = 3, .bytes = 5 << 20 };
    try describeAssets(&view);
    ctx.end();

    try testing.expect(overlay.findText(&ctx, "assets: 7 pending  2 finished  1 reloaded  3 failed  5120 KiB uploaded"));
    try testing.expect(!overlay.findText(&ctx, "assets: 0 pending"));
}

test "the spans of a recorded frame are listed, nested ones indented" {
    var recorder: core.profile.Recorder = try .init(testing.allocator, .{});
    defer recorder.deinit(testing.allocator);

    recorder.beginFrame(7, at(0));
    recorder.open("simulate", at(1_000_000));
    recorder.open("step", at(1_200_000));
    recorder.close(at(1_900_000));
    recorder.close(at(2_000_000));
    recorder.endFrame(at(3_000_000));

    var state: State = .{};
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();

    var ctx = ui.Context.init(testing.allocator, overlay.testStyle());
    defer ctx.deinit();
    ctx.begin(.{}, .init(0, 0, 400, 300));
    var view: View = .{
        .ui = &ctx,
        .arena = arena.allocator(),
        .frame = .{ .index = 7, .profiler = &recorder },
        .sources = .{},
    };
    try State.describe(&state, &view);
    ctx.end();

    try testing.expect(overlay.findText(&ctx, "frame 7  3.00ms"));
    try testing.expect(overlay.findText(&ctx, "simulate 1.00ms"));
    // Indented by its depth, which is the only thing on screen that says it is inside.
    try testing.expect(overlay.findText(&ctx, "  step 0.70ms"));
}

fn at(ns: i64) core.time.Instant {
    return .{ .ns = ns };
}
