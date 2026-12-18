//! The `locale` module's two records (`docs/design/localization.md` §3.2, ADR-0099):
//! `foundry:locale`, one language as data, and `foundry:string_table`, one domain's messages
//! in one language.
//!
//! ```fdt
//! foundry:locale foundry:locale.pl {
//!     tag        "pl"                 # BCP 47, checked for shape
//!     name       "Polski"             # the language's name in itself, for a menu
//!     plural     [                    # CLDR's cardinal rules; `other` is implicit and last
//!         { category "one"  rule "i = 1 and v = 0" }
//!         { category "few"  rule "v = 0 and i % 10 = 2..4 and i % 100 != 12..14" }
//!     ]
//!     ordinal    [ ]                  # CLDR's ordinal rules, the same shape
//!     decimal    ","
//!     group      "\u{a0}"
//!     group_size 3                    # digits in a group
//!     group_min  2                    # CLDR's minimumGroupingDigits: 1000, but 10 000
//!     fonts      [ ]                  # foundry:font fallbacks, after a theme's face (§7)
//!     parent     "pt"                 # optional: the tag tried before the base
//!     samples    [                    # optional: CLDR's examples, each checked here
//!         { category "few" integers "2~4, 22~24, …" }
//!         { ordinal true category "other" integers "0~15, 100, …" }
//!     ]
//! }
//! ```
//!
//! ```fdt
//! foundry:string_table court:strings.pl {
//!     domain   court:strings              # the name tables of one set of keys share
//!     locale   "pl"
//!     base     false                      # true on the one table every language falls back to
//!     messages [
//!         { key "menu.play" text "Graj" }
//!         { key "hud.beacons" text "{lit, plural, one {# latarnia} few {# latarnie} other {# latarni}}" }
//!     ]
//! }
//! ```
//!
//! A table is checked alone here: its tag, its keys, and each message's syntax (`message.zig`).
//! What needs every table at once (two tables for one domain and language, a translation's
//! argument its base lacks) is `strings.zig`'s, at load.
//!
//! **Mechanism, not content** (I5): the record type is the engine's, registered through the
//! call a mod's `@schema` uses (I6); `content/core` ships `en` and `pl`, and a mod adds a
//! language with a record of its own.
//!
//! **A locale's samples are checked against its rules**, wherever it is decoded: `fpack`
//! refuses a record whose own examples select the wrong category, so a rule copied wrongly from
//! CLDR is found at its line, not in a translated sentence.
//!
//! **Every name here is on authors' disks** (CLAUDE.md §7). Adding a field later is additive;
//! renaming one is a break.

const std = @import("std");
const core = @import("core");
const data = @import("data");
const message = @import("message.zig");
const plural = @import("plural.zig");
const tag_mod = @import("tag.zig");

const Allocator = std.mem.Allocator;
const ContentId = core.ContentId;
const Fields = data.fpk.Fields;
const Registry = data.Registry;
const Schema = data.Schema;
const SchemaId = data.SchemaId;
const Category = plural.Category;

pub const name = "foundry:locale";
pub const table_name = "foundry:string_table";

/// Bounds (§3.2). A record past one is refused whole.
pub const max_fonts: usize = 4;
pub const max_samples: usize = 16;
/// The longest a language's own name, or a number symbol, may be, in bytes.
pub const max_name_len: usize = 64;
pub const max_symbol_len: usize = 8;
pub const max_sample_len: usize = 512;
/// A table's bounds.
pub const max_messages: usize = 1024;
pub const max_key_len: usize = 64;

pub const rule_fields = [_]data.Field{
    .{ .name = "category", .type = .string },
    .{ .name = "rule", .type = .string },
};

pub const sample_fields = [_]data.Field{
    .{ .name = "ordinal", .type = .bool, .presence = .{ .default = .{ .bool = false } } },
    .{ .name = "category", .type = .string },
    .{ .name = "integers", .type = .string, .presence = .optional },
    .{ .name = "decimals", .type = .string, .presence = .optional },
};

pub const message_fields = [_]data.Field{
    .{ .name = "key", .type = .string },
    .{ .name = "text", .type = .string },
};

const rule_type: data.FieldType = .{ .nested = &rule_fields };
const message_type: data.FieldType = .{ .nested = &message_fields };
const sample_type: data.FieldType = .{ .nested = &sample_fields };

