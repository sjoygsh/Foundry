//! One script package in `whole_host.zig`'s host, run by the manager as a game runs it.
//!
//! The table is the real one. Only the scripts' own text comes from here in place of a file, so a
//! test edits it by assigning to it.

const std = @import("std");
const abi = @import("abi");
const core = @import("core");
const data = @import("data");
const scene = @import("scene");
const script = @import("script");
const whole = @import("whole_host.zig");

const c = script.c;
const gpa = std.testing.allocator;
const Table = abi.TableOf(whole.Host);

pub const package = "demo:mod";

/// A policy that grants everything and leaves every limit where a host puts it.
pub const generous: abi.PolicySource = .{ .of = &struct {
    fn of(_: ?*anyopaque, _: core.ContentId) abi.Policy {
        return .{ .grants = .initFull() };
    }
}.of };

pub const Scripted = struct {
    w: *whole.Whole,
    manager: script.Manager,
    slot: *script.Slot,
    self: abi.Mod,

    var v2: c.FoundryApi_v2 = undefined;
    /// The entry, and then the modules, by the number their asset has.
    var files: [8]File = undefined;
    var file_count: usize = 0;

    pub const File = struct { name: []const u8, text: []const u8, revision: u64 = 1 };

    fn getApi(version: u32) callconv(.c) ?*const anyopaque {
        const real = Table.getApi(version) orelse return null;
        if (version != 2) return real;
        v2 = @as(*const c.FoundryApi_v2, @ptrCast(@alignCast(real))).*;
        v2.content_find = &find;
        v2.asset_acquire = &acquire;
        v2.log_write = &log;
        v2.asset_release = &release;
        v2.script_source_copy = &copy;
        return &v2;
    }

    fn fileOf(id: c.FoundryContentId) ?usize {
        for (files[0..file_count], 0..) |file, i| if (core.ContentId.fromString(file.name).hash == id.hash) return i;
        return null;
    }

    fn find(id: c.FoundryContentId, out: [*c]c.FoundryRecord) callconv(.c) c.FoundryResult {
        if (fileOf(id) != null) return c.FOUNDRY_OK;
        const real: *const c.FoundryApi_v2 = @ptrCast(@alignCast(Table.getApi(2).?));
        return real.content_find.?(id, out);
    }

    fn acquire(id: c.FoundryContentId, out: [*c]c.FoundryAsset) callconv(.c) c.FoundryResult {
        out.*.bits = 1 + (fileOf(id) orelse return c.FOUNDRY_ERR_NOT_FOUND);
        return c.FOUNDRY_OK;
    }

    /// A fault is an error in the log, and the test runner counts those against a test that wants one.
    fn log(_: c.FoundryMod, _: i32, _: c.FoundryStr) callconv(.c) c.FoundryResult {
        return c.FOUNDRY_OK;
    }

    fn release(_: c.FoundryAsset) callconv(.c) c.FoundryResult {
        return c.FOUNDRY_OK;
    }

    fn copy(asset: c.FoundryAsset, buffer: [*c]u8, capacity: u64, needed: [*c]u64, at: [*c]u64) callconv(.c) c.FoundryResult {
        const file = &files[@intCast(asset.bits - 1)];
        needed.* = file.text.len;
        at.* = file.revision;
        if (capacity < file.text.len) return c.FOUNDRY_ERR_LIMIT;
        @memcpy(buffer[0..file.text.len], file.text);
        return c.FOUNDRY_OK;
    }

    pub fn init(s: *Scripted, source: []const u8, policy: ?abi.PolicySource) !void {
        return s.initWith(source, &.{}, policy);
    }

    pub fn initWith(s: *Scripted, source: []const u8, modules: []const File, policy: ?abi.PolicySource) !void {
        files[0] = .{ .name = "demo:scripts.main", .text = source };
        @memcpy(files[1..][0..modules.len], modules);
        file_count = 1 + modules.len;
        s.w = try whole.Whole.init(policy);
        s.self = try s.w.host.issueMod(.fromString(package), package);
        s.manager = try script.Manager.init(gpa, &getApi, .{});
        s.slot = try s.manager.add(.{
            .package = .fromString(package),
            .package_name = package,
            .entry = .fromString("demo:scripts.main"),
            .binding = 3,
            .self = s.self.bits,
        });
        s.manager.activateAll();
        try s.ready();
    }

    pub fn deinit(s: *Scripted) void {
        s.manager.deinit();
        s.w.deinit();
    }

    pub fn ready(s: *Scripted) !void {
        if (s.slot.status != .ready) std.debug.print("{s}\n", .{std.mem.sliceTo(&s.slot.message_buf, 0)});
        try std.testing.expectEqual(script.Status.ready, s.slot.status);
    }

    /// Ticks and frames as a game's loop runs them, the script well after each.
    pub fn run(s: *Scripted, frames: usize) !void {
        for (0..frames) |_| {
            try s.w.frame();
            try s.ready();
        }
    }

    pub fn edit(s: *Scripted, source: []const u8) !void {
        rewrite(0, source);
        try std.testing.expectEqual(script.Reload.reloaded, s.manager.pollReload().outcome);
    }

    /// Changes a file, by its place, and leaves it to `pollReload` to see.
    pub fn rewrite(file: usize, source: []const u8) void {
        files[file].text = source;
        files[file].revision += 1;
    }

    /// The game's F5: the world, and the script's state beside it.
    pub const Save = struct {
        world: std.ArrayList(u8) = .empty,
        state: script.SavedState,

        pub fn deinit(self: *Save) void {
            self.world.deinit(gpa);
            gpa.free(self.state.bytes);
        }
    };

    pub fn save(s: *Scripted) !Save {
        var out: Save = .{ .state = (try s.manager.saveState(s.slot)).? };
        errdefer out.deinit();
        try s.w.world.save(&out.world);
        return out;
    }

    pub fn load(s: *Scripted, from: *const Save) !void {
        _ = try s.w.world.loadOver(from.world.items, .default, null);
        try std.testing.expectEqual(script.Loaded.restored, s.manager.loadState(s.slot, from.state.version, from.state.bytes));
    }

    pub fn used(s: *Scripted, comptime resource: anytype) u64 {
        return s.w.host.used(s.self, resource);
    }

    /// The script's state as it stands, hashed.
    pub fn stateHash(s: *Scripted) !u64 {
        const state = (try s.manager.saveState(s.slot)).?;
        defer gpa.free(state.bytes);
        return std.hash.Wyhash.hash(0, state.bytes);
    }

    /// Nothing of the script's is left in the host, whatever became of the script.
    pub fn expectNothing(s: *Scripted) !void {
        inline for (@typeInfo(abi.Limits).@"struct".fields) |field| {
            const resource = @field(abi.Resource, field.name);
            std.testing.expectEqual(@as(u64, 0), s.used(resource)) catch |err| {
                std.debug.print("{s} is left\n", .{field.name});
                return err;
            };
        }
        for (std.enums.values(@TypeOf(s.w.host.holds).Key)) |grant| try std.testing.expect(s.w.host.holds.get(grant) == null);
        try std.testing.expectEqual(@as(u32, 0), s.slot.made.count);
    }
};
