//! Small, bounded SPIR-V inspection used by the Vulkan shader producer and runtime.
//!
//! This is deliberately not a reflection framework. Foundry has a small fixed set of engine-owned stages and
//! needs two things: refuse bytes that are not a SPIR-V module before a driver sees them,
//! and keep the handful of shader-visible locations, descriptor bindings and block offsets
//! in agreement with `docs/design/rhi.md` §9. Content shader reflection remains future
//! material-system work (ADR-0038).

const std = @import("std");

pub const Error = error{
    Misaligned,
    TooShort,
    BadMagic,
    UnsupportedVersion,
    InvalidHeader,
    MalformedInstruction,
    UnterminatedString,
    MissingEntry,
    DecorationMismatch,
};

pub const Stage = enum(u32) {
    vertex = 0,
    fragment = 4,
};

pub const Profile = enum {
    sprite_vertex,
    sprite_fragment,
    quad_vertex,
    quad_fragment,
    unlit_vertex,
    unlit_color_vertex,
    unlit_uv_vertex,
    unlit_uv_color_vertex,
    unlit_fragment,
    unlit_mask_fragment,
    lit_vertex_0,
    lit_vertex_1,
    lit_vertex_2,
    lit_vertex_3,
    lit_vertex_4,
    lit_vertex_5,
    lit_vertex_6,
    lit_vertex_7,
    lit_fragment_0,
    lit_fragment_1,
    lit_fragment_2,
    lit_fragment_3,
    tone_vertex,
    shadow_vertex_0,
    shadow_vertex_1,
    shadow_vertex_2,
    shadow_vertex_3,
    shadow_fragment_0,
    shadow_fragment_1,
    shadow_fragment_2,
    tone_fragment,
    particle_fragment,
    particle_mask_fragment,
    // M41's sky pass (`environment.md` §9).
    sky_vertex,
    sky_fragment,
    // M42's bloom chain (`tone.md` §6), drawn by the tone pass's vertex stage.
    bloom_down,
    bloom_up,
    // M41's layered-texture readback tests in the backend, not engine shading (`environment.md` §3).
    layered_vertex,
    cube_fragment,
    array_fragment,
    // M43's glyph pipeline (`text.md` §7); its vertex stage is `sprite_vertex`.
    glyph_fragment,
    // M44's distance glyphs (`game-ui.md` §11.2), the same bindings as `glyph_fragment`.
    glyph_sdf_fragment,
};

const magic: u32 = 0x0723_0203;
const max_version: u32 = 0x0001_0600;
const header_words: usize = 5;
const max_ids: u32 = 1 << 20;

const Op = struct {
    const name: u16 = 5;
    const entry_point: u16 = 15;
    const type_image: u16 = 25;
    const type_sampler: u16 = 26;
    const type_pointer: u16 = 32;
    const variable: u16 = 59;
    const decorate: u16 = 71;
    const member_decorate: u16 = 72;
};

const Decoration = struct {
    const block: u32 = 2;
    const col_major: u32 = 5;
    const matrix_stride: u32 = 7;
    const location: u32 = 30;
    const binding: u32 = 33;
    const descriptor_set: u32 = 34;
    const offset: u32 = 35;
};

const Storage = struct {
    const uniform_constant: u32 = 0;
    const input: u32 = 1;
    const uniform: u32 = 2;
    const output: u32 = 3;
    const push_constant: u32 = 9;
};

const Instruction = struct {
    at: usize,
    words: usize,
    opcode: u16,
};

fn word(bytes: []const u8, index: usize) u32 {
    return std.mem.readInt(u32, bytes[index * 4 ..][0..4], .little);
}

fn instruction(bytes: []const u8, at: usize) Error!Instruction {
    const first = word(bytes, at);
    const count: usize = first >> 16;
    if (count == 0 or count > bytes.len / 4 - at) return error.MalformedInstruction;
    return .{ .at = at, .words = count, .opcode = @truncate(first) };
}

