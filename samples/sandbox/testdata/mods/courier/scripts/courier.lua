-- A courier's round, played over a network session.
--
-- The host decides which end this is: it publishes one grant, and the grant's role says
-- whether to serve or to join. With none, which is every ordinary run, this does nothing.
--
-- A client sends parcels, numbered from 1, and leaves when the authority has them all. The
-- authority takes each sender's parcels only in order, and publishes everyone's totals.
--
-- **Nothing that arrives is trusted.** A payload is bytes someone sent, and that someone may
-- have edited this very file. So each is measured before it is read, checked before it counts,
-- and dropped, and counted as dropped, when it is wrong. None of it may raise an error, since
-- an error here stops this script and ends the session for everybody in it.

local round = foundry.content_find("courier:round.main")
local function setting(name) return foundry.record_get_i64(round, foundry.record_field_index(round, name)) end
local parcels, interval, heaviest = setting("parcels"), setting("interval"), setting("heaviest")

local parcel = "<I4I1" -- its number, and its weight
local parcel_bytes = string.packsize(parcel)
local entry = "<I4I4I4" -- a participant, the last number taken from it, and their weight
local entry_bytes = string.packsize(entry)
local most_entries = 8

local function say(text) foundry.log_write("info", text) end

local function register(session)
    assert(foundry.net_channel_register(session, {
        id = "courier:net.parcels", revision = 1, max_payload_bytes = 1024,
        direction = "client_to_server", delivery = "reliable",
    }))
    assert(foundry.net_channel_register(session, {
        id = "courier:net.totals", revision = 1, max_payload_bytes = 1024,
        direction = "server_to_client", delivery = "latest_state",
    }))
end

-- Why a connection ended, as far as anyone knows.
local function reason(ending)
    return ending.code and ending.kind .. ": " .. ending.code or ending.kind
end

-- The authority ---------------------------------------------------------------------------

local function totals(own)
    local out = {}
    for i, sender in ipairs(own.senders) do
        out[i] = string.pack(entry, sender.participant, sender.last, sender.weight)
    end
    return table.concat(out)
end

local function sender_of(own, participant)
    for _, sender in ipairs(own.senders) do
        if sender.participant == participant then return sender end
    end
end

