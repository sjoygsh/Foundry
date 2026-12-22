-- The sandbox's scripted encounter.
--
-- This file is a mod. Nothing about it is special-cased: the manifest names it as this
-- package's entry, the compiler turns it into a `foundry:script` asset from its path, and
-- the engine hands it exactly the `foundry` module a Tier 2 mod from anywhere else gets.
--
-- What it may do is binding 2 (`docs/design/scripting.md` §7, `saves.md` §6): read content,
-- look at the world, spawn a template, remove what it spawned, and write a component type
-- its own package declares. It cannot move an entity, draw anything, read a clock or touch
-- a file -- so *where* the beacons are and what they look like is content, and this decides
-- only when they appear and when they go, and stamps each one it lights.
--
-- **Its state and its stamps are saved with the game** (M47). The state below is what a
-- save keeps for this package, and each lit beacon's `sandbox:lit` is saved with the world.
-- So the clock is the encounter's own, counted in its state: the engine's tick starts again
-- at every launch, and a save outlives a launch.
--
-- **Edit it while the sandbox is running.** A debug build watches its content, and the copy
-- that matters is the installed one beside the executable (`zig-out/content/sandbox/`). Save
-- a change and the next tick runs it: the state below carries across, the beacons already
-- lit stay lit and stay this package's, and source that does not compile leaves the last
-- version that worked running with one warning saying so (§12).

-- Top-level evaluation is preparation: it may read content and may not change the world.
local config = foundry.content_find("sandbox:encounter.main")
local interval = foundry.record_get_i64(config, foundry.record_field_index(config, "interval"))

local lit_type = foundry.world_find_component_type("sandbox:lit")

local beacons = foundry.record_field_index(config, "beacons")
local templates = {}
local count = foundry.record_list_len(config, beacons)
for i = 0, count - 1 do
    -- Field and list indices are the ABI's, and the ABI counts from zero. Lua arrays count
    -- from one. Neither is converted behind your back.
    templates[i + 1] = foundry.record_list_get_id(config, beacons, i)
end

return {
    state_version = 2,

    -- Everything that must survive a reload, or a save, lives in the table this returns. An
    -- upvalue is rebuilt when the code is replaced; state is carried across.
    init = function()
        return { clock = 0, next = interval, lit = 0, owned = {} }
    end,

    -- Version 1 counted the engine's tick, which a save cannot keep. Its beacons and how many
    -- are lit carry across; the clock starts here.
    migrate = function(old, version)
        return { clock = 0, next = interval, lit = old.lit, owned = old.owned }
    end,

    update = function(state, step)
        state.clock = state.clock + 1
        if state.clock < state.next then return end
        state.next = state.clock + interval

        if state.lit < #templates then
            local made = foundry.world_spawn(templates[state.lit + 1])
            -- Absence is a value: a template a later package removed is `nil`, not a crash.
            if made == nil then return end
            state.lit = state.lit + 1
            state.owned[state.lit] = made
            -- A beacon is spawned unlit; this is what says which one it is and when.
            if lit_type ~= nil then
                foundry.component_set(made, lit_type, "order", state.lit)
                foundry.component_set(made, lit_type, "at", state.clock)
            end
            foundry.log_write("info", "beacon " .. tostring(state.lit) .. " lit at " .. tostring(state.clock))
        else
            -- Only what this package spawned, because that is all it is allowed to remove.
            for i = 1, state.lit do
                foundry.world_destroy_entity(state.owned[i])
                state.owned[i] = nil
            end
            state.lit = 0
            foundry.log_write("info", "beacons out at " .. tostring(state.clock))
        end
    end,
}
