#!/usr/bin/env python3
"""The belfry's figures: the keeper, a sexton and a crab (`docs/design/second3d.md` §3). No downloads;
deterministic glTF 2.0.

    make_keeper.py            writes samples/belfry/content/models/{keeper,sexton,crab}.{gltf,bin}
    make_keeper.py --check    compares them byte for byte and writes nothing

The keeper is 1.75 m, on the 19 joints M24's walker has, by the same names. It is seen from behind, so
its cap, scarf, coat, satchel and boots are each a material of their own. The clips are
`keeper_clips.py`'s. A sexton is the same skeleton under a hooded robe, with a lamp skinned to its right
hand. A crab has no skeleton.
"""
import argparse
import json
import math
from pathlib import Path
import struct
import sys

sys.dont_write_bytecode = True
sys.path.insert(0, str(Path(__file__).resolve().parent))
import keeper_clips as kc  # noqa: E402

OUT = Path(__file__).resolve().parents[2]/"samples/belfry/content/models"
NAMES = [name for name, _, _ in kc.JOINTS]
REST = [p for _, _, p in kc.JOINTS]
J = {name: i for i, name in enumerate(NAMES)}


def ramp(lo, hi, x):
    t = min(1, max(0, (x-lo)/(hi-lo)))
    return t*t*(3-2*t)


class Shape:
    """Triangles by material. `weigh` gives a vertex's joints from its place, or is a joint's name."""

    def __init__(self):
        self.parts = {}

    def part(self, material):
        return self.parts.setdefault(material, ([], [], [], []))

    def surface(self, material, points, normals, faces, weigh, place=lambda p: p, turn=lambda n: n):
        positions, all_normals, weights, indices = self.part(material)
        base = len(positions)
        positions.extend(place(p) for p in points)
        all_normals.extend(turn(n) for n in normals)
        weights.extend(({weigh: 1} if isinstance(weigh, str) else weigh(p)) if weigh else {} for p in points)
        for a, b, c in faces:
            # Wound to face the way its normals do.
            facing = kc.cross(kc.sub(points[b], points[a]), kc.sub(points[c], points[a]))
            if kc.length(facing) < 1e-10:
                continue
            out = kc.add(kc.add(normals[a], normals[b]), normals[c])
            indices.extend((base+a, base+b, base+c) if kc.dot(facing, out) > 0 else (base+a, base+c, base+b))

    def box(self, material, centre, half, weigh=None, **where):
        points, normals, faces = [], [], []
        for axis in range(3):
            for sign in (-1, 1):
                n = tuple(sign if k == axis else 0 for k in range(3))
                u, v = (axis+1) % 3, (axis+2) % 3
                base = len(points)
                for su, sv in ((-1, -1), (1, -1), (1, 1), (-1, 1)):
                    p = list(centre)
                    p[axis] += sign*half[axis]
                    p[u] += su*half[u]
                    p[v] += sv*half[v]
                    points.append(tuple(p))
                    normals.append(n)
                faces += [(base, base+1, base+2), (base, base+2, base+3)]
        self.surface(material, points, normals, faces, weigh, **where)

    def loft(self, material, rings, weigh=None, sides=12, u=(1, 0, 0), v=(0, 0, 1), caps=(True, True), **where):
        """A tube through `(centre, half width along u, half width along v)`, smooth round and capped."""
        points, normals, faces = [], [], []
        for i, (c, ru, rv) in enumerate(rings):
            before, after = rings[max(0, i-1)], rings[min(len(rings)-1, i+1)]
            run = kc.sub(after[0], before[0])
            rise = kc.length(run) or 1
            along = kc.scale(run, 1/rise)
            narrowing = ((before[1]+before[2])-(after[1]+after[2]))/2/rise
            for k in range(sides):
                a = 2*math.pi*k/sides
                points.append(kc.add(c, kc.add(kc.scale(u, ru*math.cos(a)), kc.scale(v, rv*math.sin(a)))))
                round_ = kc.unit(kc.add(kc.scale(u, math.cos(a)/ru), kc.scale(v, math.sin(a)/rv)))
                normals.append(kc.unit(kc.add(round_, kc.scale(along, narrowing))))
        for i in range(len(rings)-1):
            for k in range(sides):
                a, b = i*sides+k, i*sides+(k+1) % sides
                faces += [(a, b, b+sides), (a, b+sides, a+sides)]
        for end, wanted in ((0, caps[0]), (len(rings)-1, caps[1])):
            if not wanted:
                continue
            other = rings[1] if end == 0 else rings[-2]
            n = kc.unit(kc.sub(rings[end][0], other[0]))
            base = len(points)
            points.append(rings[end][0])
            normals.append(n)
            for k in range(sides):
                points.append(points[end*sides+k])
                normals.append(n)
            faces += [(base, base+1+k, base+1+(k+1) % sides) for k in range(sides)]
        self.surface(material, points, normals, faces, weigh, **where)


