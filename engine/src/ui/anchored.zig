//! Anchored widgets: a region of labels centred above a screen point the game gives
//! (`docs/design/game-ui.md` §11.3, ADR-0098), a name over a character's head.
//!
//! **The kernel never sees a camera.** The game projects a world position with its own camera
//! and says how large; the kernel draws there. Text depth-tested in the world is M144's.
//!
//! **A label, not a control:** it is described into the base layer, under every popup, takes
//! no input and is never focusable. Its text carries `distance`, since its scale changes as the
//! thing it follows moves, and coverage would rasterize a new size every frame.
//!
//! **Centred by what it drew last frame:** a cursor region grows down from its top and gives
//! every row its whole width, so the region measures the box of the commands it recorded, keeps
//! it in its widget state and places this frame's from it. The first frame, with no box yet, is
//! described invisible rather than in the wrong place.

const std = @import("std");
const core = @import("core");

const Rect = core.math.Rect;
const Vec2 = core.math.Vec2;
const Context = @import("context.zig").Context;
const Id = @import("id.zig").Id;
const Style = @import("style.zig").Style;
const Allocator = std.mem.Allocator;

/// What `endAnchored` restores.
pub const Anchored = struct {
    id: Id,
    style: Style,
    fade: f32,
    distance: bool,
    scopes: u32,
    /// The region's top-left, and the first command it recorded.
    origin: Vec2,
    first: usize,
};

/// Opens a vertical region for `id` whose contents are centred above `point`, their bottom on
/// it, everything in it `scale` times as large. Pair with `endAnchored`.
pub fn beginAnchored(ctx: *Context, id: Id, point: Vec2, scale: f32) Allocator.Error!Anchored {
    const s = if (std.math.isFinite(scale) and scale > 0) scale else 1;
    var saved: Anchored = .{
        .id = id,
        .style = ctx.style,
        .fade = ctx.list.fade,
        .distance = ctx.list.distance,
        .scopes = ctx.list.suspendScopes(),
        .origin = .zero,
        .first = 0,
    };
    saved.first = ctx.list.commands.items.len;
    ctx.style.text_scale *= s;
    ctx.style.line_height *= s;
    ctx.style.padding = .init(ctx.style.padding.x * s, ctx.style.padding.y * s);
    ctx.style.spacing *= s;
    ctx.style.separator_thickness *= s;
    ctx.list.distance = true;
    ctx.anchored_depth += 1;

    // `extent` is twice the centre of what it drew across, and its bottom down, both from the
    // region's top-left: so the region's x puts that centre on the point and its bottom on it.
    const extent = ctx.stateOf(id).extent;
    if (extent.x <= 0 and extent.y <= 0) ctx.list.fade = 0;
    const at: Vec2 = if (std.math.isFinite(point.x) and std.math.isFinite(point.y)) point else .zero;
    // As wide as the viewport, so nothing inside wraps to the region.
    const bounds: Rect = .init(at.x - extent.x / 2, at.y - extent.y, ctx.viewport.w, ctx.viewport.h);
    saved.origin = .init(bounds.x, bounds.y);
    try ctx.beginRegion(bounds, .vertical, ctx.style.spacing, id);
    return saved;
}

pub fn endAnchored(ctx: *Context, anchored: Anchored) void {
    // The box of what it recorded, its text measured as the kernel measured it to draw it.
    var lo: Vec2 = .init(std.math.inf(f32), std.math.inf(f32));
    var hi: Vec2 = .init(-std.math.inf(f32), -std.math.inf(f32));
    const items = ctx.list.commands.items;
    for (items[@min(anchored.first, items.len)..]) |c| {
        const r: ?Rect = switch (c) {
            .rect => |x| x.bounds,
            .image => |x| x.bounds,
            .nine_slice => |x| x.bounds,
            .text => |x| blk: {
                const size = ctx.style.font.measureIn(ctx.list.textOf(x.text), x.scale, x.wrap);
                break :blk .init(x.at.x, x.at.y, size.x, size.y);
            },
            .clip_push, .clip_pop => null,
        };
        if (r) |b| {
            lo = .init(@min(lo.x, b.x), @min(lo.y, b.y));
            hi = .init(@max(hi.x, b.x + b.w), @max(hi.y, b.y + b.h));
        }
    }
    ctx.stateOf(anchored.id).extent = if (hi.x >= lo.x)
        .init((lo.x - anchored.origin.x) + (hi.x - anchored.origin.x), hi.y - anchored.origin.y)
    else
        .zero;
    _ = ctx.endRegion();
    ctx.style = anchored.style;
    ctx.list.fade = anchored.fade;
    ctx.list.distance = anchored.distance;
    ctx.list.resumeScopes(anchored.scopes);
    ctx.anchored_depth -|= 1;
}