/// Version 1.
pub const schema: Schema = .{
    .id = SchemaId.fromStringUnchecked(name),
    .version = 1,
    .fields = &.{
        .{ .name = "tag", .type = .string },
        .{ .name = "name", .type = .string },
        // Optional: a language with no plural forms (Japanese) has only `other`.
        .{ .name = "plural", .type = .{ .list = &rule_type }, .presence = .optional },
        .{ .name = "ordinal", .type = .{ .list = &rule_type }, .presence = .optional },
        .{ .name = "decimal", .type = .string },
        .{ .name = "group", .type = .string },
        .{ .name = "group_size", .type = .i32, .presence = .{ .default = .{ .int = 3 } } },
        .{ .name = "group_min", .type = .i32, .presence = .{ .default = .{ .int = 1 } } },
        .{ .name = "fonts", .type = .{ .list = &.id }, .presence = .optional },
        .{ .name = "parent", .type = .string, .presence = .optional },
        .{ .name = "samples", .type = .{ .list = &sample_type }, .presence = .optional },
    },
};

/// `foundry:string_table` version 1.
pub const table_schema: Schema = .{
    .id = SchemaId.fromStringUnchecked(table_name),
    .version = 1,
    .fields = &.{
        .{ .name = "domain", .type = .id },
        .{ .name = "locale", .type = .string },
        .{ .name = "base", .type = .bool, .presence = .{ .default = .{ .bool = false } } },
        .{ .name = "messages", .type = .{ .list = &message_type } },
    },
};

/// Registers both record types. Registering twice agrees, as every engine schema does.
pub fn registerAll(gpa: Allocator, registry: *Registry) (data.schema.RegisterError || Allocator.Error)!void {
    _ = try registry.register(gpa, schema);
    _ = try registry.register(gpa, table_schema);
}

/// A decoded locale. Its strings borrow the package the record was read from.
pub const Locale = struct {
    tag: []const u8,
    name: []const u8,
    cardinal: plural.Rules = .{},
    ordinal: plural.Rules = .{},
    decimal: []const u8,
    group: []const u8,
    group_size: u8 = 3,
    group_min: u8 = 1,
    font_buffer: [max_fonts]ContentId = undefined,
    font_count: u8 = 0,
    parent: ?[]const u8 = null,

    pub fn fonts(self: *const Locale) []const ContentId {
        return self.font_buffer[0..self.font_count];
    }
};

/// What one record can get wrong. Each names its field.
pub const DecodeError = error{
    /// The block disagrees with its schema: a damaged or hostile package.
    Unreadable,
    InvalidTag,
    InvalidName,
    InvalidParent,
    InvalidDecimal,
    InvalidGroup,
    InvalidGroupSize,
    InvalidGroupMin,
    TooManyFonts,
    DuplicateFont,
    UnknownCategory,
    TooManySamples,
    EmptySample,
    SampleDisagrees,
    // A string table's.
    InvalidLocale,
    TooManyMessages,
    InvalidKey,
    DuplicateKey,
} || plural.ParseError || plural.Rules.AddError || plural.SampleError || message.Error;

/// Where in a record a refusal was found, for a message that points at it.
pub const Fault = struct {
    pub const List = enum { plural, ordinal, samples, messages };
    list: ?List = null,
    index: ?u16 = null,
    /// For a message's syntax: the byte of its text where the refusal was found.
    offset: ?u16 = null,
    /// For `SampleDisagrees`: the sample, and what it selected.
    sample: plural.Operands = .{},
    selected: Category = .other,
};

/// A phrase naming the field, for a diagnostic or a log line: "'<id>' <phrase>".
pub fn describe(err: DecodeError) []const u8 {
    return switch (err) {
        error.Unreadable => "cannot be read against its schema",
        error.InvalidTag => "has a tag that is not a BCP 47 language tag",
        error.InvalidName => "has a name that is empty, longer than 64 bytes or not UTF-8",
        error.InvalidParent => "has a parent that is not a language tag, or is its own tag",
        error.InvalidDecimal => "has a decimal symbol that is empty, longer than 8 bytes or not UTF-8",
        error.InvalidGroup => "has a group symbol that is empty, longer than 8 bytes, not UTF-8 or the decimal symbol",
        error.InvalidGroupSize => "has a group_size that is not between 1 and 9",
        error.InvalidGroupMin => "has a group_min that is not between 1 and 4",
        error.TooManyFonts => "names more than 4 fonts",
        error.DuplicateFont => "names one font twice",
        error.UnknownCategory => "has a category that is not zero, one, two, few, many or other",
        error.ExplicitOther => "has a rule for other, which is implicit and always last",
        error.DuplicateCategory => "has two rules for one category",
        error.UnknownOperand => "has a rule with an operand that is not n, i, v, w, f, t or e",
        error.MalformedRange => "has a rule with a malformed range",
        error.WithinRelation => "has a rule using within, is, in or not, which CLDR replaced with = and !=",
        error.ZeroModulus => "has a rule taking mod 0",
        error.RuleTooComplex => "has a rule past 256 bytes, 16 relations or 32 ranges",
        error.MalformedRule => "has a rule that is not CLDR's plural syntax",
        error.TooManySamples => "has more than 16 samples",
        error.EmptySample => "has a sample with neither integers nor decimals",
        error.MalformedSample => "has a sample that is not CLDR's sample syntax, or an integer with a fraction",
        error.SampleRangeTooLong => "has a sample range of more than 1000 numbers",
        error.SampleDisagrees => "has a sample its rules do not select",
        error.InvalidLocale => "has a locale that is not a BCP 47 language tag",
        error.TooManyMessages => "has more than 1024 messages",
        error.InvalidKey => "has a key that is not dotted lowercase names of a-z, 0-9 and _, at most 64 bytes",
        error.DuplicateKey => "has one key twice",
        else => |e| messagePhrase(@errorCast(e)),
    };
}

