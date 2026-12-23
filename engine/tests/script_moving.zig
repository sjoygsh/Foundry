//! M49 Step 8's exit (`docs/design/lua-3d.md` §16): a figure of a script's walks by its machine and
//! survives a save, and a sound it schedules starts on its exact frame.

const std = @import("std");
const core = @import("core");
const script = @import("script");
const scene = @import("scene");
const whole = @import("script_whole.zig");

const testing = std.testing;
const gpa = testing.allocator;
const Scripted = whole.Scripted;

/// It stands, walks when told, and stops on a step, its foot on the ground and its head turned. Where
/// it is and what it plays are its components', and how many steps it took is the script's.
const walker =
    \\local function same(a, b) return math.abs(a - b) < 0.0001 end
    \\return {
    \\    state_version = 1,
    \\    init = function() return { ticks = 0, steps = 0 } end,
    \\    setup = function(state, own)
    \\        own.drawn = assert(foundry.render3d_instance_create_ex("demo:hero", {}))
    \\        if not state.figure then
    \\            local figure = foundry.world_create_entity()
    \\            foundry.world_transform_set(figure, {})
    \\            assert(foundry.animator_state(figure, 0) == nil)
    \\            assert(foundry.animator_add(figure, "demo:set", "demo:machine"))
    \\            local none, why = foundry.animator_add(figure, "demo:set")
    \\            assert(none == nil and why == "already_exists")
    \\            state.figure = figure
    \\        end
    \\        assert(foundry.render3d_instance_follow(own.drawn, state.figure))
    \\    end,
    \\    update = function(state, step, own)
    \\        local figure = state.figure
    \\        local at, now = foundry.world_transform_get(figure), foundry.animator_state(figure, 0)
    \\        local z = at.translation.z
    \\        assert(now.resolved and now.layers == 1 and now.machine == foundry.id_from_string("demo:machine"))
    \\        if state.ticks == 10 then foundry.animator_param_set(figure, "speed", 1) end
    \\        if state.ticks == 20 then assert(now.state == "going" and now.clip == "walk" and foundry.animator_param_get(figure, "speed") == 1) end
    \\        if z < -2 then foundry.animator_param_set(figure, "speed", 0) end
    \\        if state.ticks == 180 then assert(now.state == "standing" and now.clip == "idle") end
    \\        -- Before its first tick a figure has made no move.
    \\        if state.ticks > 0 then
    \\            local wish = foundry.animator_root_motion(figure)
    \\            at.translation.z = z + wish.translation.z
    \\            foundry.world_transform_set(figure, at)
    \\        end
    \\        local heard = foundry.animator_events(figure)
    \\        if #heard == 1 and heard[1] == foundry.id_from_string("demo:event.step") then state.steps = state.steps + 1 end
    \\
    \\        local grounds = {}
    \\        for i, probe in ipairs(foundry.render3d_instance_foot_probes(own.drawn)) do
    \\            local hit = foundry.physics3d_raycast_ex(probe.origin, probe.direction, probe.distance)
    \\            grounds[i] = hit and { hit = true, point = hit.point, normal = hit.normal } or {}
    \\        end
    \\        assert(#grounds == 1 and grounds[1].hit and same(grounds[1].point.y, 0))
    \\        assert(foundry.render3d_instance_feet(own.drawn, grounds, true))
    \\        assert(foundry.render3d_instance_aim(own.drawn, "head", z < -2 and { x = 1, y = 1.6, z = -4 } or nil))
    \\        local none, why = foundry.render3d_instance_aim(own.drawn, "tail", { x = 1, y = 1.6, z = -4 })
    \\        assert(none == nil and why == "not_found")
    \\        state.ticks = state.ticks + 1
    \\    end,
    \\    frame = function(state) assert(foundry.animator_state(state.figure, 0).set == foundry.id_from_string("demo:set")) end,
    \\}
;

/// The same, and it looks at where it has come to when it is set up after two hundred ticks.
const looking = blk: {
    @setEvalBranchQuota(100_000);
    const what = "own.drawn = ";
    const at = std.mem.indexOf(u8, walker, what).?;
    break :blk walker[0..at] ++
        \\local z = foundry.world_transform_get(state.figure).translation.z
        \\if state.ticks ~= 60 then assert(state.ticks == 200 and state.steps == 4 and z < -2 and z > -2.4) end
        \\
    ++ walker[at..];
};

fn place(s: *Scripted) !u64 {
    var bytes: std.ArrayList(u8) = .empty;
    defer bytes.deinit(gpa);
    try s.w.world.save(&bytes);
    return std.hash.Wyhash.hash(0, bytes.items);
}

test "a script's figure walks by its machine, stops on a step and survives a save" {
    var s: Scripted = undefined;
    try s.init(walker, whole.generous);
    defer s.deinit();
    try s.run(60);
    var saved = try s.save();
    defer saved.deinit();
    try s.run(140);
    const first = try place(&s);
    try s.edit(looking);
    try s.run(1);

    // Taken up mid-stride, by a script that only kept its figure.
    try s.load(&saved);
    try testing.expectEqual(@as(usize, 1), s.w.world.entityCount());
    try s.run(140);
    try testing.expectEqual(first, try place(&s));
    try s.edit(looking ++ " ");
    try s.run(1);
    try testing.expectEqual(@as(u64, 1), s.used(.instances));
}

test "a figure with no machine is played by hand, in a tick and by its owner" {
    var s: Scripted = undefined;
    try s.init(
        \\return { state_version = 1, init = function() return {} end,
        \\setup = function(state, own)
        \\    own.figure = foundry.world_create_entity()
        \\    assert(foundry.animator_add(own.figure, "demo:set", nil))
        \\end,
        \\update = function(state, step, own)
        \\    local figure = own.figure
        \\    if step.tick ~= 0 then foundry.animator_seek(figure, 0.5) return end
        \\    assert(foundry.animator_state(figure, 0).machine == nil)
        \\    assert(foundry.animator_play(figure, { clip = "walk", speed = 2 }))
        \\    assert(foundry.animator_seek(figure, 0.75))
        \\    assert(foundry.animator_play(figure, { clip = "walk", phase = "keep" }))
        \\    local now = foundry.animator_state(figure, 0)
        \\    assert(now.fraction == 0.75 and now.speed == 1 and now.state == "" and not now.finished)
        \\    assert(foundry.animator_set_speed(figure, 0))
        \\    local none, why = foundry.animator_play(figure, { clip = "run" })
        \\    assert(none == nil and why == "not_found")
        \\    none, why = foundry.animator_param_set(figure, "speed", 1)
        \\    assert(none == nil and why == "not_found")
        \\end,
        \\frame = function(state, frame, own, view) view.n = (view.n or 0) + 1 if view.n == 3 then foundry.animator_seek(own.figure, 0) end end }
    , whole.generous);
    defer s.deinit();
    try s.run(2);
    for (0..3) |_| try s.w.frame();
    try testing.expectEqual(script.Status.faulted, s.slot.status);
    try testing.expect(std.mem.indexOf(u8, &s.slot.message_buf, "foundry.animator_seek") != null);
}

test "a script's sound starts on its exact frame, and a stale voice is an answer" {
    var s: Scripted = undefined;
    try s.init(
        \\return { state_version = 1, init = function() return {} end, update = function() end,
        \\frame = function(state, frame, own, view)
        \\    if not view.at then
        \\        local clock = foundry.audio_clock()
        \\        assert(clock.rate == 48000)
        \\        view.at = clock.frame + 1234
        \\        assert(foundry.audio_sound_info("demo:sound.hum").source_frames == 48000)
        \\        view.voice = assert(foundry.audio_play_ex({ sound = "demo:sound.hum", bus = "demo:bus.master", start_at = view.at }))
        \\        assert(foundry.audio_voice_fade(view.voice, { what = "envelope", at = view.at + 500, frames = 250, stop = true }))
        \\        assert(not foundry.audio_voice_state(view.voice).started)
        \\        return
        \\    end
        \\    local now, why = foundry.audio_voice_state(view.voice)
        \\    if now then
        \\        if now.started then assert(now.started_at == view.at) view.heard = true end
        \\        return
        \\    end
        \\    assert(why == "stale_handle" and view.heard)
        \\    local none, set = foundry.audio_set_gain(view.voice, 0.5)
        \\    assert(none == nil and set == "stale_handle")
        \\    assert(select(2, foundry.audio_voice_set_position(view.voice, { x = 0, y = 0, z = 0 })) == "stale_handle")
        \\    assert(select(2, foundry.audio_stop(view.voice)) == "stale_handle")
        \\    view.done = (view.done or 0) + 1
        \\    if view.done == 3 then error("done, from " .. view.at) end
        \\end }
    , whole.generous);
    defer s.deinit();
    var heard: std.ArrayList(f32) = .empty;
    defer heard.deinit(gpa);
    s.w.heard = &heard;
    var frames: u32 = 0;
    while (s.slot.status == .ready and frames < 60) : (frames += 1) try s.w.frame();
    const said = std.mem.sliceTo(&s.slot.message_buf, 0);
    const from = std.mem.indexOf(u8, said, "done, from ") orelse {
        std.debug.print("{s}\n", .{said});
        return error.TestUnexpectedResult;
    };
    const digits = said[from + "done, from ".len ..];
    var end: usize = 0;
    while (end < digits.len and std.ascii.isDigit(digits[end])) end += 1;
    const at = try std.fmt.parseInt(usize, digits[0..end], 10);
    var first: ?usize = null;
    var last: usize = 0;
    for (0..heard.items.len / 2) |i| if (heard.items[i * 2] != 0) {
        if (first == null) first = i;
        last = i;
    };
    try testing.expectEqual(at, first.?);
    // Its fade is over 750 frames in, and the last of it may be a zero of the sound's own.
    try testing.expect(last < at + 750 and last > at + 740);
    try s.expectNothing();
}

test "voices, the listener, the mix and the music are a script's to use, and gone with it" {
    var s: Scripted = undefined;
    try s.init(
        \\return { state_version = 1, init = function() return {} end,
        \\setup = function(state, own)
        \\    for _, grant in ipairs({ "mix", "music" }) do assert(foundry.mod_hold_acquire(grant)) end
        \\    own.voice = assert(foundry.audio_play_ex({ sound = "demo:sound.hum", looping = true, spatial = true, attenuation = "demo:att.near", position = { x = 2, y = 0, z = 0 }, priority = 200 }))
        \\    own.old = assert(foundry.audio_play_ex({ sound = "demo:sound.hum" }))
        \\end,
        \\update = function(state, step, own)
        \\    if step.tick ~= 1 then return end
        \\    assert(foundry.audio_voice_set_position(own.voice, { x = -2, y = 0, z = 0 }) and foundry.audio_voice_set_occlusion(own.voice, 0.5))
        \\    assert(foundry.audio_set_gain(own.voice, 0.5) and foundry.audio_set_pitch(own.voice, 1.5))
        \\    assert(foundry.audio_listener_set({ position = { x = 0, y = 1, z = 0 }, forward = { x = 0, y = 0, z = 1 }, up = { x = 0, y = 1, z = 0 } }))
        \\    assert(foundry.audio_listener_set(nil))
        \\    assert(foundry.audio_bus_set_gain("demo:bus.world", 0.5, 0))
        \\    assert(foundry.audio_effect_set("demo:bus.world", 0, "demo:fx.open", 100) and foundry.audio_effect_set("demo:bus.world", 0, nil, 0))
        \\    assert(foundry.music_play("demo:music.chase") and foundry.music_set_gain(0.5, 0) and foundry.music_stinger("demo:music.caught"))
        \\end,
        \\frame = function(state, frame, own, view)
        \\    view.n = (view.n or 0) + 1
        \\    if view.n == 6 then
        \\        assert(foundry.music_current() == foundry.id_from_string("demo:music.chase"))
        \\        assert(foundry.audio_report().voices >= 3)
        \\        assert(foundry.music_stop(0))
        \\    end
        \\    if view.n == 12 then assert(foundry.music_current() == nil) end
        \\end }
    , whole.generous);
    defer s.deinit();
    try s.run(14);
    try testing.expectEqual(@as(u64, 2), s.used(.voices));
    try s.edit("return { state_version = 1, init = function() return {} end, update = function(state, step) if step.tick > 20 then error('done') end end }");
    for (0..10) |_| try s.w.frame();
    try testing.expectEqual(script.Status.faulted, s.slot.status);
    try s.expectNothing();
}

test "sounds that ended make room in the ledger, and one that plays stays in it" {
    var s: Scripted = undefined;
    try s.init(
        \\return { state_version = 1, init = function() return {} end, setup = function(state, own)
        \\    own.hum = foundry.audio_play_ex({ sound = "demo:sound.hum", looping = true })
        \\    own.first = foundry.audio_play_ex({ sound = "demo:sound.sting" })
        \\    own.last = {}
        \\end,
        \\update = function(state, step, own)
        \\    for i, voice in ipairs(own.last) do foundry.audio_stop(voice) end
        \\    for i = 1, 6 do own.last[i] = assert(foundry.audio_play_ex({ sound = "demo:sound.sting" })) end
        \\    if step.tick == 199 then
        \\        assert(foundry.audio_set_gain(own.hum, 0.5))
        \\        assert(select(2, foundry.audio_stop(own.first)) == "stale_handle")
        \\        error("still here")
        \\    end
        \\end }
    , whole.generous);
    defer s.deinit();
    try s.run(199);
    try testing.expect(s.slot.made.count < 200);
    try s.w.frame();
    try testing.expect(std.mem.indexOf(u8, &s.slot.message_buf, "still here") != null);
    try s.w.frame();
    try s.expectNothing();
}

test "a listener that is given is looked at, and none is the game's own again" {
    var s: Scripted = undefined;
    try s.init(
        \\return { state_version = 1, init = function() return {} end, update = function(state, step, own)
        \\    foundry.mod_hold_acquire("mix")
        \\    assert(foundry.audio_listener_set(nil) and foundry.audio_listener_set())
        \\    local up = { x = 0, y = 1, z = 0 }
        \\    foundry.audio_listener_set({ position = up, forward = up, up = up })
        \\end }
    , whole.generous);
    defer s.deinit();
    try s.w.frame();
    try testing.expectEqual(script.Status.faulted, s.slot.status);
    try testing.expect(std.mem.indexOf(u8, &s.slot.message_buf, "invalid_argument: foundry.audio_listener_set") != null);
}