/// Checks only the SPIR-V envelope and instruction bounds. Semantic validity remains the
/// pinned `spirv-val` producer's job; this guard keeps malformed caller bytes away from Vulkan.
pub fn validate(bytes: []const u8) Error!void {
    if (bytes.len % 4 != 0) return error.Misaligned;
    if (bytes.len < header_words * 4) return error.TooShort;
    if (word(bytes, 0) != magic) return error.BadMagic;
    const version = word(bytes, 1);
    if (version == 0 or version > max_version) return error.UnsupportedVersion;
    if (word(bytes, 3) == 0 or word(bytes, 3) > max_ids or word(bytes, 4) != 0) {
        return error.InvalidHeader;
    }

    var at: usize = header_words;
    while (at < bytes.len / 4) {
        const inst = try instruction(bytes, at);
        at += inst.words;
    }
}

fn stringEquals(bytes: []const u8, first_word: usize, end_word: usize, expected: []const u8) Error!bool {
    var index: usize = 0;
    var at = first_word * 4;
    const end = end_word * 4;
    while (at < end) : (at += 1) {
        const byte = bytes[at];
        if (byte == 0) return index == expected.len;
        if (index >= expected.len or byte != expected[index]) return false;
        index += 1;
    }
    return error.UnterminatedString;
}

pub fn hasEntry(bytes: []const u8, stage: Stage, name: []const u8) Error!bool {
    try validate(bytes);
    var at: usize = header_words;
    while (at < bytes.len / 4) {
        const inst = try instruction(bytes, at);
        if (inst.opcode == Op.entry_point and inst.words >= 4 and
            word(bytes, at + 1) == @intFromEnum(stage) and
            try stringEquals(bytes, at + 3, at + inst.words, name)) return true;
        at += inst.words;
    }
    return false;
}

fn namedId(bytes: []const u8, name: []const u8) Error!?u32 {
    var at: usize = header_words;
    while (at < bytes.len / 4) {
        const inst = try instruction(bytes, at);
        if (inst.opcode == Op.name and inst.words >= 3 and
            try stringEquals(bytes, at + 2, at + inst.words, name)) return word(bytes, at + 1);
        at += inst.words;
    }
    return null;
}

fn decorationValue(bytes: []const u8, target: u32, decoration: u32) Error!?u32 {
    var at: usize = header_words;
    while (at < bytes.len / 4) {
        const inst = try instruction(bytes, at);
        if (inst.opcode == Op.decorate and inst.words >= 4 and
            word(bytes, at + 1) == target and word(bytes, at + 2) == decoration)
        {
            return word(bytes, at + 3);
        }
        at += inst.words;
    }
    return null;
}

fn hasDecoration(bytes: []const u8, target: u32, decoration: u32) Error!bool {
    var at: usize = header_words;
    while (at < bytes.len / 4) {
        const inst = try instruction(bytes, at);
        if (inst.opcode == Op.decorate and inst.words >= 3 and
            word(bytes, at + 1) == target and word(bytes, at + 2) == decoration) return true;
        at += inst.words;
    }
    return false;
}

fn variableStorage(bytes: []const u8, target: u32) Error!?u32 {
    var at: usize = header_words;
    while (at < bytes.len / 4) {
        const inst = try instruction(bytes, at);
        if (inst.opcode == Op.variable and inst.words >= 4 and word(bytes, at + 2) == target) {
            return word(bytes, at + 3);
        }
        at += inst.words;
    }
    return null;
}

fn hasLocatedVariable(bytes: []const u8, location: u32, storage: u32) Error!bool {
    var at: usize = header_words;
    while (at < bytes.len / 4) {
        const inst = try instruction(bytes, at);
        if (inst.opcode == Op.decorate and inst.words >= 4 and
            word(bytes, at + 2) == Decoration.location and word(bytes, at + 3) == location)
        {
            if ((try variableStorage(bytes, word(bytes, at + 1))) == storage) return true;
        }
        at += inst.words;
    }
    return false;
}

