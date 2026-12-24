//! Binding 3 against a **fake table**: what a row may say, what the reader refuses, and that every
//! entry of `FoundryApi_v10` is accounted for (`docs/design/lua-3d.md` §3).
//!
//! The rows this build publishes are proved against the real table in
//! `engine/tests/script_described.zig`. The rows here are the test's own, chosen for the shapes
//! they reach.

const std = @import("std");
const script = @import("root.zig");
const calls = @import("calls.zig");

const c = script.c;
const testing = std.testing;

const prepare: u32 = 1 << c.FOUNDRY_SCRIPT_PHASE_PREPARE;
const update: u32 = 1 << c.FOUNDRY_SCRIPT_PHASE_UPDATE;

/// Shapes no published row has yet: a struct in, nested and by value, sized and not; a handle in
/// and out; two answers.
const test_rows = [_]calls.Row{
    .{ .entry = "render3d_camera_set", .when = update, .params = &.{ .self, .{ .in = .auto } } },
    .{ .entry = "audio_listener_set", .when = update, .params = &.{ .self, .{ .in = .auto } } },
    .{ .entry = "world_transform_set", .when = update, .params = &.{ .{ .in = .auto }, .{ .in = .auto } } },
    .{ .entry = "world_transform_get", .params = &.{ .{ .in = .auto }, .{ .out = .auto } } },
    .{ .entry = "world_destroy_entity", .when = update, .params = &.{.{ .in = .auto }} },
    .{ .entry = "content_generation", .params = &.{.{ .out = .auto }} },
    .{ .entry = "record_field_count", .params = &.{ .{ .in = .auto }, .{ .out = .auto } } },
    .{ .entry = "content_find", .params = &.{ .{ .in = .auto }, .{ .out = .auto } } },
    .{ .entry = "audio_output_count", .when = update, .params = &.{ .self, .{ .out = .auto }, .{ .out = .auto } } },
    .{ .entry = "ui_separator", .params = &.{} },
    .{ .entry = "runtime_mesh_create", .when = update, .params = &.{ .self, .{ .in = .auto }, .{ .out = .auto } } },
    .{ .entry = "runtime_texture_create", .when = update, .params = &.{ .self, .{ .in = .auto }, .{ .out = .auto } } },
    .{ .entry = "runtime_material_create", .when = update, .params = &.{ .self, .{ .in = .auto }, .{ .out = .auto } } },
    .{ .entry = "runtime_texture_write", .when = update, .params = &.{ .{ .in = .auto }, .{ .in = .auto }, .{ .in = .auto }, .{ .in = .auto }, .{ .in = .auto }, .flat, .count } },
    .{ .entry = "render3d_instances_set_worlds", .when = update, .params = &.{ .self, .{ .items = .{ .limit = 4 } }, .{ .items = .{ .limit = 4 } }, .count } },
    .{ .entry = "host_info", .params = &.{.{ .out = .auto }} },
    .{ .entry = "input_keyboard", .params = &.{.{ .out = .auto }} },
    .{ .entry = "input_gamepad", .params = &.{ .{ .in = .auto }, .{ .out = .auto } } },
    .{ .entry = "mod_hold_acquire", .when = update, .params = &.{ .self, .{ .in = .{ .one_of = calls.grants } } } },
    .{ .entry = "input_key_label", .params = &.{ .{ .in = .{ .one_of = calls.keys } }, .{ .out = .auto } } },
    .{ .entry = "string_format", .params = &.{ .{ .in = .auto }, .{ .in = .auto }, .args, .count, .{ .words = c.FOUNDRY_SCRIPT_MAX_STRING }, .capacity, .length } },
    .{ .entry = "ui_text_field", .params = &.{ .{ .in = .auto }, .{ .edited = 4096 }, .capacity, .length, .{ .out = .flag } } },
    .{ .entry = "input_binding_set", .tells = 5, .params = &.{ .self, .{ .in = .auto }, .{ .items = .{ .limit = 8 } }, .count, .{ .out = .auto } } },
};
const test_table: []const c.ScriptCall = &struct {
    const built = calls.build(&test_rows);
}.built;

const own_identity: u64 = 0x5000_0001;

const Fake = struct {
    var v2: c.FoundryApi_v2 = undefined;
    var v9: c.FoundryApi_v9 = undefined;
    var v10: c.FoundryApi_v10 = undefined;
    var answer: c.FoundryResult = c.FOUNDRY_OK;
    var made: u32 = 0;
    var self_bits: u64 = 0;
    var camera: c.FoundryCamera3D = undefined;
    var listener: c.FoundryListener = undefined;
    var transform: c.FoundryTransform = undefined;
    var info_size: u32 = 0;
    var grant: u32 = 0;
    /// What the last mesh, texture or material held, copied while the call could read it.
    var numbers: [64]f32 = undefined;
    var indices: [16]u32 = undefined;
    var bytes: [64]u8 = undefined;
    var mesh: c.FoundryRuntimeMeshDesc = undefined;
    var texture: c.FoundryRuntimeTextureDesc = undefined;
    var material: c.FoundryRuntimeMaterialDesc = undefined;
    var submesh: c.FoundrySubmesh = undefined;
    var words: usize = 0;
    var asked: u32 = 0;
    var args: [16]c.FoundryStringArg = undefined;
    var arg_count: u32 = 0;
    var binding: c.FoundryBinding = undefined;
    /// Meshes whose vertices were not what the test gave.
    var spoiled: u32 = 0;

    fn reset() void {
        v2 = std.mem.zeroes(c.FoundryApi_v2);
        v2.version = 2;
        v2.size = @sizeOf(c.FoundryApi_v2);
        v2.world_next_entity = &nextEntity;
        v2.id_from_string = &idFromString;
        v9 = std.mem.zeroes(c.FoundryApi_v9);
        v9.version = 9;
        v9.size = @sizeOf(c.FoundryApi_v9);
        v10 = std.mem.zeroes(c.FoundryApi_v10);
        v10.version = 10;
        v10.size = @sizeOf(c.FoundryApi_v10);
        v10.render3d_camera_set = &cameraSet;
        v10.audio_listener_set = &listenerSet;
        v10.world_transform_set = &transformSet;
        v10.world_transform_get = &transformGet;
        v10.world_destroy_entity = &destroy;
        v10.content_generation = &generation;
        v10.record_field_count = &fieldCount;
        v10.content_find = &find;
        v10.audio_output_count = &outputs;
        v10.ui_separator = &separator;
        v10.host_info = &hostInfo;
        v10.runtime_mesh_create = &meshCreate;
        v10.runtime_texture_create = &textureCreate;
        v10.runtime_material_create = &materialCreate;
        v10.runtime_texture_write = &textureWrite;
        v10.input_keyboard = &keyboard;
        v10.input_gamepad = &gamepad;
        v10.mod_hold_acquire = &hold;
        v10.string_format = &stringFormat;
        v10.ui_text_field = &textField;
        v10.input_binding_set = &bindingSet;
        v10.net_grant_next = &Net.grantNext;
        v10.net_session_create = &Net.create;
        v10.net_session_close = &Net.close;
        v10.net_session_info = &Net.sessionInfo;
        v10.net_channel_register = &Net.register;
        v10.net_channel_next = &Net.channelNext;
        v10.net_session_listen = &Net.listen;
        v10.net_session_connect = &Net.connect;
        v10.net_peer_next = &Net.peerNext;
        v10.net_peer_info = &Net.peerInfo;
        v10.net_peer_disconnect = &Net.disconnect;
        v10.net_event_next = &Net.eventNext;
        v10.net_stats = &Net.stats;
        v10.net_baseline_send = &Net.send;
        v10.net_baseline_acknowledge = &Net.acknowledge;
        v10.net_state_publish = &Net.send;
        v10.net_command_send = &Net.command;
        v10.net_delivery_next = &Net.deliveryNext;
        v10.net_delivery_take = &Net.take;
        v10.net_batch_admit = &Net.admit;
        v10.net_batch_command = &Net.batchCommand;
        v10.net_batch_copy = &Net.copy;
        Net.reset();
        words = 0;
        asked = 0;
        args = undefined;
        arg_count = 0;
        answer = c.FOUNDRY_OK;
        made = 0;
        self_bits = 0;
        info_size = 0;
        grant = 0;
    }

    fn getApi(version: u32) callconv(.c) ?*const anyopaque {
        return switch (version) {
            2 => &v2,
            9 => &v9,
            10 => &v10,
            else => null,
        };
    }

    fn upTo9(version: u32) callconv(.c) ?*const anyopaque {
        return if (version == 10) null else getApi(version);
    }

    fn idFromString(text: c.FoundryStr, out: [*c]c.FoundryContentId) callconv(.c) c.FoundryResult {
        if (std.mem.indexOfScalar(u8, text.ptr[0..text.len], ':') == null) return c.FOUNDRY_ERR_INVALID_ARGUMENT;
        out.*.hash = 77;
        return c.FOUNDRY_OK;
    }

    fn nextEntity(_: [*c]c.FoundryCursor, out: [*c]c.FoundryEntity) callconv(.c) c.FoundryResult {
        out.*.bits = 5;
        return c.FOUNDRY_OK;
    }

    fn cameraSet(self: c.FoundryMod, value: [*c]const c.FoundryCamera3D) callconv(.c) c.FoundryResult {
        made += 1;
        self_bits = self.bits;
        camera = value.*;
        return answer;
    }

    fn listenerSet(_: c.FoundryMod, value: [*c]const c.FoundryListener) callconv(.c) c.FoundryResult {
        made += 1;
        listener = value.*;
        return answer;
    }

    fn transformSet(_: c.FoundryEntity, value: [*c]const c.FoundryTransform) callconv(.c) c.FoundryResult {
        made += 1;
        transform = value.*;
        return answer;
    }

    fn transformGet(_: c.FoundryEntity, out: [*c]c.FoundryTransform) callconv(.c) c.FoundryResult {
        out.* = transform;
        return answer;
    }

    fn destroy(_: c.FoundryEntity) callconv(.c) c.FoundryResult {
        made += 1;
        return answer;
    }

    fn generation(out: [*c]u64) callconv(.c) c.FoundryResult {
        out.* = std.math.maxInt(u64);
        return answer;
    }

    fn fieldCount(_: c.FoundryRecord, out: [*c]u32) callconv(.c) c.FoundryResult {
        out.* = 4;
        return answer;
    }

    fn find(id: c.FoundryContentId, out: [*c]c.FoundryRecord) callconv(.c) c.FoundryResult {
        out.*.bits = id.hash;
        return answer;
    }

    fn outputs(_: c.FoundryMod, count: [*c]u32, chosen: [*c]u32) callconv(.c) c.FoundryResult {
        count.* = 3;
        chosen.* = 1;
        return answer;
    }

    /// A message of `words` letters, whatever its key.
    fn stringFormat(_: c.FoundryContentId, _: c.FoundryStr, given: [*c]const c.FoundryStringArg, count: u32, buffer: [*c]u8, capacity: u64, length: [*c]u64) callconv(.c) c.FoundryResult {
        asked += 1;
        made += 1;
        arg_count = count;
        if (count != 0) @memcpy(args[0..count], given[0..count]);
        length.* = words;
        if (words > capacity) return c.FOUNDRY_ERR_LIMIT;
        @memset(buffer[0..words], 'w');
        return answer;
    }

    /// Someone types one letter.
    fn textField(_: c.FoundryUiId, buffer: [*c]u8, capacity: u64, length: [*c]u64, changed: [*c]c.FoundryBool) callconv(.c) c.FoundryResult {
        made += 1;
        if (length.* == capacity) return answer;
        buffer[length.*] = '!';
        length.* += 1;
        changed.* = 1;
        return answer;
    }

    fn bindingSet(_: c.FoundryMod, _: c.FoundryContentId, given: [*c]const c.FoundryBinding, count: u32, out: [*c]c.FoundryBindingChange) callconv(.c) c.FoundryResult {
        made += 1;
        binding = given[count - 1];
        out.*.conflict.hash = 78;
        return answer;
    }

    fn separator() callconv(.c) c.FoundryResult {
        made += 1;
        return answer;
    }

    fn meshCreate(_: c.FoundryMod, desc: [*c]const c.FoundryRuntimeMeshDesc, out: [*c]c.FoundryRuntimeMesh) callconv(.c) c.FoundryResult {
        made += 1;
        mesh = desc.*;
        if (mesh.positions) |from| for (from[0..@min(mesh.vertex_count, 10)], 0..) |v, i| {
            numbers[i * 3 ..][0..3].* = .{ v.x, v.y, v.z };
        };
        if (mesh.positions != null and mesh.uvs != null) {
            // Every one of them, since what takes the place of memory let go may take only some of it.
            for (mesh.positions[0..mesh.vertex_count]) |v| if (v.x != 0 or v.y != 1 or v.z != 2) {
                spoiled += 1;
                break;
            };
        }
        if (mesh.uvs) |from| for (from[0..@min(mesh.vertex_count, 10)], 0..) |uv, i| {
            numbers[32 + i * 2 ..][0..2].* = uv;
        };
        if (mesh.indices) |from| @memcpy(indices[0..@min(mesh.index_count, indices.len)], from[0..@min(mesh.index_count, indices.len)]);
        if (mesh.submeshes) |from| submesh = from[mesh.submesh_count - 1];
        out.*.bits = 31;
        return answer;
    }

    fn textureCreate(_: c.FoundryMod, desc: [*c]const c.FoundryRuntimeTextureDesc, out: [*c]c.FoundryRuntimeTexture) callconv(.c) c.FoundryResult {
        made += 1;
        texture = desc.*;
        if (texture.pixels) |from| @memcpy(bytes[0..texture.pixel_bytes], from[0..texture.pixel_bytes]);
        out.*.bits = 32;
        return answer;
    }

    fn materialCreate(_: c.FoundryMod, desc: [*c]const c.FoundryRuntimeMaterialDesc, out: [*c]c.FoundryRuntimeMaterial) callconv(.c) c.FoundryResult {
        made += 1;
        material = desc.*;
        out.*.bits = 33;
        return answer;
    }

    fn textureWrite(_: c.FoundryRuntimeTexture, x: u32, _: u32, _: u32, height: u32, pixels: ?*const anyopaque, size: u64) callconv(.c) c.FoundryResult {
        made += 1;
        indices[0..2].* = .{ x, height };
        const kept = @min(size, bytes.len);
        @memcpy(bytes[0..kept], @as([*]const u8, @ptrCast(pixels.?))[0..kept]);
        return answer;
    }

    fn hostInfo(out: [*c]c.FoundryHostInfo) callconv(.c) c.FoundryResult {
        info_size = out.*.size;
        out.*.application.hash = 77;
        out.*.foundry_minor = 48;
        out.*.os = c.FOUNDRY_OS_LINUX;
        out.*.renderer = 900;
        out.*.has_window = 1;
        return answer;
    }

    fn keyboard(out: [*c]c.FoundryKeyboardState) callconv(.c) c.FoundryResult {
        // One key in each half of the set, so a word's index is proved as well as a bit's.
        const low: usize = c.FOUNDRY_KEY_A;
        const high: usize = c.FOUNDRY_KEY_MENU;
        const state: *c.FoundryKeyboardState = out;
        state.held[low / 64] |= @as(u64, 1) << @intCast(low % 64);
        state.held[high / 64] |= @as(u64, 1) << @intCast(high % 64);
        out.*.modifiers = c.FOUNDRY_MODIFIER_CTRL | c.FOUNDRY_MODIFIER_NUM_LOCK;
        out.*.focused = 1;
        return answer;
    }

    fn gamepad(slot: u32, out: [*c]c.FoundryGamepadState) callconv(.c) c.FoundryResult {
        made += 1;
        out.*.connected = @intFromBool(slot == 1);
        out.*.kind = c.FOUNDRY_PAD_KIND_PLAYSTATION;
        out.*.buttons_held = 1 << c.FOUNDRY_PAD_SOUTH | 1 << c.FOUNDRY_PAD_TOUCHPAD_PRESS;
        const state: *c.FoundryGamepadState = out;
        state.axes[c.FOUNDRY_PAD_AXIS_RIGHT_Y] = 0.5;
        state.face = .{ c.FOUNDRY_PAD_LABEL_CROSS, c.FOUNDRY_PAD_LABEL_CIRCLE, c.FOUNDRY_PAD_LABEL_SQUARE, c.FOUNDRY_PAD_LABEL_TRIANGLE };
        return answer;
    }

    fn hold(self: c.FoundryMod, which: c.FoundryGrant) callconv(.c) c.FoundryResult {
        made += 1;
        self_bits = self.bits;
        grant = which;
        return answer;
    }
};

