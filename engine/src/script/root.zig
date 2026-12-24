//! The Tier 2 scripting host's Zig side.
//!
//! Every Lua call that can allocate, execute or raise stays inside the private C bridge's
//! protected `lua_pcall`; no Lua non-local exit may cross an active Zig frame. A host
//! supplies the caller-owned allocator and must deinitialize the Runtime before releasing
//! that allocator. The bridge's allocator context is separately allocated so it remains
//! stable even if the Runtime value moves.
//!
//! **This module imports no engine implementation module** (ADR-0029). It names `core` for
//! allocation and the pinned Lua library, and it reaches the engine only through the
//! `FoundryApi_v2` table a host hands it, exactly as a native mod does — which is why the
//! configuration takes a `FoundryGetApi` rather than any engine pointer.
//!
//! Step 4 bound content and gameplay (scripting.md §7); step 5 added the author's module
//! contract and the package lifecycle (§11, §10); step 6 added state snapshots, versioned
//! migration and the candidate-VM replacement they exist for (§12). The fixture's original
//! shape — text in, one integer out — remains beside them as the boundary's own test seam.

const std = @import("std");
const core = @import("core");
const Allocator = core.mem.Allocator;

pub const c = @cImport({
    @cInclude("foundry_script.h");
});
const calls = @import("calls.zig");

const max_alignment = @alignOf(std.c.max_align_t);

fn allocator(ctx: ?*anyopaque, pointer: ?*anyopaque, old_size: usize, new_size: usize) callconv(.c) ?*anyopaque {
    const owner: *Allocator = @ptrCast(@alignCast(ctx orelse return null));
    if (new_size == 0) {
        if (pointer) |value| {
            const old = @as([*]u8, @ptrCast(value))[0..old_size];
            owner.rawFree(old, .fromByteUnits(max_alignment), @returnAddress());
        }
        return null;
    }
    // A safe build's `alloc` writes over every byte, and a VM's heap is mostly pages it never touches.
    const next = owner.rawAlloc(new_size, .fromByteUnits(max_alignment), @returnAddress()) orelse return null;
    if (pointer) |value| {
        const old = @as([*]u8, @ptrCast(value))[0..old_size];
        std.mem.copyForwards(u8, next[0..@min(old_size, new_size)], old[0..@min(old_size, new_size)]);
        owner.rawFree(old, .fromByteUnits(max_alignment), @returnAddress());
    }
    return next;
}

/// What one script package owns, and therefore all it may destroy. Caller-owned and stable
/// across VM replacement: it belongs to the package, not to the VM (scripting.md §11).
pub const Ledger = c.FoundryScriptLedger;
const made_things = @import("made.zig");
pub const Made = made_things.Made;
pub const File = c.FoundryScriptFile;
pub const EndsIn = made_things.Where;
/// Ends what a script made: the manager's, from inside the package's own turn.
pub const clearMade = made_things.clear;

/// Memory shared by every VM one host runs. Caller-owned; zero-initialize with a limit.
pub const Budget = c.FoundryScriptBudget;

/// Measured high-water marks for one VM. Host diagnostics only: scripts cannot read these
/// and simulation never branches on them (scripting.md §8, I9).
pub const Metrics = struct {
    heap_used: usize,
    heap_peak: usize,
    prepare_instructions_peak: u64,
    update_instructions_peak: u64,
    frame_instructions_peak: u64,
    abi_calls_peak: u32,
    spawns_peak: u32,
    logs_peak: u32,
};

/// What an invocation may do. Preparation reads; only an update changes the world; a frame draws.
pub const Phase = enum(u32) {
    prepare = 0,
    update = 1,
    frame = 2,
    setup = 3,
};

/// Why an invocation stopped, as something a host can branch on (scripting.md §13). The
/// diagnostic text keeps the underlying ABI result name; this is the classification.
pub const Category = enum(u32) {
    none = 0,
    syntax = 1,
    contract = 2,
    invalid_argument = 3,
    stale_handle = 4,
    unavailable = 5,
    instruction_limit = 6,
    memory_limit = 7,
    native_work_limit = 8,
    migration = 9,
    source_rejected = 10,
    runtime = 11,

    pub fn label(self: Category) []const u8 {
        return switch (self) {
            .none => "none",
            .syntax => "syntax",
            .contract => "contract",
            .invalid_argument => "invalid_argument",
            .stale_handle => "stale_handle",
            .unavailable => "unavailable",
            .instruction_limit => "instruction_limit",
            .memory_limit => "memory_limit",
            .native_work_limit => "native_work_limit",
            .migration => "migration",
            .source_rejected => "source_rejected",
            .runtime => "runtime",
        };
    }

    /// What a person should try, given this category. Half of a diagnostic's usefulness is
    /// the next move, and the next move follows from the class rather than the message.
    pub fn action(self: Category) []const u8 {
        return switch (self) {
            .syntax, .source_rejected => "fix the source and reload it",
            .contract => "the script is not the module scripting.md §11 describes",
            .invalid_argument => "check the arguments this call was given",
            .stale_handle => "look the value up again in this update",
            .unavailable => "this host does not publish that capability",
            .instruction_limit => "check for an unbounded loop",
            .memory_limit => "the script asked for more memory than its budget",
            .native_work_limit => "the script made more engine calls than one update allows",
            .migration => "the new state version needs a migrate that returns valid state",
            .none, .runtime => "read the message above",
        };
    }
};

