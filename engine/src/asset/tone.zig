//! `foundry:tone` and `foundry:color_grade` — a camera's response as content
//! (`docs/design/tone.md` §7.1 and §8, ADR-0093).
//!
//! ```fdt
//! foundry:tone sandbox3d:tones.day {
//!     curve    "neutral"
//!     exposure { mode "auto"  ev100 12  min_ev100 3  max_ev100 15 }
//!     bloom    { strength 0.04 }
//!     grade    sandbox3d:grades.day
//! }
//!
//! foundry:color_grade sandbox3d:grades.dusk {
//!     temperature 5200   tint 0   contrast 1.1   saturation 0.9
//!     slope { r 1.05 g 1 b 0.95 }
//!     lut   sandbox3d:luts.dusk
//! }
//! ```
//!
//! **A frame names one tone, as it names one environment**; a frame naming none is M41's frame
//! exactly (§8). A tone without `exposure` leaves the frame's own `exposure_ev100` alone; without
//! `bloom` it draws none; without `grade` it grades nothing. Every default is the identity.
//!
//! **Mechanisms, not content** (I5): the record types are the engine's, registered with the
//! other engine records (`schemas.records`), and a mod overrides a tone or a grade by its ID.
//!
//! **What refers to what is checked where IDs resolve**, at load in `render3d` (Step 3), since a
//! grade or a table may be in another package: here, each record's own fields.
//!
//! **Every name here is on authors' disks** (CLAUDE.md §7).

const std = @import("std");
const core = @import("core");
const data = @import("data");

const ContentId = core.ContentId;
const Fields = data.fpk.Fields;
const FieldType = data.FieldType;
const Schema = data.Schema;
const SchemaId = data.SchemaId;

pub const tone_name = "foundry:tone";
pub const grade_name = "foundry:color_grade";

pub const Curve = enum { neutral, agx };
pub const ExposureMode = enum { fixed, auto };

/// The histogram's range (§5.1), and so the range any exposure may name, in EV100.
pub const min_ev100: f32 = -10;
pub const max_ev100: f32 = 22;

const exposure_type: FieldType = .{ .nested = &.{
    .{ .name = "mode", .type = .string, .presence = .{ .default = .{ .string = "fixed" } } },
    .{ .name = "ev100", .type = .f32 },
    .{ .name = "min_ev100", .type = .f32, .presence = .{ .default = .{ .float = min_ev100 } } },
    .{ .name = "max_ev100", .type = .f32, .presence = .{ .default = .{ .float = max_ev100 } } },
    .{ .name = "compensation", .type = .f32, .presence = .{ .default = .{ .float = 0 } } },
    .{ .name = "speed_up", .type = .f32, .presence = .{ .default = .{ .float = 3 } } },
    .{ .name = "speed_down", .type = .f32, .presence = .{ .default = .{ .float = 1 } } },
    .{ .name = "low_percent", .type = .f32, .presence = .{ .default = .{ .float = 50 } } },
    .{ .name = "high_percent", .type = .f32, .presence = .{ .default = .{ .float = 95 } } },
    .{ .name = "centre_weight", .type = .f32, .presence = .{ .default = .{ .float = 0 } } },
} };
const bloom_type: FieldType = .{ .nested = &.{
    .{ .name = "strength", .type = .f32, .presence = .{ .default = .{ .float = 0.04 } } },
    .{ .name = "radius", .type = .f32, .presence = .{ .default = .{ .float = 1 } } },
} };

/// Version 1.
pub const tone_schema: Schema = .{
    .id = SchemaId.fromStringUnchecked(tone_name),
    .version = 1,
    .fields = &.{
        .{ .name = "curve", .type = .string, .presence = .{ .default = .{ .string = "neutral" } } },
        .{ .name = "exposure", .type = exposure_type, .presence = .optional },
        .{ .name = "bloom", .type = bloom_type, .presence = .optional },
        .{ .name = "grade", .type = .id, .presence = .optional },
    },
};

fn rgbType(comptime default: f64) FieldType {
    return .{ .nested = &.{
        .{ .name = "r", .type = .f32, .presence = .{ .default = .{ .float = default } } },
        .{ .name = "g", .type = .f32, .presence = .{ .default = .{ .float = default } } },
        .{ .name = "b", .type = .f32, .presence = .{ .default = .{ .float = default } } },
    } };
}

