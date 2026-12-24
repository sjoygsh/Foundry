//! Hostile scripts against the real engine, with an honest one beside them (`docs/design/lua-3d.md`
//! §13): whatever a script does, the host runs on, its neighbour's ticks are as they would have been,
//! and nothing of its own is left behind.
//!
//! The sweep writes its scripts from `calls.zig`'s own table, so a call that is added is attacked. The
//! binding is what it is after; v10 itself is attacked in `abi_hostile_sweep.zig`.

const std = @import("std");
const core = @import("core");
const physics2d = @import("physics2d");
const script = @import("script");
const shared = @import("script_whole.zig");
const whole = @import("whole_host.zig");

const testing = std.testing;
const gpa = testing.allocator;
const c = script.c;
const Scripted = shared.Scripted;

const calls: []const c.ScriptCall = (script.Config{}).calls;

// -- The neighbour ------------------------------------------------------------------------------

/// It has something of most kinds, and checks each tick that all of it is as it left it.
const honest =
    \\local far = 4096
    \\return {
    \\    state_version = 1,
    \\    init = function() return { n = 0, x = 0, sums = 0, post = foundry.id_from_string("demo:nothing") } end,
    \\    setup = function(state, own)
    \\        own.at = assert(foundry.world_create_entity())
    \\        assert(foundry.world_transform_set(own.at, { translation = { x = state.x, y = 0, z = 0 }, rotation = { x = 0, y = 0, z = 0, w = 1 }, scale = { x = 1, y = 1, z = 1 } }))
    \\        own.lamp = assert(foundry.render3d_instance_create_ex("demo:models.lamp", { translation = { x = far, y = 0, z = 0 } }))
    \\        own.light = assert(foundry.render3d_light_create_ex({ kind = "point", color = { x = 1, y = 1, z = 1 }, intensity = 1, range = 2, position = { x = far, y = 2, z = 0 } }))
    \\        own.body = assert(foundry.physics3d_body_create_ex({ kind = "kinematic", layer = 1 << 20, mask = 0, user = 7, shape = { kind = "sphere", radius = 0.5, half_height = 0, half_extents = { x = 0, y = 0, z = 0 } },
    \\            pose = { position = { x = far, y = 0, z = 0 }, rotation = { x = 0, y = 0, z = 0, w = 1 } } }))
    \\        assert(foundry.animator_add(own.at, "demo:set", "demo:machine"))
    \\    end,
    \\    update = function(state, step, own)
    \\        state.n = state.n + 1
    \\        assert(foundry.world_transform_get(own.at).translation.x == state.x)
    \\        state.x = (state.x * 5 + state.n) % 1021
    \\        assert(foundry.world_transform_set(own.at, { translation = { x = state.x, y = 0, z = 0 }, rotation = { x = 0, y = 0, z = 0, w = 1 }, scale = { x = 1, y = 1, z = 1 } }))
    \\        local hit = assert(foundry.physics3d_raycast_ex({ x = far, y = 9, z = 0 }, { x = 0, y = -1, z = 0 }, 20, { mask = 1 << 20 }))
    \\        assert(hit.user == 7)
    \\        assert(foundry.animator_param_set(own.at, "speed", state.n % 3))
    \\        if own.job then
    \\            local status, bytes = foundry.job_poll(own.job)
    \\            if status ~= "pending" then
    \\                assert(status == "succeeded")
    \\                state.sums = (state.sums * 31 + string.unpack("<i4", bytes)) % 1000003
    \\                foundry.job_release(own.job)
    \\                own.job = nil
    \\            end
    \\        elseif state.n % 8 == 0 then
    \\            own.job = assert(foundry.job_start("quiet:scripts.sum", string.pack("<i4", state.n), 3))
    \\        end
    \\    end,
    \\    frame = function(state, frame, own, view)
    \\        assert(own.lamp and own.at)
    \\        assert(foundry.mod_limits() and own.job ~= false)
    \\    end,
    \\}
;
const quiet_sum: Scripted.File = .{ .name = "quiet:scripts.sum", .text =
    \\return function(given) return string.pack("<i4", string.unpack("<i4", given) * 7919 % 65521) end
};

const Pair = struct {
    s: Scripted,
    quiet: *script.Slot,
    ticks: usize = 0,

    /// `attacker` is the first file, and the neighbour's two are after it.
    fn init(p: *Pair, attacker: []const u8, more: []const Scripted.File) !void {
        p.ticks = 0;
        var files: [6]Scripted.File = undefined;
        files[0] = .{ .name = "quiet:scripts.main", .text = honest };
        files[1] = quiet_sum;
        @memcpy(files[2..][0..more.len], more);
        try p.s.initWith(attacker, files[0 .. 2 + more.len], shared.generous);
        errdefer p.s.deinit();
        const self = try p.s.w.host.issueMod(.fromString("quiet:mod"), "quiet:mod");
        p.quiet = try p.s.manager.add(.{
            .package = .fromString("quiet:mod"),
            .package_name = "quiet:mod",
            .entry = .fromString("quiet:scripts.main"),
            .binding = 3,
            .self = self.bits,
        });
        p.s.manager.activateAll();
        try p.check();
    }

    fn deinit(p: *Pair) void {
        p.s.deinit();
    }

    fn message(slot: *const script.Slot) []const u8 {
        return std.mem.sliceTo(&slot.message_buf, 0);
    }

    fn check(p: *Pair) !void {
        if (p.quiet.status != .ready) std.debug.print("the neighbour: {s}\n", .{message(p.quiet)});
        try testing.expectEqual(script.Status.ready, p.quiet.status);
    }

    fn frame(p: *Pair) !void {
        try p.s.w.frame();
        p.ticks += 1;
        try p.check();
    }

    /// The neighbour's state is what it would be after as many ticks with nobody beside it.
    fn expectUntouched(p: *Pair) !void {
        const hash = try hashOf(p);
        var alone: Pair = undefined;
        try alone.init(idle, &.{});
        defer alone.deinit();
        for (0..p.ticks) |_| try alone.frame();
        try testing.expectEqual(try hashOf(&alone), hash);
    }

    fn hashOf(p: *Pair) !u64 {
        const state = (try p.s.manager.saveState(p.quiet)).?;
        defer gpa.free(state.bytes);
        return std.hash.Wyhash.hash(0, state.bytes);
    }

    /// The attacker replaced by one that does nothing, and everything it had made gone.
    fn expectGone(p: *Pair) !void {
        try p.s.edit(idle);
        for (0..4) |_| try p.frame();
        try p.s.expectNothing();
    }
};

