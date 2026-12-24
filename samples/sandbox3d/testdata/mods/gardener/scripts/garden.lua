-- Everything that stands in the garden, made in `setup` and so again after a reload or a load, and the
-- wheelbarrow that crosses it.

local places = foundry.import("gardener:scripts.places")

local garden = {}

-- Straight down, for a light and for water.
local down = { x = -0.7071067811865476, y = 0, z = 0, w = 0.7071067811865476 }
local over = { x = 1, y = 0, z = 0, w = 0 }

-- Where the barrow is after `ticks`, from them alone, so a save keeps one number.
local function barrow_pose(ticks)
    local half = places.barrow_travel + places.barrow_wait
    local t = ticks % (2 * half)
    local along = math.min(1, (t % half) / places.barrow_travel)
    along = along * along * (3 - 2 * along)
    if t >= half then along = 1 - along end
    return { position = { x = places.barrow_from + (places.barrow_to - places.barrow_from) * along,
        y = places.barrow_half.y, z = places.barrow_z } }
end

function garden.light(casts)
    return { kind = "spot", color = { x = 1, y = 0.86, z = 0.66 }, intensity = 180, range = 5, inner_cone = 0.5, outer_cone = 0.9,
        position = places.light, rotation = down, source_radius = 0.04, casts_shadow = casts }
end

function garden.setup(state, own)
    local made = own.made
    own.garden = made("the garden", foundry.render3d_instance_create_ex("gardener:models.garden", {}))
    own.ground = made("the ground", foundry.physics3d_body_create_ex({ shape = { kind = "content" }, content = "gardener:models.garden.collision" }))

    own.post = made("the lamp post", foundry.render3d_instance_create_ex("sandbox3d:models.lamp", { translation = places.lamp }))
    own.post_body = made("the lamp post's body", foundry.physics3d_body_create_ex({
        shape = { kind = "box", half_extents = places.lamp_half },
        pose = { position = { x = places.lamp.x, y = places.lamp_half.y, z = places.lamp.z } }, surface = "sandbox3d:surface.metal" }))
    -- It asks to cast, and lights without a shadow when it may not.
    local lamp, why = foundry.render3d_light_create_ex(garden.light(true))
    own.casts = lamp ~= nil
    if why == "refused" or why == "limit" then
        made("the lamp's shadow", nil, why)
        lamp, why = foundry.render3d_light_create_ex(garden.light(false))
    end
    own.lamp = made("the lamp", lamp, why)

    local start = barrow_pose(state.barrow)
    own.barrow = made("the barrow's body", foundry.physics3d_body_create_ex({ kind = "kinematic",
        shape = { kind = "box", half_extents = places.barrow_half }, pose = start, surface = "sandbox3d:surface.wood" }))
    if own.barrow then
        own.tray = made("the barrow", foundry.render3d_instance_create_ex("gardener:models.barrow", { translation = start.position }))
    end

    own.water = made("the water", foundry.particles_create("gardener:effects.water", { translation = places.can, rotation = over }, 1))
    if own.water then foundry.particles_stop(own.water) end
end

function garden.roll(state, own)
    if not own.barrow then return end
    state.barrow = (state.barrow + 1) % (2 * (places.barrow_travel + places.barrow_wait))
    local pose = barrow_pose(state.barrow)
    local crushed = foundry.physics3d_body_move(own.barrow, pose)
    if crushed and #crushed > 0 then foundry.log_write("info", "mind the barrow") end
    if own.tray then foundry.render3d_instance_set_world(own.tray, { translation = pose.position }) end
end

-- Water falls and is heard while somebody waters. What is heard decides nothing.
function garden.pour(own, on)
    if own.pouring == on then return end
    own.pouring = on
    if own.water then
        if on then foundry.particles_play(own.water) else foundry.particles_stop(own.water) end
    end
    if on then
        own.pour = foundry.audio_play_ex({ sound = "gardener:sounds.water", looping = true, spatial = true, position = places.can, envelope = 0 })
        if own.pour then foundry.audio_voice_fade(own.pour, { what = "envelope", to = 1, frames = 7200 }) end
    elseif own.pour then
        foundry.audio_voice_fade(own.pour, { what = "envelope", to = 0, frames = 9600, stop = true })
        own.pour = nil
    end
end

function garden.fill()
    foundry.audio_play_ex({ sound = "gardener:sounds.fill", spatial = true, position = places.butt_top })
end

-- What the walk goes round besides the model: the lamp, and the barrow's whole way.
function garden.obstacles()
    return {
        { half_extents = places.lamp_half, pose = { position = { x = places.lamp.x, y = places.lamp_half.y, z = places.lamp.z } } },
        { half_extents = { x = (places.barrow_to - places.barrow_from) / 2 + places.barrow_half.x, y = 0.4, z = places.barrow_half.z },
          pose = { position = { x = (places.barrow_to + places.barrow_from) / 2, y = 0.4, z = places.barrow_z } } },
    }
end

return garden
