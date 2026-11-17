//! Tones by content ID: a compiled package to the renderer's tone (`docs/design/tone.md` §8,
//! ADR-0093).
//!
//! `render3d.Content` reads a `foundry:tone`, its `foundry:color_grade` and the grade's
//! `foundry:color_lut`, compiled from a `.cube` file, and makes the renderer's tone. These tests
//! run over the real compiler, store, registry and renderer, as `environment_residency.zig`'s do.

const std = @import("std");
const asset = @import("asset");
const render3d = @import("render3d");
const model_content = @import("model_content.zig");

const testing = std.testing;
const Stack = model_content.Stack;
const id = model_content.id;

const cube =
    \\LUT_3D_SIZE 2
    \\0 0 0
    \\1 0 0
    \\0 1 0
    \\1 1 0
    \\0 0 1
    \\1 0 1
    \\0 1 1
    \\0.9 0.8 0.7
;

const records =
    \\foundry:texture demo:textures.face { source "textures/face.png" }
    \\foundry:material demo:materials.plain {}
    \\foundry:color_grade demo:grades.warm { temperature 4000 contrast 1.1 lut demo:luts.warm }
    \\foundry:color_grade demo:grades.plain { saturation 0.5 }
    \\foundry:color_grade demo:grades.lost { lut demo:luts.absent }
    \\foundry:color_grade demo:grades.texture { lut demo:textures.face }
    \\foundry:tone demo:tones.warm { curve "agx" grade demo:grades.warm bloom { strength 0.06 radius 1.5 } exposure { mode "auto" ev100 10 min_ev100 3 max_ev100 15 low_percent 40 } }
    \\foundry:tone demo:tones.plain { grade demo:grades.plain }
    \\foundry:tone demo:tones.bare { }
    \\foundry:tone demo:tones.absent { grade demo:grades.absent }
    \\foundry:tone demo:tones.material { grade demo:materials.plain }
    \\foundry:tone demo:tones.lost { grade demo:grades.lost }
    \\foundry:tone demo:tones.texture { grade demo:grades.texture }
;

fn toneStack() !*Stack {
    const stack = try Stack.init(1);
    errdefer stack.deinit();
    const face = try model_content.checkerPng(stack.gpa, 8);
    defer stack.gpa.free(face);
    try stack.install("textures/face.png", face);
    try stack.write("luts/warm.cube", cube);
    try stack.write("content.fdt", records);
    try stack.build();
    return stack;
}

fn constantsOf(stack: *Stack, handle: render3d.ToneHandle) render3d.renderer.ToneConstants {
    return stack.renderer.tones.getConst(handle).?.constants;
}

test "a tone is made from its grade and table, and the same ID is the same handle" {
    const stack = try toneStack();
    defer stack.deinit();
    const warm = try stack.content.acquireTone(id("demo:tones.warm"));
    try testing.expectEqual(warm, try stack.content.acquireTone(id("demo:tones.warm")));
    const constants = constantsOf(stack, warm);
    try testing.expectEqual([4]u32{ 1, 1, 2, 0 }, constants.mode);
    const folded = render3d.tone.fold(.{ .temperature = 4000, .contrast = 1.1 });
    try testing.expectEqual(folded.white_balance[0][0], constants.white_balance[0][0]);
    try testing.expectEqual(@as(f32, 1.1), constants.white_balance[0][3]);
    // The record's bloom: its strength in the constants, its radius beside them.
    try testing.expectEqual(@as(f32, 0.06), constants.bloom[0]);
    try testing.expectEqual(@as(f32, 1.5), stack.renderer.tones.getConst(warm).?.bloom_radius);
    // An automatic exposure measures with its record's percentiles; a fixed one, none.
    try testing.expectEqual(@as(f32, 40), stack.renderer.tones.getConst(warm).?.metering.?.low_percent);
    try testing.expectEqual(id("demo:tones.warm"), stack.renderer.toneName(warm).?);

    const plain = try stack.content.acquireTone(id("demo:tones.plain"));
    try testing.expectEqual([4]u32{ 0, 1, 0, 0 }, constantsOf(stack, plain).mode);
    try testing.expect(stack.renderer.tones.getConst(plain).?.metering == null);
    const bare = try stack.content.acquireTone(id("demo:tones.bare"));
    try testing.expectEqual(render3d.renderer.ToneConstants.none, constantsOf(stack, bare));

    // A frame names it; release keeps it until the last reference goes.
    try stack.renderer.begin(.{
        .camera = .{ .vertical_fov = std.math.pi / 2.0, .near = 0.1, .far = 10 },
        .target_size = .{ .width = model_content.target_size, .height = model_content.target_size },
        .tone = warm,
    });
    try stack.finish(null);
    stack.content.releaseTone(warm);
    try testing.expect(stack.renderer.toneLive(warm));
    stack.content.releaseTone(warm);
    try testing.expect(!stack.renderer.toneLive(warm));
    stack.content.releaseTone(plain);
    stack.content.releaseTone(bare);
}

test "a tone whose grade or table is missing or the wrong kind is refused by name and holds nothing" {
    const stack = try toneStack();
    defer stack.deinit();
    try testing.expectError(error.ToneNotFound, stack.content.acquireTone(id("demo:tones.nowhere")));
    try testing.expectError(error.NotATone, stack.content.acquireTone(id("demo:grades.warm")));
    for ([_][]const u8{ "demo:tones.absent", "demo:tones.material", "demo:tones.lost", "demo:tones.texture" }) |which| {
        try testing.expectError(error.InvalidToneRecord, stack.content.acquireTone(id(which)));
    }
    try testing.expectEqual(@as(u32, 0), stack.renderer.tones.count());
}

test "a reload re-reads a tone behind the same handle, and a broken one keeps drawing as it did" {
    const stack = try toneStack();
    defer stack.deinit();
    const warm = try stack.content.acquireTone(id("demo:tones.warm"));
    defer stack.content.releaseTone(warm);
    // The same ID, now Neutral and ungraded.
    const changed = std.mem.replaceOwned(u8, stack.gpa, records, "foundry:tone demo:tones.warm { curve \"agx\" grade demo:grades.warm bloom { strength 0.06 radius 1.5 } exposure { mode \"auto\" ev100 10 min_ev100 3 max_ev100 15 low_percent 40 } }", "foundry:tone demo:tones.warm { curve \"neutral\" }") catch unreachable;
    defer stack.gpa.free(changed);
    try stack.write("content.fdt", changed);
    try stack.reload();
    try testing.expect(stack.renderer.toneLive(warm));
    try testing.expectEqual(render3d.renderer.ToneConstants.none, constantsOf(stack, warm));

    // Now it names a grade that is gone: it keeps the last tone it had.
    const broken = std.mem.replaceOwned(u8, stack.gpa, records, "foundry:tone demo:tones.warm { curve \"agx\" grade demo:grades.warm bloom { strength 0.06 radius 1.5 } exposure { mode \"auto\" ev100 10 min_ev100 3 max_ev100 15 low_percent 40 } }", "foundry:tone demo:tones.warm { curve \"agx\" grade demo:grades.gone }") catch unreachable;
    defer stack.gpa.free(broken);
    try stack.write("content.fdt", broken);
    try stack.reload();
    try testing.expectEqual(render3d.renderer.ToneConstants.none, constantsOf(stack, warm));
}
