"""The clips of `samples/belfry`'s keeper and sextons (`docs/design/second3d.md` §3, §6).

A clip here says where the hands and feet go, and `solve` finds the angles, because the keeper's hands
and feet have places to be: a rung, a ledge, the ground. The joints, their order and the axes are M34's
(`scripts/m34/clips.py`): forward is -Z, and every joint rests with the model's own axes.

What the game counts on, which `samples/belfry/figure.zig` repeats in its constants:
- `climb` is one lap to two rungs, 0.6 m, with the body `STANDOFF` out from the rungs;
- `shimmy.l` and `shimmy.r` are one lap to `SHIMMY_LAP` metres;
- `hang` has the edge `EDGE` above the feet;
- a hand holds its place for `STANCE` of a lap and moves on in the rest, the right half a lap after the
  left.
"""
import importlib.util
import math
from pathlib import Path

_spec = importlib.util.spec_from_file_location("m34_clips", Path(__file__).resolve().parents[1]/"m34/clips.py")
m34 = importlib.util.module_from_spec(_spec)
_spec.loader.exec_module(m34)

X, Y, Z = m34.X, m34.Y, m34.Z
turned, ease, hump, wave = m34.axis_angle, m34.ease, m34.hump, m34.wave
PELVIS, SPINE, CHEST, NECK, HEAD = 0, 1, 2, 3, 4
SHOULDER_L, HIP_L, SHOULDER_R, HIP_R = m34.SHOULDER_L, m34.HIP_L, m34.SHOULDER_R, m34.HIP_R
IDENTITY = (0.0, 0.0, 0.0, 1.0)

# Parent-first, model-space joint centres of a 1.75 m figure, by M24's names and in its order.
JOINTS = [
    ("pelvis", -1, (0, .90, 0)), ("spine", 0, (0, 1.12, 0)),
    ("chest", 1, (0, 1.34, 0)), ("neck", 2, (0, 1.50, 0)),
    ("head", 3, (0, 1.58, 0)),
    ("shoulder.L", 2, (-.21, 1.42, 0)), ("elbow.L", 5, (-.24, 1.12, 0)),
    ("wrist.L", 6, (-.25, .86, 0)), ("hand.L", 7, (-.25, .80, 0)),
    ("shoulder.R", 2, (.21, 1.42, 0)), ("elbow.R", 9, (.24, 1.12, 0)),
    ("wrist.R", 10, (.25, .86, 0)), ("hand.R", 11, (.25, .80, 0)),
    ("hip.L", 0, (-.10, .90, 0)), ("knee.L", 13, (-.10, .49, 0)),
    ("foot.L", 14, (-.10, .08, 0)),
    ("hip.R", 0, (.10, .90, 0)), ("knee.R", 16, (.10, .49, 0)),
    ("foot.R", 17, (.10, .08, 0)),
]
FOOT = .08
# The palm from the wrist, by side: the set's `grip`. The palm faces the thigh, and fingers hang.
GRIP = {-1: (.025, -.085, 0), 1: (-.025, -.085, 0)}

STANDOFF = .35
RUNG = .3
CLIMB_HANDS, CLIMB_FEET = 1.62, .15
EDGE = 1.80
SHIMMY_LAP = .5
STANCE = .6
HAUL_TOP, HAUL_LOW, HAUL_APART = 1.72, 1.10, .20
HAUL_OUT = .36
CARRY = (0, 1.0, -.34)
CARRY_HALF = .16


def add(a, b): return tuple(p+q for p, q in zip(a, b))
def sub(a, b): return tuple(p-q for p, q in zip(a, b))
def scale(a, s): return tuple(p*s for p in a)
def dot(a, b): return sum(p*q for p, q in zip(a, b))
def cross(a, b): return (a[1]*b[2]-a[2]*b[1], a[2]*b[0]-a[0]*b[2], a[0]*b[1]-a[1]*b[0])
def length(a): return math.sqrt(dot(a, a))
def unit(a): return scale(a, 1/length(a))
def mix(a, b, t): return tuple(p+(q-p)*t for p, q in zip(a, b))