/// A network of numbers: session 1 is what a script makes and 9 is somebody else's, and a peer is its
/// session's number and two more digits. Peer 700 has gone.
const Net = struct {
    var event: c.FoundryNetEvent = undefined;
    var session: c.FoundryNetSessionInfo = undefined;
    var channel: c.FoundryNetChannelDesc = undefined;
    var reason: i32 = 0;
    var tick: u64 = 0;
    /// The last payload given, and how long the next one answered is.
    var given: [64 * 1024]u8 = undefined;
    var given_len: u32 = 0;
    var length: u64 = 0;
    var answers: u32 = 0;

    fn reset() void {
        event = std.mem.zeroes(c.FoundryNetEvent);
        session = std.mem.zeroes(c.FoundryNetSessionInfo);
        reason = 0;
        given_len = 0;
        length = 0;
        answers = 0;
    }

    fn done() c.FoundryResult {
        Fake.made += 1;
        return Fake.answer;
    }

    fn walk(cursor: [*c]c.FoundryCursor) c.FoundryResult {
        Fake.made += 1;
        if (cursor.*.bits == 2) return c.FOUNDRY_END;
        cursor.*.bits += 1;
        return Fake.answer;
    }

    fn grantNext(cursor: [*c]c.FoundryCursor, out: [*c]c.FoundryNetGrantInfo) callconv(.c) c.FoundryResult {
        out.*.id.hash = 77;
        out.*.role = c.FOUNDRY_NET_CLIENT;
        out.*.endpoint.address = [4]u8{ 127, 0, 0, 1 };
        out.*.endpoint.port = 65535;
        return walk(cursor);
    }

    fn create(_: c.FoundryContentId, out: [*c]c.FoundryNetSession) callconv(.c) c.FoundryResult {
        out.*.bits = 1;
        return done();
    }

    fn close(which: c.FoundryNetSession) callconv(.c) c.FoundryResult {
        given_len = @intCast(which.bits);
        return done();
    }

    fn sessionInfo(_: c.FoundryNetSession, out: [*c]c.FoundryNetSessionInfo) callconv(.c) c.FoundryResult {
        out.* = session;
        return done();
    }

    fn register(_: c.FoundryNetSession, desc: [*c]const c.FoundryNetChannelDesc) callconv(.c) c.FoundryResult {
        channel = desc.*;
        return done();
    }

    fn channelNext(_: c.FoundryNetSession, cursor: [*c]c.FoundryCursor, out: [*c]c.FoundryNetChannelDesc) callconv(.c) c.FoundryResult {
        out.* = channel;
        return walk(cursor);
    }

    fn listen(_: c.FoundryNetSession) callconv(.c) c.FoundryResult {
        return done();
    }

    fn connect(which: c.FoundryNetSession, out: [*c]c.FoundryNetPeer) callconv(.c) c.FoundryResult {
        out.*.bits = which.bits * 100;
        return done();
    }

    fn peerNext(which: c.FoundryNetSession, cursor: [*c]c.FoundryCursor, out: [*c]c.FoundryNetPeer) callconv(.c) c.FoundryResult {
        out.*.bits = which.bits * 100 + cursor.*.bits;
        return walk(cursor);
    }

    /// Not counted: the binding asks it whose a peer is before every other call.
    fn peerInfo(peer: c.FoundryNetPeer, out: [*c]c.FoundryNetPeerInfo) callconv(.c) c.FoundryResult {
        if (peer.bits / 100 == 7) return c.FOUNDRY_ERR_INVALID_HANDLE;
        out.*.session.bits = peer.bits / 100;
        out.*.state = c.FOUNDRY_NET_PEER_ACTIVE;
        out.*.participant = 3;
        out.*.epoch = 8;
        return c.FOUNDRY_OK;
    }

    fn disconnect(_: c.FoundryNetPeer, why: i32) callconv(.c) c.FoundryResult {
        reason = why;
        return done();
    }

    fn eventNext(out: [*c]c.FoundryNetEvent) callconv(.c) c.FoundryResult {
        out.* = event;
        return done();
    }

    fn stats(out: [*c]c.FoundryNetStats) callconv(.c) c.FoundryResult {
        out.*.reserved_events = 5;
        out.*.bytes_sent = 6;
        return done();
    }

    fn keep(bytes: ?*const anyopaque, size: u32) void {
        given_len = size;
        if (size != 0) @memcpy(given[0..size], @as([*]const u8, @ptrCast(bytes.?))[0..size]);
    }

    fn send(_: c.FoundryNetPeer, at: u64, bytes: ?*const anyopaque, size: u32) callconv(.c) c.FoundryResult {
        tick = at;
        keep(bytes, size);
        return done();
    }

    fn acknowledge(_: c.FoundryNetPeer, sequence: u64, at: u64) callconv(.c) c.FoundryResult {
        given_len = @intCast(sequence);
        tick = at;
        return done();
    }

    fn command(_: c.FoundryNetPeer, _: c.FoundryContentId, bytes: ?*const anyopaque, size: u32, number: [*c]u64) callconv(.c) c.FoundryResult {
        keep(bytes, size);
        number.* = 12;
        return done();
    }

    fn deliveryNext(_: c.FoundryNetPeer, out: [*c]c.FoundryNetDelivery) callconv(.c) c.FoundryResult {
        out.* = .{ .kind = c.FOUNDRY_NET_DELIVERY_STATE, .bytes = @intCast(length), .channel = .{ .hash = 77 }, .tick = 9, .sequence = 2 };
        return done();
    }

    fn fill(buffer: [*c]u8, capacity: u64, needed: [*c]u64) c.FoundryResult {
        answers += 1;
        needed.* = length;
        if (length > capacity) return c.FOUNDRY_ERR_LIMIT;
        @memset(buffer[0..@intCast(length)], 0xE7);
        return done();
    }

    fn take(peer: c.FoundryNetPeer, buffer: [*c]u8, capacity: u64, needed: [*c]u64, out: [*c]c.FoundryNetDelivery) callconv(.c) c.FoundryResult {
        const result = fill(buffer, capacity, needed);
        if (result == c.FOUNDRY_OK) _ = deliveryNext(peer, out);
        return result;
    }

    fn admit(_: c.FoundryNetSession, at: u64, count: [*c]u32) callconv(.c) c.FoundryResult {
        tick = at;
        count.* = 2;
        return done();
    }

    fn batchCommand(_: c.FoundryNetSession, index: u32, out: [*c]c.FoundryNetCommand) callconv(.c) c.FoundryResult {
        if (index == 2) return c.FOUNDRY_ERR_NOT_FOUND;
        out.* = .{ .peer = .{ .bits = 103 }, .participant = 3, .bytes = 4, .number = 6, .channel = .{ .hash = 77 } };
        return done();
    }

    fn copy(_: c.FoundryNetSession, _: u32, buffer: [*c]u8, capacity: u64, needed: [*c]u64) callconv(.c) c.FoundryResult {
        return fill(buffer, capacity, needed);
    }
};

