//! Compiling a package directory into a `.fpk`.
//!
//! Everything that is not argument parsing or writing to a terminal, so that the whole
//! compile is one call a test can make. `fpack`'s `main.zig` is the shell around it, and so
//! is a workspace's build: **this is `author`'s compiler** (`editor.md` §3), and it moved
//! here at M15 step 2 from `tools/fpack/pack.zig` because the editor needs the same compile
//! and `fpack` needs the editor's dependency handling — two hosts, one implementation,
//! rather than two compilers that must agree.
//!
//! **`data` cannot open a file; this is the module that can.** The parser is handed bytes
//! and answers `@import` through a callback, and here is where that callback finally reads
//! a disk. Everything below `data` in the pipeline stays a pure function; the impurity is
//! collected in one place, on purpose.
//!
//! **Order is fixed everywhere it could vary** (I9). Directory listings are sorted, files
//! are parsed in that order, derived assets follow the same order, and a package therefore
//! compiles to the same bytes on any machine whose files are the same. A filesystem's own
//! enumeration order is not a specification and must never reach the output.
//!
//! Design: `docs/design/content-schemas.md` §6, `docs/design/assets.md` §3,
//! `docs/design/editor.md` §3 and §4, and `docs/design/meshes.md` §6.

const std = @import("std");
const core = @import("core");
const data = @import("data");
const asset = @import("asset");
const mod = @import("mod");
const scene = @import("scene");
const platform = @import("platform");

const dependency = @import("dependency.zig");
const gltf = @import("gltf/root.zig");
const physics3d = @import("physics3d");
const input = @import("input");
const locale = @import("locale");

const Allocator = std.mem.Allocator;
const Diagnostics = data.Diagnostics;
const Document = data.Document;
/// The parser's bounds, under a name of its own because `Walk` has bounds of its own too
/// and the two must not be spelled the same inside it.
const ContentLimits = data.Limits;
const Location = data.diagnostic.Location;
const Os = platform.os.Os;
const Registry = data.Registry;

/// The extension a content source file has. Not configurable: a second spelling is a second
/// specification, and ADR-0020 named the format's extension once.
pub const source_extension = "fdt";

pub const Error = error{
    /// At least one diagnostic of severity `error` was recorded. The diagnostics are the
    /// result; this is the signal, as it is everywhere else in the pipeline.
    ContentInvalid,
    /// The package directory could not be read, or the output could not be written. Not a
    /// content problem, and reported separately from one.
    IoFailed,
    /// The directory is larger than the caller allows: more sources, more entries or more
    /// depth than the `Walk.Limits` it passed. `fpack` passes none, so it never sees this.
    ///
    /// Its own member rather than `ContentInvalid`, because nothing about the package's
    /// content is wrong — there is simply too much of it to look at, and the difference
    /// decides whether an author edits a file or moves a tree.
    OverBudget,
} || Allocator.Error;

/// Where a package's manifest is written.
///
/// **One fixed name**, so that a tool with only the source tree can find a package's
/// identity without compiling it, and so that the pre-pass below has one file to read
/// rather than a directory to scan.
pub const manifest_file = "mod.fdt";

/// What a package says it is.
///
/// **The caller owns `name`**, allocated with the `gpa` it passed to `compile`. It cannot
/// borrow: it is read out of a parse tree that is gone before the compile finishes, and
/// pointing at the compiled bytes instead would tie a two-word answer to a buffer the
/// caller may already have written out and freed.
pub const Identity = struct {
    /// The package's `namespace:name`, which is the content id of its manifest record.
    name: []const u8,
    version: u32,
};

pub const Options = struct {
    limits: ContentLimits = .default,
    /// Cap on one source file, so a directory full of something else is refused rather
    /// than read.
    max_source_bytes: usize = 16 * 1024 * 1024,
    /// Where compiled assets go, or null if the caller is not expecting any.
    ///
    /// **The one thing `fpack` writes that the package directory did not contain.** An
    /// authoring format compiles to a runtime one (`CLAUDE.md` §6), and a tile grid is the
    /// first asset kind where those are different files — so the output is the `.fpk` *and*
    /// a small tree of generated assets, kept apart from the sources so that what a person
    /// wrote and what a tool produced are never confused for one another. A package
    /// containing something that needs compiling and no place to put it is a usage error,
    /// reported as one.
    assets_out: ?[]const u8 = null,
    /// The packages this one is compiled *against*, or null when it is compiled alone.
    ///
    /// **Explicit, and never discovered** (`editor.md` §4). A compile that searched for
    /// dependencies would compile differently on two machines with the same source, which
    /// is the one thing a content compiler may not do (I9) — so a host that wants a
    /// package's records checked against a dependency's schemas names the `.fpk` files it
    /// means, and a dependency it forgets is a diagnostic rather than a lucky find.
    dependencies: ?*const dependency.Set = null,
    /// How much of the package directory the walk may look at.
    ///
    /// **Unbounded unless a host asks**, which is what `fpack` has always compiled under:
    /// its existing invocations stay compatible (`editor.md` §8), and a person compiling
    /// their own directory from a command line has already chosen its size. A workspace
    /// passes `editor.md` §4's bounds instead, because an editor holds what it discovers.
    walk: Walk.Limits = .unbounded,
    /// Bounds for glTF, an authoring input parsed only by this compiler.
    gltf_limits: gltf.Limits = .default,
};

/// Compiles the package rooted at `dir` and appends the `.fpk` bytes to `out`.
///
/// The four passes are separate because each one needs the whole of the one before:
/// every schema in the package must be registered before any record is checked, every
/// authored record must be checked before derivation can know which files are already
/// spoken for, and every record must exist before the writer can lay one out.
pub fn compile(
    gpa: Allocator,
    os: *Os,
    dir: []const u8,
    options: Options,
    registry: *Registry,
    diags: *Diagnostics,
    out: *std.ArrayList(u8),
) Error!Identity {
    var arena: core.Arena = .init(gpa);
    defer arena.deinit();

    // **Before anything else**, because the package's namespace decides what a bare schema
    // name in its own text expands to, and the namespace now comes from inside the package
    // (ADR-0027). This is the pre-pass that decision named as its cost.
    const identity = try readIdentity(gpa, os, dir, options, diags);
    errdefer gpa.free(identity.name);

    var pkg = data.Package.init(gpa, identity.name, identity.version, options.limits) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        else => {
            try diags.addFmt(gpa, .err, .whole(manifest_file), 1, "", "'{s}' is not a valid package name: {s}", .{ identity.name, @errorName(err) });
            return error.ContentInvalid;
        },
    };
    defer pkg.deinit(gpa);

    var walk = try Walk.run(gpa, arena.allocator(), os, dir, options.walk, diags);
    defer walk.deinit(gpa);

    try registerAvailableSchemas(gpa, options.dependencies, registry, diags);

    var loader: Loader = .{ .gpa = gpa, .arena = arena.allocator(), .os = os, .root = dir, .options = options };
    defer loader.deinit();

    var failed = false;

    // 1. Parse every source file, in sorted order.
    var docs: std.ArrayList(Document) = .empty;
    defer {
        for (docs.items) |*doc| doc.deinit(gpa);
        docs.deinit(gpa);
    }
    for (walk.sources.items) |rel| {
        const bytes = loader.read(rel) catch |err| {
            failed = true;
            try diags.addFmt(gpa, .err, .whole(rel), 1, "", "could not be read: {s}", .{@errorName(err)});
            continue;
        };
        var doc = data.parser.parse(gpa, rel, bytes, .{
            .namespace = pkg.namespace(),
            .limits = options.limits,
            .resolver = loader.resolver(),
        }, diags) catch |err| switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            else => {
                failed = true;
                continue;
            },
        };
        errdefer doc.deinit(gpa);
        try docs.append(gpa, doc);
    }

    // 2. Every schema in the package, before any record is checked — a record in the first
    //    file may instantiate a schema declared in the last.
    for (docs.items) |*doc| {
        pkg.registerSchemas(gpa, doc, registry, diags) catch |err| switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            error.ContentInvalid => failed = true,
        };
    }

    // 3. Every authored runtime record. `foundry:model_import` and `foundry:collision_import`
    //    are checked into a private authoring package instead: each is replaced by what it
    //    compiles into, and never reaches the FPK.
    var imports = data.Package.init(gpa, identity.name, identity.version, options.limits) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        else => unreachable, // the same identity constructed `pkg` above
    };
    defer imports.deinit(gpa);
    for (docs.items) |*doc| {
        const runtime_records = try filterRecords(arena.allocator(), doc.records, false);
        const import_records = try filterRecords(arena.allocator(), doc.records, true);
        var runtime_doc = doc.*;
        runtime_doc.records = runtime_records;
        var import_doc = doc.*;
        import_doc.records = import_records;
        if (runtime_records.len != 0) pkg.addRecords(gpa, &runtime_doc, registry, diags) catch |err| switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            error.ContentInvalid => failed = true,
        };
        if (import_records.len != 0) imports.addRecords(gpa, &import_doc, registry, diags) catch |err| switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            error.ContentInvalid => failed = true,
        };
    }

    // 3b. Authoring-format assets, compiled into the output tree. Their emitted paths join
    //     `walk.assets`, so derivation treats them exactly as it treats a `.png` an author
    //     dropped in — one derivation rule, one collision check, no special case.
    compileGrids(gpa, arena.allocator(), os, dir, options, &walk, &loader, diags) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        error.IoFailed => return error.IoFailed,
        error.ContentInvalid => failed = true,
    };
    compileLuts(gpa, arena.allocator(), os, dir, options, &walk, &loader, diags) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        error.IoFailed => return error.IoFailed,
        error.ContentInvalid => failed = true,
    };
    compileFonts(gpa, arena.allocator(), os, dir, options, &walk, &loader, diags) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        error.IoFailed => return error.IoFailed,
        error.ContentInvalid => failed = true,
    };

    // 3c. glTF authoring inputs become ordinary Foundry records and runtime assets. The
    //     generated text takes the same parser/checker path as handwritten content.
    var references: std.ArrayList(ImportReference) = .empty;
    var models_failed = false;
    const imported_source = compileModels(gpa, arena.allocator(), os, dir, options, &walk, &loader, &imports, docs.items, &pkg, registry, &references, diags) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        error.IoFailed => return error.IoFailed,
        error.ContentInvalid => blk: {
            failed = true;
            models_failed = true;
            break :blk null;
        },
    };
    if (imported_source) |source| {
        var doc = data.parser.parse(gpa, gltf_file, source, .{
            .namespace = pkg.namespace(),
            .limits = options.limits,
        }, diags) catch |err| switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            else => return error.ContentInvalid,
        };
        defer doc.deinit(gpa);
        pkg.addRecords(gpa, &doc, registry, diags) catch |err| switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            error.ContentInvalid => failed = true,
        };
    }

    // 4. Derived asset records, materialised as text and compiled by the same parser and
    //    the same checker the authored ones went through.
    const derived_source = derive(gpa, arena.allocator(), &walk, &pkg, registry, diags) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        error.ContentInvalid => blk: {
            failed = true;
            break :blk null;
        },
    };
    if (derived_source) |source| {
        var doc = data.parser.parse(gpa, derived_file, source, .{
            .namespace = pkg.namespace(),
            .limits = options.limits,
        }, diags) catch |err| switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            else => return error.ContentInvalid,
        };
        defer doc.deinit(gpa);
        pkg.addRecords(gpa, &doc, registry, diags) catch |err| switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            error.ContentInvalid => failed = true,
        };
    }

    // 4b. What the imports named that their text does not carry: a surface lives in a
    //     `.fcol`'s bytes, so no checker sees it. Checked once every record is in, so a proxy,
    //     a derived `.fcol` and a dependency's record all count; skipped when an import failed,
    //     whose records would be missing for that reason alone.
    if (!models_failed and !try checkImportReferences(gpa, references.items, &pkg, options.dependencies, diags)) failed = true;

    if (failed or diags.failed) return error.ContentInvalid;

    const written_from = out.items.len;
    data.fpk.write(gpa, &pkg, registry, out) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        else => {
            try diags.addFmt(gpa, .err, .whole(dir), 1, "", "could not be written: {s}", .{@errorName(err)});
            return error.ContentInvalid;
        },
    };

    // 5. Records whose meaning a schema's types cannot say, decoded from the package as
    //    written by the decoder the engine runs, so fpack, the editor and a load refuse alike.
    if (!try checkMeanings(gpa, out.items[written_from..], docs.items, dir, options.limits, registry, diags)) {
        out.shrinkRetainingCapacity(written_from);
        return error.ContentInvalid;
    }

    // 6. A layout's keys against their domain's base table, in this package or a dependency:
    //    a layout names only messages without arguments (`localization.md` §8). A key no base
    //    in view has is counted where it resolves, at load, since a table may come from a mod.
    if (!try checkLayoutKeys(gpa, out.items[written_from..], docs.items, dir, options.limits, options.dependencies, diags)) {
        out.shrinkRetainingCapacity(written_from);
        return error.ContentInvalid;
    }

    return identity;
}

/// Whether every `foundry:light`, `foundry:component_type`, `foundry:environment`, `foundry:particle_emitter`, `foundry:ui_layout`, `foundry:music_playlist`, `foundry:music_stinger`,
/// mixing record and `foundry:sound` in a written package decodes (ADR-0064, ADR-0066, ADR-0067,
/// ADR-0068). A refusal names the record and its field, at the line that declared it when one
/// did. IDs resolve across packages, so whether a playlist's tracks are sounds, or a bus's
/// effects are effects, is checked where they resolve, at load; and a sound's loop region needs
/// its decoded length, so it is checked against that where the sound is decoded.
fn checkMeanings(
    gpa: Allocator,
    bytes: []const u8,
    docs: []const Document,
    dir: []const u8,
    limits: data.Limits,
    registry: *Registry,
    diags: *Diagnostics,
) Error!bool {
    var reader = data.fpk.Reader.open(gpa, bytes, limits) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        // The writer above produced these bytes; a package it cannot reopen is a defect in it.
        else => unreachable,
    };
    defer reader.deinit();
    var ok = true;
    var i: u32 = 0;
    while (reader.record(i)) |view| : (i += 1) {
        const schema = reader.schemaFor(view.schema_id) orelse continue;
        const fields = reader.fieldsOf(view, schema.*);
        var input_fault: input.schemas.Fault = .{};
        var input_why: [96]u8 = undefined;
        var layout_fault: asset.ui_layout.Fault = .{};
        var layout_why: [192]u8 = undefined;
        var locale_fault: locale.schemas.Fault = .{};
        var locale_why: [192]u8 = undefined;
        const what: []const u8, const why: []const u8 = if (view.schema_id.eql(asset.light.schema.id)) blk: {
            _ = asset.light.decode(fields) catch |err| break :blk .{ "light", asset.light.describe(err) };
            continue;
        } else if (view.schema_id.eql(asset.environment.schema.id)) blk: {
            _ = asset.environment.decode(fields) catch |err| break :blk .{ "environment", asset.environment.describe(err) };
            continue;
        } else if (view.schema_id.eql(asset.tone.tone_schema.id)) blk: {
            _ = asset.tone.decodeTone(fields) catch |err| break :blk .{ "tone", asset.tone.describe(err) };
            continue;
        } else if (view.schema_id.eql(asset.tone.grade_schema.id)) blk: {
            _ = asset.tone.decodeGrade(fields) catch |err| break :blk .{ "colour grade", asset.tone.describe(err) };
            continue;
        } else if (view.schema_id.eql(asset.particle_emitter.particle_emitter.id)) blk: {
            _ = asset.particle_emitter.decode(fields) catch |err| break :blk .{ "particle emitter", asset.particle_emitter.describe(err) };
            continue;
        } else if (view.schema_id.eql(asset.music.playlist.id)) blk: {
            _ = asset.music.decodePlaylist(fields) catch |err| break :blk .{ "music playlist", asset.music.describe(err) };
            continue;
        } else if (view.schema_id.eql(asset.music.stinger.id)) blk: {
            _ = asset.music.decodeStinger(fields) catch |err| break :blk .{ "music stinger", asset.music.describe(err) };
            continue;
        } else if (view.schema_id.eql(asset.schemas.sound.id)) blk: {
            _ = asset.mix.decodeSound(fields) catch |err| break :blk .{ "sound", asset.mix.describe(err) };
            continue;
        } else if (asset.mix.check(view.schema_id, fields)) |result| blk: {
            result catch |err| break :blk .{ asset.mix.noun(view.schema_id).?, asset.mix.describe(err) };
            continue;
        } else if (view.schema_id.eql(asset.nav_mesh.nav_mesh.id)) blk: {
            _ = asset.nav_mesh.decode(fields) catch |err| break :blk .{ "navigation mesh", asset.nav_mesh.describe(err) };
            continue;
        } else if (view.schema_id.eql(asset.nav_mesh.nav_area.id)) blk: {
            _ = asset.nav_mesh.decodeArea(fields) catch |err| break :blk .{ "navigation area", asset.nav_mesh.describe(err) };
            continue;
        } else if (view.schema_id.eql(asset.animation_set.schema.id)) blk: {
            asset.animation_set.check(fields) catch |err| break :blk .{ "animation set", asset.animation_set.describe(err) };
            continue;
        } else if (view.schema_id.eql(asset.animation_machine.schema.id)) blk: {
            asset.animation_machine.check(fields) catch |err| break :blk .{ "animation machine", asset.animation_machine.describe(err) };
            continue;
        } else if (view.schema_id.eql(scene.record_component.schema.id)) blk: {
            // The schema it names may be a dependency's, so it is found in the registry the
            // package was checked against, not in the package alone.
            _ = scene.record_component.check(view.id, fields, registry) catch |err| break :blk .{ "component type", scene.record_component.describe(err) };
            continue;
        } else if (view.schema_id.eql(asset.ui_layout.ui_layout.id)) blk: {
            asset.ui_layout.check(fields, &layout_fault) catch |err| break :blk .{ "ui layout", asset.ui_layout.describeAt(err, layout_fault, &layout_why) };
            continue;
        } else if (input.schemas.check(view.schema_id, fields, &input_fault)) |result| blk: {
            result catch |err| break :blk .{ input.schemas.noun(view.schema_id).?, input.schemas.describeAt(err, input_fault, &input_why) };
            continue;
        } else if (locale.schemas.check(view.schema_id, fields, &locale_fault)) |result| blk: {
            result catch |err| break :blk .{ locale.schemas.noun(view.schema_id).?, locale.schemas.describeAt(err, locale_fault, &locale_why) };
            continue;
        } else continue;
        ok = false;
        if (declarationOf(docs, view.id)) |origin| {
            try diags.addFmt(gpa, .err, origin.location(), origin.length, origin.line_text, "{s} '{s}' {s}", .{ what, view.name, why });
        } else {
            try diags.addFmt(gpa, .err, .whole(dir), 1, "", "{s} '{s}' {s}", .{ what, view.name, why });
        }
    }
    return ok;
}

/// Whether every `#key` of every version 2 `foundry:ui_layout` names a message without
/// arguments, where its domain's base table is in view. A refusal names the layout, its node
/// and the key, at the line that declared the layout.
fn checkLayoutKeys(
    gpa: Allocator,
    bytes: []const u8,
    docs: []const Document,
    dir: []const u8,
    limits: data.Limits,
    dependencies: ?*const dependency.Set,
    diags: *Diagnostics,
) Error!bool {
    var reader = data.fpk.Reader.open(gpa, bytes, limits) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        // The writer produced these bytes, and `checkMeanings` reopened them.
        else => unreachable,
    };
    defer reader.deinit();
    var ok = true;
    var i: u32 = 0;
    while (reader.record(i)) |view| : (i += 1) {
        if (!view.schema_id.eql(asset.ui_layout.ui_layout.id)) continue;
        const fields = reader.fieldsOf(view, reader.schemaFor(view.schema_id).?.*);
        // Checked whole by `checkMeanings`, so these reads succeed.
        const head = asset.ui_layout.header(fields) catch continue;
        const domain = head.strings orelse continue;
        var n: u32 = 0;
        while (n < head.nodes.len) : (n += 1) {
            var fault: asset.ui_layout.Fault = .{};
            const node = asset.ui_layout.node(head, n, &fault) catch continue;
            for ([_]asset.ui_layout.Text{ node.text, node.tooltip }, [_][]const u8{ "text", "tooltip" }) |text, field| {
                if (text != .key) continue;
                const message = baseMessage(&reader, dependencies, domain, text.key) orelse continue;
                var names: locale.message.Names = .{};
                var offset: usize = 0;
                // A malformed message is the table's refusal, made where it is checked.
                locale.message.check(message, &names, &offset) catch continue;
                if (names.count == 0) continue;
                ok = false;
                const origin: ?data.parser.Origin = declarationOf(docs, view.id);
                const fmt = "ui layout '{s}' names #{s} (node '{s}', field '{s}'), whose message takes arguments; a layout names only messages without them, and words with values are bindings the game formats";
                const args = .{ view.name, text.key, node.name, field };
                if (origin) |o| {
                    try diags.addFmt(gpa, .err, o.location(), o.length, o.line_text, fmt, args);
                } else {
                    try diags.addFmt(gpa, .err, .whole(dir), 1, "", fmt, args);
                }
            }
        }
    }
    return ok;
}

/// The text of `key` in `domain`'s base table, in this package or a dependency, or null when
/// no base in view has it.
fn baseMessage(own: *const data.fpk.Reader, dependencies: ?*const dependency.Set, domain: core.ContentId, key: []const u8) ?[]const u8 {
    if (baseMessageIn(own, domain, key)) |text| return text;
    const set = dependencies orelse return null;
    for (set.items()) |*package| if (baseMessageIn(&package.reader, domain, key)) |text| return text;
    return null;
}

fn baseMessageIn(reader: *const data.fpk.Reader, domain: core.ContentId, key: []const u8) ?[]const u8 {
    var i: u32 = 0;
    while (reader.record(i)) |view| : (i += 1) {
        if (!view.schema_id.eql(locale.schemas.table_schema.id)) continue;
        const schema = reader.schemaFor(view.schema_id) orelse continue;
        var fault: locale.schemas.Fault = .{};
        const table = locale.schemas.decodeTable(reader.fieldsOf(view, schema.*), &fault) catch continue;
        if (!table.base or !table.domain.eql(domain)) continue;
        var m: u16 = 0;
        while (m < table.len()) : (m += 1) {
            const entry = table.at(m);
            if (std.mem.eql(u8, entry.key, key)) return entry.text;
        }
    }
    return null;
}

/// Where record `id` was defined in this package's sources, if it was.
fn declarationOf(docs: []const Document, id: core.ContentId) ?data.parser.Origin {
    for (docs) |doc| for (doc.records) |record| {
        if (record.kind == .define and record.id.eql(id)) return record.origin;
    };
    return null;
}