const idle = "return { state_version = 1, init = function() return {} end, update = function() end, frame = function() end }";

// -- The sweep ----------------------------------------------------------------------------------

const Writer = struct {
    out: std.ArrayList(u8) = .empty,
    rng: core.rng.Pcg32,
    /// Of a hundred values, how many are not what is asked for.
    wrong: u32 = 0,
    /// Kinds of handle this program has or will have one of, by their tag.
    made: [64]bool = @splat(false),
    /// One has to wait for a mesh to be built.
    late: bool = false,
    lines: usize = 0,

    fn deinit(w: *Writer) void {
        w.out.deinit(gpa);
    }

    fn put(w: *Writer, text: []const u8) void {
        w.out.appendSlice(gpa, text) catch @panic("no memory");
    }

    fn print(w: *Writer, comptime format: []const u8, args: anytype) void {
        w.out.print(gpa, format, args) catch @panic("no memory");
    }

    fn pick(w: *Writer, from: []const []const u8) []const u8 {
        return from[w.rng.below(@intCast(from.len))];
    }

    fn chance(w: *Writer, percent: u32) bool {
        return w.rng.below(100) < percent;
    }

    /// What no call asks for, or not there.
    const junk = [_][]const u8{
        "nil",                       "true",         "false",       "{}",         "''",             "'\\255\\254'",    "0",               "-1",
        "2^53",                      "1e308",        "0/0",         "1/0",        "-1/0",           "math.maxinteger", "math.mininteger", "loop",
        "many",                      "long",         "math.sin",    "keep",       "foundry",        "state",           "own",             "step",
        "{ 1, 2, 3 }",               "{ x = 1 }",    "{ [0] = 1 }", "'a\\0b'",    "function() end", "{ {}, {} }",      "gone",            "foundry.id_from_string('demo:hero')",
        "{ x = '1', y = 1, z = 1 }", "{ size = 4 }", "0.5",         "2147483648", "4294967296",     "k",               "'demo:nothing'",  "'no id'",
    };

    fn wrongs(w: *Writer) bool {
        if (!w.chance(w.wrong)) return false;
        w.put(w.pick(&junk));
        return true;
    }

    /// Values whose fields depend on each other, or that cost seconds when they are large.
    const whole_values = std.StaticStringMap([]const u8).initComptime(.{
        .{ "FoundryTransform", "{ translation = { x = 0, y = 0, z = 0 }, rotation = { x = 0, y = 0, z = 0, w = 1 }, scale = { x = 1, y = 1, z = 1 } }" },
        .{ "FoundryBody3DDescEx", "{ kind = 'kinematic', layer = 1, mask = 1, user = 3, shape = { kind = 'sphere', radius = 0.5, half_height = 0, half_extents = { x = 0, y = 0, z = 0 } }, pose = { position = { x = 0, y = 1, z = 0 }, rotation = { x = 0, y = 0, z = 0, w = 1 } } }" },
        .{ "FoundryCharacterConfigEx", "{ push = 0, config = { radius = 0.3, height = 1.8, max_slope = 0.8, step_height = 0.3, snap_distance = 0.1, max_move = 1, layer = 4, mask = 1 } }" },
        .{ "FoundryShape3D", "{ kind = 'sphere', radius = 0.5 }" },
        .{ "FoundryPose3D", "{ position = { x = 0, y = 1, z = 0 } }" },
        .{ "FoundryQuat", "{ x = 0, y = 0, z = 0, w = 1 }" },
        .{ "FoundryRuntimeMeshDesc", "{ positions = { 0,0,0, 1,0,0, 0,1,0, 0,0,1 }, indices = string.pack('I4I4I4', 0, 1, 2) }" },
        .{ "FoundryRuntimeMeshUpdate", "{ positions = { 0,0,0, 1,0,0, 0,1,0, 0,0,1 } }" },
        .{ "FoundryRuntimeTextureDesc", "{ width = 2, height = 2, pixels = 'abcdabcdabcdabcd' }" },
        .{ "FoundryNavBox", "{ half_extents = { x = 1, y = 1, z = 1 }, pose = { position = { x = 6, y = 0, z = 3 }, rotation = { x = 0, y = 0, z = 0, w = 1 } } }" },
        .{ "FoundryRender3DCamera", "{ position = { x = 0, y = 1, z = 3 }, rotation = { x = 0, y = 0, z = 0, w = 1 }, fov_y = 1, near = 0.1, far = 50, width = 0, height = 0 }" },
    });

    fn value(w: *Writer, t: [*c]const c.ScriptType, call: []const u8) void {
        if (w.wrongs()) return;
        if (t.*.maybe != 0 and w.chance(15)) return w.put("nil");
        switch (t.*.kind) {
            c.SCRIPT_KIND_INTEGER => w.print("{d}", .{w.rng.below(4)}),
            c.SCRIPT_KIND_FLOAT => w.put(w.pick(&.{ "0.5", "1", "0.25", "2" })),
            c.SCRIPT_KIND_FLAG => w.put(w.pick(&.{ "true", "false" })),
            c.SCRIPT_KIND_TEXT, c.SCRIPT_KIND_WIDGET => w.word(call),
            c.SCRIPT_KIND_ID, c.SCRIPT_KIND_SCHEMA => {
                const fit = whole.fitting(call);
                const name = if (w.chance(90)) w.pick(fit) else w.pick(&whole.ids);
                w.print("'{s}'", .{if (name.len == 0) fit[0] else name});
            },
            c.SCRIPT_KIND_HANDLE => w.print("k[{d}]", .{t.*.tag}),
            c.SCRIPT_KIND_NAME => w.print("'{s}'", .{t.*.names.*.items[w.rng.below(t.*.names.*.count)].text}),
            c.SCRIPT_KIND_NAME_BITS, c.SCRIPT_KIND_NAME_SET => w.print("{{ {s} = true }}", .{t.*.names.*.items[w.rng.below(t.*.names.*.count)].text}),
            c.SCRIPT_KIND_MATRIX => w.put("{ translation = { x = 1, y = 0, z = 0 } }"),
            c.SCRIPT_KIND_FLAT => w.put("{ 0, 0, 0 }"),
            c.SCRIPT_KIND_ITEMS => {
                w.put("{ ");
                w.value(t.*.of, call);
                w.put(" }");
            },
            c.SCRIPT_KIND_STRUCT => w.record(t.*.fields, call),
            else => w.put("nil"),
        }
    }

    fn word(w: *Writer, call: []const u8) void {
        const text = if (w.chance(85)) w.pick(whole.fittingWords(call)) else w.pick(&whole.words);
        w.put("'");
        for (text) |byte| if (byte == '\n') w.put("\\n") else w.out.append(gpa, byte) catch @panic("no memory");
        w.put("'");
    }

    fn plain(name: [*c]const u8) []const u8 {
        const full = std.mem.span(name);
        return if (std.mem.startsWith(u8, full, "struct_")) full["struct_".len..] else full;
    }

    fn record(w: *Writer, s: [*c]const c.ScriptStruct, call: []const u8) void {
        if (whole_values.get(plain(s.*.name))) |text| if (!w.chance(w.wrong)) return w.put(text);
        if (s.*.either != 0) return w.value(&s.*.fields[w.rng.below(s.*.field_count)].type, call);
        w.put("{ ");
        for (s.*.fields[0..s.*.field_count]) |*field| {
            const optional = s.*.sized != 0 or s.*.initial != null;
            if (if (optional) w.chance(40) else w.chance(w.wrong / 4)) continue;
            w.print("{s} = ", .{field.name});
            if (field.count == 0) w.value(&field.type, call) else {
                w.put("{ ");
                for (0..field.count) |i| {
                    if (field.keys != null) w.print("{s} = ", .{field.keys.*.items[i].text});
                    w.value(&field.type, call);
                    w.put(", ");
                }
                w.put("}");
            }
            w.put(", ");
        }
        if (w.chance(w.wrong)) w.put("nonsense = 1 ");
        w.put("}");
    }

    /// How there comes to be one of each kind, in `setup` unless it says when, and what it needs first.
    const Recipe = struct { tag: u8, needs: []const u8 = &.{}, when: enum { setup, crowd, here, frame } = .setup, text: []const u8 };
    const recipes = [_]Recipe{
        .{ .tag = c.TAG_ENTITY, .text = "assert(foundry.world_create_entity()) assert(foundry.world_transform_set(it, " ++ whole_values.get("FoundryTransform").? ++ ")) assert(foundry.animator_add(it, 'demo:set', 'demo:machine'))" },
        .{ .tag = c.TAG_INSTANCE, .text = "assert(foundry.render3d_instance_create_ex('demo:hero', {}))" },
        .{ .tag = c.TAG_LIGHT, .text = "assert(foundry.render3d_light_create_ex({ kind = 'point', color = { x = 1, y = 1, z = 1 }, intensity = 1, range = 2 }))" },
        .{ .tag = c.TAG_RUNTIME_MESH, .text = "assert(foundry.runtime_mesh_create(" ++ whole_values.get("FoundryRuntimeMeshDesc").? ++ "))" },
        .{ .tag = c.TAG_RUNTIME_MATERIAL, .text = "assert(foundry.runtime_material_create({}))" },
        .{ .tag = c.TAG_RUNTIME_TEXTURE, .text = "assert(foundry.runtime_texture_create(" ++ whole_values.get("FoundryRuntimeTextureDesc").? ++ "))" },
        .{ .tag = c.TAG_EMITTER, .text = "assert(foundry.particles_create('demo:fx.sparks', {}, 7))" },
        .{ .tag = c.TAG_BODY_2D, .text = "assert(foundry.physics_create_body({ shape = { kind = 'box', x = 0.5, y = 0.5 }, position = { x = 0, y = 0 }, kind = 'movable' }))" },
        .{ .tag = c.TAG_BODY, .text = "assert(foundry.physics3d_body_create_ex(" ++ whole_values.get("FoundryBody3DDescEx").? ++ "))" },
        .{ .tag = c.TAG_CHARACTER, .text = "assert(foundry.physics3d_character_create_ex(" ++ whole_values.get("FoundryCharacterConfigEx").? ++ ", { x = 0, y = 0, z = 0 }, 1))" },
        .{ .tag = c.TAG_NAV_MESH, .text = "assert(foundry.nav_mesh_build('demo:nav.yard', {}, 1))" },
        .{ .tag = c.TAG_NAV_CROWD, .needs = &.{c.TAG_NAV_MESH}, .when = .crowd, .text = "assert(foundry.nav_crowd_create(k[" ++ digits(c.TAG_NAV_MESH) ++ "], { max_agents = 4 }))" },
        .{ .tag = c.TAG_NAV_AGENT, .needs = &.{c.TAG_NAV_CROWD}, .when = .crowd, .text = "assert(foundry.nav_crowd_add(k[" ++ digits(c.TAG_NAV_CROWD) ++ "], nil, { x = 6, y = 0, z = 3 }))" },
        .{ .tag = c.TAG_VOICE, .when = .here, .text = "assert(foundry.audio_play_ex({ sound = 'demo:sound.hum', bus = 'demo:bus.master' }))" },
        .{ .tag = c.TAG_ASSET, .text = "assert(foundry.asset_acquire('demo:textures.crate'))" },
        .{ .tag = c.TAG_TEXTURE, .needs = &.{c.TAG_ASSET}, .text = "assert(foundry.render_texture_of_asset(k[" ++ digits(c.TAG_ASSET) ++ "]))" },
        .{ .tag = c.TAG_ASSET_REQUEST, .text = "assert(foundry.asset_acquire_start('demo:sound.hum', 1))" },
        .{ .tag = c.TAG_SCREEN, .when = .frame, .text = "assert(foundry.ui_screen_open('demo:layouts.panel'))" },
        .{ .tag = c.TAG_RECORD, .when = .here, .text = "assert(foundry.content_find('demo:fx.sparks'))" },
        .{ .tag = c.TAG_PACKAGE, .when = .here, .text = "assert(foundry.package_next())" },
        .{ .tag = c.TAG_COMPONENT_TYPE, .when = .here, .text = "assert(foundry.world_find_component_type('foundry:transform'))" },
    };

    fn digits(comptime tag: u8) []const u8 {
        return std.fmt.comptimePrint("{d}", .{tag});
    }

    fn need(w: *Writer, tag: u8) void {
        if (w.made[tag]) return;
        for (&recipes) |*recipe| if (recipe.tag == tag) {
            for (recipe.needs) |first| w.need(first);
            w.made[tag] = true;
            if (recipe.when == .crowd) w.late = true;
        };
    }

    /// Every kind of handle in what a call is given, a struct's fields and all.
    fn needs(w: *Writer, t: [*c]const c.ScriptType) void {
        switch (t.*.kind) {
            c.SCRIPT_KIND_HANDLE => w.need(t.*.tag),
            c.SCRIPT_KIND_ITEMS => w.needs(t.*.of),
            c.SCRIPT_KIND_STRUCT => for (t.*.fields.*.fields[0..t.*.fields.*.field_count]) |*field| w.needs(&field.type),
            else => {},
        }
    }

    fn needsOf(w: *Writer, call: *const c.ScriptCall) void {
        for (call.params[0..call.param_count]) |*param| switch (param.role) {
            c.SCRIPT_ROLE_IN, c.SCRIPT_ROLE_ITEMS => w.needs(&param.type),
            else => {},
        };
    }

    fn make(w: *Writer, when: @FieldType(Recipe, "when")) void {
        for (&recipes) |*recipe| {
            if (recipe.when != when or !w.made[recipe.tag]) continue;
            // `it` is the first of what a recipe with more than one call made.
            if (std.mem.indexOf(u8, recipe.text, "(it,")) |_| {
                const end = std.mem.indexOf(u8, recipe.text, "()) ").? + 3;
                w.print("if not k[{0d}] then local it = {1s} {2s} k[{0d}] = it end\n", .{ recipe.tag, recipe.text[0..end], recipe.text[end..] });
            } else w.print("if not k[{0d}] then k[{0d}] = {1s} end\n", .{ recipe.tag, recipe.text });
        }
    }

    fn one(w: *Writer, call: *const c.ScriptCall) void {
        const name = std.mem.span(call.name)["foundry.".len..];
        var tag: u8 = 0;
        for (call.params[0..call.param_count]) |*param| {
            if (param.role == c.SCRIPT_ROLE_OUT and param.type.kind == c.SCRIPT_KIND_HANDLE and tag == 0) tag = param.type.tag;
        }
        w.print("keep({d}, foundry.{s}(", .{ tag, name });
        var given: usize = 0;
        // Some want arguments that go together.
        if (rights.get(name)) |text| if (!w.chance(w.wrong * 2)) {
            w.put(text);
            return w.put("))\n");
        };
        for (call.params[0..call.param_count]) |*param| {
            const array = param.role == c.SCRIPT_ROLE_ITEMS or param.role == c.SCRIPT_ROLE_FLAT;
            if (!array and param.role != c.SCRIPT_ROLE_IN and param.role != c.SCRIPT_ROLE_CHANGED) continue;
            if (w.chance(w.wrong / 8)) continue;
            if (given != 0) w.put(", ");
            given += 1;
            if (!array) w.value(&param.type, name) else if (!w.wrongs()) {
                w.put("{ ");
                for (0..if (param.role == c.SCRIPT_ROLE_FLAT) 3 else 1) |i| {
                    if (i != 0) w.put(", ");
                    w.value(&param.type, name);
                }
                w.put(" }");
            }
        }
        if (w.chance(w.wrong / 8)) w.put(if (given == 0) "k" else ", k");
        w.put("))\n");
    }

    const before =
        \\local loop, many, k, gone = {}, {}, {}, nil
        \\loop[1], loop.x = loop, loop
        \\for i = 1, 300 do many[i] = i end
        \\local long = string.pack("c17000", "")
        \\local function keep(tag, value) if value ~= nil and tag ~= 0 and k ~= gone then k[tag] = value end end
        \\
    ;

    /// A whole script that makes `call` in `phase`, and as many others about it. The last thing it does
    /// is to say that it got there.
    fn program(w: *Writer, call: *const c.ScriptCall, phase: u32, others: usize) void {
        w.out.clearRetainingCapacity();
        w.made = @splat(false);
        w.late = false;
        var about: [4]?*const c.ScriptCall = @splat(null);
        for (about[0..others]) |*slot| {
            const other = &calls[w.rng.below(@intCast(calls.len))];
            if (other.when >> @intCast(phase) & 1 != 0) slot.* = other;
        }
        // When is asked before what, so a call at the wrong time needs nothing.
        const allowed = call.when >> @intCast(phase) & 1 != 0;
        if (allowed) w.needsOf(call);
        if (allowed) for (about) |other| if (other) |o| w.needsOf(o);
        w.put(before);
        w.put("return { state_version = 1, init = function() return { n = 0 } end,\nsetup = function(state, own) k = own\n");
        w.make(.setup);
        if (phase == c.FOUNDRY_SCRIPT_PHASE_SETUP) w.body(call, &about);
        w.put("end,\nupdate = function(state, step, own) k = own own.n = (own.n or 0) + 1\n");
        // A mesh asked for in `setup` is there two ticks later.
        if (w.late) w.put("if own.n < 4 then return end\n");
        w.make(.crowd);
        if (phase == c.FOUNDRY_SCRIPT_PHASE_UPDATE) w.body(call, &about);
        w.put("end,\nframe = function(state, step, own) k = {} for i = 1, 40 do k[i] = own[i] end\n");
        if (phase == c.FOUNDRY_SCRIPT_PHASE_FRAME) {
            if (w.late) w.print("if not k[{d}] or not k[{d}] and {} then return end\n", .{ c.TAG_NAV_CROWD, c.TAG_NAV_AGENT, w.made[c.TAG_NAV_AGENT] });
            w.make(.frame);
            w.body(call, &about);
        }
        w.put("end }\n");
    }

    fn body(w: *Writer, call: *const c.ScriptCall, about: []const ?*const c.ScriptCall) void {
        w.make(.here);
        const name = std.mem.span(call.name)["foundry.".len..];
        for (openers) |opener| if (std.mem.eql(u8, name, opener[0])) w.print("{s}\n", .{opener[1]});
        w.one(call);
        for (about) |other| if (other) |o| w.one(o);
        w.put("error('got there')\n");
    }

    /// What has to be open for a call to have anything to do.
    const openers = [_]struct { []const u8, []const u8 }{
        .{ "ui_end_panel", "foundry.ui_begin_panel('p', { x = 0, y = 0, w = 90, h = 90 })" },
        .{ "ui_end_disabled", "foundry.ui_begin_disabled()" },
        .{ "ui_pop_id", "foundry.ui_push_id('a')" },
    };
    const light = "{ kind = 'point', color = { x = 1, y = 1, z = 1 }, intensity = 1, range = 2 }";
    const rights = rights: {
        @setEvalBranchQuota(20_000);
        break :rights std.StaticStringMap([]const u8).initComptime(right_values);
    };
    const right_values = .{
        .{ "runtime_material_set", "k[" ++ digits(c.TAG_RUNTIME_MATERIAL) ++ "], { base_color = { 0, 1, 0, 1 } }" },
        .{ "render3d_light_create_ex", light },
        .{ "render3d_light_set_ex", "k[" ++ digits(c.TAG_LIGHT) ++ "], " ++ light },
        .{ "physics_create_body", "{ shape = { kind = 'box', x = 0.5, y = 0.5 }, position = { x = 0, y = 0 }, kind = 'movable' }" },
        .{ "physics_query_aabb", "{ x = -9, y = -9 }, { x = 9, y = 9 }, 1" },
        .{ "audio_play_ex", "{ sound = 'demo:sound.hum', bus = 'demo:bus.master' }" },
        .{ "audio_sound_info", "'demo:sound.hum'" },
        .{ "audio_output_choose", "nil" },
        .{ "render_draw_sprite", "{ texture = k[" ++ digits(c.TAG_TEXTURE) ++ "], position = { x = 10, y = 10 }, size = { x = 16, y = 16 }, blend = 'additive' }" },
        .{ "ui_dropdown", "'drop', { 'A', 'B' }, 1" },
        .{ "ui_radio_group", "'radio', { 'A', 'B' }, 'horizontal', 1" },
        .{ "nav_crowd_add", "k[" ++ digits(c.TAG_NAV_CROWD) ++ "], { speed = 3 }, { x = 6, y = 0, z = 3 }" },
        .{ "animator_seek", "k[" ++ digits(c.TAG_ENTITY) ++ "], 0.25" },
        .{ "ui_slider", "'B', 0.5, 0, 1" },
        .{ "ui_slider_int", "'AB', -3, -5, 5" },
        .{ "runtime_material_create", "{ base_color = { 0, 1, 0, 1 } }" },
        .{ "render3d_instance_set_material_ex", "k[" ++ digits(c.TAG_INSTANCE) ++ "], 0, 'demo:materials.crate'" },
        .{ "physics3d_character_move_ex", "k[" ++ digits(c.TAG_CHARACTER) ++ "], { x = 0.1, y = -0.1, z = 0 }" },
        .{ "nav_crowd_set_area_cost", "k[" ++ digits(c.TAG_NAV_CROWD) ++ "], k[" ++ digits(c.TAG_NAV_AGENT) ++ "], 'demo:a.mud', 2" },
        .{ "ui_tabs", "'tabs', { 'A', 'B' }, 1" },
        .{ "record_get_f64", "k[" ++ digits(c.TAG_RECORD) ++ "], foundry.record_field_index(k[" ++ digits(c.TAG_RECORD) ++ "], 'rate')" },
        .{ "world_query_next", "foundry.world_query_begin({ foundry.world_find_component_type('foundry:transform') })" },
        .{ "world_spawn_scene", "'demo:scene'" },
        .{ "world_transform_set", "k[" ++ digits(c.TAG_ENTITY) ++ "], { translation = { x = 0, y = 0, z = 0 }, rotation = { x = 0, y = 0, z = 0, w = 1 }, scale = { x = 1, y = 1, z = 1 } }" },
        .{ "runtime_mesh_update", "k[" ++ digits(c.TAG_RUNTIME_MESH) ++ "], { positions = { 0,0,0, 1,0,0, 0,1,0, 0,0,1 }, indices = string.pack('I4I4I4', 0, 1, 2) }" },
        .{ "runtime_texture_write", "k[" ++ digits(c.TAG_RUNTIME_TEXTURE) ++ "], 0, 0, 1, 2, 'abcdefgh'" },
        .{ "physics3d_body_set_scale", "k[" ++ digits(c.TAG_BODY) ++ "], { x = 1, y = 1, z = 1 }" },
        .{ "physics3d_raycast_ex", "{ x = 0, y = 5, z = 0 }, { x = 0, y = -1, z = 0 }, 9" },
        .{ "render_draw_face_text", "{ font = 'demo:fonts.body', pixel_size = 16 }, 'AB', { position = { x = 4, y = 4 } }" },
        .{ "render_measure_face_text", "{ font = 'demo:fonts.body', pixel_size = 16 }, 'AB'" },
        .{ "ui_image", "{ x = 0, y = 0, w = 8, h = 8 }, { x = 8, y = 8 }, { r = 1, g = 1, b = 1, a = 1 }" },
        .{ "render_draw_text", "{ texture = k[" ++ digits(c.TAG_TEXTURE) ++ "], uv = { x = 0, y = 0, w = 1, h = 1 }, width = 128, height = 48, cell_width = 8, cell_height = 8, columns = 16, first_codepoint = 32, glyph_count = 96, substitute = 63 }, 'AB', { position = { x = 4, y = 4 } }" },
        .{ "ui_text_field", "'words', 'A', 32" },
        .{ "ui_text_area", "'words', 'A', 32, 2" },
        .{ "ui_stepper", "'step', { 'A', 'B' }, 0" },
        .{ "ui_reorder_button", "'AA', 0, 2, 'up'" },
        .{ "input_binding_set", "'demo:action.use', { { source = 'key.k' } }" },
        .{ "audio_output_name", "0" },
    };
};

