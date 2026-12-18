//! `Strings`: every language and string table in the merged store, and the chain a choice of
//! language makes of them (`docs/design/localization.md` §3.3–§3.4, §5.2, §6.3).
//!
//! Built from the store, not a package, so a mod's table replaces the game's whole (§3.4) and
//! a mod's new language is simply one more table in a domain.
//!
//! **Content is untrusted, and nothing here fails a load.** Each problem is a warning:
//! - a record wrong in a way `schemas.zig` names is left out whole;
//! - a message whose syntax is refused is left out, and its table keeps the others (§5.1);
//! - a translation's message using an argument its base's lacks is left out, since the game
//!   would never supply it. One that leaves an argument unsaid is kept;
//! - a second table for one domain and language, a second base for one domain, and a second
//!   locale for one tag are left out, the first in load order kept;
//! - past a bound, the records last in content-ID order are left out (I9).
//!
//! **Lookup** (§3.3) walks one domain's tables in the chain's order: the chosen tag, its
//! parents, the language alone, then the domain's base. A key the base lacks too is
//! *missing*, written `⟦domain/key⟧` and counted; a key the chosen language's own table lacks
//! is *fallen back*, counted apart and never an error. A message is formatted with the
//! language of the table it came from, its plural rules and its number symbols, since its
//! cases are written for that language.
//!
//! **The pseudo-locale** `qps-ploc` is never a table: choosing it formats each domain's base
//! through `message.zig`'s transform.
//!
//! Every string here borrows the store's packages, so a `Strings` is valid while its store is
//! and is built again for each content generation.

const std = @import("std");
const core = @import("core");
const data = @import("data");
const message = @import("message.zig");
const number = @import("number.zig");
const plural = @import("plural.zig");
const schemas = @import("schemas.zig");
const tag_mod = @import("tag.zig");

const Allocator = std.mem.Allocator;
const ContentId = core.ContentId;
const Writer = std.Io.Writer;
const Locale = schemas.Locale;

/// Bounds.
pub const max_locales: usize = 64;
pub const max_tables: usize = 256;
pub const max_domains: usize = 64;
/// The most languages a chain holds before the base.
pub const max_chain: usize = 8;
/// Warnings kept. More are counted, not kept, so hostile content cannot make a load print
/// without end.
pub const max_warnings: usize = 64;

/// The tag that chooses the pseudo-locale (§6.3).
pub const pseudo_tag = "qps-ploc";

/// A domain, by its spelling: the content ID tables share, and the text a missing key shows.
pub const Domain = struct {
    id: ContentId,
    name: []const u8,

    pub fn of(name: []const u8) Domain {
        return .{ .id = .fromString(name), .name = name };
    }
};

/// Why a record, or one message of a table, is not used as written.
pub const Problem = schemas.DecodeError || error{
    /// A second locale with one tag.
    DuplicateLocale,
    /// A second table for one domain and language.
    DuplicateTable,
    /// A second base table for one domain.
    DuplicateBase,
    /// A translation's message uses an argument its base's does not.
    ForeignArgument,
    LocalesFull,
    TablesFull,
    DomainsFull,
};

pub fn describe(problem: Problem) []const u8 {
    return switch (problem) {
        error.DuplicateLocale => "has the tag of a locale earlier in load order; the first is kept",
        error.DuplicateTable => "has the domain and locale of a table earlier in load order; the first is kept",
        error.DuplicateBase => "is a second base for its domain; the first in load order is kept",
        error.ForeignArgument => "has a message using an argument its base's message lacks; the message is left out",
        error.LocalesFull => "is past the 64 locales the engine holds",
        error.TablesFull => "is past the 256 string tables the engine holds",
        error.DomainsFull => "is past the 64 domains the engine holds",
        else => |e| schemas.describe(@errorCast(e)),
    };
}

pub const Warning = struct {
    record: ContentId,
    problem: Problem,
    /// The message's index in its table, when the problem is one message's.
    message: ?u16 = null,
};

/// One domain's counts.
pub const DomainReport = struct {
    id: ContentId,
    /// Keys in the domain's base.
    keys: u32 = 0,
    /// Base keys the chosen language's own table lacks, so drawn from further down the chain.
    fallen_back: u32 = 0,
    /// Lookups of keys found nowhere, since the language was chosen.
    missing: u32 = 0,
};

pub const Report = struct {
    domains: []const DomainReport,
    /// Every domain's `missing`, summed. A scripted run fails on any.
    missing: u32,
    fallen_back: u32,
    /// Arguments missing or of the wrong kind, written as `⟦name⟧`.
    arguments: u32,
    warnings: []const Warning,
    warnings_dropped: u32,
};

