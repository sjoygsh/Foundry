//! What a script made, and how the slot ends it (ADR-0112, `docs/design/lua-3d.md` §6).
//!
//! `described.c` fills the list as calls succeed. Here it is emptied, when the script that filled it
//! stops, is replaced, or is given another state. **Only the package's own system or frame callback
//! may do it:** there the host knows whose things they are (§7).

const std = @import("std");
const c = @import("root.zig").c;

const Api = c.FoundryApi_v10;
pub const Made = c.FoundryScriptMade;

/// Where a kind may be ended, by the host's rule and not by ours.
pub const Where = enum { tick, frame, either };

const Rule = struct {
    kind: u32,
    where: Where,
    end: *const fn (*const Api, c.FoundryMod, c.FoundryScriptThing) c.FoundryResult,
};

/// In the order they go: what shows a thing before the thing, and holds last.
const rules = [_]Rule{
    .{ .kind = c.SCRIPT_MADE_INSTANCE, .where = .either, .end = handle("render3d_instance_destroy") },
    .{ .kind = c.SCRIPT_MADE_LIGHT, .where = .either, .end = handle("render3d_light_destroy") },
    .{ .kind = c.SCRIPT_MADE_EMITTER, .where = .tick, .end = handle("particles_destroy") },
    .{ .kind = c.SCRIPT_MADE_VOICE, .where = .either, .end = handle("audio_stop") },
    .{ .kind = c.SCRIPT_MADE_NAV_CROWD, .where = .tick, .end = handle("nav_crowd_destroy") },
    .{ .kind = c.SCRIPT_MADE_NAV_MESH, .where = .tick, .end = handle("nav_mesh_destroy") },
    .{ .kind = c.SCRIPT_MADE_NAV_VIEW, .where = .frame, .end = handle("nav_mesh_destroy") },
    .{ .kind = c.SCRIPT_MADE_CHARACTER, .where = .tick, .end = handle("physics3d_character_destroy") },
    .{ .kind = c.SCRIPT_MADE_BODY, .where = .tick, .end = handle("physics3d_body_destroy") },
    .{ .kind = c.SCRIPT_MADE_BODY_2D, .where = .tick, .end = handle("physics_destroy_body") },
    .{ .kind = c.SCRIPT_MADE_MATERIAL, .where = .either, .end = handle("runtime_material_destroy") },
    .{ .kind = c.SCRIPT_MADE_TEXTURE, .where = .either, .end = handle("runtime_texture_destroy") },
    .{ .kind = c.SCRIPT_MADE_MESH, .where = .either, .end = handle("runtime_mesh_destroy") },
    .{ .kind = c.SCRIPT_MADE_SCREEN, .where = .frame, .end = handle("ui_screen_close") },
    .{ .kind = c.SCRIPT_MADE_SPRITE_TEXTURE, .where = .either, .end = handle("render_destroy_texture") },
    .{ .kind = c.SCRIPT_MADE_JOB, .where = .either, .end = handle("job_release") },
    .{ .kind = c.SCRIPT_MADE_REQUEST, .where = .either, .end = handle("asset_acquire_release") },
    .{ .kind = c.SCRIPT_MADE_REQUEST_MET, .where = .either, .end = handle("asset_acquire_release") },
    .{ .kind = c.SCRIPT_MADE_ASSET, .where = .either, .end = &releaseAsset },
    // What went on goes off first, since only so many may be on.
    .{ .kind = c.SCRIPT_MADE_CONTEXT_ON, .where = .either, .end = switched(0) },
    .{ .kind = c.SCRIPT_MADE_CONTEXT_OFF, .where = .either, .end = switched(1) },
    .{ .kind = c.SCRIPT_MADE_RUMBLE, .where = .either, .end = &still },
    .{ .kind = c.SCRIPT_MADE_NET_SESSION, .where = .either, .end = handle("net_session_close") },
    .{ .kind = c.SCRIPT_MADE_HOLD, .where = .either, .end = &releaseHold },
};

comptime {
    // A kind nothing here ends would stay for good.
    for (@typeInfo(c).@"struct".decls) |decl| {
        @setEvalBranchQuota(1_000_000);
        if (!std.mem.startsWith(u8, decl.name, "SCRIPT_MADE_") or std.mem.eql(u8, decl.name, "SCRIPT_MADE_NOTHING")) continue;
        var found = 0;
        for (rules) |rule| found += @intFromBool(rule.kind == @field(c, decl.name));
        if (found != 1) @compileError("made.zig does not end " ++ decl.name ++ " exactly once");
    }
}

/// An entry that takes the handle and nothing else.
fn handle(comptime entry: []const u8) *const fn (*const Api, c.FoundryMod, c.FoundryScriptThing) c.FoundryResult {
    return &struct {
        fn end(api: *const Api, _: c.FoundryMod, thing: c.FoundryScriptThing) c.FoundryResult {
            const call = @field(api, entry) orelse return c.FOUNDRY_ERR_UNAVAILABLE;
            return call(.{ .bits = thing.bits });
        }
    }.end;
}

/// Once for each time it was acquired.
fn releaseAsset(api: *const Api, _: c.FoundryMod, thing: c.FoundryScriptThing) c.FoundryResult {
    const call = api.asset_release orelse return c.FOUNDRY_ERR_UNAVAILABLE;
    for (0..thing.extra) |_| _ = call(.{ .bits = thing.bits });
    return call(.{ .bits = thing.bits });
}

fn switched(comptime back: u8) *const fn (*const Api, c.FoundryMod, c.FoundryScriptThing) c.FoundryResult {
    return &struct {
        fn end(api: *const Api, self: c.FoundryMod, thing: c.FoundryScriptThing) c.FoundryResult {
            const call = api.input_context_set orelse return c.FOUNDRY_ERR_UNAVAILABLE;
            return call(self, .{ .hash = thing.bits }, back);
        }
    }.end;
}

fn still(api: *const Api, self: c.FoundryMod, thing: c.FoundryScriptThing) c.FoundryResult {
    const call = api.input_rumble orelse return c.FOUNDRY_ERR_UNAVAILABLE;
    return call(self, @intCast(thing.bits), 0, 0, 0);
}

fn releaseHold(api: *const Api, self: c.FoundryMod, thing: c.FoundryScriptThing) c.FoundryResult {
    const call = api.mod_hold_release orelse return c.FOUNDRY_ERR_UNAVAILABLE;
    return call(self, @intCast(thing.bits));
}

/// Ends every thing of a kind that ends in one of `now`, newest first within a kind, and forgets it.
pub fn clear(made: *Made, api: *const Api, self: c.FoundryMod, now: std.EnumSet(Where)) void {
    for (rules) |rule| {
        if (!now.contains(rule.where)) continue;
        var i = made.count;
        while (i > 0) {
            i -= 1;
            const thing = made.things[i];
            if (thing.kind != rule.kind) continue;
            // Gone already is as good as ended. Nothing else can fail here that trying again would
            // mend, so it is forgotten whatever the answer.
            _ = rule.end(api, self, thing);
            std.mem.copyForwards(c.FoundryScriptThing, made.things[i .. made.count - 1], made.things[i + 1 .. made.count]);
            made.count -= 1;
        }
    }
}