def level(y, rx, rz, x=0, z=0):
    return ((x, y, z), rx, rz)


def blend(*pairs):
    """Weights that add up to 1, without the ones that are nothing."""
    kept = {name: w for name, w in pairs if w > 1e-4}
    total = sum(kept.values())
    return {name: w/total for name, w in kept.items()}


def trunk(skirt):
    """A coat or robe: the spine above the belt, and below it a skirt that goes part way with the legs."""
    def weigh(p):
        x, y, _ = p
        if y > .92:
            chest, neck = ramp(1.12, 1.32, y), ramp(1.46, 1.54, y)
            waist = ramp(.92, 1.10, y)
            return blend(("pelvis", 1-waist), ("spine", waist*(1-chest)), ("chest", chest*(1-neck)), ("neck", neck))
        legs = skirt*ramp(.92, .66, y) if y < .92 else 0
        right = ramp(-.10, .10, x)
        shin = .55*ramp(.55, .30, y)
        return blend(("pelvis", 1-legs), ("hip.L", legs*(1-right)*(1-shin)), ("hip.R", legs*right*(1-shin)),
                     ("knee.L", legs*(1-right)*shin), ("knee.R", legs*right*shin))
    return weigh


def ramp_down(edge, spread, y):
    return ramp(edge+spread, edge-spread, y)


def arm(side):
    s = "L" if side < 0 else "R"

    def weigh(p):
        elbow, wrist = ramp_down(1.12, .05, p[1]), ramp_down(.86, .025, p[1])
        chest = .5*ramp(1.38, 1.46, p[1])
        return blend(("chest", chest), ("shoulder."+s, (1-chest)*(1-elbow)), ("elbow."+s, elbow*(1-wrist)), ("wrist."+s, elbow*wrist))
    return weigh


def leg(side):
    s = "L" if side < 0 else "R"

    def weigh(p):
        knee, foot = ramp_down(.49, .06, p[1]), ramp_down(.10, .03, p[1])
        return blend(("hip."+s, 1-knee), ("knee."+s, knee*(1-foot)), ("foot."+s, knee*foot))
    return weigh


def limbs(shape, sleeve, trousers, boots, skin, wide):
    for side in (-1, 1):
        s = "L" if side < 0 else "R"
        shape.loft(sleeve, [level(y, r*wide, r*wide, side*x) for y, x, r in (
            (1.455, .185, .045), (1.42, .205, .068), (1.27, .225, .060), (1.12, .24, .056), (.99, .246, .054), (.875, .25, .056))], arm(side), 10)
        # A mitten: the palm is the face toward the thigh, where the set's grip is.
        shape.box(skin, (side*.25, .785, -.004), (.024, .065, .040), "wrist."+s)
        shape.box(skin, (side*.243, .82, -.050), (.016, .034, .014), "wrist."+s)
        shape.loft(trousers, [level(y, r, r, side*.10) for y, r in ((.90, .088), (.70, .080), (.49, .066), (.30, .064))], leg(side), 10)
        shape.loft(boots, [level(y, r, r*1.08, side*.10) for y, r in ((.36, .080), (.32, .076), (.14, .062), (.07, .062))], leg(side), 10)
        shape.box(boots, (side*.10, .036, -.045), (.052, .036, .125), "foot."+s)


