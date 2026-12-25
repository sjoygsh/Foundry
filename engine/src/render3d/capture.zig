//! A small picture of a frame (`second3d.md` §8): what is asked for, what comes back, and the
//! targets it is drawn through.
//!
//! The picture takes the path the measurement already takes (`tone.md` §5.1): the lit image is
//! reduced on the GPU, toned into a small target of its own, copied into a buffer, and read when
//! the frame's slot comes round. No frame waits for it.
//!
//! **Reduced first, then toned.** Toning one pixel in thirty would shimmer, so the frame is halved
//! by the bloom chain's downsample until one more halving would leave fewer texels than the
//! picture has, and the tone pass reads that. A frame's bloom is halved the same way beside it, so
//! the picture mixes the glow its frame did.

const std = @import("std");
const rhi = @import("rhi");
const asset = @import("asset");

const tone_mod = @import("tone.zig");
/// `render3d`'s own, since a request names one: no RHI type is in this file's public answers.
const Extent2D = @import("renderer.zig").Extent2D;

/// The sides a picture may have. Smaller shows nothing, and larger is a screenshot, which this
/// is not: its readback would cost a frame what the budget does not hold.
pub const min_side: u32 = 16;
pub const max_side: u32 = 1024;

/// How many times `takeCapture` answers `pending` before it gives up: at one call a frame, half
/// a second at 60 Hz. A window that is minimised, or a device that is lost, draws no frame, and
/// whoever waits for a picture then learns there is none.
pub const patience: u32 = 30;

/// A picture's texels, and what the renderer's pipeline for one writes.
pub const format: rhi.TextureFormat = .rgba8_unorm_srgb;

pub fn validSize(size: Extent2D) bool {
    return size.width >= min_side and size.width <= max_side and size.height >= min_side and size.height <= max_side;
}

/// Why a request ended with no picture. Each is an answer, not an error: whoever asked goes on
/// without one.
pub const NoPicture = enum {
    /// `patience` calls passed and no frame finished one: the window is minimised, the device
    /// is lost, or nothing 3D is being drawn.
    no_frame,
    /// The frame was recorded, but the GPU never ran it, or its bytes could not be read.
    frame_failed,
    /// The host or the GPU had no room for the picture's targets or its bytes.
    no_memory,
    /// The frame is so much longer than it is wide, or the reverse, that the picture's crop of
    /// it cannot be drawn.
    frame_shape,
};

/// A picture and the frame it is of (`rhi.FrameContext.index`, `Measurement.frame`).
pub const Picture = struct {
    frame: u64,
    /// sRGB RGBA8, top row first, no padding between rows, every alpha 255: what
    /// `render2d.Renderer.createTexture` takes in its default colour space. The caller's,
    /// freed with the allocator `takeCapture` was given.
    image: asset.Image,
};

/// What `Renderer.takeCapture` answers.
pub const Capture = union(enum) {
    /// Nothing is asked for.
    idle,
    /// Asked for, and not here yet.
    pending,
    picture: Picture,
    no_picture: NoPicture,
};

/// How a frame becomes a picture: how often it is halved, and where the whole frame lies when
/// the middle of it fills the picture.
pub const Plan = struct {
    halvings: u32,
    /// The whole frame in the picture's pixels, its origin at or before the picture's corner.
    viewport: rhi.command.Viewport,

    /// Null when the frame's shape makes the viewport wider or taller than `max_viewport`.
    pub fn of(frame: Extent2D, picture: Extent2D, max_viewport: u32) ?Plan {
        const fw: f32 = @floatFromInt(frame.width);
        const fh: f32 = @floatFromInt(frame.height);
        const pw: f32 = @floatFromInt(picture.width);
        const ph: f32 = @floatFromInt(picture.height);
        // The frame's texels to one of the picture's, by the side the crop keeps whole.
        const scale = @min(fw / pw, fh / ph);
        const width = fw / scale;
        const height = fh / scale;
        const most: f32 = @floatFromInt(max_viewport);
        if (width > most or height > most) return null;
        var halvings: u32 = 0;
        var left = scale;
        while (left >= 2 and halvings < Reduction.max_levels) : (left /= 2) halvings += 1;
        return .{
            .halvings = halvings,
            .viewport = .{ .x = (pw - width) / 2, .y = (ph - height) / 2, .width = width, .height = height },
        };
    }
};