fn messagePhrase(err: message.Error) []const u8 {
    return switch (err) {
        inline else => |e| "has a message that " ++ comptime message.describe(e),
    };
}

/// `describe`, and where: "... (plural 2)", or for a sample, "... (samples 1: 1.5 selects other)".
pub fn describeAt(err: DecodeError, fault: Fault, buf: []u8) []const u8 {
    const phrase = describe(err);
    const list = fault.list orelse return phrase;
    const index = fault.index orelse return phrase;
    if (err == error.SampleDisagrees) {
        return std.fmt.bufPrint(buf, "{s} ({t} {d}: {f} selects {t})", .{ phrase, list, index, fault.sample, fault.selected }) catch phrase;
    }
    if (fault.offset) |offset| {
        return std.fmt.bufPrint(buf, "{s} ({t} {d}, byte {d})", .{ phrase, list, index, offset }) catch phrase;
    }
    return std.fmt.bufPrint(buf, "{s} ({t} {d})", .{ phrase, list, index }) catch phrase;
}

/// The record's noun for a message, or null for a schema that is not one of these.
pub fn noun(schema_id: SchemaId) ?[]const u8 {
    if (schema_id.eql(schema.id)) return "locale";
    if (schema_id.eql(table_schema.id)) return "string table";
    return null;
}

/// Decodes a record of either schema and discards the value, or null for another schema: the
/// compiler's check, so a package is refused where an engine would refuse it.
pub fn check(schema_id: SchemaId, fields: Fields, fault: *Fault) ?DecodeError!void {
    if (schema_id.eql(schema.id)) {
        _ = decode(fields, fault) catch |err| return err;
        return {};
    }
    if (schema_id.eql(table_schema.id)) {
        const table = decodeTable(fields, fault) catch |err| return err;
        for (0..table.len()) |i| {
            var names: message.Names = .{};
            checkMessage(table, @intCast(i), &names, fault) catch |err| return err;
        }
        fault.* = .{};
        return {};
    }
    return null;
}

/// A decoded string table. Its strings borrow the package the record was read from.
pub const Table = struct {
    domain: ContentId,
    locale: []const u8,
    base: bool,
    messages: data.fpk.List,

    pub fn len(self: Table) usize {
        return self.messages.len;
    }

    /// Message `index`'s key and text. The table was decoded, so both are readable.
    pub fn at(self: Table, index: u16) struct { key: []const u8, text: []const u8 } {
        const entry = (self.messages.nestedAt(index) catch unreachable).?;
        return .{
            .key = (stringOf(entry, "key") catch unreachable).?,
            .text = (stringOf(entry, "text") catch unreachable).?,
        };
    }
};

/// Reads a string table and checks its tag and keys. Its messages' syntax is `checkMessage`'s,
/// one at a time, so a load can keep a table's other messages when one is refused (§5.1).
pub fn decodeTable(fields: Fields, fault: *Fault) DecodeError!Table {
    fault.* = .{};
    const domain = (fields.idAt(indexOf(fields, "domain") orelse return error.Unreadable) catch return error.Unreadable) orelse return error.Unreadable;
    const locale = try stringOf(fields, "locale") orelse return error.Unreadable;
    if (!tag_mod.valid(locale)) return error.InvalidLocale;
    const base = try boolOf(fields, "base") orelse false;
    const list = try listOf(fields, "messages") orelse return error.Unreadable;
    if (list.len > max_messages) return error.TooManyMessages;
    const table: Table = .{ .domain = domain, .locale = locale, .base = base, .messages = list };
    for (0..list.len) |i| {
        fault.* = .{ .list = .messages, .index = @intCast(i) };
        const entry = (list.nestedAt(@intCast(i)) catch return error.Unreadable) orelse return error.Unreadable;
        const key = try stringOf(entry, "key") orelse return error.Unreadable;
        _ = try stringOf(entry, "text") orelse return error.Unreadable;
        if (!validKey(key)) return error.InvalidKey;
        for (0..i) |j| if (std.mem.eql(u8, table.at(@intCast(j)).key, key)) return error.DuplicateKey;
    }
    fault.* = .{};
    return table;
}