def mul(a, b):
    """The turn `b`, then `a`."""
    return (a[3]*b[0]+a[0]*b[3]+a[1]*b[2]-a[2]*b[1], a[3]*b[1]-a[0]*b[2]+a[1]*b[3]+a[2]*b[0],
            a[3]*b[2]+a[0]*b[1]-a[1]*b[0]+a[2]*b[3], a[3]*b[3]-a[0]*b[0]-a[1]*b[1]-a[2]*b[2])


def undo(q): return (-q[0], -q[1], -q[2], q[3])


def rotate(q, v):
    t = scale(cross(q[:3], v), 2)
    return add(add(v, scale(t, q[3])), cross(q[:3], t))


def basis(x, y, z):
    """The rotation whose columns are these."""
    trace = x[0]+y[1]+z[2]
    if trace > 0:
        s = 2*math.sqrt(trace+1)
        return ((y[2]-z[1])/s, (z[0]-x[2])/s, (x[1]-y[0])/s, s/4)
    if x[0] > y[1] and x[0] > z[2]:
        s = 2*math.sqrt(1+x[0]-y[1]-z[2])
        return (s/4, (y[0]+x[1])/s, (z[0]+x[2])/s, (y[2]-z[1])/s)
    if y[1] > z[2]:
        s = 2*math.sqrt(1+y[1]-x[0]-z[2])
        return ((y[0]+x[1])/s, s/4, (z[1]+y[2])/s, (z[0]-x[2])/s)
    s = 2*math.sqrt(1+z[2]-x[0]-y[1])
    return ((z[0]+x[2])/s, (z[1]+y[2])/s, s/4, (x[1]-y[0])/s)


def frame(along, normal):
    """A turn that takes one direction and one across it to `along` and `normal`, given twice."""
    along = unit(along)
    normal = unit(sub(normal, scale(along, dot(normal, along))))
    return basis(along, normal, cross(along, normal))


def hand(side, palm, fingers):
    """How a wrist turns for its palm and fingers to point these ways."""
    return mul(frame(fingers, palm), undo(frame((0, -1, 0), (-side, 0, 0))))


def reach(root, end, first, second, pole):
    """The middle joint of a limb from `root` to `end`, bent toward `pole`, and the bend's normal."""
    to = sub(end, root)
    far = min(length(to), (first+second)*.9995)
    along = unit(to)
    normal = unit(cross(along, pole))
    toward = cross(normal, along)
    x = (first*first-second*second+far*far)/(2*far)
    y = math.sqrt(max(0, first*first-x*x))
    return add(root, add(scale(along, x), scale(toward, y))), normal, add(root, scale(along, far))