/// One deterministic simulation step, exactly as a native system is handed it.
pub const Step = c.FoundryStep;

/// The largest a state snapshot can encode to, given scripting.md §8's own state bounds.
pub const max_snapshot: usize = c.FOUNDRY_SCRIPT_MAX_SNAPSHOT;

pub const Config = struct {
    heap_limit: usize = c.FOUNDRY_SCRIPT_DEFAULT_HEAP_LIMIT,
    instruction_limit: u64 = c.FOUNDRY_SCRIPT_DEFAULT_INSTRUCTION_LIMIT,
    /// What one preparation — module load, `init`, later `migrate` — may execute. Larger
    /// than an update's because it compiles a whole file and runs outside simulation
    /// (scripting.md §8).
    prepare_instruction_limit: u64 = c.FOUNDRY_SCRIPT_DEFAULT_PREPARE_INSTRUCTION_LIMIT,
    /// What one `frame` may execute, apart from the tick's (`lua-3d.md` §5).
    frame_instruction_limit: u64 = c.FOUNDRY_SCRIPT_DEFAULT_FRAME_INSTRUCTION_LIMIT,
    hook_period: u32 = c.FOUNDRY_SCRIPT_DEFAULT_HOOK_PERIOD,
    /// Shared across every VM a host runs. Null charges this VM's heap limit alone.
    budget: ?*Budget = null,
    /// The table query a native mod is handed. Null builds the bare fixture environment
    /// with no `foundry` module at all.
    get_api: c.FoundryGetApi = null,
    /// The identity the host issued this package. Required with `get_api`.
    self: u64 = 0,
    /// Required with `get_api`; see `Ledger`.
    ledger: ?*Ledger = null,
    /// What binding 3 makes, for the slot to end. Required with it.
    made: ?*Made = null,
    /// The packages whose modules may be imported: its own, then those it requires (`lua-3d.md` §8).
    packages: []const c.FoundryStr = &.{},
    /// Per-invocation budgets. Zero takes scripting.md §8's default.
    abi_call_limit: u32 = 0,
    spawn_limit: u32 = 0,
    log_limit: u32 = 0,
    /// The binding the package asked for: 1; 2 for components and their migrations (`saves.md`
    /// §6), which also needs `FoundryApi_v9`; or 3 for the calls `calls.zig` describes
    /// (`lua-3d.md`), which also needs `FoundryApi_v10`.
    binding: u32 = 1,
    /// Test-only: other calls for binding 3 than the ones this build publishes.
    calls: []const c.ScriptCall = calls.table,
    /// Test-only allocation refusal control; hosts must leave it at its default.
    fail_after_allocations: usize = c.FOUNDRY_SCRIPT_NEVER_FAIL,
    /// Test-only teardown failure control; not script or mod configuration.
    inject_teardown_failure: bool = false,
    /// Test-only result conversion failure control; not script or mod configuration.
    inject_result_failure: bool = false,
    /// Test-only compile failure control; not script or mod configuration.
    inject_compile_failure: bool = false,
};

fn status(value: c.FoundryScriptStatus) c_int {
    return @intCast(value);
}

/// Everything an invocation can fail with. Named as a set so a host can handle a fault
/// exhaustively rather than by catching `anyerror`.
pub const Error = error{
    NotInitialized,
    InvalidArgument,
    CompileFailed,
    RuntimeFailed,
    InstructionLimit,
    MemoryLimit,
    ResultFailed,
    NativeWorkLimit,
    ExecutionFailed,
};

