-- Where things are in the garden, and how long they take. The places are the model's, which
-- `scripts/m49/make_garden.py` writes; the times are ticks, sixty to a second.

local pi = math.pi

return {
    -- What the gardener goes round: where they stand, which way they face, and for how long.
    stations = {
        { name = "butt", stand = { x = -21.85, y = 0, z = 6.2 }, yaw = pi / 2, work = 150 },
        { name = "bed", stand = { x = -20, y = 0, z = 9.1 }, yaw = 0, work = 240 },
        { name = "bench", stand = { x = -17.95, y = 0, z = 6.6 }, yaw = -pi / 2, work = 200 },
        -- By the corner's edge, where whoever called is likely to be. Only a call sends them here.
        { name = "you", stand = { x = -20, y = 0, z = 5 }, yaw = 0, work = 180 },
    },
    BUTT = 1, BED = 2, BENCH = 3, YOU = 4,

    butt_top = { x = -22.7, y = 0.95, z = 6.2 },
    plant = { x = -20, y = 0.26, z = 8.2 },
    -- Where the water leaves the can, over the plant's near side.
    can = { x = -20, y = 1.25, z = 8.4 },

    -- A plant is grown after this many ticks of growing, which it does for `drink` ticks a watering.
    grown = 720, drink = 480,
    -- How many shapes it has between a seed and a flower.
    stages = 24,

    lamp = { x = -20.95, y = 0, z = 7.55 },
    lamp_half = { x = 0.2, y = 1, z = 0.2 },
    light = { x = -20.55, y = 1.95, z = 7.55 },

    -- The barrow: along the south fence, a wait, and back.
    barrow_half = { x = 0.6, y = 0.12, z = 0.42 },
    barrow_from = -22.6, barrow_to = -17.4, barrow_z = 11,
    barrow_travel = 360, barrow_wait = 120,

    -- A tick that long after the last is a figure stuck, which then tries somewhere else.
    patience = 1200,
}
