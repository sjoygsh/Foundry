-- The plant in the bed: a mesh computed on a background thread from how far it has grown. The module
-- that computes it is another package's, and goes from bytes to bytes.

local places = foundry.import("gardener:scripts.places")

local plant = {}

-- Ticks between asking for a shape and seeing it, however long the thread takes.
local WAIT = 20

function plant.stage(state)
    return math.floor(state.grown * places.stages / places.grown)
end

-- After a start, a reload or a load, from the growth that was saved.
function plant.setup(state, own)
    own.leaf = own.made("the plant's material", foundry.runtime_material_create({
        shading = "foundry:shading.lit", roughness = 0.75, flags = { double_sided = true },
    }))
    own.job, own.asked, own.shown = nil, nil, nil
end

local function show(own, bytes)
    local vertices, corners = string.unpack("<I4I4", bytes)
    if not vertices then return end
    local at = 9
    local function take(size)
        local part = string.sub(bytes, at, at + size - 1)
        at = at + size
        return part
    end
    local desc = {
        positions = take(vertices * 12), normals = take(vertices * 12), colors = take(vertices * 16),
        indices = take(corners * 4),
    }
    if own.stem then foundry.runtime_mesh_update(own.stem, desc) return end
    own.stem = own.made("the plant's mesh", foundry.runtime_mesh_create(desc))
    if own.stem then
        own.plant = own.made("the plant", foundry.render3d_instance_create_mesh(own.stem, { own.leaf }, { translation = places.plant }))
    end
end

function plant.update(state, own)
    if state.drink > 0 and state.grown < places.grown then
        state.drink = state.drink - 1
        state.grown = state.grown + 1
    end
    if not own.leaf or own.no_plant then return end

    if own.job then
        local status, bytes = foundry.job_poll(own.job)
        if status == "pending" then return end
        foundry.job_release(own.job)
        own.job = nil
        if status == "succeeded" then
            show(own, bytes)
            own.shown = own.asked
            own.no_plant = not own.plant
        else
            -- It stays the shape it was until it has grown to the next.
            own.made("a new shape for the plant", nil, bytes)
        end
    end
    -- One at a time, and always for the newest stage.
    local wanted = state.picked * 100 + plant.stage(state)
    if own.asked ~= wanted then
        if own.again and own.again > 0 then own.again = own.again - 1 return end
        local request = string.pack("<fI4", plant.stage(state) / places.stages, state.picked)
        local job, why = foundry.job_start("plants:scripts.shape", request, WAIT)
        if job then
            own.job, own.asked = job, wanted
        else
            -- No room for a job. What a reload let go of may hold it for a few ticks, so ask again.
            if not own.again then own.made("a shape for the plant", nil, why) end
            own.again = WAIT
        end
    end
end

return plant
