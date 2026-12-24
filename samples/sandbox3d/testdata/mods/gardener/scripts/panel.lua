-- The panel: what the gardener is doing, what the player allowed, and a button for each thing they
-- allowed. This is the frame's half, which reads the simulation and changes none of it.

local places = foundry.import("gardener:scripts.places")
local garden = foundry.import("gardener:scripts.garden")

local WORDS = "gardener:words"
local grants = { "camera", "pointer", "look", "music", "mix", "shadows", "input_contexts", "bindings", "rumble", "audio_outputs", "language" }
-- The buttons, in the layout's order, and which have two faces.
local buttons = { "camera", "look", "mix", "pointer", "shadows", "input_contexts", "music", "rumble", "bindings", "audio_outputs", "language" }
local faces = { camera = true, look = true, mix = true, pointer = true, shadows = true, input_contexts = true }

local function words(key, args) return foundry.string_format(WORDS, key, args) or key end

-- What to tell the player about an answer. A refusal is one of two things, and the grant tells them apart.
local function words_for(ok, why, grant)
    if ok then return "done" end
    if why == "refused" then return foundry.mod_granted(grant) and "held" or "refused" end
    if why == "limit" then return "limit" end
    if why == "already_exists" then return "taken" end
    return "missing"
end

-- Takes a hold for a switch, or gives it back. What it changed ends with it.
local function switch(view, grant)
    if view.on[grant] then
        foundry.mod_hold_release(grant)
        view.on[grant] = nil
        return true, nil, false
    end
    local ok, why = foundry.mod_hold_acquire(grant)
    view.on[grant] = ok and true or nil
    return ok, why, ok
end

local function stand_still(view, on)
    local ok, why = foundry.input_context_set("sandbox3d:context.play", not on)
    if ok then view.on.input_contexts = on or nil end
    return ok, why
end

-- The label of the key that calls, as the player's own keyboard has it.
local function call_key()
    local binding = foundry.input_action_binding("gardener:action.call", 0)
    if not binding then return "?", nil end
    local name = string.sub(binding.source, 5)
    local key = foundry.input_key_from_name(name)
    return key and foundry.input_key_label(key) or name, name
end

local press = {}

function press.camera(view)
    local ok, why, on = switch(view, "camera")
    if on then view.orbit = 0 end
    -- Nobody should steer a body they cannot see.
    if foundry.mod_granted("input_contexts") then stand_still(view, view.on.camera) end
    return ok, why
end
function press.look(view)
    local ok, why, on = switch(view, "look")
    if on then return foundry.frame_tone_set("gardener:tones.evening") end
    return ok, why
end
function press.mix(view)
    local ok, why, on = switch(view, "mix")
    if on then return foundry.audio_effect_set("sandbox3d:bus.world", 0, "gardener:fx.soil", 24000) end
    return ok, why
end
function press.pointer(view)
    local ok, why, on = switch(view, "pointer")
    if on then return foundry.pointer_capture_set(false) end
    return ok, why
end
function press.shadows(view, own)
    if not own.lamp then return nil, "missing" end
    local casts = not view.casts
    local ok, why = foundry.render3d_light_set_ex(own.lamp, garden.light(casts))
    if ok then view.casts = casts end
    return ok, why
end
function press.input_contexts(view) return stand_still(view, not view.on.input_contexts) end
function press.music(view)
    local ok, why = foundry.mod_hold_acquire("music")
    if not ok then return ok, why end
    view.notes = 3 -- seconds, and then the music is the game's again
    return foundry.music_stinger("gardener:music.done")
end
function press.rumble()
    local why = "not_found"
    for slot = 0, foundry.input_gamepad_slots() - 1 do
        local ok, said = foundry.input_rumble(slot, 0.4, 0.7, 400)
        if ok then return ok end
        why = said
        if why ~= "not_found" then break end
    end
    return nil, why
end
function press.bindings()
    local _, name = call_key()
    return foundry.input_binding_set("gardener:action.call", { { source = name == "v" and "key.z" or "key.v" } })
end
function press.audio_outputs(view)
    local count, chosen = foundry.audio_output_count()
    if not count then return nil, chosen end
    chosen = chosen and chosen + 1 or 0
    if chosen >= count then chosen = nil end
    local ok, why = foundry.audio_output_choose(chosen)
    if not ok then return nil, why end
    -- The player's own name for it: shown, and kept nowhere else.
    view.speaker = chosen and foundry.audio_output_name(chosen) or nil
    view.note = view.speaker and "speaker" or "speaker_any"
    return true
