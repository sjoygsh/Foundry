//! The tower as content says it is: its records, its models, and how the frame shows them.
//!
//! **Drawing only.** The records here are read for where things start and what they look like. What
//! moves is the game's, and reaches a frame as `Places`: nothing here steps, collides or decides.
const std = @import("std");
const asset = @import("asset");
const core = @import("core");
const data = @import("data");
const render3d = @import("render3d");
const settings_mod = @import("settings.zig");
const Settings = settings_mod.Settings;
const List = settings_mod.List;
const ContentId = core.ContentId;
const Mat4 = core.math.Mat4;
const Quat = core.math.Quat;
const Vec3 = core.math.Vec3;
const log = core.log.scoped(.belfry);

/// The records of `tower.fdt`, as `settings.read` fills them.
pub const Ladder = struct {
    foot: Vec3,
    height: f32,
    facing: f32,
    rung: f32 = 0.3,
    width: f32 = 0.5,
    standoff: f32 = 0.35,
    pub fn valid(l: Ladder) bool {
        return l.height > 0 and l.height <= 100 and @abs(l.facing) <= 2 * std.math.pi and l.rung >= 0.05 and l.width > 0 and l.standoff >= 0;
    }
    /// The way a climber looks.
    pub fn ahead(l: Ladder) Vec3 {
        return Quat.fromAxisAngle(.up, l.facing).rotate(.forward);
    }
    /// A climber's feet, `along` metres up.
    pub fn feet(l: Ladder, along: f32) Vec3 {
        return l.foot.sub(l.ahead().scale(l.standoff)).add(.init(0, along, 0));
    }
};
pub const Ledge = struct {
    from: Vec3,
    to: Vec3,
    pub fn valid(l: Ledge) bool {
        return l.to.sub(l.from).length() >= 0.1 and @abs(l.to.y - l.from.y) < 0.01;
    }
};
pub const Weight = struct {
    model: ContentId,
    position: Vec3,
    yaw: f32 = 0,
    radius: f32,
    height: f32,
    name: []const u8,
    pub fn valid(w: Weight) bool {
        return w.radius > 0 and w.radius <= 2 and w.height > 0 and w.height <= 4 and w.name.len > 0;
    }
};
pub const Hoist = struct {
    model: ContentId,
    position: Vec3,
    places: List(Vec3, max_weights),
    rope: Vec3,
    pub fn valid(h: Hoist) bool {
        return h.places.len > 0;
    }
};
pub const Block = struct {
    model: ContentId,
    position: Vec3,
    half_extents: Vec3,
    pub fn valid(b: Block) bool {
        return positive(b.half_extents);
    }
};
pub const Lift = struct {
    model: ContentId,
    position: Vec3,
    half_extents: Vec3,
    rise: f32,
    speed: f32,
    accelerate: f32,
    levers: List(Vec3, 8),
    counterweight_model: ?ContentId = @as(?ContentId, null),
    counterweight: ?Vec3 = @as(?Vec3, null),
    pub fn valid(l: Lift) bool {
        return positive(l.half_extents) and l.rise > 0 and l.rise <= 200 and l.speed > 0 and l.speed <= 10 and l.accelerate > 0 and
            (l.counterweight_model == null) == (l.counterweight == null);
    }
};

fn positive(v: Vec3) bool {
    return v.x > 0 and v.y > 0 and v.z > 0;
}

pub const max_weights = 8;
pub const max_blocks = 4;
pub const max_lifts = 4;
pub const max_hoists = 2;

/// Where the moving things are this frame, in slot order. A game fills it from its state, blended
/// between two ticks if it likes; `atRest` is every record's own place.
pub const Places = struct {
    /// A weight's feet and yaw. One in a hand or on the hoist is placed there by the game too.
    weights: [max_weights]Placed = @splat(.{}),
    blocks: [max_blocks]Vec3 = @splat(.zero),
    /// Metres above each lift's lowest place.
    lifts: [max_lifts]f32 = @splat(0),
    /// The bell's swing about its beam and the rope's drop, radians and metres.
    bell_swing: f32 = 0,
    rope_drop: f32 = 0,

    pub const Placed = struct { feet: Vec3 = .zero, rotation: Quat = .identity };
};