/// Registers the schemas an author can use before the package's own declarations.
///
/// The compiler and an interactive workspace must begin with exactly the same registry or
/// a record can be accepted in one and refused in the other. This is therefore part of the
/// reusable compiler boundary, not a second list maintained by the editor. Dependency
/// schemas come first so that a disagreeing local declaration is reported against the local
/// source the author can change (`editor.md` §4).
pub fn registerAvailableSchemas(
    gpa: Allocator,
    dependencies: ?*const dependency.Set,
    registry: *Registry,
    diags: *Diagnostics,
) Error!void {
    if (dependencies) |set| {
        set.registerSchemas(gpa, registry, diags) catch |err| switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            error.ContentInvalid => return error.ContentInvalid,
            // `registerSchemas` reads nothing: it walks packages the set already opened.
            error.IoFailed, error.OverBudget => unreachable,
        };
    }

    // `foundry:mod` is checked like every other record rather than by a compiler-only
    // special case.
    mod.schemas.registerAll(gpa, registry) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        else => {
            try diags.addFmt(gpa, .err, .whole("<engine>"), 1, "", "the engine's manifest schema did not register: {s}", .{data.schema.describeRegisterError(err)});
            return error.ContentInvalid;
        },
    };

    asset.schemas.registerAll(gpa, registry) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        else => {
            try diags.addFmt(gpa, .err, .whole("<engine>"), 1, "", "the engine's asset schemas did not register: {s}", .{data.schema.describeRegisterError(err)});
            return error.ContentInvalid;
        },
    };

    asset.tilemap.registerAll(gpa, registry) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        else => {
            try diags.addFmt(gpa, .err, .whole("<engine>"), 1, "", "the engine's tilemap schemas did not register: {s}", .{data.schema.describeRegisterError(err)});
            return error.ContentInvalid;
        },
    };

    asset.ui_theme.registerAll(gpa, registry) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        else => {
            try diags.addFmt(gpa, .err, .whole("<engine>"), 1, "", "the engine's ui theme schema did not register: {s}", .{data.schema.describeRegisterError(err)});
            return error.ContentInvalid;
        },
    };

    asset.ui_layout.registerAll(gpa, registry) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        else => {
            try diags.addFmt(gpa, .err, .whole("<engine>"), 1, "", "the engine's ui layout schema did not register: {s}", .{data.schema.describeRegisterError(err)});
            return error.ContentInvalid;
        },
    };

    asset.particle_emitter.registerAll(gpa, registry) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        else => {
            try diags.addFmt(gpa, .err, .whole("<engine>"), 1, "", "the engine's particle emitter schema did not register: {s}", .{data.schema.describeRegisterError(err)});
            return error.ContentInvalid;
        },
    };

    asset.music.registerAll(gpa, registry) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        else => {
            try diags.addFmt(gpa, .err, .whole("<engine>"), 1, "", "the engine's music schemas did not register: {s}", .{data.schema.describeRegisterError(err)});
            return error.ContentInvalid;
        },
    };

    asset.mix.registerAll(gpa, registry) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        else => {
            try diags.addFmt(gpa, .err, .whole("<engine>"), 1, "", "the engine's mixing schemas did not register: {s}", .{data.schema.describeRegisterError(err)});
            return error.ContentInvalid;
        },
    };

    asset.nav_mesh.registerAll(gpa, registry) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        else => {
            try diags.addFmt(gpa, .err, .whole("<engine>"), 1, "", "the engine's navigation mesh schema did not register: {s}", .{data.schema.describeRegisterError(err)});
            return error.ContentInvalid;
        },
    };

    asset.animation_set.registerAll(gpa, registry) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        else => {
            try diags.addFmt(gpa, .err, .whole("<engine>"), 1, "", "the engine's animation set schema did not register: {s}", .{data.schema.describeRegisterError(err)});
            return error.ContentInvalid;
        },
    };

    scene.schemas.registerAll(gpa, registry) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        else => {
            try diags.addFmt(gpa, .err, .whole("<engine>"), 1, "", "the engine's entity schemas did not register: {s}", .{data.schema.describeRegisterError(err)});
            return error.ContentInvalid;
        },
    };

    input.schemas.registerAll(gpa, registry) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        else => {
            try diags.addFmt(gpa, .err, .whole("<engine>"), 1, "", "the engine's input schemas did not register: {s}", .{data.schema.describeRegisterError(err)});
            return error.ContentInvalid;
        },
    };

    locale.schemas.registerAll(gpa, registry) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        else => {
            try diags.addFmt(gpa, .err, .whole("<engine>"), 1, "", "the engine's locale schemas did not register: {s}", .{data.schema.describeRegisterError(err)});
            return error.ContentInvalid;
        },
    };
}

/// Every schema `registerAvailableSchemas` registers without a dependency, by the spelling
/// an author writes.
///
/// A registry holds hashes, not names, because nothing that *reads* content needs a name.
/// Something that *writes* it does: a form offering "create a record" has to offer the
/// schema by the text that goes in the file. The list is therefore here rather than
/// assembled from the registry, and the test below fails if a schema is registered without
/// its spelling being added — which is the only way this stays true.
pub const engine_schema_names = [_][]const u8{
    mod.schemas.manifest_name,
    asset.schemas.texture_name,
    asset.schemas.mesh_name,
    asset.schemas.collision_mesh_name,
    asset.schemas.collision_hull_name,
    asset.schemas.collision_import_name,
    asset.schemas.skeleton_name,
    asset.schemas.animation_name,
    asset.schemas.material_name,
    asset.schemas.model_name,
    asset.schemas.model_import_name,
    asset.schemas.light_name,
    asset.schemas.environment_name,
    asset.schemas.tone_name,
    asset.schemas.color_grade_name,
    asset.schemas.color_lut_name,
    asset.schemas.font_name,
    asset.schemas.tilegrid_name,
    asset.schemas.sound_name,
    asset.schemas.script_name,
    asset.tilemap.tileset_name,
    asset.tilemap.layer_name,
    asset.tilemap.tilemap_name,
    asset.ui_theme.name,
    asset.ui_layout.name,
    asset.particle_emitter.name,
    asset.music.playlist_name,
    asset.music.stinger_name,
    asset.mix.bus_name,
    asset.mix.attenuation_name,
    asset.mix.filter_name,
    asset.mix.delay_name,
    asset.mix.reverb_name,
    asset.mix.compressor_name,
    asset.mix.limiter_name,
    asset.nav_mesh.nav_mesh_name,
    asset.nav_mesh.nav_area_name,
    asset.animation_set.name,
    asset.animation_machine.name,
    scene.schemas.entity_name,
    scene.schemas.scene_name,
    scene.hierarchy.transform_name,
    scene.animation.animator_name,
    scene.record_component.name,
    input.schemas.action_name,
    input.schemas.context_name,
    locale.schemas.name,
    locale.schemas.table_name,
};

/// Reads `mod.fdt` and takes the package's id and version from the manifest record in it.
///
/// **Parsed with a placeholder namespace**, which is safe for exactly the reason the format
/// makes it safe: content ids are always fully qualified, so nothing in a manifest is
/// expanded except a bare schema name — and the manifest's own schema reference must be
/// written out as `foundry:mod`, which is the one rule this pre-pass costs an author.
///
/// The file is parsed again in the ordinary pass, where the record is checked against the
/// schema like every other record. Nothing here checks anything: it reads two values and
/// gets out of the way.
fn readIdentity(
    gpa: Allocator,
    os: *Os,
    dir: []const u8,
    options: Options,
    diags: *Diagnostics,
) Error!Identity {
    // The requirements `readSelf` also reads are a workspace's business, not a compile's,
    // so they go in an arena that dies here rather than being carried and ignored.
    var scratch = core.Arena.init(gpa);
    defer scratch.deinit();
    const self = try readSelf(gpa, scratch.allocator(), os, dir, options, diags);
    return self.identity;
}

/// The name derived records are reported against.
///
/// Angle brackets because it is not a path and must never be mistaken for one: nothing on
/// disk can be opened to find the line a diagnostic points at, and the whole point of
/// derivation is that the file it describes was not written by anyone.
pub const derived_file = "<derived>";
pub const gltf_file = "<gltf>";

/// What a source package says about itself: who it is, and what must load before it.
pub const Self = struct {
    /// The package's id and version, from its manifest record. `name` is allocated with
    /// the gpa, as `Identity` documents.
    identity: Identity,
    /// What the package says must load before it, in declaration order, in `arena`.
    requires: []const SourceRequirement = &.{},
};

/// One entry of a source package's `requires`.
pub const SourceRequirement = struct {
    requirement: mod.Requirement,
    /// The `namespace:name` as the author wrote it.
    ///
    /// Carried beside the id rather than recovered from it: an id is a hash and nothing
    /// else (I2, ADR-0005), so a diagnostic that said `content(0x…)` where the author wrote
    /// `demo:torch` would be worse than saying nothing at all.
    name: []const u8,
    /// The `requires` field it was written in, so that a caller checking it against a
    /// granted set points at the line rather than at the file. Copied out of the parse —
    /// `file` and `line_text` both — into the arena `readSelf` was handed, like `requires`
    /// itself, because the parse is gone by the time anyone reads it.
    origin: data.parser.Origin,
};

/// Reads `mod.fdt` once and answers both questions a caller can have about it: what the
/// package is, and what it needs.
///
/// **Read from the manifest, because a workspace has source and nothing else.** A compiled
/// package carries the same requirement list in its manifest record, and the runtime reads
/// it from there; a session that is about to hand an editor a set of dependency files has
/// to decide *before* compiling whether those are the files this package is written against
/// (`editor.md` §4), and the only place that says so is the source.
///
/// **A `requires` this cannot follow is not reported here.** The ordinary pass checks the
/// manifest record against `foundry:mod` like any other record, so a malformed one is a
/// compile error with a type name attached to it; saying so here as well would be two
/// messages for one mistake. What this does instead is refuse to guess: an unreadable
/// `requires` yields no requirements rather than wrong ones.
pub fn readSelf(
    gpa: Allocator,
    arena: Allocator,
    os: *Os,
    dir: []const u8,
    options: Options,
    diags: *Diagnostics,
) Error!Self {
    const read = os.readFileConfined(gpa, dir, manifest_file, options.max_source_bytes) catch |err| {
        try diags.addFmt(gpa, .err, .whole(manifest_file), 0, "", "every package states its own identity here and this one could not be read: {s}", .{@errorName(err)});
        return error.ContentInvalid;
    };
    defer gpa.free(read.bytes);

    // The same resolver the ordinary pass uses.  A manifest may `@import` like any other
    // file, and a package whose identity could not be read the way it will be compiled
    // would be one `fpack` accepts and an editor cannot open.
    var loader: Loader = .{ .gpa = gpa, .arena = arena, .os = os, .root = dir, .options = options };
    defer loader.deinit();

    var doc = data.parser.parse(gpa, manifest_file, read.bytes, .{
        .namespace = "package",
        .limits = options.limits,
        .resolver = loader.resolver(),
    }, diags) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        else => return error.ContentInvalid,
    };
    defer doc.deinit(gpa);

    var found: ?data.parser.RecordDecl = null;
    for (doc.records) |record| {
        if (record.kind != .define) continue;
        if (!record.schema.eql(mod.schemas.manifest.id)) continue;
        if (found != null) {
            try diags.addFmt(gpa, .err, .whole(manifest_file), 0, "", "a package describes itself once, and this one has two '{s}' records", .{mod.schemas.manifest_name});
            return error.ContentInvalid;
        }
        found = record;
    }
    const record = found orelse {
        try diags.addFmt(gpa, .err, .whole(manifest_file), 0, "", "no '{s}' record: a package's id and version are the content id and the version field of the manifest record here, and the schema must be written out in full", .{mod.schemas.manifest_name});
        return error.ContentInvalid;
    };

    var version: ?u32 = null;
    for (record.fields) |field| {
        if (!std.mem.eql(u8, field.name, mod.schemas.version_field)) continue;
        version = switch (field.value) {
            .int => |n| if (n >= 1 and n <= std.math.maxInt(u32)) @intCast(n) else null,
            else => null,
        };
    }

    // Freed if anything below refuses, because a caller that gets an error has no way to
    // free a name it was never handed.
    const name = try gpa.dupe(u8, record.text);
    errdefer gpa.free(name);

    const identity: Identity = .{
        .name = name,
        .version = version orelse {
            try diags.addFmt(gpa, .err, .whole(manifest_file), 0, "", "'{s}' needs a '{s}' field holding a whole number one or greater", .{ record.text, mod.schemas.version_field });
            return error.ContentInvalid;
        },
    };

    for (record.fields) |field| {
        if (!std.mem.eql(u8, field.name, mod.schemas.requires_field)) continue;
        return .{
            .identity = identity,
            .requires = try readRequirementList(arena, &doc, field),
        };
    }
    return .{ .identity = identity };
}

/// The requirements in one `requires` field, or none if it is not shaped like a list of
/// `{ id … }` records — see `readSelf` for why that is silence rather than a diagnostic.
fn readRequirementList(
    arena: Allocator,
    doc: *const data.parser.Document,
    field: data.parser.FieldDecl,
) Error![]const SourceRequirement {
    const items = switch (field.value) {
        .list => |items| items,
        else => return &.{},
    };

    const out = try arena.alloc(SourceRequirement, items.len);
    for (out, 0..) |*slot, i| {
        const nested = switch (items[i]) {
            .nested => |fields| fields,
            else => return &.{},
        };

        var id: ?core.ContentId = null;
        var min: ?u32 = null;
        var max: ?u32 = null;
        for (nested) |named| {
            if (std.mem.eql(u8, named.name, "id")) {
                id = switch (named.value) {
                    .id => |value| value,
                    else => return &.{},
                };
            } else if (std.mem.eql(u8, named.name, "min")) {
                min = wholeNumber(named.value) orelse return &.{};
            } else if (std.mem.eql(u8, named.name, "max")) {
                max = wholeNumber(named.value) orelse return &.{};
            }
        }

        const requirement: mod.Requirement = .{
            .id = id orelse return &.{},
            // `min 1` is what the schema defaults to, so a requirement that leaves it out
            // means "any version" here exactly as it does in a compiled package.
            .range = .{ .min = min orelse 1, .max = max },
        };
        slot.* = .{
            .requirement = requirement,
            // Copied out of the document, which is deinited before this returns.
            .name = try arena.dupe(u8, doc.stringOf(requirement.id.hash) orelse ""),
            // The `requires` field's own name, not its value: a caller's message begins
            // with the field, and underlining a whole list of records to say one of them is
            // wrong would be a caret that covers everything and points at nothing.
            //
            // Every slice in it is copied out of the parse for the same reason `name` is:
            // the file's name and the line's text both live in the document's arena, which
            // dies before this returns, and a diagnostic drawn from freed bytes is a crash
            // rather than a message.
            .origin = origin: {
                var origin = field.name_origin;
                origin.file = try arena.dupe(u8, origin.file);
                origin.line_text = try arena.dupe(u8, origin.line_text);
                break :origin origin;
            },
        };
    }
    return out;
}

fn wholeNumber(value: data.Value) ?u32 {
    return switch (value) {
        .int => |n| if (n >= 0 and n <= std.math.maxInt(u32)) @intCast(n) else null,
        else => null,
    };
}

// ---------------------------------------------------------------------------
// Walking the package
// ---------------------------------------------------------------------------

/// What a package directory contains, in one deterministic order.
pub const Walk = struct {
    /// Package-relative paths of `.fdt` files, sorted.
    sources: std.ArrayList([]const u8) = .empty,
    /// Package-relative paths of files whose extension names an asset kind, sorted.
    assets: std.ArrayList([]const u8) = .empty,
    /// Package-relative paths of authoring-format files that compile to an asset, sorted.
    ///
    /// A third list rather than a flag on `assets`, because these are *sources*: nothing
    /// downstream may reference one, and the file that ends up in the package is the one
    /// this compiles to.
    grids: std.ArrayList([]const u8) = .empty,
    /// `.cube` files, compiled into `.flut` beside the grids (`tone.md` §7.2).
    luts: std.ArrayList([]const u8) = .empty,
    /// `.ttf` files, compiled into `.ffnt` beside the tables (`text.md` §3).
    fonts: std.ArrayList([]const u8) = .empty,
    /// glTF authoring inputs. They compile away and never become runtime assets directly.
    models: std.ArrayList([]const u8) = .empty,
    /// Files unknown to the content registry, retained as possible glTF sidecars in an
    /// editor build snapshot. The importer opens only paths the glTF actually names.
    auxiliary: std.ArrayList([]const u8) = .empty,

    /// How much of a directory the walk is willing to look at.
    ///
    /// **A refusal has to happen before the thing it refuses exists.** A workspace holds
    /// what it discovers, so a granted tree with a million files in it must be an
    /// `OverBudget` diagnostic rather than a session that allocates a million names and
    /// then runs out of memory. The counts are checked as entries are taken, not after the
    /// lists are built — except the listing itself, which is `platform`'s primitive and is
    /// bounded by the directory's real size; what this bounds is everything the walk keeps
    /// and descends into.
    pub const Limits = struct {
        /// Source files one package may contain. `editor.md` §4's row, and the same number
        /// a workspace reports, because a workspace discovers with this walk.
        max_sources: u32 = 1024,
        /// Every entry the walk may look at, sources included. Not a row of §4's table:
        /// the sources bound alone would let a tree of anything else be walked without end.
        max_entries: u32 = 16 * 1024,
        /// How deep below the package root a source may sit, for the same reason. A tree
        /// deeper than this is not an organisation, it is a mistake.
        max_depth: u32 = 32,

        /// A workspace's bounds (`editor.md` §4).
        pub const default: Limits = .{};
        /// `fpack`'s: nothing past the directory's own size, as before M15.
        pub const unbounded: Limits = .{
            .max_sources = std.math.maxInt(u32),
            .max_entries = std.math.maxInt(u32),
            .max_depth = std.math.maxInt(u32),
        };
    };

    pub fn deinit(self: *Walk, gpa: Allocator) void {
        self.sources.deinit(gpa);
        self.assets.deinit(gpa);
        self.grids.deinit(gpa);
        self.luts.deinit(gpa);
        self.fonts.deinit(gpa);
        self.models.deinit(gpa);
        self.auxiliary.deinit(gpa);
        self.* = undefined;
    }

    /// Walks `root` recursively. Paths are allocated in `arena` and use `/` on every
    /// platform, because they are content-relative names rather than OS paths.
    ///
    /// **Dot-prefixed names are skipped**, files and directories alike. `.git`, `.DS_Store`
    /// and an editor's swap files are not content, and a package that had to list its
    /// exclusions would be a package with a manifest.
    pub fn run(
        gpa: Allocator,
        arena: Allocator,
        os: *Os,
        root: []const u8,
        limits: Limits,
        diags: *Diagnostics,
    ) Error!Walk {
        var self: Walk = .{};
        errdefer self.deinit(gpa);
        var seen: u32 = 0;
        try self.descend(gpa, arena, os, root, "", limits, &seen, diags);
        return self;
    }

    fn descend(
        self: *Walk,
        gpa: Allocator,
        arena: Allocator,
        os: *Os,
        root: []const u8,
        prefix: []const u8,
        limits: Limits,
        seen: *u32,
        diags: *Diagnostics,
    ) Error!void {
        const depth = if (prefix.len == 0) 0 else std.mem.count(u8, prefix, "/") + 1;
        if (depth > limits.max_depth) {
            try diags.addFmt(gpa, .err, .whole(prefix), 1, "", "is deeper than {d} directories below the package root", .{limits.max_depth});
            return error.OverBudget;
        }

        var listing = os.listDirConfined(gpa, root, prefix) catch |err| switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            // Reported here rather than left for the caller, because here is the only place
            // that knows *which* directory and *why*. One message per problem.
            else => {
                try diags.addFmt(gpa, .err, .whole(if (prefix.len == 0) "." else prefix), 1, "", "cannot be read as a package directory: {s}", .{@errorName(err)});
                return error.IoFailed;
            },
        };
        defer listing.deinit();

        // The filesystem's order is not a specification (I9).
        const entries = try gpa.dupe(platform.os.DirEntry, listing.entries);
        defer gpa.free(entries);
        std.mem.sort(platform.os.DirEntry, entries, {}, lessByName);

        for (entries) |entry| {
            if (entry.name.len == 0 or entry.name[0] == '.') continue;
            if (seen.* >= limits.max_entries) {
                // Named by its package-relative path, as the depth refusal above is: the
                // caller's spelling of the root says nothing about the package.
                try diags.addFmt(gpa, .err, .whole(if (prefix.len == 0) "." else prefix), 1, "", "holds more than {d} entries, which is more than a package may contain", .{limits.max_entries});
                return error.OverBudget;
            }
            seen.* += 1;
            const rel = if (prefix.len == 0)
                try arena.dupe(u8, entry.name)
            else
                try std.fmt.allocPrint(arena, "{s}/{s}", .{ prefix, entry.name });

            switch (entry.kind) {
                .directory => try self.descend(gpa, arena, os, root, rel, limits, seen, diags),
                .file => {
                    const ext = extensionOf(entry.name);
                    if (std.mem.eql(u8, ext, source_extension)) {
                        if (self.sources.items.len >= limits.max_sources) {
                            try diags.addFmt(gpa, .err, .whole(rel), 1, "", "is one source file more than the {d} a package may contain", .{limits.max_sources});
                            return error.OverBudget;
                        }
                        try self.sources.append(gpa, rel);
                    } else if (std.mem.eql(u8, ext, asset.tilegrid.text_extension)) {
                        try self.grids.append(gpa, rel);
                    } else if (std.mem.eql(u8, ext, asset.color_lut.text_extension)) {
                        try self.luts.append(gpa, rel);
                    } else if (std.mem.eql(u8, ext, asset.font.text_extension)) {
                        try self.fonts.append(gpa, rel);
                    } else if (std.mem.eql(u8, ext, "gltf") or std.mem.eql(u8, ext, "glb")) {
                        try self.models.append(gpa, rel);
                    } else if (asset.schemas.kindForExtension(ext) != null) {
                        try self.assets.append(gpa, rel);
                    } else {
                        try self.auxiliary.append(gpa, rel);
                    }
                },
                .other => {},
            }
        }
    }

    fn lessByName(_: void, a: platform.os.DirEntry, b: platform.os.DirEntry) bool {
        return std.mem.lessThan(u8, a.name, b.name);
    }
};

/// The extension of a file name, without the dot, or empty if it has none.
///
/// A leading dot does not begin an extension — but dot-prefixed names never reach here,
/// which is the same rule stated twice and is worth keeping true in both places.
pub fn extensionOf(name: []const u8) []const u8 {
    const dot = std.mem.lastIndexOfScalar(u8, name, '.') orelse return "";
    if (dot == 0) return "";
    return name[dot + 1 ..];
}

// ---------------------------------------------------------------------------
// Reading, and answering `@import`
// ---------------------------------------------------------------------------

/// Reads files under one root, and is the `@import` resolver for the parse.
///
/// Holds every file it read for the life of the compile, because the parse tree borrows
/// source bytes and a diagnostic borrows the line it points at.
const Loader = struct {
    gpa: Allocator,
    arena: Allocator,
    os: *Os,
    root: []const u8,
    options: Options,
    /// Canonical relative path to the bytes read for it, so a diamond `@import` reads the
    /// file once and the parser's cycle detection sees one name for it.
    files: std.StringHashMapUnmanaged([]const u8) = .empty,

    fn deinit(self: *Loader) void {
        self.files.deinit(self.gpa);
    }

    fn read(self: *Loader, rel: []const u8) ![]const u8 {
        if (self.files.get(rel)) |bytes| return bytes;
        const result = try self.os.readFileConfined(self.arena, self.root, rel, self.options.max_source_bytes);
        try self.files.put(self.gpa, rel, result.bytes);
        return result.bytes;
    }

    fn resolver(self: *Loader) data.parser.Resolver {
        return .{ .ctx = self, .resolveFn = resolve };
    }

    /// `@import "shared/items.fdt"` — relative to the importing file's directory, never
    /// escaping the package root.
    ///
    /// A path is untrusted input like everything else a package contains: `..` that climbs
    /// out is a distinct answer from "not found", because it is a different mistake with a
    /// different fix, and because a content compiler that could be talked into reading
    /// `../../../.ssh/id_rsa` would be a content compiler with a security bug.
    fn resolve(ctx: *anyopaque, importer: []const u8, requested: []const u8) data.parser.Resolution {
        const self: *Loader = @ptrCast(@alignCast(ctx));
        const dir = std.fs.path.dirnamePosix(importer) orelse "";
        const joined = if (dir.len == 0)
            self.arena.dupe(u8, requested) catch return .not_found
        else
            std.fmt.allocPrint(self.arena, "{s}/{s}", .{ dir, requested }) catch return .not_found;

        const canonical = (normalizePackagePath(self.arena, joined) catch return .not_found) orelse return .outside_package;
        const bytes = self.read(canonical) catch return .not_found;
        return .{ .found = .{ .name = canonical, .bytes = bytes } };
    }
};

/// Resolves `.` and `..` inside a package-relative path, or null if it climbs out.
///
/// Textual, and deliberately so: it never asks the filesystem, so it cannot be defeated by
/// a symlink that exists between the check and the read, and it gives the same answer on
/// every machine.
/// Resolves `.` and `..` in a package-relative path without consulting the filesystem.
/// Null means the path climbed above the package root (or named no file). Workspaces use
/// the same function as the compiler so an import cannot mean two paths in the two hosts.
pub fn normalizePackagePath(arena: Allocator, path: []const u8) Allocator.Error!?[]const u8 {
    var parts: std.ArrayList([]const u8) = .empty;
    defer parts.deinit(arena);

    var it = std.mem.splitScalar(u8, path, '/');
    while (it.next()) |part| {
        if (part.len == 0 or std.mem.eql(u8, part, ".")) continue;
        if (std.mem.eql(u8, part, "..")) {
            if (parts.items.len == 0) return null;
            _ = parts.pop();
            continue;
        }
        try parts.append(arena, part);
    }
    if (parts.items.len == 0) return null;

    var out: std.ArrayList(u8) = .empty;
    for (parts.items, 0..) |part, i| {
        if (i > 0) try out.append(arena, '/');
        try out.appendSlice(arena, part);
    }
    return out.items;
}