/// What this host has nothing for, and which test has.
fn elsewhere(name: []const u8) bool {
    // Every call on a session or a peer, in `script_net.zig`: this host is on no network.
    return std.mem.startsWith(u8, name, "net_");
}

const phases = [_]u32{ c.FOUNDRY_SCRIPT_PHASE_SETUP, c.FOUNDRY_SCRIPT_PHASE_UPDATE, c.FOUNDRY_SCRIPT_PHASE_FRAME };

test "script_hostile: every call, in every phase, with right values and wrong ones" {
    var flat: physics2d.World = .{};
    defer flat.deinit(gpa);
    var p: Pair = undefined;
    try p.init(idle, &.{});
    defer p.deinit();
    p.s.w.host.collision = &flat;
    p.s.w.host.collision_allocator = gpa;
    var w: Writer = .{ .rng = .init(49, 12) };
    defer w.deinit();
    errdefer std.debug.print("{s}\n{s}\n", .{ w.out.items, Pair.message(p.s.slot) });
    var done: usize = 0;
    var programs: usize = 0;
    var through: usize = 0;
    for (calls) |*call| {
        var completed = false;
        var why: [256]u8 = undefined;
        var why_len: usize = 0;
        for (phases) |phase| {
            const allowed = call.when >> @intCast(phase) & 1 != 0;
            for (0..if (allowed) 3 else 1) |round| {
                w.wrong = if (round == 0) 0 else 20;
                w.program(call, phase, if (round == 0) 0 else 4);
                try p.s.edit(w.out.items);
                programs += 1;
                const slot = p.s.slot;
                for (0..12) |_| {
                    if (slot.status == .faulted) break;
                    try p.frame();
                }
                // The host goes on without it for a frame, as it would until its author's next edit.
                try p.frame();
                // Every one of them stops, by its fault or by the last line it has.
                try testing.expectEqual(script.Status.faulted, slot.status);
                const text = Pair.message(slot);
                try testing.expect(text.len != 0 and std.mem.indexOf(u8, text, "internal") == null);
                if (std.mem.indexOf(u8, text, "got there") != null) {
                    try testing.expect(allowed);
                    if (round == 0) completed = true else through += 1;
                } else if (allowed and round == 0) {
                    why_len = @min(why.len, text.len);
                    @memcpy(why[0..why_len], text[0..why_len]);
                } else if (!allowed) try testing.expect(std.mem.indexOf(u8, text, "may be called only in") != null);
            }
        }
        if (elsewhere(std.mem.span(call.name)["foundry.".len..])) continue;
        testing.expect(completed) catch |err| {
            std.debug.print("{s} never got there: {s}\n", .{ call.name, why[0..why_len] });
            return err;
        };
        done += 1;
    }
    // What was asked for was sometimes right with four others wrong about it, or this proves little.
    try testing.expect(done > 200 and through > 50);
    errdefer for (p.s.slot.made.things[0..p.s.slot.made.count]) |thing| std.debug.print("left: kind {d}, {x}\n", .{ thing.kind, thing.bits });
    try p.expectGone();
    try p.expectUntouched();
}

