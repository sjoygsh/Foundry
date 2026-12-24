-- The gardener: an entity that a save keeps, with a place and an animator, and what it needs that no
-- save holds: a body, somebody drawn, and a place in a crowd of its own.

local places = foundry.import("gardener:scripts.places")
local garden = foundry.import("gardener:scripts.garden")
local plant = foundry.import("gardener:scripts.plant")

local person = {}

local pi = math.pi
local PASSERS = 6
local USER = 0x67617264
local config = { push = 0, config = { radius = 0.22, height = 1.7, max_slope = pi / 4, step_height = 0.35, snap_distance = 0.3,
    max_move = 1, layer = 2, mask = 1 } } -- the sandbox's figures' layer, which the player walks through

local function facing(yaw) return { x = 0, y = math.sin(yaw / 2), z = 0, w = math.cos(yaw / 2) } end

local function toward(from, to, most)
    local by = to - from
    while by > pi do by = by - 2 * pi end
    while by < -pi do by = by + 2 * pi end
    from = from + math.max(-most, math.min(most, by))
    while from > pi do from = from - 2 * pi end
    while from < -pi do from = from + 2 * pi end
    return from
end

function person.setup(state, own)
    if not state.figure or not foundry.world_contains(state.figure) then
        local first = places.stations[places.BUTT]
        local figure, why = foundry.world_create_entity()
        if not figure then own.made("the gardener", nil, why) return end
        state.figure, state.yaw = figure, first.yaw
        foundry.world_transform_set(figure, { translation = first.stand, rotation = facing(first.yaw) })
    end
    if not foundry.animator_state(state.figure, 0) then
        own.made("the gardener's animator", foundry.animator_add(state.figure, "sandbox3d:walker.set", "gardener:machine.figure"))
    end
    own.body = own.made("the gardener's body", foundry.physics3d_character_create_ex(config, foundry.world_transform_get(state.figure).translation, USER))
    if not own.body then return end
    own.drawn = own.made("the gardener to look at", foundry.render3d_instance_create_ex("sandbox3d:models.walker", {}))
    if own.drawn then foundry.render3d_instance_follow(own.drawn, state.figure) end
    own.mesh = own.made("the way to walk", foundry.nav_mesh_build("gardener:nav.garden", garden.obstacles(), 60))
    own.passers, own.grounds, own.told, own.foot, own.turn = {}, {}, {}, 0, 0
end

local function leave_for(state, own, station)
    state.station, state.busy, state.walked = station, 0, 0
    if own.walker then foundry.nav_crowd_set_target(own.crowd, own.walker, places.stations[station].stand) end
end

-- On the mesh's own tick: the gardener among the crowd, where they stand.
local function join(state, own, feet)
    if own.crowd or not own.mesh then return end
    local built = foundry.nav_mesh_state(own.mesh).state
    if built == "pending" then return end
    if built == "succeeded" then own.crowd = own.made("a crowd to walk in", foundry.nav_crowd_create(own.mesh, { max_agents = 1 + PASSERS })) end
    if own.crowd then
        own.walker = own.made("a place in the crowd", foundry.nav_crowd_add(own.crowd, { radius = 0.25, speed = 1, arrival_radius = 0.12 }, feet))
    end
    if not own.walker then own.mesh = nil return end
    if state.busy == 0 then foundry.nav_crowd_set_target(own.crowd, own.walker, places.stations[state.station].stand) end
end