const Bound = struct {
    runtime: script.Runtime = .{},
    ledger: script.Ledger = std.mem.zeroes(script.Ledger),
    made: script.Made = std.mem.zeroes(script.Made),

    fn init(self: *Bound, config: script.Config) !void {
        var full = config;
        full.calls = test_table;
        try self.published(full);
    }

    /// The calls this build publishes, over the fake table.
    fn published(self: *Bound, config: script.Config) !void {
        Fake.reset();
        var full = config;
        full.get_api = &Fake.getApi;
        full.self = own_identity;
        full.ledger = &self.ledger;
        full.made = &self.made;
        full.binding = 3;
        try self.runtime.init(testing.allocator, full);
    }

    fn deinit(self: *Bound) void {
        self.runtime.deinit();
    }

    fn ok(self: *Bound, source: []const u8) !void {
        const got = self.runtime.run(source, .update) catch |err| {
            std.debug.print("{s}\n", .{self.runtime.diagnostic()});
            return err;
        };
        try testing.expectEqual(@as(i64, 1), got);
    }

    fn framed(self: *Bound, source: []const u8) !void {
        const got = self.runtime.run(source, .frame) catch |err| {
            std.debug.print("{s}\n", .{self.runtime.diagnostic()});
            return err;
        };
        try testing.expectEqual(@as(i64, 1), got);
    }

    /// Refused in `category`, saying `text`, with no call made.
    fn refused(self: *Bound, source: []const u8, phase: script.Phase, category: script.Category, text: []const u8) !void {
        const before = Fake.made;
        try testing.expectError(error.RuntimeFailed, self.runtime.run(source, phase));
        testing.expect(std.mem.indexOf(u8, self.runtime.diagnostic(), text) != null) catch |err| {
            std.debug.print("wanted '{s}' in '{s}'\n", .{ text, self.runtime.diagnostic() });
            return err;
        };
        try testing.expectEqual(category, self.runtime.category());
        try testing.expectEqual(before, Fake.made);
    }
};

test "a mesh's arrays are tables of numbers or strings of their bytes, and their counts are filled in" {
    var bound: Bound = .{};
    try bound.init(.{});
    defer bound.deinit();
    try bound.ok(
        \\local mesh = foundry.runtime_mesh_create({ positions = { 0, 1, 2, 3, 4, 5, 6, 7, 8.5 }, uvs = { 0, 1, 0.25, 0.5, 1, 0 },
        \\    indices = { 0, 1, 2 }, submeshes = { { first_index = 0, index_count = 0 }, { first_index = 1, index_count = 2 } }, flags = { generate_tangents = true } })
        \\return mesh and 1
    );
    try testing.expectEqual(@as(u32, @sizeOf(c.FoundryRuntimeMeshDesc)), Fake.mesh.size);
    try testing.expectEqual([3]u32{ 3, 3, 2 }, .{ Fake.mesh.vertex_count, Fake.mesh.index_count, Fake.mesh.submesh_count });
    try testing.expectEqual(@as(u32, c.FOUNDRY_MESH_GENERATE_TANGENTS), Fake.mesh.flags);
    try testing.expectEqualSlices(f32, &.{ 0, 1, 2, 3, 4, 5, 6, 7, 8.5 }, Fake.numbers[0..9]);
    try testing.expectEqualSlices(f32, &.{ 0, 1, 0.25, 0.5, 1, 0 }, Fake.numbers[32..38]);
    try testing.expectEqualSlices(u32, &.{ 0, 1, 2 }, Fake.indices[0..3]);
    try testing.expectEqual([2]u32{ 1, 2 }, .{ Fake.submesh.first_index, Fake.submesh.index_count });
    try testing.expect(Fake.mesh.normals == null and Fake.mesh.colors == null and Fake.mesh.tangents == null);

    Fake.numbers = @splat(0);
    Fake.indices = @splat(0);
    try bound.ok(
        \\local nine = string.pack("fffffffff", 0, 1, 2, 3, 4, 5, 6, 7, 8.5)
        \\foundry.runtime_mesh_create({ positions = nine, indices = string.pack("I4I4I4I4I4I4", 2, 1, 0, 0, 1, 4294967295), flags = { generate_tangents = false } })
        \\return 1
    );
    try testing.expectEqualSlices(f32, &.{ 0, 1, 2, 3, 4, 5, 6, 7, 8.5 }, Fake.numbers[0..9]);
    try testing.expectEqualSlices(u32, &.{ 2, 1, 0, 0, 1, 4294967295 }, Fake.indices[0..6]);
    try testing.expectEqual([3]u32{ 3, 6, 0 }, .{ Fake.mesh.vertex_count, Fake.mesh.index_count, Fake.mesh.flags });

    try bound.ok(
        \\foundry.runtime_texture_create({ width = 1, height = 2, filter = "nearest", mipmaps = true, pixels = "\xff\0\1\2abcd" })
        \\return 1
    );
    try testing.expectEqualStrings("\xff\x00\x01\x02abcd", Fake.bytes[0..Fake.texture.pixel_bytes]);
    try testing.expectEqual([4]u32{ 1, 2, c.FOUNDRY_FILTER_NEAREST, 1 }, .{ Fake.texture.width, Fake.texture.height, Fake.texture.filter, Fake.texture.mipmaps });
    try bound.ok("local t = foundry.runtime_texture_create({ width = 1, height = 1, pixels = { 9, 8, 7, 255 } }) foundry.runtime_texture_write(t, 5, 0, 1, 2, 'abcdefgh') return 1");
    try testing.expectEqualStrings("abcdefgh", Fake.bytes[0..8]);
    try testing.expectEqual([2]u32{ 5, 2 }, Fake.indices[0..2].*);
}

test "an array read first is still there when the last has been read" {
    // The last is as long as the first, so it would take its place. Somewhere here is a VM with so little room that the last array is only had by collecting
    // everything nobody holds.
    var finished: u32 = 0;
    for (0..180) |more| {
        var bound: Bound = .{};
        bound.init(.{ .heap_limit = (32 + more) * 1024 }) catch continue;
        defer bound.deinit();
        Fake.spoiled = 0;
        if (bound.runtime.run(
            \\local many, first, uvs = {}, {}, {} for i = 1, 1650 do many[i], first[i] = 1, (i - 1) % 3 end
            \\for i = 1, 1100 do uvs[i] = (i - 1) % 2 end
            \\for i = 1, 5 do
            \\    foundry.runtime_mesh_create({ positions = first, uvs = uvs, indices = many })
            \\end
            \\return 1
        , .update)) |_| {
            finished += 1;
        } else |err| try testing.expectEqual(error.MemoryLimit, err);
        try testing.expectEqual(@as(u32, 0), Fake.spoiled);
    }
    // Some had room and some had not, so the ones between were tried.
    try testing.expect(finished > 10 and finished < 180);
}

test "a call that takes little leaves nothing to collect, and one after a large one is as clean" {
    var peaks: [2]usize = undefined;
    for (&peaks, [_][]const u8{
        "local t, b = foundry.runtime_texture_create({ width = 1, height = 1, pixels = { 9, 8, 7, 255 } }), { 1, 2, 3, 4, 5, 6, 7, 8 } for i = 1, 1 do foundry.runtime_texture_write(t, 5, 0, 1, 2, b) end return 1",
        "local t, b = foundry.runtime_texture_create({ width = 1, height = 1, pixels = { 9, 8, 7, 255 } }), { 1, 2, 3, 4, 5, 6, 7, 8 } for i = 1, 900 do foundry.runtime_texture_write(t, 5, 0, 1, 2, b) end return 1",
    }) |*peak, source| {
        var bound: Bound = .{};
        try bound.init(.{});
        defer bound.deinit();
        try bound.ok(source);
        peak.* = bound.runtime.metrics().heap_peak;
    }
    try testing.expect(peaks[1] < peaks[0] + 256);

    var bound: Bound = .{};
    try bound.init(.{});
    defer bound.deinit();
    // Each of these would fit alone. Together they do not.
    Fake.spoiled = 0;
    try bound.ok(
        \\local first, uvs = {}, {} for i = 1, 750 do first[i] = (i - 1) % 3 end for i = 1, 500 do uvs[i] = 9 end
        \\for i = 1, 3 do foundry.runtime_mesh_create({ positions = first, uvs = uvs, indices = { 0, 1, 2 }, submeshes = { { first_index = 7, index_count = 9 } } }) end
        \\return 1
    );
    try testing.expectEqualSlices(f32, &.{ 0, 1, 2, 0, 1, 2 }, Fake.numbers[0..6]);
    try testing.expectEqualSlices(f32, &.{ 9, 9, 9, 9 }, Fake.numbers[32..36]);
    try testing.expectEqualSlices(u32, &.{ 0, 1, 2 }, Fake.indices[0..3]);
    try testing.expectEqual(@as(u32, 0), Fake.spoiled);
    // What a call does not say is nothing, and not what the last one said there.
    try bound.ok(
        \\local t = foundry.runtime_texture_create({ width = 1, height = 1, pixels = { 9, 8, 7, 255 } })
        \\local full = {} for i = 1, 64 do full[i] = 255 end
        \\foundry.runtime_texture_write(t, 5, 0, 1, 16, full)
        \\foundry.string_format('demo:words', 'grown', { a = 1 })
        \\return 1
    );
    try testing.expectEqual(@as(u32, 0), Fake.args[0].reserved);
    try testing.expectEqual(@as(f64, 0), Fake.args[0].number);
    try testing.expectEqual(@as(u64, 0), Fake.args[0].text.len);
}