fn filterRecords(arena: Allocator, records: []const data.parser.RecordDecl, imports: bool) Allocator.Error![]const data.parser.RecordDecl {
    var out: std.ArrayList(data.parser.RecordDecl) = .empty;
    for (records) |record| {
        const build_only = record.schema.eql(asset.schemas.model_import.id) or record.schema.eql(asset.schemas.collision_import.id);
        if (build_only == imports) try out.append(arena, record);
    }
    return out.items;
}

/// An ID an import names that must be a record by the time the package is whole
/// (`collision-extras.md` §10): a surface, or the proxy a model names as its collision.
const ImportReference = struct {
    record: data.Record,
    noun: []const u8,
    kind: enum { surface, collision_mesh },
    id: core.ContentId,
    spelling: []const u8,
};

/// Whether every reference names a record in this package or a dependency, and every
/// `collision_mesh` a `foundry:collision_mesh`. A proxy has compiled into one by now.
fn checkImportReferences(
    gpa: Allocator,
    references: []const ImportReference,
    pkg: *const data.Package,
    dependencies: ?*const dependency.Set,
    diags: *Diagnostics,
) Allocator.Error!bool {
    var ok = true;
    for (references) |reference| {
        const wanted: ?data.SchemaId = switch (reference.kind) {
            .surface => null,
            .collision_mesh => asset.schemas.collision_mesh.id,
        };
        if (recordInView(pkg, dependencies, reference.id, wanted)) continue;
        ok = false;
        const origin = reference.record.origin;
        switch (reference.kind) {
            .surface => try diags.addFmt(gpa, .err, origin.location(), origin.length, origin.line_text, "{s} '{s}' maps a material to surface '{s}', which names no record in this package or its dependencies", .{ reference.noun, reference.record.text, reference.spelling }),
            // Nothing names a hull from a model (`collision-scale.md` §7): a game adds a hull
            // body by the hull's own ID.
            .collision_mesh => if (recordInView(pkg, dependencies, reference.id, asset.schemas.collision_hull.id))
                try diags.addFmt(gpa, .err, origin.location(), origin.length, origin.line_text, "{s} '{s}' names collision_mesh '{s}', which is a foundry:collision_hull; a model's collision is a mesh, and a game adds a hull's body by the hull's ID", .{ reference.noun, reference.record.text, reference.spelling })
            else
                try diags.addFmt(gpa, .err, origin.location(), origin.length, origin.line_text, "{s} '{s}' names collision_mesh '{s}', which is no foundry:collision_mesh or foundry:collision_import in this package or its dependencies", .{ reference.noun, reference.record.text, reference.spelling }),
        }
    }
    return ok;
}

fn recordInView(pkg: *const data.Package, dependencies: ?*const dependency.Set, id: core.ContentId, schema: ?data.SchemaId) bool {
    if (pkg.lookup(id)) |record| return if (schema) |wanted| record.schema_id.eql(wanted) else true;
    const set = dependencies orelse return false;
    for (set.items()) |*package| {
        var i: u32 = 0;
        while (package.reader.record(i)) |view| : (i += 1) {
            if (!view.id.eql(id)) continue;
            return if (schema) |wanted| view.schema_id.eql(wanted) else true;
        }
    }
    return false;
}

const GltfReader = struct {
    arena: Allocator,
    os: *Os,
    root: []const u8,

    fn interface(self: *GltfReader) gltf.Reader {
        return .{ .ctx = self, .readFn = read };
    }

    fn read(ctx: *anyopaque, parent: []const u8, uri: []const u8, max_bytes: usize) gltf.ReadError!gltf.Resolved {
        const self: *GltfReader = @ptrCast(@alignCast(ctx));
        const parent_dir = std.fs.path.dirnamePosix(parent) orelse "";
        const joined = if (parent_dir.len == 0)
            try self.arena.dupe(u8, uri)
        else
            try std.fmt.allocPrint(self.arena, "{s}/{s}", .{ parent_dir, uri });
        const canonical = (try normalizePackagePath(self.arena, joined)) orelse return error.OutsidePackage;
        const opened = self.os.readFileConfined(self.arena, self.root, canonical, max_bytes) catch |err| switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            error.FileTooLarge => return error.OverLimit,
            error.InvalidPath => return error.OutsidePackage,
            else => return error.NotFound,
        };
        return .{ .path = canonical, .bytes = opened.bytes };
    }
};

/// Compiles every explicit import record and every otherwise-unclaimed `.gltf`/`.glb`.
fn compileModels(
    gpa: Allocator,
    arena: Allocator,
    os: *Os,
    dir: []const u8,
    options: Options,
    walk: *const Walk,
    _: *Loader,
    imports: *const data.Package,
    docs: []const Document,
    pkg: *const data.Package,
    _: *Registry,
    references: *std.ArrayList(ImportReference),
    diags: *Diagnostics,
) (error{ ContentInvalid, IoFailed } || Allocator.Error)!?[]const u8 {
    if (walk.models.items.len == 0 and imports.records().len == 0) return null;
    const out_root = options.assets_out orelse {
        try diags.addFmt(gpa, .err, .whole(dir), 1, "", "this package imports glTF but no generated-asset output directory was given; pass --assets-out", .{});
        return error.ContentInvalid;
    };

    var reader: GltfReader = .{ .arena = arena, .os = os, .root = dir };
    var source: std.ArrayList(u8) = .empty;
    var claimed: std.StringHashMapUnmanaged(void) = .empty;
    defer claimed.deinit(gpa);
    var written: std.StringHashMapUnmanaged([]const u8) = .empty;
    defer written.deinit(gpa);
    var failed = false;

    for (imports.records()) |record| {
        const proxy = record.schema_id.eql(asset.schemas.collision_import.id);
        const noun: []const u8 = if (proxy) "collision import" else "model import";
        const settings = importSettings(arena, record, docs, references, diags, gpa) catch |err| switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            error.ContentInvalid => {
                failed = true;
                continue;
            },
        };
        const normalized_maybe = normalizePackagePath(arena, settings.source) catch return error.OutOfMemory;
        const normalized = normalized_maybe orelse {
            failed = true;
            try diags.addFmt(gpa, .err, record.origin.location(), record.origin.length, record.origin.line_text, "{s} '{s}' has a source outside the package", .{ noun, record.text });
            continue;
        };
        if (!containsPath(walk.models.items, normalized)) {
            failed = true;
            try diags.addFmt(gpa, .err, record.origin.location(), record.origin.length, record.origin.line_text, "{s} '{s}' names '{s}', which is not a .gltf or .glb file in this package", .{ noun, record.text, normalized });
            continue;
        }
        try claimed.put(gpa, normalized, {});
        var resolved_settings = settings;
        resolved_settings.source = normalized;
        importOne(gpa, arena, os, out_root, options, &reader, resolved_settings, &source, &written, diags) catch |err| switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            error.IoFailed => return error.IoFailed,
            error.ContentInvalid => failed = true,
        };
    }

    for (walk.models.items) |path| {
        if (claimed.contains(path)) continue;
        const id = deriveId(arena, pkg.namespace(), path) catch |err| switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            else => {
                failed = true;
                try diags.addFmt(gpa, .err, .whole(path), 1, "", "cannot derive a model id from this path: {s}", .{describeDeriveError(err)});
                continue;
            },
        };
        // An authored record at the default model ID wins over file derivation.
        if (pkg.find(core.ContentId.fromString(id)) != null) continue;
        importOne(gpa, arena, os, out_root, options, &reader, .{
            .model_id = id,
            .source = path,
        }, &source, &written, diags) catch |err| switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            error.IoFailed => return error.IoFailed,
            error.ContentInvalid => failed = true,
        };
    }
    if (failed) return error.ContentInvalid;
    return if (source.items.len == 0) null else source.items;
}

fn importOne(
    gpa: Allocator,
    arena: Allocator,
    os: *Os,
    out_root: []const u8,
    options: Options,
    reader: *GltfReader,
    settings: gltf.translate.Settings,
    source: *std.ArrayList(u8),
    written: *std.StringHashMapUnmanaged([]const u8),
    diags: *Diagnostics,
) (error{ ContentInvalid, IoFailed } || Allocator.Error)!void {
    const opened = reader.interface().read(settings.source, std.fs.path.basename(settings.source), options.gltf_limits.container.max_file_bytes) catch |err| {
        try diags.addFmt(gpa, .err, .whole(settings.source), 1, "", "could not be read as an import: {s}", .{@errorName(err)});
        return error.ContentInvalid;
    };
    const result = gltf.import(gpa, arena, settings.source, opened.bytes, settings, reader.interface(), options.gltf_limits, diags) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        error.ContentInvalid => return error.ContentInvalid,
    };
    try source.appendSlice(arena, result.source);
    for (result.assets) |generated| {
        if (written.get(generated.path)) |previous| {
            if (!std.mem.eql(u8, previous, generated.bytes)) {
                try diags.addFmt(gpa, .err, .whole(generated.path), 1, "", "two imports generate different bytes at this output path", .{});
                return error.ContentInvalid;
            }
            continue;
        }
        try written.put(gpa, generated.path, generated.bytes);
        const absolute = platform.os.joinPath(arena, &.{ out_root, generated.path }) catch return error.IoFailed;
        if (std.fs.path.dirname(absolute)) |parent| os.createDirPath(parent) catch return error.IoFailed;
        os.writeFile(absolute, generated.bytes) catch |err| {
            try diags.addFmt(gpa, .err, .whole(generated.path), 1, "", "could not be written: {s}", .{@errorName(err)});
            return error.IoFailed;
        };
    }
}

/// A `foundry:model_import` or a `foundry:collision_import` as the translator takes it. The IDs
/// it names that must be records are appended to `references`, checked once the package is
/// whole.
fn importSettings(
    arena: Allocator,
    record: data.Record,
    docs: []const Document,
    references: *std.ArrayList(ImportReference),
    diags: *Diagnostics,
    gpa: Allocator,
) error{ ContentInvalid, OutOfMemory }!gltf.translate.Settings {
    const proxy = record.schema_id.eql(asset.schemas.collision_import.id);
    const schema = if (proxy) asset.schemas.collision_import else asset.schemas.model_import;
    const noun: []const u8 = if (proxy) "collision import" else "model import";
    const source_index = schema.fieldIndex(asset.schemas.source_field).?;
    const front_index = schema.fieldIndex("front").?;
    const source = record.value(schema, source_index).?.string;
    const front_text = record.value(schema, front_index).?.string;
    const front: gltf.translate.Front = if (std.mem.eql(u8, front_text, "-z"))
        .minus_z
    else if (std.mem.eql(u8, front_text, "+z"))
        .plus_z
    else {
        try diags.addFmt(gpa, .err, record.origin.location(), record.origin.length, record.origin.line_text, "{s} '{s}' has front '{s}'; expected '-z' or '+z'", .{ noun, record.text, front_text });
        return error.ContentInvalid;
    };

    var surfaces: []gltf.translate.SurfaceMapping = &.{};
    if (record.value(schema, schema.fieldIndex("surfaces").?)) |value| {
        surfaces = try arena.alloc(gltf.translate.SurfaceMapping, value.list.len);
        for (value.list, surfaces) |entry, *mapping| {
            const id = namedValue(entry.nested, "surface").?.id;
            const spelling = findSpelling(docs, id.hash) orelse {
                try diags.addFmt(gpa, .err, record.origin.location(), record.origin.length, record.origin.line_text, "{s} '{s}' contains a surface ID whose spelling was lost", .{ noun, record.text });
                return error.ContentInvalid;
            };
            mapping.* = .{
                .material = namedValue(entry.nested, "material").?.string,
                .surface = id,
                .one_sided = namedValue(entry.nested, "one_sided").?.bool,
            };
            try references.append(arena, .{ .record = record, .noun = noun, .kind = .surface, .id = id, .spelling = spelling });
        }
    }
    if (proxy) {
        // `shape` arrived in version 2 (`collision-scale.md` §7); a version 1 record is a mesh.
        const shape = if (record.value(schema, schema.fieldIndex(asset.schemas.collision_import_shape_field).?)) |value| value.string else asset.schemas.collision_import_shape_mesh;
        const hull = std.mem.eql(u8, shape, asset.schemas.collision_import_shape_hull);
        if (hull and surfaces.len != 0) {
            // A hull is one convex shape with one surface, its body's, and both sides solid,
            // so a mapping or a one-sided face would mean nothing (`collision-scale.md` §9).
            try diags.addFmt(gpa, .err, record.origin.location(), record.origin.length, record.origin.line_text, "{s} '{s}' has shape 'hull' and maps surfaces; a hull has no surfaces or one-sided faces of its own, so give its body the surface", .{ noun, record.text });
            return error.ContentInvalid;
        }
        if (!hull and !std.mem.eql(u8, shape, asset.schemas.collision_import_shape_mesh)) {
            try diags.addFmt(gpa, .err, record.origin.location(), record.origin.length, record.origin.line_text, "{s} '{s}' has shape '{s}'; expected 'mesh' or 'hull'", .{ noun, record.text, shape });
            return error.ContentInvalid;
        }
        var excluded: []const []const u8 = &.{};
        if (record.value(schema, schema.fieldIndex("exclude").?)) |value| {
            const names = try arena.alloc([]const u8, value.list.len);
            for (value.list, names) |entry, *name| name.* = entry.string;
            excluded = names;
        }
        return .{ .model_id = record.text, .source = source, .front = front, .collision = true, .collision_exclude = excluded, .surfaces = surfaces, .proxy = true, .hull = hull };
    }

    const mappings_index = schema.fieldIndex("materials").?;
    var mappings: []gltf.translate.MaterialMapping = &.{};
    if (record.value(schema, mappings_index)) |value| {
        mappings = try arena.alloc(gltf.translate.MaterialMapping, value.list.len);
        for (value.list, mappings) |entry, *mapping| {
            const name = namedValue(entry.nested, "name").?.string;
            const id = namedValue(entry.nested, "material").?.id;
            const spelling = findSpelling(docs, id.hash) orelse {
                try diags.addFmt(gpa, .err, record.origin.location(), record.origin.length, record.origin.line_text, "model import '{s}' contains a material ID whose spelling was lost", .{record.text});
                return error.ContentInvalid;
            };
            mapping.* = .{ .name = name, .material = spelling };
        }
    }
    const collision = record.value(schema, schema.fieldIndex("collision").?).?.bool;
    var excluded: []const []const u8 = &.{};
    if (record.value(schema, schema.fieldIndex("collision_exclude").?)) |value| {
        const names = try arena.alloc([]const u8, value.list.len);
        for (value.list, names) |entry, *name| name.* = entry.string;
        excluded = names;
    }
    // Surfaces say what derived collision is made of, so they need collision to derive; a
    // proxy's surfaces are its own record's.
    if (surfaces.len != 0 and !collision) {
        try diags.addFmt(gpa, .err, record.origin.location(), record.origin.length, record.origin.line_text, "model import '{s}' maps surfaces but derives no collision; set collision true, or give the surfaces to the proxy's foundry:collision_import", .{record.text});
        return error.ContentInvalid;
    }
    var collision_mesh: ?[]const u8 = null;
    if (record.value(schema, schema.fieldIndex("collision_mesh").?)) |value| {
        // A model has one collision: derived from what it draws, or a proxy, never both.
        if (collision) {
            try diags.addFmt(gpa, .err, record.origin.location(), record.origin.length, record.origin.line_text, "model import '{s}' sets collision true and names collision_mesh; a model has one collision, so derive it or name a proxy", .{record.text});
            return error.ContentInvalid;
        }
        const spelling = findSpelling(docs, value.id.hash) orelse {
            try diags.addFmt(gpa, .err, record.origin.location(), record.origin.length, record.origin.line_text, "model import '{s}' contains a collision_mesh ID whose spelling was lost", .{record.text});
            return error.ContentInvalid;
        };
        collision_mesh = spelling;
        try references.append(arena, .{ .record = record, .noun = noun, .kind = .collision_mesh, .id = value.id, .spelling = spelling });
    }
    // Version 4 (`environment.md` §6.3): what glTF cannot say about a light, by its name.
    var lights: []gltf.translate.LightOverride = &.{};
    if (record.value(schema, schema.fieldIndex("lights").?)) |value| {
        lights = try arena.alloc(gltf.translate.LightOverride, value.list.len);
        for (value.list, lights) |entry, *override| override.* = .{
            .name = namedValue(entry.nested, "name").?.string,
            .casts_shadow = namedValue(entry.nested, "casts_shadow").?.bool,
            .source_radius = @floatCast(namedValue(entry.nested, "source_radius").?.float),
        };
    }
    return .{ .model_id = record.text, .source = source, .front = front, .materials = mappings, .collision = collision, .collision_exclude = excluded, .surfaces = surfaces, .collision_mesh = collision_mesh, .lights = lights };
}

fn namedValue(values: []const data.NamedValue, name: []const u8) ?data.Value {
    for (values) |value| if (std.mem.eql(u8, value.name, name)) return value.value;
    return null;
}

fn findSpelling(docs: []const Document, hash: u64) ?[]const u8 {
    for (docs) |*doc| if (doc.stringOf(hash)) |text| return text;
    return null;
}

fn containsPath(paths: []const []const u8, wanted: []const u8) bool {
    for (paths) |path| if (std.mem.eql(u8, path, wanted)) return true;
    return false;
}

// ---------------------------------------------------------------------------
// Derivation
// ---------------------------------------------------------------------------

/// The `.fdt` text for every asset file that does not already have a record, or null if
/// there is none.
///
/// Text, rather than records built directly, because `assets.md` §3 says a derived ID is
/// materialised "exactly as if it had been written by hand" — and the cheapest way to be
/// sure of that is for it to go through the same parser and the same checker. A derived
/// record that collides with an authored one then reports itself with the note the checker
/// already writes, instead of with a second implementation of the same complaint.
/// Compiles every authoring-format asset into the output tree, and adds what it wrote to
/// the walk so that derivation mints a record for it.
///
/// **The emitted path is the authored path with the runtime extension.** Both derive the
/// same content id, which is what makes this invisible to everything downstream: an author
/// writes `grids/town/walls.grid`, the engine loads `grids/town/walls.fgrid`, and the id is
/// `<ns>:grids.town.walls` either way (ADR-0021). A package that ships both is caught by
/// derivation's existing collision check, which names both files.
fn compileGrids(
    gpa: Allocator,
    arena: Allocator,
    os: *Os,
    dir: []const u8,
    options: Options,
    walk: *Walk,
    loader: *Loader,
    diags: *Diagnostics,
) (error{ ContentInvalid, IoFailed } || Allocator.Error)!void {
    if (walk.grids.items.len == 0) return;

    const out_root = options.assets_out orelse {
        // A usage error rather than a content one: the package is fine and the caller did
        // not say where compiled assets go.
        try diags.addFmt(gpa, .err, .whole(dir), 1, "", "this package contains {d} '.{s}' file(s) that compile to assets, but no output directory was given; pass --assets-out", .{ walk.grids.items.len, asset.tilegrid.text_extension });
        return error.ContentInvalid;
    };

    var failed = false;
    for (walk.grids.items) |rel| {
        const text = loader.read(rel) catch |err| {
            failed = true;
            try diags.addFmt(gpa, .err, .whole(rel), 1, "", "could not be read: {s}", .{@errorName(err)});
            continue;
        };

        var failure: asset.tilegrid.ParseFailure = undefined;
        var grid = asset.tilegrid.parseText(gpa, text, &failure) catch |err| switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            else => {
                failed = true;
                const line = if (failure.line == 0) 1 else failure.line;
                try diags.addFmt(gpa, .err, .{ .file = rel, .line = line, .column = 1 }, 0, "", "{s}{s}{s}", .{ asset.tilegrid.describeParseError(failure.err), if (failure.token.len != 0) ": " else "", failure.token });
                continue;
            },
        };
        defer grid.deinit(gpa);

        const bytes = asset.tilegrid.write(gpa, grid.width, grid.height, grid.tiles) catch |err| switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            // Unreachable in practice — the parser only produces rectangles — but a compiler
            // that trusted that would be one assertion away from a crash on a mod's file.
            error.InvalidGrid => {
                failed = true;
                try diags.addFmt(gpa, .err, .whole(rel), 1, "", "is not a grid this compiler can write", .{});
                continue;
            },
        };
        defer gpa.free(bytes);

        const emitted = try std.fmt.allocPrint(arena, "{s}.{s}", .{
            rel[0 .. rel.len - asset.tilegrid.text_extension.len - 1],
            asset.schemas.tilegrid_extension,
        });
        const absolute = platform.os.joinPath(arena, &.{ out_root, emitted }) catch return error.IoFailed;
        if (std.fs.path.dirname(absolute)) |parent| {
            os.createDirPath(parent) catch return error.IoFailed;
        }
        os.writeFile(absolute, bytes) catch |err| {
            try diags.addFmt(gpa, .err, .whole(emitted), 1, "", "could not be written: {s}", .{@errorName(err)});
            return error.IoFailed;
        };

        try walk.assets.append(gpa, emitted);
    }

    // Sorted, because derivation walks this list and I9 wants the answer to depend on the
    // package rather than on which pass appended last.
    std.mem.sort([]const u8, walk.assets.items, {}, lessByPath);
    if (failed) return error.ContentInvalid;
}

/// `.cube` files become `.flut` assets, as `.grid` files become `.fgrid` (`tone.md` §7.2):
/// `luts/dusk.cube` writes `luts/dusk.flut`, and the ID is `<ns>:luts.dusk` either way.
fn compileLuts(
    gpa: Allocator,
    arena: Allocator,
    os: *Os,
    dir: []const u8,
    options: Options,
    walk: *Walk,
    loader: *Loader,
    diags: *Diagnostics,
) (error{ ContentInvalid, IoFailed } || Allocator.Error)!void {
    if (walk.luts.items.len == 0) return;
    const out_root = options.assets_out orelse {
        try diags.addFmt(gpa, .err, .whole(dir), 1, "", "this package contains {d} '.{s}' file(s) that compile to assets, but no output directory was given; pass --assets-out", .{ walk.luts.items.len, asset.color_lut.text_extension });
        return error.ContentInvalid;
    };

    var failed = false;
    for (walk.luts.items) |rel| {
        const text = loader.read(rel) catch |err| {
            failed = true;
            try diags.addFmt(gpa, .err, .whole(rel), 1, "", "could not be read: {s}", .{@errorName(err)});
            continue;
        };
        var failure: asset.color_lut.ParseFailure = undefined;
        var parsed = asset.color_lut.parseText(gpa, text, &failure) catch |err| switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            else => {
                failed = true;
                const line = if (failure.line == 0) 1 else failure.line;
                try diags.addFmt(gpa, .err, .{ .file = rel, .line = line, .column = 1 }, 0, "", "{s}{s}{s}", .{ asset.color_lut.describeParseError(failure.err), if (failure.token.len != 0) ": " else "", failure.token });
                continue;
            },
        };
        defer parsed.deinit(gpa);
        // The parser refuses what the writer would, so this cannot fail on a parsed table; a
        // compiler that trusted that would still be one assertion from a crash on a mod's file.
        const bytes = asset.color_lut.write(gpa, parsed.size, parsed.rgb) catch |err| switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            error.InvalidLut => {
                failed = true;
                try diags.addFmt(gpa, .err, .whole(rel), 1, "", "is not a table this compiler can write", .{});
                continue;
            },
        };
        defer gpa.free(bytes);

        const emitted = try std.fmt.allocPrint(arena, "{s}.{s}", .{
            rel[0 .. rel.len - asset.color_lut.text_extension.len - 1],
            asset.color_lut.extension,
        });
        const absolute = platform.os.joinPath(arena, &.{ out_root, emitted }) catch return error.IoFailed;
        if (std.fs.path.dirname(absolute)) |parent| os.createDirPath(parent) catch return error.IoFailed;
        os.writeFile(absolute, bytes) catch |err| {
            try diags.addFmt(gpa, .err, .whole(emitted), 1, "", "could not be written: {s}", .{@errorName(err)});
            return error.IoFailed;
        };
        try walk.assets.append(gpa, emitted);
    }
    std.mem.sort([]const u8, walk.assets.items, {}, lessByPath);
    if (failed) return error.ContentInvalid;
}