/// Version 1.
pub const grade_schema: Schema = .{
    .id = SchemaId.fromStringUnchecked(grade_name),
    .version = 1,
    .fields = &.{
        .{ .name = "temperature", .type = .f32, .presence = .{ .default = .{ .float = 6500 } } },
        .{ .name = "tint", .type = .f32, .presence = .{ .default = .{ .float = 0 } } },
        .{ .name = "contrast", .type = .f32, .presence = .{ .default = .{ .float = 1 } } },
        .{ .name = "saturation", .type = .f32, .presence = .{ .default = .{ .float = 1 } } },
        .{ .name = "slope", .type = rgbType(1), .presence = .optional },
        .{ .name = "offset", .type = rgbType(0), .presence = .optional },
        .{ .name = "power", .type = rgbType(1), .presence = .optional },
        .{ .name = "lut", .type = .id, .presence = .optional },
    },
};

pub const Exposure = struct {
    mode: ExposureMode = .fixed,
    /// The fixed exposure, and an automatic one's start.
    ev100: f32,
    min_ev100: f32 = min_ev100,
    max_ev100: f32 = max_ev100,
    /// Subtracted from the metered EV100: positive brightens.
    compensation: f32 = 0,
    /// Per second, toward a brighter and a darker target.
    speed_up: f32 = 3,
    speed_down: f32 = 1,
    low_percent: f32 = 50,
    high_percent: f32 = 95,
    /// 0 meters the frame evenly; 1 weights its centre fully.
    centre_weight: f32 = 0,

    fn validate(self: Exposure) Refusal!void {
        inline for (.{ self.ev100, self.min_ev100, self.max_ev100 }) |v|
            if (!std.math.isFinite(v) or v < min_ev100 or v > max_ev100) return error.InvalidExposure;
        if (self.min_ev100 > self.max_ev100) return error.InvalidExposure;
        if (self.mode == .auto and (self.ev100 < self.min_ev100 or self.ev100 > self.max_ev100)) return error.InvalidExposure;
        if (!std.math.isFinite(self.compensation) or @abs(self.compensation) > 10) return error.InvalidCompensation;
        inline for (.{ self.speed_up, self.speed_down }) |v|
            if (!std.math.isFinite(v) or v <= 0 or v > 100) return error.InvalidSpeed;
        if (!std.math.isFinite(self.low_percent) or !std.math.isFinite(self.high_percent) or
            self.low_percent < 0 or self.low_percent >= self.high_percent or self.high_percent > 100)
            return error.InvalidPercentiles;
        if (!std.math.isFinite(self.centre_weight) or self.centre_weight < 0 or self.centre_weight > 1) return error.InvalidCentreWeight;
    }
};

pub const Bloom = struct {
    /// How much of the frame's light moves into the glow, 0 (none) to 1.
    strength: f32 = 0.04,
    /// The up chain's tent, in texels of each level, 0.25 to 4.
    radius: f32 = 1,

    fn validate(self: Bloom) Refusal!void {
        if (!std.math.isFinite(self.strength) or self.strength < 0 or self.strength > 1) return error.InvalidBloomStrength;
        if (!std.math.isFinite(self.radius) or self.radius < 0.25 or self.radius > 4) return error.InvalidBloomRadius;
    }
};

/// A decoded `foundry:tone`.
pub const Tone = struct {
    curve: Curve = .neutral,
    exposure: ?Exposure = null,
    bloom: ?Bloom = null,
    grade: ?ContentId = null,
};

/// A decoded `foundry:color_grade`. The defaults are the identity.
pub const Grade = struct {
    /// Kelvin, 1667 to 25000 (Kang et al.'s range); 6500 is none.
    temperature: f32 = 6500,
    /// −1 (green) to +1 (magenta).
    tint: f32 = 0,
    /// About mid grey, in log2: 0 to 4.
    contrast: f32 = 1,
    /// About Rec.709 luminance: 0 to 4.
    saturation: f32 = 1,
    /// ASC CDL's three, per channel.
    slope: [3]f32 = .{ 1, 1, 1 },
    offset: [3]f32 = .{ 0, 0, 0 },
    power: [3]f32 = .{ 1, 1, 1 },
    lut: ?ContentId = null,

    pub fn validate(self: Grade) Refusal!void {
        if (!std.math.isFinite(self.temperature) or self.temperature < 1667 or self.temperature > 25000) return error.InvalidTemperature;
        if (!std.math.isFinite(self.tint) or @abs(self.tint) > 1) return error.InvalidTint;
        if (!std.math.isFinite(self.contrast) or self.contrast < 0 or self.contrast > 4) return error.InvalidContrast;
        if (!std.math.isFinite(self.saturation) or self.saturation < 0 or self.saturation > 4) return error.InvalidSaturation;
        for (self.slope) |v| if (!std.math.isFinite(v) or v < 0 or v > 16) return error.InvalidSlope;
        for (self.offset) |v| if (!std.math.isFinite(v) or @abs(v) > 1) return error.InvalidOffset;
        for (self.power) |v| if (!std.math.isFinite(v) or v <= 0 or v > 16) return error.InvalidPower;
    }
};

