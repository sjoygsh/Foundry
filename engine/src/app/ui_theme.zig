//! A `foundry:ui_theme` record, resolved into what the kernel and the walker take
//! (ADR-0041 decision 3).
//!
//! A theme is content, so a mod re-skins a game's screens by overriding one record. This is
//! where the record meets the textures loaded now: its atlas and font are acquired by content
//! id, every patch and icon is checked against the atlas as loaded, and the result is a
//! `ui.Style`, a `ui.Skin`, the `UiFont` the walker draws with, and the walker's image table.
//!
//! **A theme that cannot be used is one warning and the host's fallback**, never a failed
//! frame, which is `solidRegion`'s rule. Any field wrong in any way refuses the whole theme
//! and names that field: a theme half-applied is a screen nobody designed. `app` cannot see
//! `debug`, and the kernel has no style of its own, so the fallback is the host's built-in
//! style (`mod-management.md` §10).
//!
//! **Resolve again whenever content changes.** A theme holds the textures it acquired, and a
//! reload may have replaced the record, its atlas or its font. The host releases the old
//! theme and resolves the new one, which is how a reload re-skins a running screen.
//!
//! Design: `docs/design/mod-management.md` §10.

const std = @import("std");
const core = @import("core");
const data = @import("data");
const asset = @import("asset");
const render2d = @import("render2d");
const ui = @import("ui");

const ui_draw = @import("ui_draw.zig");

const log = core.log.scoped(.ui_theme);

comptime {
    // Every font a language may name has a place in a face's chain.
    std.debug.assert(@import("locale").schemas.max_fonts <= render2d.max_fallbacks);
}

const Allocator = std.mem.Allocator;
const ContentId = core.ContentId;
const schema = asset.ui_theme;

/// How long an icon's name may be. A name is a key a game looks up, not text a player reads.
pub const max_icon_name = 64;

/// A theme, resolved. Holds its atlas and its font, a texture or a `foundry:font`, until
/// `deinit`.
pub const Theme = struct {
    style: ui.Style,
    skin: ui.Skin,
    font: ui_draw.Font,
    /// The window's pixels per point it was resolved at. A face's pixel size depends on it, so
    /// a host resolves again when the window's scale changes (`text.md` §8).
    pixel_scale: f32,
    /// The walker's image table (`UiDrawOptions.images`). Its only entry is the atlas. To draw a
    /// texture of its own beside it, a host gives the walker a table that starts with this one,
    /// and numbers its own from 1.
    images: [1]render2d.TextureHandle,
    held: [2]asset.AssetHandle,
    /// The face, when the theme names one: what `useFallbacks` points at the chosen
    /// language's fonts. In the arena, so it stays put when the theme moves.
    face: ?*ui_draw.Face = null,
    /// The fallback fonts held, in the arena for the same reason; `face.face.fallbacks`
    /// borrows the first `fallback_count`.
    fallback_slots: []asset.AssetHandle = &.{},
    fallback_count: u8 = 0,
    /// The icons' names, and the icons themselves.
    arena: std.heap.ArenaAllocator,

    /// Every patch and icon of the skin is drawn from this.
    pub const atlas: ui.ImageRef = .of(0);

    /// Releases the textures. `self` must not move while the skin or the table is in use:
    /// both point into it.
    pub fn deinit(self: *Theme, assets: *asset.Registry) void {
        self.releaseFallbacks(assets);
        for (self.held) |handle| assets.release(handle);
        self.arena.deinit();
        self.* = undefined;
    }

    /// Makes `fonts` the face's fallbacks (`localization.md` §7, ADR-0100): a glyph the face
    /// lacks is drawn from the first of them that has it. The fonts held before are released.
    /// A host passes the chosen language's (`Engine.localeFonts`) whenever the string
    /// generation moves, and again after resolving a theme. A font that does not load is said
    /// once and skipped, so the rest still draw; any past `render2d.max_fallbacks` are not
    /// used. A theme with a bitmap font has no chain, and holds nothing.
    pub fn useFallbacks(self: *Theme, gpa: Allocator, assets: *asset.Registry, fonts: []const ContentId) void {
        self.releaseFallbacks(assets);
        const face = self.face orelse return;
        for (fonts[0..@min(fonts.len, self.fallback_slots.len)]) |id| {
            const handle = assets.acquireOf(gpa, id, asset.schemas.font.id) catch |err| {
                log.warn("fallback font {f} cannot be used ({s}); it is skipped", .{ id, @errorName(err) });
                continue;
            };
            if (render2d.resolveFont(assets, handle) == null) {
                log.warn("fallback font {f} is not loaded; it is skipped", .{id});
                assets.release(handle);
                continue;
            }
            self.fallback_slots[self.fallback_count] = handle;
            self.fallback_count += 1;
        }
        face.face.fallbacks = self.fallback_slots[0..self.fallback_count];
    }

    fn releaseFallbacks(self: *Theme, assets: *asset.Registry) void {
        if (self.face) |face| face.face.fallbacks = &.{};
        for (self.fallback_slots[0..self.fallback_count]) |handle| assets.release(handle);
        self.fallback_count = 0;
    }

    /// The walker's options for a screen drawn with this theme.
    pub fn drawOptions(self: *const Theme, layer: i16) ui_draw.Options {
        return .{ .layer = layer, .images = &self.images };
    }
};