class Pose:
    """One key: the trunk's turns, and a place or angles for each limb."""

    def __init__(self, pelvis=(0, .885, 0), tilt=IDENTITY, spine=0, chest=0, neck=0, head=0, twist=0, look=0, sway=0):
        self.pelvis, self.tilt = pelvis, tilt
        self.trunk = {SPINE: turned(X, spine), CHEST: mul(turned(Y, twist), mul(turned(Z, sway), turned(X, chest))),
                      NECK: turned(X, neck), HEAD: mul(turned(Y, look), turned(X, head))}
        self.feet, self.palms, self.arms = {}, {}, {}

    def foot(self, side, at, pitch=0, pole=(0, 0, -1)):
        """The foot joint's place. A positive pitch lifts the toe."""
        self.feet[side] = (at, pitch, pole)
        return self

    def palm(self, side, at, palm, fingers, pole=None):
        self.palms[side] = (at, hand(side, palm, fingers), pole or (side*.5, -1, .5))
        return self

    def arm(self, side, swing, out=.08, bend=.2, wrist=0):
        """A hanging arm: swung forward, held out from the side, and bent at the elbow."""
        self.arms[side] = (mul(turned(X, swing), turned(Z, side*out)), turned(X, bend), turned(X, wrist))
        return self

    def solve(self):
        rest = [p for _, _, p in JOINTS]
        local = [IDENTITY]*len(JOINTS)
        turn, at = [IDENTITY]*len(JOINTS), [None]*len(JOINTS)

        def settle(j, model=None):
            parent = JOINTS[j][1]
            above = turn[parent] if parent >= 0 else IDENTITY
            if model is not None:
                local[j] = mul(undo(above), model)
            turn[j] = mul(above, local[j])
            at[j] = add(at[parent], rotate(above, sub(rest[j], rest[parent]))) if parent >= 0 else self.pelvis

        def limb(root, end, pole, rest_pole, last):
            settle(root, IDENTITY)
            a, b, c = rest[root], rest[root+1], rest[root+2]
            middle, normal, held = reach(at[root], end, length(sub(b, a)), length(sub(c, b)), pole)
            resting = cross(unit(sub(c, a)), rest_pole)
            settle(root, mul(frame(sub(middle, at[root]), normal), undo(frame(sub(b, a), resting))))
            settle(root+1, mul(frame(sub(held, middle), normal), undo(frame(sub(c, b), resting))))
            settle(root+2, last)

        local[PELVIS] = self.tilt
        settle(PELVIS)
        for j in (SPINE, CHEST, NECK, HEAD):
            local[j] = self.trunk[j]
            settle(j)
        for side, root in ((-1, SHOULDER_L), (1, SHOULDER_R)):
            if side in self.palms:
                palm, wrist, pole = self.palms[side]
                limb(root, sub(palm, rotate(wrist, GRIP[side])), pole, (0, 0, 1), wrist)
            else:
                local[root], local[root+1], local[root+2] = self.arms.get(side) or (IDENTITY,)*3
                for j in (root, root+1, root+2):
                    settle(j)
        for side, root in ((-1, HIP_L), (1, HIP_R)):
            place, pitch, pole = self.feet.get(side) or ((side*.10, FOOT, 0), 0, (0, 0, -1))
            limb(root, place, pole, (0, 0, -1), turned(X, pitch))
        return local


def step(u, lap, stance, lift):
    """Where a foot is in a walk, from under the hip: metres ahead, metres up, and its pitch. It is
    down from 0, ahead, to `stance`, behind, going back exactly as fast as the body goes on."""
    u %= 1
    half = lap*stance/2
    if u < stance:
        return half-lap*u, 0, 0
    t = (u-stance)/(1-stance)
    return -half+2*half*ease(t), lift*math.sin(math.pi*t)**.8, -.6*math.sin(math.pi*min(1, t*1.4))*(1-t)


def handover(u, lap):
    """Where a hand is from its middle place, going from hold to hold, and how far off its hold."""
    u %= 1
    half = lap*STANCE/2
    if u < STANCE:
        return half-lap*u, 0
    t = (u-STANCE)/(1-STANCE)
    return -half+2*half*ease(t), math.sin(math.pi*t)


def gait(seconds, lap, stance, lift, height, body, bob=.02, wide=.10, low=.04):
    """A looped walk: the left foot lands at 0 and the right at a half. The body is lowest at `low`, which is
    as a walk's foot lands, and halfway through a run's step."""
    def pose(u):
        p = body(u)
        p.pelvis = (0, height - bob*math.cos(4*math.pi*(u-low)), 0)
        for side, phase in ((-1, 0), (1, .5)):
            ahead, up, pitch = step(u+phase, lap, stance, lift)
            p.foot(side, (side*wide, FOOT+up, -ahead), pitch)
        return p
    return seconds, pose, lap


def swing(u):
    """The left arm's swing: behind as the left foot lands, and ahead as the right does."""
    return -math.cos(2*math.pi*u)


# -- the keeper ------------------------------------------------------------------------------

def keeper_idle(u):
    breath = (1-math.cos(2*math.pi*u))/2
    p = Pose((0, .882-.004*breath, 0), chest=.03*breath, head=-.02*breath, look=.12*wave(u))
    return p.arm(-1, .02, .10+.02*breath, .25).arm(1, .02, .10+.02*breath, .25)


def keeper_walk(u):
    s = swing(u)
    p = Pose(spine=-.06, twist=.10*s, look=-.06*s)
    return p.arm(-1, .55*s, .08, .5).arm(1, -.55*s, .08, .5)