/// The languages a choice resolves to, in fallback order, before each domain's base.
pub const Chain = struct {
    /// Indices into `Strings.locales`.
    buffer: [max_chain]u16 = undefined,
    len: u8 = 0,
    pseudo: bool = false,

    pub fn slice(self: *const Chain) []const u16 {
        return self.buffer[0..self.len];
    }

    /// The chain for the first tag in `preferred` that an installed locale matches (§3.3): the
    /// exact tag and each installed parent, then the language alone. With no match, an empty
    /// chain: every domain's base. `qps-ploc` chooses the pseudo-locale.
    pub fn negotiate(strings: *const Strings, preferred: []const []const u8) Chain {
        for (preferred) |wanted| {
            if (tag_mod.eql(wanted, pseudo_tag)) return .{ .pseudo = true };
            var chain: Chain = .{};
            var at = strings.localeIndex(wanted);
            while (at) |index| {
                if (chain.has(index) or chain.len == max_chain) break;
                chain.push(index);
                const parent = strings.locales[index].parent orelse break;
                at = strings.localeIndex(parent);
            }
            if (strings.localeIndex(tag_mod.language(wanted))) |lang| {
                if (!chain.has(lang) and chain.len < max_chain) chain.push(lang);
            }
            if (chain.len > 0) return chain;
        }
        return .{};
    }

    fn has(self: *const Chain, index: u16) bool {
        return std.mem.indexOfScalar(u16, self.slice(), index) != null;
    }

    fn push(self: *Chain, index: u16) void {
        self.buffer[self.len] = index;
        self.len += 1;
    }
};

const Message = struct {
    key: []const u8,
    text: []const u8,
};

const Table = struct {
    id: ContentId,
    domain: u16,
    tag: []const u8,
    /// Its language's index in `Strings.locales`, or null when none is installed: formatted
    /// then with `root`, no plural rules and `.` and `,`.
    locale: ?u16,
    base: bool,
    /// A range of `Strings.messages`, sorted by key.
    first: u32,
    count: u32,

    fn find(self: *const Table, messages: []const Message, key: []const u8) ?*const Message {
        const range = messages[self.first..][0..self.count];
        const i = std.sort.binarySearch(Message, range, key, orderKey) orelse return null;
        return &range[i];
    }
};

fn orderKey(key: []const u8, m: Message) std.math.Order {
    return std.mem.order(u8, key, m.key);
}

/// The language a table not matching an installed locale is formatted in.
pub const root: Locale = .{ .tag = "und", .name = "und", .decimal = ".", .group = "," };

pub fn symbolsOf(locale: *const Locale) number.Symbols {
    return .{ .decimal = locale.decimal, .group = locale.group, .group_size = locale.group_size, .group_min = locale.group_min };
}