test "a struct that says less begins as the header's own does" {
    inline for (.{
        .{ c.FoundryRuntimeMaterialDesc, c.foundry_runtime_material() },
        .{ c.FoundryBody3DDescEx, c.foundry_body3d() },
        .{ c.FoundryNavCrowdDesc, c.foundry_nav_crowd() },
        .{ c.FoundryNavAgentDesc, c.foundry_nav_agent() },
        .{ c.FoundryAnimatorPlay, c.foundry_animator_play() },
        .{ c.FoundryPlayDesc, c.foundry_play(.{ .hash = 0 }) },
    }) |each| {
        const ours: *const each[0] = @ptrCast(@alignCast((comptime calls.initialOf(each[0])).?));
        try testing.expectEqualDeep(each[1], ours.*);
    }
}

test "a material begins as the header's own does" {
    var bound: Bound = .{};
    try bound.init(.{});
    defer bound.deinit();
    try bound.ok("return foundry.runtime_material_create({}) and 1");
    const plain = c.foundry_runtime_material();
    try testing.expectEqualSlices(u8, std.mem.asBytes(&plain), std.mem.asBytes(&Fake.material));
    try bound.ok(
        \\local paint = foundry.runtime_texture_create({ width = 1, height = 1, pixels = "abcd" })
        \\return foundry.runtime_material_create({ base_color = { 1, 0.5, 0, 1 }, alpha_mode = "blend", flags = { double_sided = true, no_shadow = true },
        \\    base_color_texture = paint, normal_texture = "demo:textures.bumps" }) and 1
    );
    try testing.expectEqual([4]f32{ 1, 0.5, 0, 1 }, Fake.material.base_color);
    try testing.expectEqual(@as(u32, c.FOUNDRY_ALPHA_BLEND), Fake.material.alpha_mode);
    try testing.expectEqual(@as(u32, c.FOUNDRY_MATERIAL_DOUBLE_SIDED | c.FOUNDRY_MATERIAL_NO_SHADOW), Fake.material.flags);
    try testing.expectEqual([2]u64{ 32, 0 }, .{ Fake.material.base_color_texture.runtime.bits, Fake.material.base_color_texture.content.hash });
    try testing.expectEqual([2]u64{ 0, 77 }, .{ Fake.material.normal_texture.runtime.bits, Fake.material.normal_texture.content.hash });
}

test "arrays that cannot be right are refused before the call, by the place that is wrong" {
    var bound: Bound = .{};
    try bound.init(.{});
    defer bound.deinit();
    const P = "positions = { 0, 1, 2, 3, 4, 5, 6, 7, 8 }";
    const cases = [_][2][]const u8{
        .{ "{ positions = { 1, 2 } }", "argument 1.positions must have 3 numbers for each value" },
        .{ "{ positions = 'abcdefghijk' }", "argument 1.positions must have 12 bytes for each value" },
        .{ "{ positions = 'abcdefghijklmnop' }", "argument 1.positions must have 12 bytes for each value" },
        .{ "{ positions = {} }", "argument 1.positions is empty" },
        .{ "{ positions = '' }", "argument 1.positions is empty" },
        .{ "{ positions = 3 }", "argument 1.positions must be a table of numbers or a string of their bytes" },
        .{ "{ positions = { 1, 2, 'x' } }", "argument 1.positions[3] must be a number" },
        .{ "{ positions = { 1, 2, 1 / 0 } }", "argument 1.positions[3] is not finite" },
        .{ "{ positions = { 1, { 2 }, 3 } }", "argument 1.positions[2] must be a number" },
        .{ "{ " ++ P ++ ", normals = { 0, 1, 0 } }", "must have as many values as the others" },
        .{ "{ " ++ P ++ ", uvs = string.pack('ff', 0, 0) }", "argument 1.uvs must have as many values as the others" },
        .{ "{ indices = { -1 } }", "argument 1.indices[1] is out of range" },
        .{ "{ indices = { 4294967296 } }", "argument 1.indices[1] is out of range" },
        .{ "{ indices = { 0.5 } }", "argument 1.indices[1] must be an integer" },
        .{ "{ indices = 'abc' }", "argument 1.indices must have 4 bytes for each value" },
        .{ "{ submeshes = {} }", "argument 1.submeshes is empty" },
        .{ "{ submeshes = { { first_index = 0 } } }", "argument 1.submeshes[1].index_count is missing" },
        .{ "{ submeshes = { 1 } }", "argument 1.submeshes[1] must be a table" },
        .{ "{ vertex_count = 3 }", "has no field 'vertex_count'" },
        .{ "{ flags = { generate_tangent = true } }", "argument 1.flags has a name this call does not know" },
        .{ "{ flags = { generate_tangents = 1 } }", "argument 1.flags.generate_tangents must be a boolean" },
        .{ "{ flags = { 'generate_tangents' } }", "argument 1.flags has a name this call does not know" },
        .{ "{ flags = 1 }", "argument 1.flags must be a table of names, each true" },
    };
    inline for (cases) |case| try bound.refused("foundry.runtime_mesh_create(" ++ case[0] ++ ")", .update, .invalid_argument, case[1]);
    try bound.refused("local s = {} for i = 1, 65 do s[i] = { first_index = 0, index_count = 0 } end foundry.runtime_mesh_create({ submeshes = s })", .update, .invalid_argument, "has more than 64 values");
    // An argument of its own, as a field is.
    for ([_][2][]const u8{ .{ "''", "argument 6 is empty" }, .{ "{}", "argument 6 is empty" }, .{ "4", "argument 6 must be a table of numbers or" } }) |case| {
        var source: [160]u8 = undefined;
        const text = try std.fmt.bufPrint(&source, "foundry.runtime_texture_write(foundry.runtime_texture_create({{ pixels = 'abcd' }}), 0, 0, 0, 0, {s})", .{case[0]});
        try testing.expectError(error.RuntimeFailed, bound.runtime.run(text, .update));
        try testing.expect(std.mem.indexOf(u8, bound.runtime.diagnostic(), case[1]) != null);
    }
    try bound.refused("foundry.runtime_texture_create({ pixels = { 256 } })", .update, .invalid_argument, "argument 1.pixels[1] is out of range");
    try bound.refused("foundry.runtime_texture_create({ mipmaps = 1 })", .update, .invalid_argument, "argument 1.mipmaps must be a boolean");
    try bound.refused("foundry.runtime_material_create({ base_color_texture = 4 })", .update, .invalid_argument, "argument 1.base_color_texture must be a texture's id or a runtime texture");
    // Nor is something that is neither.
    try bound.refused("foundry.runtime_material_create({ base_color_texture = foundry.world_transform_get })", .update, .invalid_argument, "must be a texture's id or a runtime texture");
}

test "a table of numbers costs an instruction for each, whatever becomes of it" {
    var bound: Bound = .{};
    try bound.init(.{});
    defer bound.deinit();
    // Thirty of these are more numbers than a tick has instructions, and two are not.
    const many =
        \\local t = {} for i = 1, 5000 do t[i] = 0 end
        \\local texture = foundry.runtime_texture_create({ width = 1, height = 1, pixels = 'abcd' })
        \\
    ;
    try bound.ok(many ++ "for i = 1, 2 do foundry.runtime_texture_write(texture, 0, 0, 0, 0, t) end return 1");
    try testing.expectError(error.InstructionLimit, bound.runtime.run(many ++ "for i = 1, 30 do foundry.runtime_texture_write(texture, 0, 0, 0, 0, t) end", .update));
    // As bytes a large mesh costs almost nothing; as a table, a unit for each number.
    try bound.ok("local many = string.pack('c200000', '') local before = foundry.runtime_texture_write and 1 return #many == 200000 and before");
}

test "every entry of the table has a row or a reason, in the numbers the design gives" {
    comptime var total: usize = 0;
    inline for (@typeInfo(c.FoundryApi_v10).@"struct".fields) |field| {
        if (@typeInfo(field.type) == .optional) total += 1;
    }
    try testing.expectEqual(@as(usize, 445), total);
    var withheld: usize = 0;
    for (calls.withheld) |group| withheld += group.entries.len;
    try testing.expectEqual(@as(usize, 47), calls.earlier.len);
    try testing.expectEqual(@as(usize, 265), calls.table.len + calls.written.len);
    try testing.expectEqual(@as(usize, 11), calls.superseded.len);
    try testing.expectEqual(@as(usize, 22), calls.trusted.len);
    try testing.expectEqual(@as(usize, 100), withheld);

    // The check `calls.zig` compiles by sees a gap: without one list, its first entry is missing.
    comptime {
        @setEvalBranchQuota(4_000_000);
        std.debug.assert(calls.account(true) == null);
        std.debug.assert(calls.account(false) != null);
    }
}