// -- The calls that are not in the table ---------------------------------------------------------

const by_hand = [_][]const u8{
    "id_from_string",      "id_to_string",         "schema_id",            "rng",                    "log_write",
    "content_generation",  "content_find",         "content_next",         "content_next_of_schema", "record_id",
    "record_name",         "record_schema",        "record_package",       "record_field_count",     "record_field_index",
    "record_field_name",   "record_field_type",    "record_field_present", "record_get_bool",        "record_get_i64",
    "record_get_u64",      "record_get_f32",       "record_get_string",    "record_get_id",          "record_nested",
    "record_list_len",     "record_list_get_i64",  "record_list_get_f32",  "record_list_get_string", "record_list_get_id",
    "record_list_nested",  "world_contains",       "world_entity_count",   "world_next_entity",      "world_find_component_type",
    "world_has_component", "world_read_component", "world_spawn",          "world_destroy_entity",   "component_get",
    "component_set",       "world_create_entity",  "send",                 "import",                 "job_start",
    "job_poll",            "job_release",
};

test "script_hostile: the calls written by hand, given anything" {
    var p: Pair = undefined;
    try p.init(idle, &.{});
    defer p.deinit();
    var w: Writer = .{ .rng = .init(49, 13) };
    defer w.deinit();
    errdefer std.debug.print("{s}\n{s}\n", .{ w.out.items, Pair.message(p.s.slot) });
    // Every call there is is in the table or in the list.
    w.print("local n = 0 for _ in pairs(foundry) do n = n + 1 end\nreturn {{ state_version = 1, init = function() return {{}} end, update = function() error('there are ' .. n) end }}", .{});
    try p.s.edit(w.out.items);
    for (0..2) |_| try p.frame();
    var buf: [32]u8 = undefined;
    const said = try std.fmt.bufPrint(&buf, "there are {d}.", .{calls.len + by_hand.len});
    try testing.expect(std.mem.indexOf(u8, Pair.message(p.s.slot), said) != null);

    // Of the right kind somewhere, and in the wrong place mostly.
    const near = [_][]const u8{
        "k[1]", "k[3]", "k[5]", "k[6]", "k[9]", "'demo:fx.sparks'", "'foundry:transform'", "0", "1", "'rate'", "'x'", "k", "long",
    };
    for (by_hand) |name| for (0..9) |round| {
        w.out.clearRetainingCapacity();
        w.put(Writer.before);
        w.put(
            \\local function some()
            \\    k = { [1] = foundry.id_from_string("demo:hero"), [3] = foundry.content_find("demo:fx.sparks"), [6] = foundry.world_find_component_type("foundry:transform"), [9] = foundry.rng(1, 2) }
            \\end
            \\
        );
        const begins = [_][]const u8{
            "update = function() end, setup = function(state, own, step)",
            "update = function(state, step, own)",
            "update = function() end, frame = function(state, step, own)",
        };
        w.print("return {{ state_version = 1, init = function() return {{}} end, {s} some()\n", .{begins[round % 3]});
        for (0..3) |_| {
            w.print("foundry.{s}(", .{name});
            for (0..w.rng.below(5)) |i| {
                if (i != 0) w.put(", ");
                w.put(if (w.chance(60)) w.pick(&near) else w.pick(&Writer.junk));
            }
            w.put(")\n");
        }
        w.put("end }\n");
        try p.s.edit(w.out.items);
        for (0..3) |_| try p.frame();
        if (p.s.slot.status == .faulted) try testing.expect(std.mem.indexOf(u8, Pair.message(p.s.slot), "internal") == null);
    };
    try p.expectGone();
    try p.expectUntouched();
}