pub const Strings = struct {
    /// Installed languages, in tag order (ignoring case).
    locales: []Locale = &.{},
    tables: []Table = &.{},
    messages: []Message = &.{},
    /// In content-ID order, with each domain's base table and counts.
    domain_bases: []?u16 = &.{},
    reports: []DomainReport = &.{},
    /// For each domain, `max_chain + 1` slots of the tables it resolves to.
    resolved: []u16 = &.{},
    resolved_len: []u8 = &.{},
    warnings: []Warning = &.{},
    warnings_dropped: u32 = 0,
    chain: Chain = .{},
    /// Arguments written as `⟦name⟧` since the language was chosen.
    arguments: u32 = 0,
    /// Bumped by each `choose`, so a caller holding resolved words knows to resolve again.
    generation: u32 = 0,

    pub const empty: Strings = .{};

    /// Builds from every `foundry:locale` and `foundry:string_table` in `store`, with the empty
    /// chain chosen. Fails only for memory.
    pub fn build(gpa: Allocator, store: *const data.Store) Allocator.Error!Strings {
        var notes: Notes = .{};
        errdefer notes.list.deinit(gpa);

        // Languages, first in load order kept for a tag, then bounded by content ID.
        var locales: std.ArrayList(Named(Locale)) = .empty;
        defer locales.deinit(gpa);
        var it = store.iterate(schemas.schema.id);
        while (it.next()) |record| {
            var fault: schemas.Fault = .{};
            const value = schemas.decode(record.fields, &fault) catch |err| {
                try notes.add(gpa, .{ .record = record.id, .problem = err });
                continue;
            };
            const duplicate = for (locales.items) |seen| {
                if (tag_mod.eql(seen.value.tag, value.tag)) break true;
            } else false;
            if (duplicate) {
                try notes.add(gpa, .{ .record = record.id, .problem = error.DuplicateLocale });
                continue;
            }
            try locales.append(gpa, .{ .id = record.id, .value = value });
        }
        try bound(Locale, gpa, &locales, max_locales, error.LocalesFull, &notes);
        // Tags and (domain, tag) pairs are unique by now, so an unstable sort decides nothing.
        std.mem.sortUnstable(Named(Locale), locales.items, {}, struct {
            fn lessThan(_: void, a: Named(Locale), b: Named(Locale)) bool {
                return std.ascii.lessThanIgnoreCase(a.value.tag, b.value.tag);
            }
        }.lessThan);

        // Tables, first in load order kept for a domain and language, and for a domain's base.
        var tables: std.ArrayList(Named(schemas.Table)) = .empty;
        defer tables.deinit(gpa);
        it = store.iterate(schemas.table_schema.id);
        while (it.next()) |record| {
            var fault: schemas.Fault = .{};
            const value = schemas.decodeTable(record.fields, &fault) catch |err| {
                try notes.add(gpa, .{ .record = record.id, .problem = err, .message = fault.index });
                continue;
            };
            const problem: ?Problem = for (tables.items) |seen| {
                if (!seen.value.domain.eql(value.domain)) continue;
                if (tag_mod.eql(seen.value.locale, value.locale)) break error.DuplicateTable;
                if (seen.value.base and value.base) break error.DuplicateBase;
            } else null;
            if (problem) |p| {
                try notes.add(gpa, .{ .record = record.id, .problem = p });
                continue;
            }
            try tables.append(gpa, .{ .id = record.id, .value = value });
        }
        try bound(schemas.Table, gpa, &tables, max_tables, error.TablesFull, &notes);

        // Domains, in content-ID order, bounded.
        var domain_ids: std.ArrayList(ContentId) = .empty;
        defer domain_ids.deinit(gpa);
        for (tables.items) |t| {
            for (domain_ids.items) |d| {
                if (d.eql(t.value.domain)) break;
            } else try domain_ids.append(gpa, t.value.domain);
        }
        std.mem.sort(ContentId, domain_ids.items, {}, idLessThan);
        if (domain_ids.items.len > max_domains) {
            var kept: usize = 0;
            for (tables.items) |t| {
                if (domainIndex(domain_ids.items[0..max_domains], t.value.domain) != null) {
                    tables.items[kept] = t;
                    kept += 1;
                } else try notes.add(gpa, .{ .record = t.id, .problem = error.DomainsFull });
            }
            tables.shrinkRetainingCapacity(kept);
            domain_ids.shrinkRetainingCapacity(max_domains);
        }
        // Tables by domain, then tag, so a domain's are together and their order is the content's.
        std.mem.sortUnstable(Named(schemas.Table), tables.items, domain_ids.items, struct {
            fn lessThan(ids: []const ContentId, a: Named(schemas.Table), b: Named(schemas.Table)) bool {
                const da = domainIndex(ids, a.value.domain).?;
                const db = domainIndex(ids, b.value.domain).?;
                if (da != db) return da < db;
                return std.ascii.lessThanIgnoreCase(a.value.locale, b.value.locale);
            }
        }.lessThan);

        var out: Strings = .{};
        errdefer out.deinit(gpa);
        out.locales = try gpa.alloc(Locale, locales.items.len);
        for (locales.items, out.locales) |named, *slot| slot.* = named.value;
        out.domain_bases = try gpa.alloc(?u16, domain_ids.items.len);
        @memset(out.domain_bases, null);
        out.reports = try gpa.alloc(DomainReport, domain_ids.items.len);
        for (domain_ids.items, out.reports) |id, *r| r.* = .{ .id = id };
        out.resolved = try gpa.alloc(u16, domain_ids.items.len * (max_chain + 1));
        out.resolved_len = try gpa.alloc(u8, domain_ids.items.len);
        out.tables = try gpa.alloc(Table, tables.items.len);

        // Messages. Bases first, so a translation's arguments are checked against its base's.
        var messages: std.ArrayList(Message) = .empty;
        defer messages.deinit(gpa);
        for (tables.items, out.tables, 0..) |named, *slot, i| {
            const domain: u16 = @intCast(domainIndex(domain_ids.items, named.value.domain).?);
            slot.* = .{
                .id = named.id,
                .domain = domain,
                .tag = named.value.locale,
                .locale = out.localeIndex(named.value.locale),
                .base = named.value.base,
                .first = 0,
                .count = 0,
            };
            if (named.value.base) out.domain_bases[domain] = @intCast(i);
        }
        for ([_]bool{ true, false }) |bases| {
            for (tables.items, out.tables) |named, *slot| {
                if (slot.base != bases) continue;
                slot.first = @intCast(messages.items.len);
                const base = if (bases) null else if (out.domain_bases[slot.domain]) |b| &out.tables[b] else null;
                for (0..named.value.len()) |m| {
                    const index: u16 = @intCast(m);
                    var fault: schemas.Fault = .{};
                    var names: message.Names = .{};
                    schemas.checkMessage(named.value, index, &names, &fault) catch |err| {
                        try notes.add(gpa, .{ .record = named.id, .problem = err, .message = index });
                        continue;
                    };
                    const entry = named.value.at(index);
                    if (base) |b| if (b.find(messages.items, entry.key)) |theirs| {
                        if (!subset(&names, theirs.text)) {
                            try notes.add(gpa, .{ .record = named.id, .problem = error.ForeignArgument, .message = index });
                            continue;
                        }
                    };
                    try messages.append(gpa, .{ .key = entry.key, .text = entry.text });
                }
                slot.count = @as(u32, @intCast(messages.items.len)) - slot.first;
                std.mem.sort(Message, messages.items[slot.first..][0..slot.count], {}, struct {
                    fn lessThan(_: void, a: Message, b: Message) bool {
                        return std.mem.lessThan(u8, a.key, b.key);
                    }
                }.lessThan);
            }
        }
        out.messages = try messages.toOwnedSlice(gpa);
        out.warnings = try notes.list.toOwnedSlice(gpa);
        out.warnings_dropped = notes.dropped;
        out.choose(.{});
        out.generation = 0;
        return out;
    }

    pub fn deinit(self: *Strings, gpa: Allocator) void {
        gpa.free(self.locales);
        gpa.free(self.tables);
        gpa.free(self.messages);
        gpa.free(self.domain_bases);
        gpa.free(self.reports);
        gpa.free(self.resolved);
        gpa.free(self.resolved_len);
        gpa.free(self.warnings);
        self.* = .{};
    }

    /// The installed locale with `tag`, ignoring case.
    pub fn localeIndex(self: *const Strings, tag: []const u8) ?u16 {
        for (self.locales, 0..) |*l, i| if (tag_mod.eql(l.tag, tag)) return @intCast(i);
        return null;
    }

    /// The chosen language, or null for none (every base, or the pseudo-locale).
    pub fn chosen(self: *const Strings) ?*const Locale {
        if (self.chain.len == 0) return null;
        return &self.locales[self.chain.buffer[0]];
    }

    /// Makes `chain` the one lookups walk, resets the counts, and bumps `generation`.
    pub fn choose(self: *Strings, chain: Chain) void {
        self.chain = chain;
        self.arguments = 0;
        self.generation +%= 1;
        for (self.reports, 0..) |*r, d| {
            const slots = self.resolved[d * (max_chain + 1) ..][0 .. max_chain + 1];
            var len: u8 = 0;
            for (chain.slice()) |locale| {
                const tag = self.locales[locale].tag;
                for (self.tables, 0..) |*t, ti| {
                    if (t.domain != d or !tag_mod.eql(t.tag, tag)) continue;
                    if (std.mem.indexOfScalar(u16, slots[0..len], @intCast(ti)) == null) {
                        slots[len] = @intCast(ti);
                        len += 1;
                    }
                }
            }
            const base = self.domain_bases[d];
            if (base) |b| if (std.mem.indexOfScalar(u16, slots[0..len], b) == null) {
                slots[len] = b;
                len += 1;
            };
            self.resolved_len[d] = len;

            r.* = .{ .id = r.id };
            const b = base orelse continue;
            const base_table = &self.tables[b];
            r.keys = base_table.count;
            if (chain.len == 0) continue;
            const own = self.tableFor(@intCast(d), self.locales[chain.buffer[0]].tag);
            if (own == b) continue;
            for (self.messages[base_table.first..][0..base_table.count]) |m| {
                const has = if (own) |o| self.tables[o].find(self.messages, m.key) != null else false;
                if (!has) r.fallen_back += 1;
            }
        }
    }

    fn tableFor(self: *const Strings, domain: u16, tag: []const u8) ?u16 {
        for (self.tables, 0..) |*t, i| if (t.domain == domain and tag_mod.eql(t.tag, tag)) return @intCast(i);
        return null;
    }

    pub const Found = struct {
        text: []const u8,
        locale: *const Locale,
    };

    /// The message for `key` in `domain`, by the chosen chain, or null when it is missing
    /// (counted in the report).
    pub fn find(self: *Strings, domain: Domain, key: []const u8) ?Found {
        const d = self.domainOf(domain.id) orelse return null;
        const slots = self.resolved[d * (max_chain + 1) ..][0..self.resolved_len[d]];
        for (slots) |ti| {
            const table = &self.tables[ti];
            const m = table.find(self.messages, key) orelse continue;
            return .{ .text = m.text, .locale = if (table.locale) |l| &self.locales[l] else &root };
        }
        self.reports[d].missing +|= 1;
        return null;
    }

    /// Writes the message for `key`, formatted with `args`. A missing key is written
    /// `⟦domain/key⟧`; a missing argument `⟦name⟧`; both are counted.
    pub fn format(self: *Strings, writer: *Writer, domain: Domain, key: []const u8, args: []const message.Arg) Writer.Error!void {
        const found = self.find(domain, key) orelse {
            return writer.print("\u{27e6}{s}/{s}\u{27e7}", .{ domain.name, key });
        };
        _ = try self.formatFound(writer, found, args);
    }

    /// Writes a message `find` returned, formatted with `args` in its own table's language;
    /// arguments missing or of the wrong kind are written `⟦name⟧` and counted. For a caller
    /// that writes a missing key its own way, as a layout does (`localization.md` §8). Returns
    /// how many arguments were written that way.
    pub fn formatFound(self: *Strings, writer: *Writer, found: Found, args: []const message.Arg) Writer.Error!u32 {
        var ctx: message.Context = .{
            .symbols = symbolsOf(found.locale),
            .cardinal = &found.locale.cardinal,
            .ordinal = &found.locale.ordinal,
            .args = args,
            .pseudo = self.chain.pseudo,
        };
        try message.format(writer, found.text, &ctx);
        self.arguments +|= ctx.problems;
        return ctx.problems;
    }

    pub fn report(self: *const Strings) Report {
        var missing: u32 = 0;
        var fallen_back: u32 = 0;
        for (self.reports) |r| {
            missing +|= r.missing;
            fallen_back +|= r.fallen_back;
        }
        return .{
            .domains = self.reports,
            .missing = missing,
            .fallen_back = fallen_back,
            .arguments = self.arguments,
            .warnings = self.warnings,
            .warnings_dropped = self.warnings_dropped,
        };
    }

    /// A domain's index; the reports hold the domains in content-ID order.
    fn domainOf(self: *const Strings, id: ContentId) ?usize {
        return domainIndex(self.reports, id);
    }
};