fn bindingVariable(bytes: []const u8, set: u32, binding: u32, storage: u32) Error!?u32 {
    var at: usize = header_words;
    while (at < bytes.len / 4) {
        const inst = try instruction(bytes, at);
        if (inst.opcode == Op.decorate and inst.words >= 4 and
            word(bytes, at + 2) == Decoration.descriptor_set and word(bytes, at + 3) == set)
        {
            const target = word(bytes, at + 1);
            if ((try decorationValue(bytes, target, Decoration.binding)) == binding and
                (try variableStorage(bytes, target)) == storage) return target;
        }
        at += inst.words;
    }
    return null;
}

fn variablePointsTo(bytes: []const u8, variable: u32, storage: u32, pointee: u32) Error!bool {
    var pointer: ?u32 = null;
    var at: usize = header_words;
    while (at < bytes.len / 4) {
        const inst = try instruction(bytes, at);
        if (inst.opcode == Op.variable and inst.words >= 4 and
            word(bytes, at + 2) == variable and word(bytes, at + 3) == storage)
        {
            pointer = word(bytes, at + 1);
            break;
        }
        at += inst.words;
    }
    const pointer_id = pointer orelse return false;
    at = header_words;
    while (at < bytes.len / 4) {
        const inst = try instruction(bytes, at);
        if (inst.opcode == Op.type_pointer and inst.words >= 4 and
            word(bytes, at + 1) == pointer_id and word(bytes, at + 2) == storage and
            word(bytes, at + 3) == pointee) return true;
        at += inst.words;
    }
    return false;
}

fn bindingHasType(bytes: []const u8, set: u32, binding: u32, storage: u32, type_opcode: u16) Error!bool {
    const variable = try bindingVariable(bytes, set, binding, storage) orelse return false;
    var at: usize = header_words;
    while (at < bytes.len / 4) {
        const inst = try instruction(bytes, at);
        if (inst.opcode == type_opcode and inst.words >= 2 and
            try variablePointsTo(bytes, variable, storage, word(bytes, at + 1))) return true;
        at += inst.words;
    }
    return false;
}

/// Whether a set's binding is a 2D arrayed image: `OpTypeImage`'s `Dim` is 2D (1) and its
/// `Arrayed` operand is 1.
fn bindingIsArrayed2d(bytes: []const u8, set: u32, binding: u32) Error!bool {
    const storage = Storage.uniform_constant;
    const variable = try bindingVariable(bytes, set, binding, storage) orelse return false;
    var at: usize = header_words;
    while (at < bytes.len / 4) {
        const inst = try instruction(bytes, at);
        if (inst.opcode == Op.type_image and inst.words >= 9 and
            word(bytes, at + 3) == 1 and word(bytes, at + 5) == 1 and
            try variablePointsTo(bytes, variable, storage, word(bytes, at + 1))) return true;
        at += inst.words;
    }
    return false;
}

fn hasMemberDecoration(
    bytes: []const u8,
    target: u32,
    member: u32,
    decoration: u32,
    value: ?u32,
) Error!bool {
    var at: usize = header_words;
    while (at < bytes.len / 4) {
        const inst = try instruction(bytes, at);
        if (inst.opcode == Op.member_decorate and inst.words >= 4 and
            word(bytes, at + 1) == target and word(bytes, at + 2) == member and
            word(bytes, at + 3) == decoration)
        {
            if (value == null) return true;
            if (inst.words >= 5 and word(bytes, at + 4) == value.?) return true;
        }
        at += inst.words;
    }
    return false;
}

fn require(ok: bool) Error!void {
    if (!ok) return error.DecorationMismatch;
}