end
function press.language()
    return foundry.locale_choose(foundry.locale_current() == "pl" and "en" or "pl")
end

-- The garden, from slowly round it. The host may take the camera back, and this is how a mod learns.
local function hold_camera(view, delta)
    if not view.on.camera then return end
    view.orbit = view.orbit + delta * 0.15
    local target = { x = -20, y = 0.7, z = 8 }
    local at = { x = target.x + 3.4 * math.sin(view.orbit), y = 2.7, z = target.z + 3.4 * math.cos(view.orbit) }
    local x, y, z = target.x - at.x, target.y - at.y, target.z - at.z
    local yaw, pitch = math.atan(-x, -z) / 2, math.atan(y, math.sqrt(x * x + z * z)) / 2
    local ok = foundry.render3d_camera_set({ position = at, fov_y = 1, near = 0.05, far = 200, width = 0, height = 0,
        rotation = { x = math.cos(yaw) * math.sin(pitch), y = math.sin(yaw) * math.cos(pitch),
            z = -math.sin(yaw) * math.sin(pitch), w = math.cos(yaw) * math.cos(pitch) } })
    if not ok then
        view.on.camera = nil
        if view.on.input_contexts then stand_still(view, false) end
    end
end

-- What was granted, put into words once a language.
local function allowances(view)
    local language = foundry.locale_current() or ""
    if view.allowed_in == language then return view.allowed end
    local list = {}
    for _, grant in ipairs(grants) do
        if view.granted[grant] then list[#list + 1] = words(grant .. "_grant") end
    end
    view.allowed_in = language
    view.allowed = #list > 0 and words("granted", { list = table.concat(list, ", ") }) or words("nothing")
    return view.allowed
end

local panel = {}

function panel.frame(state, frame, own, view)
    if not view.on then
        view.on, view.granted, view.casts = {}, {}, own.casts
        for _, grant in ipairs(grants) do view.granted[grant] = foundry.mod_granted(grant) end
        local screen, why = foundry.ui_screen_open("gardener:layouts.panel")
        view.screen = screen
        if not screen then foundry.log_write("info", "left out the panel (" .. tostring(why) .. ")") end
    end
    hold_camera(view, frame.delta)
    if view.notes then
        view.notes = view.notes - frame.delta
        if view.notes <= 0 then
            foundry.mod_hold_release("music")
            view.notes = nil
        end
    end

    local screen = view.screen
    if not screen then return end
    if not foundry.ui_screen_begin(screen) then return end
    local where = places.stations[state.station].name
    foundry.ui_screen_text(screen, "doing", nil, own.body
        and words("doing", { busy = state.busy > 0 and "yes" or "no", where = where, picked = state.picked }) or words("away"))
    foundry.ui_screen_value(screen, "plant", nil, state.grown / places.grown)
    foundry.ui_screen_text(screen, "granted", nil, allowances(view))
    foundry.ui_screen_visible(screen, "left_out", own.left_out > 0)
    foundry.ui_screen_text(screen, "left_out", nil, words("left_out", { count = own.left_out }))
    for _, name in ipairs(buttons) do
        foundry.ui_screen_visible(screen, name, view.granted[name])
        if faces[name] then
            local on = view.on[name]
            if name == "shadows" then on = view.casts end
            foundry.ui_screen_text(screen, name, nil, words(name, { on = on and "yes" or "no" }))
        end
    end
    foundry.ui_screen_text(screen, "bindings", nil, words("bindings", { key = (call_key()) }))
    foundry.ui_screen_visible(screen, "note", view.note ~= nil)
    foundry.ui_screen_text(screen, "note", nil, view.note and words(view.note, { name = view.speaker or "" }) or "")
    if not foundry.ui_screen_run(screen) then return end

    for _, name in ipairs(buttons) do
        if view.granted[name] and foundry.ui_screen_clicked(screen, name) then
            view.note = nil
            local ok, why = press[name](view, own)
            view.note = view.note or words_for(ok, why, name)
            foundry.log_write("info", name .. ": " .. view.note)
            break
        end
    end
end

return panel