fn domainIndex(ids: anytype, id: ContentId) ?usize {
    for (ids, 0..) |d, i| if (idOf(d).eql(id)) return i;
    return null;
}

fn idOf(entry: anytype) ContentId {
    return if (@TypeOf(entry) == ContentId) entry else entry.id;
}

fn idLessThan(_: void, a: ContentId, b: ContentId) bool {
    return a.hash < b.hash;
}

/// Whether every argument in `names` is one `base_text` uses too.
fn subset(names: *const message.Names, base_text: []const u8) bool {
    var theirs: message.Names = .{};
    var offset: usize = 0;
    message.check(base_text, &theirs, &offset) catch return false;
    for (names.slice()) |n| if (!theirs.has(n)) return false;
    return true;
}

fn Named(comptime T: type) type {
    return struct { id: ContentId, value: T };
}

/// Keeps the first `max` of `list` in content-ID order and warns for the rest, leaving the
/// survivors in their load order.
fn bound(comptime T: type, gpa: Allocator, list: *std.ArrayList(Named(T)), max: usize, problem: Problem, notes: *Notes) Allocator.Error!void {
    if (list.items.len <= max) return;
    const ids = try gpa.alloc(ContentId, list.items.len);
    defer gpa.free(ids);
    for (list.items, ids) |n, *id| id.* = n.id;
    std.mem.sort(ContentId, ids, {}, idLessThan);
    const cutoff = ids[max - 1].hash;
    var kept: usize = 0;
    for (list.items) |n| {
        if (n.id.hash <= cutoff) {
            list.items[kept] = n;
            kept += 1;
        } else try notes.add(gpa, .{ .record = n.id, .problem = problem });
    }
    list.shrinkRetainingCapacity(kept);
}