/// Checks message `index`'s syntax and gives its argument names; on a refusal `fault` names
/// the message and the byte.
pub fn checkMessage(table: Table, index: u16, names: *message.Names, fault: *Fault) DecodeError!void {
    var offset: usize = 0;
    message.check(table.at(index).text, names, &offset) catch |err| {
        fault.* = .{ .list = .messages, .index = index, .offset = @intCast(@min(offset, std.math.maxInt(u16))) };
        return err;
    };
}

/// Dotted lowercase names: `menu.play`, `hud.beacons_lit`. No empty name, so no leading,
/// trailing or doubled dot.
pub fn validKey(key: []const u8) bool {
    if (key.len == 0 or key.len > max_key_len) return false;
    var it = std.mem.splitScalar(u8, key, '.');
    while (it.next()) |part| {
        if (part.len == 0) return false;
        for (part) |c| if (!(std.ascii.isLower(c) or std.ascii.isDigit(c) or c == '_')) return false;
    }
    return true;
}

/// Reads and validates a locale laid out against this schema, and checks its samples against
/// its rules. An absent optional field is its default (I8).
pub fn decode(fields: Fields, fault: *Fault) DecodeError!Locale {
    fault.* = .{};
    const tag = try stringOf(fields, "tag") orelse return error.Unreadable;
    if (!tag_mod.valid(tag)) return error.InvalidTag;
    const own_name = try stringOf(fields, "name") orelse return error.Unreadable;
    if (!text(own_name, max_name_len)) return error.InvalidName;
    const decimal = try stringOf(fields, "decimal") orelse return error.Unreadable;
    if (!text(decimal, max_symbol_len)) return error.InvalidDecimal;
    const group = try stringOf(fields, "group") orelse return error.Unreadable;
    if (!text(group, max_symbol_len) or std.mem.eql(u8, group, decimal)) return error.InvalidGroup;

    var out: Locale = .{ .tag = tag, .name = own_name, .decimal = decimal, .group = group };
    if (try intOf(fields, "group_size")) |v| out.group_size = if (v >= 1 and v <= 9) @intCast(v) else return error.InvalidGroupSize;
    if (try intOf(fields, "group_min")) |v| out.group_min = if (v >= 1 and v <= 4) @intCast(v) else return error.InvalidGroupMin;

    if (try stringOf(fields, "parent")) |p| {
        if (!tag_mod.valid(p) or tag_mod.eql(p, tag)) return error.InvalidParent;
        out.parent = p;
    }

    if (try listOf(fields, "fonts")) |list| {
        if (list.len > max_fonts) return error.TooManyFonts;
        for (0..list.len) |i| {
            const id = (list.idAt(@intCast(i)) catch return error.Unreadable) orelse return error.Unreadable;
            for (out.fonts()) |seen| if (seen.eql(id)) return error.DuplicateFont;
            out.font_buffer[out.font_count] = id;
            out.font_count += 1;
        }
    }

    try readRules(fields, "plural", .plural, &out.cardinal, fault);
    try readRules(fields, "ordinal", .ordinal, &out.ordinal, fault);

    if (try listOf(fields, "samples")) |list| {
        if (list.len > max_samples) return error.TooManySamples;
        for (0..list.len) |i| {
            fault.* = .{ .list = .samples, .index = @intCast(i) };
            const entry = (list.nestedAt(@intCast(i)) catch return error.Unreadable) orelse return error.Unreadable;
            try checkSample(&out, entry, fault);
        }
    }
    fault.* = .{};
    return out;
}

fn readRules(fields: Fields, field: []const u8, which: Fault.List, rules: *plural.Rules, fault: *Fault) DecodeError!void {
    const list = try listOf(fields, field) orelse return;
    // Five distinct categories besides `other` are all there are; a sixth entry repeats one or
    // names `other`, and is refused as that.
    for (0..list.len) |i| {
        fault.* = .{ .list = which, .index = @intCast(i) };
        const entry = (list.nestedAt(@intCast(i)) catch return error.Unreadable) orelse return error.Unreadable;
        const category_text = try stringOf(entry, "category") orelse return error.Unreadable;
        const category = Category.parse(category_text) orelse return error.UnknownCategory;
        const rule_text = try stringOf(entry, "rule") orelse return error.Unreadable;
        const rule = try plural.parse(rule_text);
        try rules.add(category, rule);
    }
}