fn requireConstants(bytes: []const u8, tint: bool) Error!void {
    const id = try namedId(bytes, "Constants") orelse return error.DecorationMismatch;
    try require(try hasDecoration(bytes, id, Decoration.block));
    var has_push_variable = false;
    var at: usize = header_words;
    while (at < bytes.len / 4) {
        const inst = try instruction(bytes, at);
        if (inst.opcode == Op.variable and inst.words >= 4 and word(bytes, at + 3) == Storage.push_constant and
            try variablePointsTo(bytes, word(bytes, at + 2), Storage.push_constant, id))
        {
            has_push_variable = true;
            break;
        }
        at += inst.words;
    }
    try require(has_push_variable);
    try require(try hasMemberDecoration(bytes, id, 0, Decoration.offset, 0));
    try require(try hasMemberDecoration(bytes, id, 0, Decoration.col_major, null));
    try require(try hasMemberDecoration(bytes, id, 0, Decoration.matrix_stride, 16));
    if (tint) try require(try hasMemberDecoration(bytes, id, 1, Decoration.offset, 64));
}

fn requireFrameMatrix(bytes: []const u8) Error!void {
    const id = try namedId(bytes, "Frame") orelse return error.DecorationMismatch;
    try require(try hasDecoration(bytes, id, Decoration.block));
    try require(try hasMemberDecoration(bytes, id, 0, Decoration.offset, 0));
    try require(try hasMemberDecoration(bytes, id, 0, Decoration.col_major, null));
    try require(try hasMemberDecoration(bytes, id, 0, Decoration.matrix_stride, 16));
    const variable = try bindingVariable(bytes, 0, 0, Storage.uniform) orelse
        return error.DecorationMismatch;
    try require(try variablePointsTo(bytes, variable, Storage.uniform, id));
}

fn requireUnlitVertex(bytes: []const u8, uv: bool, color: bool) Error!void {
    try requireMeshVertex(bytes, uv, color);
    try requireLightFrame(bytes);
}

/// A caster's light matrix arrives folded into its constants, so it reads no frame uniform
/// (`shadows-cascaded.md` §4).
fn requireShadowVertex(bytes: []const u8, uv: bool, color: bool) Error!void {
    try requireMeshVertex(bytes, uv, color);
    try require(try bindingVariable(bytes, 0, 0, Storage.uniform) == null);
}

fn requireMeshVertex(bytes: []const u8, uv: bool, color: bool) Error!void {
    try require(try hasLocatedVariable(bytes, 0, Storage.input));
    if (uv) try require(try hasLocatedVariable(bytes, 3, Storage.input));
    if (color) try require(try hasLocatedVariable(bytes, 5, Storage.input));
    inline for (0..2) |location| try require(try hasLocatedVariable(bytes, location, Storage.output));
    try requireConstants(bytes, false);
    const constants = try namedId(bytes, "Constants") orelse return error.DecorationMismatch;
    try require(try hasMemberDecoration(bytes, constants, 1, Decoration.offset, 64));
    try require(try hasMemberDecoration(bytes, constants, 1, Decoration.matrix_stride, 16));
}

fn requireLightFrame(bytes: []const u8) Error!void {
    try requireFrameMatrix(bytes);
    const frame = try namedId(bytes, "Frame") orelse return error.DecorationMismatch;
    // `lighting.FrameUniform`'s fourth layout (`environment.md` §8).
    inline for (.{ .{ 1, 64 }, .{ 2, 80 }, .{ 3, 96 }, .{ 4, 112 }, .{ 5, 128 }, .{ 6, 144 }, .{ 7, 160 }, .{ 8, 672 }, .{ 9, 1184 }, .{ 10, 3232 }, .{ 11, 4256 }, .{ 12, 4400 } }) |field|
        try require(try hasMemberDecoration(bytes, frame, field[0], Decoration.offset, field[1]));
    const light = try namedId(bytes, "PackedLight") orelse return error.DecorationMismatch;
    inline for (0..4) |member|
        try require(try hasMemberDecoration(bytes, light, member, Decoration.offset, member * 16));
}