/// Resolves theme `id` against the content and textures loaded now, or returns null and adds
/// exactly one warning to `diags`, naming the theme and the first thing wrong with it. At one
/// pixel a point; `resolveAt` names the window's scale, which a theme with a face needs.
pub fn resolve(
    gpa: Allocator,
    store: *const data.Store,
    assets: *asset.Registry,
    renderer: *render2d.Renderer,
    id: ContentId,
    diags: *data.Diagnostics,
) Allocator.Error!?Theme {
    return resolveAt(gpa, store, assets, renderer, id, 1, diags);
}

/// `resolve` for a window of `pixel_scale` pixels per point (`platform.WindowInfo`): a face's
/// size in points becomes that many whole pixels, so its glyphs land one to one on the display.
pub fn resolveAt(
    gpa: Allocator,
    store: *const data.Store,
    assets: *asset.Registry,
    renderer: *render2d.Renderer,
    id: ContentId,
    pixel_scale: f32,
    diags: *data.Diagnostics,
) Allocator.Error!?Theme {
    var why: []const u8 = "";
    var label: []const u8 = "";
    return build(gpa, store, assets, renderer, id, pixel_scale, &why, &label) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        error.Refused => {
            // By its spelling when a record was found; a theme nobody loaded has only its hash.
            if (label.len != 0) {
                try diags.addFmt(gpa, .warning, .whole("<ui theme>"), 0, "", "ui theme '{s}' {s}; using the fallback style", .{ label, why });
            } else {
                try diags.addFmt(gpa, .warning, .whole("<ui theme>"), 0, "", "ui theme {f} {s}; using the fallback style", .{ id, why });
            }
            return null;
        },
    };
}

const Error = error{Refused} || Allocator.Error;

fn refuse(why: *[]const u8, reason: []const u8) error{Refused} {
    why.* = reason;
    return error.Refused;
}

/// One block of fields and the declaration it is read against.
const Block = struct {
    fields: data.fpk.Fields,
    decl: []const data.Field,

    fn index(self: Block, name: []const u8) ?u32 {
        for (self.decl, 0..) |f, i| if (std.mem.eql(u8, f.name, name)) return @intCast(i);
        return null;
    }

    fn float(self: Block, name: []const u8) ?f32 {
        const raw = (self.fields.floatAt(self.index(name) orelse return null) catch null) orelse return null;
        const narrowed: f32 = @floatCast(raw);
        return if (std.math.isFinite(narrowed)) narrowed else null;
    }

    fn uint(self: Block, name: []const u8) ?u32 {
        const raw = (self.fields.intAt(self.index(name) orelse return null) catch null) orelse return null;
        return std.math.cast(u32, raw);
    }

    fn string(self: Block, name: []const u8) ?[]const u8 {
        return (self.fields.stringAt(self.index(name) orelse return null) catch null) orelse null;
    }

    fn id(self: Block, name: []const u8) ?ContentId {
        return (self.fields.idAt(self.index(name) orelse return null) catch null) orelse null;
    }

    fn nested(self: Block, name: []const u8) ?Block {
        const i = self.index(name) orelse return null;
        const inner = (self.fields.nestedAt(i) catch null) orelse return null;
        return .{ .fields = inner, .decl = self.decl[i].type.nested };
    }

    /// A list of inline structs, with the structs' declaration.
    fn list(self: Block, name: []const u8) ?struct { items: data.fpk.List, decl: []const data.Field } {
        const i = self.index(name) orelse return null;
        const items = (self.fields.listAt(i) catch null) orelse return null;
        return .{ .items = items, .decl = self.decl[i].type.list.nested };
    }
};

