-- A courier edited to promise parcels larger than the authority's channel carries, which is
-- refused while the two compare channels, before it is anyone's peer.
return {
    state_version = 1,
    init = function() return {} end,
    update = function(_, step, own)
        if not own.session then
            local grant = foundry.net_grant_next()
            if not grant then return end
            own.session = assert(foundry.net_session_create(grant.id))
            foundry.net_channel_register(own.session, { id = "courier:net.parcels", revision = 1, max_payload_bytes = 60000, direction = "client_to_server", delivery = "reliable" })
            foundry.net_channel_register(own.session, { id = "courier:net.totals", revision = 1, max_payload_bytes = 1024, direction = "server_to_client", delivery = "latest_state" })
            assert(foundry.net_session_connect(own.session))
        end
        local event = foundry.net_event_next()
        if event then foundry.log_write("info", "greedy: " .. event.kind .. " " .. (event.ending and event.ending.kind .. " " .. event.ending.code or "")) end
    end,
}