local function without(senders, gone)
    local left = {}
    for _, sender in ipairs(senders) do
        if sender ~= gone then left[#left + 1] = sender end
    end
    return left
end

-- The parcel these bytes are, or nil when they are not the next one.
local function next_parcel(sender, bytes)
    if #bytes ~= parcel_bytes then return nil end
    local number, weight = string.unpack(parcel, bytes)
    if number ~= sender.last + 1 or number > parcels or weight < 1 or weight > heaviest then return nil end
    return number, weight
end

local function serve(own, tick)
    for i = 0, assert(foundry.net_batch_admit(own.session, tick)) - 1 do
        local command = foundry.net_batch_command(own.session, i)
        local sender = sender_of(own, command.participant)
        -- One that left in the same tick is no longer listed, and what it sent goes with it.
        if sender then
            local number, weight = next_parcel(sender, assert(foundry.net_batch_copy(own.session, i)))
            if number then
                sender.last, sender.weight = number, sender.weight + weight
            else
                sender.refused = sender.refused + 1
            end
        end
    end

    local event = foundry.net_event_next()
    while event do
        if event.kind == "admitted" then
            if #own.senders < most_entries then
                own.senders[#own.senders + 1] = { peer = event.peer, participant = event.participant, last = 0, weight = 0, refused = 0 }
            else
                foundry.net_peer_disconnect(event.peer, "capacity")
            end
        elseif event.kind == "activated" then
            sender_of(own, event.participant).active = true
            say("participant " .. event.participant .. " is on its round")
        else
            local sender = sender_of(own, event.participant)
            if sender then
                own.senders = without(own.senders, sender)
                say("participant " .. sender.participant .. " left (" .. reason(event.ending) .. "): " .. sender.last ..
                    " parcels, weight " .. sender.weight .. ", " .. sender.refused .. " refused")
            else
                say("a connection ended before it was a courier (" .. reason(event.ending) .. ")")
            end
        end
        event = foundry.net_event_next()
    end

    -- Only now, with every event read: one that came and went between two ticks is off the list. One
    -- that is going all the same answers nil, which is no reason to stop for the others.
    local now = totals(own)
    for _, sender in ipairs(own.senders) do
        if sender.active then
            foundry.net_state_publish(sender.peer, tick, now)
        elseif not sender.greeted then
            sender.greeted = foundry.net_baseline_send(sender.peer, tick, now)
        end
    end
end

-- A courier -------------------------------------------------------------------------------

-- How many parcels of ours these totals say were taken, or nil when they cannot be true.
local function taken_from_us(own, bytes)
    if #bytes % entry_bytes ~= 0 or #bytes > most_entries * entry_bytes then return nil end
    local ours
    for at = 1, #bytes, entry_bytes do
        local participant, last, weight = string.unpack(entry, bytes, at)
        if last > parcels or weight > last * heaviest then return nil end
        if participant == own.participant then
            -- Listed twice, more than we sent, or fewer than it already had.
            if ours or last > own.sent or last < own.taken then return nil end
            ours = last
        end
    end
    return ours
end

local function deliver(own, tick)
    local event = foundry.net_event_next()
    while event do
        if event.kind == "admitted" then
            own.participant = event.participant
        elseif event.kind == "activated" then
            own.active, own.due = true, tick
            say("active as participant " .. event.participant)
        else
            own.over = true
            say("the connection ended (" .. reason(event.ending) .. "): " .. own.taken .. " of " .. own.sent .. " parcels taken, " .. own.refused .. " totals refused")
        end
        event = foundry.net_event_next()
    end
    if own.over then return end

    local bytes, what = foundry.net_delivery_take(own.peer)
    while bytes do
        local taken = taken_from_us(own, bytes)
        if taken then own.taken = taken else own.refused = own.refused + 1 end
        if what.kind == "baseline" then
            foundry.net_baseline_acknowledge(own.peer, what.sequence, what.tick)
        end
        bytes, what = foundry.net_delivery_take(own.peer)
    end
    if not own.active then return end

    if own.sent < parcels then
        if tick >= own.due then
            own.due = tick + interval
            local number = own.sent + 1
            -- A full queue is an answer, and the same parcel goes next time.
            if foundry.net_command_send(own.peer, "courier:net.parcels", string.pack(parcel, number, (number - 1) % heaviest + 1)) then
                own.sent = number
            end
        end
    elseif own.taken == parcels and not own.leaving then
        own.leaving = true
        say("every parcel taken (" .. own.taken .. "), " .. own.refused .. " totals refused; leaving")
        foundry.net_peer_disconnect(own.peer, "application")
    end
end

-- What a session is, is what this made: `own` is empty again after a reload or a load, the
-- session was closed with the script that had it, and the next tick makes another.
local function open(own)
    local grant = foundry.net_grant_next()
    if not grant then return end
    -- Not ours to use, or in use: the next tick asks again.
    local session = foundry.net_session_create(grant.id)
    if not session then return end
    register(session)
    if grant.role == "server" then
        assert(foundry.net_session_listen(session))
        own.senders = {}
        local at = foundry.net_session_info(session).listen_endpoint
        say("serving on " .. table.concat(at.address, ".") .. ":" .. at.port)
    else
        own.peer = assert(foundry.net_session_connect(session))
        own.sent, own.taken, own.refused = 0, 0, 0
    end
    own.session, own.role = session, grant.role
end

return {
    state_version = 1,
    init = function() return {} end,

    update = function(_, step, own)
        if not own.session then open(own) end
        if own.role == "server" then
            serve(own, step.tick)
        elseif own.role == "client" then
            deliver(own, step.tick)
        end
    end,
}