def keeper_run(u):
    s = swing(u)
    p = Pose(spine=-.16, chest=-.06, head=.14, twist=.16*s, look=-.12*s)
    return p.arm(-1, .85*s, .10, 1.35).arm(1, -.85*s, .10, 1.35)


def turn(u):
    # On the spot: one foot and then the other, whichever way the body goes.
    p = Pose((0, .87, 0)).arm(-1, .05, .16, .35).arm(1, .05, .16, .35)
    for side, at in ((-1, 0), (1, .5)):
        t = (u-at) % 1
        p.foot(side, (side*.10, FOOT+(.06*math.sin(2*math.pi*t) if t < .5 else 0), 0))
    return p


def jump(u):
    # The body is already on its way up, so this is what is left of the spring, and then a tuck.
    t = ease(u)
    p = Pose((0, .90, 0), spine=-.12*(1-t), head=.08)
    p.arm(-1, mix((-.4,), (1.9,), t)[0], .25, .5).arm(1, mix((-.4,), (1.5,), t)[0], .25, .5)
    return p.foot(-1, (-.10, FOOT+.34*t, -.20*t), -.3*t).foot(1, (.10, FOOT+.06*t, .16*t), -.7*t)


def fall(u):
    s = wave(u)
    p = Pose((0, .90, 0), spine=-.05, head=-.18)
    p.arm(-1, .5+.18*s, 1.15+.1*s, .5).arm(1, .5-.18*s, 1.15-.1*s, .5)
    return p.foot(-1, (-.13, .20+.03*s, -.16), -.4).foot(1, (.13, .16-.03*s, .10), -.5)


def land(u):
    # Deep at once, since the ground stopped the body, and up again.
    d = (1-u)**2*(1+2*u) if u > .15 else .85+.15*math.sin(math.pi*u/.3)
    p = Pose((0, .882-.24*d, .05*d), spine=-.42*d, head=.25*d)
    return p.arm(-1, .7*d, .10+.5*d, .25+.4*d).arm(1, .7*d, .10+.5*d, .25+.4*d)


UP, DOWN, AHEAD = (0, 1, 0), (0, -1, 0), (0, 0, -1)


def hanging(u, legs, across=0):
    """From an edge: the trunk near the wall, the head up, and the legs loose."""
    return (Pose((legs*.03, .86, .02), sway=legs*.05+across, chest=.05, head=.22)
            .foot(-1, (-.10+legs*.07, .10, .06), -.7).foot(1, (.10+legs*.07, .13, .03), -.7))


def on_edge(p, side, x, up=0, y=EDGE, z=-STANDOFF):
    return p.palm(side, (x, y+up, z), DOWN, AHEAD, (side*.9, -1, .2))


def hang(u):
    p = hanging(u, .5*wave(u))
    for side in (-1, 1):
        on_edge(p, side, side*.22)
    return p


def shimmy(direction):
    def pose(u):
        p = hanging(u, .9*wave(u))
        for side, phase in ((-1, 0), (1, .5)):
            x, off = handover(u+phase, SHIMMY_LAP)
            on_edge(p, side, side*.22+direction*x, .025*off)
        return p
    return pose


def pull_up(u):
    # The body rises past the edge, then goes on over it, and the edge goes down past the hands.
    risen = ease(min(1, u/.62))
    edge = EDGE*(1-risen)
    over = hump(u)
    p = Pose((0, .87-.05*over, 0), spine=-.55*over, chest=-.15*over, head=.35*over)
    if edge > .72:
        for side in (-1, 1):
            on_edge(p, side, side*.22, y=edge)
    else:
        t = ease(min(1, (u-.35)/.4))
        for side in (-1, 1):
            p.arm(side, .75*(1-t), .10+.25*(1-t), .25+.5*(1-t))
    # The right foot takes the top and the left follows it.
    lead, trail = math.sin(math.pi*min(1, max(0, (u-.25)/.6))), math.sin(math.pi*min(1, max(0, (u-.45)/.55)))
    loose = 1-ease(min(1, u/.3))
    p.foot(1, (.10, FOOT+.05*loose+.42*lead, .03*loose-.22*lead), -.7*loose)
    return p.foot(-1, (-.10, FOOT+.02*loose+.24*trail, .06*loose+.10*trail), -.7*loose-.4*trail)