/// `.ttf` files become `.ffnt` assets, as `.cube` files become `.flut` (`text.md` §3,
/// ADR-0094): `fonts/body.ttf` writes `fonts/body.ffnt`, and the ID is `<ns>:fonts.body`
/// either way. The font is untrusted, so a refusal names its table and glyph.
fn compileFonts(
    gpa: Allocator,
    arena: Allocator,
    os: *Os,
    dir: []const u8,
    options: Options,
    walk: *Walk,
    loader: *Loader,
    diags: *Diagnostics,
) (error{ ContentInvalid, IoFailed } || Allocator.Error)!void {
    if (walk.fonts.items.len == 0) return;
    const out_root = options.assets_out orelse {
        try diags.addFmt(gpa, .err, .whole(dir), 1, "", "this package contains {d} '.{s}' file(s) that compile to assets, but no output directory was given; pass --assets-out", .{ walk.fonts.items.len, asset.font.text_extension });
        return error.ContentInvalid;
    };

    var failed = false;
    for (walk.fonts.items) |rel| {
        const bytes_in = loader.read(rel) catch |err| {
            failed = true;
            try diags.addFmt(gpa, .err, .whole(rel), 1, "", "could not be read: {s}", .{@errorName(err)});
            continue;
        };
        var failure: asset.sfnt.ParseFailure = undefined;
        var compiled = asset.sfnt.compile(gpa, bytes_in, &failure) catch |err| switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            else => {
                failed = true;
                var where: [48]u8 = undefined;
                const table = if (failure.table.len != 0) std.fmt.bufPrint(&where, " (in its {s} table{s}", .{ failure.table, if (failure.glyph == null) ")" else "" }) catch "" else "";
                var which: [24]u8 = undefined;
                const glyph = if (failure.glyph) |g| std.fmt.bufPrint(&which, "{s}glyph {d})", .{ if (table.len != 0) ", " else " (", g }) catch "" else "";
                try diags.addFmt(gpa, .err, .whole(rel), 1, "", "{s}{s}{s}", .{ asset.sfnt.describeParseError(failure.err), table, glyph });
                continue;
            },
        };
        defer compiled.deinit(gpa);
        // The reader produces only what the writer accepts; a compiler that trusted that would
        // still be one assertion from a crash on a mod's file.
        const bytes = asset.font.write(gpa, compiled.description()) catch |err| switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            error.InvalidFont => {
                failed = true;
                try diags.addFmt(gpa, .err, .whole(rel), 1, "", "is not a font this compiler can write", .{});
                continue;
            },
        };
        defer gpa.free(bytes);

        const emitted = try std.fmt.allocPrint(arena, "{s}.{s}", .{
            rel[0 .. rel.len - asset.font.text_extension.len - 1],
            asset.font.extension,
        });
        const absolute = platform.os.joinPath(arena, &.{ out_root, emitted }) catch return error.IoFailed;
        if (std.fs.path.dirname(absolute)) |parent| os.createDirPath(parent) catch return error.IoFailed;
        os.writeFile(absolute, bytes) catch |err| {
            try diags.addFmt(gpa, .err, .whole(emitted), 1, "", "could not be written: {s}", .{@errorName(err)});
            return error.IoFailed;
        };
        try walk.assets.append(gpa, emitted);
    }
    std.mem.sort([]const u8, walk.assets.items, {}, lessByPath);
    if (failed) return error.ContentInvalid;
}

fn lessByPath(_: void, a: []const u8, b: []const u8) bool {
    return std.mem.lessThan(u8, a, b);
}

fn derive(
    gpa: Allocator,
    arena: Allocator,
    walk: *const Walk,
    pkg: *const data.Package,
    registry: *Registry,
    diags: *Diagnostics,
) (error{ContentInvalid} || Allocator.Error)!?[]const u8 {
    // Which files authored records already speak for. Explicit always beats implicit, and
    // never silently duplicates it (`assets.md` §3). Any record with a string `source` does,
    // which is what the registry takes an asset kind to be: a package's own kind with its own
    // loader is not a special case, and its file must not also become an engine kind's record.
    var spoken_for: std.StringHashMapUnmanaged(void) = .empty;
    defer spoken_for.deinit(gpa);
    for (pkg.records()) |record| {
        const schema = registry.get(record.schema) orelse continue;
        const index = schema.fieldIndex(asset.schemas.source_field) orelse continue;
        const value = record.value(schema.*, index) orelse continue;
        if (value != .string) continue;
        try spoken_for.put(gpa, value.string, {});
    }

    const namespace = pkg.namespace();
    var text: std.ArrayList(u8) = .empty;
    errdefer text.deinit(arena);

    // Which path minted which id, so a collision names both files rather than the second.
    var minted: std.StringHashMapUnmanaged([]const u8) = .empty;
    defer minted.deinit(gpa);

    var failed = false;
    for (walk.assets.items) |rel| {
        if (spoken_for.contains(rel)) continue;
        const kind = asset.schemas.kindForExtension(extensionOf(rel)).?;

        const id = deriveId(arena, namespace, rel) catch |err| switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            else => {
                failed = true;
                try diags.addFmt(gpa, .err, .whole(rel), 1, "", "cannot derive a content id from this path: {s}. Rename the file so every part of its path is a valid id segment ([a-z][a-z0-9_]*), or write a '{s}' record for it and give the id explicitly", .{ describeDeriveError(err), kind.name });
                continue;
            },
        };

        if (try minted.fetchPut(gpa, id, rel)) |first| {
            failed = true;
            try diags.addFmt(gpa, .err, .whole(rel), 1, "", "derives the same content id '{s}' as '{s}'; two files cannot be one asset, so rename one or give both ids explicitly", .{ id, first.value });
            continue;
        }

        try text.print(arena, "{s} {s} {{ {s} \"{s}\"", .{
            kind.name,
            id,
            asset.schemas.source_field,
            rel,
        });
        for (kind.derived_strings) |extra| {
            try text.print(arena, " {s} \"{s}\"", .{ extra.field, extra.value });
        }
        try text.appendSlice(arena, " }\n");
    }

    if (failed) return error.ContentInvalid;
    if (text.items.len == 0) return null;
    return text.items;
}

pub const DeriveError = error{
    /// A path segment that is not `[a-z][a-z0-9_]*`.
    InvalidSegment,
    /// A file with no extension, or one whose name is nothing but an extension.
    NoStem,
} || Allocator.Error;

/// `textures/ui/panel.png` in package `foundry` becomes `foundry:textures.ui.panel`.
///
/// Drop the extension, replace each `/` with `.`, prefix the namespace. A pure function of
/// the path and only of the path: it does not consult the file's contents, its kind or its
/// loader, so a mod author can compute an asset's id by looking at it, which is most of the
/// value (`assets.md` §3).
///
/// **It transforms nothing.** `Panel-01.png` is an error, not `panel_01`. A transformation
/// would be a second specification that every external mod tool would have to reimplement
/// identically, and any divergence would produce ids that differ invisibly — the same
/// reasoning `core/id.zig` gives for spelling out FNV-1a rather than calling a library.
pub fn deriveId(arena: Allocator, namespace: []const u8, rel: []const u8) DeriveError![]const u8 {
    const dot = std.mem.lastIndexOfScalar(u8, rel, '.') orelse return error.NoStem;
    const stem = rel[0..dot];
    if (stem.len == 0) return error.NoStem;
    if (std.mem.lastIndexOfScalar(u8, stem, '/')) |slash| {
        if (slash + 1 == stem.len) return error.NoStem;
    }

    var it = std.mem.splitScalar(u8, stem, '/');
    while (it.next()) |segment| {
        if (!data.id.isValidSegment(segment)) return error.InvalidSegment;
    }

    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(arena);
    try out.appendSlice(arena, namespace);
    try out.append(arena, ':');
    for (stem) |c| try out.append(arena, if (c == '/') '.' else c);
    return out.items;
}

fn describeDeriveError(err: DeriveError) []const u8 {
    return switch (err) {
        error.InvalidSegment => "a part of it is not lowercase letters, digits and underscores starting with a letter",
        error.NoStem => "it has no name left once the extension is removed",
        error.OutOfMemory => "out of memory",
    };
}

// ---------------------------------------------------------------------------
// Tests
// ---------------------------------------------------------------------------

const testing = std.testing;

test "an id is derived from a path, and only from a path" {
    var arena: core.Arena = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();

    try testing.expectEqualStrings("foundry:textures.ui.panel", try deriveId(a, "foundry", "textures/ui/panel.png"));
    try testing.expectEqualStrings("foundry:shaders.water", try deriveId(a, "foundry", "shaders/water.msl"));
    try testing.expectEqualStrings("mymod:sprites", try deriveId(a, "mymod", "sprites.png"));
    try testing.expectEqualStrings("foundry:a.b.c.d", try deriveId(a, "foundry", "a/b/c/d.png"));

    // Nothing is transformed on the way through.
    try testing.expectError(error.InvalidSegment, deriveId(a, "foundry", "Panel-01.png"));
    try testing.expectError(error.InvalidSegment, deriveId(a, "foundry", "ui/Panel.png"));
    try testing.expectError(error.InvalidSegment, deriveId(a, "foundry", "1st/panel.png"));
    try testing.expectError(error.NoStem, deriveId(a, "foundry", "panel"));
    try testing.expectError(error.NoStem, deriveId(a, "foundry", ".png"));
    try testing.expectError(error.NoStem, deriveId(a, "foundry", "ui/.png"));
}

test "an extension is what follows the last dot, and a leading dot is not one" {
    try testing.expectEqualStrings("png", extensionOf("panel.png"));
    try testing.expectEqualStrings("png", extensionOf("panel.tar.png"));
    try testing.expectEqualStrings("", extensionOf("panel"));
    try testing.expectEqualStrings("", extensionOf(".gitignore"));
}

test "an import path is resolved textually, and cannot climb out of the package" {
    var arena: core.Arena = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();

    try testing.expectEqualStrings("items/torch.fdt", (try normalizePackagePath(a, "items/torch.fdt")).?);
    try testing.expectEqualStrings("items/torch.fdt", (try normalizePackagePath(a, "./items/./torch.fdt")).?);
    try testing.expectEqualStrings("torch.fdt", (try normalizePackagePath(a, "items/../torch.fdt")).?);
    try testing.expect((try normalizePackagePath(a, "../secrets.fdt")) == null);
    try testing.expect((try normalizePackagePath(a, "items/../../secrets.fdt")) == null);
    try testing.expect((try normalizePackagePath(a, "")) == null);
}

/// A package directory built in a temp dir, compiled, and read back.
///
/// The one thing in the pipeline that is not hermetic, and deliberately tested against a
/// real filesystem for exactly that reason: `data` is proven on byte buffers already, and
/// what is left to prove is what happens when the bytes come from a disk.
/// Every package carries its own manifest record now (ADR-0027), so a package with two
/// authored records has three. Spelled out rather than folded into each number, because a
/// count that silently included it would hide the one thing these tests are counting.
const manifest_records: u32 = 1;

/// The record with this name, or null. Tests that care *which* records a package holds
/// should not also be asserting where `mod.fdt` sorts among the sources.
fn recordNamed(r: *const data.fpk.Reader, name: []const u8) ?data.fpk.RecordView {
    var i: u32 = 0;
    while (i < r.record_count) : (i += 1) {
        const view = r.record(i) orelse return null;
        if (std.mem.eql(u8, view.name, name)) return view;
    }
    return null;
}

const Fixture = struct {
    tmp: std.testing.TmpDir,
    os: *Os,
    root: []const u8,
    root_buf: [std.Io.Dir.max_path_bytes]u8 = undefined,
    registry: data.Registry,
    diags: Diagnostics,
    bytes: std.ArrayList(u8) = .empty,
    /// Where compiled assets go. Dot-prefixed, so the walk skips it — which also means the
    /// tests prove that a generated tree sitting inside the package is not mistaken for
    /// content, and the real build keeps it outside anyway.
    gen: []const u8 = "",
    gen_buf: [std.Io.Dir.max_path_bytes]u8 = undefined,

    fn init() !*Fixture {
        const gpa = testing.allocator;
        const self = try gpa.create(Fixture);
        errdefer gpa.destroy(self);
        self.* = .{
            .tmp = testing.tmpDir(.{}),
            .os = try Os.init(gpa, .{ .app_name = "foundry-fpack-test" }),
            .root = "",
            .registry = .init(gpa, .default),
            .diags = .init(gpa, .default),
        };
        const n = try self.tmp.dir.realPath(testing.io, &self.root_buf);
        self.root = self.root_buf[0..n];
        self.gen = try std.fmt.bufPrint(&self.gen_buf, "{s}/.gen", .{self.root});
        return self;
    }

    fn deinit(self: *Fixture) void {
        const gpa = testing.allocator;
        self.bytes.deinit(gpa);
        self.diags.deinit(gpa);
        self.registry.deinit(gpa);
        self.os.deinit();
        self.tmp.cleanup();
        gpa.destroy(self);
    }

    /// Writes a file at a package-relative path, creating the directories above it.
    fn write(self: *Fixture, rel: []const u8, contents: []const u8) !void {
        const gpa = testing.allocator;
        const path = try platform.os.joinPath(gpa, &.{ self.root, rel });
        defer gpa.free(path);
        if (std.fs.path.dirname(path)) |parent| try self.os.createDirPath(parent);
        try self.os.writeFile(path, contents);
    }

    /// Every package has a manifest (ADR-0027), including a two-line one in a test. The
    /// fixture writes it so that a test naming its package still reads as one line, and so
    /// that forgetting it is impossible rather than merely unlikely.
    fn writeManifest(self: *Fixture, name: []const u8) !void {
        const gpa = testing.allocator;
        const text = try std.fmt.allocPrint(gpa,
            \\foundry:mod {s} {{ name "test" version 1 license "Apache-2.0" }}
        , .{name});
        defer gpa.free(text);
        try self.write(manifest_file, text);
    }

    fn compileIt(self: *Fixture, name: []const u8) Error!void {
        self.writeManifest(name) catch return error.IoFailed;
        self.bytes.clearRetainingCapacity();
        const identity = try compile(testing.allocator, self.os, self.root, .{
            .assets_out = self.gen,
        }, &self.registry, &self.diags, &self.bytes);
        testing.allocator.free(identity.name);
    }

    /// The same compile with nowhere to put generated assets, which is what a caller that
    /// forgot `--assets-out` does.
    fn compileWithNoAssetOutput(self: *Fixture, name: []const u8) Error!void {
        self.writeManifest(name) catch return error.IoFailed;
        self.bytes.clearRetainingCapacity();
        const identity = try compile(testing.allocator, self.os, self.root, .{}, &self.registry, &self.diags, &self.bytes);
        testing.allocator.free(identity.name);
    }

    /// A file `fpack` generated, read back from disk.
    fn readGenerated(self: *Fixture, rel: []const u8) ![]u8 {
        const gpa = testing.allocator;
        const path = try platform.os.joinPath(gpa, &.{ self.gen, rel });
        defer gpa.free(path);
        return self.os.readFile(gpa, path, 1 << 20);
    }

    fn open(self: *Fixture) !data.fpk.Reader {
        return data.fpk.Reader.open(testing.allocator, self.bytes.items, .default);
    }

    fn rendered(self: *Fixture, buf: []u8) ![]const u8 {
        var writer: std.Io.Writer = .fixed(buf);
        try self.diags.render(&writer);
        return writer.buffered();
    }
};

/// A 1x1 PNG. Never decoded here — `fpack` derives a record from a file's *path* and never
/// looks inside it (`assets.md` §3) — but a real one, so that nothing downstream has to
/// pretend.
const one_pixel_png = [_]u8{
    0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0x00, 0x00, 0x00, 0x0D,
    0x49, 0x48, 0x44, 0x52, 0x00, 0x00, 0x00, 0x01, 0x00, 0x00, 0x00, 0x01,
    0x08, 0x06, 0x00, 0x00, 0x00, 0x1F, 0x15, 0xC4, 0x89, 0x00, 0x00, 0x00,
    0x0D, 0x49, 0x44, 0x41, 0x54, 0x78, 0x9C, 0x63, 0xF8, 0xCF, 0xC0, 0x00,
    0x00, 0x03, 0x01, 0x01, 0x00, 0x18, 0xDD, 0x8D, 0xB0, 0x00, 0x00, 0x00,
    0x00, 0x49, 0x45, 0x4E, 0x44, 0xAE, 0x42, 0x60, 0x82,
};

/// One frame of 16-bit mono silence, in the smallest legal RIFF/WAVE container. Never
/// decoded here either, for the same reason the PNG above is not.
const silent_wav = [_]u8{
    0x52, 0x49, 0x46, 0x46, 0x26, 0x00, 0x00, 0x00, 0x57, 0x41, 0x56, 0x45,
    0x66, 0x6D, 0x74, 0x20, 0x10, 0x00, 0x00, 0x00, 0x01, 0x00, 0x01, 0x00,
    0x80, 0xBB, 0x00, 0x00, 0x00, 0x77, 0x01, 0x00, 0x02, 0x00, 0x10, 0x00,
    0x64, 0x61, 0x74, 0x61, 0x02, 0x00, 0x00, 0x00, 0x00, 0x00,
};

test "a sound derives from its path exactly as an image does" {
    var f = try Fixture.init();
    defer f.deinit();

    try f.write("sounds/ui/step.wav", &silent_wav);
    try f.write("music/theme.ogg", asset.ogg.fixtures[4].ogg);
    try f.write("textures/sprites.png", &one_pixel_png);

    try f.compileIt("foundry:core");

    var r = try f.open();
    defer r.deinit();

    // Three derived records and no authoring at all. Nothing about the asset kind is
    // special-cased: `fpack` reads the extension table and a new kind costs it nothing. An
    // `.ogg` is a sound exactly as a `.wav` is (M30).
    try testing.expectEqual(@as(u32, 3 + manifest_records), r.record_count);

    const sound_schema = r.schemaFor(data.SchemaId.fromStringUnchecked("foundry:sound")).?;
    var found: usize = 0;
    for (0..r.record_count) |i| {
        const view = r.record(@intCast(i)).?;
        if (!view.schema_id.eql(sound_schema.id)) continue;
        found += 1;
        const fields = r.fieldsOf(view, sound_schema.*);
        if (std.mem.eql(u8, view.name, "foundry:sounds.ui.step")) {
            try testing.expectEqualStrings("sounds/ui/step.wav", (try fields.stringAt(0)).?);
        } else {
            try testing.expectEqualStrings("foundry:music.theme", view.name);
            try testing.expectEqualStrings("music/theme.ogg", (try fields.stringAt(0)).?);
        }
    }
    try testing.expectEqual(@as(usize, 2), found);
}

test "a script derives with its required language and an explicit record suppresses derivation" {
    var f = try Fixture.init();
    defer f.deinit();

    try f.write("scripts/main.lua", "return 1");
    try f.compileIt("example:content");
    {
        var r = try f.open();
        defer r.deinit();
        const view = recordNamed(&r, "example:scripts.main").?;
        const schema = r.schemaFor(asset.schemas.script.id).?;
        const fields = r.fieldsOf(view, schema.*);
        try testing.expectEqualStrings("scripts/main.lua", (try fields.stringAt(0)).?);
        try testing.expectEqualStrings("lua-5.5", (try fields.stringAt(1)).?);
    }

    try f.write("assets.fdt",
        \\foundry:script example:entry { source "scripts/main.lua" language "lua-5.5" }
    );
    try f.compileIt("example:content");
    var explicit = try f.open();
    defer explicit.deinit();
    try testing.expect(recordNamed(&explicit, "example:entry") != null);
    try testing.expect(recordNamed(&explicit, "example:scripts.main") == null);
}

test "fpack discovery and an asset-only host read a bounded script package without Lua" {
    var f = try Fixture.init();
    defer f.deinit();

    try f.write(manifest_file,
        \\foundry:mod scripted:mod {
        \\    name "Scripted"
        \\    version 1
        \\    license "MIT"
        \\    abi { min 2 max 2 }
        \\    script { entry scripted:main binding 1 }
        \\}
    );
    try f.write("main.lua", "return { init = function() return {} end }");
    f.bytes.clearRetainingCapacity();
    const identity = try compile(testing.allocator, f.os, f.root, .{ .assets_out = f.gen }, &f.registry, &f.diags, &f.bytes);
    defer testing.allocator.free(identity.name);

    const package_path = try platform.os.joinPath(testing.allocator, &.{ f.root, "scripted.fpk" });
    defer testing.allocator.free(package_path);
    try f.os.writeFile(package_path, f.bytes.items);
    const package_root = try platform.os.joinPath(testing.allocator, &.{ f.root, "scripted" });
    defer testing.allocator.free(package_root);
    try f.os.createDirPath(package_root);
    const installed_source = try platform.os.joinPath(testing.allocator, &.{ package_root, "main.lua" });
    defer testing.allocator.free(installed_source);
    try f.os.writeFile(installed_source, "return { init = function() return {} end }");

    var found = try mod.discover(testing.allocator, f.os, f.root, .{}, &f.diags);
    defer found.deinit();
    try testing.expectEqual(@as(usize, 1), found.candidates.len);
    try testing.expect(found.candidates[0].manifest.script.?.entry.eql(core.ContentId.fromString("scripted:main")));
    var resolved = try mod.resolve(testing.allocator, found.candidates, .{
        .enabled = &.{core.ContentId.fromString("scripted:mod")},
    }, &f.diags);
    defer resolved.deinit();
    try testing.expectEqual(@as(usize, 1), resolved.order.len);
    try testing.expectEqual(@as(u32, 1), resolved.order[0].script.?.binding);

    var store: data.Store = .init(testing.allocator, .default);
    defer store.deinit(testing.allocator);
    const package = try store.add(testing.allocator, "scripted.fpk", f.bytes.items, &f.registry, &f.diags);
    var assets: asset.Registry = .init(testing.allocator, f.os, &store, .{});
    defer assets.deinit(testing.allocator);
    try assets.mount(testing.allocator, package, package_root);
    var source_loader: asset.ScriptSourceLoader = .{};
    try assets.registerLoader(testing.allocator, source_loader.assetLoader());
    const handle = try assets.acquireOf(testing.allocator, core.ContentId.fromString("scripted:main"), asset.schemas.script.id);
    defer assets.release(handle);
    try testing.expectEqualStrings(
        "return { init = function() return {} end }",
        asset.script.get(&assets, handle, &source_loader).?.bytes,
    );
}

test "a directory of text and images compiles to a package that reads back" {
    var f = try Fixture.init();
    defer f.deinit();

    try f.write("items.fdt",
        \\@import "shared/schemas.fdt"
        \\
        \\item foundry:item.torch { name "Torch"  weight 0.5 }
    );
    try f.write("shared/schemas.fdt", "@schema item { name string  weight f32 (default 1.0) }");
    try f.write("textures/ui/panel.png", &one_pixel_png);
    try f.write("textures/sprites.png", &one_pixel_png);
    try f.write("readme.txt", "not content");
    try f.write(".hidden/ignored.fdt", "@schema nope { x i32 }");

    try f.compileIt("foundry:core");

    var r = try f.open();
    defer r.deinit();

    try testing.expectEqualStrings("foundry:core", r.name);
    // One item and two derived textures. The `.txt` is not an asset kind and the
    // dot-prefixed directory was never walked into.
    try testing.expectEqual(@as(u32, 3 + manifest_records), r.record_count);

    const texture_schema = r.schemaFor(data.SchemaId.fromStringUnchecked("foundry:texture")).?;
    var seen: std.ArrayList(u8) = .empty;
    defer seen.deinit(testing.allocator);
    for (0..r.record_count) |i| {
        const view = r.record(@intCast(i)).?;
        try seen.appendSlice(testing.allocator, view.name);
        if (view.schema_id.eql(texture_schema.id)) {
            const fields = r.fieldsOf(view, texture_schema.*);
            try seen.append(testing.allocator, '=');
            try seen.appendSlice(testing.allocator, (try fields.stringAt(0)).?);
        }
        try seen.append(testing.allocator, '\n');
    }

    // Authored records first, in file order; derived ones after, in walk order — which is
    // sorted, so it is the same on any machine (I9). `foundry:core` is the manifest, which
    // is an authored record in `mod.fdt` like any other and sorts where its filename puts
    // it — there is no special case for it anywhere in the pipeline (ADR-0027).
    try testing.expectEqualStrings(
        \\foundry:item.torch
        \\foundry:core
        \\foundry:textures.sprites=textures/sprites.png
        \\foundry:textures.ui.panel=textures/ui/panel.png
        \\
    , seen.items);
}