fn checkSample(locale: *const Locale, entry: Fields, fault: *Fault) DecodeError!void {
    const ordinal = try boolOf(entry, "ordinal") orelse false;
    const category_text = try stringOf(entry, "category") orelse return error.Unreadable;
    const category = Category.parse(category_text) orelse return error.UnknownCategory;
    const rules = if (ordinal) &locale.ordinal else &locale.cardinal;
    const integers = try stringOf(entry, "integers");
    const decimals = try stringOf(entry, "decimals");
    if (integers == null and decimals == null) return error.EmptySample;
    for ([_]?[]const u8{ integers, decimals }, [_]bool{ false, true }) |maybe, want_fraction| {
        const list = maybe orelse continue;
        if (list.len > max_sample_len) return error.MalformedSample;
        var it: plural.Samples = .init(list);
        while (try it.next()) |ops| {
            if ((ops.v > 0) != want_fraction) return error.MalformedSample;
            const selected = rules.select(ops);
            if (selected != category) {
                fault.sample = ops;
                fault.selected = selected;
                return error.SampleDisagrees;
            }
        }
    }
}

/// Non-empty, at most `max` bytes, and UTF-8.
fn text(value: []const u8, max: usize) bool {
    return value.len > 0 and value.len <= max and std.unicode.utf8ValidateSlice(value);
}

fn indexOf(fields: Fields, field: []const u8) ?u32 {
    for (fields.fields, 0..) |f, i| if (std.mem.eql(u8, f.name, field)) return @intCast(i);
    return null;
}

fn intOf(fields: Fields, field: []const u8) DecodeError!?i128 {
    const i = indexOf(fields, field) orelse return null;
    return fields.intAt(i) catch return error.Unreadable;
}

fn boolOf(fields: Fields, field: []const u8) DecodeError!?bool {
    const i = indexOf(fields, field) orelse return null;
    return fields.boolAt(i) catch return error.Unreadable;
}

fn stringOf(fields: Fields, field: []const u8) DecodeError!?[]const u8 {
    const i = indexOf(fields, field) orelse return null;
    return fields.stringAt(i) catch return error.Unreadable;
}

fn listOf(fields: Fields, field: []const u8) DecodeError!?data.fpk.List {
    const i = indexOf(fields, field) orelse return null;
    return fields.listAt(i) catch return error.Unreadable;
}

// -- tests -------------------------------------------------------------------------

const testing = std.testing;
const t_gpa = testing.allocator;

/// Compiles `source` as package `t:content` and decodes its one record.
const Compiled = struct {
    registry: Registry,
    diags: data.Diagnostics,
    bytes: std.ArrayList(u8) = .empty,
    reader: data.fpk.Reader = undefined,

    fn init(self: *Compiled, source: []const u8) !void {
        self.* = .{ .registry = .init(t_gpa, .default), .diags = .init(t_gpa, .default) };
        errdefer self.registry.deinit(t_gpa);
        errdefer self.diags.deinit(t_gpa);
        try registerAll(t_gpa, &self.registry);
        var doc = try data.parser.parse(t_gpa, "locale.fdt", source, .{ .namespace = "t" }, &self.diags);
        defer doc.deinit(t_gpa);
        var package = try data.check.Package.init(t_gpa, "t:content", 1, .default);
        defer package.deinit(t_gpa);
        try package.addDocument(t_gpa, &doc, &self.registry, &self.diags);
        try data.fpk.write(t_gpa, &package, &self.registry, &self.bytes);
        self.reader = try data.fpk.Reader.open(t_gpa, self.bytes.items, .default);
    }

    fn deinit(self: *Compiled) void {
        self.reader.deinit();
        self.bytes.deinit(t_gpa);
        self.diags.deinit(t_gpa);
        self.registry.deinit(t_gpa);
    }

    fn fields(self: *Compiled) Fields {
        const view = self.reader.record(0).?;
        return self.reader.fieldsOf(view, self.reader.schemaFor(view.schema_id).?.*);
    }
};

fn decodeText(source: []const u8, fault: *Fault) !DecodeError!Locale {
    var c: Compiled = undefined;
    try c.init(source);
    defer c.deinit();
    // Only values and fixed arrays are compared after `c` dies; the borrowed strings are not.
    return decode(c.fields(), fault);
}