pub const Level = struct {
    tower: render3d.ModelHandle = .none,
    weights: settings_mod.All(Weight, max_weights) = .{},
    weight_models: [max_weights]render3d.ModelHandle = @splat(.none),
    blocks: settings_mod.All(Block, max_blocks) = .{},
    block_models: [max_blocks]render3d.ModelHandle = @splat(.none),
    lifts: settings_mod.All(Lift, max_lifts) = .{},
    lift_models: [max_lifts]render3d.ModelHandle = @splat(.none),
    counterweight_models: [max_lifts]render3d.ModelHandle = @splat(.none),
    hoists: settings_mod.All(Hoist, max_hoists) = .{},
    hoist_models: [max_hoists]render3d.ModelHandle = @splat(.none),
    bell: render3d.ModelHandle = .none,
    rope: render3d.ModelHandle = .none,
    lever: render3d.ModelHandle = .none,
    /// Models named and not drawn, for a run's last line.
    missing: u32 = 0,

    /// The tower itself has to load; a prop that does not is said once and left out.
    pub fn init(content: *render3d.Content, store: *const data.Store, settings: *const Settings) !Level {
        var self: Level = .{ .tower = try content.acquireModel(settings.config.level) };
        errdefer self.deinit(content);
        self.weights = settings_mod.readAll(Weight, max_weights, store, "belfry:weight");
        self.blocks = settings_mod.readAll(Block, max_blocks, store, "belfry:block");
        self.lifts = settings_mod.readAll(Lift, max_lifts, store, "belfry:lift");
        self.hoists = settings_mod.readAll(Hoist, max_hoists, store, "belfry:hoist");
        for (self.weights.slice(), 0..) |w, i| self.weight_models[i] = self.acquire(content, w.model);
        for (self.blocks.slice(), 0..) |b, i| self.block_models[i] = self.acquire(content, b.model);
        for (self.hoists.slice(), 0..) |h, i| self.hoist_models[i] = self.acquire(content, h.model);
        for (self.lifts.slice(), 0..) |l, i| {
            self.lift_models[i] = self.acquire(content, l.model);
            if (l.counterweight_model) |id| self.counterweight_models[i] = self.acquire(content, id);
        }
        self.bell = self.acquire(content, settings.config.bell.model);
        self.rope = self.acquire(content, settings.config.rope_model);
        self.lever = self.acquire(content, settings.config.lever_model);
        return self;
    }

    fn acquire(self: *Level, content: *render3d.Content, id: ContentId) render3d.ModelHandle {
        return content.acquireModel(id) catch |err| {
            log.warn("model {f} is not drawn ({t})", .{ id, err });
            self.missing += 1;
            return .none;
        };
    }

    pub fn deinit(self: *Level, content: *render3d.Content) void {
        const singles = [_]render3d.ModelHandle{ self.tower, self.bell, self.rope, self.lever };
        for ([_][]const render3d.ModelHandle{ &singles, &self.weight_models, &self.block_models, &self.lift_models, &self.counterweight_models, &self.hoist_models }) |list| {
            for (list) |handle| if (!handle.isNone()) content.releaseModel(handle);
        }
        self.* = .{};
    }

    pub fn atRest(self: *const Level) Places {
        var out: Places = .{};
        for (self.weights.slice(), out.weights[0..self.weights.len]) |w, *p| p.* = .{ .feet = w.position, .rotation = Quat.fromAxisAngle(.up, w.yaw) };
        for (self.blocks.slice(), out.blocks[0..self.blocks.len]) |b, *p| p.* = b.position;
        return out;
    }

    /// Inside the frame, after `renderer.begin`.
    pub fn draw(self: *const Level, content: *render3d.Content, settings: *const Settings, places: *const Places) !void {
        try show(content, self.tower, .identity);
        for (self.weight_models[0..self.weights.len], places.weights[0..self.weights.len]) |model, p| try show(content, model, Mat4.trs(p.feet, p.rotation, .one));
        for (self.block_models[0..self.blocks.len], places.blocks[0..self.blocks.len]) |model, at| try show(content, model, at_(at));
        for (self.lifts.slice(), 0..) |lift, i| {
            const height: Vec3 = .init(0, places.lifts[i], 0);
            try show(content, self.lift_models[i], at_(lift.position.add(height)));
            if (lift.counterweight) |top| try show(content, self.counterweight_models[i], at_(top.sub(height)));
            for (lift.levers.slice()) |lever| try show(content, self.lever, at_(lever));
        }
        for (self.hoists.slice(), 0..) |hoist, i| {
            try show(content, self.hoist_models[i], at_(hoist.position));
            try show(content, self.rope, at_(hoist.rope.sub(.init(0, places.rope_drop, 0))));
        }
        const bell = settings.config.bell;
        try show(content, self.bell, Mat4.trs(.init(bell.x, bell.y, bell.z), Quat.fromAxisAngle(.right, places.bell_swing), .one));
    }
};