const Notes = struct {
    list: std.ArrayList(Warning) = .empty,
    dropped: u32 = 0,

    fn add(self: *Notes, gpa: Allocator, warning: Warning) Allocator.Error!void {
        if (self.list.items.len == max_warnings) {
            self.dropped +|= 1;
            return;
        }
        try self.list.append(gpa, warning);
    }
};

// -- tests -------------------------------------------------------------------------

const testing = std.testing;
const t_gpa = testing.allocator;

/// Packages compiled from text, merged into one store in the order given.
const Fixture = struct {
    registry: data.Registry,
    diags: data.Diagnostics,
    store: data.Store,
    bytes: [4]std.ArrayList(u8) = @splat(.empty),
    count: usize = 0,

    fn init() Fixture {
        var f: Fixture = .{ .registry = .init(t_gpa, .default), .diags = .init(t_gpa, .default), .store = .init(t_gpa, .default) };
        schemas.registerAll(t_gpa, &f.registry) catch unreachable;
        return f;
    }

    fn deinit(self: *Fixture) void {
        self.store.deinit(t_gpa);
        for (&self.bytes) |*b| b.deinit(t_gpa);
        self.diags.deinit(t_gpa);
        self.registry.deinit(t_gpa);
    }

    fn add(self: *Fixture, namespace: []const u8, text: []const u8) !void {
        var doc = try data.parser.parse(t_gpa, "strings.fdt", text, .{ .namespace = namespace }, &self.diags);
        defer doc.deinit(t_gpa);
        var name_buf: [64]u8 = undefined;
        var package = try data.check.Package.init(t_gpa, try std.fmt.bufPrint(&name_buf, "{s}:content", .{namespace}), 1, .default);
        defer package.deinit(t_gpa);
        try package.addDocument(t_gpa, &doc, &self.registry, &self.diags);
        const out = &self.bytes[self.count];
        self.count += 1;
        try data.fpk.write(t_gpa, &package, &self.registry, out);
        _ = try self.store.add(t_gpa, "strings.fpk", out.items, &self.registry, &self.diags);
    }
};