fn requireUnlitFragment(bytes: []const u8) Error!void {
    inline for (0..2) |location| try require(try hasLocatedVariable(bytes, location, Storage.input));
    try require(try hasLocatedVariable(bytes, 0, Storage.output));
    const material = try namedId(bytes, "Material") orelse return error.DecorationMismatch;
    try require(try hasDecoration(bytes, material, Decoration.block));
    try require(try hasMemberDecoration(bytes, material, 0, Decoration.offset, 0));
    try require(try hasMemberDecoration(bytes, material, 1, Decoration.offset, 16));
    const variable = try bindingVariable(bytes, 2, 0, Storage.uniform) orelse return error.DecorationMismatch;
    try require(try variablePointsTo(bytes, variable, Storage.uniform, material));
    try require(try bindingHasType(bytes, 2, 1, Storage.uniform_constant, Op.type_image));
    try require(try bindingHasType(bytes, 2, 2, Storage.uniform_constant, Op.type_sampler));
}

/// The profiles are the complete engine-owned shader ABI. This stays a bounded agreement
/// check rather than becoming a general reflection system.
pub fn validateProfile(bytes: []const u8, profile: Profile) Error!void {
    try validate(bytes);
    const stage: Stage = switch (profile) {
        .shadow_vertex_0, .shadow_vertex_1, .shadow_vertex_2, .shadow_vertex_3 => .vertex,
        .shadow_fragment_0, .shadow_fragment_1, .shadow_fragment_2 => .fragment,
        .sprite_vertex, .quad_vertex, .unlit_vertex, .unlit_color_vertex, .unlit_uv_vertex, .unlit_uv_color_vertex, .lit_vertex_0, .lit_vertex_1, .lit_vertex_2, .lit_vertex_3, .lit_vertex_4, .lit_vertex_5, .lit_vertex_6, .lit_vertex_7, .tone_vertex, .sky_vertex, .layered_vertex => .vertex,
        .sprite_fragment, .quad_fragment, .unlit_fragment, .unlit_mask_fragment, .lit_fragment_0, .lit_fragment_1, .lit_fragment_2, .lit_fragment_3, .tone_fragment, .particle_fragment, .particle_mask_fragment, .sky_fragment, .cube_fragment, .array_fragment, .glyph_fragment, .glyph_sdf_fragment, .bloom_down, .bloom_up => .fragment,
    };
    try require(try hasEntry(bytes, stage, "main"));

    switch (profile) {
        .sprite_vertex => {
            inline for (0..3) |location| try require(try hasLocatedVariable(bytes, location, Storage.input));
            inline for (0..2) |location| try require(try hasLocatedVariable(bytes, location, Storage.output));
            try requireConstants(bytes, false);
        },
        .sprite_fragment => {
            inline for (0..2) |location| try require(try hasLocatedVariable(bytes, location, Storage.input));
            try require(try hasLocatedVariable(bytes, 0, Storage.output));
            try require(try bindingHasType(bytes, 0, 0, Storage.uniform_constant, Op.type_image));
            try require(try bindingHasType(bytes, 0, 1, Storage.uniform_constant, Op.type_sampler));
        },
        .quad_vertex => {
            inline for (0..2) |location| try require(try hasLocatedVariable(bytes, location, Storage.input));
            try require(try hasLocatedVariable(bytes, 0, Storage.output));
            try requireConstants(bytes, true);
        },
        .quad_fragment => {
            try require(try hasLocatedVariable(bytes, 0, Storage.input));
            try require(try hasLocatedVariable(bytes, 0, Storage.output));
            try require(try bindingHasType(bytes, 0, 0, Storage.uniform_constant, Op.type_image));
            try require(try bindingHasType(bytes, 0, 1, Storage.uniform_constant, Op.type_sampler));
            try requireConstants(bytes, true);
            const frame = try namedId(bytes, "Frame") orelse return error.DecorationMismatch;
            try require(try hasDecoration(bytes, frame, Decoration.block));
            try require(try hasMemberDecoration(bytes, frame, 0, Decoration.offset, 0));
            const frame_variable = try bindingVariable(bytes, 0, 2, Storage.uniform) orelse return error.DecorationMismatch;
            try require(try variablePointsTo(bytes, frame_variable, Storage.uniform, frame));
        },
        .layered_vertex => {},
        .glyph_fragment, .glyph_sdf_fragment => {
            inline for (0..2) |location| try require(try hasLocatedVariable(bytes, location, Storage.input));
            try require(try hasLocatedVariable(bytes, 0, Storage.output));
            // The pages are one 2D array, and nothing else would sample a layer.
            try require(try bindingIsArrayed2d(bytes, 0, 0));
            try require(try bindingHasType(bytes, 0, 1, Storage.uniform_constant, Op.type_sampler));
        },
        .cube_fragment, .array_fragment => {
            try require(try hasLocatedVariable(bytes, 0, Storage.output));
            try require(try bindingHasType(bytes, 0, 0, Storage.uniform_constant, Op.type_image));
            try require(try bindingHasType(bytes, 0, 1, Storage.uniform_constant, Op.type_sampler));
        },
        .unlit_vertex => try requireUnlitVertex(bytes, false, false),
        .shadow_vertex_0 => try requireShadowVertex(bytes, false, false),
        .shadow_vertex_1 => try requireShadowVertex(bytes, false, true),
        .shadow_vertex_2 => try requireShadowVertex(bytes, true, false),
        .shadow_vertex_3 => try requireShadowVertex(bytes, true, true),
        .shadow_fragment_0 => {},
        .shadow_fragment_1, .shadow_fragment_2 => {
            inline for (0..2) |location| try require(try hasLocatedVariable(bytes, location, Storage.input));
            // A translucent caster writes its filter colour and depth (`shadows-local.md` §9).
            if (profile == .shadow_fragment_2) try require(try hasLocatedVariable(bytes, 0, Storage.output));
            const material = try namedId(bytes, "Material") orelse return error.DecorationMismatch;
            try require(try hasMemberDecoration(bytes, material, 0, Decoration.offset, 0));
            try require(try hasMemberDecoration(bytes, material, 1, Decoration.offset, 16));
            const variable = try bindingVariable(bytes, 2, 0, Storage.uniform) orelse return error.DecorationMismatch;
            try require(try variablePointsTo(bytes, variable, Storage.uniform, material));
            try require(try bindingHasType(bytes, 2, 1, Storage.uniform_constant, Op.type_image));
            try require(try bindingHasType(bytes, 2, 2, Storage.uniform_constant, Op.type_sampler));
        },
        .unlit_color_vertex => {
            try requireUnlitVertex(bytes, false, true);
        },
        .unlit_uv_vertex => try requireUnlitVertex(bytes, true, false),
        .unlit_uv_color_vertex => try requireUnlitVertex(bytes, true, true),
        .unlit_fragment, .unlit_mask_fragment => try requireUnlitFragment(bytes),
        .lit_vertex_0 => {
            try requireUnlitVertex(bytes, false, false);
            try require(try hasLocatedVariable(bytes, 1, Storage.input));

            inline for (2..5) |location| try require(try hasLocatedVariable(bytes, location, Storage.output));
        },
        .lit_vertex_1 => {
            try requireUnlitVertex(bytes, false, true);
            try require(try hasLocatedVariable(bytes, 1, Storage.input));

            inline for (2..5) |location| try require(try hasLocatedVariable(bytes, location, Storage.output));
        },
        .lit_vertex_2 => {
            try requireUnlitVertex(bytes, true, false);
            try require(try hasLocatedVariable(bytes, 1, Storage.input));

            inline for (2..5) |location| try require(try hasLocatedVariable(bytes, location, Storage.output));
        },
        .lit_vertex_3 => {
            try requireUnlitVertex(bytes, true, true);
            try require(try hasLocatedVariable(bytes, 1, Storage.input));

            inline for (2..5) |location| try require(try hasLocatedVariable(bytes, location, Storage.output));
        },
        .lit_vertex_4 => {
            try requireUnlitVertex(bytes, false, false);
            try require(try hasLocatedVariable(bytes, 1, Storage.input));
            try require(try hasLocatedVariable(bytes, 2, Storage.input));
            inline for (2..5) |location| try require(try hasLocatedVariable(bytes, location, Storage.output));
        },
        .lit_vertex_5 => {
            try requireUnlitVertex(bytes, false, true);
            try require(try hasLocatedVariable(bytes, 1, Storage.input));
            try require(try hasLocatedVariable(bytes, 2, Storage.input));
            inline for (2..5) |location| try require(try hasLocatedVariable(bytes, location, Storage.output));
        },
        .lit_vertex_6 => {
            try requireUnlitVertex(bytes, true, false);
            try require(try hasLocatedVariable(bytes, 1, Storage.input));
            try require(try hasLocatedVariable(bytes, 2, Storage.input));
            inline for (2..5) |location| try require(try hasLocatedVariable(bytes, location, Storage.output));
        },
        .lit_vertex_7 => {
            try requireUnlitVertex(bytes, true, true);
            try require(try hasLocatedVariable(bytes, 1, Storage.input));
            try require(try hasLocatedVariable(bytes, 2, Storage.input));
            inline for (2..5) |location| try require(try hasLocatedVariable(bytes, location, Storage.output));
        },
        .lit_fragment_0, .lit_fragment_1, .lit_fragment_2, .lit_fragment_3 => {
            try requireUnlitFragment(bytes);
            try requireLightFrame(bytes);
            try require(try bindingHasType(bytes, 0, 1, Storage.uniform_constant, Op.type_image));
            try require(try bindingHasType(bytes, 0, 2, Storage.uniform_constant, Op.type_sampler));
            // The transmittance atlas and its point sampler (`shadows-local.md` §9).
            try require(try bindingHasType(bytes, 0, 3, Storage.uniform_constant, Op.type_image));
            try require(try bindingHasType(bytes, 0, 4, Storage.uniform_constant, Op.type_sampler));
            // The environment's cube and its sampler (`environment.md` §8).
            try require(try bindingHasType(bytes, 0, 5, Storage.uniform_constant, Op.type_image));
            try require(try bindingHasType(bytes, 0, 6, Storage.uniform_constant, Op.type_sampler));
            inline for (2..5) |location| try require(try hasLocatedVariable(bytes, location, Storage.input));
            const material = try namedId(bytes, "Material") orelse return error.DecorationMismatch;
            try require(try hasMemberDecoration(bytes, material, 2, Decoration.offset, 32));
            try require(try hasMemberDecoration(bytes, material, 3, Decoration.offset, 48));
            inline for (.{ 3, 5, 7, 9 }) |binding| {
                // The non-mapped variants do not use the normal slot, but glslang
                // retains the declared interface; the shared layout pins it too.
                try require(try bindingHasType(bytes, 2, binding, Storage.uniform_constant, Op.type_image));
                try require(try bindingHasType(bytes, 2, binding + 1, Storage.uniform_constant, Op.type_sampler));
            }
        },
        // M29's particle model reads unlit's slots, the frame's ambient and exposure, and the
        // material's emission, at lit's offsets (`particles.md` §5).
        .particle_fragment, .particle_mask_fragment => {
            try requireUnlitFragment(bytes);
            try requireLightFrame(bytes);
            const material = try namedId(bytes, "Material") orelse return error.DecorationMismatch;
            try require(try hasMemberDecoration(bytes, material, 3, Decoration.offset, 48));
        },
        .tone_vertex => try require(try hasLocatedVariable(bytes, 0, Storage.output)),
        // The inverse view-projection in its constants, two points a corner, no frame uniform.
        .sky_vertex => {
            try requireConstants(bytes, false);
            inline for (0..2) |location| try require(try hasLocatedVariable(bytes, location, Storage.output));
            try require(try bindingVariable(bytes, 0, 0, Storage.uniform) == null);
        },
        // The frame's environment lanes and exposure, and its cube (`environment.md` §9).
        .sky_fragment => {
            inline for (0..2) |location| try require(try hasLocatedVariable(bytes, location, Storage.input));
            try require(try hasLocatedVariable(bytes, 0, Storage.output));
            try requireLightFrame(bytes);
            try require(try bindingHasType(bytes, 0, 5, Storage.uniform_constant, Op.type_image));
            try require(try bindingHasType(bytes, 0, 6, Storage.uniform_constant, Op.type_sampler));
        },
        .tone_fragment => {
            try require(try hasLocatedVariable(bytes, 0, Storage.input));
            try require(try hasLocatedVariable(bytes, 0, Storage.output));
            try require(try bindingHasType(bytes, 0, 0, Storage.uniform_constant, Op.type_image));
            try require(try bindingHasType(bytes, 0, 1, Storage.uniform_constant, Op.type_sampler));
            // The tone's table, the bloom chain's level 1, and the bloom lane after `mode`.
            inline for (1..3) |set| {
                try require(try bindingHasType(bytes, set, 0, Storage.uniform_constant, Op.type_image));
                try require(try bindingHasType(bytes, set, 1, Storage.uniform_constant, Op.type_sampler));
            }
            const constants = try namedId(bytes, "ToneConstants") orelse return error.DecorationMismatch;
            try require(try hasDecoration(bytes, constants, Decoration.block));
            try require(try hasMemberDecoration(bytes, constants, 4, Decoration.offset, 96));
            try require(try hasMemberDecoration(bytes, constants, 5, Decoration.offset, 112));
        },
        // One source level and its sampler, and the radius and Karis's switch as constants.
        .bloom_down, .bloom_up => {
            try require(try hasLocatedVariable(bytes, 0, Storage.input));
            try require(try hasLocatedVariable(bytes, 0, Storage.output));
            try require(try bindingHasType(bytes, 0, 0, Storage.uniform_constant, Op.type_image));
            try require(try bindingHasType(bytes, 0, 1, Storage.uniform_constant, Op.type_sampler));
            if (profile == .bloom_up) try require(try bindingHasType(bytes, 0, 2, Storage.uniform_constant, Op.type_image));
            const constants = try namedId(bytes, "BloomConstants") orelse return error.DecorationMismatch;
            try require(try hasDecoration(bytes, constants, Decoration.block));
            try require(try hasMemberDecoration(bytes, constants, 0, Decoration.offset, 0));
        },
    }
}

test "malformed SPIR-V envelopes stop before instruction inspection" {
    const testing = std.testing;
    try testing.expectError(error.Misaligned, validate("not spirv"));
    try testing.expectError(error.TooShort, validate("nope"));

    var header = [_]u32{ magic, 0x0001_0600, 0, 2, 0 };
    try validate(std.mem.asBytes(&header));
    header[0] = 0;
    try testing.expectError(error.BadMagic, validate(std.mem.asBytes(&header)));
    header[0] = magic;
    header[4] = 1;
    try testing.expectError(error.InvalidHeader, validate(std.mem.asBytes(&header)));
}

test "entry selection reads the stage and bounded NUL name" {
    const testing = std.testing;
    const words = [_]u32{
        magic,                                0x0001_0600,                0, 3,           0,
        (@as(u32, 5) << 16) | Op.entry_point, @intFromEnum(Stage.vertex), 1, 0x6e69_616d, 0,
    };
    const bytes = std.mem.asBytes(&words);
    try testing.expect(try hasEntry(bytes, .vertex, "main"));
    try testing.expect(!try hasEntry(bytes, .fragment, "main"));
    try testing.expect(!try hasEntry(bytes, .vertex, "other"));
}