test "the schema registers, twice, and agrees" {
    var registry: Registry = .init(t_gpa, .default);
    defer registry.deinit(t_gpa);
    try registerAll(t_gpa, &registry);
    try registerAll(t_gpa, &registry);
    try testing.expect(registry.find(schema.id) != null);
    try testing.expect(registry.find(table_schema.id) != null);
    try testing.expectEqualStrings("locale", noun(schema.id).?);
    try testing.expectEqualStrings("string table", noun(table_schema.id).?);
    try testing.expect(noun(SchemaId.fromStringUnchecked("foundry:texture")) == null);
}

test "a locale decodes with every default in place" {
    var c: Compiled = undefined;
    try c.init(
        \\foundry:locale t:locale.ja { tag "ja" name "日本語" decimal "." group "," }
    );
    defer c.deinit();
    var fault: Fault = .{};
    const ja = try decode(c.fields(), &fault);
    try testing.expectEqualStrings("ja", ja.tag);
    try testing.expectEqualStrings("日本語", ja.name);
    try testing.expectEqual(@as(u8, 3), ja.group_size);
    try testing.expectEqual(@as(u8, 1), ja.group_min);
    try testing.expectEqual(@as(usize, 0), ja.fonts().len);
    try testing.expectEqual(@as(?[]const u8, null), ja.parent);
    // No rules: everything is other.
    try testing.expectEqual(Category.other, ja.cardinal.select(.fromInt(1)));
    try testing.expectEqual(Category.other, ja.ordinal.select(.fromInt(1)));

    var d: Compiled = undefined;
    try d.init(
        \\foundry:locale t:locale.pt_br {
        \\    tag "pt-BR" name "Português" decimal "," group "." group_size 3 group_min 2
        \\    parent "pt" fonts [ t:font.a t:font.b ]
        \\    plural [ { category "one" rule "i = 0..1" } ]
        \\    samples [ { category "one" integers "0, 1" decimals "0.0~1.5" } { category "other" integers "2~17, 100" } ]
        \\}
    );
    defer d.deinit();
    const pt = try decode(d.fields(), &fault);
    try testing.expectEqualStrings("pt", pt.parent.?);
    try testing.expectEqual(@as(u8, 2), pt.group_min);
    try testing.expectEqual(@as(usize, 2), pt.fonts().len);
    try testing.expect(pt.fonts()[1].eql(ContentId.fromString("t:font.b")));
    try testing.expectEqual(Category.one, pt.cardinal.select(try plural.Operands.parse("1.5")));
}