fn build(
    gpa: Allocator,
    store: *const data.Store,
    assets: *asset.Registry,
    renderer: *render2d.Renderer,
    id: ContentId,
    pixel_scale: f32,
    why: *[]const u8,
    label: *[]const u8,
) Error!Theme {
    const record = store.lookup(id) orelse return refuse(why, "is not loaded");
    label.* = record.name;
    if (!record.schema.id.eql(schema.ui_theme.id)) return refuse(why, "is not a foundry:ui_theme record");
    const top: Block = .{ .fields = record.fields, .decl = record.schema.fields };

    // Every number before any texture, so a malformed theme acquires nothing.
    const text_scale = positive(top.float("text_scale")) orelse return refuse(why, "has a text_scale that is not a positive number");
    const line_height = positive(top.float("line_height")) orelse return refuse(why, "has a line_height that is not a positive number");
    const padding_x = nonNegative(top.float("padding_x")) orelse return refuse(why, "has a padding_x that is not a number of zero or more");
    const padding_y = nonNegative(top.float("padding_y")) orelse return refuse(why, "has a padding_y that is not a number of zero or more");
    const spacing = nonNegative(top.float("spacing")) orelse return refuse(why, "has a spacing that is not a number of zero or more");
    const patch_scale = positive(top.float("patch_scale")) orelse return refuse(why, "has a patch_scale that is not a positive number");
    var style_extras: struct { separator: ?f32 = null, scrollbar: ?f32 = null, disabled_alpha: ?f32 = null } = .{};
    if (top.index("separator")) |i| if (top.fields.present(i)) {
        style_extras.separator = nonNegative(top.float("separator")) orelse return refuse(why, "has a separator that is not a number of zero or more");
    };
    if (top.index("scrollbar")) |i| if (top.fields.present(i)) {
        style_extras.scrollbar = positive(top.float("scrollbar")) orelse return refuse(why, "has a scrollbar that is not a positive number");
    };
    if (top.index("disabled_alpha")) |i| if (top.fields.present(i)) {
        const a = top.float("disabled_alpha") orelse return refuse(why, "has a disabled_alpha that is not a number");
        if (a < 0 or a > 1) return refuse(why, "has a disabled_alpha outside 0 to 1");
        style_extras.disabled_alpha = a;
    };

    const motion = try motionOf(top, why);

    const colors = top.nested("colors") orelse return refuse(why, "has no colors");
    var palette: [schema.color_names.len]ui.Color = undefined;
    for (&palette, schema.color_names) |*c, name| {
        c.* = colorOf(colors.uint(name) orelse {
            why.* = "is missing a colour, or has one that is not 0xRRGGBBAA";
            return error.Refused;
        });
    }

    // Exactly one of a bitmap grid and, since version 2, a face.
    const has_font = if (top.index("font")) |i| top.fields.present(i) else false;
    const has_face = if (top.index("face")) |i| top.fields.present(i) else false;
    if (has_font and has_face) return refuse(why, "names both a font and a face");
    if (!has_font and !has_face) return refuse(why, "names neither a font nor a face");

    var grid: Grid = undefined;
    var face_numbers: FaceNumbers = undefined;
    if (has_font) {
        grid = try gridOf(top.nested("font") orelse return refuse(why, "has a font that cannot be read"), why);
    } else {
        face_numbers = try faceOf(top.nested("face") orelse return refuse(why, "has a face that cannot be read"), pixel_scale, why);
    }

    // The textures and the font, by content id and only as their own kinds.
    const atlas_id = top.id("atlas") orelse return refuse(why, "has no atlas");
    const atlas_handle = assets.acquireOf(gpa, atlas_id, asset.schemas.texture.id) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        else => return refuse(why, "has an atlas that is not a texture that loads"),
    };
    errdefer assets.release(atlas_handle);
    const font_handle = if (has_font) assets.acquireOf(gpa, grid.texture, asset.schemas.texture.id) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        else => return refuse(why, "has a font texture that is not a texture that loads"),
    } else assets.acquireOf(gpa, face_numbers.font, asset.schemas.font.id) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        else => return refuse(why, "has a face whose font is not a foundry:font that loads"),
    };
    errdefer assets.release(font_handle);

    const atlas_texture = textureOf(assets, atlas_handle);
    const atlas_size = renderer.textureSize(atlas_texture) orelse return refuse(why, "has an atlas with no texture behind it");
    var font_texture: render2d.TextureHandle = .none;
    var font_size: render2d.Extent2D = .{};
    if (has_font) {
        font_texture = textureOf(assets, font_handle);
        font_size = renderer.textureSize(font_texture) orelse return refuse(why, "has a font with no texture behind it");
        const rows = (grid.count + grid.columns - 1) / grid.columns;
        if (@as(u64, grid.columns) * grid.cell_w > font_size.width or @as(u64, rows) * grid.cell_h > font_size.height) {
            return refuse(why, "has a font grid larger than its texture");
        }
    } else if (render2d.resolveFont(assets, font_handle) == null) {
        return refuse(why, "has a face whose font is not loaded");
    }

    var arena: std.heap.ArenaAllocator = .init(gpa);
    errdefer arena.deinit();

    var skin: ui.Skin = .{
        .patch_scale = patch_scale,
        .positive = palette[7],
        .negative = palette[8],
        .warning = palette[9],
        .selection = palette[10],
    };
    if (top.list("patches")) |patches| {
        var k: u32 = 0;
        while (k < patches.items.len) : (k += 1) {
            const entry: Block = .{ .fields = (patches.items.nestedAt(k) catch null) orelse return refuse(why, "has a patch that cannot be read"), .decl = patches.decl };
            const part_name = entry.string("part") orelse return refuse(why, "has a patch with no part");
            // A part this engine does not know is one a later engine added: ignored, so a
            // theme written for it still loads here.
            const part = std.meta.stringToEnum(ui.SkinPart, part_name) orelse continue;
            if (skin.patches.get(part) != null) return refuse(why, "names one part twice");
            const source = sourceIn(entry, atlas_size) orelse return refuse(why, "has a patch that is empty or not inside its atlas");
            const insets: ui.Insets = .{
                .left = entry.uint("left") orelse 0,
                .top = entry.uint("top") orelse 0,
                .right = entry.uint("right") orelse 0,
                .bottom = entry.uint("bottom") orelse 0,
            };
            if (@as(u64, insets.left) + insets.right > source.w or @as(u64, insets.top) + insets.bottom > source.h) {
                return refuse(why, "has a patch whose insets are wider or taller than it");
            }
            skin.patches.set(part, .{ .source = source, .insets = insets });
        }
    }
    if (top.list("icons")) |icons| {
        const out = try arena.allocator().alloc(ui.SkinIcon, icons.items.len);
        for (out, 0..) |*slot, k| {
            const entry: Block = .{ .fields = (icons.items.nestedAt(@intCast(k)) catch null) orelse return refuse(why, "has an icon that cannot be read"), .decl = icons.decl };
            const name = entry.string("name") orelse return refuse(why, "has an icon with no name");
            if (name.len == 0 or name.len > max_icon_name) return refuse(why, "has an icon whose name is empty or too long");
            for (out[0..k]) |earlier| if (std.mem.eql(u8, earlier.name, name)) return refuse(why, "names one icon twice");
            const source = sourceIn(entry, atlas_size) orelse return refuse(why, "has an icon that is empty or not inside its atlas");
            slot.* = .{ .name = try arena.allocator().dupe(u8, name), .source = source };
        }
        skin.icons = out;
    }

    var face_out: ?*ui_draw.Face = null;
    var fallback_slots: []asset.AssetHandle = &.{};
    const font: ui_draw.Font = if (has_font) .{ .bitmap = .{
        .font = .{
            .glyphs = render2d.Region.whole(font_texture, font_size),
            .cell = .{ .width = grid.cell_w, .height = grid.cell_h },
            .columns = grid.columns,
            .first_codepoint = @intCast(grid.first),
            .glyph_count = grid.count,
        },
        .letter_spacing = grid.letter_spacing,
        .line_spacing = grid.line_spacing,
    } } else blk: {
        // In the arena, so the measurer's pointer to it survives the theme being moved.
        const face = try arena.allocator().create(ui_draw.Face);
        face.* = .{
            .assets = assets,
            .face = .{ .font = font_handle, .pixel_size = face_numbers.pixel_size },
            .pixel_scale = pixel_scale,
            .letter_spacing = face_numbers.letter_spacing,
            .line_spacing = face_numbers.line_spacing,
        };
        face_out = face;
        fallback_slots = try arena.allocator().alloc(asset.AssetHandle, render2d.max_fallbacks);
        break :blk .{ .face = face };
    };
    var style: ui.Style = .{
        .font = font.metrics(),
        .text_scale = text_scale,
        .line_height = line_height,
        .padding = .init(padding_x, padding_y),
        .spacing = spacing,
        .text = palette[0],
        .text_dim = palette[1],
        .surface = palette[2],
        .control = palette[3],
        .control_hot = palette[4],
        .control_active = palette[5],
        .accent = palette[6],
    };
    if (style_extras.separator) |v| style.separator_thickness = v;
    if (style_extras.scrollbar) |v| style.scrollbar = v;
    if (style_extras.disabled_alpha) |v| style.disabled_alpha = v;
    style.transitions = motion.transitions;
    if (motion.tooltip_delay) |v| style.tooltip_delay = v;
    if (motion.tooltip_width) |v| style.tooltip_width = v;
    if (motion.focus) |c| style.focus = c;
    if (motion.scrim) |c| style.scrim = c;

    return .{
        .style = style,
        .skin = skin,
        .font = font,
        .pixel_scale = pixel_scale,
        .images = .{atlas_texture},
        .held = .{ atlas_handle, font_handle },
        .face = face_out,
        .fallback_slots = fallback_slots,
        .arena = arena,
    };
}

