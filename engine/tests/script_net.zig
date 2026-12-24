//! M49 Step 10 (`docs/design/lua-3d.md` §12): scripts that serve and join over `foundry.net_*`, a
//! service of the host's under them, and peers in Zig that lie, forge and send more than a script
//! expects. The memory carrier is the wire, and the identities are made for each run.

const std = @import("std");
const abi = @import("abi");
const core = @import("core");
const net = @import("net");
const platform = @import("platform");
const script = @import("script");
const identities = @import("identities");
const whole = @import("script_whole.zig");

const testing = std.testing;
const transport = platform.transport;
const Service = net.Service;
const id = core.ContentId.fromString;
const ms = std.time.ns_per_ms;
const Scripted = whole.Scripted;
const Table = abi.TableOf(@import("whole_host.zig").Host).v10;

/// What the table shows: a server, a client of it, a client of a server only Zig runs, and one that
/// another consumer of the table takes.
const published = [_]core.ContentId{ id("demo:serve"), id("demo:join"), id("demo:join_other"), id("demo:theirs") };
/// Zig's own, which the table never shows.
const raw_join = id("test:join");
const raw_serve = id("test:serve");

const longest = 60_000;
const up: net.channel.Descriptor = .{ .id = id("demo:net.up"), .revision = 1, .max_payload_bytes = longest, .direction = .client_to_server, .delivery = .reliable_ordered };
const down: net.channel.Descriptor = .{ .id = id("demo:net.down"), .revision = 1, .max_payload_bytes = longest, .direction = .server_to_client, .delivery = .latest_complete_state };