/// Half-size `rgba16_float` levels down from a source, each written once from undefined and then
/// only sampled, as `BloomChain`'s are, and without Karis's average, which is bloom's alone.
pub const Reduction = struct {
    /// A 16384-texel side down to `min_side`.
    pub const max_levels = 10;

    /// The source as the tone and downsample passes bind it, read linearly.
    source: rhi.BindGroupHandle = .none,
    size: Extent2D = .{ .width = 0, .height = 0 },
    count: u32 = 0,
    levels: [max_levels]rhi.TextureHandle = @splat(.none),
    groups: [max_levels]rhi.BindGroupHandle = @splat(.none),

    fn init(device: *rhi.Device, layout: rhi.BindGroupLayoutHandle, sampler: rhi.SamplerHandle, source: rhi.TextureHandle, size: Extent2D, count: u32) rhi.ResourceError!Reduction {
        var self: Reduction = .{ .size = size };
        errdefer self.deinit(device);
        self.source = try bind(device, layout, sampler, source);
        while (self.count < count) {
            const side = self.levelSize(self.count);
            const texture = try device.createTexture(.{
                .label = "render3d picture reduction",
                .size = .{ .width = side.width, .height = side.height },
                .format = .rgba16_float,
                .usage = .{ .render_target = true, .sampled = true },
            });
            errdefer device.destroyTexture(texture);
            self.groups[self.count] = try bind(device, layout, sampler, texture);
            self.levels[self.count] = texture;
            self.count += 1;
        }
        return self;
    }

    fn bind(device: *rhi.Device, layout: rhi.BindGroupLayoutHandle, sampler: rhi.SamplerHandle, texture: rhi.TextureHandle) rhi.ResourceError!rhi.BindGroupHandle {
        return device.createBindGroup(.{ .label = "render3d picture reduction", .layout = layout, .entries = &.{
            .{ .binding = 0, .resource = .{ .sampled_texture = texture } },
            .{ .binding = 1, .resource = .{ .sampler = sampler } },
        } });
    }

    pub fn levelSize(self: Reduction, i: u32) Extent2D {
        const side = tone_mod.bloomSize(self.size.width, self.size.height, i + 1);
        return .{ .width = @max(side[0], 1), .height = @max(side[1], 1) };
    }

    /// What level `i` is drawn from.
    pub fn input(self: Reduction, i: u32) rhi.BindGroupHandle {
        return if (i == 0) self.source else self.groups[i - 1];
    }

    /// The smallest level, or the source when there is none.
    pub fn result(self: Reduction) rhi.BindGroupHandle {
        return self.input(self.count);
    }

    fn deinit(self: *Reduction, device: *rhi.Device) void {
        for (self.groups[0..self.count]) |g| device.destroyBindGroup(g);
        for (self.levels[0..self.count]) |t| device.destroyTexture(t);
        if (!self.source.isNone()) device.destroyBindGroup(self.source);
        self.* = .{};
    }
};

/// A request's life. One at a time: a second is refused until the first is answered.
pub const Phase = enum {
    idle,
    /// Asked for; the next frame prepared draws it.
    asked,
    /// Its frame is prepared, and records it. A frame abandoned after that leaves it here, and
    /// the next one prepared takes it over.
    prepared,
    /// Recorded, and waiting for its frame's slot to come round.
    drawn,
    /// The GPU is done with it.
    ready,
    /// Over, with no picture.
    failed,
};