fn at_(position: Vec3) Mat4 {
    return Mat4.trs(position, .identity, .one);
}
fn show(content: *render3d.Content, model: render3d.ModelHandle, world: Mat4) !void {
    if (!model.isNone()) try content.drawModel(.{ .model = model, .world = world });
}

/// The dusk around the tower and the camera's response to it. Presentation: the exposure follows
/// what was measured, and no tick reads it.
pub const Look = struct {
    environment: render3d.EnvironmentHandle = .none,
    tone: ?render3d.ToneHandle = null,
    exposure: union(enum) { config: f32, fixed: f32, adapting: render3d.Exposure },
    sky_frames: u64 = 0,
    ev_range: ?[2]f32 = null,

    /// Both are optional: without them the tower is drawn on the clear colour, at the config's EV.
    pub fn init(content: *render3d.Content, settings: *const Settings) Look {
        var self: Look = .{ .exposure = .{ .config = settings.config.exposure_ev100 } };
        if (settings.config.environment) |id| self.environment = content.requestEnvironment(id) catch |err| blk: {
            log.warn("environment {f} lights nothing ({t})", .{ id, err });
            break :blk .none;
        };
        if (settings.config.tone) |id| {
            self.tone = content.acquireTone(id) catch |err| blk: {
                log.warn("tone {f} is not used ({t})", .{ id, err });
                break :blk null;
            };
            if (self.tone != null) if (content.toneExposure(id)) |e| {
                self.exposure = if (e.mode == .auto) .{ .adapting = .init(e) } else .{ .fixed = e.ev100 };
            };
        }
        return self;
    }
    pub fn deinit(self: *Look, content: *render3d.Content) void {
        if (!self.environment.isNone()) content.releaseEnvironment(self.environment);
        if (self.tone) |t| content.releaseTone(t);
        self.* = undefined;
    }

    /// The frame's view, outside the frame's window: a finished prefilter is written here. `dt` is
    /// the simulation time since the last frame.
    pub fn view(self: *Look, renderer: *render3d.Renderer, content: *render3d.Content, settings: *const Settings, camera: render3d.Camera, extent: render3d.Extent2D, dt: f32) render3d.FrameView {
        const c = &settings.config;
        const ev = switch (self.exposure) {
            .config, .fixed => |v| v,
            .adapting => |*e| blk: {
                e.step(renderer.measurement(), dt);
                break :blk e.ev100();
            },
        };
        self.ev_range = if (self.ev_range) |r| .{ @min(r[0], ev), @max(r[1], ev) } else .{ ev, ev };
        const ready = !self.environment.isNone() and if (content.environmentState(self.environment) catch null) |state| state == .ready else false;
        return .{
            .camera = camera,
            .target_size = extent,
            .clear_color = c.clear_linear.items[0..4].*,
            .ambient = .{ c.ambient.r, c.ambient.g, c.ambient.b },
            .exposure_ev100 = ev,
            .environment = if (ready) self.environment else null,
            .tone = self.tone,
            .shadow_distance = c.shadow_distance,
        };
    }

    pub fn noteFrame(self: *Look, stats: render3d.Stats) void {
        if (stats.sky_drawn) self.sky_frames += 1;
    }
};

/// A free look round the tower, until the game's own camera takes the frame.
pub const Orbit = struct {
    yaw: f32 = 0.6,
    pitch: f32 = -0.2,
    distance: f32 = 34,
    target: Vec3 = .init(0, 9, 0),

    /// Turned by `turn` radians and moved by `up` and `out` metres.
    pub fn move(self: *Orbit, turn: f32, tilt: f32, up: f32, out: f32) void {
        self.yaw = @mod(self.yaw + turn, 2 * std.math.pi);
        self.pitch = std.math.clamp(self.pitch + tilt, -1.4, 1.4);
        self.target.y = std.math.clamp(self.target.y + up, 0, 25);
        self.distance = std.math.clamp(self.distance + out, 1, 60);
    }
    pub fn camera(self: *const Orbit) render3d.Camera {
        const rotation = Quat.fromAxisAngle(.up, self.yaw).mul(Quat.fromAxisAngle(.right, self.pitch));
        return .{
            .position = self.target.sub(rotation.rotate(.forward).scale(self.distance)),
            .rotation = rotation,
            .vertical_fov = std.math.pi / 3.2,
            .near = 0.1,
            .far = 200,
        };
    }
};