-- Everybody else near, the player among them, as agents that go nowhere: the crowd then walks the
-- gardener round them.
local near = { kind = "sphere", radius = 1.6 }
local function notice(own, feet)
    local seen = {}
    for _, found in ipairs(foundry.physics3d_overlap(near, { position = { x = feet.x, y = feet.y + 0.9, z = feet.z } }, { mask = 3 })) do
        if found.user ~= USER then
            local body = foundry.physics3d_body_get_ex(found.body)
            -- Upright, and moved by somebody: a person, not a pillar.
            if body.kind == "kinematic" and body.shape.kind == "capsule" then
                local stands = body.pose.position
                stands.y = stands.y - body.shape.half_height - body.shape.radius
                seen[#seen + 1] = { body = found.body, radius = body.shape.radius, feet = stands }
            end
        end
    end
    for i = #own.passers, 1, -1 do
        local passer, still = own.passers[i], nil
        for _, one in ipairs(seen) do
            if one.body == passer.body then still, one.known = one, true end
        end
        if still then foundry.nav_crowd_place(own.crowd, passer.agent, still.feet)
        else
            foundry.nav_crowd_remove(own.crowd, passer.agent)
            own.passers[i] = own.passers[#own.passers]
            own.passers[#own.passers] = nil
        end
    end
    for _, one in ipairs(seen) do
        if not one.known and #own.passers < PASSERS then
            local agent = foundry.nav_crowd_add(own.crowd, { radius = one.radius }, one.feet)
            if agent then own.passers[#own.passers + 1] = { body = one.body, agent = agent } end
        end
    end
end

-- What the work here does when it is begun, and when it is over where they go next.
local function begin(state, own)
    state.busy = places.stations[state.station].work
    state.visits = state.visits + 1
    if own.walker then foundry.nav_crowd_clear_target(own.crowd, own.walker) end
    if state.station == places.BUTT then garden.fill() end
    if state.station == places.BENCH and state.grown >= places.grown then
        state.picked, state.grown, state.drink = state.picked + 1, 0, 0
    end
end
local function finish(state, own)
    if state.station == places.BED then
        state.drink = places.drink
        leave_for(state, own, places.BENCH)
    elseif state.station == places.BUTT then leave_for(state, own, places.BED)
    else leave_for(state, own, places.BUTT) end
end

-- Legs to the ground under them, and eyes to whoever is near: the picture's alone, so from far away
-- neither is worth its time.
local function pose(own, feet)
    local camera = foundry.render3d_camera_get()
    if not camera then return end
    local x, z = camera.position.x - feet.x, camera.position.z - feet.z
    local far = x * x + z * z
    if far > 144 then
        if own.posed then
            foundry.render3d_instance_feet(own.drawn, {}, false)
            foundry.render3d_instance_aim(own.drawn, "head", nil)
            own.posed, own.grounds = false, {}
        end
        return
    end
    own.posed = true
    if own.turn == 3 then
        foundry.render3d_instance_aim(own.drawn, "head", far < 9 and camera.position or nil)
    end
    if own.turn % 2 == 1 then return end
    local probes = foundry.render3d_instance_foot_probes(own.drawn)
    if not probes or #probes == 0 then return end
    -- One foot at a time. What is under the other is what was there two ticks ago.
    if #own.grounds ~= #probes then for i = 1, #probes do own.grounds[i] = {} end end
    own.foot = own.foot % #probes + 1
    local probe = probes[own.foot]
    local hit = foundry.physics3d_raycast_ex(probe.origin, probe.direction, probe.distance, { mask = 1 })
    own.grounds[own.foot] = hit and { hit = true, point = hit.point, normal = hit.surface_normal } or {}
    foundry.render3d_instance_feet(own.drawn, own.grounds, true)
end

-- The machine keeps what it was told, so only what changed is said.
local function tell(state, own, name, value)
    if own.told[name] == value then return end
    foundry.animator_param_set(state.figure, name, value)
    own.told[name] = value
end

function person.update(state, own, dt)
    if not own.body then return end
    local feet = foundry.world_transform_get(state.figure).translation
    join(state, own, feet)
    local call = foundry.input_action("gardener:action.call")
    if call and call.pressed and state.station ~= places.YOU then
        foundry.log_write("info", "coming")
        leave_for(state, own, places.YOU)
    end

    -- Three things that need not be done sixty times a second take turns, so that no tick pays for all:
    -- who is near, on the first of four; the feet, one on the second and one on the fourth; and the eyes.
    own.turn = own.turn % 4 + 1
    local step, wish = { x = 0, y = -3 * dt, z = 0 }, nil
    if own.walker then
        if own.turn == 1 then notice(own, feet) end
        if foundry.nav_crowd_step(own.crowd, dt) then wish = foundry.nav_crowd_wish(own.crowd, own.walker) end
        if wish then step.x, step.z = wish.displacement.x, wish.displacement.z end
    end
    feet = foundry.physics3d_character_move_ex(own.body, step).move.feet
    if own.walker then foundry.nav_crowd_place(own.crowd, own.walker, feet) end

    local speed, station = 0, places.stations[state.station]
    if state.busy == 0 then
        if wish then
            local x, z = wish.velocity.x, wish.velocity.z
            speed = math.sqrt(x * x + z * z)
            if speed > 0.05 then state.yaw = toward(state.yaw, math.atan(-x, -z), 6 * dt) end
            state.walked = state.walked + 1
            if wish.state == "arrived" then begin(state, own)
            elseif state.walked > places.patience then finish(state, own) end
        end
    else
        state.yaw = toward(state.yaw, station.yaw, 4 * dt)
        -- With no crowd there is nowhere to go, and the work here never ends.
        if state.busy > 1 then state.busy = state.busy - 1 elseif own.walker then finish(state, own) end
    end
    garden.pour(own, state.busy > 0 and state.station == places.BED)

    foundry.world_transform_set(state.figure, { translation = feet, rotation = facing(state.yaw) })
    tell(state, own, "speed", speed)
    tell(state, own, "working", state.busy > 0 and state.station ~= places.YOU and 1 or 0)
    if own.drawn and own.turn ~= 1 then pose(own, feet) end
end

return person