const languages =
    \\foundry:locale game:locale.en {
    \\    tag "en" name "English" decimal "." group ","
    \\    plural [ { category "one" rule "i = 1 and v = 0" } ]
    \\}
    \\foundry:locale game:locale.pl {
    \\    tag "pl" name "Polski" decimal "," group "\u{a0}" group_min 2
    \\    plural [
    \\        { category "one" rule "i = 1 and v = 0" }
    \\        { category "few" rule "v = 0 and i % 10 = 2..4 and i % 100 != 12..14" }
    \\        { category "many" rule "v = 0 and i != 1 and i % 10 = 0..1 or v = 0 and i % 10 = 5..9 or v = 0 and i % 100 = 12..14" }
    \\    ]
    \\}
    \\foundry:locale game:locale.pt { tag "pt" name "Português" decimal "," group "." }
    \\foundry:locale game:locale.pt_br { tag "pt-BR" name "Português (Brasil)" decimal "," group "." parent "pt" }
    \\
;

const game_tables_but_brazil =
    \\foundry:string_table game:strings.en {
    \\    domain game:strings locale "en" base true
    \\    messages [
    \\        { key "menu.play" text "Play" }
    \\        { key "menu.quit" text "Quit" }
    \\        { key "menu.options" text "Options" }
    \\        { key "hud.beacons" text "{lit, plural, one {# of {total} beacon lit} other {# of {total} beacons lit}}" }
    \\        { key "hud.volume" text "Volume {v, percent}" }
    \\    ]
    \\}
    \\foundry:string_table game:strings.pl {
    \\    domain game:strings locale "pl"
    \\    messages [
    \\        { key "menu.play" text "Graj" }
    \\        { key "menu.quit" text "Wyjdź" }
    \\        { key "hud.beacons" text "{lit, plural, one {# z {total} latarni} few {# z {total} latarnie} other {# z {total} latarni}}" }
    \\        { key "hud.volume" text "Głośność {v, number}" }
    \\    ]
    \\}
    \\foundry:string_table game:strings.pt { domain game:strings locale "pt" messages [ { key "menu.play" text "Jogar" } { key "menu.quit" text "Sair" } ] }
    \\
;
const game_tables = game_tables_but_brazil ++
    \\foundry:string_table game:strings.pt_br { domain game:strings locale "pt-BR" messages [ { key "menu.play" text "Jogar!" } ] }
    \\
;

const game: Domain = .of("game:strings");

fn formatted(strings: *Strings, buf: []u8, domain: Domain, key: []const u8, args: []const message.Arg) ![]const u8 {
    var w: Writer = .fixed(buf);
    try strings.format(&w, domain, key, args);
    return w.buffered();
}

fn choose(strings: *Strings, tags: []const []const u8) void {
    strings.choose(.negotiate(strings, tags));
}

test "lookup falls back from the exact tag through its parents and its language to the base" {
    var f = Fixture.init();
    defer f.deinit();
    try f.add("game", languages ++ game_tables);
    var strings = try Strings.build(t_gpa, &f.store);
    defer strings.deinit(t_gpa);
    try testing.expectEqual(@as(usize, 0), strings.warnings.len);
    try testing.expectEqual(@as(usize, 4), strings.locales.len);
    // In tag order.
    try testing.expectEqualStrings("en", strings.locales[0].tag);
    try testing.expectEqualStrings("pt-BR", strings.locales[3].tag);

    var buf: [128]u8 = undefined;
    // No choice: the base.
    try testing.expectEqualStrings("Play", try formatted(&strings, &buf, game, "menu.play", &.{}));

    choose(&strings, &.{"pt-BR"});
    try testing.expectEqualStrings("Jogar!", try formatted(&strings, &buf, game, "menu.play", &.{}));
    try testing.expectEqualStrings("Sair", try formatted(&strings, &buf, game, "menu.quit", &.{}));
    try testing.expectEqualStrings("Options", try formatted(&strings, &buf, game, "menu.options", &.{}));
    // pt-BR's own table has one of the base's five keys.
    try testing.expectEqual(@as(u32, 4), strings.report().fallen_back);
    try testing.expectEqual(@as(u32, 5), strings.report().domains[0].keys);

    // A region with no record of its own reaches its language.
    choose(&strings, &.{"pl-PL"});
    try testing.expectEqualStrings("Graj", try formatted(&strings, &buf, game, "menu.play", &.{}));
    try testing.expectEqualStrings("pl", strings.chosen().?.tag);

    // The first installed match in the list wins; none at all is the base.
    choose(&strings, &.{ "ka", "fr-CA", "PL" });
    try testing.expectEqualStrings("pl", strings.chosen().?.tag);
    choose(&strings, &.{ "ka", "de" });
    try testing.expect(strings.chosen() == null);
    try testing.expectEqualStrings("Quit", try formatted(&strings, &buf, game, "menu.quit", &.{}));
    try testing.expectEqual(@as(u32, 0), strings.report().fallen_back);
}