def keeper():
    s = Shape()
    limbs(s, "Coat", "Trousers", "Leather", "Skin", 1)
    s.loft("Coat", [level(.60, .235, .205, z=.012), level(.76, .208, .172, z=.008), level(.92, .176, .132), level(1.12, .186, .130),
                    level(1.32, .205, .132), level(1.42, .185, .112), level(1.49, .085, .078)], trunk(.62), 16)
    s.loft("Leather", [level(.935, .184, .140), level(.985, .186, .140)], trunk(.62), 16)
    s.loft("Skin", [level(1.48, .056, .058), level(1.54, .060, .066, z=-.006), level(1.58, .086, .098, z=-.012),
                    level(1.65, .094, .106, z=-.010), level(1.70, .088, .098, z=-.006)], lambda p: {"neck": 1} if p[1] < 1.55 else {"head": 1}, 12)
    # What shows from behind: the cap, the scarf with its tail down the back, and the satchel.
    s.loft("Cloth", [level(1.662, .104, .116, z=-.004), level(1.70, .108, .120, z=-.002), level(1.735, .092, .102), level(1.75, .040, .046)], "head", 12)
    s.box("Cloth", (0, 1.668, -.135), (.070, .008, .048), "head")
    s.loft("Cloth", [level(1.455, .096, .092), level(1.485, .108, .102), level(1.525, .084, .086)], "chest", 12)
    s.box("Cloth", (-.055, 1.355, .146), (.034, .110, .010), "chest")
    s.box("Leather", (.212, .80, .085), (.045, .095, .115), "pelvis")
    s.box("Leather", (.232, .845, .085), (.032, .055, .120), "pelvis")
    for side, z in ((1, .142), (-1, -.142)):
        s.loft("Leather", [((-.120, 1.445, side*.085), .024, .010), ((-.070, 1.34, z), .024, .010), ((.040, 1.12, z*.985), .024, .010),
                           ((.150, .90, z*.80), .024, .010)], trunk(.62), 6)
    return s, {
        "Coat": ([.055, .11, .17, 1], .85), "Trousers": ([.13, .115, .10, 1], .9), "Leather": ([.21, .105, .05, 1], .6),
        "Skin": ([.60, .38, .27, 1], .7), "Cloth": ([.62, .13, .07, 1], .8),
    }


def sexton():
    s = Shape()
    limbs(s, "Robe", "Robe", "Boots", "Skin", 1.28)
    s.loft("Robe", [level(.13, .27, .25), level(.45, .235, .20), level(.92, .185, .140), level(1.12, .190, .134),
                    level(1.32, .212, .138), level(1.42, .200, .120), level(1.50, .090, .085)], trunk(.85), 16)
    # The hood comes to a point behind, and there is only dark in it.
    s.loft("Robe", [level(1.44, .150, .135, z=.01), level(1.56, .132, .145, z=.005), level(1.68, .128, .148, z=.005), level(1.77, .092, .112, z=.03),
                    level(1.83, .030, .040, z=.075)], lambda p: blend(("chest", ramp(1.56, 1.46, p[1]) if p[1] < 1.56 else 0), ("head", ramp(1.44, 1.56, p[1]))), 14)
    s.loft("Shadow", [((0, 1.615, -.10), .086, .108), ((0, 1.612, -.150), .080, .100), ((0, 1.61, -.156), .040, .055)], "head", 12, v=(0, 1, 0))
    s.loft("Rope", [level(.93, .194, .150), level(.965, .196, .150)], trunk(.85), 16)
    # The lamp hangs plumb from the hand as `sexton_idle` holds it, so it is built there and carried back.
    held = kc.hand(1, *kc.LAMP_HAND)
    wrist = kc.sub(kc.LAMP_PALM, kc.rotate(held, kc.GRIP[1]))

    def place(p):
        return kc.add(REST[J["wrist.R"]], kc.rotate(kc.undo(held), kc.sub(kc.add(kc.LAMP_PALM, p), wrist)))

    def turn(n):
        return kc.rotate(kc.undo(held), n)
    where = {"place": place, "turn": turn}
    s.loft("Brass", [level(-.02, .012, .012), level(.018, .012, .012)], "wrist.R", 6, **where)
    s.loft("Brass", [level(-.085, .062, .062), level(-.055, .030, .030), level(-.02, .010, .010)], "wrist.R", 8, **where)
    s.loft("Brass", [level(-.255, .064, .064), level(-.225, .058, .058)], "wrist.R", 8, **where)
    for x, z in ((1, 1), (1, -1), (-1, 1), (-1, -1)):
        s.box("Brass", (x*.040, -.155, z*.040), (.005, .072, .005), "wrist.R", **where)
    s.loft("Lamplight", [level(-.225, .034, .034), level(-.155, .042, .042), level(-.088, .028, .028)], "wrist.R", 8, **where)
    return s, {
        "Robe": ([.085, .075, .095, 1], .95), "Boots": ([.05, .04, .035, 1], .7), "Skin": ([.45, .36, .30, 1], .7),
        "Shadow": ([.004, .004, .006, 1], 1), "Rope": ([.42, .34, .20, 1], .9), "Brass": ([.62, .42, .16, 1], .35, 1),
        "Lamplight": ([1, .72, .36, 1], .5, 0, [1, .55, .18], 120),
    }


