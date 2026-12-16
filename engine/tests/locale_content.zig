//! The engine's shipped languages, read from their source (`docs/design/localization.md` §4 and
//! §11.2, ADR-0099).
//!
//! `content/core/locales.fdt` is compiled and every `foundry:locale` in it decoded, which checks
//! each of CLDR's samples against its rules. This test adds what decoding cannot know: which
//! locales ship, that every category a locale's rules can select has samples, and the categories
//! each language must have.

const std = @import("std");
const core = @import("core");
const data = @import("data");
const platform = @import("platform");
const locale = @import("locale");
const options = @import("mod_pipeline_options");

const testing = std.testing;
const Category = locale.Category;

const Expected = struct {
    id: []const u8,
    tag: []const u8,
    cardinal: []const Category,
    ordinal: []const Category,
};

const expected = [_]Expected{
    .{ .id = "foundry:locale.en", .tag = "en", .cardinal = &.{ .one, .other }, .ordinal = &.{ .one, .two, .few, .other } },
    .{ .id = "foundry:locale.pl", .tag = "pl", .cardinal = &.{ .one, .few, .many, .other }, .ordinal = &.{.other} },
};

test "M46 every CLDR sample of the shipped languages selects its category" {
    const gpa = testing.allocator;
    const os = try platform.os.Os.init(gpa, .{ .app_name = "foundry-locales", .env = &.{} });
    defer os.deinit();
    const path = try platform.os.joinPath(gpa, &.{ options.core_content_dir, "locales.fdt" });
    defer gpa.free(path);
    const text = try os.readFile(gpa, path, 1 << 20);
    defer gpa.free(text);

    var registry: data.Registry = .init(gpa, .default);
    defer registry.deinit(gpa);
    try locale.schemas.registerAll(gpa, &registry);
    var diags: data.Diagnostics = .init(gpa, .default);
    defer diags.deinit(gpa);
    var doc = try data.parser.parse(gpa, "locales.fdt", text, .{ .namespace = "foundry" }, &diags);
    defer doc.deinit(gpa);
    var package = try data.check.Package.init(gpa, "foundry:core", 1, .default);
    defer package.deinit(gpa);
    try package.addDocument(gpa, &doc, &registry, &diags);
    var bytes: std.ArrayList(u8) = .empty;
    defer bytes.deinit(gpa);
    try data.fpk.write(gpa, &package, &registry, &bytes);
    var reader = try data.fpk.Reader.open(gpa, bytes.items, .default);
    defer reader.deinit();

    var found: usize = 0;
    var i: u32 = 0;
    while (reader.record(i)) |view| : (i += 1) {
        if (!view.schema_id.eql(locale.schemas.schema.id)) continue;
        const fields = reader.fieldsOf(view, reader.schemaFor(view.schema_id).?.*);
        var fault: locale.schemas.Fault = .{};
        const decoded = locale.schemas.decode(fields, &fault) catch |err| {
            var why: [192]u8 = undefined;
            std.debug.print("'{s}' {s}\n", .{ view.name, locale.schemas.describeAt(err, fault, &why) });
            return err;
        };
        const want = for (expected) |e| {
            if (view.id.eql(core.ContentId.fromString(e.id))) break e;
        } else {
            std.debug.print("'{s}' ships and is not expected here\n", .{view.name});
            return error.TestUnexpectedResult;
        };
        found += 1;
        try testing.expectEqualStrings(want.tag, decoded.tag);

        // Each kind's categories are exactly the language's, and each has samples.
        for ([_]bool{ false, true }) |ordinal| {
            const rules = if (ordinal) &decoded.ordinal else &decoded.cardinal;
            const categories = if (ordinal) want.ordinal else want.cardinal;
            for (std.enums.values(Category)) |category| {
                const listed = std.mem.indexOfScalar(Category, categories, category) != null;
                try testing.expectEqual(listed, rules.has(category));
                if (listed) testing.expect(try hasSamples(fields, ordinal, category)) catch |err| {
                    std.debug.print("'{s}' has no {s} samples for {t}\n", .{ view.name, if (ordinal) "ordinal" else "cardinal", category });
                    return err;
                };
            }
        }
    }
    try testing.expectEqual(expected.len, found);
}

/// Whether the record's `samples` list an entry for `category` of this kind.
fn hasSamples(fields: data.fpk.Fields, ordinal: bool, category: Category) !bool {
    const samples_index = indexOf(fields, "samples") orelse return false;
    const list = (try fields.listAt(samples_index)) orelse return false;
    for (0..list.len) |k| {
        const entry = (try list.nestedAt(@intCast(k))).?;
        const is_ordinal = (try entry.boolAt(indexOf(entry, "ordinal").?)) orelse false;
        const text = (try entry.stringAt(indexOf(entry, "category").?)).?;
        if (is_ordinal == ordinal and Category.parse(text) == category) return true;
    }
    return false;
}

fn indexOf(fields: data.fpk.Fields, field: []const u8) ?u32 {
    for (fields.fields, 0..) |f, i| if (std.mem.eql(u8, f.name, field)) return @intCast(i);
    return null;
}