const Net = struct {
    s: Scripted,
    t: *transport.Transport,
    service: *Service,
    pki: *Pki,
    now: u64 = ms,
    raw_sessions: u32 = 0,

    const Pki = struct { root: identities.Authority, server: identities.Identity, players: [2]identities.Identity };

    /// `self` stays where it is: the host borrows from it.
    fn init(self: *Net, source: []const u8) !void {
        var limits: net.limits.Limits = .{};
        limits.sessions = 5;
        limits.handshake_starts_per_second = 1000;
        limits.handshake_start_burst = 1000;
        limits.handshake_starts_per_source_per_second = 1000;
        limits.handshake_start_per_source_burst = 1000;
        limits.initial_sync_timeout_ms = 60_000;
        var options = net.service.transportOptions(limits, .memory);
        options.civil_clock = .{ .fixed = 1789948800 };
        options.max_credentials = 8;
        const t = try transport.Transport.init(testing.allocator, options);
        errdefer t.deinit();

        const pki = try testing.allocator.create(Pki);
        errdefer testing.allocator.destroy(pki);
        const from, const to = .{ "20260601000000", "20270601000000" };
        try identities.ok(identities.foundry_test_authority_create(&pki.root, null, "CN=Foundry Test Root,O=Foundry Test", 1));
        try identities.ok(identities.foundry_test_issue(&pki.server, &pki.root, "CN=Foundry test server,O=Foundry Test", "server.foundry.test", identities.server_auth, 10, from, to));
        for (&pki.players, 0..) |*player, i| try identities.ok(identities.foundry_test_issue(player, &pki.root, "CN=player,O=Foundry Test", null, identities.client_auth, @intCast(20 + i), from, to));
        const serving = try t.createCredentials(.{
            .role = .server,
            .trust_roots = identities.pem(&pki.root.certificate),
            .certificate_chain = identities.pem(&pki.server.certificate),
            .private_key = identities.pem(&pki.server.private_key),
        });
        var joining: [2]transport.CredentialsHandle = undefined;
        for (&joining, &pki.players) |*credentials, *player| credentials.* = try t.createCredentials(.{
            .role = .client,
            .trust_roots = identities.pem(&pki.root.certificate),
            .certificate_chain = identities.pem(&player.certificate),
            .private_key = identities.pem(&player.private_key),
            .server_name = "server.foundry.test",
            .server_key = pki.server.key(),
        });
        const at, const other = .{ transport.Endpoint.loopback(7100), transport.Endpoint.loopback(7200) };
        const service = try Service.init(testing.allocator, t, .{
            .limits = limits,
            .compatibility = .{ .application = id("test:app"), .application_revision = 1, .tick_rate_millihertz = 60_000, .compatibility_id = @splat(0x42) },
            .grants = &.{
                .{ .id = published[0], .role = .server, .endpoint = at, .credentials = serving },
                .{ .id = published[1], .role = .client, .endpoint = at, .credentials = joining[0] },
                .{ .id = published[2], .role = .client, .endpoint = other, .credentials = joining[0] },
                .{ .id = published[3], .role = .client, .endpoint = at, .credentials = joining[1] },
                .{ .id = raw_join, .role = .client, .endpoint = at, .credentials = joining[1] },
                .{ .id = raw_serve, .role = .server, .endpoint = other, .credentials = serving },
            },
            .identities = &.{ .{ .key = pki.players[0].key(), .principal = 1 }, .{ .key = pki.players[1].key(), .principal = 2 } },
            .first_epoch = 7,
        });
        errdefer service.deinit();
        self.* = .{ .s = undefined, .t = t, .service = service, .pki = pki };
        try self.s.init(source, whole.generous);
        self.s.w.host.net_service = service;
        self.s.w.host.net_grants = &published;
    }

    fn deinit(self: *Net) void {
        self.s.deinit();
        self.service.deinit();
        self.t.deinit();
        std.crypto.secureZero(u8, std.mem.asBytes(self.pki));
        testing.allocator.destroy(self.pki);
    }

    /// How many sessions are open that Zig did not make.
    fn scripts(self: *Net) u32 {
        return @intCast(self.service.stats().sessions - self.raw_sessions);
    }

    fn pump(self: *Net) void {
        self.service.pump(self.now);
        self.now += 10 * ms;
    }

    /// That the script stopped, and said this of why.
    fn stopped(self: *Net, why: []const u8) !void {
        const said = std.mem.sliceTo(&self.s.slot.message_buf, 0);
        if (std.mem.indexOf(u8, said, why) == null) {
            std.debug.print("{s}\n", .{said});
            return error.StoppedForAnotherReason;
        }
    }

    fn step(self: *Net) !void {
        try self.s.run(1);
        self.pump();
    }

    /// A session of Zig's own, over the grants the table does not show.
    fn raw(self: *Net, grant: core.ContentId, channels: []const net.channel.Descriptor) !net.service.SessionHandle {
        const session = try self.service.createSession(grant);
        self.raw_sessions += 1;
        for (channels) |channel| try self.service.registerChannel(session, channel);
        return session;
    }

    fn drop(self: *Net, session: net.service.SessionHandle) void {
        self.service.closeSession(session);
        self.raw_sessions -= 1;
    }

    /// The next event on Zig's own grants, the script running meanwhile.
    fn event(self: *Net) !net.service.Event {
        for (0..2_000) |_| {
            if (self.service.nextEventFor(&.{ raw_join, raw_serve })) |found| return found;
            try self.step();
        }
        return error.NoEvent;
    }

    /// Joins the script's server as another player, up to active.
    fn join(self: *Net, session: net.service.SessionHandle) !net.service.PeerHandle {
        const peer = try self.service.connect(session);
        try testing.expect((try self.event()).kind == .admitted);
        var bytes: [longest]u8 = undefined;
        for (0..2_000) |_| {
            if (try self.service.takeDelivery(peer, &bytes)) |first| {
                try self.service.acknowledgeBaseline(peer, first.baseline().?);
                break;
            }
            try self.step();
        }
        try testing.expect((try self.event()).kind == .activated);
        return peer;
    }
};

/// Both sides' words: the channels, and the queue read to its end.
const common =
    \\local function channels(session, most)
    \\    assert(foundry.net_channel_register(session, { id = "demo:net.up", revision = 1, max_payload_bytes = most or 60000, direction = "client_to_server", delivery = "reliable" }))
    \\    assert(foundry.net_channel_register(session, { id = "demo:net.down", revision = 1, max_payload_bytes = 60000, direction = "server_to_client", delivery = "latest_state" }))
    \\end
    \\local function events()
    \\    local event, why = foundry.net_event_next()
    \\    if not event then assert(why == "end") end
    \\    return event
    \\end
    \\
;