fn check(value: c_int) Error!void {
    return switch (value) {
        c.FOUNDRY_SCRIPT_OK => {},
        c.FOUNDRY_SCRIPT_INVALID_ARGUMENT => error.InvalidArgument,
        c.FOUNDRY_SCRIPT_COMPILE_ERROR => error.CompileFailed,
        c.FOUNDRY_SCRIPT_RUNTIME_ERROR => error.RuntimeFailed,
        c.FOUNDRY_SCRIPT_INSTRUCTION_LIMIT => error.InstructionLimit,
        c.FOUNDRY_SCRIPT_MEMORY_LIMIT => error.MemoryLimit,
        c.FOUNDRY_SCRIPT_RESULT_ERROR => error.ResultFailed,
        c.FOUNDRY_SCRIPT_NATIVE_WORK_LIMIT => error.NativeWorkLimit,
        else => error.ExecutionFailed,
    };
}

/// Pure functions of their arguments, so no Lua error can pass through them.
const trigonometry: c.FoundryScriptMath = .{ .sin_cos = &sinCos, .atan2 = &atan2 };

fn sinCos(radians: f64, out: [*c]f64) callconv(.c) void {
    out[0..2].* = core.math.trig.sinCos(radians);
}

fn atan2(y: f64, x: f64) callconv(.c) f64 {
    return core.math.trig.atan2(y, x);
}

const AllocatorContext = struct {
    allocator: Allocator,
};