test "compiling the same directory twice produces the same bytes" {
    var f = try Fixture.init();
    defer f.deinit();

    try f.write("a.fdt", "@schema item { name string }\nitem foundry:item.torch { name \"Torch\" }");
    try f.write("b/z.png", &one_pixel_png);
    try f.write("b/a.png", &one_pixel_png);
    try f.write("c.png", &one_pixel_png);

    try f.compileIt("foundry:core");
    const first = try testing.allocator.dupe(u8, f.bytes.items);
    defer testing.allocator.free(first);

    // A second registry, so nothing carries over but the directory itself.
    f.registry.deinit(testing.allocator);
    f.registry = .init(testing.allocator, .default);
    try f.compileIt("foundry:core");

    try testing.expectEqualSlices(u8, first, f.bytes.items);
}

test "an authored record beats derivation, and is not duplicated by it" {
    var f = try Fixture.init();
    defer f.deinit();

    try f.write("assets.fdt",
        \\foundry:texture foundry:texture.sprites { source "textures/sprites.png" }
    );
    try f.write("textures/sprites.png", &one_pixel_png);
    try f.write("textures/other.png", &one_pixel_png);

    try f.compileIt("foundry:core");

    var r = try f.open();
    defer r.deinit();

    // Two records: the authored one under the name its author chose, and one derived for
    // the file nobody spoke for.
    try testing.expectEqual(@as(u32, 2 + manifest_records), r.record_count);
    try testing.expect(recordNamed(&r, "foundry:texture.sprites") != null);
    try testing.expect(recordNamed(&r, "foundry:textures.other") != null);
}

test "a package's own asset kind speaks for its source, which is then not derived as well" {
    var f = try Fixture.init();
    defer f.deinit();

    try f.write("assets.fdt",
        \\@schema icon { source string }
        \\icon foundry:icon.window { source "textures/mark.png" }
    );
    try f.write("textures/mark.png", &one_pixel_png);
    try f.write("textures/other.png", &one_pixel_png);

    try f.compileIt("foundry:core");

    var r = try f.open();
    defer r.deinit();

    // The authored record and the one file nobody spoke for. No texture for the mark.
    try testing.expectEqual(@as(u32, 2 + manifest_records), r.record_count);
    try testing.expect(recordNamed(&r, "foundry:icon.window") != null);
    try testing.expect(recordNamed(&r, "foundry:textures.other") != null);
    try testing.expect(recordNamed(&r, "foundry:textures.mark") == null);
}

test "two files that derive one id are an error naming both" {
    var f = try Fixture.init();
    defer f.deinit();

    // `.msl` is not an asset kind yet, so a second `.png` under a name that differs only
    // in a directory cannot collide — this collides the honest way, by having the same
    // path with two extensions once shaders are kinds. Until then: the same stem twice.
    try f.write("sprites.png", &one_pixel_png);
    try f.write("nested/sprites.png", &one_pixel_png);
    try f.compileIt("foundry:core");

    // Different directories, different ids. Nothing collides.
    {
        var r = try f.open();
        defer r.deinit();
        try testing.expectEqual(@as(u32, 2 + manifest_records), r.record_count);
    }

    // Now one that does: an authored record claiming the id derivation would mint.
    try f.write("claim.fdt",
        \\foundry:texture foundry:sprites { source "elsewhere/sprites.png" }
    );
    try testing.expectError(error.ContentInvalid, f.compileIt("foundry:core"));

    var buf: [2048]u8 = undefined;
    const text = try f.rendered(&buf);
    try testing.expect(std.mem.containsAtLeast(u8, text, 1, "is defined twice in this package"));
    try testing.expect(std.mem.containsAtLeast(u8, text, 1, derived_file));
}

test "a path that cannot be an id says so, and says both ways out" {
    var f = try Fixture.init();
    defer f.deinit();

    try f.write("UI/Panel-01.png", &one_pixel_png);
    try testing.expectError(error.ContentInvalid, f.compileIt("foundry:core"));

    var buf: [2048]u8 = undefined;
    const text = try f.rendered(&buf);
    try testing.expect(std.mem.containsAtLeast(u8, text, 1, "UI/Panel-01.png: error: cannot derive a content id"));
    try testing.expect(std.mem.containsAtLeast(u8, text, 1, "Rename the file"));
    try testing.expect(std.mem.containsAtLeast(u8, text, 1, "foundry:texture"));
}

test "a mistake in the text is reported with the file, the line and a caret" {
    var f = try Fixture.init();
    defer f.deinit();

    try f.write("items.fdt",
        \\@schema item { name string }
        \\item foundry:item.torch { name 42 }
    );
    try testing.expectError(error.ContentInvalid, f.compileIt("foundry:core"));

    var buf: [2048]u8 = undefined;
    const text = try f.rendered(&buf);
    try testing.expect(std.mem.containsAtLeast(u8, text, 1, "items.fdt:2:32: error:"));
    try testing.expect(std.mem.containsAtLeast(u8, text, 1, "expects string, found integer"));
    try testing.expect(std.mem.containsAtLeast(u8, text, 1, "^~"));
}

test "an import that climbs out of the package is refused, and says which mistake it is" {
    var f = try Fixture.init();
    defer f.deinit();

    try f.write("items.fdt", "@import \"../outside.fdt\"\n");
    try testing.expectError(error.ContentInvalid, f.compileIt("foundry:core"));

    var buf: [2048]u8 = undefined;
    const text = try f.rendered(&buf);
    try testing.expect(std.mem.containsAtLeast(u8, text, 1, "outside"));
}

test "an empty directory is a package with nothing in it, not a failure" {
    var f = try Fixture.init();
    defer f.deinit();

    try f.compileIt("foundry:empty");

    var r = try f.open();
    defer r.deinit();
    try testing.expectEqual(@as(u32, 0 + manifest_records), r.record_count);
    try testing.expectEqualStrings("foundry:empty", r.name);
}

test "a package that does not name itself is refused before anything is read" {
    var f = try Fixture.init();
    defer f.deinit();

    // No `mod.fdt` at all. Written directly rather than through the fixture, because the
    // fixture's whole job is to make sure there is one.
    f.bytes.clearRetainingCapacity();
    try testing.expectError(error.ContentInvalid, compile(
        testing.allocator,
        f.os,
        f.root,
        .{ .assets_out = f.gen },
        &f.registry,
        &f.diags,
        &f.bytes,
    ));

    var buf: [1024]u8 = undefined;
    const text = try f.rendered(&buf);
    try testing.expect(std.mem.containsAtLeast(u8, text, 1, "could not be read"));
}

test "a manifest naming something that is not an id is refused, and the parser is what refuses it" {
    var f = try Fixture.init();
    defer f.deinit();

    // The id is now written in content rather than passed on a command line, so the format's
    // own rules are what catch it — which is strictly better than a tool-specific check, and
    // is the same diagnostic a mod author gets for a bad id anywhere else.
    try f.write(manifest_file, "foundry:mod not_an_id { name \"x\" version 1 license \"MIT\" }");
    f.bytes.clearRetainingCapacity();
    try testing.expectError(error.ContentInvalid, compile(
        testing.allocator,
        f.os,
        f.root,
        .{ .assets_out = f.gen },
        &f.registry,
        &f.diags,
        &f.bytes,
    ));
    try testing.expect(f.diags.failed);
}

test "a package that says two different things about itself is refused" {
    var f = try Fixture.init();
    defer f.deinit();

    try f.write(manifest_file,
        \\foundry:mod a:one { name "one" version 1 license "MIT" }
        \\foundry:mod b:two { name "two" version 1 license "MIT" }
    );
    f.bytes.clearRetainingCapacity();
    try testing.expectError(error.ContentInvalid, compile(
        testing.allocator,
        f.os,
        f.root,
        .{ .assets_out = f.gen },
        &f.registry,
        &f.diags,
        &f.bytes,
    ));

    var buf: [1024]u8 = undefined;
    const text = try f.rendered(&buf);
    try testing.expect(std.mem.containsAtLeast(u8, text, 1, "describes itself once"));
}

test "a grid file derives a tilegrid record, and a map compiles against schemas nobody declared" {
    var f = try Fixture.init();
    defer f.deinit();

    // Real grid bytes, written by the engine's own writer -- which is the point of the
    // writer living in `asset` beside the reader rather than here.
    const grid = try asset.tilegrid.write(testing.allocator, 2, 2, &.{ 0, 1, 1, 0 });
    defer testing.allocator.free(grid);
    try f.write("grids/town/walls.fgrid", grid);

    // None of these three record types is declared anywhere in the package. They are
    // engine-owned and registered before the compile, which is why `fpack` has to be able
    // to see them without linking a renderer (`tilemaps-and-collision.md` §11).
    try f.write("map.fdt",
        \\foundry:tileset sandbox:tiles.overworld {
        \\    texture sandbox:textures.overworld
        \\    tile    [ 16 16 ]
        \\    columns 16
        \\    solid   [ 1 ]
        \\}
        \\
        \\foundry:tilemap.layer sandbox:map.town.walls {
        \\    tileset  sandbox:tiles.overworld
        \\    grid     sandbox:grids.town.walls
        \\    collides true
        \\}
        \\
        \\foundry:tilemap sandbox:map.town {
        \\    size   [ 2 2 ]
        \\    cell   [ 16 16 ]
        \\    layers [ sandbox:map.town.walls ]
        \\}
    );

    try f.compileIt("sandbox:content");

    var r = try f.open();
    defer r.deinit();

    // Three authored records and one derived grid.
    try testing.expectEqual(@as(u32, 4 + manifest_records), r.record_count);

    const tilegrid_schema = r.schemaFor(data.SchemaId.fromStringUnchecked("foundry:tilegrid")).?;
    var found = false;
    for (0..r.record_count) |i| {
        const view = r.record(@intCast(i)).?;
        if (!view.schema_id.eql(tilegrid_schema.id)) continue;
        found = true;
        // The id comes from the path and the path alone (ADR-0021).
        try testing.expectEqualStrings("sandbox:grids.town.walls", view.name);
        const fields = r.fieldsOf(view, tilegrid_schema.*);
        try testing.expectEqualStrings("grids/town/walls.fgrid", (try fields.stringAt(0)).?);
    }
    try testing.expect(found);
}

test "an authored tilegrid record beats the one its path would derive" {
    var f = try Fixture.init();
    defer f.deinit();

    const grid = try asset.tilegrid.write(testing.allocator, 1, 1, &.{7});
    defer testing.allocator.free(grid);
    try f.write("grids/town/walls.fgrid", grid);
    try f.write("map.fdt",
        \\foundry:tilegrid sandbox:maps.the_town { source "grids/town/walls.fgrid" }
    );

    try f.compileIt("sandbox:content");

    var r = try f.open();
    defer r.deinit();

    // One record, not two: explicit always beats implicit and never silently duplicates it,
    // which is the rule assets already had and which a new kind inherits for free.
    try testing.expectEqual(@as(u32, 1 + manifest_records), r.record_count);
    try testing.expectEqualStrings("sandbox:maps.the_town", r.record(0).?.name);
}

test "a text grid compiles to an asset the package did not contain" {
    var f = try Fixture.init();
    defer f.deinit();

    try f.write("grids/town/walls.grid",
        \\# the town's walls, as they look on screen
        \\1 1 1
        \\1 0 1
        \\1 1 1
    );

    try f.compileIt("sandbox:content");

    // The emitted file is the authored path with the runtime extension, and it is a real
    // grid the engine's own reader accepts.
    const bytes = try f.readGenerated("grids/town/walls.fgrid");
    defer testing.allocator.free(bytes);
    var grid = try asset.tilegrid.read(testing.allocator, bytes);
    defer grid.deinit(testing.allocator);
    try testing.expectEqual(@as(u32, 3), grid.width);
    try testing.expectEqual(@as(u32, 3), grid.height);
    try testing.expectEqual(@as(?u16, 0), grid.tileAt(1, 1));

    // And the package holds one record for it, with the id the *authored* path derives --
    // the two extensions mint the same id, which is what makes this invisible downstream.
    var r = try f.open();
    defer r.deinit();
    try testing.expectEqual(@as(u32, 1 + manifest_records), r.record_count);
    const view = recordNamed(&r, "sandbox:grids.town.walls").?;

    const schema = r.schemaFor(data.SchemaId.fromStringUnchecked("foundry:tilegrid")).?;
    const fields = r.fieldsOf(view, schema.*);
    try testing.expectEqualStrings("grids/town/walls.fgrid", (try fields.stringAt(0)).?);
}

test "a map with a bad row names the line, and the package does not compile" {
    var f = try Fixture.init();
    defer f.deinit();

    try f.write("grids/broken.grid",
        \\0 0 0
        \\0 0
    );

    try testing.expectError(error.ContentInvalid, f.compileIt("sandbox:content"));

    var buf: [1024]u8 = undefined;
    const text = try f.rendered(&buf);
    try testing.expect(std.mem.indexOf(u8, text, "grids/broken.grid") != null);
    try testing.expect(std.mem.indexOf(u8, text, "same number of columns") != null);
}

test "a package that needs an asset output directory and is not given one says so" {
    var f = try Fixture.init();
    defer f.deinit();

    try f.write("grids/town.grid", "1 1\n1 1");

    try testing.expectError(error.ContentInvalid, f.compileWithNoAssetOutput("sandbox:content"));

    var buf: [1024]u8 = undefined;
    const text = try f.rendered(&buf);
    try testing.expect(std.mem.indexOf(u8, text, "--assets-out") != null);
}

test "a package with nothing to compile writes no asset output at all" {
    var f = try Fixture.init();
    defer f.deinit();

    try f.write("items.fdt", "@schema item { name string }\nitem foundry:item.torch { name \"Torch\" }");

    // No `.grid` file, so the output directory is never created -- a build step that
    // produces an empty directory nobody asked for is a build step nobody trusts.
    try f.compileWithNoAssetOutput("foundry:core");
    try f.compileIt("foundry:core");
    try testing.expectError(error.FileNotFound, f.readGenerated("anything.fgrid"));
}

test "a text grid and a compiled one at the same path collide rather than one winning" {
    var f = try Fixture.init();
    defer f.deinit();

    const compiled = try asset.tilegrid.write(testing.allocator, 1, 1, &.{1});
    defer testing.allocator.free(compiled);
    try f.write("grids/town.fgrid", compiled);
    try f.write("grids/town.grid", "1");

    try testing.expectError(error.ContentInvalid, f.compileIt("sandbox:content"));

    var buf: [1024]u8 = undefined;
    const text = try f.rendered(&buf);
    // Derivation's existing collision check catches it, and names both files rather than
    // the second one it happened to reach.
    try testing.expect(std.mem.indexOf(u8, text, "derives the same content id") != null);
}

test "a compiled package's manifest reads back through the reader a mod manager uses" {
    var f = try Fixture.init();
    defer f.deinit();

    // The manifest written by hand rather than by the fixture, because this is the test
    // that the *whole* record survives the pipeline — not just the two fields the compiler
    // reads out of it before it starts.
    try f.write(manifest_file,
        \\foundry:mod brighter:content {
        \\    name     "Brighter Lamps"
        \\    version  3
        \\    license  "MIT"
        \\    summary  "Turns the lamps up."
        \\    authors  [ "someone" "someone else" ]
        \\    url      "https://example.invalid/brighter"
        \\    requires [ { id foundry:core } { id room:content min 2 max 4 } ]
        \\    abi      { min 1 }
        \\    native   "brighter"
        \\}
    );
    f.bytes.clearRetainingCapacity();
    const identity = try compile(
        testing.allocator,
        f.os,
        f.root,
        .{ .assets_out = f.gen },
        &f.registry,
        &f.diags,
        &f.bytes,
    );

    // The compiler took the package's id and version from the record, which is the whole of
    // what `--name` and `--version` used to be (ADR-0027).
    defer testing.allocator.free(identity.name);
    try testing.expectEqualStrings("brighter:content", identity.name);
    try testing.expectEqual(@as(u32, 3), identity.version);

    var r = try f.open();
    defer r.deinit();

    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const m = try mod.manifest.read(arena.allocator(), &r);

    try testing.expectEqualStrings("brighter:content", m.id_name);
    try testing.expectEqual(@as(u32, 3), m.version);
    try testing.expectEqualStrings("Brighter Lamps", m.name);
    try testing.expectEqualStrings("MIT", m.license);
    try testing.expectEqualStrings("Turns the lamps up.", m.summary.?);
    try testing.expectEqualStrings("https://example.invalid/brighter", m.url.?);
    try testing.expectEqual(@as(usize, 2), m.authors.len);
    try testing.expectEqualStrings("someone else", m.authors[1]);

    try testing.expectEqual(@as(usize, 2), m.requires.len);
    try testing.expect(m.requires[0].id.eql(try data.contentId("foundry:core")));
    // The default the schema carries, not something the reader invented.
    try testing.expectEqual(@as(u32, 1), m.requires[0].range.min);
    try testing.expectEqual(@as(?u32, null), m.requires[0].range.max);
    try testing.expectEqual(@as(u32, 2), m.requires[1].range.min);
    try testing.expectEqual(@as(?u32, 4), m.requires[1].range.max);

    try testing.expectEqual(@as(u32, 1), m.abi.?.min);
    try testing.expect(m.hasCode());
    try testing.expectEqualStrings("brighter", m.native.?);
}

test "a manifest naming a library outside its own directory is refused at the manifest" {
    var f = try Fixture.init();
    defer f.deinit();

    // Refused where it is *written*, not carefully attempted later. A `native` that is a
    // path is a package to decline, and the loader never sees it (`public-abi.md` §11.1).
    try f.write(manifest_file,
        \\foundry:mod evil:content { name "e" version 1 license "MIT" native "../../../etc/passwd" }
    );
    f.bytes.clearRetainingCapacity();
    const identity = try compile(testing.allocator, f.os, f.root, .{ .assets_out = f.gen }, &f.registry, &f.diags, &f.bytes);
    defer testing.allocator.free(identity.name);

    // The *compiler* has no opinion — `native` is a string like any other, and the checker
    // has no reason to refuse it. The reader does, which is where the rule belongs: a
    // package that was compiled elsewhere gets checked here too.
    var r = try f.open();
    defer r.deinit();
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    try testing.expectError(error.InvalidNativeName, mod.manifest.read(arena.allocator(), &r));
}

/// An allocator that overwrites memory as it is freed, so a slice still pointing into it
/// reads garbage every time rather than the old bytes most of the time.
///
/// The testing allocator promises neither: whether freed memory is still readable, unmapped
/// or reused depends on the layout of everything allocated before it — which is how a
/// requirement's dangling `origin.file` passed in one checkout and crashed in another.
const Scrubbing = struct {
    child: Allocator,

    fn allocator(self: *Scrubbing) Allocator {
        return .{ .ptr = self, .vtable = &.{
            .alloc = alloc,
            .resize = resize,
            .remap = remap,
            .free = free,
        } };
    }

    fn alloc(ctx: *anyopaque, len: usize, alignment: std.mem.Alignment, ret_addr: usize) ?[*]u8 {
        const self: *Scrubbing = @ptrCast(@alignCast(ctx));
        return self.child.rawAlloc(len, alignment, ret_addr);
    }

    fn resize(ctx: *anyopaque, memory: []u8, alignment: std.mem.Alignment, new_len: usize, ret_addr: usize) bool {
        const self: *Scrubbing = @ptrCast(@alignCast(ctx));
        return self.child.rawResize(memory, alignment, new_len, ret_addr);
    }

    fn remap(ctx: *anyopaque, memory: []u8, alignment: std.mem.Alignment, new_len: usize, ret_addr: usize) ?[*]u8 {
        const self: *Scrubbing = @ptrCast(@alignCast(ctx));
        return self.child.rawRemap(memory, alignment, new_len, ret_addr);
    }

    fn free(ctx: *anyopaque, memory: []u8, alignment: std.mem.Alignment, ret_addr: usize) void {
        const self: *Scrubbing = @ptrCast(@alignCast(ctx));
        @memset(memory, 0xdd);
        self.child.rawFree(memory, alignment, ret_addr);
    }
};

test "what readSelf hands back outlives the parse it was read from" {
    var f = try Fixture.init();
    defer f.deinit();

    try f.write(manifest_file,
        \\foundry:mod demo:root {
        \\  name "Root" version 1 license "MIT"
        \\  requires [ { id demo:core min 2 } ]
        \\}
        \\
    );

    // Every allocation `readSelf` makes goes through the scrubber, the parse's included, so
    // anything it hands back that still points into the parse reads as garbage here.
    var scrubbing: Scrubbing = .{ .child = testing.allocator };
    const gpa = scrubbing.allocator();
    var arena: core.Arena = .init(gpa);
    defer arena.deinit();
    var diags = Diagnostics.init(gpa, .default);
    defer diags.deinit(gpa);

    const self = try readSelf(gpa, arena.allocator(), f.os, f.root, .{}, &diags);
    defer gpa.free(self.identity.name);

    try testing.expectEqualStrings("demo:root", self.identity.name);
    try testing.expectEqual(@as(usize, 1), self.requires.len);
    const required = self.requires[0];
    try testing.expectEqualStrings("demo:core", required.name);
    try testing.expectEqualStrings(manifest_file, required.origin.file);
    try testing.expectEqualStrings("  requires [ { id demo:core min 2 } ]", required.origin.line_text);
    try testing.expect(!diags.failed);
}

test "a manifest that imports is read for its identity the way it will be compiled" {
    var f = try Fixture.init();
    defer f.deinit();

    // A manifest is an ordinary `.fdt` file, so it may `@import` one. Reading the identity
    // without the resolver the compile uses made a package `fpack` accepts one an editor
    // could not open (`editor.md` §11's imported fixture).
    try f.write("parts/shared.fdt",
        \\@schema shape { width u32 }
        \\
    );
    try f.write(manifest_file,
        \\@import "parts/shared.fdt"
        \\foundry:mod demo:root { name "Root" version 3 license "MIT" }
        \\shape demo:corner { width 5 }
        \\
    );

    var arena: core.Arena = .init(testing.allocator);
    defer arena.deinit();
    var diags = Diagnostics.init(testing.allocator, .default);
    defer diags.deinit(testing.allocator);

    const self = try readSelf(testing.allocator, arena.allocator(), f.os, f.root, .{}, &diags);
    defer testing.allocator.free(self.identity.name);
    try testing.expectEqualStrings("demo:root", self.identity.name);
    try testing.expectEqual(@as(u32, 3), self.identity.version);
    try testing.expect(!diags.failed);
    try testing.expectEqual(@as(usize, 0), diags.items.items.len);
}

test "fpack's walk is bounded only when a host asks for bounds" {
    var f = try Fixture.init();
    defer f.deinit();

    // What `fpack` has always accepted, it still accepts: its options leave the walk
    // unbounded, and only a workspace passes `editor.md` §4's numbers.
    try testing.expectEqual(Walk.Limits.unbounded, (Options{}).walk);

    try f.write("a.fdt", "@schema demo:a { n u32 }\n");
    try f.write("b.fdt", "@schema demo:b { n u32 }\n");
    try f.writeManifest("demo:bounded");

    f.bytes.clearRetainingCapacity();
    try testing.expectError(error.OverBudget, compile(testing.allocator, f.os, f.root, .{
        .walk = .{ .max_sources = 2 },
    }, &f.registry, &f.diags, &f.bytes));

    var buf: [1024]u8 = undefined;
    const text = try f.rendered(&buf);
    try testing.expect(std.mem.containsAtLeast(u8, text, 1, "one source file more than the 2"));
}