pub const Refusal = error{
    InvalidExposure,
    InvalidCompensation,
    InvalidSpeed,
    InvalidPercentiles,
    InvalidCentreWeight,
    InvalidBloomStrength,
    InvalidBloomRadius,
    InvalidTemperature,
    InvalidTint,
    InvalidContrast,
    InvalidSaturation,
    InvalidSlope,
    InvalidOffset,
    InvalidPower,
};

pub const DecodeError = Refusal || error{
    /// The block disagrees with its schema: a damaged or hostile package.
    Unreadable,
    UnknownCurve,
    UnknownExposureMode,
};

/// A phrase naming the field, for a diagnostic: "tone '<id>' <...>".
pub fn describe(err: DecodeError) []const u8 {
    return switch (err) {
        error.Unreadable => "cannot be read against its schema",
        error.UnknownCurve => "has a curve that is not neutral or agx",
        error.UnknownExposureMode => "has an exposure mode that is not fixed or auto",
        error.InvalidExposure => "has an ev100, min_ev100 or max_ev100 outside -10 to 22, a min above its max, or an automatic start outside them",
        error.InvalidCompensation => "has a compensation that is not finite or beyond 10 EV",
        error.InvalidSpeed => "has a speed_up or speed_down that is not above 0 and at most 100",
        error.InvalidPercentiles => "has percentiles that are not 0 <= low_percent < high_percent <= 100",
        error.InvalidCentreWeight => "has a centre_weight that is not between 0 and 1",
        error.InvalidBloomStrength => "has a bloom strength that is not between 0 and 1",
        error.InvalidBloomRadius => "has a bloom radius that is not between 0.25 and 4",
        error.InvalidTemperature => "has a temperature that is not between 1667 and 25000 kelvin",
        error.InvalidTint => "has a tint that is not between -1 and 1",
        error.InvalidContrast => "has a contrast that is not between 0 and 4",
        error.InvalidSaturation => "has a saturation that is not between 0 and 4",
        error.InvalidSlope => "has a slope component that is not between 0 and 16",
        error.InvalidOffset => "has an offset component that is not between -1 and 1",
        error.InvalidPower => "has a power component that is not above 0 and at most 16",
    };
}

/// Reads and validates a `foundry:tone`.
pub fn decodeTone(fields: Fields) DecodeError!Tone {
    var out: Tone = .{};
    if (try stringOf(fields, "curve")) |text| out.curve = std.meta.stringToEnum(Curve, text) orelse return error.UnknownCurve;
    if (try nestedOf(fields, "exposure")) |e| {
        var exposure: Exposure = .{ .ev100 = try floatOf(e, "ev100") orelse return error.Unreadable };
        if (try stringOf(e, "mode")) |text| exposure.mode = std.meta.stringToEnum(ExposureMode, text) orelse return error.UnknownExposureMode;
        if (try floatOf(e, "min_ev100")) |v| exposure.min_ev100 = v;
        if (try floatOf(e, "max_ev100")) |v| exposure.max_ev100 = v;
        if (try floatOf(e, "compensation")) |v| exposure.compensation = v;
        if (try floatOf(e, "speed_up")) |v| exposure.speed_up = v;
        if (try floatOf(e, "speed_down")) |v| exposure.speed_down = v;
        if (try floatOf(e, "low_percent")) |v| exposure.low_percent = v;
        if (try floatOf(e, "high_percent")) |v| exposure.high_percent = v;
        if (try floatOf(e, "centre_weight")) |v| exposure.centre_weight = v;
        try exposure.validate();
        out.exposure = exposure;
    }
    if (try nestedOf(fields, "bloom")) |b| {
        var bloom: Bloom = .{};
        if (try floatOf(b, "strength")) |v| bloom.strength = v;
        if (try floatOf(b, "radius")) |v| bloom.radius = v;
        try bloom.validate();
        out.bloom = bloom;
    }
    out.grade = try idOf(fields, "grade");
    return out;
}