test "a row that does not fit its entry says why, and is what refuses to build" {
    const Case = struct { row: calls.Row, why: []const u8 };
    const cases = [_]Case{
        .{ .row = .{ .entry = "mod_grantd", .params = &.{} }, .why = "no such entry" },
        .{ .row = .{ .entry = "version", .params = &.{} }, .why = "not a function" },
        .{ .row = .{ .entry = "host_info", .params = &.{} }, .why = "another number of parameters" },
        .{ .row = .{ .entry = "host_info", .when = 0, .params = &.{.{ .out = .auto }} }, .why = "when it may be called" },
        .{ .row = .{ .entry = "host_info", .params = &.{.{ .in = .auto }} }, .why = "writes through" },
        .{ .row = .{ .entry = "host_info", .params = &.{.self} }, .why = "not a FoundryMod" },
        .{ .row = .{ .entry = "mod_granted", .params = &.{ .{ .in = .auto }, .{ .in = .auto }, .{ .out = .flag } } }, .why = "never comes from Lua" },
        .{ .row = .{ .entry = "mod_granted", .params = &.{ .self, .{ .in = .auto }, .{ .out = .auto } } }, .why = "a bare u8 or i32" },
        .{ .row = .{ .entry = "mod_granted", .params = &.{ .self, .{ .in = .flag }, .{ .out = .flag } } }, .why = "a flag is a FoundryBool" },
        .{ .row = .{ .entry = "mod_granted", .params = &.{ .self, .{ .out = .auto }, .{ .out = .flag } } }, .why = "not a pointer" },
        .{ .row = .{ .entry = "render3d_camera_set", .params = &.{ .self, .{ .out = .auto } } }, .why = "only reads" },
        .{ .row = .{ .entry = "ui_label", .params = &.{.widget} }, .why = "not a FoundryUiId" },
        .{ .row = .{ .entry = "ui_push_id", .params = &.{.widget} }, .why = "no text follows" },
        .{ .row = .{ .entry = "world_query_begin", .params = &.{ .{ .items = .{ .limit = 8 } }, .{ .in = .auto }, .{ .begins = .query } } }, .why = "no count follows" },
        .{ .row = .{ .entry = "render3d_model_lights_create", .params = &.{ .self, .{ .in = .auto }, .{ .list = .{ .limit = 8 } }, .capacity, .{ .out = .auto } } }, .why = "nothing says how many" },
        .{ .row = .{ .entry = "render3d_light_destroy", .params = &.{.{ .in = .auto }} }, .why = "does not say what it ends" },
        .{ .row = .{ .entry = "render3d_light_destroy", .ends = .{ .param = 1, .kind = c.SCRIPT_MADE_INSTANCE }, .params = &.{.{ .in = .auto }} }, .why = "as another kind" },
        .{ .row = .{ .entry = "render3d_light_destroy", .ends = .{ .param = 2, .kind = c.SCRIPT_MADE_LIGHT }, .params = &.{.{ .in = .auto }} }, .why = "Lua does not give" },
        .{ .row = .{ .entry = "render3d_light_set_ex", .owned = 1, .params = &.{ .{ .in = .auto }, .{ .in = .auto } } }, .why = "not an entity" },
        .{ .row = .{ .entry = "render3d_light_set_ex", .params = &.{ .{ .in = .auto }, .flat } }, .why = "does not hold numbers alone" },
        .{ .row = .{ .entry = "runtime_texture_write", .params = &.{ .{ .in = .auto }, .{ .in = .auto }, .{ .in = .auto }, .{ .in = .auto }, .{ .in = .auto }, .flat, .{ .in = .auto } } }, .why = "no count follows the numbers" },
        .{ .row = .{ .entry = "nav_path", .params = &.{ .{ .in = .auto }, .{ .in = .auto }, .{ .list = .{ .limit = 8 } }, .capacity, .{ .counted = "corners" } } }, .why = "says how many the list has is not there" },
        .{ .row = .{ .entry = "nav_mesh_build", .looks = 2, .params = &.{ .self, .{ .in = .auto }, .{ .items = .{ .limit = 8 } }, .count, .{ .in = .auto }, .{ .out = .auto } } }, .why = "not a number of ticks" },
        .{ .row = .{ .entry = "host_info", .params = &.{.whether} }, .why = "after an answer" },
        .{ .row = .{ .entry = "host_info", .mine = 1, .params = &.{.{ .out = .auto }} }, .why = "does not keep 'mine'" },
        .{ .row = .{ .entry = "audio_voice_set_occlusion", .params = &.{ .{ .in = .or_null }, .{ .in = .auto } } }, .why = "only a pointer may be null" },
        .{ .row = .{ .entry = "audio_play_ex", .params = &.{ .self, .{ .in = .auto }, .{ .out = .or_null } } }, .why = "may be left out" },
        .{ .row = .{ .entry = "input_gamepad_slots", .params = &.{.{ .out = .maybe }} }, .why = "may be nil" },
        .{ .row = .{ .entry = "ui_checkbox", .params = &.{ .widget, .{ .in = .auto }, .{ .in = .flag }, .{ .out = .flag } } }, .why = "writes through" },
        .{ .row = .{ .entry = "ui_label", .params = &.{.{ .changed = .auto }} }, .why = "a changed value is not a pointer" },
        .{ .row = .{ .entry = "ui_text_field", .params = &.{ .{ .in = .auto }, .{ .edited = 8 }, .capacity, .found, .{ .out = .flag } } }, .why = "no capacity and length" },
        .{ .row = .{ .entry = "ui_text_field", .params = &.{ .{ .in = .auto }, .{ .edited = 16385 }, .capacity, .length, .{ .out = .flag } } }, .why = "longer than a script's string" },
        .{ .row = .{ .entry = "ui_plot", .params = &.{ .args, .count, .{ .in = .auto } } }, .why = "not FoundryStringArgs" },
        .{ .row = .{ .entry = "ui_text_field", .params = &.{ .{ .in = .rest }, .{ .edited = 8 }, .capacity, .length, .{ .out = .flag } } }, .why = "a struct needs no rule" },
        .{ .row = .{ .entry = "host_info", .tells = 2, .params = &.{.{ .out = .auto }} }, .why = "'tells' is not an answer" },
        .{ .row = .{ .entry = "host_info", .notes = c.SCRIPT_NOTE_RUMBLE, .params = &.{.{ .out = .auto }} }, .why = "another call's" },
        .{ .row = .{ .entry = "ui_begin_row", .params = &.{ .{ .in = .auto }, .{ .in = .auto } } }, .why = "'opens' does not go" },
        .{ .row = .{ .entry = "ui_end_row", .params = &.{} }, .why = "'closes' does not go" },
        .{ .row = .{ .entry = "host_info", .opens = c.SCRIPT_SCOPE_ROW, .params = &.{.{ .out = .auto }} }, .why = "'opens' does not go" },
        // A struct field nobody has said the meaning of.
        .{ .row = .{ .entry = "mods_installed_next", .params = &.{ .{ .cursor = .query }, .{ .out = .auto } } }, .why = "must be called a number, a flag" },
        // Shapes that have no kind yet: a cursor, bytes, and a handle nobody has named.
        .{ .row = .{ .entry = "locale_next", .params = &.{ .{ .out = .auto }, .{ .out = .auto } } }, .why = "row kind of its own" },
        .{ .row = .{ .entry = "author_preview_activate", .params = &.{.{ .in = .auto }} }, .why = "does not name that handle" },
        // A session or a peer the row says no owner of, and payloads that are not.
        .{ .row = .{ .entry = "net_session_info", .params = &.{ .{ .in = .auto }, .{ .out = .auto } } }, .why = "does not say the session is the script's own" },
        .{ .row = .{ .entry = "net_peer_info", .params = &.{ .{ .in = .auto }, .{ .out = .auto } } }, .why = "does not say whose the peer is" },
        .{ .row = .{ .entry = "net_event_next", .peer = 1, .params = &.{.{ .out = .auto }} }, .why = "'peer' is not a network peer" },
        .{ .row = .{ .entry = "net_state_publish", .peer = 1, .params = &.{ .{ .in = .auto }, .{ .in = .auto }, .{ .payload = 65537 }, .count } }, .why = "longer than the network carries" },
        .{ .row = .{ .entry = "net_state_publish", .peer = 1, .params = &.{ .{ .in = .auto }, .{ .in = .auto }, .{ .payload = 8 }, .{ .in = .auto } } }, .why = "no count follows the payload" },
        .{ .row = .{ .entry = "net_channel_register", .mine = 1, .params = &.{ .{ .in = .auto }, .{ .payload = 8 } } }, .why = "not bytes the entry reads" },
        .{ .row = .{ .entry = "net_batch_copy", .mine = 1, .params = &.{ .{ .in = .auto }, .{ .in = .auto }, .{ .bytes = 65537 }, .capacity, .length } }, .why = "longer than the network carries" },
        .{ .row = .{ .entry = "net_batch_copy", .mine = 1, .params = &.{ .{ .in = .auto }, .{ .in = .auto }, .{ .bytes = 8 }, .capacity, .found } }, .why = "no capacity and length" },
        .{ .row = .{ .entry = "host_info", .params = &.{.{ .bytes = 8 }} }, .why = "not a buffer of bytes" },
        .{ .row = .{ .entry = "net_batch_admit", .mine = 1, .params = &.{ .{ .in = .auto }, .{ .in = .{ .none = 4 } }, .{ .out = .auto } } }, .why = "is only answered" },
        .{ .row = .{ .entry = "net_batch_admit", .mine = 1, .params = &.{ .{ .in = .auto }, .{ .in = .auto }, .{ .out = .{ .by = .{ .field = "kind", .cases = &.{} } } } } }, .why = "only a field hangs on another" },
    };
    inline for (cases) |case| {
        const why = comptime blk: {
            @setEvalBranchQuota(1_000_000);
            break :blk calls.misfit(case.row) orelse "it fits";
        };
        testing.expect(std.mem.indexOf(u8, why, case.why) != null) catch |err| {
            std.debug.print("{s}: wanted '{s}' in '{s}'\n", .{ case.row.entry, case.why, why });
            return err;
        };
    }
    inline for (test_rows) |row| comptime {
        @setEvalBranchQuota(1_000_000);
        std.debug.assert(calls.misfit(row) == null);
    };
}

test "binding 3 needs version 10, and 1 and 2 do not see its calls" {
    Fake.reset();
    var ledger = std.mem.zeroes(script.Ledger);
    var made = std.mem.zeroes(script.Made);
    var old: script.Runtime = .{};
    try testing.expectError(error.UnsupportedApi, old.init(testing.allocator, .{
        .get_api = &Fake.upTo9,
        .self = own_identity,
        .ledger = &ledger,
        .made = &made,
        .binding = 3,
    }));
    Fake.v10.size -= 8;
    try testing.expectError(error.UnsupportedApi, old.init(testing.allocator, .{
        .get_api = &Fake.getApi,
        .self = own_identity,
        .ledger = &ledger,
        .made = &made,
        .binding = 3,
    }));
    try testing.expectError(error.InvalidArgument, old.init(testing.allocator, .{
        .get_api = &Fake.getApi,
        .self = own_identity,
        .ledger = &ledger,
        .made = &made,
        .binding = 4,
    }));
    for ([_]u32{ 1, 2 }) |binding| {
        var runtime: script.Runtime = .{};
        try runtime.init(testing.allocator, .{ .get_api = &Fake.upTo9, .self = own_identity, .ledger = &ledger, .made = &made, .binding = binding });
        defer runtime.deinit();
        try testing.expectEqual(@as(i64, 1), try runtime.execute("return (foundry.host_info == nil and foundry.world_spawn ~= nil) and 1 or 0"));
    }
}

test "binding 3 publishes exactly its rows, beside what binding 2 has" {
    Fake.reset();
    var ledger = std.mem.zeroes(script.Ledger);
    var made = std.mem.zeroes(script.Made);
    var names: [2]std.ArrayList(u8) = .{ .empty, .empty };
    defer for (&names) |*list| list.deinit(testing.allocator);
    var counts: [2]i64 = undefined;
    for ([_]u32{ 2, 3 }, &counts) |binding, *count| {
        var runtime: script.Runtime = .{};
        try runtime.init(testing.allocator, .{ .get_api = &Fake.getApi, .self = own_identity, .ledger = &ledger, .made = &made, .binding = binding });
        defer runtime.deinit();
        count.* = try runtime.execute("local n = 0 for _ in pairs(foundry) do n = n + 1 end return n");
        if (binding == 3) for (calls.table) |call| {
            var source: [128]u8 = undefined;
            const name = std.mem.span(call.name);
            const text = try std.fmt.bufPrint(&source, "return type({s}) == \"function\" and 1 or 0", .{name});
            try testing.expectEqual(@as(i64, 1), try runtime.execute(text));
        };
        if (binding == 3) inline for (calls.written) |name| {
            try testing.expectEqual(@as(i64, 1), try runtime.execute("return type(foundry." ++ name ++ ") == \"function\" and 1 or 0"));
        };
    }
    // And `send` and `import`, which are no entries of the table, and a job's three, which are ones the
    // bridge uses.
    try testing.expectEqual(counts[0] + @as(i64, @intCast(calls.table.len + calls.written.len)) + 5, counts[1]);
}