/// Version 3's motion, tooltips and colours, checked; a version 1 or 2 record has none of them,
/// and every one is then `ui.Style`'s default.
const Motion = struct {
    transitions: ui.Transitions = .{},
    tooltip_delay: ?f32 = null,
    tooltip_width: ?f32 = null,
    focus: ?ui.Color = null,
    scrim: ?ui.Color = null,
};

/// The longest a transition or a tooltip's delay may be. Longer is a screen that seems stuck,
/// and a mistake more often than a choice.
pub const max_seconds: f32 = 10;

fn motionOf(top: Block, why: *[]const u8) Error!Motion {
    var out: Motion = .{};
    if (present(top, "transitions")) {
        const block = top.nested("transitions") orelse return refuse(why, "has transitions that cannot be read");
        inline for (.{ "hover", "press", "popup", "screen" }) |field| {
            @field(out.transitions, field) = seconds(block.float(field)) orelse
                return refuse(why, "has a transition that is not a number of seconds from 0 to 10");
        }
    }
    if (present(top, "tooltip")) {
        const block = top.nested("tooltip") orelse return refuse(why, "has a tooltip block that cannot be read");
        out.tooltip_delay = seconds(block.float("delay")) orelse return refuse(why, "has a tooltip delay that is not a number of seconds from 0 to 10");
        out.tooltip_width = positive(block.float("width")) orelse return refuse(why, "has a tooltip width that is not a positive number");
    }
    if (present(top, "focus")) out.focus = colorOf(top.uint("focus") orelse return refuse(why, "has a focus colour that is not 0xRRGGBBAA"));
    if (present(top, "scrim")) out.scrim = colorOf(top.uint("scrim") orelse return refuse(why, "has a scrim colour that is not 0xRRGGBBAA"));
    return out;
}