def crab():
    s = Shape()
    s.loft("Shell", [level(.050, .085, .060), level(.085, .150, .105), level(.120, .140, .095), level(.145, .080, .055)], sides=12)
    s.loft("Belly", [level(.030, .070, .045), level(.056, .105, .072)], sides=10)
    for side in (-1, 1):
        for z in (-.055, 0, .055):
            # Out and up to a knee, and down to a point.
            knee, tip = (side*.205, .125, z*1.9), (side*.275, .006, z*2.6)
            s.loft("Shell", [((side*.110, .075, z), .012, .012), (knee, .013, .013), (tip, .005, .005)], sides=5, u=(0, 1, 0), v=(0, 0, 1))
        s.loft("Shell", [((side*.115, .080, -.070), .016, .016), ((side*.190, .100, -.125), .020, .020), ((side*.170, .100, -.170), .018, .018)], sides=6, u=(0, 1, 0), v=(1, 0, 0))
        s.loft("Claw", [((side*.172, .100, -.165), .026, .024), ((side*.160, .102, -.215), .042, .038), ((side*.135, .104, -.275), .012, .012)], sides=8, u=(0, 1, 0), v=(1, 0, 0))
        s.loft("Claw", [((side*.130, .100, -.190), .014, .012), ((side*.105, .100, -.255), .006, .006)], sides=6, u=(0, 1, 0), v=(1, 0, 0))
        s.loft("Belly", [((side*.038, .125, -.088), .006, .006), ((side*.040, .165, -.096), .006, .006)], sides=5)
        s.loft("Eye", [((side*.040, .160, -.096), .010, .010), ((side*.040, .172, -.097), .014, .014), ((side*.040, .184, -.097), .007, .007)], sides=6)
    return s, {"Shell": ([.52, .11, .045, 1], .5), "Belly": ([.66, .42, .25, 1], .7), "Claw": ([.68, .19, .07, 1], .45), "Eye": ([.01, .01, .01, 1], .2)}