/// An authority: each command is the next number and whatever comes after it. Its state is how many it
/// took, how many it refused, and how many bytes came with them, so a peer in Zig can read all three.
const authority = common ++
    \\local function serve(state, step, own)
    \\    if not own.server then
    \\        own.server = assert(foundry.net_session_create("demo:serve"))
    \\        channels(own.server)
    \\        assert(foundry.net_session_listen(own.server))
    \\        own.next, own.taken, own.refused, own.bytes, own.last = {}, 0, 0, 0, -1
    \\    end
    \\    for _ = 1, assert(foundry.net_batch_admit(own.server, step.tick)) do
    \\        local command = assert(foundry.net_batch_command(own.server, _ - 1))
    \\        local bytes = assert(foundry.net_batch_copy(own.server, _ - 1))
    \\        assert(#bytes == command.bytes and command.channel == foundry.id_from_string("demo:net.up"))
    \\        local number = string.unpack("<I4", bytes)
    \\        local wanted = own.next[command.participant] or 1
    \\        if number == wanted then
    \\            own.next[command.participant] = wanted + 1
    \\            own.taken, own.bytes = own.taken + 1, own.bytes + #bytes - 4
    \\        else
    \\            own.refused = own.refused + 1
    \\        end
    \\    end
    \\end
    \\local function report(own) return string.pack("<I4I4I4", own.taken, own.refused, own.bytes) end
    \\local function tell(state, step, own)
    \\    local peer, at = foundry.net_peer_next(own.server)
    \\    while peer do
    \\        local info = foundry.net_peer_info(peer)
    \\        if info and info.state == "active" then assert(foundry.net_state_publish(peer, step.tick, report(own) .. (own.pad and string.pack("c" .. own.pad, "") or ""))) end
    \\        peer, at = foundry.net_peer_next(own.server, at)
    \\    end
    \\end
    \\
;

const only_serves = authority ++
    \\return { state_version = 1, init = function() return {} end, update = function(state, step, own)
    \\    serve(state, step, own)
    \\    for event in events do
    \\        if event.kind == "admitted" then assert(foundry.net_baseline_send(event.peer, step.tick, report(own))) end
    \\    end
    \\    tell(state, step, own)
    \\end }
;

fn numbers(bytes: []const u8) [3]u32 {
    return .{ std.mem.readInt(u32, bytes[0..4], .little), std.mem.readInt(u32, bytes[4..8], .little), std.mem.readInt(u32, bytes[8..12], .little) };
}

test "script_net: a script serves, joins, commands in order and reads the state, sixty thousand bytes either way" {
    var n: Net = undefined;
    try n.init(authority ++
        \\return { state_version = 1, init = function() return {} end, update = function(state, step, own)
        \\    serve(state, step, own)
        \\    if not own.client then
        \\        own.client = assert(foundry.net_session_create("demo:join"))
        \\        channels(own.client)
        \\        own.peer = assert(foundry.net_session_connect(own.client))
        \\        own.sent, own.pad = 0, 59988
        \\    end
        \\    for event in events do
        \\        if event.session == own.server and event.kind == "admitted" then
        \\            assert(foundry.net_baseline_send(event.peer, step.tick, string.pack("c60000", "the world")))
        \\        elseif event.session == own.client and event.kind == "activated" then
        \\            own.active = true
        \\        elseif event.session == own.client and event.kind == "ended" then
        \\            assert(event.peer == own.peer and event.ending.kind == "local" and event.ending.code == "application")
        \\        elseif event.kind == "ended" then
        \\            assert(event.ending.kind == "peer_disconnected" and event.ending.code == "application")
        \\            own.left = true
        \\        end
        \\    end
        \\    -- A connection that is over is an answer, whenever it is asked about.
        \\    local info, why = foundry.net_peer_info(own.peer)
        \\    if own.left and not info then
        \\        assert(why == "stale_handle" and state.saw_all)
        \\        assert(foundry.net_session_close(own.client) and foundry.net_session_close(own.server))
        \\        error("done")
        \\    end
        \\    tell(state, step, own)
        \\    local bytes, what = foundry.net_delivery_take(own.peer)
        \\    if not bytes then assert(what == "end" or what == "stale_handle") end
        \\    while bytes do
        \\        assert(#bytes == 60000 and #bytes == what.bytes)
        \\        if what.kind == "baseline" then
        \\            assert(string.unpack("c10", bytes) == "the world\0")
        \\            assert(foundry.net_baseline_acknowledge(own.peer, what.sequence, what.tick))
        \\        else
        \\            local taken, refused, extra = string.unpack("<I4I4I4", bytes)
        \\            assert(refused == 0)
        \\            if taken == 41 then
        \\                assert(extra == 59996)
        \\                state.saw_all = true
        \\                foundry.net_peer_disconnect(own.peer, "application")
        \\            end
        \\        end
        \\        bytes, what = foundry.net_delivery_take(own.peer)
        \\    end
        \\    if own.active and own.sent < 41 then
        \\        own.sent = own.sent + 1
        \\        local tail = own.sent == 41 and string.pack("c59996", "") or ""
        \\        assert(foundry.net_command_send(own.peer, "demo:net.up", string.pack("<I4", own.sent) .. tail) == own.sent)
        \\    end
        \\end }
    );
    defer n.deinit();
    // It ends itself by an error once it has seen everything, having closed both sessions first.
    for (0..3_000) |_| {
        n.s.w.frame() catch |err| return err;
        n.pump();
        if (n.s.slot.status != .ready) break;
    } else return error.NeverFinished;
    try n.stopped("done");
    const stats = n.service.stats();
    try testing.expectEqual(@as(u64, 41), stats.commands_admitted);
    try testing.expectEqual(@as(u32, 0), n.scripts());
    try n.s.expectNothing();
}

test "script_net: a forged command moves nothing, and an honest peer beside it is unharmed" {
    var n: Net = undefined;
    try n.init(only_serves);
    defer n.deinit();
    try n.step();

    // A peer that promises more than the channel carries is refused before it is one.
    var wide = up;
    wide.max_payload_bytes = longest + 1;
    const greedy = try n.raw(raw_join, &.{ wide, down });
    _ = try n.service.connect(greedy);
    const ended = try n.event();
    try testing.expect(ended.kind == .ended and ended.kind.ended.participant == 0);
    try testing.expectEqual(net.wire.RefusalReason.channel, ended.kind.ended.ending.refused_by_peer.reason);
    n.drop(greedy);

    const session = try n.raw(raw_join, &.{ up, down });
    defer n.drop(session);
    const peer = try n.join(session);
    var junk: [longest + 1]u8 = undefined;
    @memset(&junk, 0xFF);
    // Nothing, less than a number, the wrong number, and the most a command may be, of nonsense.
    for ([_][]const u8{ "", "\x01\x00", "\x02\x00\x00\x00", junk[0..longest] }) |forged| _ = try n.service.sendCommand(peer, up.id, forged);
    try testing.expectError(error.PayloadTooLarge, n.service.sendCommand(peer, up.id, &junk));
    // And then the truth, twice, of which the second is old.
    _ = try n.service.sendCommand(peer, up.id, "\x01\x00\x00\x00abc");
    _ = try n.service.sendCommand(peer, up.id, "\x01\x00\x00\x00abc");
    _ = try n.service.sendCommand(peer, up.id, "\x02\x00\x00\x00");

    var bytes: [longest]u8 = undefined;
    var last: [3]u32 = @splat(0);
    for (0..500) |_| {
        try n.step();
        const state = try n.service.takeDelivery(peer, &bytes) orelse continue;
        last = numbers(bytes[0..state.bytes]);
        if (last[0] + last[1] == 7) break;
    }
    try testing.expectEqual([3]u32{ 2, 5, 3 }, last);
    try n.s.ready();
}

test "script_net: a server that lies is not believed, and does not stop who joined it" {
    var n: Net = undefined;
    try n.init(common ++
        \\return { state_version = 1, init = function() return {} end, update = function(state, step, own)
        \\    if not own.client then
        \\        own.client = assert(foundry.net_session_create("demo:join_other"))
        \\        channels(own.client)
        \\        own.peer = assert(foundry.net_session_connect(own.client))
        \\        own.refused, own.good = 0, 0
        \\    end
        \\    for event in events do if event.kind == "activated" then own.active = true end end
        \\    local bytes, what = foundry.net_delivery_take(own.peer)
        \\    if not bytes then return end
        \\    if what.kind == "baseline" then return assert(foundry.net_baseline_acknowledge(own.peer, what.sequence, what.tick)) end
        \\    local value, next = string.unpack("<I4", bytes)
        \\    if value and next == #bytes + 1 and value < 100 then own.good = own.good + 1 else own.refused = own.refused + 1 end
        \\    assert(foundry.net_command_send(own.peer, "demo:net.up", string.pack("<I4I4", own.good, own.refused)))
        \\end }
    );
    defer n.deinit();
    const session = try n.raw(raw_serve, &.{ up, down });
    defer n.drop(session);
    try n.service.listen(session);
    const admitted = try n.event();
    try testing.expect(admitted.kind == .admitted);
    // A baseline before its time is nobody's: this one is true, and the states after it are not.
    try n.service.sendBaseline(admitted.peer, 1, "");
    try testing.expect((try n.event()).kind == .activated);

    var junk: [longest]u8 = undefined;
    @memset(&junk, 0xFF);
    var bytes: [64]u8 = undefined;
    for ([_][]const u8{ "", "\x01", &junk, "\xFF\xFF\xFF\xFF", "\x05\x00\x00\x00" }, 0..) |state, i| {
        try n.service.publishState(admitted.peer, 2 + i, state);
        for (0..500) |_| {
            try n.step();
            const batch = try n.service.admitBatch(session, n.now);
            if (batch.count != 0) break;
        } else return error.NoAnswer;
        const answer = try n.service.copyBatchPayload(session, 0, &bytes);
        const good: u32 = if (i == 4) 1 else 0;
        try testing.expectEqual(good, std.mem.readInt(u32, answer[0..4], .little));
        try testing.expectEqual(@as(u32, @intCast(i + 1)) - good, std.mem.readInt(u32, answer[4..8], .little));
    }
    try n.s.ready();
}

test "script_net: another consumer's session is not a script's, by its handle or by its events" {
    // With no session of its own a script leaves the queue alone.
    var n: Net = undefined;
    try n.init(
        \\return { state_version = 1, init = function() return {} end, update = function(state, step, own)
        \\    local none, why = foundry.net_event_next()
        \\    assert(none == nil and why == "end")
        \\end }
    );
    defer n.deinit();
    const server = try n.raw(raw_serve, &.{ up, down });
    defer n.drop(server);
    try n.service.listen(server);
    var theirs: abi.NetSession = .none;
    // The other consumer: anyone with the table.
    try testing.expectEqual(abi.Result.ok, Table.net_session_create(id("demo:join_other"), &theirs));
    n.raw_sessions += 1;
    defer n.raw_sessions -= 1;
    const channels = [_]abi.net.ChannelDesc{
        .{ .id = up.id, .revision = 1, .max_payload_bytes = longest, .direction = abi.net.direction_client_to_server, .delivery = abi.net.delivery_reliable },
        .{ .id = down.id, .revision = 1, .max_payload_bytes = longest, .direction = abi.net.direction_server_to_client, .delivery = abi.net.delivery_latest_state },
    };
    for (&channels) |*channel| try testing.expectEqual(abi.Result.ok, Table.net_channel_register(theirs, channel));
    var peer: abi.NetPeer = .none;
    try testing.expectEqual(abi.Result.ok, Table.net_session_connect(theirs, &peer));
    for (0..200) |_| try n.step();
    // One that has a session does read the queue, and may use nothing of theirs that is in it.
    inline for (.{ "foundry.net_session_close(event.session)", "foundry.net_peer_disconnect(event.peer, 'policy')" }) |act| {
        try n.s.edit("return { state_version = 1, init = function() return {} end, update = function(state, step, own) " ++
            "own.mine = own.mine or assert(foundry.net_session_create('demo:serve')) " ++
            "local event = foundry.net_event_next() if event then " ++ act ++ " end end }");
        if (n.s.slot.status == .ready and Table.net_session_close(theirs) != .ok) return error.TheirsWasClosed;
        // Again, so there is an event for it.
        try testing.expectEqual(abi.Result.ok, Table.net_session_create(id("demo:join_other"), &theirs));
        for (&channels) |*channel| try testing.expectEqual(abi.Result.ok, Table.net_channel_register(theirs, channel));
        try testing.expectEqual(abi.Result.ok, Table.net_session_connect(theirs, &peer));
        for (0..2_000) |_| {
            try n.s.w.frame();
            n.pump();
            if (n.s.slot.status != .ready) break;
        } else return error.NeverRefused;
        try testing.expectEqual(script.Status.faulted, n.s.slot.status);
        try n.stopped("this script did not make");
        var info: abi.net.SessionInfo = .{};
        try testing.expectEqual(abi.Result.ok, Table.net_session_info(theirs, &info));
        try testing.expectEqual(@as(u32, 0), n.scripts());
    }
    try testing.expectEqual(abi.Result.ok, Table.net_session_close(theirs));
}

test "script_net: a script that stops closes its session, and one that starts again makes another" {
    var n: Net = undefined;
    try n.init(only_serves);
    defer n.deinit();
    try n.step();
    const session = try n.raw(raw_join, &.{ up, down });
    defer n.drop(session);
    _ = try n.join(session);
    try testing.expectEqual(@as(u32, 1), n.scripts());

    // A reload: whoever was there is told, and the new one serves.
    try n.s.edit(only_serves ++ " ");
    const told = try n.event();
    try testing.expect(told.kind == .ended and told.kind.ended.ending == .peer_disconnected);
    try testing.expectEqual(net.wire.DisconnectReason.closed, told.kind.ended.ending.peer_disconnected);
    try testing.expectEqual(@as(u32, 1), n.scripts());
    _ = try n.join(session);

    // A load.
    var saved = try n.s.save();
    defer saved.deinit();
    try n.s.load(&saved);
    try testing.expect((try n.event()).kind == .ended);
    _ = try n.join(session);
    try testing.expectEqual(@as(u32, 1), n.scripts());

    // A fault, in the tick after it was playing.
    try n.s.edit(authority ++
        \\return { state_version = 1, init = function() return {} end, update = function(state, step, own)
        \\    serve(state, step, own)
        \\    for event in events do if event.kind == "activated" then error("tired") end
        \\        if event.kind == "admitted" then assert(foundry.net_baseline_send(event.peer, step.tick, "")) end end
        \\end }
    );
    try testing.expect((try n.event()).kind == .ended);
    const peer = try n.service.connect(session);
    var bytes: [64]u8 = undefined;
    for (0..2_000) |_| {
        try n.s.w.frame();
        if (n.s.slot.status != .ready) break;
        n.pump();
        if (try n.service.takeDelivery(peer, &bytes)) |first| try n.service.acknowledgeBaseline(peer, first.baseline().?);
    } else return error.NeverFaulted;
    try testing.expectEqual(@as(u32, 0), n.scripts());
    try n.s.expectNothing();
}

/// The sandbox's own courier, with its record's numbers put in its place: this host has no such package.
const courier = blk: {
    const source = @embedFile("courier.lua");
    break :blk "local parcels, interval, heaviest = 6, 5, 9\n" ++ source[std.mem.indexOf(u8, source, "local parcel = ").?..];
};
const parcels: net.channel.Descriptor = .{ .id = id("courier:net.parcels"), .revision = 1, .max_payload_bytes = 1024, .direction = .client_to_server, .delivery = .reliable_ordered };
const totals: net.channel.Descriptor = .{ .id = id("courier:net.totals"), .revision = 1, .max_payload_bytes = 1024, .direction = .server_to_client, .delivery = .latest_complete_state };

test "script_net: a peer admitted and gone before the courier looks harms nobody" {
    var n: Net = undefined;
    try n.init(courier);
    defer n.deinit();
    try n.step();

    // Whether it has left altogether or is still being shown out, what is read first is that it came.
    for ([_]u32{ 0, 1, 2, 3, 20 }) |later| {
        const session = try n.raw(raw_join, &.{ parcels, totals });
        const before = n.service.stats().admitted;
        _ = try n.service.connect(session);
        for (0..2_000) |_| {
            n.pump();
            if (n.service.stats().admitted != before) break;
        } else return error.NeverAdmitted;
        n.drop(session);
        for (0..later) |_| n.pump();
        for (0..5) |_| try n.step();
        try n.s.ready();
    }

    // And whoever comes next is served.
    const session = try n.raw(raw_join, &.{ parcels, totals });
    defer n.drop(session);
    _ = try n.join(session);
    try n.s.ready();
}
