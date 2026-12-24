-- A courier somebody edited, which `net_proof.zig` puts in the place of the real one. It sends
-- the authority everything but the truth, and last of all more than the channel carries.
local function register(session)
    foundry.net_channel_register(session, { id = "courier:net.parcels", revision = 1, max_payload_bytes = 1024, direction = "client_to_server", delivery = "reliable" })
    foundry.net_channel_register(session, { id = "courier:net.totals", revision = 1, max_payload_bytes = 1024, direction = "server_to_client", delivery = "latest_state" })
end

local forgeries = {
    "",                               -- nothing
    "\1\0",                           -- half a number
    string.pack("<I4I1", 2, 1),       -- the second parcel, with no first
    string.pack("<I4I1", 1, 0),       -- a weight of nothing
    string.pack("<I4I1", 1, 255),     -- a weight past the heaviest
    string.pack("<I4I1", 0xFFFFFFFF, 1),
    string.pack("<I4I1I1", 1, 1, 0),  -- a true parcel and a byte
    string.pack("c1024", "\1"),       -- the most the channel carries
}

return {
    state_version = 1,
    init = function() return { sent = 0, wait = 0 } end,
    update = function(state, step, own)
        if not own.session then
            local grant = foundry.net_grant_next()
            if not grant then return end
            own.session = assert(foundry.net_session_create(grant.id))
            register(own.session)
            own.peer = assert(foundry.net_session_connect(own.session))
        end
        local event = foundry.net_event_next()
        if event and event.kind == "activated" then own.active = true end
        local bytes, what = foundry.net_delivery_take(own.peer)
        if bytes and what.kind == "baseline" then foundry.net_baseline_acknowledge(own.peer, what.sequence, what.tick) end
        if not own.active then return end
        if state.sent < #forgeries then
            state.sent = state.sent + 1
            assert(foundry.net_command_send(own.peer, "courier:net.parcels", forgeries[state.sent]))
            if state.sent == #forgeries then foundry.log_write("info", "every forgery sent") end
            return
        end
        -- It stays, beside whoever is honest, for as long as an honest round takes.
        state.wait = state.wait + 1
        if state.wait == 240 then foundry.net_command_send(own.peer, "courier:net.parcels", string.pack("c60000", "")) end
    end,
}