/// A single protected Lua VM. `init` takes ownership of no allocator; it borrows the
/// caller's allocator until `deinit`. The bridge stores a stable separately allocated
/// context rather than a pointer into this struct, so moving the Runtime value after init is
/// safe. Callers must still call `deinit` before destroying the allocator.
pub const Runtime = struct {
    owner: Allocator = undefined,
    allocator_context: ?*AllocatorContext = null,
    script: ?*c.FoundryScript = null,

    pub fn init(self: *Runtime, owner: Allocator, config: Config) !void {
        if (self.script != null or self.allocator_context != null) return error.AlreadyInitialized;
        self.owner = owner;
        self.allocator_context = null;
        self.script = null;
        const context = owner.create(AllocatorContext) catch return error.BootstrapFailed;
        context.* = .{ .allocator = owner };
        self.allocator_context = context;
        const native_config = c.FoundryScriptConfig{
            .allocator = allocator,
            .allocator_userdata = context,
            .heap_limit = config.heap_limit,
            .instruction_limit = config.instruction_limit,
            .prepare_instruction_limit = config.prepare_instruction_limit,
            .frame_instruction_limit = config.frame_instruction_limit,
            .hook_period = config.hook_period,
            .fail_after_allocations = config.fail_after_allocations,
            .inject_teardown_failure = @intFromBool(config.inject_teardown_failure),
            .inject_result_failure = @intFromBool(config.inject_result_failure),
            .inject_compile_failure = @intFromBool(config.inject_compile_failure),
            .budget = config.budget,
            .get_api = config.get_api,
            .self = .{ .bits = config.self },
            .ledger = config.ledger,
            .made = config.made,
            .packages = config.packages.ptr,
            .package_count = @intCast(config.packages.len),
            .abi_call_limit = config.abi_call_limit,
            .spawn_limit = config.spawn_limit,
            .log_limit = config.log_limit,
            .binding = config.binding,
            .calls = config.calls.ptr,
            .call_count = @intCast(config.calls.len),
            .math = &trigonometry,
        };
        var script: ?*c.FoundryScript = null;
        const created = status(c.foundry_script_create(&script, &native_config));
        if (created != c.FOUNDRY_SCRIPT_OK) {
            owner.destroy(context);
            self.allocator_context = null;
            return switch (created) {
                c.FOUNDRY_SCRIPT_INVALID_ARGUMENT => error.InvalidArgument,
                c.FOUNDRY_SCRIPT_UNSUPPORTED => error.UnsupportedApi,
                else => error.BootstrapFailed,
            };
        }
        self.script = script orelse {
            owner.destroy(context);
            self.allocator_context = null;
            return error.BootstrapFailed;
        };
    }

    /// Releases Lua, bridge storage, and the stable allocator context. This is mandatory
    /// before the caller releases `owner`.
    pub fn deinit(self: *Runtime) void {
        if (self.script) |script| c.foundry_script_destroy(script);
        self.script = null;
        if (self.allocator_context) |context| self.owner.destroy(context);
        self.allocator_context = null;
    }

    /// Executes one source chunk through the C-owned protected invocation, in `phase`.
    /// Every record and cursor the chunk obtained is stale once this returns.
    pub fn run(self: *Runtime, source: []const u8, phase: Phase) !i64 {
        const script = self.script orelse return error.NotInitialized;
        var result: c.FoundryScriptResult = undefined;
        const phase_value: c.FoundryScriptPhase = @intCast(@intFromEnum(phase));
        try check(status(c.foundry_script_execute(script, source.ptr, source.len, phase_value, &result)));
        return result.integer;
    }

    /// Compiles and evaluates the package's entry chunk, then validates the module it
    /// returned against scripting.md §11. `name` is what diagnostics call this script.
    pub fn loadModule(self: *Runtime, source: []const u8, name: [:0]const u8) Error!void {
        const script = self.script orelse return error.NotInitialized;
        return check(status(c.foundry_script_load_module(script, source.ptr, source.len, name.ptr)));
    }

    /// Calls `init()` and validates the state it returned. Preparation: it may read the
    /// world and content, and may not change either.
    pub fn initState(self: *Runtime) Error!void {
        const script = self.script orelse return error.NotInitialized;
        return check(status(c.foundry_script_init_state(script)));
    }

    /// Calls `update(state, step)`. The only invocation that may change the world.
    pub fn update(self: *Runtime, step: Step) Error!void {
        const script = self.script orelse return error.NotInitialized;
        var value = step;
        return check(status(c.foundry_script_update(script, &value)));
    }

    /// Every module the last load asked for. Whoever reads this releases the assets in it.
    pub fn files(self: *const Runtime) []const File {
        const script = self.script orelse return &.{};
        const list = c.foundry_script_files(script);
        return list.*.files[0..list.*.count];
    }

    /// Reads the modules `running` has given to jobs, for a VM that is to take its place.
    pub fn carryJobs(self: *Runtime, running: *const Runtime) Error!void {
        const script = self.script orelse return error.NotInitialized;
        return check(status(c.foundry_script_carry_jobs(script, running.script)));
    }

    /// The module `errorLine` is in, or null for the entry.
    pub fn errorFile(self: *const Runtime) ?[:0]const u8 {
        const script = self.script orelse return null;
        const name = c.foundry_script_error_file(script) orelse return null;
        return std.mem.span(name);
    }

    pub fn hasSetup(self: *const Runtime) bool {
        const script = self.script orelse return false;
        return c.foundry_script_has_setup(script) != 0;
    }

    /// Calls `setup(state, own)`, once for each state the script is given (`lua-3d.md` §6).
    pub fn setup(self: *Runtime) Error!void {
        const script = self.script orelse return error.NotInitialized;
        return check(status(c.foundry_script_setup(script)));
    }

    /// Whether the loaded module has a `frame`, which needs a host that calls frames.
    pub fn hasFrame(self: *const Runtime) bool {
        const script = self.script orelse return false;
        return c.foundry_script_has_frame(script) != 0;
    }

    /// Calls `frame(state, frame, own, view)` on the module's frame side, where nothing it does
    /// reaches the simulation but the messages it sends.
    pub fn frame(self: *Runtime, given: c.FoundryFrame) Error!void {
        const script = self.script orelse return error.NotInitialized;
        var value = given;
        return check(status(c.foundry_script_frame(script, &value)));
    }

    /// The `state_version` the loaded module declared, or zero before one is loaded.
    pub fn stateVersion(self: *const Runtime) u32 {
        const script = self.script orelse return 0;
        return c.foundry_script_state_version(script);
    }

    /// How many bytes this VM's state occupies as the value tree a replacement reads
    /// (scripting.md §11). Measuring is a full walk, so it validates as well as counts.
    pub fn stateSize(self: *Runtime) Error!usize {
        const script = self.script orelse return error.NotInitialized;
        var needed: usize = 0;
        try check(status(c.foundry_script_snapshot_state(script, null, 0, &needed)));
        return needed;
    }

    /// Writes that tree into `buffer` and answers how much it used. The buffer must be at
    /// least `stateSize` bytes; nothing runs between the two calls that could change it.
    pub fn snapshotState(self: *Runtime, buffer: []u8) Error!usize {
        const script = self.script orelse return error.NotInitialized;
        var needed: usize = 0;
        try check(status(c.foundry_script_snapshot_state(script, buffer.ptr, buffer.len, &needed)));
        return needed;
    }

    /// Reads one back as this VM's state, for a replacement whose state version is the same.
    pub fn restoreState(self: *Runtime, snapshot: []const u8) Error!void {
        const script = self.script orelse return error.NotInitialized;
        return check(status(c.foundry_script_restore_state(script, snapshot.ptr, snapshot.len)));
    }

    /// Hands it to `migrate(old_state, old_version)` instead, and validates what comes back.
    /// A module without a `migrate` refuses: there is no implicit reset (§12).
    pub fn migrateState(self: *Runtime, snapshot: []const u8, old_version: u32) Error!void {
        const script = self.script orelse return error.NotInitialized;
        return check(status(c.foundry_script_migrate_state(
            script,
            snapshot.ptr,
            snapshot.len,
            old_version,
        )));
    }

    /// The loaded module's component migrations, sorted by type spelling then version.
    pub fn migrationCount(self: *const Runtime) u32 {
        const script = self.script orelse return 0;
        return c.foundry_script_migration_count(script);
    }

    pub fn migrationAt(self: *const Runtime, index: u32) ?c.FoundryScriptMigration {
        const script = self.script orelse return null;
        var out: c.FoundryScriptMigration = undefined;
        if (c.foundry_script_migration_at(script, index, &out) == 0) return null;
        return out;
    }

    /// Runs the module's migration of `type` from `old_version` over `old`, filling `out`
    /// (zeroed by the caller) with what it returns. Preparation: no world change.
    pub fn migrateComponent(self: *Runtime, t: c.FoundryComponentType, old: c.FoundryRecord, old_version: u32, out: *anyopaque) Error!void {
        const script = self.script orelse return error.NotInitialized;
        return check(status(c.foundry_script_migrate_component(script, t, old, old_version, out)));
    }

    /// Why the last invocation stopped, and the line it stopped on when Lua knew one.
    pub fn category(self: *const Runtime) Category {
        const script = self.script orelse return .none;
        return @enumFromInt(c.foundry_script_category(script));
    }

    pub fn errorLine(self: *const Runtime) u32 {
        const script = self.script orelse return 0;
        return c.foundry_script_error_line(script);
    }

    /// Preparation: the phase that may read but may not change the world.
    pub fn execute(self: *Runtime, source: []const u8) !i64 {
        return self.run(source, .prepare);
    }

    /// Table calls the most recent invocation made, traversal included.
    pub fn abiCalls(self: *const Runtime) u32 {
        const script = self.script orelse return 0;
        return c.foundry_script_abi_calls(script);
    }

    pub fn metrics(self: *const Runtime) Metrics {
        var measured: c.FoundryScriptMetrics = std.mem.zeroes(c.FoundryScriptMetrics);
        c.foundry_script_metrics(self.script, &measured);
        return .{
            .heap_used = measured.heap_used,
            .heap_peak = measured.heap_peak,
            .prepare_instructions_peak = measured.prepare_instructions_peak,
            .update_instructions_peak = measured.update_instructions_peak,
            .frame_instructions_peak = measured.frame_instructions_peak,
            .abi_calls_peak = measured.abi_calls_peak,
            .spawns_peak = measured.spawns_peak,
            .logs_peak = measured.logs_peak,
        };
    }

    pub fn failNextAllocation(self: *Runtime) void {
        if (self.script) |script| c.foundry_script_fail_next_allocation(script);
    }

    /// Test-only exhaustive failure injection, counted from the current Lua allocation.
    pub fn failAfterAllocations(self: *Runtime, successful_allocations: usize) void {
        if (self.script) |script| c.foundry_script_fail_after_allocations(script, successful_allocations);
    }

    pub fn clearAllocationFailure(self: *Runtime) void {
        if (self.script) |script| c.foundry_script_clear_allocation_failure(script);
    }

    pub fn injectResultFailure(self: *Runtime, enabled: bool) void {
        if (self.script) |script| c.foundry_script_inject_result_failure(script, @intFromBool(enabled));
    }

    pub fn injectCompileFailure(self: *Runtime, enabled: bool) void {
        if (self.script) |script| c.foundry_script_inject_compile_failure(script, @intFromBool(enabled));
    }

    pub fn teardown(self: *Runtime) !void {
        const script = self.script orelse return error.NotInitialized;
        if (c.foundry_script_teardown(script) != c.FOUNDRY_SCRIPT_OK) return error.TeardownFailed;
        c.foundry_script_destroy(script);
        self.script = null;
    }

    pub fn diagnostic(self: *const Runtime) []const u8 {
        const script = self.script orelse return "";
        var length: usize = 0;
        const text = c.foundry_script_diagnostic(script, &length);
        return text[0..length];
    }
};