fn present(block: Block, name: []const u8) bool {
    const i = block.index(name) orelse return false;
    return block.fields.present(i);
}

fn seconds(v: ?f32) ?f32 {
    const value = v orelse return null;
    return if (value >= 0 and value <= max_seconds) value else null;
}

/// A version 1 font block's grid, checked.
const Grid = struct {
    texture: ContentId,
    cell_w: u32,
    cell_h: u32,
    columns: u32,
    first: u32,
    count: u32,
    letter_spacing: f32,
    line_spacing: f32,
};

fn gridOf(block: Block, why: *[]const u8) Error!Grid {
    const cell_w = block.uint("cell_w") orelse 0;
    const cell_h = block.uint("cell_h") orelse 0;
    const columns = block.uint("columns") orelse 0;
    const count = block.uint("count") orelse 0;
    if (cell_w == 0 or cell_h == 0 or columns == 0 or count == 0) {
        return refuse(why, "has a font whose cell, columns or count is not a positive whole number");
    }
    const first = block.uint("first") orelse return refuse(why, "has a font whose first codepoint is not a number");
    if (@as(u64, first) + count - 1 > 0x10FFFF) return refuse(why, "has a font whose glyphs run past the last codepoint");
    return .{
        .texture = block.id("texture") orelse return refuse(why, "has a font with no texture"),
        .cell_w = cell_w,
        .cell_h = cell_h,
        .columns = columns,
        .first = first,
        .count = count,
        .letter_spacing = block.float("letter_spacing") orelse 0,
        .line_spacing = block.float("line_spacing") orelse 0,
    };
}