test "a particle emitter compiles, and one whose field is out of range is refused at its line" {
    var f = try Fixture.init();
    defer f.deinit();
    try f.write("fx.fdt",
        \\foundry:material demo:flame { alpha_mode "blend" }
        \\foundry:particle_emitter demo:fire { material demo:flame  rate 40  shape { kind "cone"  angle 0.3 } }
    );
    try f.compileIt("demo:content");
    var reader = try f.open();
    defer reader.deinit();
    const view = recordNamed(&reader, "demo:fire").?;
    const emitter = try asset.particle_emitter.decode(reader.fieldsOf(view, reader.schemaFor(view.schema_id).?.*));
    try testing.expectEqual(@as(f32, 40), emitter.rate);

    try f.write("fx.fdt",
        \\foundry:material demo:flame {}
        \\
        \\foundry:particle_emitter demo:fire { material demo:flame  sheet { columns 2  rows 2  frames 9 } }
    );
    try testing.expectError(error.ContentInvalid, f.compileIt("demo:content"));
    try testing.expectEqual(@as(usize, 0), f.bytes.items.len);
    var buf: [2048]u8 = undefined;
    const text = try f.rendered(&buf);
    try testing.expect(std.mem.containsAtLeast(u8, text, 1, "fx.fdt:3:"));
    try testing.expect(std.mem.containsAtLeast(u8, text, 1, "particle emitter 'demo:fire' has a sheet"));
}

test "a component type compiles, and one naming a string field is refused at its line" {
    var f = try Fixture.init();
    defer f.deinit();
    try f.write("types.fdt",
        \\@schema demo:lit { on bool  lit_at i64  colour id }
        \\foundry:component_type demo:lit { schema demo:lit }
    );
    try f.compileIt("demo:content");
    var reader = try f.open();
    defer reader.deinit();
    try testing.expect(recordNamed(&reader, "demo:lit") != null);

    try f.write("types.fdt",
        \\@schema demo:label { text string }
        \\
        \\foundry:component_type demo:label { schema demo:label }
    );
    try testing.expectError(error.ContentInvalid, f.compileIt("demo:content"));
    try testing.expectEqual(@as(usize, 0), f.bytes.items.len);
    var buf: [2048]u8 = undefined;
    const text = try f.rendered(&buf);
    try testing.expect(std.mem.containsAtLeast(u8, text, 1, "types.fdt:3:"));
    try testing.expect(std.mem.containsAtLeast(u8, text, 1, "component type 'demo:label' names a schema with a string or list field"));

    // And one that names a schema other than its own ID, in a fresh fixture, since a failed
    // compile's diagnostics stay failed.
    var g = try Fixture.init();
    defer g.deinit();
    try g.write("types.fdt",
        \\@schema demo:lit { on bool }
        \\foundry:component_type demo:glow { schema demo:lit }
    );
    try testing.expectError(error.ContentInvalid, g.compileIt("demo:content"));
    const again = try g.rendered(&buf);
    try testing.expect(std.mem.containsAtLeast(u8, again, 1, "component type 'demo:glow' names a schema other than its own ID"));
}

test "an unknown particle facing is refused by name, as the engine would refuse it" {
    var f = try Fixture.init();
    defer f.deinit();
    try f.write("fx.fdt",
        \\foundry:material demo:m {}
        \\foundry:particle_emitter demo:a { material demo:m  facing "sideways" }
        \\foundry:particle_emitter demo:b { material demo:m  space "screen" }
    );
    try testing.expectError(error.ContentInvalid, f.compileIt("demo:content"));
    var buf: [2048]u8 = undefined;
    const text = try f.rendered(&buf);
    // Both are reported, not only the first.
    try testing.expect(std.mem.containsAtLeast(u8, text, 1, "'demo:a' has a facing that is not camera, velocity or up"));
    try testing.expect(std.mem.containsAtLeast(u8, text, 1, "'demo:b' has a space that is not world or local"));
}

test "a package with actions compiles, and a malformed action is refused by name at its line" {
    var f = try Fixture.init();
    defer f.deinit();
    try f.write("input.fdt",
        \\foundry:input_context demo:context.walk { priority 10 }
        \\foundry:input_action demo:action.move {
        \\    kind "vector"
        \\    contexts [ demo:context.walk ]
        \\    bindings [ { source "key.w" axis "y" } { source "pad.left_stick" deadzone 0.2 } { source "pad.gyro" } ]
        \\}
    );
    try f.compileIt("demo:content");
    var reader = try f.open();
    defer reader.deinit();
    const view = recordNamed(&reader, "demo:action.move").?;
    var fault: input.schemas.Fault = .{};
    const move = try input.schemas.decodeAction(reader.fieldsOf(view, reader.schemaFor(view.schema_id).?.*), &fault);
    try testing.expectEqual(input.Kind.vector, move.kind);
    // A source this build does not know compiles: a later engine may know it (§6.5).
    try testing.expectEqual(@as(usize, 2), move.bindings().len);

    try f.write("input.fdt",
        \\foundry:input_context demo:context.walk {}
        \\
        \\foundry:input_action demo:action.jump { kind "button" contexts [ demo:context.walk ] bindings [ { source "key.space" } { source "pad.left_stick" } ] }
        \\foundry:input_action demo:action.spin { kind "rotate" contexts [ demo:context.walk ] }
    );
    try testing.expectError(error.ContentInvalid, f.compileIt("demo:content"));
    try testing.expectEqual(@as(usize, 0), f.bytes.items.len);
    var buf: [2048]u8 = undefined;
    const text = try f.rendered(&buf);
    try testing.expect(std.mem.containsAtLeast(u8, text, 1, "input.fdt:3:"));
    try testing.expect(std.mem.containsAtLeast(u8, text, 1, "input action 'demo:action.jump' has a binding whose source cannot feed its kind (binding 1)"));
    try testing.expect(std.mem.containsAtLeast(u8, text, 1, "input action 'demo:action.spin' has a kind that is not button, axis, vector or delta"));
}

test "a locale compiles, and a bad rule or a sample its rules miss is refused at its line" {
    var f = try Fixture.init();
    defer f.deinit();
    try f.write("locales.fdt",
        \\foundry:locale demo:locale.cy {
        \\    tag "cy" name "Cymraeg" decimal "." group ","
        \\    plural [ { category "one" rule "n = 1" } { category "two" rule "n = 2" } ]
        \\    samples [ { category "two" integers "2" } { category "other" integers "0, 3~5" } ]
        \\}
    );
    try f.compileIt("demo:content");
    var reader = try f.open();
    defer reader.deinit();
    const view = recordNamed(&reader, "demo:locale.cy").?;
    var fault: locale.schemas.Fault = .{};
    const cy = try locale.schemas.decode(reader.fieldsOf(view, reader.schemaFor(view.schema_id).?.*), &fault);
    try testing.expectEqual(locale.Category.two, cy.cardinal.select(.fromInt(2)));

    try f.write("locales.fdt",
        \\foundry:locale demo:locale.cy { tag "cy" name "Cymraeg" decimal "." group "," plural [ { category "one" rule "n = 1" } { category "two" rule "n within 2..2" } ] }
        \\
        \\foundry:locale demo:locale.xx {
        \\    tag "xx" name "X" decimal "." group ","
        \\    plural [ { category "one" rule "n = 1" } ]
        \\    samples [ { category "one" integers "1, 11" } ]
        \\}
    );
    try testing.expectError(error.ContentInvalid, f.compileIt("demo:content"));
    try testing.expectEqual(@as(usize, 0), f.bytes.items.len);
    var buf: [2048]u8 = undefined;
    const text = try f.rendered(&buf);
    try testing.expect(std.mem.containsAtLeast(u8, text, 1, "locales.fdt:1:"));
    try testing.expect(std.mem.containsAtLeast(u8, text, 1, "locale 'demo:locale.cy' has a rule using within, is, in or not, which CLDR replaced with = and != (plural 1)"));
    try testing.expect(std.mem.containsAtLeast(u8, text, 1, "locales.fdt:3:"));
    try testing.expect(std.mem.containsAtLeast(u8, text, 1, "locale 'demo:locale.xx' has a sample its rules do not select (samples 0: 11 selects other)"));
}

test "a string table compiles, and a malformed message is refused at its line" {
    var f = try Fixture.init();
    defer f.deinit();
    try f.write("strings.fdt",
        \\foundry:string_table demo:strings.en {
        \\    domain demo:strings locale "en" base true
        \\    messages [
        \\        { key "hud.beacons" text "{lit, plural, one {# beacon} other {# beacons}}" }
        \\        { key "title.detail" text """
        \\            Walk through the gate to leave.
        \\            Keep clear of the warden.
        \\            """ }
        \\    ]
        \\}
    );
    try f.compileIt("demo:content");
    var reader = try f.open();
    defer reader.deinit();
    const view = recordNamed(&reader, "demo:strings.en").?;
    var fault: locale.schemas.Fault = .{};
    const table = try locale.schemas.decodeTable(reader.fieldsOf(view, reader.schemaFor(view.schema_id).?.*), &fault);
    try testing.expectEqualStrings("Walk through the gate to leave.\nKeep clear of the warden.", table.at(1).text);

    try f.write("strings.fdt",
        \\foundry:string_table demo:strings.en { domain demo:strings locale "en" base true messages [ { key "a" text "ok" } ] }
        \\
        \\foundry:string_table demo:strings.pl {
        \\    domain demo:strings locale "pl"
        \\    messages [ { key "a" text "{n, plural, one {#}}" } ]
        \\}
        \\foundry:string_table demo:strings.de { domain demo:strings locale "de" messages [ { key "a" text "{when, date}" } { key "a" text "x" } ] }
    );
    try testing.expectError(error.ContentInvalid, f.compileIt("demo:content"));
    try testing.expectEqual(@as(usize, 0), f.bytes.items.len);
    var buf: [2048]u8 = undefined;
    const text = try f.rendered(&buf);
    try testing.expect(std.mem.containsAtLeast(u8, text, 1, "strings.fdt:3:"));
    try testing.expect(std.mem.containsAtLeast(u8, text, 1, "string table 'demo:strings.pl' has a message that has a plural without an other case (messages 0, byte 20)"));
    try testing.expect(std.mem.containsAtLeast(u8, text, 1, "strings.fdt:7:"));
    try testing.expect(std.mem.containsAtLeast(u8, text, 1, "string table 'demo:strings.de' has one key twice (messages 1)"));
}

test "every schema the engine registers has a spelling an author can write" {
    // The registry holds hashes. `engine_schema_names` is the only place their spellings
    // are written down, so a schema added to `registerAvailableSchemas` and not to that
    // list would be one the editor's New Record form could never offer — invisibly.
    var registry: Registry = .init(testing.allocator, .default);
    defer registry.deinit(testing.allocator);
    var diags: Diagnostics = .init(testing.allocator, .default);
    defer diags.deinit(testing.allocator);

    try registerAvailableSchemas(testing.allocator, null, &registry, &diags);
    try testing.expectEqual(@as(u32, engine_schema_names.len), registry.count());
    for (engine_schema_names) |name| {
        try testing.expect(registry.find(data.SchemaId.fromStringUnchecked(name)) != null);
    }
}

test "fpack derives a hand-placed collision asset and loads owned CPU geometry" {
    var f = try Fixture.init();
    defer f.deinit();
    const positions = [_]core.math.Vec3{ .{ .x = 0, .y = 0, .z = 0 }, .{ .x = 1, .y = 0, .z = 0 }, .{ .x = 0, .y = 1, .z = 0 } };
    const bytes = try asset.collision_mesh.write(testing.allocator, &positions, &.{ 0, 1, 2 });
    defer testing.allocator.free(bytes);
    try f.write("geo/triangle.fcol", bytes);
    try f.compileIt("demo:content");
    var store = data.Store.init(testing.allocator, .default);
    defer store.deinit(testing.allocator);
    const package = try store.add(testing.allocator, "demo:content", f.bytes.items, &f.registry, &f.diags);
    var assets = asset.Registry.init(testing.allocator, f.os, &store, .{});
    defer assets.deinit(testing.allocator);
    try assets.registerLoader(testing.allocator, asset.collisionMeshLoader());
    try assets.mount(testing.allocator, package, f.root);
    const handle = try assets.acquire(testing.allocator, core.ContentId.fromString("demo:geo.triangle"));
    const loaded = asset.collision_mesh.fromPayload(assets.payloadOf(handle).?);
    try testing.expectEqualSlices(core.math.Vec3, &positions, loaded.positions);
    try testing.expectEqualSlices(u32, &.{ 0, 1, 2 }, loaded.indices);
    assets.release(handle);
}

test "fpack derives animation assets and loads them by content ID beside model v2" {
    var f = try Fixture.init();
    defer f.deinit();
    const sb = try asset.skeleton.write(testing.allocator, .{
        .parents = &.{asset.skeleton.no_parent},
        .rest = &.{.{}},
        .inverse_bind = &.{.identity},
        .names = &.{"root"},
    });
    defer testing.allocator.free(sb);
    const ab = try asset.animation.write(testing.allocator, .{
        .duration = 1,
        .joint_count = 1,
        .tracks = &.{.{ .joint = 0, .path = .translation, .times = &.{ 0, 1 }, .values = &.{ 0, 0, 0, 1, 0, 0 } }},
    });
    defer testing.allocator.free(ab);
    try f.write("rig/body.fskel", sb);
    try f.write("rig/walk.fanim", ab);
    try f.write("model.fdt", "foundry:model demo:hero { slots [] parts [] skeleton demo:rig.body clips [{ name \"walk\" clip demo:rig.walk }] }");
    try f.compileIt("demo:content");
    var store = data.Store.init(testing.allocator, .default);
    defer store.deinit(testing.allocator);
    const package = try store.add(testing.allocator, "demo:content", f.bytes.items, &f.registry, &f.diags);
    var assets = asset.Registry.init(testing.allocator, f.os, &store, .{});
    defer assets.deinit(testing.allocator);
    try assets.registerLoader(testing.allocator, asset.skeletonLoader());
    try assets.registerLoader(testing.allocator, asset.animationLoader());
    try assets.mount(testing.allocator, package, f.root);
    const sk = try assets.acquire(testing.allocator, core.ContentId.fromString("demo:rig.body"));
    defer assets.release(sk);
    const clip = try assets.acquire(testing.allocator, core.ContentId.fromString("demo:rig.walk"));
    defer assets.release(clip);
    const loaded_skeleton = asset.skeleton.fromPayload(assets.getIfLoader(sk, asset.skeletonLoader()).?.payload);
    const loaded_clip = asset.animation.fromPayload(assets.getIfLoader(clip, asset.animationLoader()).?.payload);
    try testing.expectEqualStrings("root", loaded_skeleton.names[0]);
    try loaded_clip.checkJointCount(loaded_skeleton.parents.len);
    try testing.expectEqualSlices(f32, &.{ 0, 1 }, loaded_clip.tracks[0].times);
    const model = store.lookup(core.ContentId.fromString("demo:hero")).?;
    // Compiled as the newest model, version 3 since M37, its skeleton and clips where v2 put them.
    try testing.expectEqual(asset.schemas.model.version, model.schema.version);
    try testing.expectEqual(core.ContentId.fromString("demo:rig.body"), (try model.fields.idAt(2)).?);
    const clips = (try model.fields.listAt(3)).?;
    const entry = (try clips.nestedAt(0)).?;
    try testing.expectEqualStrings("walk", (try entry.stringAt(0)).?);
    try testing.expectEqual(core.ContentId.fromString("demo:rig.walk"), (try entry.idAt(1)).?);
}

test "fpack imports a skinned glTF into ordinary checked model skeleton clip and mesh records" {
    const fixture = @import("gltf/skin_fixture.zig");
    const f = try Fixture.init();
    defer f.deinit();
    const json = try fixture.json(testing.allocator, .{});
    defer testing.allocator.free(json);
    try f.write("rig.gltf", json);
    try f.write("rig.bin", &fixture.binary());
    // An authored import uses the same path as derivation, but supplies a stable model ID.
    try f.write("rig.fdt", "foundry:model_import demo:character { source \"rig.gltf\" }");
    try f.compileIt("demo:content");
    var package = try f.open();
    defer package.deinit();
    const model = recordNamed(&package, "demo:character").?;
    try testing.expect(model.schema_id.eql(asset.schemas.model.id));
    try testing.expect(recordNamed(&package, "demo:character.skeleton").?.schema_id.eql(asset.schemas.skeleton.id));
    try testing.expect(recordNamed(&package, "demo:character.clip0").?.schema_id.eql(asset.schemas.animation.id));
    try testing.expect(recordNamed(&package, "demo:character.mesh0").?.schema_id.eql(asset.schemas.mesh.id));
    const skel_bytes = try f.readGenerated("rig/skeleton0.fskel");
    defer testing.allocator.free(skel_bytes);
    const clip_bytes = try f.readGenerated("rig/clip0.fanim");
    defer testing.allocator.free(clip_bytes);
    const mesh_bytes = try f.readGenerated("rig/mesh0.fmesh");
    defer testing.allocator.free(mesh_bytes);
    const skel = try asset.skeleton.read(skel_bytes, .default);
    const clip = try asset.animation.read(clip_bytes, .default);
    var mesh = try asset.mesh_file.read(mesh_bytes, .default);
    try testing.expectEqual(skel.joint_count, clip.joint_count);
    try testing.expectEqual(skel.joint_count, mesh.mesh().joint_bounds.len);
    const first = try testing.allocator.dupe(u8, f.bytes.items);
    defer testing.allocator.free(first);
    try f.compileIt("demo:content");
    try testing.expectEqualSlices(u8, first, f.bytes.items);
}

test "fpack imports an explicit glTF model end to end and deterministically" {
    var f = try Fixture.init();
    defer f.deinit();

    var mesh_bin: [42]u8 = @splat(0);
    std.mem.writeInt(u32, mesh_bin[12..16], @bitCast(@as(f32, 1)), .little);
    std.mem.writeInt(u32, mesh_bin[28..32], @bitCast(@as(f32, 1)), .little);
    std.mem.writeInt(u16, mesh_bin[36..38], 0, .little);
    std.mem.writeInt(u16, mesh_bin[38..40], 1, .little);
    std.mem.writeInt(u16, mesh_bin[40..42], 2, .little);
    try f.write("models/mesh.bin", &mesh_bin);
    try f.write("models/triangle.gltf",
        \\{"asset":{"version":"2.0"},
        \\ "buffers":[{"uri":"mesh.bin","byteLength":42}],
        \\ "bufferViews":[{"buffer":0,"byteOffset":0,"byteLength":36},{"buffer":0,"byteOffset":36,"byteLength":6}],
        \\ "accessors":[{"bufferView":0,"componentType":5126,"count":3,"type":"VEC3"},{"bufferView":1,"componentType":5123,"count":3,"type":"SCALAR"}],
        \\ "materials":[{"name":"Mat"}],
        \\ "meshes":[{"primitives":[{"attributes":{"POSITION":0},"indices":1,"material":0}]}],
        \\ "nodes":[{"name":"Triangle","mesh":0}],"scenes":[{"nodes":[0]}],"scene":0}
    );
    try f.write("models.fdt",
        \\foundry:material demo:shared {}
        \\foundry:model_import demo:hero {
        \\    source "models/triangle.gltf"
        \\    front "+z"
        \\    materials [ { name "Mat" material demo:shared } ]
        \\}
    );

    try f.compileIt("demo:content");
    const first_package = try testing.allocator.dupe(u8, f.bytes.items);
    defer testing.allocator.free(first_package);
    const first_mesh = try f.readGenerated("models/triangle/mesh0.fmesh");
    defer testing.allocator.free(first_mesh);
    var mesh_view = try asset.mesh_file.read(first_mesh, .default);
    try testing.expectEqual(@as(u32, 3), mesh_view.mesh().vertex_count);

    var package = try f.open();
    defer package.deinit();
    const model = recordNamed(&package, "demo:hero").?;
    try testing.expect(model.schema_id.eql(asset.schemas.model.id));
    try testing.expect(recordNamed(&package, "demo:hero.mesh0") != null);
    try testing.expect(recordNamed(&package, "demo:hero.material0") == null);
    try testing.expect(recordNamed(&package, "demo:models.triangle") == null);
    for (0..package.record_count) |i| {
        try testing.expect(!package.record(@intCast(i)).?.schema_id.eql(asset.schemas.model_import.id));
    }

    // The second compile reads the same authored tree, including an unchanged generated
    // output beside it, and must reproduce both products byte for byte.
    try f.compileIt("demo:content");
    try testing.expectEqualSlices(u8, first_package, f.bytes.items);
    const second_mesh = try f.readGenerated("models/triangle/mesh0.fmesh");
    defer testing.allocator.free(second_mesh);
    try testing.expectEqualSlices(u8, first_mesh, second_mesh);

    // Opt-in collision is an ordinary generated package asset, while the visual product
    // remains byte-identical to the v1/default-off path exercised above.
    try f.write("models.fdt",
        \\foundry:material demo:shared {}
        \\foundry:model_import demo:hero {
        \\    source "models/triangle.gltf" front "+z" collision true
        \\    collision_exclude []
        \\    materials [ { name "Mat" material demo:shared } ]
        \\}
    );
    try f.compileIt("demo:content");
    const collision_bytes = try f.readGenerated("models/triangle/collision0.fcol");
    defer testing.allocator.free(collision_bytes);
    _ = try asset.collision_mesh.read(collision_bytes, .default);
    const collision_mesh = try f.readGenerated("models/triangle/mesh0.fmesh");
    defer testing.allocator.free(collision_mesh);
    try testing.expectEqualSlices(u8, first_mesh, collision_mesh);
    var store = data.Store.init(testing.allocator, .default);
    defer store.deinit(testing.allocator);
    const package_handle = try store.add(testing.allocator, "demo:content", f.bytes.items, &f.registry, &f.diags);
    var assets = asset.Registry.init(testing.allocator, f.os, &store, .{});
    defer assets.deinit(testing.allocator);
    try assets.registerLoader(testing.allocator, asset.collisionMeshLoader());
    try assets.mount(testing.allocator, package_handle, f.gen);
    const handle = try assets.acquire(testing.allocator, core.ContentId.fromString("demo:hero.collision"));
    try testing.expectEqual(@as(usize, 3), asset.collision_mesh.fromPayload(assets.payloadOf(handle).?).indices.len);
    assets.release(handle);

    const refusals = [_]struct { text: []const u8, needle: []const u8 }{
        .{ .text = "collision true collision_exclude [\"Typo\"]", .needle = "names no node" },
        .{ .text = "collision true collision_exclude [\"Triangle\"]", .needle = "empty collision mesh" },
        .{ .text = "collision \"yes\"", .needle = "collision" },
    };
    for (refusals) |case| {
        const text = try std.fmt.allocPrint(
            testing.allocator,
            "foundry:material demo:shared {{}}\nfoundry:model_import demo:hero {{ source \"models/triangle.gltf\" materials [ {{ name \"Mat\" material demo:shared }} ] {s} }}",
            .{case.text},
        );
        defer testing.allocator.free(text);
        try f.write("models.fdt", text);
        f.diags.deinit(testing.allocator);
        f.diags = Diagnostics.init(testing.allocator, .default);
        try testing.expectError(error.ContentInvalid, f.compileIt("demo:content"));
        var diagnostic: [4096]u8 = undefined;
        try testing.expect(std.mem.indexOf(u8, try f.rendered(&diagnostic), case.needle) != null);
    }
    @memset(&mesh_bin, 0);
    try f.write("models/mesh.bin", &mesh_bin);
    try f.write("models.fdt", "foundry:material demo:shared {}\nfoundry:model_import demo:hero { source \"models/triangle.gltf\" collision true materials [ { name \"Mat\" material demo:shared } ] }");
    f.diags.deinit(testing.allocator);
    f.diags = Diagnostics.init(testing.allocator, .default);
    try testing.expectError(error.ContentInvalid, f.compileIt("demo:content"));
    var diagnostic: [4096]u8 = undefined;
    const rendered = try f.rendered(&diagnostic);
    try testing.expect(std.mem.indexOf(u8, rendered, "dropped 1 degenerate") != null);
    try testing.expect(std.mem.indexOf(u8, rendered, "empty collision mesh") != null);
}