def climb(u):
    # Opposite hand and foot. The hands hold longer than the feet, so one is always on a rung.
    s = math.sin(2*math.pi*u)
    p = Pose((.02*s, .84, .02), sway=.04*s, spine=-.03, head=.18)
    for side, phase in ((-1, 0), (1, .5)):
        y, off = handover(u+phase, 2*RUNG)
        p.palm(side, (side*.17, CLIMB_HANDS+y, -STANDOFF+.05*off), AHEAD, UP, (side*.8, -1, .3))
        y, up, _ = step(u+phase+.5, 2*RUNG, .5, .04)
        p.foot(side, (side*.11, FOOT+CLIMB_FEET+y, -.23+.07*(up/.04)), .1, (side*.35, 0, -1))
    return p


def carrying(p, sag=0):
    for side in (-1, 1):
        p.palm(side, (CARRY[0]+side*CARRY_HALF, CARRY[1]-sag, CARRY[2]), (-side, 0, 0), (0, .25, -1), (side*.8, -1, .5))
    return p


def carry_idle(u):
    breath = (1-math.cos(2*math.pi*u))/2
    return carrying(Pose((0, .872-.004*breath, .02), spine=.10, chest=.02*breath, head=-.06))


def carry_walk(u):
    return carrying(Pose(spine=.09, head=-.05, sway=.05*math.sin(2*math.pi*u)))


def push(u):
    p = Pose(spine=-.20, chest=-.06, head=.12, sway=.03*math.sin(2*math.pi*u))
    for side in (-1, 1):
        p.palm(side, (side*.20, 1.12, -.36), AHEAD, UP, (side, -.6, .3))
    return p


def haul_height(u):
    """The upper hand's height on the rope: down hard, and up for more."""
    return mix((HAUL_TOP,), (HAUL_LOW,), ease(u/.55) if u < .55 else 1-ease((u-.55)/.45))[0]


def haul(u):
    y = haul_height(u)
    down = (HAUL_TOP-y)/(HAUL_TOP-HAUL_LOW)
    p = Pose((0, .872-.11*down, .05*down), spine=-.22*down, head=.25-.2*down)
    p.palm(1, (0, y, -HAUL_OUT), (-1, 0, 0), (0, .3, -1), (1, -.7, .2))
    p.palm(-1, (0, y-HAUL_APART, -HAUL_OUT), (1, 0, 0), (0, .3, -1), (-1, -.7, .2))
    return p.foot(-1, (-.14, FOOT, -.10)).foot(1, (.14, FOOT, .12))


def wade(u):
    s = swing(u)
    p = Pose(spine=-.12, twist=.18*s, head=.06, sway=.05*math.sin(2*math.pi*u))
    return p.arm(-1, .35+.3*s, .85, .7).arm(1, .35-.3*s, .85, .7)


# (name, (seconds, the pose at a fraction, metres a lap), keys)
def keeper():
    return [
        ("idle", (3.0, keeper_idle, 0), 12),
        ("walk", gait(.64, 1.408, .52, .11, .818, keeper_walk), 24),
        ("run", gait(.50, 2.30, .30, .22, .805, keeper_run, .03, .08, .15), 30),
        ("turn", (.7, turn, 0), 16),
        ("jump", (.35, jump, 0), 8),
        ("fall", (.8, fall, 0), 8),
        ("land", (.35, land, 0), 10),
        ("hang", (2.4, hang, 0), 16),
        ("shimmy.l", (.8, shimmy(-1), 0), 40),
        ("shimmy.r", (.8, shimmy(1), 0), 40),
        ("pull_up", (.9, pull_up, 0), 30),
        ("climb", (1.0, climb, 0), 40),
        ("carry_idle", (3.0, carry_idle, 0), 12),
        ("carry_walk", gait(.8, 1.12, .58, .09, .828, carry_walk, .015), 24),
        ("push", gait(1.2, .90, .65, .07, .80, push, .01, .12), 24),
        ("haul", (1.2, haul, 0), 24),
        ("wade", gait(1.0, 1.10, .55, .20, .83, wade, .02, .12), 24),
    ]