/// The renderer's one capture: the request, and the targets made for the first and kept for the
/// next until the picture's or the window's size changes.
pub const State = struct {
    phase: Phase = .idle,
    size: Extent2D = .{ .width = 0, .height = 0 },
    polls: u32 = 0,
    why: NoPicture = .no_frame,
    slot: u32 = 0,
    frame: u64 = 0,

    /// The size the targets below were made for.
    made: Extent2D = .{ .width = 0, .height = 0 },
    target: rhi.TextureHandle = .none,
    /// The picture's rows, then the ticket.
    readback: rhi.BufferHandle = .none,
    /// The frame's number, which the picture's own command buffer copies in after its rows: only
    /// a frame the GPU ran leaves it there, so a frame that was recorded and then failed can
    /// never be answered with an older picture's bytes.
    ticket: rhi.BufferHandle = .none,
    plan: Plan = undefined,
    /// The frame, and the frame's bloom, halved; dropped with the HDR target.
    lit: Reduction = .{},
    glow: Reduction = .{},

    pub fn bytes(self: State) u64 {
        return @as(u64, self.size.width) * self.size.height * asset.Image.channels;
    }

    pub fn fail(self: *State, why: NoPicture) void {
        self.phase = .failed;
        self.why = why;
    }

    /// Called as each frame is prepared: `beginFrame` waited for whatever last used its slot.
    pub fn arrive(self: *State, frame: rhi.FrameContext) void {
        if (self.phase == .drawn and self.slot == frame.slot and frame.index > self.frame) self.phase = .ready;
    }

    pub fn makeTargets(self: *State, device: *rhi.Device) rhi.ResourceError!void {
        if (self.made.eql(self.size)) return;
        // What a refusal leaves half made is dropped here by the next, or by `deinit`.
        self.dropTargets(device);
        self.target = try device.createTexture(.{
            .label = "render3d picture",
            .size = .{ .width = self.size.width, .height = self.size.height },
            .format = format,
            .usage = .{ .render_target = true, .copy_src = true },
        });
        self.readback = try device.createBuffer(.{ .label = "render3d picture", .size = self.bytes() + @sizeOf(u64), .usage = .{ .copy_dst = true }, .memory = .readback });
        self.ticket = try device.createBuffer(.{ .label = "render3d picture ticket", .size = @sizeOf(u64), .usage = .{ .copy_src = true }, .memory = .upload });
        self.made = self.size;
    }

    /// The reductions this frame needs, `glow` only when it blooms.
    pub fn makeReductions(self: *State, device: *rhi.Device, layout: rhi.BindGroupLayoutHandle, sampler: rhi.SamplerHandle, hdr: rhi.TextureHandle, frame: Extent2D, bloom: ?rhi.TextureHandle) rhi.ResourceError!void {
        const n = self.plan.halvings;
        if (self.lit.source.isNone() or self.lit.count != n) {
            self.lit.deinit(device);
            self.lit = try .init(device, layout, sampler, hdr, frame, n);
        }
        // The chain's result is the frame's first half already.
        const texture = bloom orelse return;
        if (self.glow.source.isNone() or self.glow.count != n -| 1) {
            const side = tone_mod.bloomSize(frame.width, frame.height, 1);
            self.glow.deinit(device);
            self.glow = try .init(device, layout, sampler, texture, .{ .width = side[0], .height = side[1] }, n -| 1);
        }
    }

    pub fn dropReductions(self: *State, device: *rhi.Device) void {
        self.lit.deinit(device);
        self.glow.deinit(device);
    }

    /// Legal with the GPU still reading them: the device keeps what a submission uses (ADR-0035).
    pub fn dropTargets(self: *State, device: *rhi.Device) void {
        if (!self.target.isNone()) device.destroyTexture(self.target);
        if (!self.readback.isNone()) device.destroyBuffer(self.readback);
        if (!self.ticket.isNone()) device.destroyBuffer(self.ticket);
        self.target = .none;
        self.readback = .none;
        self.ticket = .none;
        self.made = .{ .width = 0, .height = 0 };
    }

    pub fn deinit(self: *State, device: *rhi.Device) void {
        self.dropReductions(device);
        self.dropTargets(device);
        self.* = .{};
    }
};

// -- tests ---------------------------------------------------------------------------

const testing = std.testing;

test "a picture's plan halves while two texels are left for each of its own, and crops from the middle" {
    const wide: Extent2D = .{ .width = 320, .height = 180 };
    const cases = [_]struct { frame: Extent2D, halvings: u32, viewport: [4]f32 }{
        // The same shape: the whole frame, at a half, a quarter and a twelfth.
        .{ .frame = .{ .width = 1280, .height = 720 }, .halvings = 2, .viewport = .{ 0, 0, 320, 180 } },
        .{ .frame = .{ .width = 639, .height = 360 }, .halvings = 0, .viewport = .{ 0, 0, 320, 180 } },
        .{ .frame = .{ .width = 3840, .height = 2160 }, .halvings = 3, .viewport = .{ 0, 0, 320, 180 } },
        // Twice as wide: half the frame lies outside, a quarter each side.
        .{ .frame = .{ .width = 2560, .height = 720 }, .halvings = 2, .viewport = .{ -160, 0, 640, 180 } },
        // Four by three: rows go, above and below.
        .{ .frame = .{ .width = 1280, .height = 960 }, .halvings = 2, .viewport = .{ 0, -30, 320, 240 } },
        // Smaller than the picture: magnified, never halved.
        .{ .frame = .{ .width = 160, .height = 90 }, .halvings = 0, .viewport = .{ 0, 0, 320, 180 } },
    };
    for (cases) |case| {
        const plan = Plan.of(case.frame, wide, 16384).?;
        try testing.expectEqual(case.halvings, plan.halvings);
        const v = plan.viewport;
        for (case.viewport, [_]f32{ v.x, v.y, v.width, v.height }) |want, got| try testing.expectApproxEqAbs(want, got, 0.3);
    }
    // A sliver's whole length would be a viewport no device draws.
    try testing.expect(Plan.of(.{ .width = 16384, .height = 16 }, wide, 16384) == null);
    try testing.expect(Plan.of(.{ .width = 16, .height = 16384 }, wide, 16384) == null);
}

test "a picture's sides are bounded" {
    for ([_][2]u32{ .{ 16, 16 }, .{ 320, 180 }, .{ 1024, 1024 } }) |s| try testing.expect(validSize(.{ .width = s[0], .height = s[1] }));
    for ([_][2]u32{ .{ 0, 0 }, .{ 320, 15 }, .{ 15, 180 }, .{ 1025, 180 }, .{ 320, 1025 }, .{ std.math.maxInt(u32), 180 } }) |s| {
        try testing.expect(!validSize(.{ .width = s[0], .height = s[1] }));
    }
}