test "a missing key is written as itself and counted apart from fallen-back keys" {
    var f = Fixture.init();
    defer f.deinit();
    try f.add("game", languages ++ game_tables);
    var strings = try Strings.build(t_gpa, &f.store);
    defer strings.deinit(t_gpa);
    choose(&strings, &.{"pl"});
    const generation = strings.generation;

    var buf: [128]u8 = undefined;
    try testing.expectEqualStrings("Options", try formatted(&strings, &buf, game, "menu.options", &.{}));
    try testing.expectEqualStrings("\u{27e6}game:strings/menu.credits\u{27e7}", try formatted(&strings, &buf, game, "menu.credits", &.{}));
    try testing.expectEqualStrings("\u{27e6}other:strings/a\u{27e7}", try formatted(&strings, &buf, .of("other:strings"), "a", &.{}));
    const report = strings.report();
    try testing.expectEqual(@as(u32, 1), report.missing);
    try testing.expectEqual(@as(u32, 1), report.fallen_back);
    try testing.expectEqual(@as(u32, 0), report.arguments);

    // A new choice resets the counts and moves the generation.
    choose(&strings, &.{"en"});
    try testing.expectEqual(@as(u32, 0), strings.report().missing);
    try testing.expect(strings.generation != generation);
}

test "a message is formatted with its own table's language" {
    var f = Fixture.init();
    defer f.deinit();
    try f.add("game", languages ++ game_tables);
    var strings = try Strings.build(t_gpa, &f.store);
    defer strings.deinit(t_gpa);
    var buf: [128]u8 = undefined;

    choose(&strings, &.{"pl"});
    try testing.expectEqualStrings("2 z 3 latarnie", try formatted(&strings, &buf, game, "hud.beacons", &.{ .int("lit", 2), .int("total", 3) }));
    try testing.expectEqualStrings("12 z 30 latarni", try formatted(&strings, &buf, game, "hud.beacons", &.{ .int("lit", 12), .int("total", 30) }));
    try testing.expectEqualStrings("Głośność 1,5", try formatted(&strings, &buf, game, "hud.volume", &.{.float("v", 1.5)}));

    choose(&strings, &.{"en"});
    try testing.expectEqualStrings("1 of 3 beacon lit", try formatted(&strings, &buf, game, "hud.beacons", &.{ .int("lit", 1), .int("total", 3) }));
    try testing.expectEqualStrings("Volume 50%", try formatted(&strings, &buf, game, "hud.volume", &.{.float("v", 0.5)}));
    // A missing argument is counted.
    try testing.expectEqualStrings("\u{27e6}lit\u{27e7}", try formatted(&strings, &buf, game, "hud.beacons", &.{}));
    try testing.expectEqual(@as(u32, 1), strings.report().arguments);
}

test "the pseudo-locale formats the base, accented, padded and bracketed" {
    var f = Fixture.init();
    defer f.deinit();
    try f.add("game", languages ++ game_tables);
    var strings = try Strings.build(t_gpa, &f.store);
    defer strings.deinit(t_gpa);
    choose(&strings, &.{ "qps-ploc", "pl" });
    try testing.expect(strings.chain.pseudo);
    var buf: [128]u8 = undefined;
    try testing.expectEqualStrings("[PĺåýPĺ]", try formatted(&strings, &buf, game, "menu.play", &.{}));
    try testing.expectEqualStrings("[2 öfö 3 béåçöñšbéå ĺîţĺ]", try formatted(&strings, &buf, game, "hud.beacons", &.{ .int("lit", 2), .int("total", 3) }));
    try testing.expectEqual(@as(u32, 0), strings.report().fallen_back);
}

test "a second table for one domain and language, or a second base, is refused and the first kept" {
    var f = Fixture.init();
    defer f.deinit();
    try f.add("game", languages ++ game_tables);
    try f.add("modded",
        \\foundry:string_table modded:strings.pl { domain game:strings locale "PL" messages [ { key "menu.play" text "Zagraj" } ] }
        \\foundry:string_table modded:strings.base { domain game:strings locale "de" base true messages [ ] }
        \\foundry:locale modded:locale.pl { tag "pl" name "Polski 2" decimal "," group "." }
    );
    var strings = try Strings.build(t_gpa, &f.store);
    defer strings.deinit(t_gpa);
    try testing.expectEqual(@as(usize, 3), strings.warnings.len);
    try expectWarning(&strings, "modded:strings.pl", error.DuplicateTable, null);
    try expectWarning(&strings, "modded:strings.base", error.DuplicateBase, null);
    try expectWarning(&strings, "modded:locale.pl", error.DuplicateLocale, null);
    choose(&strings, &.{"pl"});
    var buf: [128]u8 = undefined;
    try testing.expectEqualStrings("Graj", try formatted(&strings, &buf, game, "menu.play", &.{}));
    try testing.expectEqualStrings("Polski", strings.chosen().?.name);
}

