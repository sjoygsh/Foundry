//! v10's writes to input, a pad's motors and the audio outputs (`docs/design/public-api-v10.md` §11,
//! ADR-0088, ADR-0105, ADR-0108).
//!
//! **Each changes what the player has in their hands or ears,** so each is by grant, but for a mod's
//! own contexts. Bindings go to the player's file and stay there. The rest is put back when the mod
//! goes (`controls.zig`).
//!
//! A context or a rumble may come from a system, where a game's rules are. Bindings write a file, and
//! outputs are this machine's, so both are refused there (I9).

const std = @import("std");
const app = @import("app");
const input = @import("input");
const platform = @import("platform");
const data = @import("data");

const c = @import("controls_types.zig");
const calls_policy = @import("calls_policy.zig");
const input_types = @import("input_types.zig");
const types = @import("types.zig");

const Binding = input_types.Binding;
const Bool = types.Bool;
const ContentId = types.ContentId;
const Mod = types.Mod;
const Result = types.Result;
const Str = types.Str;

const max_bindings = input.schemas.max_bindings;

pub fn Of(comptime H: type) type {
    return struct {
        const Engine = @typeInfo(@typeInfo(@FieldType(H, "engine")).optional.child).pointer.child;
        const M = @typeInfo(@typeInfo(@FieldType(H, "mixer")).optional.child).pointer.child;
        const Sources = @typeInfo(@typeInfo(@FieldType(H, "input")).optional.child).pointer.child;

        // -- contexts ------------------------------------------------------------------

        pub fn inputContextSet(self: Mod, context: ContentId, on: Bool) callconv(.c) Result {
            const h = H.current() orelse return .unavailable;
            const src = h.input orelse return .unavailable;
            const engine = h.engine orelse return .unavailable;
            const status = calls_policy.asker(h, self);
            if (status != .ok) return status;
            if (context.isNone()) return .invalid_argument;
            if (src.map.findContext(context) == null) return .not_found;
            if (!owns(h, engine, self, context) and !h.policyOf(self).grants.contains(.input_contexts)) return .refused;
            h.controls.setContext(&engine.actions, self, context, types.boolIn(on)) catch return .limit;
            return .ok;
        }

        /// Whether `self`'s package is the first to define it. Overriding the game's context makes it
        /// no less the game's.
        fn owns(h: *const H, engine: *const Engine, self: Mod, id: ContentId) bool {
            const mine = h.modId(self) orelse return false;
            var first: [1]data.store.PackageHandle = undefined;
            const found = engine.store.definitions(id, &first);
            return found.len != 0 and engine.store.package(found[0]).?.id.eql(mine);
        }

        // -- bindings ------------------------------------------------------------------

        const Rebinding = union(enum) {
            ok: struct { engine: *Engine, src: *const Sources, action: *const input.Action },
            refused: Result,
        };

        fn rebinding(self: Mod, action: ContentId, count: u32, out: ?*c.BindingChange) Rebinding {
            const h = H.current() orelse return .{ .refused = .unavailable };
            const src = h.input orelse return .{ .refused = .unavailable };
            const engine = h.engine orelse return .{ .refused = .unavailable };
            const status = calls_policy.asker(h, self);
            if (status != .ok) return .{ .refused = status };
            if (!h.policyOf(self).grants.contains(.bindings) or H.inSystem()) return .{ .refused = .refused };
            if (out) |dst| if (dst.size != @sizeOf(c.BindingChange)) return .{ .refused = .invalid_argument };
            if (action.isNone()) return .{ .refused = .invalid_argument };
            if (count > max_bindings) return .{ .refused = .limit };
            const known = src.map.action(action) orelse return .{ .refused = .not_found };
            if (!known.rebindable) return .{ .refused = .refused };
            return .{ .ok = .{ .engine = engine, .src = src, .action = known } };
        }

        pub fn inputBindingSet(self: Mod, action: ContentId, bindings: ?[*]const Binding, count: u32, out: ?*c.BindingChange) callconv(.c) Result {
            if (count != 0 and bindings == null) return .invalid_argument;
            const r = switch (rebinding(self, action, count, out)) {
                .ok => |r| r,
                .refused => |status| return status,
            };
            var wanted: [max_bindings]input.Binding = undefined;
            for (wanted[0..count], 0..) |*one, i| {
                one.* = bindingOf(bindings.?[i]) orelse return .invalid_argument;
                if (!r.action.kind.accepts(one.source.class())) return .invalid_argument;
            }
            // One it reads already is no new conflict, whoever let it be.
            var fresh: [max_bindings]input.Binding = undefined;
            var fresh_len: usize = 0;
            for (wanted[0..count]) |one| {
                const had = for (r.action.bindings()) |b| {
                    if (b.source.eql(one.source)) break true;
                } else false;
                if (had) continue;
                fresh[fresh_len] = one;
                fresh_len += 1;
            }
            var first: [1]ContentId = undefined;
            const clash = app.rebinding.clashes(r.src.map, action, fresh[0..fresh_len], &first);
            if (clash.len != 0) {
                if (out) |dst| dst.* = .{ .conflict = clash[0] };
                return .already_exists;
            }
            const had = r.src.overrides.get(action);
            if (had) |o| if (sameBindings(o.bindings(), wanted[0..count])) return answer(out, c.bindings_unchanged);
            return save(r.engine, r.src, action, wanted[0..count], out);
        }

        pub fn inputBindingClear(self: Mod, action: ContentId, out: ?*c.BindingChange) callconv(.c) Result {
            const r = switch (rebinding(self, action, 0, out)) {
                .ok => |r| r,
                .refused => |status| return status,
            };
            if (r.src.overrides.get(action) == null) return answer(out, c.bindings_unchanged);
            return save(r.engine, r.src, action, null, out);
        }

        fn save(engine: *Engine, src: *const Sources, action: ContentId, wanted: ?[]const input.Binding, out: ?*c.BindingChange) Result {
            var next: input.Overrides = .empty;
            defer next.deinit(engine.gpa);
            next.items.appendSlice(engine.gpa, src.overrides.slice()) catch return .out_of_memory;
            if (wanted) |bindings| {
                next.set(engine.gpa, action, bindings) catch |err| return switch (err) {
                    error.OutOfMemory => .out_of_memory,
                    error.TooManyOverrides, error.TooManyBindings => .limit,
                    error.InvalidScale, error.InvalidThreshold, error.InvalidDeadzone => .invalid_argument,
                };
            } else _ = next.remove(action);
            const saved = engine.saveBindings(&next) catch |err| return switch (err) {
                error.OutOfMemory => .out_of_memory,
                error.TooManyOverrides => .limit,
                error.UnknownAction => .not_found,
            };
            return answer(out, if (saved == .written) c.bindings_saved else c.bindings_this_run);
        }

        // -- rumble --------------------------------------------------------------------

        pub fn inputRumble(self: Mod, slot: u32, low: f32, high: f32, milliseconds: u32) callconv(.c) Result {
            const h = H.current() orelse return .unavailable;
            const src = h.input orelse return .unavailable;
            const engine = h.engine orelse return .unavailable;
            const status = calls_policy.asker(h, self);
            if (status != .ok) return status;
            if (!h.policyOf(self).grants.contains(.rumble)) return .refused;
            if (slot >= input_types.gamepad_slots or !platform.gamepad.rumbleValid(low, high, milliseconds)) return .invalid_argument;
            const pad = &src.frame.input.gamepads[slot];
            if (!pad.connected) return .not_found;
            engine.setGamepadRumble(pad.handle, low, high, milliseconds) catch |err| return switch (err) {
                // Unplugged since the frame began.
                error.InvalidGamepad => .not_found,
                error.InvalidRumble => .invalid_argument,
                error.Unsupported => .unsupported,
            };
            h.controls.rumbled(self, pad.handle, .{ .ns = engine.elapsed().ns +| @as(i64, milliseconds) * std.time.ns_per_ms });
            return .ok;
        }

        // -- audio outputs -------------------------------------------------------------

        const Listening = union(enum) { ok: struct { *H, *M }, refused: Result };

        fn listening(self: Mod) Listening {
            const h = H.current() orelse return .{ .refused = .unavailable };
            const mixer = h.mixer orelse return .{ .refused = .unavailable };
            const status = calls_policy.asker(h, self);
            if (status != .ok) return .{ .refused = status };
            if (!h.policyOf(self).grants.contains(.audio_outputs) or H.inSystem()) return .{ .refused = .refused };
            return .{ .ok = .{ h, mixer } };
        }

        pub fn audioOutputCount(self: Mod, count: ?*u32, chosen: ?*u32) callconv(.c) Result {
            const n = count orelse return .invalid_argument;
            const at = chosen orelse return .invalid_argument;
            const h, const mixer = switch (listening(self)) {
                .ok => |found| found,
                .refused => |status| return status,
            };
            const all = h.controls.list(mixer, self);
            n.* = @intCast(all.len);
            at.* = c.output_default;
            if (mixer.output()) |id| for (all, 0..) |*one, i| if (one.id == id) {
                at.* = @intCast(i);
            };
            return .ok;
        }

        pub fn audioOutputName(self: Mod, index: u32, out: ?*Str) callconv(.c) Result {
            const dst = out orelse return .invalid_argument;
            const h, _ = switch (listening(self)) {
                .ok => |found| found,
                .refused => |status| return status,
            };
            dst.* = .from((h.controls.listed(self, index) orelse return .invalid_argument).name());
            return .ok;
        }

        pub fn audioOutputChoose(self: Mod, index: u32) callconv(.c) Result {
            const h, const mixer = switch (listening(self)) {
                .ok => |found| found,
                .refused => |status| return status,
            };
            const wanted = if (index == c.output_default)
                null
            else
                (h.controls.listed(self, index) orelse return .invalid_argument).id;
            h.controls.choose(mixer, self, wanted) catch |err| return switch (err) {
                error.InvalidAudioOutput => .not_found,
                error.OutOfMemory => .out_of_memory,
                error.AudioFormatUnsupported => .unsupported,
                error.AudioUnavailable, error.InvalidAudioDevice => .unavailable,
            };
            return .ok;
        }
    };
}

fn answer(out: ?*c.BindingChange, saved: i32) Result {
    if (out) |dst| dst.* = .{ .saved = saved };
    return .ok;
}

fn bindingOf(b: Binding) ?input.Binding {
    if (!std.mem.allEqual(u8, &b.reserved, 0)) return null;
    const one: input.Binding = .{
        .source = input.Source.parse(b.source.utf8() orelse return null) orelse return null,
        .axis = switch (b.axis) {
            input_types.axis_x => .x,
            input_types.axis_y => .y,
            else => return null,
        },
        .scale = b.scale,
        .threshold = b.threshold,
        .deadzone = b.deadzone,
    };
    one.validate() catch return null;
    return one;
}

fn sameBindings(a: []const input.Binding, b: []const input.Binding) bool {
    if (a.len != b.len) return false;
    for (a, b) |x, y| if (!std.meta.eql(x, y)) return false;
    return true;
}
