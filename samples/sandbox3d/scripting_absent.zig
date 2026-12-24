//! What `scripting.zig` is when the build has no Lua (ADR-0029): a package with a script is said
//! once, and is otherwise the content package it also is.

const std = @import("std");
const abi = @import("abi");
const app = @import("app");
const core = @import("core");
const mod = @import("mod");

const log = core.log.scoped(.sandbox3d);

pub const available = false;

pub const Host = struct {
    pub fn note(self: *Host, entry: mod.Entry) void {
        _ = self;
        if (entry.script != null) log.warn("script {s}: this build has no Lua, so its code does not run", .{entry.name});
    }

    pub fn start(self: *Host, gpa: std.mem.Allocator, engine: *app.Engine, host: *abi.Host) void {
        _ = .{ self, gpa, engine, host };
    }

    pub fn poll(self: *Host, engine: *app.Engine) void {
        _ = .{ self, engine };
    }

    /// A save still carries every script's state: the native host's `Storages` keeps what nothing
    /// here claims.
    pub fn stateIntoStorage(self: *Host) void {
        _ = self;
    }

    pub fn stateFromStorage(self: *Host) void {
        _ = self;
    }

    pub fn running(self: *Host, id: core.ContentId) bool {
        _ = .{ self, id };
        return false;
    }

    pub fn deinit(self: *Host) void {
        _ = self;
    }
};