test "a struct is a table with the header's names, both ways" {
    var bound: Bound = .{};
    try bound.init(.{});
    defer bound.deinit();
    try bound.ok(
        \\local done = foundry.render3d_camera_set({
        \\  position = { x = 1, y = 2.5, z = -3 }, rotation = { x = 0, y = 0, z = 0, w = 1 },
        \\  fov_y = 1.25, near = 0.1, far = 100, width = 1280, height = 720,
        \\})
        \\return done == true and 1 or 0
    );
    try testing.expectEqual(own_identity, Fake.self_bits);
    try testing.expectEqual(@as(f32, 2.5), Fake.camera.position.y);
    try testing.expectEqual(@as(f32, -3), Fake.camera.position.z);
    try testing.expectEqual(@as(f32, 1), Fake.camera.rotation.w);
    try testing.expectEqual(@as(f32, 100), Fake.camera.far);
    try testing.expectEqual(@as(u32, 720), Fake.camera.height);

    // A struct that carries its size: it is filled in, and a field left out is zero, as in C.
    try bound.ok("foundry.audio_listener_set({ position = { x = 4, y = 5, z = 6 } }) return 1");
    try testing.expectEqual(@as(u32, @sizeOf(c.FoundryListener)), Fake.listener.size);
    try testing.expectEqual(@as(f32, 5), Fake.listener.position.y);
    try testing.expectEqual(@as(f32, 0), Fake.listener.up.y);

    // Out and in again, through a handle; and an answer with nothing to say is `true`.
    try bound.ok(
        \\local e = foundry.world_next_entity()
        \\local t = { translation = { x = 1, y = 2, z = 3 }, rotation = { x = 0, y = 1, z = 0, w = 0 },
        \\            scale = { x = 2, y = 2, z = 2 } }
        \\assert(foundry.world_transform_set(e, t) == true)
        \\local back = foundry.world_transform_get(e)
        \\assert(back.translation.z == 3 and back.rotation.y == 1 and back.scale.x == 2)
        \\return foundry.world_transform_set(e, back) and 1 or 0
    );
    try testing.expectEqual(@as(f32, 3), Fake.transform.translation.z);
}

test "answers come back as names, flags, sets and several values" {
    var bound: Bound = .{};
    try bound.init(.{});
    defer bound.deinit();
    try bound.ok(
        \\local info = foundry.host_info()
        \\assert(info.os == "linux" and info.renderer == "unknown" and info.has_window == true)
        \\assert(info.foundry_minor == 48 and info.foundry_major == 0)
        \\assert(info.application == foundry.id_from_string("t:game"))
        \\assert(info.size == nil and info.reserved == nil)
        \\return 1
    );
    try testing.expectEqual(@as(u32, @sizeOf(c.FoundryHostInfo)), Fake.info_size);
    try bound.ok(
        \\local keys = foundry.input_keyboard()
        \\local n = 0
        \\for name, down in pairs(keys.held) do assert(down == true) n = n + 1 end
        \\assert(n == 2 and keys.held.a and keys.held.menu and not keys.held.b)
        \\assert(keys.modifiers.ctrl and keys.modifiers.num_lock and not keys.modifiers.shift)
        \\return keys.focused and 1 or 0
    );
    try bound.ok(
        \\local pad = foundry.input_gamepad(1)
        \\assert(pad.connected and pad.kind == "playstation")
        \\assert(pad.buttons_held.south and pad.buttons_held.touchpad_press and not pad.buttons_held.east)
        \\assert(pad.axes.right_y == 0.5 and pad.axes.left_x == 0)
        \\assert(pad.face[1] == "cross" and pad.face[4] == "triangle" and pad.face[5] == nil)
        \\return foundry.input_gamepad(0).connected and 0 or 1
    );
    try bound.ok("local n, chosen = foundry.audio_output_count() return (n == 3 and chosen == 1) and 1 or 0");
    try bound.ok("return foundry.ui_separator() == true and 1 or 0");
    // Past Lua's integers, as binding 1 has it.
    try bound.ok("return tostring(foundry.content_generation()) == \"18446744073709551615\" and 1 or 0");
    try bound.ok("return foundry.mod_hold_acquire(\"music\") == true and 1 or 0");
    try testing.expectEqual(@as(u32, 4), Fake.grant);
}

test "what is misused raises, names the argument, and makes no call" {
    var bound: Bound = .{};
    try bound.init(.{});
    defer bound.deinit();
    const Case = struct { []const u8, []const u8 };
    const cases = [_]Case{
        .{ "foundry.input_gamepad()", "argument 1 must be an integer" },
        .{ "foundry.input_gamepad(1, 2)", "takes 1 argument, not 2" },
        .{ "foundry.input_gamepad('1')", "argument 1 must be an integer" },
        .{ "foundry.input_gamepad(1.5)", "argument 1 must be an integer" },
        .{ "foundry.input_gamepad(-1)", "argument 1 is out of range" },
        .{ "foundry.input_gamepad(4294967296)", "argument 1 is out of range" },
        .{ "foundry.input_gamepad(foundry.content_generation())", "argument 1 is out of range" },
        .{ "foundry.mod_hold_acquire(4)", "argument 1 must be a name" },
        .{ "foundry.mod_hold_acquire('Music')", "it takes camera, pointer, look, music, mix" },
        .{ "foundry.input_key_label('hyper')", "is not a name this call knows" },
        .{ "foundry.world_destroy_entity(5)", "argument 1 must be an entity" },
        .{ "foundry.world_destroy_entity(foundry.id_from_string('t:a'))", "argument 1 must be an entity" },
        .{ "foundry.content_find(7)", "argument 1 must be a content id" },
        .{ "foundry.content_find(foundry.world_next_entity())", "argument 1 must be a content id" },
        .{ "foundry.audio_listener_set(1)", "argument 1 must be a table" },
        .{ "foundry.audio_listener_set({ postion = 1 })", "argument 1 has no field 'postion'" },
        .{ "foundry.audio_listener_set({ size = 40 })", "argument 1 has no field 'size'" },
        .{ "foundry.audio_listener_set({ 1 })", "a key that is not a name" },
        .{ "foundry.audio_listener_set({ up = { x = 1, y = 2 } })", "argument 1.up.z is missing" },
        .{ "foundry.audio_listener_set({ up = { x = 1, y = 2, z = 'up' } })", "argument 1.up.z must be a number" },
        .{ "foundry.audio_listener_set({ up = { x = 1, y = 2, z = 1/0 } })", "argument 1.up.z is not finite" },
        .{ "foundry.audio_listener_set({ up = { x = 1, y = 2, z = 1e39 } })", "argument 1.up.z is too large" },
    };
    for (cases) |case| {
        var source: [160]u8 = undefined;
        try bound.refused(try std.fmt.bufPrint(&source, "{s} return 1", .{case[0]}), .update, .invalid_argument, case[1]);
    }
    // The wrong time, and a value that outlived its invocation.
    try bound.refused("foundry.mod_hold_acquire('music') return 1", .prepare, .contract, "only in update");
    try bound.ok("kept = foundry.content_find('t:a') assert(foundry.record_field_count(kept) == 4) return 1");
    try bound.refused("foundry.record_field_count(kept) return 1", .update, .stale_handle, "argument 1");
}

test "circumstance answers nil and a name; a mistake the engine finds raises" {
    var bound: Bound = .{};
    try bound.init(.{});
    defer bound.deinit();
    const Case = struct { c.FoundryResult, []const u8 };
    for ([_]Case{
        .{ c.FOUNDRY_END, "end" },
        .{ c.FOUNDRY_ERR_NOT_FOUND, "not_found" },
        .{ c.FOUNDRY_ERR_UNAVAILABLE, "unavailable" },
        .{ c.FOUNDRY_ERR_UNSUPPORTED, "unsupported" },
        .{ c.FOUNDRY_ERR_LIMIT, "limit" },
        .{ c.FOUNDRY_ERR_REFUSED, "refused" },
    }) |case| {
        Fake.answer = case[0];
        var source: [160]u8 = undefined;
        try bound.ok(try std.fmt.bufPrint(&source, "local a, b = foundry.mod_hold_acquire('look') return (a == nil and b == \"{s}\") and 1 or 0", .{case[1]}));
        try bound.ok(try std.fmt.bufPrint(&source, "local a, b = foundry.host_info() return (a == nil and b == \"{s}\") and 1 or 0", .{case[1]}));
    }
    Fake.answer = c.FOUNDRY_ERR_INVALID_HANDLE;
    try testing.expectError(error.RuntimeFailed, bound.runtime.run("foundry.mod_hold_acquire('look') return 1", .update));
    try testing.expectEqual(script.Category.stale_handle, bound.runtime.category());
    Fake.answer = c.FOUNDRY_ERR_INVALID_ARGUMENT;
    try testing.expectError(error.RuntimeFailed, bound.runtime.run("foundry.mod_hold_acquire('look') return 1", .update));
    try testing.expectEqual(script.Category.invalid_argument, bound.runtime.category());
    // An entry the table leaves out is unavailable, and never a call through nothing.
    Fake.answer = c.FOUNDRY_OK;
    try bound.ok("local a, b = foundry.input_key_label('a') return (a == nil and b == \"unavailable\") and 1 or 0");
}

test "described calls spend the invocation's budget, and only when they are made" {
    var bound: Bound = .{};
    try bound.init(.{ .abi_call_limit = 3 });
    defer bound.deinit();
    try bound.ok("for i = 1, 3 do foundry.input_gamepad(1) end return 1");
    Fake.made = 0;
    try testing.expectError(error.NativeWorkLimit, bound.runtime.run("for i = 1, 4 do foundry.input_gamepad(1) end return 1", .update));
    try testing.expectEqual(@as(u32, 3), Fake.made);
}

test "memory refused at any point inside a described call is contained" {
    var bound: Bound = .{};
    try bound.init(.{});
    defer bound.deinit();
    const source =
        \\local pad = foundry.input_gamepad(1)
        \\foundry.audio_listener_set({ position = { x = 1, y = 2, z = 3 } })
        \\return (pad.axes.right_y == 0.5 and foundry.host_info().os == "linux") and 1 or 0
    ;
    var refusals: usize = 0;
    var after: usize = 0;
    while (after < 512) : (after += 1) {
        bound.runtime.failAfterAllocations(after);
        const got = bound.runtime.run(source, .update);
        bound.runtime.clearAllocationFailure();
        if (got) |value| {
            try testing.expectEqual(@as(i64, 1), value);
            break;
        } else |err| {
            try testing.expectEqual(error.MemoryLimit, err);
            refusals += 1;
        }
    }
    try testing.expect(refusals > 8 and after < 512);
    try bound.ok(source);
}