pub const Fixture = Runtime;

pub const Descriptor = manager.Descriptor;
pub const Manager = manager.Manager;
pub const Limits = manager.Limits;
pub const Poll = manager.Poll;
pub const Reload = manager.Reload;
pub const Slot = manager.Slot;
pub const Status = manager.Status;
pub const Loaded = manager.Loaded;
pub const SavedState = manager.SavedState;

const manager = @import("manager.zig");

test {
    _ = @import("adversarial_tests.zig");
    _ = @import("binding_tests.zig");
    _ = @import("described_tests.zig");
    _ = @import("frame_tests.zig");
    _ = @import("job_tests.zig");
    _ = @import("made_tests.zig");
    _ = @import("module_tests.zig");
    _ = @import("language_tests.zig");
    _ = @import("manager_tests.zig");
    _ = manager;
}

test "text execution uses only the allowlisted environment" {
    var runtime: Runtime = .{};
    try runtime.init(std.testing.allocator, .{});
    defer runtime.deinit();

    const source = "return (type(1) == 'number' and type(io) == 'nil' and type(os) == 'nil' and type(package) == 'nil' and type(debug) == 'nil' and type(coroutine) == 'nil' and type(load) == 'nil' and type(require) == 'nil' and type(pcall) == 'nil' and type(xpcall) == 'nil' and type(collectgarbage) == 'nil' and type(next) == 'nil' and type(rawset) == 'nil' and type(getmetatable) == 'nil' and type(setmetatable) == 'nil' and type(foundry) == 'nil' and (2 + 3))";
    try std.testing.expectEqual(@as(i64, 5), try runtime.execute(source));
}