test "a mod replaces a table whole by its ID, and adds a language beside the others" {
    var f = Fixture.init();
    defer f.deinit();
    try f.add("game", languages ++ game_tables);
    try f.add("fix",
        \\foundry:string_table game:strings.pl { domain game:strings locale "pl" messages [ { key "menu.play" text "Zagraj" } ] }
        \\foundry:locale fix:locale.ka { tag "ka" name "ქართული" decimal "," group "\u{a0}" plural [ { category "one" rule "n = 1" } ] }
        \\foundry:string_table fix:strings.ka { domain game:strings locale "ka" messages [ { key "menu.quit" text "გასვლა" } ] }
    );
    var strings = try Strings.build(t_gpa, &f.store);
    defer strings.deinit(t_gpa);
    try testing.expectEqual(@as(usize, 0), strings.warnings.len);
    var buf: [128]u8 = undefined;
    choose(&strings, &.{"pl"});
    try testing.expectEqualStrings("Zagraj", try formatted(&strings, &buf, game, "menu.play", &.{}));
    // The replaced table carried only one message, so the rest are the base's now.
    try testing.expectEqualStrings("Quit", try formatted(&strings, &buf, game, "menu.quit", &.{}));
    choose(&strings, &.{"ka"});
    try testing.expectEqualStrings("გასვლა", try formatted(&strings, &buf, game, "menu.quit", &.{}));
    try testing.expectEqualStrings("Play", try formatted(&strings, &buf, game, "menu.play", &.{}));
    try testing.expectEqual(@as(u32, 4), strings.report().fallen_back);
}

test "a translation's foreign argument or broken message is left out, and its table keeps the rest" {
    var f = Fixture.init();
    defer f.deinit();
    try f.add("game", languages ++ game_tables);
    try f.add("bad",
        \\foundry:string_table bad:strings.pt_br {
        \\    domain game:strings locale "pt-BR"
        \\    messages [
        \\        { key "menu.play" text "Jogar {who}" }
        \\        { key "menu.quit" text "Sair {" }
        \\        { key "menu.options" text "Opções" }
        \\        { key "hud.beacons" text "{lit, plural, one {# farol} other {# faróis}}" }
        \\    ]
        \\}
    );
    var strings = try Strings.build(t_gpa, &f.store);
    defer strings.deinit(t_gpa);
    // game:strings.pt_br is first in load order, so bad's table for pt-BR is refused whole.
    try expectWarning(&strings, "bad:strings.pt_br", error.DuplicateTable, null);

    var g = Fixture.init();
    defer g.deinit();
    try g.add("game", languages ++ game_tables_but_brazil);
    try g.add("bad",
        \\foundry:string_table bad:strings.pt_br {
        \\    domain game:strings locale "pt-BR"
        \\    messages [
        \\        { key "menu.play" text "Jogar {who}" }
        \\        { key "menu.quit" text "Sair {" }
        \\        { key "menu.options" text "Opções" }
        \\        { key "hud.beacons" text "{lit, plural, one {# farol} other {# faróis}}" }
        \\    ]
        \\}
    );
    var s2 = try Strings.build(t_gpa, &g.store);
    defer s2.deinit(t_gpa);
    try testing.expectEqual(@as(usize, 2), s2.warnings.len);
    try expectWarning(&s2, "bad:strings.pt_br", error.ForeignArgument, 0);
    try expectWarning(&s2, "bad:strings.pt_br", error.UnbalancedBraces, 1);
    choose(&s2, &.{"pt-BR"});
    var buf: [128]u8 = undefined;
    try testing.expectEqualStrings("Opções", try formatted(&s2, &buf, game, "menu.options", &.{}));
    try testing.expectEqualStrings("Jogar", try formatted(&s2, &buf, game, "menu.play", &.{}));
    try testing.expectEqualStrings("Sair", try formatted(&s2, &buf, game, "menu.quit", &.{}));
    // Leaving {total} unsaid is allowed.
    try testing.expectEqualStrings("3 faróis", try formatted(&s2, &buf, game, "hud.beacons", &.{ .int("lit", 3), .int("total", 4) }));
}

test "a refused record is left out whole, and nothing fails the build" {
    var f = Fixture.init();
    defer f.deinit();
    try f.add("game",
        \\foundry:locale game:locale.bad { tag "en_GB" name "X" decimal "." group "," }
        \\foundry:string_table game:strings.bad { domain game:strings locale "en" base true messages [ { key "A" text "x" } ] }
    );
    var strings = try Strings.build(t_gpa, &f.store);
    defer strings.deinit(t_gpa);
    try expectWarning(&strings, "game:locale.bad", error.InvalidTag, null);
    try expectWarning(&strings, "game:strings.bad", error.InvalidKey, 0);
    try testing.expectEqual(@as(usize, 0), strings.locales.len);
    try testing.expectEqual(@as(usize, 0), strings.tables.len);
    var buf: [64]u8 = undefined;
    try testing.expectEqualStrings("\u{27e6}game:strings/a\u{27e7}", try formatted(&strings, &buf, game, "a", &.{}));

    var none: Strings = .empty;
    none.deinit(t_gpa);
}

fn expectWarning(strings: *const Strings, record: []const u8, problem: Problem, index: ?u16) !void {
    for (strings.warnings) |w| {
        if (w.record.eql(ContentId.fromString(record)) and w.problem == problem and w.message == index) return;
    }
    std.debug.print("no warning {t} for {s}; warnings:\n", .{ problem, record });
    for (strings.warnings) |w| std.debug.print("  {t} {?d}\n", .{ w.problem, w.message });
    return error.TestExpectedEqual;
}