// -- tests ---------------------------------------------------------------------------

const testing = std.testing;
const Input = @import("input.zig").Input;
const widget = @import("widget.zig");
const popup = @import("popup.zig");

fn testStyle() Style {
    return .{
        .font = .{ .cell = .init(8, 8) },
        .line_height = 20,
        .padding = .init(4, 4),
        .spacing = 2,
        .text = .white,
        .text_dim = .white,
        .surface = .black,
        .control = .black,
        .control_hot = .black,
        .control_active = .black,
        .accent = .white,
    };
}

const viewport: Rect = .init(0, 0, 800, 600);

fn label(ctx: *Context, point: Vec2, scale: f32, frame: u64) !void {
    var input = Input.at(point, .up);
    input.frame = frame;
    ctx.begin(input, viewport);
    const a = try beginAnchored(ctx, Id.root.child("name"), point, scale);
    try widget.label(ctx, "Knight");
    endAnchored(ctx, a);
    ctx.end();
}

fn textOf(ctx: *const Context) ?@import("draw.zig").TextCommand {
    for (ctx.list.items()) |c| switch (c) {
        .text => |t| return t,
        else => {},
    };
    return null;
}

test "an anchored label is centred above its point, scaled, and carries distance" {
    var ctx: Context = .init(testing.allocator, testStyle());
    defer ctx.deinit();
    const point: Vec2 = .init(400, 300);

    // The first frame knows no size: it is described, invisible.
    try label(&ctx, point, 2, 1);
    try testing.expectEqual(@as(f32, 0), textOf(&ctx).?.color.a);
    // The next is placed by what the first drew: "Knight" is 6 cells of 8, at twice the scale
    // 96 wide and 16 tall, centred on the point with its bottom on it.
    try label(&ctx, point, 2, 2);
    const t = textOf(&ctx).?;
    try testing.expectEqual(@as(f32, 1), t.color.a);
    try testing.expect(t.distance);
    try testing.expectEqual(@as(f32, 2), t.scale);
    try testing.expectEqual(@as(f32, 400 - 48), t.at.x);
    try testing.expectEqual(@as(f32, 300 - 16), t.at.y);
    // It follows its point frame to frame.
    try label(&ctx, .init(100, 200), 2, 3);
    try testing.expectEqual(Vec2.init(100 - 48, 200 - 16), textOf(&ctx).?.at);
    // And the style is the caller's again.
    try testing.expectEqual(@as(f32, 1), ctx.style.text_scale);
    try testing.expectEqual(@as(f32, 20), ctx.style.line_height);
}

test "an anchored region takes no input, no focus, and stays under an open popup" {
    var ctx: Context = .init(testing.allocator, testStyle());
    defer ctx.deinit();
    ctx.openPopup(Id.root.child("menu"));
    var described: u32 = 0;
    for (1..4) |frame| {
        var input = Input.at(.init(400, 290), if (frame == 3) .pressed else .up);
        input.frame = frame;
        input.nav.next = true;
        ctx.begin(input, viewport);
        if (try popup.beginPopup(&ctx, Id.root.child("menu"), .init(0, 0, 10, 10), .init(100, 100), .below)) {
            // Described from inside the popup, it still paints in the base.
            described += 1;
            const a = try beginAnchored(&ctx, Id.root.child("tag"), .init(400, 300), 1);
            try testing.expect(!try widget.button(&ctx, Id.root.child("inside"), "Press"));
            try testing.expectEqual(@as(u32, 0), ctx.list.scopeDepth());
            endAnchored(&ctx, a);
            try testing.expectEqual(@as(u32, 1), ctx.list.scopeDepth());
            try popup.endPopup(&ctx);
        }
        ctx.end();
        try testing.expect(ctx.focus != Id.root.child("inside"));
        try testing.expect(ctx.hot != Id.root.child("inside"));
    }
    // The popup was open for every frame but the last, whose press outside it closes it.
    try testing.expect(described >= 2);
}
