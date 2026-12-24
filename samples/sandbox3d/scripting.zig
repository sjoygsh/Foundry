//! Lua mods beside native ones (`docs/design/lua-3d.md` §§7, 15), in the one `abi.Host` that
//! `native.zig` binds.
//!
//! **A script needs no consent.** Its VM holds it, and what it may do to the player's own things is
//! the policy the host gives it by content ID, as it gives a native mod's: `FOUNDRY_SANDBOX3D_GRANTS`
//! and `_LIMITS` name either. The policy is set before the identity is issued, which is when the
//! host asks.
//!
//! This file exists only when the build has Lua. `scripting_absent.zig` answers the same calls when
//! it does not, so `main.zig` never asks which it got.

const std = @import("std");
const abi = @import("abi");
const app = @import("app");
const asset = @import("asset");
const core = @import("core");
const mod = @import("mod");
const script = @import("script");

const log = core.log.scoped(.sandbox3d);

pub const available = true;

const max_packages = 8;

const Package = struct {
    /// Borrowed from the resolved set, which the sample keeps until after this host has stopped.
    entry: mod.Entry,
    /// Issued once and kept: an identity lasts as long as its host.
    self: u64 = 0,
};

pub const Host = struct {
    gpa: std.mem.Allocator = undefined,
    /// Its address is the loader's identity, so it lives here and not on a stack.
    loader: asset.ScriptSourceLoader = .{},
    /// `Native`'s, lent. Null until `start` has something to run.
    host: ?*abi.Host = null,
    manager: ?script.Manager = null,
    packages: [max_packages]Package = undefined,
    count: usize = 0,
    /// The longest replacement of a package's code so far, a measurement alone (`lua-3d.md` §13).
    slowest_reload_ns: u64 = 0,
    reloads: u32 = 0,

    pub fn note(self: *Host, entry: mod.Entry) void {
        if (entry.script == null) return;
        if (self.count == self.packages.len) {
            log.warn("script {s}: this sample runs at most {d}", .{ entry.name, max_packages });
            return;
        }
        self.packages[self.count] = .{ .entry = entry };
        self.count += 1;
    }

    /// After native mods are loaded and before the world has an entity, since a package's components
    /// are registered as it is prepared. A package that cannot start is said, and stops nobody.
    pub fn start(self: *Host, gpa: std.mem.Allocator, engine: *app.Engine, host: *abi.Host) void {
        if (self.count == 0 or self.manager != null) return;
        self.gpa = gpa;
        engine.assets.registerLoader(gpa, self.loader.assetLoader()) catch |err| {
            log.warn("scripts: no source loader ({t}); none will run", .{err});
            return;
        };
        host.script_source_loader = &self.loader;
        self.host = host;
        self.manager = script.Manager.init(gpa, @ptrCast(&abi.TableOf(abi.Host).getApi), .{}) catch |err| {
            log.warn("scripts: no manager ({t}); none will run", .{err});
            return;
        };
        const manager = &self.manager.?;
        for (self.packages[0..self.count]) |*package| {
            const entry = package.entry;
            const issued = host.issueMod(entry.id, entry.name) catch |err| {
                log.warn("script {s}: no identity ({t})", .{ entry.name, err });
                continue;
            };
            package.self = issued.bits;
            // Its state is saved as its storage (`saves.md` §6).
            if (host.storages) |storages| storages.registerState(entry.id) catch |err|
                log.warn("script {s}: no saved state ({t}); a save will not keep it", .{ entry.name, err });
            _ = manager.add(.{
                .package = entry.id,
                .package_name = entry.name,
                .entry = entry.script.?.entry,
                .binding = entry.script.?.binding,
                .self = package.self,
                .requires = entry.requires,
            }) catch |err| log.warn("script {s}: no slot ({t})", .{ entry.name, err });
        }
        manager.activateAll();
        log.info("scripts: {d} of {d} package(s) running", .{ manager.readyCount(), self.count });
    }

    /// Replaces at most one package's code whose source changed. Before a tick, where no script is
    /// running (`scripting.md` §12); the engine has already read again what changed on disk.
    pub fn poll(self: *Host, engine: *app.Engine) void {
        const manager = &(self.manager orelse return);
        const started = engine.os.monotonicNanos(); // Measurement only.
        const result = manager.pollReload();
        const slot = result.slot orelse return;
        if (result.outcome != .reloaded) return;
        const took = engine.os.monotonicNanos() - started;
        self.slowest_reload_ns = @max(self.slowest_reload_ns, took);
        self.reloads += 1;
        log.info("script {s}: running new code, prepared in {d:.3} ms ({d} so far)", .{ slot.name(), ms(took), slot.reloads });
    }

    /// Before a save: each running package's state, into its storage.
    pub fn stateIntoStorage(self: *Host) void {
        const manager = &(self.manager orelse return);
        const storages = self.host.?.storages orelse return;
        for (self.packages[0..self.count]) |*package| {
            const slot = slotOf(manager, package.entry.id) orelse continue;
            const saved = manager.saveState(slot) catch |err| {
                log.warn("script {s}: its state could not be read for the save ({t})", .{ package.entry.name, err });
                continue;
            } orelse continue;
            defer self.gpa.free(saved.bytes);
            storages.setState(package.entry.id, saved.version, saved.bytes) catch |err|
                log.warn("script {s}: its state could not be kept ({t})", .{ package.entry.name, err });
        }
    }

    /// After a load, its storage restored: each package's state from the save, or `init`'s. What the
    /// package had made is destroyed and made again in its next tick (ADR-0112).
    pub fn stateFromStorage(self: *Host) void {
        const manager = &(self.manager orelse return);
        const storages = self.host.?.storages orelse return;
        for (self.packages[0..self.count]) |*package| {
            const slot = slotOf(manager, package.entry.id) orelse continue;
            const state = storages.state(package.entry.id);
            const loaded = manager.loadState(slot, if (state) |s| s.version else 0, if (state) |s| s.bytes else null);
            log.info("script {s}: state {t} from the save, owning {d}", .{ package.entry.name, loaded, slot.ownedCount() });
        }
    }

    /// Whether a package's code is running, for the sample's tests.
    pub fn running(self: *Host, id: core.ContentId) bool {
        const slot = slotOf(&(self.manager orelse return false), id) orelse return false;
        return slot.status == .ready;
    }

    fn slotOf(manager: *script.Manager, package: core.ContentId) ?*script.Slot {
        var index: u32 = 0;
        while (index < manager.count) : (index += 1) {
            const slot = manager.at(index) orelse continue;
            if (slot.descriptor.package.eql(package)) return slot;
        }
        return null;
    }

    /// While the host is still bound, because giving back a source is a call, and before the world
    /// that holds each package's system is destroyed.
    pub fn deinit(self: *Host) void {
        if (self.manager) |*manager| {
            self.report(manager);
            manager.deinit();
        }
        self.manager = null;
        if (self.host) |host| host.script_source_loader = null;
        self.host = null;
    }

    fn report(self: *Host, manager: *script.Manager) void {
        const memory = manager.memoryMetrics();
        log.info("scripts: {d} of {d} package(s) running, {d} B in use, {d} B at most", .{ manager.readyCount(), manager.count, memory.used, memory.peak });
        if (self.reloads > 0) log.info("scripts: {d} replacement(s), the longest {d:.3} ms", .{ self.reloads, ms(self.slowest_reload_ns) });
        var index: u32 = 0;
        while (index < manager.count) : (index += 1) {
            const slot = manager.at(index) orelse continue;
            if (!slot.has_runtime) continue;
            const m = slot.runtime.metrics();
            log.info("script {s}: heap {d} B at most; instructions at most {d} to prepare, {d} a tick, {d} a frame; {d} calls", .{
                slot.name(), m.heap_peak, m.prepare_instructions_peak, m.update_instructions_peak, m.frame_instructions_peak, m.abi_calls_peak,
            });
        }
    }

    fn ms(ns: u64) f64 {
        return @as(f64, @floatFromInt(ns)) / 1e6;
    }
};
