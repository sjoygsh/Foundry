//! M49 Step 6's exit (`docs/design/lua-3d.md` §7): a mesh a script computes, with a texture it
//! paints, is drawn, read back, and gone when the script stops. And the rest of what it may show:
//! particles, the camera, the pointer, the sky and the tone.
//!
//! The null device draws no pixels, so the colours are proved by the bar's Metal run.

const std = @import("std");
const abi = @import("abi");
const core = @import("core");
const script = @import("script");
const models = @import("model_content.zig");
const whole = @import("script_whole.zig");

const testing = std.testing;
const Scripted = whole.Scripted;

/// Two metres square and facing the camera, red on the left and green on the right until told.
const sheet =
    \\local function paint(left, right, width)
    \\    local texels = {}
    \\    for y = 1, 4 do
    \\        for x = 1, width do texels[#texels + 1] = x <= width / 2 and left or right end
    \\    end
    \\    return table.concat(texels)
    \\end
    \\local red, green, white = "\xff\0\0\xff", "\0\xff\0\xff", string.pack("BBBB", 255, 255, 255, 255)
    \\local quad = string.pack("I4I4I4I4I4I4", 0, 1, 2, 0, 2, 3)
    \\local function square(half) return { positions = { -half, 0, 0, half, 0, 0, half, 2, 0, -half, 2, 0 }, uvs = { 0, 1, 1, 1, 1, 0, 0, 0 }, indices = quad } end
    \\return {
    \\    state_version = 1,
    \\    init = function() return { step = 0 } end,
    \\    setup = function(state, own)
    \\        own.paint = assert(foundry.runtime_texture_create({ width = 4, height = 4, filter = "nearest", wrap = "clamp", pixels = paint(red, green, 4) }))
    \\        own.paper = assert(foundry.runtime_material_create({ base_color_texture = own.paint }))
    \\        own.mesh = assert(foundry.runtime_mesh_create(square(1)))
    \\        own.sheet = assert(foundry.render3d_instance_create_mesh(own.mesh, { own.paper }, {}))
    \\    end,
    \\    update = function(state, step, own)
    \\        for _, m in ipairs(step.messages) do
    \\            state.step = state.step + 1
    \\            if state.step == 1 then assert(foundry.runtime_texture_write(own.paint, 0, 0, 2, 4, paint(white, white, 2)))
    \\            elseif state.step == 2 then assert(foundry.runtime_mesh_update(own.mesh, square(0.5)))
    \\            elseif state.step == 3 then assert(foundry.runtime_material_set(own.paper, { base_color = { 0, 1, 0, 1 } }))
    \\            elseif state.step == 4 then assert(foundry.render3d_instances_set_worlds({ own.sheet }, { { translation = { x = 0, y = 50, z = 0 } } }))
    \\            else error("done") end
    \\        end
    \\    end,
    \\    frame = function(state, frame, own, view)
    \\        local ready = foundry.runtime_mesh_state(own.mesh) == "ready" and foundry.runtime_texture_state(own.paint) == "ready"
    \\            and foundry.runtime_material_state(own.paper) == "ready"
    \\        -- Four frames shown of each, so that the last of them was drawn from what is ready.
    \\        view.shown = ready and (view.shown or 0) + 1 or 0
    \\        if view.shown == 4 then foundry.send("next") view.shown = -100000 end
    \\        if view.step ~= state.step then view.step, view.shown = state.step, 0 end
    \\    end,
    \\}
;

/// Frames until the script has gone on to `step`, the pixels of the last before it kept.
fn until(s: *Scripted, pixels: *models.Pixels, wanted: u32) !void {
    var seen: models.Pixels = undefined;
    s.w.pixels = &seen;
    defer s.w.pixels = null;
    for (0..20_000) |_| {
        pixels.* = seen;
        const before = try s.stateHash();
        try s.w.frame();
        if (s.slot.status != .ready) return;
        if (try s.stateHash() != before and wanted != 0) return;
        try std.Thread.yield();
    }
    return error.NeverReady;
}

test "a script's computed mesh is drawn with the texture it painted, changed in place, and gone with it" {
    var s: Scripted = undefined;
    try s.init(sheet, whole.generous);
    defer s.deinit();
    const colour = struct {
        fn at(of: *Scripted, pixels: *const models.Pixels, x: usize, want: [3]f32) !void {
            try models.expectColour(of.w.stack, pixels, x, 16, want);
        }
    }.at;
    const sky: [3]f32 = .{ 0, 0, 1 };
    var pixels: models.Pixels = undefined;
    // The tick that took the message drew the change too, so what is kept is the frame before it.
    try until(&s, &pixels, 1);
    try colour(&s, &pixels, 12, .{ 1, 0, 0 });
    try colour(&s, &pixels, 19, .{ 0, 1, 0 });
    try colour(&s, &pixels, 4, sky);
    try testing.expectEqual(@as(u64, 4 * (12 + 8) + 6 * 4 + 4 * 4 * 4), s.used(.geometry_bytes));
    try until(&s, &pixels, 2);
    try colour(&s, &pixels, 12, .{ 1, 1, 1 });
    try colour(&s, &pixels, 19, .{ 0, 1, 0 });
    try until(&s, &pixels, 3);
    try colour(&s, &pixels, 12, sky);
    try colour(&s, &pixels, 15, .{ 1, 1, 1 });
    try until(&s, &pixels, 4);
    try colour(&s, &pixels, 15, .{ 0, 1, 0 });
    try testing.expectEqual(@as(u64, 1), s.used(.meshes));
    try testing.expectEqual(@as(u32, 4), s.slot.made.count);
    // Moved out of sight, and then an error.
    try until(&s, &pixels, 0);
    try colour(&s, &pixels, 15, sky);
    try testing.expectEqual(script.Status.faulted, s.slot.status);
    try s.w.frame();
    try s.expectNothing();
    try testing.expectEqual(@as(u32, 0), s.w.geometry.meshes.count() + s.w.geometry.textures.count() + s.w.geometry.materials.count());
}

test "particles, the camera, the pointer, the sky and the tone, against the engine's own answers" {
    var s: Scripted = undefined;
    try s.init(
        \\return { state_version = 1, init = function() return {} end,
        \\setup = function(state, own)
        \\    for _, hold in ipairs({ "camera", "look", "pointer" }) do assert(foundry.mod_hold_acquire(hold)) end
        \\    own.sparks = assert(foundry.particles_create("demo:fx.sparks", { translation = { x = 0, y = 1, z = 0 } }, 7))
        \\    assert(foundry.frame_environment_set("demo:environments.dusk") and foundry.frame_tone_set("demo:tones.auto"))
        \\    foundry.pointer_capture_set(true)
        \\end,
        \\update = function(state, step, own)
        \\    if step.tick == 5 then
        \\        assert(foundry.particles_count(own.sparks) > 0)
        \\        assert(foundry.particles_stop(own.sparks) and foundry.particles_clear(own.sparks))
        \\        assert(foundry.particles_set_transform(own.sparks, { translation = { x = 3, y = 1, z = 0 } }))
        \\    elseif step.tick == 7 then
        \\        assert(foundry.particles_count(own.sparks) == 0 and foundry.particles_play(own.sparks))
        \\    elseif step.tick == 12 then
        \\        assert(foundry.particles_count(own.sparks) > 0 and foundry.particles_destroy(own.sparks))
        \\        assert(foundry.frame_environment_set(nil) and foundry.frame_tone_set())
        \\        foundry.mod_hold_release("camera")
        \\        local got, why = foundry.render3d_camera_set({ position = { x = 0, y = 0, z = 0 }, rotation = { x = 0, y = 0, z = 0, w = 1 }, fov_y = 1, near = 0.1, far = 10, width = 0, height = 0 })
        \\        assert(got == nil and why == "refused")
        \\    end
        \\end,
        \\frame = function(state, frame, own, view)
        \\    view.n = (view.n or 0) + 1
        \\    if view.n <= 5 then
        \\        assert(foundry.render3d_camera_set({ position = { x = view.n, y = 2, z = 9 }, rotation = { x = 0, y = 0, z = 0, w = 1 },
        \\            fov_y = 1, near = 0.1, far = 100, width = 0, height = 0 }))
        \\    end
        \\    if view.n > 6 then assert(foundry.frame_exposure() and foundry.render3d_stats().particles >= 0) end
        \\end }
    , whole.generous);
    defer s.deinit();
    try s.run(3);
    try testing.expectEqual(@as(f32, 3), s.w.host.heldCamera().?.position.x);
    try testing.expectEqual(@as(u32, 1), s.w.particles.emitters.count());
    try s.run(4);
    try testing.expect(s.w.stats.sky_drawn);
    try testing.expectEqual(@as(u64, 1), s.used(.emitters));
    try testing.expectEqual(@as(u32, 4), s.slot.made.count);
    try s.run(8);
    try testing.expectEqual(@as(u32, 0), s.w.particles.emitters.count());
    try testing.expect(s.w.host.heldCamera() == null);
    try testing.expect(!s.w.stats.sky_drawn);
    try testing.expectEqual(@as(u32, 2), s.slot.made.count);
}

test "geometry past its limit is an answer, and an emitter left behind is ended in a tick" {
    const tight: abi.PolicySource = .{ .of = &struct {
        fn of(_: ?*anyopaque, _: core.ContentId) abi.Policy {
            return .{ .limits = .{ .meshes = 1, .textures = 1, .materials = 1, .geometry_bytes = 128, .emitters = 1 } };
        }
    }.of };
    var s: Scripted = undefined;
    try s.init(
        \\local triangle = { positions = { 0, 0, 0, 1, 0, 0, 0, 1, 0 }, indices = { 0, 1, 2 } }
        \\return { state_version = 1, init = function() return {} end, update = function(state, step, own)
        \\    if step.tick == 0 then
        \\        assert(foundry.runtime_mesh_create(triangle) and foundry.particles_create("demo:fx.sparks", {}, 0))
        \\        for _, make in ipairs({ function() return foundry.runtime_mesh_create(triangle) end, function() return foundry.particles_create("demo:fx.sparks", {}, 1) end,
        \\            function() return foundry.runtime_texture_create({ width = 8, height = 8, pixels = string.pack("c256", "") }) end }) do
        \\            local got, why = make() assert(got == nil and why == "limit")
        \\        end
        \\    end
        \\end,
        \\frame = function(state, frame) if state.stop then error("done") end end }
    , tight);
    defer s.deinit();
    try s.run(2);
    try testing.expectEqual(@as(u32, 2), s.slot.made.count);
    // Reloaded while the game is paused: the mesh may go in a frame, the emitter only in a tick.
    try s.edit("return { state_version = 1, init = function() return {} end, update = function() end, frame = function() end }");
    s.w.engine.beginFrame();
    try s.w.draw();
    s.w.engine.endFrame();
    try testing.expectEqual([2]u64{ 0, 1 }, .{ s.used(.meshes), s.used(.emitters) });
    try s.run(1);
    try s.expectNothing();
}
