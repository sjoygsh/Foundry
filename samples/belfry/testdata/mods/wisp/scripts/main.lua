-- `wisp`, a mod in Lua alone (`docs/design/second3d.md` §11): a light that goes ahead of the keeper toward the
-- nearest weight still lying about, and a panel that says how far it is.
--
-- It reads the belfry by the components the belfry publishes, and changes nothing in it.

local WORDS = "wisp:words"
local PLAYING, LYING = 1, 0
-- A weight higher or lower than this is on another floor.
local FLOOR = 3

-- A record's place, or a component's.
local function place(record, name)
    local at = foundry.record_nested(record, foundry.record_field_index(record, name))
    return {
        x = foundry.record_get_f32(at, foundry.record_field_index(at, "x")),
        y = foundry.record_get_f32(at, foundry.record_field_index(at, "y")),
        z = foundry.record_get_f32(at, foundry.record_field_index(at, "z")),
    }
end
local function apart(a, b)
    local x, y, z = a.x - b.x, a.y - b.y, a.z - b.z
    return math.sqrt(x * x + y * y + z * z)
end

local habits = foundry.content_find("wisp:habits.main")
local function number(record, name) return foundry.record_get_f32(record, foundry.record_field_index(record, name)) end
local ahead, height, ease = number(habits, "ahead"), number(habits, "height"), number(habits, "ease")
local intensity, range = number(habits, "intensity"), number(habits, "range")
local tint = foundry.record_nested(habits, foundry.record_field_index(habits, "color"))
local color = { x = number(tint, "r"), y = number(tint, "g"), z = number(tint, "b") }

-- Every entity with a component of the type, as records.
local function each(name, visit)
    local kind = foundry.world_find_component_type(name)
    if not kind then return end
    local entity, at = foundry.world_query_next(foundry.world_query_begin({ kind }))
    while entity do
        visit(entity, kind)
        entity, at = foundry.world_query_next(at)
    end
end

-- Where the keeper is and the nearest weight that lies, or nil while no game is played. Two as near as
-- each other are told apart by slot, since the order of entities is nobody's promise.
local function look()
    local playing, keeper, best = false, nil, nil
    each("belfry:rules_state", function(e, kind) playing = foundry.component_get(e, kind, "phase") == PLAYING end)
    if not playing then return nil end
    each("belfry:keeper_state", function(e, kind) keeper = place(foundry.world_read_component(e, kind), "feet") end)
    if not keeper then return nil end
    each("belfry:weight_state", function(e, kind)
        if foundry.component_get(e, kind, "place") ~= LYING then return end
        local feet, slot = place(foundry.world_read_component(e, kind), "feet"), foundry.component_get(e, kind, "slot")
        local far = apart(feet, keeper)
        if not best or far < best.far or (far == best.far and slot < best.slot) then best = { feet = feet, far = far, slot = slot } end
    end)
    return keeper, best
end

local function light(at, on, casts)
    return { kind = "point", color = color, intensity = on and intensity or 0, range = range, source_radius = 0.05,
        position = at, rotation = { x = 0, y = 0, z = 0, w = 1 }, casts_shadow = casts and on }
end

-- Eight faces, each with corners of its own.
local function mesh()
    local r, positions, normals, indices = 0.07, {}, {}, {}
    local n = 1 / math.sqrt(3)
    for _, sx in ipairs({ 1, -1 }) do for _, sy in ipairs({ 1, -1 }) do for _, sz in ipairs({ 1, -1 }) do
        local first = #positions
        local corners = { string.pack("<fff", sx * r, 0, 0), string.pack("<fff", 0, sy * r, 0), string.pack("<fff", 0, 0, sz * r) }
        -- Turned the other way where an odd number of signs is negative.
        if sx * sy * sz < 0 then corners[2], corners[3] = corners[3], corners[2] end
        for i = 1, 3 do
            positions[first + i] = corners[i]
            normals[first + i] = string.pack("<fff", sx * n, sy * n, sz * n)
            indices[first + i] = string.pack("<I4", first + i - 1)
        end
    end end end
    return { positions = table.concat(positions), normals = table.concat(normals), indices = table.concat(indices) }
end

return {
    state_version = 1,
    init = function() return { awake = true } end,

    setup = function(state, own)
        local at = state.at or { x = 0, y = -50, z = 0 }
        -- It asks for a shadow, and lights the way without one.
        local lamp, why = foundry.render3d_light_create_ex(light(at, true, true))
        own.casts = lamp ~= nil
        if why == "refused" or why == "limit" then
            foundry.log_write("info", "no shadow for the wisp (" .. why .. "), so it lights without one")
            lamp = foundry.render3d_light_create_ex(light(at, true, false))
        end
        own.lamp = lamp
        local glow = foundry.runtime_material_create({ shading = "foundry:shading.lit", emissive = { color.x, color.y, color.z }, emissive_strength = 40 })
        local shape = foundry.runtime_mesh_create(mesh())
        if glow and shape then own.body = foundry.render3d_instance_create_mesh(shape, { glow }, { translation = at }) end
    end,

    update = function(state, step, own)
        for _, message in ipairs(step.messages) do
            if message.name == "awake" then state.awake = message.value end
        end
        local keeper, nearest = look()
        if not keeper then return end
        state.near = nearest and { metres = math.floor(nearest.far + 0.5), up = nearest.feet.y - keeper.y } or nil

        local on = state.awake and nearest ~= nil
        if on then
            -- Ahead of the keeper on the straight line, and over the weight once they are by it.
            local part = math.min(1, ahead / math.max(nearest.far, 0.001))
            local goal = {
                x = keeper.x + (nearest.feet.x - keeper.x) * part,
                y = keeper.y + (nearest.feet.y - keeper.y) * part + height,
                z = keeper.z + (nearest.feet.z - keeper.z) * part,
            }
            local at = state.at or goal
            state.at = { x = at.x + (goal.x - at.x) * ease, y = at.y + (goal.y - at.y) * ease, z = at.z + (goal.z - at.z) * ease }
        end
        local at = state.at or keeper
        if own.lamp and (on or own.lit ~= on) then foundry.render3d_light_set_ex(own.lamp, light(at, on, own.casts)) end
        if own.body then
            if own.lit ~= on then foundry.render3d_instance_set_visible(own.body, on) end
            if on then foundry.render3d_instance_set_world(own.body, { translation = at }) end
        end
        own.lit = on
    end,

    frame = function(state, frame, own, view)
        local function words(key, args) return foundry.string_format(WORDS, key, args) or key end
        foundry.ui_begin_panel("wisp", { x = 16, y = frame.extent.y - 136, w = 340, h = 120 })
        foundry.ui_label(words("title"))
        if not state.awake then foundry.ui_label(words("asleep"))
        elseif state.near then
            local floor = state.near.up > FLOOR and "up" or state.near.up < -FLOOR and "down" or "same"
            foundry.ui_label(words("near", { floor = floor, metres = state.near.metres }))
        else foundry.ui_label(words("none")) end
        if foundry.ui_button(words(state.awake and "rest" or "wake")) then foundry.send("awake", not state.awake) end
        foundry.ui_end_panel()
    end,
}