/// A version 2 face block, checked, with its size in whole pixels at the window's scale.
const FaceNumbers = struct {
    font: ContentId,
    pixel_size: u16,
    letter_spacing: f32,
    line_spacing: f32,
};

fn faceOf(block: Block, pixel_scale: f32, why: *[]const u8) Error!FaceNumbers {
    const size = positive(block.float("size")) orelse return refuse(why, "has a face whose size is not a positive number");
    if (!(std.math.isFinite(pixel_scale) and pixel_scale > 0)) return refuse(why, "was resolved at a window scale that is not a positive number");
    const pixels = @round(size * pixel_scale);
    if (!(pixels >= @as(f32, @floatFromInt(render2d.glyphs.min_pixel_size)) and pixels <= @as(f32, @floatFromInt(render2d.glyphs.max_pixel_size)))) {
        return refuse(why, "has a face whose size is outside 4 to 256 pixels at this window's scale");
    }
    return .{
        .font = block.id("font") orelse return refuse(why, "has a face with no font"),
        .pixel_size = @intFromFloat(pixels),
        .letter_spacing = block.float("letter_spacing") orelse 0,
        .line_spacing = block.float("line_spacing") orelse 0,
    };
}

/// A patch's or an icon's rectangle, when it is non-empty and wholly inside the atlas.
fn sourceIn(entry: Block, size: render2d.Extent2D) ?ui.ImageSource {
    const x = entry.uint("x") orelse return null;
    const y = entry.uint("y") orelse return null;
    const w = entry.uint("w") orelse return null;
    const h = entry.uint("h") orelse return null;
    if (w == 0 or h == 0) return null;
    if (@as(u64, x) + w > size.width or @as(u64, y) + h > size.height) return null;
    return .{ .image = Theme.atlas, .x = x, .y = y, .w = w, .h = h };
}

fn positive(v: ?f32) ?f32 {
    const value = v orelse return null;
    return if (value > 0) value else null;
}

fn nonNegative(v: ?f32) ?f32 {
    const value = v orelse return null;
    return if (value >= 0) value else null;
}

/// `0xRRGGBBAA` in sRGB, into the kernel's linear light through the renderer's own transfer
/// function: above the seam, where the conversion belongs (`ui/style.zig`).
fn colorOf(packed_rgba: u32) ui.Color {
    const c = render2d.Color.srgb8(
        @truncate(packed_rgba >> 24),
        @truncate(packed_rgba >> 16),
        @truncate(packed_rgba >> 8),
        @truncate(packed_rgba),
    );
    return .{ .r = c.r, .g = c.g, .b = c.b, .a = c.a };
}

/// The registry holds a loader's product as one opaque word; `render2d` put a
/// `TextureHandle` there.
fn textureOf(assets: *asset.Registry, handle: asset.AssetHandle) render2d.TextureHandle {
    const payload = assets.payloadOf(handle) orelse return .none;
    return payload.asHandle(render2d.TextureHandle);
}

const testing = std.testing;

test "a packed colour is sRGB, converted by the renderer's own function" {
    const c = colorOf(0xffe2b4f0);
    const want = render2d.Color.srgb8(0xff, 0xe2, 0xb4, 0xf0);
    try testing.expectEqual(want.r, c.r);
    try testing.expectEqual(want.g, c.g);
    try testing.expectEqual(want.b, c.b);
    try testing.expectEqual(want.a, c.a);
}