/// Reads and validates a `foundry:color_grade`.
pub fn decodeGrade(fields: Fields) DecodeError!Grade {
    var out: Grade = .{};
    if (try floatOf(fields, "temperature")) |v| out.temperature = v;
    if (try floatOf(fields, "tint")) |v| out.tint = v;
    if (try floatOf(fields, "contrast")) |v| out.contrast = v;
    if (try floatOf(fields, "saturation")) |v| out.saturation = v;
    try rgbOf(fields, "slope", &out.slope);
    try rgbOf(fields, "offset", &out.offset);
    try rgbOf(fields, "power", &out.power);
    out.lut = try idOf(fields, "lut");
    try out.validate();
    return out;
}

fn rgbOf(fields: Fields, field: []const u8, out: *[3]f32) DecodeError!void {
    const nested = try nestedOf(fields, field) orelse return;
    inline for (.{ "r", "g", "b" }, 0..) |channel, i| {
        if (try floatOf(nested, channel)) |v| out[i] = v;
    }
}

fn indexOf(fields: Fields, field: []const u8) ?u32 {
    for (fields.fields, 0..) |f, i| if (std.mem.eql(u8, f.name, field)) return @intCast(i);
    return null;
}

fn floatOf(fields: Fields, field: []const u8) DecodeError!?f32 {
    const i = indexOf(fields, field) orelse return null;
    const value = (fields.floatAt(i) catch return error.Unreadable) orelse return null;
    return @floatCast(value);
}

fn stringOf(fields: Fields, field: []const u8) DecodeError!?[]const u8 {
    const i = indexOf(fields, field) orelse return null;
    return fields.stringAt(i) catch return error.Unreadable;
}

fn idOf(fields: Fields, field: []const u8) DecodeError!?ContentId {
    const i = indexOf(fields, field) orelse return null;
    return fields.idAt(i) catch return error.Unreadable;
}

fn nestedOf(fields: Fields, field: []const u8) DecodeError!?Fields {
    const i = indexOf(fields, field) orelse return null;
    return fields.nestedAt(i) catch return error.Unreadable;
}

// -- tests -------------------------------------------------------------------------

const testing = std.testing;
const Registry = data.Registry;

const Decoded = union(enum) { tone: Tone, grade: Grade };

fn decodeText(source: []const u8) !DecodeError!Decoded {
    const gpa = testing.allocator;
    var registry: Registry = .init(gpa, .default);
    defer registry.deinit(gpa);
    _ = try registry.register(gpa, tone_schema);
    _ = try registry.register(gpa, grade_schema);
    var diags: data.Diagnostics = .init(gpa, .default);
    defer diags.deinit(gpa);
    var doc = try data.parser.parse(gpa, "tones.fdt", source, .{ .namespace = "t" }, &diags);
    defer doc.deinit(gpa);
    var package = try data.check.Package.init(gpa, "t:content", 1, .default);
    defer package.deinit(gpa);
    try package.addDocument(gpa, &doc, &registry, &diags);
    var bytes: std.ArrayList(u8) = .empty;
    defer bytes.deinit(gpa);
    try data.fpk.write(gpa, &package, &registry, &bytes);
    var reader = try data.fpk.Reader.open(gpa, bytes.items, .default);
    defer reader.deinit();
    const view = reader.record(0).?;
    const fields = reader.fieldsOf(view, reader.schemaFor(view.schema_id).?.*);
    const result: DecodeError!Decoded = if (view.schema_id.eql(tone_schema.id))
        if (decodeTone(fields)) |t| .{ .tone = t } else |err| err
    else if (decodeGrade(fields)) |g| .{ .grade = g } else |err| err;
    return result;
}

test "the design's tone decodes to the values it says" {
    const decoded = try (try decodeText(
        \\foundry:tone t:day {
        \\    curve "agx"
        \\    exposure { mode "auto" ev100 12 min_ev100 3 max_ev100 15 compensation 0.5 speed_up 2 speed_down 0.5 low_percent 40 high_percent 90 centre_weight 0.25 }
        \\    bloom { strength 0.06 radius 1.5 }
        \\    grade t:grade
        \\}
    ));
    try testing.expectEqual(Tone{
        .curve = .agx,
        .exposure = .{ .mode = .auto, .ev100 = 12, .min_ev100 = 3, .max_ev100 = 15, .compensation = 0.5, .speed_up = 2, .speed_down = 0.5, .low_percent = 40, .high_percent = 90, .centre_weight = 0.25 },
        .bloom = .{ .strength = 0.06, .radius = 1.5 },
        .grade = ContentId.fromString("t:grade"),
    }, decoded.tone);
}