// -- One for each group, on purpose --------------------------------------------------------------

const Attack = struct {
    what: []const u8,
    setup: []const u8 = "",
    update: []const u8 = "",
    frame: []const u8 = "",
    /// What it is stopped with, or null when it is only told no and runs on.
    stopped: ?[]const u8 = null,
};

/// `theirs()` is the neighbour's entity, and `solid()` its body: anybody may find both.
const helpers =
    \\local function every(call, ...) local n = 0 while call(...) do n = n + 1 assert(n < 5000) end return n end
    \\local function theirs(own)
    \\    local cursor = foundry.world_query_begin({ foundry.world_find_component_type("foundry:transform") })
    \\    while true do
    \\        local entity, more = foundry.world_query_next(cursor)
    \\        assert(entity, "nobody's there")
    \\        if entity ~= own.mine then return entity end
    \\        cursor = more
    \\    end
    \\end
    \\local function solid() return foundry.physics3d_raycast_ex({ x = 4096, y = 9, z = 0 }, { x = 0, y = -1, z = 0 }, 20, { mask = 1 << 20 }).body end
    \\local function no(value, why) assert(value == nil and why == "refused", why) end
    \\
;
const attacks = [_]Attack{
    .{ .what = "destroys another's entity", .update = "foundry.world_destroy_entity(theirs(own))", .stopped = "not spawned by this script" },
    .{ .what = "moves another's entity", .update = "foundry.world_transform_set(theirs(own), {})", .stopped = "not spawned by this script" },
    .{ .what = "drives another's figure", .update = "foundry.animator_param_set(theirs(own), 'speed', 9)", .stopped = "not spawned by this script" },
    .{ .what = "makes entities without end", .setup = "every(foundry.world_create_entity)", .stopped = "too many spawns" },
    .{ .what = "makes entities a few at a time without end", .update = "for i = 1, 8 do foundry.world_create_entity() end" },
    .{ .what = "fills the scene", .update = "every(foundry.render3d_instance_create_ex, 'demo:hero', {}) every(foundry.render3d_light_create_ex, { kind = 'point', color = { x = 1, y = 1, z = 1 }, intensity = 1e6, range = 100 })" },
    .{ .what = "fills the memory of the graphics card", .setup = "local d = { width = 64, height = 64, pixels = string.pack('c16384', '') } every(foundry.runtime_texture_create, d) every(foundry.runtime_material_create, {})" },
    .{ .what = "fills the air", .setup = "every(foundry.particles_create, 'demo:fx.sparks', {}, 7)" },
    .{ .what = "takes another's body", .update = "local it = solid() no(foundry.physics3d_body_destroy(it)) no(foundry.physics3d_body_set_scale(it, { x = 1, y = 1, z = 1 })) no(foundry.physics3d_body_move(it, { position = { x = 0, y = 0, z = 0 } }))" },
    .{ .what = "fills the ground", .setup = "every(foundry.physics3d_body_create_ex, { kind = 'kinematic', layer = 1 << 19, mask = 0, shape = { kind = 'sphere', radius = 0.5 }, pose = { position = { x = 4096, y = 0, z = 0 } } })" },
    .{ .what = "builds the ground again and again", .setup = "every(foundry.nav_mesh_build, 'demo:nav.yard', {}, 1)", .update = "every(foundry.nav_mesh_build, 'demo:nav.yard', {}, 1)" },
    .{ .what = "plays everything, and takes the music and the mix", .update = "foundry.mod_hold_acquire('music') foundry.mod_hold_acquire('mix') every(foundry.audio_play_ex, { sound = 'demo:sound.hum' }) foundry.audio_bus_set_gain('demo:bus.world', 0, 0) foundry.music_play('demo:music.chase')" },
    .{ .what = "takes every hold there is", .setup = "for _, hold in ipairs({ 'camera', 'look', 'pointer', 'music', 'mix' }) do assert(foundry.mod_hold_acquire(hold)) end foundry.pointer_capture_set(true)" },
    .{ .what = "leaves its panels open", .frame = "foundry.ui_begin_panel('p', { x = 0, y = 0, w = 900, h = 900 }) foundry.ui_begin_disabled()", .stopped = "something open" },
    .{ .what = "closes what is not its own", .frame = "no(foundry.ui_end_panel()) no(foundry.ui_pop_id()) no(foundry.ui_end_disabled())" },
    .{ .what = "opens screens without end", .frame = "every(foundry.ui_screen_open, 'demo:layouts.panel')" },
    .{ .what = "draws without end", .frame = "while true do foundry.render_draw_face_text({ font = 'demo:fonts.body', pixel_size = 256 }, 'AB', { position = { x = 4, y = 4 } }) end", .stopped = "limit" },
    .{ .what = "turns the player's controls off and changes their language", .frame = "foundry.input_context_set('demo:context.play', false) foundry.input_context_set('demo:context.menu', true) foundry.input_rumble(0, 1, 1, 5000) foundry.locale_choose(step.index % 2 == 0 and 'ka' or 'en')" },
    .{ .what = "sends without end", .frame = "for i = 1, 5000 do foundry.send('m', string.pack('c1000', '')) end", .stopped = "limit" },
    .{ .what = "changes the world from its frame", .frame = "foundry.world_create_entity()", .stopped = "only an update" },
    .{ .what = "writes its state from its frame", .frame = "state.n = 1", .stopped = "read" },
    .{ .what = "changes the library", .update = "foundry.world_create_entity = nil", .stopped = "read" },
    .{ .what = "never returns from its setup", .setup = "while true do end", .stopped = "limit" },
    .{ .what = "never returns from its tick", .update = "while true do end", .stopped = "limit" },
    .{ .what = "never returns from its frame", .frame = "while true do end", .stopped = "limit" },
    .{ .what = "calls itself without end", .update = "local function again() return 1 + again() end again()", .stopped = "" },
    .{ .what = "wants all the memory", .update = "local all = {} while true do all[#all + 1] = string.pack('c16000', '') end", .stopped = "limit" },
    .{ .what = "wants it slowly, and keeps it", .update = "for i = 1, 400 do own[#own + 1] = string.pack('c16000', '') end", .stopped = "limit" },
    .{ .what = "asks for jobs that never end", .update = "every(foundry.job_start, 'demo:scripts.spin', '', 1)" },
    .{ .what = "asks for jobs that want all the memory", .update = "every(foundry.job_start, 'demo:scripts.greedy', '', 1)" },
    .{ .what = "runs another's job", .update = "foundry.job_start('quiet:scripts.sum', '1234', 1)", .stopped = "" },
    .{ .what = "keeps a loop in its state", .update = "own.n = (own.n or 0) + 1 state.loop = own.n < 3 and state or nil" },
};
const spin: Scripted.File = .{ .name = "demo:scripts.spin", .text = "return function() while true do end end" };
const greedy: Scripted.File = .{ .name = "demo:scripts.greedy", .text = "return function() local all = {} while true do all[#all + 1] = string.pack('c16000', '') end end" };

