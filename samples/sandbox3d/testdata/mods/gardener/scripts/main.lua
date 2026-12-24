-- `gardener`, a mod in Lua alone (`docs/design/lua-3d.md` §1): somebody who waters a plant that grows,
-- a wheelbarrow that carries you, and a panel that asks before it touches anything of yours.
--
-- **Edit any of these files while the sandbox runs.** The copy that matters is the installed one, in
-- `content/gardener/scripts` or `content/plants/scripts` beside the executable. Save, and the next
-- tick runs all of it anew: the state below carries across and `setup` makes the garden again. A file
-- that does not compile changes nothing, and the log says why.
--
-- This file ties the others together: `places` says where things are, `garden` makes them, `plant`
-- grows, `person` walks and works, and `panel` is the frame's half.

local places = foundry.import("gardener:scripts.places")
local garden = foundry.import("gardener:scripts.garden")
local plant = foundry.import("gardener:scripts.plant")
local person = foundry.import("gardener:scripts.person")
local panel = foundry.import("gardener:scripts.panel")

return {
    state_version = 1,

    -- What a save keeps. Everything else is made again from it.
    init = function()
        return {
            station = places.BUTT, busy = places.stations[places.BUTT].work, walked = 0, visits = 0, yaw = 0,
            grown = 60, drink = 0, picked = 0, barrow = 0,
        }
    end,

    setup = function(state, own)
        own.left_out = 0
        -- A thing the player's limits leave no room for is left out, counted and said once.
        own.made = function(what, thing, why)
            if thing then return thing end
            own.left_out = own.left_out + 1
            if own.left_out <= 4 then foundry.log_write("info", "left out " .. what .. " (" .. tostring(why) .. ")") end
            return nil
        end
        garden.setup(state, own)
        plant.setup(state, own)
        person.setup(state, own)
        foundry.input_context_set("gardener:context.garden", true)
        foundry.log_write("info", "the garden is made, " .. own.left_out .. " things left out; " .. state.visits .. " visits so far")
    end,

    update = function(state, step, own)
        garden.roll(state, own)
        plant.update(state, own)
        person.update(state, own, step.delta_ns / 1000000000)
    end,

    frame = panel.frame,
}
