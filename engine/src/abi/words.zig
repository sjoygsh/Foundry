//! What mods' text and panels keep between calls (`docs/design/public-api-v10.md` §10).
//!
//! **A font is named, never held.** A mod draws in a `foundry:font` by its content ID, so the
//! references are kept here: loaded on first use, and let go when content is reloaded or a font
//! has gone longest unused.
//!
//! **A screen is a layout a mod runs each frame.** `ui.Screen` binds pointers and writes through
//! them; a mod gives values and asks for answers, so what it gave is copied here, in an arena of the
//! screen's own, and nothing of the mod's is read after the call that passed it.

const std = @import("std");
const app = @import("app");
const asset = @import("asset");
const core = @import("core");
const render2d = @import("render2d");
const ui = @import("ui");

const types = @import("types.zig");

const Allocator = std.mem.Allocator;
const AssetHandle = asset.AssetHandle;
const ContentId = core.ContentId;
const Mod = types.Mod;

pub const Fonts = struct {
    /// Enough for a face with its fallbacks three times over, so none is let go in the call that
    /// asked for it.
    pub const max_held = 16;

    const Held = struct {
        id: ContentId = .none,
        /// `.none` for one that did not load: said once, and not tried again until content moves.
        handle: AssetHandle = .none,
        used: u64 = 0,
    };

    slots: [max_held]Held = @splat(.{}),
    generation: u64 = 0,
    clock: u64 = 0,

    /// `id` at `pixel_size`, falling back on the chosen language's fonts (ADR-0100). Null when it is
    /// not a font that loads. `fallbacks` is what the face borrows.
    pub fn face(self: *Fonts, engine: anytype, id: ContentId, pixel_size: u16, fallbacks: *[render2d.max_fallbacks]AssetHandle) Allocator.Error!?render2d.Face {
        const own = try self.hold(engine, id);
        if (own.isNone()) return null;
        var count: usize = 0;
        for (engine.localeFonts()) |font| {
            if (count == fallbacks.len) break;
            fallbacks[count] = try self.hold(engine, font);
            count += @intFromBool(!fallbacks[count].isNone());
        }
        return .{ .font = own, .pixel_size = pixel_size, .fallbacks = fallbacks[0..count] };
    }

    fn hold(self: *Fonts, engine: anytype, id: ContentId) Allocator.Error!AssetHandle {
        if (self.generation != engine.contentGeneration()) {
            self.release(&engine.assets);
            self.generation = engine.contentGeneration();
        }
        self.clock += 1;
        var oldest = &self.slots[0];
        for (&self.slots) |*slot| {
            if (slot.used != 0 and slot.id.eql(id)) {
                slot.used = self.clock;
                return slot.handle;
            }
            if (slot.used < oldest.used) oldest = slot;
        }
        const handle: AssetHandle = engine.assets.acquireOf(engine.gpa, id, asset.schemas.font.id) catch |err| switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            else => .none, // the registry has said why
        };
        if (!oldest.handle.isNone()) engine.assets.release(oldest.handle);
        oldest.* = .{ .id = id, .handle = handle, .used = self.clock };
        return handle;
    }

    pub fn release(self: *Fonts, assets: *asset.Registry) void {
        for (&self.slots) |*slot| {
            if (!slot.handle.isNone()) assets.release(slot.handle);
            slot.* = .{};
        }
    }
};

/// Screens open at once, every consumer's together. Each one's own limit is far below it.
pub const max_screens = 64;

pub const Slot = struct {
    generation: u32 = 0,
    active: bool = false,
    owner: Mod = .none,
    held: app.UiLayoutHeld = undefined,
    /// One frame's bindings, and what they became.
    arena: std.heap.ArenaAllocator = undefined,
    /// The held layout with this screen's own seed: two screens on one layout, a mod's and the
    /// game's among them, are two sets of widgets.
    layout: ui.Layout = undefined,
    screen: ui.Screen = undefined,
    phase: enum { idle, begun, ran } = .idle,
    /// The UI frame it was begun in, and how many bindings it has been given since.
    context: ?*const ui.Context = null,
    serial: u64 = 0,
    bindings: u32 = 0,

    pub fn begunIn(self: *const Slot, ctx: *const ui.Context) bool {
        return self.phase == .begun and self.sees(ctx);
    }

    /// Whether its answers are of the frame `ctx` has open, or had open last.
    pub fn answers(self: *const Slot, ctx: *const ui.Context) bool {
        return self.phase == .ran and self.sees(ctx);
    }

    /// Begun already this frame, whether or not it was run.
    pub fn sees(self: *const Slot, ctx: *const ui.Context) bool {
        return self.context == ctx and self.serial == ctx.serial;
    }

    fn close(self: *Slot) void {
        self.held.deinit();
        self.arena.deinit();
        // The generation stays, so this handle is stale for good.
        self.* = .{ .generation = self.generation };
    }
};

pub const Screens = struct {
    slots: [max_screens]Slot = @splat(.{}),

    pub fn open(self: *Screens, gpa: Allocator, owner: Mod, layout: ContentId) ?u32 {
        for (&self.slots, 0..) |*slot, i| {
            if (slot.active) continue;
            const generation = if (slot.generation == std.math.maxInt(u32)) 1 else slot.generation + 1;
            slot.* = .{
                .generation = generation,
                .active = true,
                .owner = owner,
                .held = .init(layout),
                .arena = .init(gpa),
            };
            return @intCast(i);
        }
        return null;
    }

    pub fn handle(self: *const Screens, index: u32) core.Handle(Slot) {
        return .{ .index = index, .generation = self.slots[index].generation };
    }

    pub fn find(self: *Screens, bits: u64) ?*Slot {
        const wanted: core.Handle(Slot) = .fromBits(bits);
        if (wanted.index >= max_screens) return null;
        const slot = &self.slots[wanted.index];
        return if (slot.active and slot.generation == wanted.generation) slot else null;
    }

    pub fn close(_: *Screens, slot: *Slot) void {
        slot.close();
    }

    pub fn used(self: *const Screens, who: Mod) u64 {
        var n: u64 = 0;
        for (&self.slots) |*slot| n += @intFromBool(slot.active and slot.owner.eql(who));
        return n;
    }

    /// Forgets what `who` began in `ctx`'s frame and did not run, or what anybody did when it is
    /// null. Whether there was any.
    pub fn abandon(self: *Screens, who: ?Mod, ctx: *const ui.Context) bool {
        var any = false;
        for (&self.slots) |*slot| {
            if (!slot.active or !slot.begunIn(ctx)) continue;
            if (who) |w| if (!slot.owner.eql(w)) continue;
            slot.phase = .idle;
            any = true;
        }
        return any;
    }

    /// Closes what `who` opened, or everything when it is null.
    pub fn releaseOwner(self: *Screens, who: ?Mod) void {
        for (&self.slots) |*slot| {
            if (slot.active and (who == null or slot.owner.eql(who.?))) slot.close();
        }
    }
};