test "words are given room to be as long as they are, up to a bound" {
    var bound: Bound = .{};
    try bound.init(.{});
    defer bound.deinit();
    for ([_]struct { usize, u32 }{ .{ 0, 1 }, .{ 512, 1 }, .{ 513, 2 }, .{ 16384, 2 } }) |case| {
        Fake.words = case[0];
        Fake.asked = 0;
        var source: [160]u8 = undefined;
        try bound.framed(try std.fmt.bufPrint(&source, "local text = foundry.string_format('demo:words', 'k') return #text == {d} and text < 'x' and 1 or 0", .{case[0]}));
        try testing.expectEqual(case[1], Fake.asked);
    }
    Fake.words = 16385;
    Fake.asked = 0;
    try bound.framed("local none, why = foundry.string_format('demo:words', 'k') return none == nil and why == 'limit' and 1 or 0");
    try testing.expectEqual(@as(u32, 1), Fake.asked);
}

test "a message's arguments are what Lua says they are" {
    var bound: Bound = .{};
    try bound.init(.{});
    defer bound.deinit();
    try bound.framed("foundry.string_format('demo:words', 'k', nil) return 1");
    try testing.expectEqual(@as(u32, 0), Fake.arg_count);
    try bound.framed("foundry.string_format('demo:words', 'k', { n = 3, part = 0.5, who = 'Ada' }) return 1");
    try testing.expectEqual(@as(u32, 3), Fake.arg_count);
    var kinds: u32 = 0;
    for (Fake.args[0..3]) |arg| switch (arg.kind) {
        c.FOUNDRY_ARG_INT => {
            kinds |= 1;
            try testing.expectEqual(@as(i64, 3), arg.integer);
        },
        c.FOUNDRY_ARG_FLOAT => {
            kinds |= 2;
            try testing.expectEqual(@as(f64, 0.5), arg.number);
        },
        c.FOUNDRY_ARG_STRING => {
            kinds |= 4;
            try testing.expectEqual(@as(u64, 3), arg.text.len);
        },
        else => return error.TestUnexpectedResult,
    };
    try testing.expectEqual(@as(u32, 7), kinds);
    try bound.framed("local many = {} for i = 1, 16 do many['a' .. i] = i end foundry.string_format('demo:words', 'k', many) return 1");
    try testing.expectEqual(@as(u32, 16), Fake.arg_count);
    try bound.refused("local many = {} for i = 1, 17 do many['a' .. i] = i end foundry.string_format('demo:words', 'k', many)", .frame, .invalid_argument, "has more arguments than a message may");
    try bound.refused("foundry.string_format('demo:words', 'k', { 1 })", .frame, .invalid_argument, "has a key that is not a name");
    try bound.refused("foundry.string_format('demo:words', 'k', { n = true })", .frame, .invalid_argument, "argument 3.n must be a number or a string");
    try bound.refused("foundry.string_format('demo:words', 'k', 4)", .frame, .invalid_argument, "argument 3 must be a table of names, or nil");
}

test "a text to edit is given with its room, and comes back as it was left" {
    var bound: Bound = .{};
    try bound.init(.{});
    defer bound.deinit();
    try bound.framed("local text, edited = foundry.ui_text_field('who', 'Ada', 4) return text == 'Ada!' and edited and 1 or 0");
    try bound.framed("local text, edited = foundry.ui_text_field('who', 'Ada', 3) return text == 'Ada' and not edited and 1 or 0");
    try bound.framed("local text = foundry.ui_text_field('who', '', 4096) return text == '!' and 1 or 0");
    try bound.refused("foundry.ui_text_field('who', 'Ada', 2)", .frame, .invalid_argument, "argument 2 is longer than the bytes it may have");
    try bound.refused("foundry.ui_text_field('who', '', 0)", .frame, .invalid_argument, "argument 3 must be from 1 to 4096 bytes");
    try bound.refused("foundry.ui_text_field('who', '', 4097)", .frame, .invalid_argument, "argument 3 must be from 1 to 4096 bytes");
    try bound.refused("foundry.ui_text_field('who', 'Ada')", .frame, .invalid_argument, "argument 3 must be an integer");
    try bound.refused("foundry.ui_text_field('who', 5, 8)", .frame, .invalid_argument, "argument 2 must be a string");
}

test "what was in the way is told with already_exists, and with nothing else" {
    var bound: Bound = .{};
    try bound.init(.{});
    defer bound.deinit();
    Fake.answer = c.FOUNDRY_ERR_ALREADY_EXISTS;
    try bound.framed("local none, why, change = foundry.input_binding_set('demo:a', { { source = 'key.k' } }) return none == nil and why == 'already_exists' and change.conflict ~= nil and 1 or 0");
    try testing.expectEqual([3]f32{ 1, 0.5, 0.15 }, .{ Fake.binding.scale, Fake.binding.threshold, Fake.binding.deadzone });
    Fake.answer = c.FOUNDRY_ERR_REFUSED;
    try bound.framed("return select('#', foundry.input_binding_set('demo:a', { { source = 'key.k' } })) == 2 and 1 or 0");
}

test "what is drawn, and the player's own language, no tick may read" {
    var seen: usize = 0;
    for (calls.table) |*call| {
        const name = std.mem.span(call.name)["foundry.".len..];
        const of_a_frame = for ([_][]const u8{ "ui_", "string_", "locale_", "audio_output_", "render_draw_", "render_measure_", "render_camera_", "render_world_", "render_screen_" }) |start| {
            if (std.mem.startsWith(u8, name, start)) break true;
        } else false;
        if (!of_a_frame) continue;
        seen += 1;
        testing.expectEqual(@as(u32, 1) << c.FOUNDRY_SCRIPT_PHASE_FRAME, call.when) catch |err| {
            std.debug.print("{s}\n", .{name});
            return err;
        };
    }
    try testing.expect(seen > 70);
}

test "names come from the header, whole and in its numbers" {
    const Case = struct { *const c.ScriptNames, []const u8, u64 };
    for ([_]Case{
        .{ calls.grants, "camera", 1 },
        .{ calls.grants, "language", 11 },
        .{ calls.keys, "a", c.FOUNDRY_KEY_A },
        .{ calls.keys, "menu", 105 },
        .{ calls.modifiers, "num_lock", 5 },
        .{ calls.pad_buttons, "touchpad_press", 20 },
    }) |case| {
        for (case[0].items[0..case[0].count]) |name| {
            if (!std.mem.eql(u8, std.mem.span(name.text), case[1])) continue;
            try testing.expectEqual(case[2], name.value);
            break;
        } else return error.TestUnexpectedResult;
    }
    try testing.expectEqual(@as(u32, 11), calls.grants.count);
    try testing.expectEqual(@as(u32, 21), calls.pad_buttons.count);
    try testing.expectEqual(@as(u32, 6), calls.modifiers.count);
}

test "a session is the script's own, and a peer is one of its session's" {
    var bound: Bound = .{};
    try bound.published(.{});
    defer bound.deinit();
    // A script with no session has no events, and takes nobody's.
    Net.event = .{ .session = .{ .bits = 9 }, .peer = .{ .bits = 900 }, .kind = c.FOUNDRY_NET_EVENT_ADMITTED, .participant = 4, .epoch = 5, .ending = std.mem.zeroes(c.FoundryNetEnding) };
    const before = Fake.made;
    try bound.ok("local none, why = foundry.net_event_next() return none == nil and why == 'end' and 1 or 0");
    try testing.expectEqual(before, Fake.made);

    try bound.ok(
        \\mine = foundry.net_session_create("demo:serve")
        \\peer = foundry.net_session_connect(mine)
        \\local event = foundry.net_event_next()
        \\theirs, other = event.session, event.peer
        \\assert(event.kind == "admitted" and event.participant == 4 and event.epoch == 5 and event.ending == nil)
        \\local info = foundry.net_peer_info(peer)
        \\assert(info.session == mine and info.state == "active" and info.participant == 3 and info.epoch == 8)
        \\return 1
    );
    try testing.expectEqual(@as(u32, 1), bound.made.count);
    try testing.expectEqual(@as(u32, c.SCRIPT_MADE_NET_SESSION), bound.made.things[0].kind);
    for ([_][]const u8{
        "net_session_close(theirs)",
        "net_session_info(theirs)",
        "net_channel_register(theirs, { id = 'demo:a', revision = 1, max_payload_bytes = 8, direction = 'bidirectional', delivery = 'reliable' })",
        "net_channel_next(theirs)",
        "net_session_listen(theirs)",
        "net_session_connect(theirs)",
        "net_peer_next(theirs)",
        "net_batch_admit(theirs, 1)",
        "net_batch_command(theirs, 0)",
        "net_batch_copy(theirs, 0)",
    }) |call| {
        var source: [200]u8 = undefined;
        try bound.refused(try std.fmt.bufPrint(&source, "foundry.{s} return 1", .{call}), .update, .contract, "a network session this script did not make");
    }
    const of_a_peer = [_][2][]const u8{
        .{ "net_peer_info", "" },
        .{ "net_peer_disconnect", ", 'policy'" },
        .{ "net_baseline_send", ", 1, 'b'" },
        .{ "net_baseline_acknowledge", ", 1, 1" },
        .{ "net_state_publish", ", 1, 's'" },
        .{ "net_command_send", ", 'demo:a', 'c'" },
        .{ "net_delivery_next", "" },
        .{ "net_delivery_take", "" },
    };
    for (of_a_peer) |call| {
        var source: [200]u8 = undefined;
        try bound.refused(try std.fmt.bufPrint(&source, "foundry.{s}(other{s}) return 1", .{ call[0], call[1] }), .update, .contract, "a peer of a session this script did not make");
    }
    // One that has gone is an answer: it goes by itself, and only asking tells.
    Net.event.peer.bits = 700;
    try bound.ok("gone = foundry.net_event_next().peer return 1");
    for (of_a_peer) |call| {
        var source: [200]u8 = undefined;
        const made = Fake.made;
        try bound.ok(try std.fmt.bufPrint(&source, "local none, why = foundry.{s}(gone{s}) return none == nil and why == 'stale_handle' and 1 or 0", .{ call[0], call[1] }));
        try testing.expectEqual(made, Fake.made);
    }
    // Neither kind of handle passes for the other.
    try bound.refused("foundry.net_peer_info(mine)", .update, .invalid_argument, "argument 1 must be a network peer");
    try bound.refused("foundry.net_session_listen(peer)", .update, .invalid_argument, "argument 1 must be a network session");

    try bound.ok("return foundry.net_session_close(mine) and 1");
    try testing.expectEqual(@as(u32, 0), bound.made.count);
    try bound.refused("foundry.net_session_close(mine)", .update, .contract, "did not make, or has ended");
    // And one the slot ends.
    try bound.ok("mine = foundry.net_session_create('demo:serve') return 1");
    Net.given_len = 0;
    script.clearMade(&bound.made, &Fake.v10, .{ .bits = 1 }, .initOne(.either));
    try testing.expectEqual([2]u32{ 1, 0 }, .{ Net.given_len, bound.made.count });
}