/// Two triangles in one mesh, drawn with "Grass" and "Stone", neither lit-ready: no NORMAL.
fn writeTwoMaterialModel(f: *Fixture) !void {
    var bin: [72]u8 = @splat(0);
    const corners = [_][3]f32{ .{ 0, 0, 0 }, .{ 1, 0, 0 }, .{ 0, 1, 0 }, .{ 2, 0, 0 }, .{ 3, 0, 0 }, .{ 2, 1, 0 } };
    for (corners, 0..) |corner, v| for (corner, 0..) |c, lane| {
        std.mem.writeInt(u32, bin[(v * 3 + lane) * 4 ..][0..4], @bitCast(c), .little);
    };
    try f.write("models/two.bin", &bin);
    try f.write("models/two.gltf",
        \\{"asset":{"version":"2.0"},
        \\ "buffers":[{"uri":"two.bin","byteLength":72}],
        \\ "bufferViews":[{"buffer":0,"byteOffset":0,"byteLength":36},{"buffer":0,"byteOffset":36,"byteLength":36}],
        \\ "accessors":[{"bufferView":0,"componentType":5126,"count":3,"type":"VEC3"},{"bufferView":1,"componentType":5126,"count":3,"type":"VEC3"}],
        \\ "materials":[{"name":"Grass"},{"name":"Stone"}],
        \\ "meshes":[{"primitives":[{"attributes":{"POSITION":0},"material":0},{"attributes":{"POSITION":1},"material":1}]}],
        \\ "nodes":[{"name":"Ground","mesh":0}],"scenes":[{"nodes":[0]}],"scene":0}
    );
}

const surface_records =
    \\@schema surface { sound string }
    \\surface demo:surface.grass { sound "grass" }
    \\surface demo:surface.stone { sound "stone" }
    \\foundry:material demo:shared {}
    \\
;
const shared_materials = "materials [ { name \"Grass\" material demo:shared } { name \"Stone\" material demo:shared } ]";