test "ipairs walks the supplied table" {
    var runtime: Runtime = .{};
    try runtime.init(std.testing.allocator, .{});
    defer runtime.deinit();

    const source = "local values = {4, 5}; local total = 0; for _, value in ipairs(values) do total = total + value end return total";
    try std.testing.expectEqual(@as(i64, 9), try runtime.execute(source));
}

test "pairs walks integers ascending then strings by byte order" {
    var runtime: Runtime = .{};
    try runtime.init(std.testing.allocator, .{});
    defer runtime.deinit();

    // The same table contents must be visited in the same order on every machine (I9), so
    // the walk is over a sorted snapshot rather than the hash table's own layout.
    const source =
        \\local t = { b = 1, a = 2, [3] = 3, [1] = 4, B = 5, ["a b"] = 6 }
        \\local order = ""
        \\for key, value in pairs(t) do order = order .. tostring(key) .. "=" .. tostring(value) .. "," end
        \\assert(order == "1=4,3=3,B=5,a=2,a b=6,b=1,", order)
        \\return 1
    ;
    try std.testing.expectEqual(@as(i64, 1), try runtime.execute(source));

    // Two runs of the same construction agree, and a key kind the snapshot cannot order
    // is refused rather than silently walked in address order.
    try std.testing.expectEqual(@as(i64, 1), try runtime.execute(source));
    try std.testing.expectError(error.RuntimeFailed, runtime.execute("for k in pairs({[1.5] = 1}) do end return 1"));
    try std.testing.expect(std.mem.indexOf(u8, runtime.diagnostic(), "invalid_argument") != null);
}

test "the math, string and select helpers are bounded and locale-independent" {
    var runtime: Runtime = .{};
    try runtime.init(std.testing.allocator, .{});
    defer runtime.deinit();

    const source =
        \\assert(math.abs(-3) == 3 and math.floor(2.7) == 2 and math.ceil(2.1) == 3)
        \\assert(math.min(4, 2, 9) == 2 and math.max(4, 2, 9) == 9 and math.sqrt(9) == 3)
        \\assert(math.random == nil and math.randomseed == nil)
        \\assert(string.len("abc") == 3 and string.sub("abcdef", 2, 3) == "bc")
        \\assert(string.sub("abcdef", -2) == "ef" and string.upper("aZ") == "AZ" and string.lower("Az") == "az")
        \\assert(string.byte("A") == 65 and string.char(65, 66) == "AB")
        \\assert(string.format == nil and string.rep == nil and string.gsub == nil and string.dump == nil)
        \\assert(select("#", 1, 2, 3) == 3 and select(2, "a", "b", "c") == "b" and select(-1, "a", "b") == "b")
        \\assert(tostring(4611686018427387904 * 2 - 1) == "9223372036854775807")
        \\return 1
    ;
    try std.testing.expectEqual(@as(i64, 1), try runtime.execute(source));

    // A string method would mean a metatable on every string, and a metatable on every
    // string is a route to whatever library installed it.
    try std.testing.expectError(error.RuntimeFailed, runtime.execute("return (\"x\"):len()"));
}

test "instruction hook stops runaway text" {
    var config: Config = .{};
    config.instruction_limit = 1000;
    config.prepare_instruction_limit = 1000;
    config.hook_period = 10;
    var runtime: Runtime = .{};
    try runtime.init(std.testing.allocator, config);
    defer runtime.deinit();

    const source = "local n = 0 while true do n = n + 1 end return n";
    try std.testing.expectError(error.InstructionLimit, runtime.execute(source));
    try std.testing.expectEqual(@as(i64, 1), try runtime.execute("return 1"));
}

