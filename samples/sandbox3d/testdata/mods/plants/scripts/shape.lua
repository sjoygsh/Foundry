-- The shape of a plant, from how far it has grown (`docs/design/lua-3d.md` §1).
--
-- **Bytes in, bytes out, and nothing else.** This file imports nothing and never names `foundry`, so
-- it can be called directly or named as a background job. The same bytes always give the same plant.
--
-- In, little-endian: `<fI4`
--   f   how far it has grown, 0 to 1
--   I4  which plant: another number leans, turns and leafs another way
-- Out: `<I4I4`, how many vertices and how many indices, and then, one array after another,
--   3f positions, in metres from where the stem leaves the soil
--   3f normals, 4f colours, 3 to a triangle I4 indices, from 0
--
-- A mod reaches it by naming `plants:content` in its manifest's `requires`, and then
--   local shape = foundry.import("plants:scripts.shape")

local pack, sin, cos, pi = string.pack, math.sin, math.cos, math.pi

local RINGS, SIDES, LEAVES = 9, 6, 11

return function(request)
    local grown, seed = string.unpack("<fI4", request)
    if not grown or not (grown >= 0 and grown <= 1) then return "" end

    local positions, normals, colors, indices = {}, {}, {}, {}
    local count, corners = 0, 0
    local function vertex(x, y, z, nx, ny, nz, color)
        count = count + 1
        positions[count] = pack("<fff", x, y, z)
        normals[count] = pack("<fff", nx, ny, nz)
        colors[count] = color
    end
    local function triangle(a, b, c)
        corners = corners + 1
        indices[corners] = pack("<I4I4I4", a, b, c)
    end

    -- A number from 0 to 1 that depends on the plant and on `n`, and on nothing else.
    local function chance(n)
        local v = sin((seed % 4096) * 12.9898 + n * 78.233) * 43758.5453
        return v - math.floor(v)
    end

    local tall = 0.08 + 0.92 * grown
    local lean, way = 0.05 + 0.13 * chance(1), 2 * pi * chance(2)
    local lean_x, lean_z = lean * cos(way), lean * sin(way)
    -- Where the stem is, `t` of the way up it.
    local function stem(t)
        return lean_x * t * t * tall * 2, t * tall, lean_z * t * t * tall * 2
    end

    local thick = 0.006 + 0.016 * grown
    local bark = pack("<ffff", 0.16, 0.30, 0.09, 1)
    for ring = 0, RINGS - 1 do
        local t = ring / (RINGS - 1)
        local x, y, z = stem(t)
        local r = thick * (1 - 0.75 * t)
        for side = 0, SIDES - 1 do
            local a = 2 * pi * side / SIDES
            local c, s = cos(a), sin(a)
            vertex(x + r * c, y, z - r * s, c, 0, -s, bark)
            if ring > 0 then
                local here, beside = (ring - 1) * SIDES + side, (ring - 1) * SIDES + (side + 1) % SIDES
                triangle(here, beside, beside + SIDES)
                triangle(here, beside + SIDES, here + SIDES)
            end
        end
    end

    -- Leaves open from the bottom up, each a fold down its middle, turned a golden angle from the last.
    for leaf = 1, LEAVES do
        local t = 0.12 + 0.8 * leaf / LEAVES
        local open = math.max(0, math.min(1, (grown * 1.25 - t) * 4))
        if open > 0 then
            local x, y, z = stem(t)
            local a = 2.39996 * leaf + 2 * pi * chance(3)
            local c, s = cos(a), -sin(a)
            local long = open * (0.30 - 0.17 * t) * (0.8 + 0.4 * chance(leaf + 3)) * (0.4 + 0.6 * grown)
            local wide, droop = long * 0.28, 0.35 + 0.5 * chance(leaf + 30)
            local green = 0.85 + 0.3 * chance(leaf + 60)
            local color = pack("<ffff", 0.13 * green, 0.42 * green, 0.08 * green, 1)
            local first = count
            -- Along the leaf: where it leaves the stem, its widest, and its tip, which hangs.
            local mid_x, mid_y, mid_z = x + c * long * 0.5, y + long * 0.25, z + s * long * 0.5
            local tip_x, tip_y, tip_z = x + c * long, y + long * (0.25 - droop * 0.5), z + s * long
            local up = 0.96
            vertex(x, y, z, 0, 1, 0, color)
            vertex(mid_x, mid_y, mid_z, -0.28 * c, up, -0.28 * s, color)
            vertex(mid_x - s * wide, mid_y + wide * 0.4, mid_z + c * wide, 0.28 * s, up, -0.28 * c, color)
            vertex(mid_x + s * wide, mid_y + wide * 0.4, mid_z - c * wide, -0.28 * s, up, 0.28 * c, color)
            vertex(tip_x, tip_y, tip_z, 0.28 * c, up, 0.28 * s, color)
            triangle(first, first + 2, first + 1)
            triangle(first, first + 1, first + 3)
            triangle(first + 2, first + 4, first + 1)
            triangle(first + 1, first + 4, first + 3)
        end
    end

    -- A flower at the top, once it is nearly grown.
    local bloom = math.max(0, (grown - 0.8) * 5)
    if bloom > 0 then
        local x, y, z = stem(1)
        local petal, heart = pack("<ffff", 0.95, 0.45, 0.08, 1), pack("<ffff", 0.35, 0.12, 0.03, 1)
        local r = 0.10 * bloom
        for i = 0, 7 do
            local a = 2 * pi * i / 8
            local c, s = cos(a), -sin(a)
            local first = count
            vertex(x, y, z, 0, 1, 0, heart)
            vertex(x + r * cos(a - 0.3), y + 0.3 * r, z - r * sin(a - 0.3), -0.28 * c, 0.96, -0.28 * s, petal)
            vertex(x + r * cos(a + 0.3), y + 0.3 * r, z - r * sin(a + 0.3), -0.28 * c, 0.96, -0.28 * s, petal)
            triangle(first, first + 1, first + 2)
        end
    end

    return table.concat({
        pack("<I4I4", count, corners * 3),
        table.concat(positions), table.concat(normals), table.concat(colors), table.concat(indices),
    })
end