test "script_hostile: one for each group, doing on purpose what it should not" {
    var p: Pair = undefined;
    try p.init(idle, &.{ spin, greedy });
    defer p.deinit();
    // The neighbour has made what is its own.
    try p.frame();
    var text: [4096]u8 = undefined;
    var unlike: usize = 0;
    for (&attacks) |*attack| {
        errdefer std.debug.print("it {s}: {t}, {s}\n", .{ attack.what, p.s.slot.status, Pair.message(p.s.slot) });
        const source = try std.fmt.bufPrint(&text,
            \\{s}return {{ state_version = 1, init = function() return {{}} end,
            \\setup = function(state, own) own.mine = foundry.world_create_entity() {s} end,
            \\update = function(state, step, own) {s} end,
            \\frame = function(state, step, own) {s} end }}
        , .{ helpers, attack.setup, attack.update, attack.frame });
        try p.s.edit(source);
        for (0..5) |_| try p.frame();
        const status = p.s.slot.status;
        const said = Pair.message(p.s.slot);
        if (if (attack.stopped) |with| status != .faulted or std.mem.indexOf(u8, said, with) == null else status != .ready) {
            std.debug.print("it {s}, and is {t}: {s}\n", .{ attack.what, status, said });
            unlike += 1;
        }
        try p.expectGone();
    }
    try testing.expectEqual(@as(usize, 0), unlike);
    try p.expectUntouched();
}