test "every field's refusal is named, with the entry it was found in" {
    const head = "foundry:locale t:l { tag \"xx\" name \"X\" decimal \".\" group \",\" ";
    const Case = struct { text: []const u8, err: DecodeError, list: ?Fault.List = null, index: ?u16 = null };
    const cases = [_]Case{
        .{ .text = "foundry:locale t:l { tag \"en_GB\" name \"X\" decimal \".\" group \",\" }", .err = error.InvalidTag },
        .{ .text = "foundry:locale t:l { tag \"xx\" name \"\" decimal \".\" group \",\" }", .err = error.InvalidName },
        .{ .text = "foundry:locale t:l { tag \"xx\" name \"X\" decimal \"\" group \",\" }", .err = error.InvalidDecimal },
        .{ .text = "foundry:locale t:l { tag \"xx\" name \"X\" decimal \"123456789\" group \",\" }", .err = error.InvalidDecimal },
        .{ .text = "foundry:locale t:l { tag \"xx\" name \"X\" decimal \".\" group \".\" }", .err = error.InvalidGroup },
        .{ .text = "foundry:locale t:l { tag \"xx\" name \"X\" decimal \".\" group \"\" }", .err = error.InvalidGroup },
        .{ .text = head ++ "group_size 0 }", .err = error.InvalidGroupSize },
        .{ .text = head ++ "group_size 10 }", .err = error.InvalidGroupSize },
        .{ .text = head ++ "group_min 0 }", .err = error.InvalidGroupMin },
        .{ .text = head ++ "group_min 5 }", .err = error.InvalidGroupMin },
        .{ .text = head ++ "parent \"XX\" }", .err = error.InvalidParent },
        .{ .text = head ++ "parent \"x\" }", .err = error.InvalidParent },
        .{ .text = head ++ "fonts [ t:a t:b t:c t:d t:e ] }", .err = error.TooManyFonts },
        .{ .text = head ++ "fonts [ t:a t:a ] }", .err = error.DuplicateFont },
        .{ .text = head ++ "plural [ { category \"one\" rule \"n = 1\" } { category \"several\" rule \"n = 2\" } ] }", .err = error.UnknownCategory, .list = .plural, .index = 1 },
        .{ .text = head ++ "plural [ { category \"other\" rule \"n = 2\" } ] }", .err = error.ExplicitOther, .list = .plural, .index = 0 },
        .{ .text = head ++ "ordinal [ { category \"one\" rule \"n = 1\" } { category \"one\" rule \"n = 2\" } ] }", .err = error.DuplicateCategory, .list = .ordinal, .index = 1 },
        .{ .text = head ++ "plural [ { category \"one\" rule \"c = 1\" } ] }", .err = error.UnknownOperand, .list = .plural, .index = 0 },
        .{ .text = head ++ "plural [ { category \"one\" rule \"n = 3..1\" } ] }", .err = error.MalformedRange, .list = .plural, .index = 0 },
        .{ .text = head ++ "plural [ { category \"one\" rule \"n within 1..3\" } ] }", .err = error.WithinRelation, .list = .plural, .index = 0 },
        .{ .text = head ++ "ordinal [ { category \"few\" rule \"n % 0 = 3\" } ] }", .err = error.ZeroModulus, .list = .ordinal, .index = 0 },
        .{ .text = head ++ "plural [ { category \"one\" rule \"n = = 1\" } ] }", .err = error.MalformedRule, .list = .plural, .index = 0 },
        .{ .text = head ++ "samples [ { category \"one\" } ] }", .err = error.EmptySample, .list = .samples, .index = 0 },
        .{ .text = head ++ "samples [ { category \"some\" integers \"1\" } ] }", .err = error.UnknownCategory, .list = .samples, .index = 0 },
        .{ .text = head ++ "samples [ { category \"other\" integers \"1.5\" } ] }", .err = error.MalformedSample, .list = .samples, .index = 0 },
        .{ .text = head ++ "samples [ { category \"other\" decimals \"1\" } ] }", .err = error.MalformedSample, .list = .samples, .index = 0 },
        .{ .text = head ++ "samples [ { category \"other\" integers \"1c6\" } ] }", .err = error.MalformedSample, .list = .samples, .index = 0 },
        .{ .text = head ++ "samples [ { category \"other\" integers \"0~5000\" } ] }", .err = error.SampleRangeTooLong, .list = .samples, .index = 0 },
        .{ .text = head ++ "plural [ { category \"one\" rule \"n = 1\" } ] samples [ { category \"other\" integers \"0, 2\" } { category \"one\" integers \"1, 2\" } ] }", .err = error.SampleDisagrees, .list = .samples, .index = 1 },
    };
    for (cases) |case| {
        var fault: Fault = .{};
        const result = try decodeText(case.text, &fault);
        testing.expectError(case.err, result) catch |err| {
            std.debug.print("record: {s}\n", .{case.text});
            return err;
        };
        try testing.expectEqual(case.list, fault.list);
        try testing.expectEqual(case.index, fault.index);
    }

    var many: std.ArrayList(u8) = .empty;
    defer many.deinit(t_gpa);
    try many.appendSlice(t_gpa, head ++ "samples [");
    for (0..max_samples + 1) |_| try many.appendSlice(t_gpa, " { category \"other\" integers \"1\" }");
    try many.appendSlice(t_gpa, " ] }");
    var fault: Fault = .{};
    try testing.expectError(error.TooManySamples, try decodeText(many.items, &fault));
}

test "a disagreeing sample is described with the number and what it selected" {
    var fault: Fault = .{};
    const source = "foundry:locale t:l { tag \"xx\" name \"X\" decimal \".\" group \",\" plural [ { category \"one\" rule \"i = 1 and v = 0\" } ] samples [ { category \"one\" integers \"1\" decimals \"1.0\" } ] }";
    try testing.expectError(error.SampleDisagrees, try decodeText(source, &fault));
    var buf: [192]u8 = undefined;
    try testing.expectEqualStrings(
        "has a sample its rules do not select (samples 0: 1.0 selects other)",
        describeAt(error.SampleDisagrees, fault, &buf),
    );
    try testing.expectEqualStrings(
        "has a rule with a malformed range (plural 2)",
        describeAt(error.MalformedRange, .{ .list = .plural, .index = 2 }, &buf),
    );
    try testing.expectEqualStrings(describe(error.InvalidTag), describeAt(error.InvalidTag, .{}, &buf));
}