test "an empty tone is M41's frame, and an empty block takes its defaults" {
    try testing.expectEqual(Tone{}, (try (try decodeText("foundry:tone t:none { }"))).tone);
    const decoded = try (try decodeText("foundry:tone t:fixed { exposure { ev100 6 } bloom { } }"));
    try testing.expectEqual(Tone{ .exposure = .{ .ev100 = 6 }, .bloom = .{} }, decoded.tone);
}

test "the design's grade decodes, and an empty one is the identity" {
    const decoded = try (try decodeText(
        \\foundry:color_grade t:dusk {
        \\    temperature 5200 tint -0.1 contrast 1.1 saturation 0.9
        \\    slope { r 1.05 b 0.95 } offset { g 0.01 } power { r 1.2 g 1 b 0.8 }
        \\    lut t:luts.dusk
        \\}
    ));
    try testing.expectEqual(Grade{
        .temperature = 5200,
        .tint = -0.1,
        .contrast = 1.1,
        .saturation = 0.9,
        .slope = .{ 1.05, 1, 0.95 },
        .offset = .{ 0, 0.01, 0 },
        .power = .{ 1.2, 1, 0.8 },
        .lut = ContentId.fromString("t:luts.dusk"),
    }, decoded.grade);
    try testing.expectEqual(Grade{}, (try (try decodeText("foundry:color_grade t:none { }"))).grade);
}

test "every refusal names its field" {
    const cases = [_]struct { text: []const u8, err: DecodeError }{
        .{ .text = "foundry:tone t:x { curve \"aces\" }", .err = error.UnknownCurve },
        .{ .text = "foundry:tone t:x { exposure { mode \"spot\" ev100 6 } }", .err = error.UnknownExposureMode },
        .{ .text = "foundry:tone t:x { exposure { ev100 23 } }", .err = error.InvalidExposure },
        .{ .text = "foundry:tone t:x { exposure { ev100 6 min_ev100 -11 } }", .err = error.InvalidExposure },
        .{ .text = "foundry:tone t:x { exposure { ev100 6 min_ev100 8 max_ev100 7 } }", .err = error.InvalidExposure },
        .{ .text = "foundry:tone t:x { exposure { mode \"auto\" ev100 2 min_ev100 3 max_ev100 15 } }", .err = error.InvalidExposure },
        .{ .text = "foundry:tone t:x { exposure { ev100 6 compensation 11 } }", .err = error.InvalidCompensation },
        .{ .text = "foundry:tone t:x { exposure { ev100 6 speed_up 0 } }", .err = error.InvalidSpeed },
        .{ .text = "foundry:tone t:x { exposure { ev100 6 speed_down 101 } }", .err = error.InvalidSpeed },
        .{ .text = "foundry:tone t:x { exposure { ev100 6 low_percent 95 high_percent 95 } }", .err = error.InvalidPercentiles },
        .{ .text = "foundry:tone t:x { exposure { ev100 6 high_percent 101 } }", .err = error.InvalidPercentiles },
        .{ .text = "foundry:tone t:x { exposure { ev100 6 centre_weight 1.5 } }", .err = error.InvalidCentreWeight },
        .{ .text = "foundry:tone t:x { bloom { strength -0.1 } }", .err = error.InvalidBloomStrength },
        .{ .text = "foundry:tone t:x { bloom { radius 0.1 } }", .err = error.InvalidBloomRadius },
        .{ .text = "foundry:color_grade t:x { temperature 1000 }", .err = error.InvalidTemperature },
        .{ .text = "foundry:color_grade t:x { tint 2 }", .err = error.InvalidTint },
        .{ .text = "foundry:color_grade t:x { contrast -1 }", .err = error.InvalidContrast },
        .{ .text = "foundry:color_grade t:x { saturation 5 }", .err = error.InvalidSaturation },
        .{ .text = "foundry:color_grade t:x { slope { g -1 } }", .err = error.InvalidSlope },
        .{ .text = "foundry:color_grade t:x { offset { b 2 } }", .err = error.InvalidOffset },
        .{ .text = "foundry:color_grade t:x { power { r 0 } }", .err = error.InvalidPower },
    };
    for (cases) |case| {
        try testing.expectError(case.err, try decodeText(case.text));
        try testing.expect(describe(case.err).len != 0);
    }
}