test "recursive text fails inside the protected bridge" {
    var runtime: Runtime = .{};
    try runtime.init(std.testing.allocator, .{});
    defer runtime.deinit();

    const source = "local function f() return f() end return f()";
    if (runtime.execute(source)) |_| {
        return error.TestExpectedFailure;
    } else |failure| {
        try std.testing.expect(failure == error.RuntimeFailed or failure == error.InstructionLimit);
    }
    try std.testing.expectEqual(@as(i64, 2), try runtime.execute("return 2"));
}

test "bootstrap allocation failure is contained" {
    var config: Config = .{};
    config.fail_after_allocations = 0;
    var runtime: Runtime = .{};
    try std.testing.expectError(error.BootstrapFailed, runtime.init(std.testing.allocator, config));
}

test "source bounds are reported as invalid arguments" {
    var runtime: Runtime = .{};
    try runtime.init(std.testing.allocator, .{});
    defer runtime.deinit();

    const embedded_nul = [_]u8{ 'r', 'e', 't', 'u', 'r', 'n', ' ', '1', 0 };
    try std.testing.expectError(error.InvalidArgument, runtime.execute(embedded_nul[0..]));
    try std.testing.expectError(error.InvalidArgument, runtime.execute(""));

    const too_large = try std.testing.allocator.alloc(u8, 256 * 1024 + 1);
    defer std.testing.allocator.free(too_large);
    @memset(too_large, ' ');
    try std.testing.expectError(error.InvalidArgument, runtime.execute(too_large));
}

test "hook periods that do not fit Lua's int are refused" {
    var config: Config = .{};
    config.hook_period = @as(u32, @intCast(std.math.maxInt(c_int))) + 1;
    var runtime: Runtime = .{};
    try std.testing.expectError(error.InvalidArgument, runtime.init(std.testing.allocator, config));
}

test "heap quota rejects a finite allocation and recovers" {
    var config: Config = .{};
    config.heap_limit = 64 * 1024;
    config.instruction_limit = 1_000_000;
    var runtime: Runtime = .{};
    try runtime.init(std.testing.allocator, config);
    defer runtime.deinit();

    const source = "local values = {}; for i = 1, 20000 do values[i] = i end return 1";
    try std.testing.expectError(error.MemoryLimit, runtime.execute(source));
    try std.testing.expectEqual(@as(i64, 2), try runtime.execute("return 2"));
}