# -- the sexton ------------------------------------------------------------------------------

# Where its lamp hand is held, and how the hand is turned there: a fist, palm down, over the ring.
LAMP_PALM = (.30, 1.10, -.34)
LAMP_HAND = (DOWN, AHEAD)


def lamp(p, dx=0, dy=0, dz=0):
    return p.palm(1, add(LAMP_PALM, (dx, dy, dz)), *LAMP_HAND, (1, -.6, .4))


def sexton_idle(u):
    breath = (1-math.cos(2*math.pi*u))/2
    p = Pose((0, .88-.004*breath, 0), spine=-.05, head=-.08, look=.25*wave(u))
    return lamp(p.arm(-1, .05, .10, .3), dy=.01*breath)


def sexton_walk(u):
    s = swing(u)
    p = Pose(spine=-.08, head=-.04, twist=.05*s)
    return lamp(p.arm(-1, .35*s, .08, .35), dx=.02*s, dy=.012*math.cos(4*math.pi*u))


def sexton_run(u):
    s = swing(u)
    p = Pose(spine=-.22, chest=-.08, head=.2, twist=.08*s)
    # The free arm is out ahead, for whoever it is after.
    p.palm(-1, (-.16+.03*s, 1.30, -.42+.04*s), (0, -.6, -1), (0, 1, -.8), (-1, -.6, .4))
    return lamp(p, dx=.03*s, dy=.10+.02*math.cos(4*math.pi*u))


def sexton_search(u):
    s = wave(u)
    p = Pose((0, .87, 0), spine=-.12, head=-.05, twist=.30*s, look=.50*s)
    return lamp(p.arm(-1, .10, .15, .4), dx=-.24*s, dy=.20, dz=-.02)


def sexton_catch(u):
    t = ease(min(1, u/.45))
    p = Pose((0, .88-.08*t, -.04*t), spine=-.05-.33*t, head=.22*t)
    p.palm(-1, mix((-.28, .95, -.10), (-.10, 1.14, -.52), t), (.6, -.5, -.6), (.2, .5, -1), (-1, -.6, .3))
    p.foot(-1, (-.12, FOOT, -.26*t)).foot(1, (.12, FOOT+.02*t, .20*t), -.25*t)
    return lamp(p, dy=.22*t)


def sexton():
    return [
        ("idle", (4.0, sexton_idle, 0), 16),
        ("walk", gait(.9, 1.08, .58, .08, .835, sexton_walk, .012), 24),
        ("run", gait(.56, 2.016, .34, .18, .80, sexton_run, .025, .08, .17), 30),
        ("search", (4.0, sexton_search, 0), 24),
        ("catch", (.7, sexton_catch, 0), 16),
    ]


def animations(accessor, clips):
    """The clips as glTF animations through a generator's own `accessor`: every joint that ever turns,
    and the pelvis, at even times."""
    out = []
    for name, (seconds, pose, lap), keys in clips:
        solved = [(p.pelvis, p.solve()) for p in (pose(k/keys) for k in range(keys+1))]
        times = accessor([(k/keys*seconds,) for k in range(keys+1)], 1, "f", 5126, "SCALAR", True)
        samplers, channels = [], []

        def track(joint, path, width, kind, values):
            samplers.append({"input": times, "output": accessor(values, width, "f", 5126, kind), "interpolation": "LINEAR"})
            channels.append({"sampler": len(samplers)-1, "target": {"node": joint, "path": path}})

        track(PELVIS, "translation", 3, "VEC3", [add(at, (0, 0, -lap*k/keys)) for k, (at, _) in enumerate(solved)])
        for joint in range(len(JOINTS)):
            values = [local[joint] for _, local in solved]
            if all(abs(v[3]) > 1-1e-12 for v in values):
                continue
            # The same turn may come out as either of two quaternions; neighbours must agree.
            for k in range(1, len(values)):
                if dot(values[k], values[k-1]) < 0:
                    values[k] = scale(values[k], -1)
            track(joint, "rotation", 4, "VEC4", values)
        out.append({"name": name, "samplers": samplers, "channels": channels})
    return out