test "check answers for its schema and for no other" {
    var c: Compiled = undefined;
    try c.init("foundry:locale t:l { tag \"e\" name \"X\" decimal \".\" group \",\" }");
    defer c.deinit();
    var fault: Fault = .{};
    const view = c.reader.record(0).?;
    try testing.expectError(error.InvalidTag, check(view.schema_id, c.fields(), &fault).?);
    try testing.expect(check(SchemaId.fromStringUnchecked("foundry:texture"), c.fields(), &fault) == null);
}

fn checkText(source: []const u8, fault: *Fault) !?DecodeError!void {
    var c: Compiled = undefined;
    try c.init(source);
    defer c.deinit();
    const view = c.reader.record(0).?;
    return check(view.schema_id, c.fields(), fault);
}

test "a string table decodes, its messages read in order" {
    var c: Compiled = undefined;
    try c.init(
        \\foundry:string_table t:strings.pl {
        \\    domain t:strings locale "pl"
        \\    messages [ { key "menu.play" text "Graj" } { key "hud.beacons_2" text "{n, plural, one {#} other {#}}" } ]
        \\}
    );
    defer c.deinit();
    var fault: Fault = .{};
    const table = try decodeTable(c.fields(), &fault);
    try testing.expect(table.domain.eql(ContentId.fromString("t:strings")));
    try testing.expectEqualStrings("pl", table.locale);
    try testing.expect(!table.base);
    try testing.expectEqual(@as(usize, 2), table.len());
    try testing.expectEqualStrings("hud.beacons_2", table.at(1).key);
    var names: message.Names = .{};
    try checkMessage(table, 1, &names, &fault);
    try testing.expect(names.has("n"));
    try (check(c.reader.record(0).?.schema_id, c.fields(), &fault).?);
}

test "a string table's refusals are named, with the message and the byte" {
    const head = "foundry:string_table t:s { domain t:d locale \"en\" messages [ ";
    const Case = struct { text: []const u8, err: DecodeError, index: ?u16 = null, offset: ?u16 = null };
    const cases = [_]Case{
        .{ .text = "foundry:string_table t:s { domain t:d locale \"en_GB\" messages [ ] }", .err = error.InvalidLocale },
        .{ .text = head ++ "{ key \"Menu.play\" text \"x\" } ] }", .err = error.InvalidKey, .index = 0 },
        .{ .text = head ++ "{ key \"a\" text \"x\" } { key \"menu.\" text \"x\" } ] }", .err = error.InvalidKey, .index = 1 },
        .{ .text = head ++ "{ key \"a..b\" text \"x\" } ] }", .err = error.InvalidKey, .index = 0 },
        .{ .text = head ++ "{ key \"menu play\" text \"x\" } ] }", .err = error.InvalidKey, .index = 0 },
        .{ .text = head ++ "{ key \"a\" text \"x\" } { key \"b\" text \"y\" } { key \"a\" text \"z\" } ] }", .err = error.DuplicateKey, .index = 2 },
        .{ .text = head ++ "{ key \"a\" text \"ok\" } { key \"b\" text \"x {n, plural, one {#}}\" } ] }", .err = error.PluralWithoutOther, .index = 1, .offset = 22 },
        .{ .text = head ++ "{ key \"a\" text \"{n, date}\" } ] }", .err = error.UnknownArgumentType, .index = 0, .offset = 8 },
        .{ .text = head ++ "{ key \"a\" text \"{n\" } ] }", .err = error.UnbalancedBraces, .index = 0, .offset = 2 },
    };
    for (cases) |case| {
        var fault: Fault = .{};
        const result = (try checkText(case.text, &fault)).?;
        testing.expectError(case.err, result) catch |err| {
            std.debug.print("record: {s}\n", .{case.text});
            return err;
        };
        try testing.expectEqual(case.index, fault.index);
        try testing.expectEqual(case.offset, fault.offset);
    }

    var many: std.ArrayList(u8) = .empty;
    defer many.deinit(t_gpa);
    try many.appendSlice(t_gpa, head);
    for (0..max_messages + 1) |i| try many.print(t_gpa, "{{ key \"k{d}\" text \"x\" }} ", .{i});
    try many.appendSlice(t_gpa, "] }");
    var fault: Fault = .{};
    try testing.expectError(error.TooManyMessages, (try checkText(many.items, &fault)).?);

    var buf: [192]u8 = undefined;
    try testing.expectEqualStrings(
        "has a message that has a plural without an other case (messages 1, byte 22)",
        describeAt(error.PluralWithoutOther, .{ .list = .messages, .index = 1, .offset = 22 }, &buf),
    );
    try testing.expectEqualStrings("has one key twice (messages 2)", describeAt(error.DuplicateKey, .{ .list = .messages, .index = 2 }, &buf));
}