test "where a script's memory lies decides nothing, though its keys are objects" {
    // Keys with no order but their addresses, coming and going: Lua hashes them, and so decides when to
    // make the table again and how long.
    const churn =
        \\local t, ring, all = {}, {}, { string.len, string.sub, math.floor, math.abs }
        \\for i = 1, 12000 do
        \\    local k = i % 50 == 0 and all[i // 50 % 4 + 1] or {}
        \\    t[k] = i
        \\    local at = i % 700 + 1
        \\    if ring[at] then t[ring[at]] = nil end
        \\    ring[at] = k
        \\end
        \\return 1
    ;
    const memory = try std.testing.allocator.alloc(u8, 3 << 20);
    defer std.testing.allocator.free(memory);
    var first: ?Metrics = null;
    for (0..4) |i| {
        var block: std.heap.FixedBufferAllocator = .init(memory[i * 7 * 16 ..]);
        var runtime: Runtime = .{};
        try runtime.init(block.allocator(), .{ .heap_limit = 1 << 20, .instruction_limit = 10_000_000 });
        defer runtime.deinit();
        _ = try runtime.execute(churn);
        const measured = runtime.metrics();
        if (first) |same| {
            try std.testing.expectEqual(same.heap_peak, measured.heap_peak);
            try std.testing.expectEqual(same.heap_used, measured.heap_used);
        } else first = measured;
    }
}

test "a script's limit is what it asked for, whatever its pieces take" {
    // The smallest tables there are, of which each piece's head and rounding are nearly half again.
    const source = "local last for i = 1, 1000000 do last = { last } end return 1";
    var runtime: Runtime = .{};
    try runtime.init(std.testing.allocator, .{ .heap_limit = 1 << 20, .instruction_limit = 100_000_000 });
    defer runtime.deinit();
    try std.testing.expectError(error.MemoryLimit, runtime.execute(source));
    try std.testing.expect(runtime.metrics().heap_peak > (1 << 20) * 19 / 20);

    // And more than a heap can be is refused before anything is made.
    var none: Runtime = .{};
    try std.testing.expectError(error.InvalidArgument, none.init(std.testing.allocator, .{ .heap_limit = c.FOUNDRY_SCRIPT_HEAP_MOST / 2 + 1 }));
}

test "one shared budget bounds every VM a host runs" {
    var budget: Budget = .{ .limit = 256 * 1024, .used = 0, .peak = 0 };
    var first: Runtime = .{};
    try first.init(std.testing.allocator, .{ .budget = &budget });
    const after_first = budget.used;
    try std.testing.expect(after_first > 0);

    // The second VM is charged against what the first already holds, so a host cannot buy
    // more memory by opening more VMs.
    var second: Runtime = .{};
    try second.init(std.testing.allocator, .{ .budget = &budget });
    defer second.deinit();
    try std.testing.expect(budget.used > after_first);
    try std.testing.expectError(error.MemoryLimit, second.execute("local t = {}; for i = 1, 20000 do t[i] = i end return 1"));

    // And a closed VM gives back exactly what it took, rather than leaking the accounting.
    // The first VM ran nothing, so its charge is still the whole of `after_first`.
    const before_release = budget.used;
    first.deinit();
    try std.testing.expectEqual(before_release - after_first, budget.used);
    try std.testing.expectEqual(@as(i64, 3), try second.execute("return 3"));
}

test "allocation refusal is contained at every early index" {
    const sanity_ceiling = 4096;
    var fail_index: usize = 0;
    var succeeded = false;
    while (fail_index < sanity_ceiling) : (fail_index += 1) {
        var config: Config = .{};
        config.fail_after_allocations = fail_index;
        var runtime: Runtime = .{};
        if (runtime.init(std.testing.allocator, config)) |_| {
            defer runtime.deinit();
            if (runtime.execute("return 7")) |value| {
                try std.testing.expectEqual(@as(i64, 7), value);
                succeeded = true;
                break;
            } else |failure| {
                try std.testing.expectEqual(error.MemoryLimit, failure);
            }
        } else |failure| {
            try std.testing.expectEqual(error.BootstrapFailed, failure);
        }
    }
    try std.testing.expect(succeeded);
}

test "double initialization is refused without leaking" {
    var runtime: Runtime = .{};
    try runtime.init(std.testing.allocator, .{});
    defer runtime.deinit();
    try std.testing.expectError(error.AlreadyInitialized, runtime.init(std.testing.allocator, .{}));
}

test "execution allocation failure is contained" {
    var runtime: Runtime = .{};
    try runtime.init(std.testing.allocator, .{});
    defer runtime.deinit();

    const source = "local value = {}; for i = 1, 100 do value[i] = i end return 1";
    runtime.failNextAllocation();
    try std.testing.expectError(error.MemoryLimit, runtime.execute(source));
    runtime.clearAllocationFailure();
    try std.testing.expectEqual(@as(i64, 9), try runtime.execute("return 9"));
}

test "compile and result failures are reported" {
    var runtime: Runtime = .{};
    try runtime.init(std.testing.allocator, .{});
    defer runtime.deinit();

    const bad_source = "return (";
    try std.testing.expectError(error.CompileFailed, runtime.execute(bad_source));
    try std.testing.expectEqual(@as(i64, 2), try runtime.execute("return 2"));
    const bad_result = "return {}";
    try std.testing.expectError(error.ResultFailed, runtime.execute(bad_result));
    try std.testing.expectEqual(@as(i64, 3), try runtime.execute("return 3"));
    runtime.injectResultFailure(true);
    try std.testing.expectError(error.ResultFailed, runtime.execute("return 1"));
    runtime.injectResultFailure(false);
    runtime.injectCompileFailure(true);
    try std.testing.expectError(error.MemoryLimit, runtime.execute("return 1"));
    runtime.injectCompileFailure(false);
    const binary = "\x1bLua";
    try std.testing.expectError(error.CompileFailed, runtime.execute(binary));
}

test "non-string errors have stable diagnostics" {
    var runtime: Runtime = .{};
    try runtime.init(std.testing.allocator, .{});
    defer runtime.deinit();

    try std.testing.expectError(error.RuntimeFailed, runtime.execute("error({})"));
    const diagnostic = runtime.diagnostic();
    try std.testing.expect(std.mem.indexOf(u8, diagnostic, "table") != null);
    try std.testing.expect(std.mem.indexOf(u8, diagnostic, "0x") == null);
    try std.testing.expectEqual(@as(i64, 4), try runtime.execute("return 4"));
}

test "teardown failure injection does not cross the host boundary" {
    var config: Config = .{};
    config.inject_teardown_failure = true;
    var runtime: Runtime = .{};
    try runtime.init(std.testing.allocator, config);
    defer runtime.deinit();

    try std.testing.expectError(error.TeardownFailed, runtime.teardown());
}