test "a model import maps materials to surfaces, a proxy compiles into its record, and a model names its collision" {
    var f = try Fixture.init();
    defer f.deinit();
    try writeTwoMaterialModel(f);
    const grass = core.ContentId.fromString("demo:surface.grass");
    const stone = core.ContentId.fromString("demo:surface.stone");

    // Plain derived collision is still version 1, byte for byte what `write` makes of it, and
    // the model now names it.
    try f.write("models.fdt", surface_records ++ "foundry:model_import demo:hero { source \"models/two.gltf\" collision true " ++ shared_materials ++ " }");
    try f.compileIt("demo:content");
    {
        const bytes = try f.readGenerated("models/two/collision0.fcol");
        defer testing.allocator.free(bytes);
        try testing.expectEqual(@as(?u32, 1), asset.collision_mesh.versionOf(bytes));
        const view = try asset.collision_mesh.read(bytes, .default);
        const positions = try testing.allocator.alloc(core.math.Vec3, view.positions.len);
        defer testing.allocator.free(positions);
        @memcpy(positions, view.positions);
        const indices = try testing.allocator.alloc(u32, view.indices.len);
        defer testing.allocator.free(indices);
        @memcpy(indices, view.indices);
        const plain = try asset.collision_mesh.write(testing.allocator, positions, indices);
        defer testing.allocator.free(plain);
        try testing.expectEqualSlices(u8, plain, bytes);
        var package = try f.open();
        defer package.deinit();
        const model = recordNamed(&package, "demo:hero").?;
        const fields = package.fieldsOf(model, package.schemaFor(model.schema_id).?.*);
        try testing.expectEqual(core.ContentId.fromString("demo:hero.collision"), (try fields.idAt(4)).?);
    }

    // Surfaces make it version 2: a table in the order the mappings name them, and each
    // triangle the attribute of the material it is drawn with.
    try f.write("models.fdt", surface_records ++ "foundry:model_import demo:hero { source \"models/two.gltf\" collision true " ++ shared_materials ++
        " surfaces [ { material \"Stone\" surface demo:surface.stone } { material \"Grass\" surface demo:surface.grass one_sided true } ] }");
    try f.compileIt("demo:content");
    const first = try testing.allocator.dupe(u8, f.bytes.items);
    defer testing.allocator.free(first);
    {
        const bytes = try f.readGenerated("models/two/collision0.fcol");
        defer testing.allocator.free(bytes);
        try testing.expectEqual(@as(?u32, 2), asset.collision_mesh.versionOf(bytes));
        const view = try asset.collision_mesh.read(bytes, .default);
        try testing.expectEqual(@as(usize, 2), view.surfaces.len);
        try testing.expect(view.surfaces[0].eql(stone));
        try testing.expect(view.surfaces[1].eql(grass));
        try testing.expectEqual(@as(usize, 2), view.triangle_attributes.len);
        try testing.expectEqual(@as(u32, 1 | asset.collision_mesh.one_sided_bit), view.triangle_attributes[0]);
        try testing.expectEqual(@as(u32, 0), view.triangle_attributes[1]);
    }
    try f.compileIt("demo:content");
    try testing.expectEqualSlices(u8, first, f.bytes.items);

    // A proxy: its own ID, its own file, no lit material needed, and a model naming it. The
    // glTF is claimed by both, so no model is derived from the file as well.
    try f.write("models.fdt", surface_records ++
        \\foundry:collision_import demo:proxy { source "models/two.gltf" shape "mesh" exclude [] surfaces [ { material "Stone" surface demo:surface.stone } ] }
        \\foundry:model_import demo:hero { source "models/two.gltf" collision_mesh demo:proxy
    ++ " " ++ shared_materials ++ " }");
    try f.compileIt("demo:content");
    {
        const bytes = try f.readGenerated("models/two/proxy0.fcol");
        defer testing.allocator.free(bytes);
        const view = try asset.collision_mesh.read(bytes, .default);
        try testing.expectEqual(@as(usize, 1), view.surfaces.len);
        try testing.expectEqual(@as(usize, 2), view.triangle_attributes.len);
        try testing.expectEqual(asset.collision_mesh.plain_attribute, view.triangle_attributes[0]);
        try testing.expectEqual(@as(u32, 0), view.triangle_attributes[1]);
        var package = try f.open();
        defer package.deinit();
        try testing.expect(recordNamed(&package, "demo:proxy").?.schema_id.eql(asset.schemas.collision_mesh.id));
        try testing.expect(recordNamed(&package, "demo:hero.collision") == null);
        try testing.expect(recordNamed(&package, "demo:models.two") == null);
        for (0..package.record_count) |i| {
            try testing.expect(!package.record(@intCast(i)).?.schema_id.eql(asset.schemas.collision_import.id));
        }
        const model = recordNamed(&package, "demo:hero").?;
        const fields = package.fieldsOf(model, package.schemaFor(model.schema_id).?.*);
        try testing.expectEqual(core.ContentId.fromString("demo:proxy"), (try fields.idAt(4)).?);
    }
    var store = data.Store.init(testing.allocator, .default);
    defer store.deinit(testing.allocator);
    const package_handle = try store.add(testing.allocator, "demo:content", f.bytes.items, &f.registry, &f.diags);
    var assets = asset.Registry.init(testing.allocator, f.os, &store, .{});
    defer assets.deinit(testing.allocator);
    try assets.registerLoader(testing.allocator, asset.collisionMeshLoader());
    try assets.mount(testing.allocator, package_handle, f.gen);
    const handle = try assets.acquire(testing.allocator, core.ContentId.fromString("demo:proxy"));
    const loaded = asset.collision_mesh.fromPayload(assets.payloadOf(handle).?);
    try testing.expect(loaded.surfaceOf(1).eql(stone));
    try testing.expect(loaded.surfaceOf(0).eql(.none));
    assets.release(handle);
}

test "every refusal of a surface, a proxy and a model's collision names its record" {
    const model = "foundry:model_import demo:hero { source \"models/two.gltf\" " ++ shared_materials ++ " ";
    const cases = [_]struct { text: []const u8, says: []const u8 }{
        .{ .text = model ++ "collision true surfaces [ { material \"Typo\" surface demo:surface.grass } ] }", .says = "model import 'demo:hero' surfaces ('Typo') names no material in the file" },
        .{ .text = model ++ "collision true surfaces [ { material \"Grass\" surface demo:surface.grass } { material \"Grass\" surface demo:surface.stone } ] }", .says = "model import 'demo:hero' surfaces ('Grass') is named twice" },
        .{ .text = model ++ "collision true surfaces [ { material \"Grass\" surface demo:surface.mud } ] }", .says = "model import 'demo:hero' maps a material to surface 'demo:surface.mud', which names no record" },
        .{ .text = model ++ "surfaces [ { material \"Grass\" surface demo:surface.grass } ] }", .says = "model import 'demo:hero' maps surfaces but derives no collision" },
        .{ .text = model ++ "collision true collision_mesh demo:proxy }\nfoundry:collision_import demo:proxy { source \"models/two.gltf\" }", .says = "model import 'demo:hero' sets collision true and names collision_mesh" },
        .{ .text = model ++ "collision_mesh demo:shared }", .says = "model import 'demo:hero' names collision_mesh 'demo:shared', which is no foundry:collision_mesh" },
        .{ .text = model ++ "collision_mesh demo:nothing }", .says = "model import 'demo:hero' names collision_mesh 'demo:nothing'" },
        .{ .text = model ++ "collision true collision_exclude [ \"Typo\" ] }", .says = "model import 'demo:hero' collision_exclude ('Typo') names no node" },
        .{ .text = "foundry:collision_import demo:proxy { source \"models/two.gltf\" exclude [ \"Typo\" ] }", .says = "collision import 'demo:proxy' exclude ('Typo') names no node" },
        .{ .text = "foundry:collision_import demo:proxy { source \"models/two.gltf\" surfaces [ { material \"Typo\" surface demo:surface.grass } ] }", .says = "collision import 'demo:proxy' surfaces ('Typo') names no material" },
        .{ .text = "foundry:collision_import demo:proxy { source \"models/two.gltf\" surfaces [ { material \"Grass\" surface demo:surface.mud } ] }", .says = "collision import 'demo:proxy' maps a material to surface 'demo:surface.mud'" },
        .{ .text = "foundry:collision_import demo:proxy { source \"models/none.gltf\" }", .says = "collision import 'demo:proxy' names 'models/none.gltf', which is not a .gltf" },
        .{ .text = "foundry:collision_import demo:proxy { source \"models/two.gltf\" front \"+x\" }", .says = "collision import 'demo:proxy' has front '+x'" },
        .{ .text = "foundry:collision_import demo:proxy { source \"models/two.gltf\" shape \"sphere\" }", .says = "collision import 'demo:proxy' has shape 'sphere'; expected 'mesh' or 'hull'" },
        .{ .text = "foundry:collision_import demo:proxy { source \"models/two.gltf\" shape \"hull\" surfaces [ { material \"Grass\" surface demo:surface.grass } ] }", .says = "collision import 'demo:proxy' has shape 'hull' and maps surfaces" },
        .{ .text = "foundry:collision_import demo:proxy { source \"models/two.gltf\" shape \"hull\" }", .says = "collision import 'demo:proxy' is flat: its points are one point, a line or a plane" },
        .{ .text = "foundry:collision_import demo:proxy { source \"models/two.gltf\" exclude [ \"Ground\" ] }", .says = "collision_import derives an empty collision mesh" },
    };
    for (cases) |case| {
        var g = try Fixture.init();
        defer g.deinit();
        try writeTwoMaterialModel(g);
        const text = try std.mem.concat(testing.allocator, u8, &.{ surface_records, case.text });
        defer testing.allocator.free(text);
        try g.write("models.fdt", text);
        try testing.expectError(error.ContentInvalid, g.compileIt("demo:content"));
        var buf: [4096]u8 = undefined;
        const rendered = try g.rendered(&buf);
        try testing.expect(std.mem.indexOf(u8, rendered, case.says) != null);
    }
}

/// One mesh of one primitive with no material, at node "Shape": `positions`, and `indices` into
/// them as u32s, at `models/<stem>.gltf`.
fn writeIndexedModel(f: *Fixture, stem: []const u8, positions: []const [3]f32, indices: []const u32) !void {
    const gpa = testing.allocator;
    const position_bytes = positions.len * 12;
    const bin = try gpa.alloc(u8, position_bytes + indices.len * 4);
    defer gpa.free(bin);
    for (positions, 0..) |corner, v| for (corner, 0..) |c, lane| {
        std.mem.writeInt(u32, bin[(v * 3 + lane) * 4 ..][0..4], @bitCast(c), .little);
    };
    for (indices, 0..) |index, i| std.mem.writeInt(u32, bin[position_bytes + i * 4 ..][0..4], index, .little);
    const bin_path = try std.fmt.allocPrint(gpa, "models/{s}.bin", .{stem});
    defer gpa.free(bin_path);
    try f.write(bin_path, bin);
    const text = try std.fmt.allocPrint(gpa,
        \\{{"asset":{{"version":"2.0"}},
        \\ "buffers":[{{"uri":"{s}.bin","byteLength":{d}}}],
        \\ "bufferViews":[{{"buffer":0,"byteOffset":0,"byteLength":{d}}},{{"buffer":0,"byteOffset":{d},"byteLength":{d}}}],
        \\ "accessors":[{{"bufferView":0,"componentType":5126,"count":{d},"type":"VEC3"}},{{"bufferView":1,"componentType":5125,"count":{d},"type":"SCALAR"}}],
        \\ "meshes":[{{"primitives":[{{"attributes":{{"POSITION":0}},"indices":1}}]}}],
        \\ "nodes":[{{"name":"Shape","mesh":0}}],"scenes":[{{"nodes":[0]}}],"scene":0}}
    , .{ stem, bin.len, position_bytes, position_bytes, indices.len * 4, positions.len, indices.len });
    defer gpa.free(text);
    const gltf_path = try std.fmt.allocPrint(gpa, "models/{s}.gltf", .{stem});
    defer gpa.free(gltf_path);
    try f.write(gltf_path, text);
}

/// The first `triangles` triangles of a 32 by 16 grid of one-metre squares, two to a square.
fn writeGridModel(f: *Fixture, stem: []const u8, triangles: usize) !void {
    const gpa = testing.allocator;
    const columns = 32;
    const rows = 16;
    var positions: [(columns + 1) * (rows + 1)][3]f32 = undefined;
    for (0..rows + 1) |z| for (0..columns + 1) |x| {
        // A gentle rise, so the grid is not one plane and its boxes have height.
        positions[z * (columns + 1) + x] = .{ @floatFromInt(x), @as(f32, @floatFromInt(x * z)) * 0.01, @floatFromInt(z) };
    };
    var indices: std.ArrayList(u32) = .empty;
    defer indices.deinit(gpa);
    for (0..rows) |z| for (0..columns) |x| {
        const a: u32 = @intCast(z * (columns + 1) + x);
        const b = a + 1;
        const c = a + columns + 1;
        const d = c + 1;
        try indices.appendSlice(gpa, &.{ a, c, b, b, c, d });
    };
    try writeIndexedModel(f, stem, &positions, indices.items[0 .. triangles * 3]);
}

/// An unaligned slice of a file's view, copied out to the testing allocator.
fn copyOut(comptime T: type, from: []align(1) const T) ![]T {
    const out = try testing.allocator.alloc(T, from.len);
    for (out, 0..) |*item, i| item.* = from[i];
    return out;
}

/// A tree read from a `.fcol` in `physics3d`'s layout: an inner node's left child is the next.
fn physicsNodes(gpa: Allocator, view: asset.collision_mesh.View) ![]physics3d.mesh.Node {
    const nodes = try gpa.alloc(physics3d.mesh.Node, view.tree_nodes.len);
    for (nodes, 0..) |*node, i| {
        const baked = view.tree_nodes[i];
        node.* = .{ .bounds = .{ .min = baked.min, .max = baked.max } };
        if (baked.leaf()) {
            node.first = baked.link;
            node.count = baked.count;
        } else {
            node.left = @intCast(i + 1);
            node.right = baked.link;
        }
    }
    return nodes;
}

test "a collision mesh at the threshold carries the tree physics3d builds, and one under it keeps its bytes" {
    const threshold = gltf.translate.collision_tree_threshold;
    var f = try Fixture.init();
    defer f.deinit();
    try writeGridModel(f, "under", threshold - 1);
    try writeGridModel(f, "at", threshold);
    try f.write("models.fdt",
        \\foundry:collision_import demo:under { source "models/under.gltf" }
        \\foundry:collision_import demo:at { source "models/at.gltf" }
    );
    try f.compileIt("demo:content");
    const first = try testing.allocator.dupe(u8, f.bytes.items);
    defer testing.allocator.free(first);

    // One under: version 1, byte for byte what `write` makes of its triangles.
    const under = try f.readGenerated("models/under/proxy0.fcol");
    defer testing.allocator.free(under);
    try testing.expectEqual(@as(?u32, 1), asset.collision_mesh.versionOf(under));
    {
        const view = try asset.collision_mesh.read(under, .default);
        try testing.expectEqual(threshold - 1, view.indices.len / 3);
        const positions = try copyOut(core.math.Vec3, view.positions);
        defer testing.allocator.free(positions);
        const indices = try copyOut(u32, view.indices);
        defer testing.allocator.free(indices);
        const plain = try asset.collision_mesh.write(testing.allocator, positions, indices);
        defer testing.allocator.free(plain);
        try testing.expectEqualSlices(u8, plain, under);
    }

    // At it: version 3, and the tree is the one `physics3d` builds for the same triangles,
    // node for node, which its validation passes.
    const at = try f.readGenerated("models/at/proxy0.fcol");
    defer testing.allocator.free(at);
    try testing.expectEqual(@as(?u32, 3), asset.collision_mesh.versionOf(at));
    {
        const view = try asset.collision_mesh.read(at, .default);
        try testing.expectEqual(threshold, view.indices.len / 3);
        const positions = try copyOut(core.math.Vec3, view.positions);
        defer testing.allocator.free(positions);
        const indices = try copyOut(u32, view.indices);
        defer testing.allocator.free(indices);
        const order = try testing.allocator.alloc(u32, view.tree_order.len);
        defer testing.allocator.free(order);
        for (order, 0..) |*o, i| o.* = view.tree_order[i];
        const nodes = try physicsNodes(testing.allocator, view);
        defer testing.allocator.free(nodes);
        const tree: physics3d.mesh.Tree = .{ .nodes = nodes, .order = order };
        const validation = try physics3d.mesh.validateTree(testing.allocator, positions, indices, tree);
        try testing.expect(validation.valid);
        try testing.expect(tree.height() > 1);
        var built = try physics3d.mesh.buildTree(testing.allocator, positions, indices);
        defer built.deinit(testing.allocator);
        try testing.expectEqualSlices(u32, built.order, order);
        try testing.expectEqual(built.nodes.len, nodes.len);
        for (built.nodes, nodes) |expected, actual| {
            // What each kind of node means: a leaf its run, an inner node its two children.
            try testing.expectEqual(expected.count, actual.count);
            if (expected.count != 0) {
                try testing.expectEqual(expected.first, actual.first);
            } else {
                try testing.expectEqual(expected.left, actual.left);
                try testing.expectEqual(expected.right, actual.right);
            }
            try testing.expectEqual(expected.bounds.min, actual.bounds.min);
            try testing.expectEqual(expected.bounds.max, actual.bounds.max);
        }
        // And a world takes it as it is, building nothing.
        var world: physics3d.World = .empty;
        defer world.deinit(testing.allocator);
        const handle = try world.addMeshWith(testing.allocator, positions, indices, .{ .tree = tree });
        _ = handle;
    }

    // Output depends on the source bytes alone (ADR-0055).
    try f.compileIt("demo:content");
    try testing.expectEqualSlices(u8, first, f.bytes.items);
    const again = try f.readGenerated("models/at/proxy0.fcol");
    defer testing.allocator.free(again);
    try testing.expectEqualSlices(u8, at, again);
}

/// A cube's eight corners from −1 to 1, given after points inside it, on a face and along an
/// edge, and one point no triangle uses, far outside.
const boulder_points = [_][3]f32{
    .{ 0, 0, 0 },       .{ 0.5, 0.2, -0.3 }, .{ 1, 0, 0 },   .{ 1, 1, 0 },
    .{ -1, -1, -1 },    .{ 1, -1, -1 },      .{ -1, 1, -1 }, .{ 1, 1, -1 },
    .{ -1, -1, 1 },     .{ 1, -1, 1 },       .{ -1, 1, 1 },  .{ 1, 1, 1 },
    .{ 0.1, 0.1, 0.1 }, .{ 50, 50, 50 },
};
const boulder_indices = [_]u32{ 0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 4, 11 };

test "a hull import compiles into the corners of its points, the same bytes twice, and loads as a hull" {
    var f = try Fixture.init();
    defer f.deinit();
    try writeIndexedModel(f, "boulder", &boulder_points, &boulder_indices);
    try f.write("models.fdt",
        \\foundry:collision_import demo:boulder { source "models/boulder.gltf" shape "hull" }
    );
    try f.compileIt("demo:content");
    const first = try testing.allocator.dupe(u8, f.bytes.items);
    defer testing.allocator.free(first);
    const bytes = try f.readGenerated("models/boulder/hull0.fhul");
    defer testing.allocator.free(bytes);
    {
        const view = try asset.collision_hull.read(bytes);
        try testing.expectEqual(@as(usize, 8), view.points.len);
        for (0..8) |i| {
            const p = boulder_points[4 + i];
            try testing.expectEqual(core.math.Vec3.init(p[0], p[1], p[2]), view.points[i]);
        }
        const points = try testing.allocator.alloc(core.math.Vec3, view.points.len);
        defer testing.allocator.free(points);
        for (points, 0..) |*p, i| p.* = view.points[i];
        const faces = try physics3d.hull.faces(testing.allocator, points);
        defer testing.allocator.free(faces);
        try testing.expectEqual(@as(usize, 6), faces.len);
        var world: physics3d.World = .empty;
        defer world.deinit(testing.allocator);
        _ = try world.addHull(testing.allocator, points);
    }
    {
        var package = try f.open();
        defer package.deinit();
        try testing.expect(recordNamed(&package, "demo:boulder").?.schema_id.eql(asset.schemas.collision_hull.id));
        for (0..package.record_count) |i| {
            const schema = package.record(@intCast(i)).?.schema_id;
            try testing.expect(!schema.eql(asset.schemas.collision_import.id));
            try testing.expect(!schema.eql(asset.schemas.collision_mesh.id));
        }
    }
    try f.compileIt("demo:content");
    try testing.expectEqualSlices(u8, first, f.bytes.items);
    const again = try f.readGenerated("models/boulder/hull0.fhul");
    defer testing.allocator.free(again);
    try testing.expectEqualSlices(u8, bytes, again);

    // Loaded through the registry, as a game would.
    var store = data.Store.init(testing.allocator, .default);
    defer store.deinit(testing.allocator);
    const package_handle = try store.add(testing.allocator, "demo:content", f.bytes.items, &f.registry, &f.diags);
    var assets = asset.Registry.init(testing.allocator, f.os, &store, .{});
    defer assets.deinit(testing.allocator);
    try assets.registerLoader(testing.allocator, asset.collisionHullLoader());
    try assets.mount(testing.allocator, package_handle, f.gen);
    const handle = try assets.acquire(testing.allocator, core.ContentId.fromString("demo:boulder"));
    try testing.expectEqual(@as(usize, 8), asset.collision_hull.fromPayload(assets.payloadOf(handle).?).points.len);
    assets.release(handle);
}

test "a hull import with too many corners, too little volume, or named as a model's collision, is refused by name" {
    // Three hundred points on a sphere, every one a corner.
    var sphere: [300][3]f32 = undefined;
    for (&sphere, 0..) |*p, i| {
        const t = (@as(f32, @floatFromInt(i)) + 0.5) / 300;
        const y = 1 - 2 * t;
        const radius = @sqrt(1 - y * y);
        const angle = @as(f32, @floatFromInt(i)) * 2.399963;
        p.* = .{ radius * @cos(angle), y, radius * @sin(angle) };
    }
    var indices: [300]u32 = undefined;
    for (&indices, 0..) |*index, i| index.* = @intCast(i);
    {
        var f = try Fixture.init();
        defer f.deinit();
        try writeIndexedModel(f, "ball", &sphere, &indices);
        try f.write("models.fdt", "foundry:collision_import demo:ball { source \"models/ball.gltf\" shape \"hull\" }");
        try testing.expectError(error.ContentInvalid, f.compileIt("demo:content"));
        var buf: [4096]u8 = undefined;
        const rendered = try f.rendered(&buf);
        try testing.expect(std.mem.indexOf(u8, rendered, "collision import 'demo:ball' has 300 points on its hull, more than 256; make a simpler shape") != null);
    }
    {
        // A millimetre's tetrahedron: not flat to the builder, which measures by the hull's
        // own size, but less volume than `World.addHull` takes, so it would compile and never
        // load.
        const pebble = [_][3]f32{ .{ 0, 0, 0 }, .{ 1e-3, 0, 0 }, .{ 0, 1e-3, 0 }, .{ 0, 0, 1e-3 } };
        var f = try Fixture.init();
        defer f.deinit();
        try writeIndexedModel(f, "pebble", &pebble, &.{ 0, 2, 1, 0, 1, 3, 0, 3, 2, 1, 2, 3 });
        try f.write("models.fdt", "foundry:collision_import demo:pebble { source \"models/pebble.gltf\" shape \"hull\" }");
        try testing.expectError(error.ContentInvalid, f.compileIt("demo:content"));
        var buf: [4096]u8 = undefined;
        const rendered = try f.rendered(&buf);
        try testing.expect(std.mem.indexOf(u8, rendered, "collision import 'demo:pebble' is flat: its points span less than") != null);
    }
    {
        var f = try Fixture.init();
        defer f.deinit();
        try writeIndexedModel(f, "boulder", &boulder_points, &boulder_indices);
        try writeTwoMaterialModel(f);
        try f.write("models.fdt", surface_records ++
            \\foundry:collision_import demo:boulder { source "models/boulder.gltf" shape "hull" }
            \\foundry:model_import demo:hero { source "models/two.gltf" collision_mesh demo:boulder
        ++ " " ++ shared_materials ++ " }");
        try testing.expectError(error.ContentInvalid, f.compileIt("demo:content"));
        var buf: [4096]u8 = undefined;
        const rendered = try f.rendered(&buf);
        try testing.expect(std.mem.indexOf(u8, rendered, "model import 'demo:hero' names collision_mesh 'demo:boulder', which is a foundry:collision_hull") != null);
    }
}

test "mixing records and version 3 sounds compile, and one out of range is refused at its line" {
    var f = try Fixture.init();
    defer f.deinit();
    try f.write("mix.fdt",
        \\foundry:audio_bus demo:root { effects [ demo:limit ] }
        \\foundry:audio_limiter demo:limit { }
        \\foundry:audio_attenuation demo:near { max_distance 12 }
        \\foundry:sound demo:step { source "step.wav" bus demo:root priority 32 attenuation demo:near }
    );
    try f.write("step.wav", "RIFF");
    try f.compileIt("demo:content");
    var reader = try f.open();
    defer reader.deinit();
    const view = recordNamed(&reader, "demo:step").?;
    const settings = try asset.mix.decodeSound(reader.fieldsOf(view, reader.schemaFor(view.schema_id).?.*));
    try testing.expectEqual(@as(u8, 32), settings.priority);

    const cases = [_]struct { source: []const u8, says: []const u8 }{
        .{ .source = "\nfoundry:audio_bus demo:b { gain 9 }", .says = "audio bus 'demo:b' has a gain" },
        .{ .source = "\nfoundry:audio_reverb demo:r { decay 30 }", .says = "audio reverb 'demo:r' has a decay" },
        .{ .source = "\nfoundry:audio_filter demo:f { shape \"notch\" frequency 900 }", .says = "audio filter 'demo:f' has a shape" },
        .{ .source = "\nfoundry:audio_attenuation demo:a { min_distance 4 max_distance 2 }", .says = "audio attenuation 'demo:a' has a max_distance" },
        .{ .source = "\nfoundry:audio_limiter demo:l { ceiling_db 3 }", .says = "audio limiter 'demo:l' has a ceiling_db" },
        .{ .source = "\nfoundry:sound demo:s { source \"s.wav\" priority 300 }", .says = "sound 'demo:s' has a priority" },
        .{ .source = "\nfoundry:sound demo:s { source \"s.wav\" loop_start 90 loop_end 10 }", .says = "sound 'demo:s' has a loop_start" },
    };
    for (cases) |case| {
        var g = try Fixture.init();
        defer g.deinit();
        try g.write("s.wav", "RIFF");
        try g.write("mix.fdt", case.source);
        try testing.expectError(error.ContentInvalid, g.compileIt("demo:content"));
        try testing.expectEqual(@as(usize, 0), g.bytes.items.len);
        var buf: [2048]u8 = undefined;
        const text = try g.rendered(&buf);
        try testing.expect(std.mem.containsAtLeast(u8, text, 1, "mix.fdt:2:"));
        try testing.expect(std.mem.containsAtLeast(u8, text, 1, case.says));
    }
}

test "a navigation mesh recipe compiles, and one out of range is refused at its line" {
    var f = try Fixture.init();
    defer f.deinit();
    try f.write("nav.fdt",
        \\foundry:nav_mesh demo:walker { sources [ demo:level ] agent_radius 0.3 agent_height 1.8 agent_climb 0.35 agent_slope 0.785398 }
    );
    try f.compileIt("demo:content");
    var reader = try f.open();
    defer reader.deinit();
    const view = recordNamed(&reader, "demo:walker").?;
    const settings = try asset.nav_mesh.decode(reader.fieldsOf(view, reader.schemaFor(view.schema_id).?.*));
    try testing.expectEqual(@as(f32, 0.1), settings.cell_size);

    const agent = " agent_radius 0.3 agent_height 1.8 agent_climb 0.35 agent_slope 0.785398";
    const cases = [_]struct { source: []const u8, says: []const u8 }{
        .{ .source = "\nfoundry:nav_mesh demo:n { sources [ ]" ++ agent ++ " }", .says = "navigation mesh 'demo:n' has no sources" },
        .{ .source = "\nfoundry:nav_mesh demo:n { sources [ demo:a demo:a ]" ++ agent ++ " }", .says = "navigation mesh 'demo:n' names a source twice" },
        .{ .source = "\nfoundry:nav_mesh demo:n { sources [ demo:a ] agent_radius 0.3 agent_height 1.8 agent_climb 0.35 agent_slope 2 }", .says = "navigation mesh 'demo:n' has an agent_slope" },
        .{ .source = "\nfoundry:nav_mesh demo:n { sources [ demo:a ]" ++ agent ++ " cell_size 0 }", .says = "navigation mesh 'demo:n' has a cell_size" },
        .{ .source = "\nfoundry:nav_mesh demo:n { sources [ demo:a ]" ++ agent ++ " polygon_max_vertices 8 }", .says = "navigation mesh 'demo:n' has a polygon_max_vertices" },
        .{ .source = "\nfoundry:nav_mesh demo:n { sources [ demo:a ]" ++ agent ++ " links [ { kind \"swim\" from { x 0 y 0 z 0 } to { x 1 y 0 z 0 } } ] }", .says = "navigation mesh 'demo:n' has a link whose kind" },
        .{ .source = "\nfoundry:nav_area demo:n { cost 0 }", .says = "navigation area 'demo:n' has a cost" },
    };
    for (cases) |case| {
        var g = try Fixture.init();
        defer g.deinit();
        try g.write("nav.fdt", case.source);
        try testing.expectError(error.ContentInvalid, g.compileIt("demo:content"));
        try testing.expectEqual(@as(usize, 0), g.bytes.items.len);
        var buf: [2048]u8 = undefined;
        const text = try g.rendered(&buf);
        try testing.expect(std.mem.containsAtLeast(u8, text, 1, "nav.fdt:2:"));
        try testing.expect(std.mem.containsAtLeast(u8, text, 1, case.says));
    }
}

test "music records compile, and a playlist or stinger out of range is refused at its line" {
    var f = try Fixture.init();
    defer f.deinit();
    try f.write("music.fdt",
        \\foundry:music_playlist demo:calm { tracks [ demo:a demo:b ] order "shuffle" tempo 96 }
        \\foundry:music_stinger demo:sting { sound demo:a quantize "bar" }
    );
    try f.compileIt("demo:content");
    var reader = try f.open();
    defer reader.deinit();
    const view = recordNamed(&reader, "demo:calm").?;
    const playlist = try asset.music.decodePlaylist(reader.fieldsOf(view, reader.schemaFor(view.schema_id).?.*));
    try testing.expectEqual(@as(f32, 96), playlist.tempo);
    try testing.expectEqual(asset.music.Order.shuffle, playlist.order);

    const cases = [_]struct { source: []const u8, says: []const u8 }{
        .{ .source = "\nfoundry:music_playlist demo:calm { tracks [ demo:a ] tempo 500 }", .says = "music playlist 'demo:calm' has a tempo" },
        .{ .source = "\nfoundry:music_playlist demo:calm { tracks [ demo:a ] order \"random\" }", .says = "music playlist 'demo:calm' has an order" },
        .{ .source = "\nfoundry:music_stinger demo:sting { sound demo:a quantize \"soon\" }", .says = "music stinger 'demo:sting' has a quantize" },
        .{ .source = "\nfoundry:music_stinger demo:sting { sound demo:a duck 2 }", .says = "music stinger 'demo:sting' has a duck" },
    };
    // A fixture per case, because its diagnostics accumulate.
    for (cases) |case| {
        var g = try Fixture.init();
        defer g.deinit();
        try g.write("music.fdt", case.source);
        try testing.expectError(error.ContentInvalid, g.compileIt("demo:content"));
        try testing.expectEqual(@as(usize, 0), g.bytes.items.len);
        var buf: [2048]u8 = undefined;
        const text = try g.rendered(&buf);
        try testing.expect(std.mem.containsAtLeast(u8, text, 1, "music.fdt:2:"));
        try testing.expect(std.mem.containsAtLeast(u8, text, 1, case.says));
    }
}

test "a .cube compiles to a .flut a grade names, a tone names the grade, and the table loads" {
    var f = try Fixture.init();
    defer f.deinit();
    try f.write("luts/dusk.cube",
        \\TITLE "dusk"
        \\LUT_3D_SIZE 2
        \\0 0 0
        \\1 0 0
        \\0 1 0
        \\1 1 0
        \\0 0 1
        \\1 0 1
        \\0 1 1
        \\0.9 0.8 0.7
    );
    try f.write("tones.fdt",
        \\foundry:color_grade demo:grades.dusk { temperature 5200 slope { r 1.05 } lut demo:luts.dusk }
        \\foundry:tone demo:tones.dusk { curve "agx" exposure { mode "auto" ev100 8 min_ev100 2 max_ev100 14 } bloom { } grade demo:grades.dusk }
    );
    try f.compileIt("demo:content");
    const first = try testing.allocator.dupe(u8, f.bytes.items);
    defer testing.allocator.free(first);
    const bytes = try f.readGenerated("luts/dusk.flut");
    defer testing.allocator.free(bytes);

    {
        var package = try f.open();
        defer package.deinit();
        try testing.expect(recordNamed(&package, "demo:luts.dusk").?.schema_id.eql(asset.schemas.color_lut.id));
        const tone_view = recordNamed(&package, "demo:tones.dusk").?;
        const tone = try asset.tone.decodeTone(package.fieldsOf(tone_view, package.schemaFor(tone_view.schema_id).?.*));
        try testing.expectEqual(asset.tone.Curve.agx, tone.curve);
        try testing.expectEqual(core.ContentId.fromString("demo:grades.dusk"), tone.grade.?);
        const grade_view = recordNamed(&package, "demo:grades.dusk").?;
        const grade = try asset.tone.decodeGrade(package.fieldsOf(grade_view, package.schemaFor(grade_view.schema_id).?.*));
        try testing.expectEqual(core.ContentId.fromString("demo:luts.dusk"), grade.lut.?);
    }

    // Output depends on the source bytes alone.
    try f.compileIt("demo:content");
    try testing.expectEqualSlices(u8, first, f.bytes.items);

    // Loaded through the registry, as `render3d` will.
    var store = data.Store.init(testing.allocator, .default);
    defer store.deinit(testing.allocator);
    const package_handle = try store.add(testing.allocator, "demo:content", f.bytes.items, &f.registry, &f.diags);
    var assets = asset.Registry.init(testing.allocator, f.os, &store, .{});
    defer assets.deinit(testing.allocator);
    try assets.registerLoader(testing.allocator, asset.color_lut.colorLutLoader());
    try assets.mount(testing.allocator, package_handle, f.gen);
    const handle = try assets.acquire(testing.allocator, core.ContentId.fromString("demo:luts.dusk"));
    const lut = asset.color_lut.fromPayload(assets.payloadOf(handle).?);
    try testing.expectEqual(@as(u32, 2), lut.size);
    try testing.expectEqual([3]f32{ 1, 0, 1 }, lut.entry(1, 0, 1));
}

test "a .ttf compiles to a .ffnt whose ID its path derives, the same every time, and loads" {
    const gpa = testing.allocator;
    var f = try Fixture.init();
    defer f.deinit();
    const ttf = try asset.sfnt_fixture.build(gpa, asset.sfnt_fixture.basic());
    defer gpa.free(ttf);
    try f.write("fonts/body.ttf", ttf);
    try f.compileIt("demo:content");
    const first = try gpa.dupe(u8, f.bytes.items);
    defer gpa.free(first);
    const bytes = try f.readGenerated("fonts/body.ffnt");
    defer gpa.free(bytes);
    {
        var package = try f.open();
        defer package.deinit();
        try testing.expect(recordNamed(&package, "demo:fonts.body").?.schema_id.eql(asset.schemas.font.id));
    }
    try f.compileIt("demo:content");
    try testing.expectEqualSlices(u8, first, f.bytes.items);

    var store = data.Store.init(gpa, .default);
    defer store.deinit(gpa);
    const package_handle = try store.add(gpa, "demo:content", f.bytes.items, &f.registry, &f.diags);
    var assets = asset.Registry.init(gpa, f.os, &store, .{});
    defer assets.deinit(gpa);
    try assets.registerLoader(gpa, asset.font.fontLoader());
    try assets.mount(gpa, package_handle, f.gen);
    const handle = try assets.acquire(gpa, core.ContentId.fromString("demo:fonts.body"));
    const font = asset.font.fromPayload(assets.payloadOf(handle).?);
    try testing.expectEqual(@as(u16, 2), font.glyphFor('A'));
    try testing.expectEqual(@as(u16, 640), font.glyph(2).advance);
}

test "a malformed .ttf is refused by name, with its table and glyph" {
    const gpa = testing.allocator;
    const good = try asset.sfnt_fixture.build(gpa, asset.sfnt_fixture.basic());
    defer gpa.free(good);
    const cases = [_]struct { edit: enum { otto, composite }, says: []const u8 }{
        .{ .edit = .otto, .says = "fonts/bad.ttf: error: has PostScript (CFF) outlines" },
        .{ .edit = .composite, .says = "refers to itself or nests deeper than 8 (in its glyf table, glyph 4)" },
    };
    for (cases) |case| {
        var f = try Fixture.init();
        defer f.deinit();
        const bytes = try gpa.dupe(u8, good);
        defer gpa.free(bytes);
        switch (case.edit) {
            .otto => @memcpy(bytes[0..4], "OTTO"),
            .composite => {
                const at = asset.sfnt_fixture.tableRange(good, "glyf").offset + asset.sfnt_fixture.glyphOffset(good, 4);
                std.mem.writeInt(u16, bytes[at + 12 ..][0..2], 4, .big);
            },
        }
        try f.write("fonts/bad.ttf", bytes);
        try testing.expectError(error.ContentInvalid, f.compileIt("demo:content"));
        var buf: [1024]u8 = undefined;
        const text = try f.rendered(&buf);
        try testing.expect(std.mem.indexOf(u8, text, case.says) != null);
    }
}

test "a malformed .cube and a tone out of range are refused at their lines" {
    {
        var f = try Fixture.init();
        defer f.deinit();
        try f.write("luts/bad.cube", "LUT_3D_SIZE 2\nLUT_1D_SIZE 4\n");
        try testing.expectError(error.ContentInvalid, f.compileIt("demo:content"));
        var buf: [1024]u8 = undefined;
        const text = try f.rendered(&buf);
        try testing.expect(std.mem.indexOf(u8, text, "luts/bad.cube:2") != null);
        try testing.expect(std.mem.indexOf(u8, text, "is a 1D table") != null);
    }
    {
        var f = try Fixture.init();
        defer f.deinit();
        try f.write("tones.fdt", "foundry:tone demo:tones.bad { bloom { strength 2 } }\n");
        try testing.expectError(error.ContentInvalid, f.compileIt("demo:content"));
        var buf: [1024]u8 = undefined;
        const text = try f.rendered(&buf);
        try testing.expect(std.mem.indexOf(u8, text, "tone 'demo:tones.bad' has a bloom strength") != null);
    }
}

test "a malformed ui layout is refused at its line, naming the node and what is wrong" {
    {
        var f = try Fixture.init();
        defer f.deinit();
        try f.write("layouts.fdt",
            \\# the options screen
            \\foundry:ui_layout demo:layouts.options {
            \\    root "panel"
            \\    nodes [ { name "panel" kind "stack" } { name "back" parent "panel" kind "button" padding 4 } ]
            \\}
            \\
        );
        try testing.expectError(error.ContentInvalid, f.compileIt("demo:content"));
        var buf: [1024]u8 = undefined;
        const text = try f.rendered(&buf);
        try testing.expect(std.mem.indexOf(u8, text, "layouts.fdt:2") != null);
        try testing.expect(std.mem.indexOf(u8, text, "ui layout 'demo:layouts.options' has a field on a node whose kind takes none (node 'back', field 'padding')") != null);
    }
    {
        // And a sound one compiles, beside nothing else the engine declares.
        var f = try Fixture.init();
        defer f.deinit();
        try f.write("layouts.fdt",
            \\foundry:ui_layout demo:layouts.options { root "panel" focus "back" nodes [ { name "panel" kind "stack" } { name "back" parent "panel" kind "button" text "@back" } ] }
            \\
        );
        try f.compileIt("demo:content");
    }
}

test "a layout's #key naming a message with arguments is refused at the layout's line" {
    const table =
        \\foundry:string_table demo:strings.en {
        \\    domain demo:strings locale "en" base true
        \\    messages [ { key "menu.play" text "Play" } { key "hud.lit" text "{n, number} lit" } ]
        \\}
        \\
    ;
    {
        var f = try Fixture.init();
        defer f.deinit();
        try f.write("strings.fdt", table);
        try f.write("layouts.fdt",
            \\# the menu
            \\foundry:ui_layout demo:layouts.menu {
            \\    root "panel" strings demo:strings
            \\    nodes [ { name "panel" kind "stack" } { name "lit" parent "panel" kind "label" text "#hud.lit" } ]
            \\}
            \\
        );
        try testing.expectError(error.ContentInvalid, f.compileIt("demo:content"));
        var buf: [1024]u8 = undefined;
        const text = try f.rendered(&buf);
        try testing.expect(std.mem.indexOf(u8, text, "layouts.fdt:2") != null);
        try testing.expect(std.mem.indexOf(u8, text, "ui layout 'demo:layouts.menu' names #hud.lit (node 'lit', field 'text'), whose message takes arguments") != null);
    }
    {
        // A key without arguments compiles, and so does one no base in view has: that is
        // counted where it resolves.
        var f = try Fixture.init();
        defer f.deinit();
        try f.write("strings.fdt", table);
        try f.write("layouts.fdt",
            \\foundry:ui_layout demo:layouts.menu {
            \\    root "panel" strings demo:strings
            \\    nodes [ { name "panel" kind "stack" } { name "play" parent "panel" kind "button" text "#menu.play" tooltip "#menu.unwritten" } ]
            \\}
            \\
        );
        try f.compileIt("demo:content");
    }
    {
        // A key with no strings domain is the checker's refusal, at its line.
        var f = try Fixture.init();
        defer f.deinit();
        try f.write("layouts.fdt",
            \\
            \\foundry:ui_layout demo:layouts.menu { root "panel" nodes [ { name "panel" kind "stack" } { name "play" parent "panel" kind "button" text "#menu.play" } ] }
            \\
        );
        try testing.expectError(error.ContentInvalid, f.compileIt("demo:content"));
        var buf: [1024]u8 = undefined;
        const text = try f.rendered(&buf);
        try testing.expect(std.mem.indexOf(u8, text, "layouts.fdt:2") != null);
        try testing.expect(std.mem.indexOf(u8, text, "has a #key but names no strings domain (node 'play', field 'text')") != null);
    }
}

/// Each refusal of `game-ui.md` §9.2, as a mod could write it, and the phrase that names it.
const layout_refusals = [_]struct { nodes: []const u8, head: []const u8 = "root \"panel\"", says: []const u8 }{
    .{ .nodes = "{ name \"panel\" kind \"stack\" } { name \"panel\" parent \"panel\" kind \"label\" }", .says = "names two nodes alike (node 'panel')" },
    .{ .nodes = "{ name \"panel\" kind \"stack\" } { name \"\" parent \"panel\" kind \"label\" }", .says = "has a node with an empty name" },
    .{ .nodes = "{ name \"panel\" kind \"stack\" } { name \"a\" parent \"b\" kind \"label\" } { name \"b\" parent \"panel\" kind \"stack\" }", .says = "has a node whose parent is defined after it (node 'a', field 'parent')" },
    .{ .nodes = "{ name \"panel\" kind \"stack\" } { name \"a\" parent \"gone\" kind \"label\" }", .says = "has a node whose parent is no node (node 'a', field 'parent')" },
    .{ .nodes = "{ name \"panel\" kind \"stack\" } { name \"a\" parent \"panel\" kind \"window\" }", .says = "has a node whose kind is not one a layout knows (node 'a', field 'kind')" },
    .{ .nodes = "{ name \"panel\" kind \"stack\" } { name \"a\" parent \"panel\" kind \"button\" gap 2 }", .says = "has a field on a node whose kind takes none (node 'a', field 'gap')" },
    .{ .nodes = "{ name \"panel\" kind \"stack\" } { name \"a\" parent \"panel\" kind \"label\" } { name \"b\" parent \"a\" kind \"label\" }", .says = "has a child under a node that holds none (node 'b', field 'parent')" },
    .{ .nodes = "{ name \"panel\" kind \"stack\" } { name \"s\" parent \"panel\" kind \"scroll\" }", .says = "has a scroll or repeat without exactly one child (node 's')" },
    .{ .head = "root \"nothing\"", .nodes = "{ name \"panel\" kind \"stack\" }", .says = "has a root that names no node" },
    .{ .head = "root \"panel\" focus \"nothing\"", .nodes = "{ name \"panel\" kind \"stack\" }", .says = "has a focus that names no node" },
    .{ .nodes = "{ name \"panel\" kind \"stack\" } { name \"a\" parent \"panel\" kind \"spacer\" width -4 }", .says = "has a size, padding or gap that is negative or not finite (node 'a', field 'width')" },
    .{ .nodes = "{ name \"panel\" kind \"stack\" } { name \"a\" parent \"panel\" kind \"spacer\" min_width 9 max_width 3 }", .says = "has a min_width above its max_width (node 'a', field 'min_width')" },
};

test "fpack names every refusal of §9.2 at the layout's line" {
    for (layout_refusals) |case| {
        var f = try Fixture.init();
        defer f.deinit();
        const source = try std.mem.concat(testing.allocator, u8, &.{ "\nfoundry:ui_layout demo:layout { ", case.head, " nodes [ ", case.nodes, " ] }\n" });
        defer testing.allocator.free(source);
        try f.write("layouts.fdt", source);
        try testing.expectError(error.ContentInvalid, f.compileIt("demo:content"));
        var buf: [2048]u8 = undefined;
        const text = try f.rendered(&buf);
        try testing.expect(std.mem.indexOf(u8, text, "layouts.fdt:2") != null);
        testing.expect(std.mem.indexOf(u8, text, case.says) != null) catch |err| {
            std.debug.print("wanted '{s}' in '{s}'\n", .{ case.says, text });
            return err;
        };
    }
}

test "a malformed text grid is reported at its line and renders" {
    var f = try Fixture.init();
    defer f.deinit();
    try f.write("grids/bad.grid", "1 1\n1\n");
    try testing.expectError(error.ContentInvalid, f.compileIt("demo:content"));
    var buf: [1024]u8 = undefined;
    const text = try f.rendered(&buf);
    try testing.expect(std.mem.indexOf(u8, text, "grids/bad.grid:2") != null);
}
