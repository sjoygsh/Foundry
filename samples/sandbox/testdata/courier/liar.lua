-- An authority somebody edited. Until it has told each lie it publishes no truth, and a courier
-- that believed one would leave early or stop.
local entry = "<I4I4I4"
local lies = {
    -- First, while it is one: a whole round taken, before a whole round was sent.
    function(p) return string.pack(entry, p, 6, 21) end,
    function() return "\1" end,                                         -- not an entry
    function() return string.pack("c1024", "") end,                     -- more than any list
    function(p) return string.pack(entry, p, 0xFFFFFFFF, 0) end,        -- more than a round
    function(p) return string.pack(entry, p, 0, 0xFFFFFFFF) end,        -- weight from nothing
    function(p) return string.pack(entry, p, 0, 0) .. string.pack(entry, p, 0, 0) end, -- twice
}

return {
    state_version = 1,
    init = function() return {} end,
    update = function(_, step, own)
        if not own.session then
            local grant = foundry.net_grant_next()
            if not grant then return end
            own.session, own.told, own.last, own.wait = assert(foundry.net_session_create(grant.id)), 0, 0, 0
            foundry.net_channel_register(own.session, { id = "courier:net.parcels", revision = 1, max_payload_bytes = 1024, direction = "client_to_server", delivery = "reliable" })
            foundry.net_channel_register(own.session, { id = "courier:net.totals", revision = 1, max_payload_bytes = 1024, direction = "server_to_client", delivery = "latest_state" })
            assert(foundry.net_session_listen(own.session))
            local at = foundry.net_session_info(own.session).listen_endpoint
            foundry.log_write("info", "serving on " .. table.concat(at.address, ".") .. ":" .. at.port)
        end
        own.last = own.last + foundry.net_batch_admit(own.session, step.tick)
        local event = foundry.net_event_next()
        if event and event.kind == "admitted" then foundry.net_baseline_send(event.peer, step.tick, "\255\255\255") end
        if event and event.kind == "activated" then own.peer, own.participant = event.peer, event.participant end
        if event and event.kind == "ended" then own.peer = nil end
        if not own.peer then return end
        -- A state replaces one that was not read yet, so each is given time to be.
        own.wait = own.wait + 1
        if own.told < #lies then
            if own.wait % 12 == 0 then
                own.told = own.told + 1
                foundry.net_state_publish(own.peer, step.tick, lies[own.told](own.participant))
                if own.told == #lies then foundry.log_write("info", "every lie told") end
            end
        elseif own.wait % 12 == 0 then
            local weight = 0
            for number = 1, own.last do weight = weight + number end
            foundry.net_state_publish(own.peer, step.tick, string.pack(entry, own.participant, own.last, weight))
        end
    end,
}