def gltf(name, title, made, clips):
    shape, looks = made
    binary, views, accessors = bytearray(), [], []

    def accessor(values, width, fmt, component, kind, bounds=False):
        while len(binary) % 4:
            binary.append(0)
        start = len(binary)
        for value in values:
            binary.extend(struct.pack("<"+fmt*width, *value))
        views.append({"buffer": 0, "byteOffset": start, "byteLength": len(binary)-start})
        a = {"bufferView": len(views)-1, "componentType": component, "count": len(values), "type": kind}
        if bounds:
            # As the file holds them, not as they were before rounding.
            packed = [struct.unpack("<"+fmt*width, struct.pack("<"+fmt*width, *v)) for v in values]
            a.update(min=[min(v[k] for v in packed) for k in range(width)], max=[max(v[k] for v in packed) for k in range(width)])
        accessors.append(a)
        return len(accessors)-1

    materials, primitives = [], []
    for material, look in looks.items():
        color, rough, metal, glow, strength = look+(0, None, 0)[len(look)-2:]
        entry = {"name": material, "pbrMetallicRoughness": {"baseColorFactor": color, "metallicFactor": metal, "roughnessFactor": rough}}
        if glow:
            entry["emissiveFactor"] = glow
            entry["extensions"] = {"KHR_materials_emissive_strength": {"emissiveStrength": strength}}
        materials.append(entry)
        positions, normals, weights, indices = shape.parts[material]
        attributes = {"POSITION": accessor(positions, 3, "f", 5126, "VEC3", True), "NORMAL": accessor(normals, 3, "f", 5126, "VEC3")}
        if clips:
            joints, amounts = [], []
            for w in weights:
                most = sorted(w.items(), key=lambda item: (-item[1], J[item[0]]))[:4]
                total = sum(v for _, v in most)
                joints.append(tuple(J[n] for n, _ in most)+(0,)*(4-len(most)))
                amounts.append(tuple(v/total for _, v in most)+(0,)*(4-len(most)))
            attributes["JOINTS_0"] = accessor(joints, 4, "B", 5121, "VEC4")
            attributes["WEIGHTS_0"] = accessor(amounts, 4, "f", 5126, "VEC4")
        primitives.append({"attributes": attributes, "indices": accessor([(i,) for i in indices], 1, "H", 5123, "SCALAR"), "material": len(materials)-1})

    document = {"asset": {"version": "2.0", "generator": "Foundry M50"}, "scene": 0}
    if any("extensions" in m for m in materials):
        document["extensionsUsed"] = ["KHR_materials_emissive_strength"]
    if clips:
        nodes = []
        for joint, parent, p in kc.JOINTS:
            nodes.append({"name": joint, "translation": list(kc.sub(p, REST[parent]) if parent >= 0 else p)})
        for i, (_, parent, _) in enumerate(kc.JOINTS):
            if parent >= 0:
                nodes[parent].setdefault("children", []).append(i)
        nodes.append({"name": title, "mesh": 0, "skin": 0})
        bind = accessor([(1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1, 0, -p[0], -p[1], -p[2], 1) for p in REST], 16, "f", 5126, "MAT4")
        document.update(scenes=[{"nodes": [0, len(kc.JOINTS)]}], nodes=nodes,
                        skins=[{"joints": list(range(len(kc.JOINTS))), "skeleton": 0, "inverseBindMatrices": bind}],
                        animations=kc.animations(accessor, clips))
    else:
        document.update(scenes=[{"nodes": [0]}], nodes=[{"name": title, "mesh": 0}])
    document.update(meshes=[{"primitives": primitives}], materials=materials,
                    buffers=[{"uri": f"{name}.bin", "byteLength": len(binary)}], bufferViews=views, accessors=accessors)
    return {f"{name}.gltf": (json.dumps(document, indent=1)+"\n").encode(), f"{name}.bin": bytes(binary)}


def generate():
    return {**gltf("keeper", "Keeper", keeper(), kc.keeper()), **gltf("sexton", "Sexton", sexton(), kc.sexton()),
            **gltf("crab", "Crab", crab(), None)}


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--check", action="store_true")
    args = parser.parse_args()
    products = generate()
    if args.check:
        for name, expected in products.items():
            path = OUT/name
            if not path.exists() or path.read_bytes() != expected:
                raise SystemExit(f"generated asset differs or missing: {name}")
        print(f"belfry figures: {len(products)} generated assets match byte for byte")
        return
    OUT.mkdir(parents=True, exist_ok=True)
    for name, contents in products.items():
        (OUT/name).write_bytes(contents)
    print("belfry figures: "+", ".join(f"{name} {len(contents)} bytes" for name, contents in products.items()))


if __name__ == "__main__":
    main()