test "the network is the tick's alone" {
    var bound: Bound = .{};
    try bound.published(.{});
    defer bound.deinit();
    var count: usize = 0;
    for (calls.table) |call| {
        const name = std.mem.span(call.name);
        if (!std.mem.startsWith(u8, name, "foundry.net_")) continue;
        count += 1;
        var source: [80]u8 = undefined;
        const text = try std.fmt.bufPrint(&source, "{s}()", .{name});
        for ([_]script.Phase{ .prepare, .setup, .frame }) |phase| try bound.refused(text, phase, .contract, "may be called only in update");
    }
    try testing.expectEqual(@as(usize, 22), count);
}

test "a payload is bytes as long as the wire's, either way, and is paid for" {
    var bound: Bound = .{};
    try bound.published(.{});
    defer bound.deinit();
    try bound.ok("local s = foundry.net_session_create('demo:serve') peer = foundry.net_session_connect(s) session = s return 1");
    try bound.ok("return foundry.net_command_send(peer, 'demo:a', 'a\\0\\255') == 12 and 1 or 0");
    try testing.expectEqualStrings("a\x00\xff", Net.given[0..Net.given_len]);
    try bound.ok("return foundry.net_state_publish(peer, 41, '') and 1");
    try testing.expectEqual([2]u64{ 0, 41 }, .{ @as(u64, Net.given_len), Net.tick });
    try bound.ok("return foundry.net_baseline_send(peer, 7, string.pack('c65536', 'whole')) and 1");
    try testing.expectEqual([2]u64{ 65536, 7 }, .{ @as(u64, Net.given_len), Net.tick });
    try testing.expectEqualStrings("whole\x00", Net.given[0..6]);
    const long = "string.pack('c65537', '')";
    try bound.refused("foundry.net_baseline_send(peer, 7, " ++ long ++ ")", .update, .invalid_argument, "argument 3 is longer than 65536 bytes");
    try bound.refused("foundry.net_command_send(peer, 'demo:a', " ++ long ++ ")", .update, .invalid_argument, "argument 3 is longer than 65536 bytes");
    try bound.refused("foundry.net_state_publish(peer, 7, 5)", .update, .invalid_argument, "argument 3 must be a string of bytes");
    try bound.refused("foundry.net_state_publish(peer, 7)", .update, .invalid_argument, "argument 3 must be a string of bytes");
    try bound.refused("foundry.net_state_publish(peer, 7, { 1, 2 })", .update, .invalid_argument, "argument 3 must be a string of bytes");
    // A word may still be no longer than it was.
    try testing.expectError(error.NativeWorkLimit, bound.runtime.run("foundry.net_session_create(string.pack('c16385', 'demo:a'))", .update));

    for ([_]struct { u64, u32 }{ .{ 0, 1 }, .{ 512, 1 }, .{ 513, 2 }, .{ 65536, 2 } }) |case| {
        Net.length = case[0];
        Net.answers = 0;
        var source: [240]u8 = undefined;
        try bound.ok(try std.fmt.bufPrint(&source, "local bytes, what = foundry.net_delivery_take(peer) return #bytes == {d} and what.bytes == {d} and what.kind == 'state' and what.tick == 9 and what.sequence == 2 and (#bytes == 0 or string.byte(bytes, -1) == 231) and 1 or 0", .{ case[0], case[0] }));
        try testing.expectEqual(case[1], Net.answers);
        try bound.ok(try std.fmt.bufPrint(&source, "return #foundry.net_batch_copy(session, 0) == {d} and 1 or 0", .{case[0]}));
    }
    Net.length = 65537;
    try bound.ok("local none, why = foundry.net_delivery_take(peer) return none == nil and why == 'limit' and 1 or 0");

    // A hundred whole payloads are more than a tick's instructions, sent or taken. Ten are not.
    Net.length = 65536;
    for ([_][]const u8{ "foundry.net_state_publish(peer, 1, whole)", "foundry.net_batch_copy(session, 0)" }) |call| {
        var source: [200]u8 = undefined;
        try bound.ok(try std.fmt.bufPrint(&source, "local whole = string.pack('c65536', '') for i = 1, 10 do {s} end return 1", .{call}));
        try testing.expectError(error.InstructionLimit, bound.runtime.run(try std.fmt.bufPrint(&source, "local whole = string.pack('c65536', '') for i = 1, 100 do {s} end return 1", .{call}), .update));
    }
}

test "the network's numbers come as names, and what says nothing is nil" {
    var bound: Bound = .{};
    try bound.published(.{});
    defer bound.deinit();
    try bound.ok(
        \\local grant, at = foundry.net_grant_next()
        \\assert(grant.role == "client" and grant.endpoint.port == 65535 and grant.endpoint.address[1] == 127 and grant.endpoint.address[4] == 1 and grant.endpoint.reserved == nil)
        \\grant, at = foundry.net_grant_next(at)
        \\local none, why = foundry.net_grant_next(at)
        \\assert(none == nil and why == "end")
        \\s = foundry.net_session_create("demo:serve")
        \\foundry.net_channel_register(s, { id = "demo:a", revision = 2, max_payload_bytes = 64, direction = "server_to_client", delivery = "latest_state" })
        \\local channel, next = foundry.net_channel_next(s)
        \\assert(channel.revision == 2 and channel.max_payload_bytes == 64 and channel.direction == "server_to_client" and channel.delivery == "latest_state")
        \\local peer, after = foundry.net_peer_next(s)
        \\peer, after = foundry.net_peer_next(s, after)
        \\none, why = foundry.net_peer_next(s, after)
        \\assert(none == nil and why == "end")
        \\assert(foundry.net_batch_admit(s, 50) == 2)
        \\local command = foundry.net_batch_command(s, 1)
        \\assert(command.participant == 3 and command.bytes == 4 and command.number == 6 and command.channel == foundry.id_from_string("demo:a"))
        \\none, why = foundry.net_batch_command(s, 2)
        \\assert(none == nil and why == "not_found")
        \\local stats = foundry.net_stats()
        \\assert(stats.reserved_events == 5 and stats.reserved == nil and stats.bytes_sent == 6)
        \\assert(foundry.net_peer_disconnect(peer, "application") and foundry.net_baseline_acknowledge(peer, 4, 60))
        \\return 1
    );
    try testing.expectEqual([4]i64{ c.FOUNDRY_NET_SERVER_TO_CLIENT, c.FOUNDRY_NET_LATEST_STATE, c.FOUNDRY_NET_DISCONNECT_APPLICATION, 60 }, .{ @as(i64, Net.channel.direction), @as(i64, Net.channel.delivery), @as(i64, Net.reason), @as(i64, @intCast(Net.tick)) });
    try testing.expectError(error.RuntimeFailed, bound.runtime.run("local _, at = foundry.net_grant_next() foundry.net_peer_next(s, at)", .update));
    try testing.expect(std.mem.indexOf(u8, bound.runtime.diagnostic(), "from a different walk") != null);
    try bound.refused("foundry.net_channel_register(s, { id = 'demo:a', revision = 1, max_payload_bytes = 8, direction = 'server', delivery = 'reliable' })", .update, .invalid_argument, "it takes client_to_server, server_to_client, bidirectional");
    try bound.refused("foundry.net_channel_register(s, { id = 'demo:a', revision = 1, max_payload_bytes = 8, direction = 'bidirectional', delivery = 'state' })", .update, .invalid_argument, "it takes reliable, latest_state");
    try bound.refused("foundry.net_channel_register(s, { id = 'demo:a', revision = 1, direction = 'bidirectional', delivery = 'reliable' })", .update, .invalid_argument, "max_payload_bytes is missing");

    Net.session = .{ .grant = .{ .hash = 77 }, .role = c.FOUNDRY_NET_SERVER, .state = c.FOUNDRY_NET_SESSION_RUNNING, .epoch = 1, .channels = 65535, .pending = 1, .peers = 2, .listening = 1, .reserved = 0, .listen_endpoint = .{ .address = .{ 1, 2, 3, 4 }, .port = 258, .reserved = 0 } };
    try bound.ok("local i = foundry.net_session_info(s) return i.role == 'server' and i.state == 'running' and i.channels == 65535 and i.pending == 1 and i.peers == 2 and i.listening and i.listen_endpoint.port == 258 and 1 or 0");
    Net.session.listening = 0;
    try bound.ok("local i = foundry.net_session_info(s) return not i.listening and i.listen_endpoint == nil and 1 or 0");

    // What an ending's code is a name among depends on its kind.
    const Case = struct { i32, i32, u32, []const u8 };
    for ([_]Case{
        .{ c.FOUNDRY_NET_ENDING_LOCAL, c.FOUNDRY_NET_DISCONNECT_POLICY, 0, "e.kind == 'local' and e.code == 'policy' and e.index == nil" },
        .{ c.FOUNDRY_NET_ENDING_PEER_DISCONNECTED, c.FOUNDRY_NET_DISCONNECT_CLOSED, 0, "e.kind == 'peer_disconnected' and e.code == 'closed'" },
        .{ c.FOUNDRY_NET_ENDING_REFUSED, c.FOUNDRY_NET_REFUSAL_CATALOGUE, 0, "e.kind == 'refused' and e.code == 'catalogue' and e.index == 0" },
        .{ c.FOUNDRY_NET_ENDING_REFUSED_BY_PEER, c.FOUNDRY_NET_REFUSAL_CHANNEL, c.FOUNDRY_NET_NO_INDEX, "e.kind == 'refused_by_peer' and e.code == 'channel' and e.index == nil" },
        .{ c.FOUNDRY_NET_ENDING_REVOKED, 0, 0, "e.kind == 'revoked' and e.code == nil and e.index == nil" },
        .{ c.FOUNDRY_NET_ENDING_TIMED_OUT, c.FOUNDRY_NET_DEADLINE_WRITE_STALL, 0, "e.kind == 'timed_out' and e.code == 'write_stall'" },
        .{ c.FOUNDRY_NET_ENDING_PROTOCOL, c.FOUNDRY_NET_FAULT_SEQUENCE, 0, "e.kind == 'protocol' and e.code == 'sequence'" },
        .{ c.FOUNDRY_NET_ENDING_TRANSPORT, c.FOUNDRY_NET_FAILURE_RESET, 0, "e.kind == 'transport' and e.code == 'reset'" },
        .{ c.FOUNDRY_NET_ENDING_TRANSPORT, 99, 0, "e.code == 'unknown'" },
        .{ 99, 1, 0, "e.kind == 'unknown' and e.code == nil" },
    }) |case| {
        Net.event.kind = c.FOUNDRY_NET_EVENT_ENDED;
        Net.event.ending = .{ .kind = case[0], .code = case[1], .index = case[2], .reserved = 0 };
        var source: [200]u8 = undefined;
        try bound.ok(try std.fmt.bufPrint(&source, "local e = foundry.net_event_next().ending return {s} and 1 or 0", .{case[3]}));
    }
}
