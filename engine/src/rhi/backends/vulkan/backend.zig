//! The Vulkan backend (ADR-0033, ADR-0037, ADR-0038), built in M13.
//!
//! **What exists through Step 7:** the system loader and dispatch tables; a validated device and
//! submission timeline; resources, copies and completion-backed retirement; SPIR-V shader modules,
//! persistent descriptor sets, layouts and monolithic graphics pipelines; dynamic-rendering passes;
//! and the frame ring, with an offscreen target on a headless device and a FIFO swapchain on a
//! window's (§8). The whole of `interface.check` holds, so every `-Drhi=vulkan` test builds against
//! this file, and since Step 8 both samples draw through it (`docs/design/vulkan.md` §11).
//!
//! **Ownership.** A `Device` owns, in creation order: the loader, the instance, the validation
//! messenger, the surface, the logical device, the timeline semaphore, the command pool, and on a
//! window's device the slots' acquire semaphores and the swapchain with its views and present-wait
//! semaphores. `teardown` releases whichever of those exist, newest first, and closes the loader
//! last, so a failed initialization and an ordinary `deinit` leave through the same code.
//!
//! **Completion.** Every submission signals the device's one timeline semaphore with its own
//! serial, the strictly increasing number `lifetime.Timeline` gives it. Waiting for serial S is
//! waiting for the semaphore to reach S, and since the queue executes in submission order that
//! covers everything before S as well. A command buffer is begun again only once a wait or a poll
//! has seen its submission finish, or when it never reached the queue.
//!
//! Design: `docs/design/vulkan.md` §§4–8.

const std = @import("std");
const builtin = @import("builtin");
const core = @import("core");
const platform = @import("platform");

const command = @import("../../command.zig");
const format = @import("../../format.zig");
const interface = @import("../../interface.zig");
const lifetime = @import("../../lifetime.zig");
const pipeline = @import("../../pipeline.zig");
const resource = @import("../../resource.zig");
const dispatch = @import("dispatch.zig");
const layout = @import("layout.zig");
const memory = @import("memory.zig");
const selection = @import("selection.zig");
const spirv = @import("spirv.zig");
const vk = @import("vk.zig");
const c = vk.c;

const Allocator = std.mem.Allocator;
const assert = core.assert;
const log = core.log.scoped(.rhi);

pub const Validation = enum {
    /// No layer and no messenger. What `init` uses outside a test build.
    off,
    /// `VK_LAYER_KHRONOS_validation` with synchronization validation, reported through
    /// `core.log`. Initialization fails if any of it is unavailable, rather than running
    /// unvalidated (ADR-0038). Errors are logged at error level, so Zig's test runner fails a test
    /// that provokes one.
    required,
};

/// The points initialization can be made to fail at, in the order it reaches them.
pub const Stage = enum {
    open_loader,
    load_global,
    instance_version,
    instance_layers,
    instance_extensions,
    create_instance,
    load_instance,
    create_messenger,
    create_surface,
    enumerate_devices,
    select_device,
    create_device,
    load_device,
    create_timeline,
    create_command_pool,
    create_empty_set_layout,
    /// The first swapchain of a device created for a window.
    create_swapchain,
};

/// How a device is brought up. `init` takes the defaults, except in a test build.
pub const Options = struct {
    validation: Validation = .off,
    /// The layer `.required` validation asks for. Test only: naming one that is not installed is
    /// how the refusal is exercised on a machine that has the real one.
    validation_layer: [:0]const u8 = "VK_LAYER_KHRONOS_validation",
    /// Test only: the stage whose call is replaced by `fail_with`, so its cleanup runs on a
    /// healthy driver (`vulkan.md` §7). Never set outside a test.
    fail_at: ?Stage = null,
    fail_with: c.VkResult = c.VK_ERROR_INITIALIZATION_FAILED,
};

/// Results a test can make the next call return, each consumed by the call it names.
pub const Faults = struct {
    submit: ?c.VkResult = null,
    /// The next `beginFrame` fails with this before acquiring anything, as the null backend's does.
    begin_frame: ?interface.FrameError = null,
    /// The next `endFrame` returns this after leaving its marker, as the null backend's does.
    end_frame: ?interface.FrameError = null,
    /// The next frame-closing marker submission gets this result instead of its Vulkan call.
    marker: ?c.VkResult = null,
    /// The next presentation call named reports this result (§8's table).
    presentation: ?PresentationFault = null,
    /// The next resource creation that reaches `stage` gets `result` instead of its Vulkan call.
    resource: ?ResourceFault = null,
};

/// The Vulkan calls creating a resource makes, in the order it makes them.
pub const ResourceStage = enum {
    create_buffer,
    create_image,
    allocate_memory,
    bind_memory,
    map_memory,
    create_view,
    create_sampler,
    initial_transition,
    create_shader,
    create_bind_group_layout,
    create_descriptor_pool,
    allocate_descriptor_set,
    create_pipeline_layout,
    create_render_pipeline,
};

pub const ResourceFault = struct { stage: ResourceStage, result: c.VkResult };

/// The presentation calls a test can make fail.
pub const PresentationCall = enum { create_swapchain, acquire, present };

/// The driver results §8 gives an outcome, named so a windowed test needs no Vulkan header. An
/// injected acquisition that would have acquired nothing makes no call; an injected suboptimal
/// acquisition, and every injected presentation, makes the real call and reports this instead, so
/// that what Vulkan consumed is what a real result of that kind would have consumed.
pub const PresentationResult = enum {
    suboptimal,
    out_of_date,
    timeout,
    surface_lost,
    device_lost,
    out_of_memory,

    fn native(self: PresentationResult) c.VkResult {
        return switch (self) {
            .suboptimal => c.VK_SUBOPTIMAL_KHR,
            .out_of_date => c.VK_ERROR_OUT_OF_DATE_KHR,
            .timeout => c.VK_TIMEOUT,
            .surface_lost => c.VK_ERROR_SURFACE_LOST_KHR,
            .device_lost => c.VK_ERROR_DEVICE_LOST,
            .out_of_memory => c.VK_ERROR_OUT_OF_DEVICE_MEMORY,
        };
    }
};

pub const PresentationFault = struct { call: PresentationCall, result: PresentationResult };

/// One image of the current swapchain. Its present-wait semaphore belongs to the image, never to
/// a frame slot: acquiring the index again is the only evidence Vulkan gives that the presentation
/// which waited on it consumed it (§8).
const SwapchainImage = struct {
    image: c.VkImage,
    view: c.VkImageView = null,
    present_wait: c.VkSemaphore = null,
};

/// What the validation messenger has reported. Counted atomically, because a layer may call
/// back from a thread of its own.
pub const Messages = struct {
    errors: std.atomic.Value(u32) = .init(0),
    warnings: std.atomic.Value(u32) = .init(0),
    infos: std.atomic.Value(u32) = .init(0),
};

/// The physical device a `Device` runs on, as the driver described it.
pub const Adapter = struct {
    name_buf: [256]u8 = @splat(0),
    device_type: selection.DeviceType = .other,
    vendor_id: u32 = 0,
    device_id: u32 = 0,
    api_version: u32 = 0,
    driver_version: u32 = 0,

    pub fn name(self: *const Adapter) []const u8 {
        return std.mem.sliceTo(&self.name_buf, 0);
    }
};

// -- stored state ---------------------------------------------------------------------

const BufferState = struct {
    desc: resource.BufferDesc,
    native: c.VkBuffer,
    allocation: c.VkDeviceMemory,
    /// The persistent mapping of an upload or readback buffer; null for device-local memory,
    /// which is never mapped whatever its heap allows (§5.2).
    mapped: ?[*]u8,
    /// The memory is not host-coherent, so writes are flushed and readbacks invalidated.
    explicit_sync: bool,
    /// The newest recording that wrote it by a copy, or 0. A later transfer in the same recording
    /// is isolated from that write by a barrier, which the queue needs and the RHI does not ask for.
    last_write: u64 = 0,
};

const TextureState = struct {
    desc: resource.TextureDesc,
    /// The device's surface handle, which the frame loop owns and a caller cannot destroy.
    is_surface: bool = false,
    /// Backed by a swapchain image, which alone may enter the present layout.
    swapchain: bool = false,
    image: c.VkImage,
    view: c.VkImageView,
    /// A cube's or an array's 2D view of each layer's first level, for drawing into one layer
    /// (ADR-0084). Empty for a `d2`, which is drawn into through `view`. Owned by the device's
    /// allocator.
    layer_views: []c.VkImageView = &.{},
    allocation: c.VkDeviceMemory,
    /// As `BufferState.last_write`.
    last_write: u64 = 0,
};

const SamplerState = struct { native: c.VkSampler, desc: resource.SamplerDesc };

const ShaderState = struct {
    native: c.VkShaderModule,
    /// Retained only to validate entry-point stage/name before pipeline creation. The driver
    /// copied the code during `vkCreateShaderModule`; no command ever reads this slice.
    bytes: []align(4) u8,
};

/// Native set layouts are shared by their public handle, every allocated set and every
/// pipeline-layout backing that names them. The small owner allocation stays until device
/// teardown so refcount cascades never leave dangling bookkeeping pointers.
const BindGroupLayoutBacking = struct {
    native: c.VkDescriptorSetLayout,
    entries: []pipeline.BindGroupLayoutEntry,
    refs: usize = 1,
    released: bool = false,
};

const BindGroupLayoutState = struct { backing: *BindGroupLayoutBacking };

const DescriptorPool = struct {
    native: c.VkDescriptorPool,
    live_sets: u32 = 0,
};

const BindGroupState = struct {
    native: c.VkDescriptorSet,
    pool: *DescriptorPool,
    layout: *BindGroupLayoutBacking,
    entries: []pipeline.BindGroupEntry,
};

/// A render pipeline retains this independently of the public pipeline-layout handle.
const PipelineLayoutBacking = struct {
    native: c.VkPipelineLayout,
    groups: []?*BindGroupLayoutBacking,
    inline_constant_bytes: u32,
    refs: usize = 1,
    released: bool = false,
};

const PipelineLayoutState = struct { backing: *PipelineLayoutBacking };

const RenderPipelineState = struct {
    native: c.VkPipeline,
    layout: *PipelineLayoutBacking,
    primitive: pipeline.PrimitiveState,
    /// Enabled bias is dynamic state (`shadows-local.md` §3), so binding the pipeline sets this.
    depth_bias: ?pipeline.DepthBias,
};

/// What a destroyed resource leaves behind until the recordings that could use it finish. The
/// staging buffer a repacked copy made is retired the same way, after that one recording.
const Retired = union(enum) {
    buffer: struct { native: c.VkBuffer, allocation: c.VkDeviceMemory },
    texture: struct { image: c.VkImage, view: c.VkImageView, layer_views: []c.VkImageView = &.{}, allocation: c.VkDeviceMemory },
    sampler: c.VkSampler,
    shader: ShaderState,
    bind_group_layout: *BindGroupLayoutBacking,
    bind_group: BindGroupState,
    pipeline_layout: *PipelineLayoutBacking,
    render_pipeline: RenderPipelineState,

    fn release(self: Retired, dev: *Device) void {
        const fns = &dev.device_fns;
        switch (self) {
            .buffer => |b| {
                fns.vkDestroyBuffer(dev.device, b.native, null);
                dev.freeMemory(b.allocation);
            },
            .texture => |t| {
                for (t.layer_views) |view| fns.vkDestroyImageView(dev.device, view, null);
                if (t.layer_views.len > 0) dev.gpa.free(t.layer_views);
                fns.vkDestroyImageView(dev.device, t.view, null);
                fns.vkDestroyImage(dev.device, t.image, null);
                dev.freeMemory(t.allocation);
            },
            .sampler => |sampler| fns.vkDestroySampler(dev.device, sampler, null),
            .shader => |shader| {
                fns.vkDestroyShaderModule(dev.device, shader.native, null);
                dev.gpa.free(shader.bytes);
            },
            .bind_group_layout => |backing| dev.releaseBindGroupLayout(backing),
            .bind_group => |group| {
                const freed = fns.vkFreeDescriptorSets(dev.device, group.pool.native, 1, &group.native);
                if (freed != c.VK_SUCCESS) {
                    log.warn("vulkan: freeing a descriptor set failed: {s}", .{vk.resultName(freed)});
                } else {
                    group.pool.live_sets -= 1;
                }
                dev.gpa.free(group.entries);
                dev.dropBindGroupLayout(group.layout);
            },
            .pipeline_layout => |backing| dev.releasePipelineLayout(backing),
            .render_pipeline => |render_pipeline| {
                fns.vkDestroyPipeline(dev.device, render_pipeline.native, null);
                dev.dropPipelineLayout(render_pipeline.layout);
            },
        }
    }
};

pub const Device = struct {
    gpa: Allocator,
    desc: interface.DeviceDesc,
    options: Options,
    faults: Faults = .{},

    loader: ?platform.os.Library = null,
    get_instance_proc_addr: ?dispatch.GetInstanceProcAddr = null,
    global: dispatch.Global = undefined,

    instance: c.VkInstance = null,
    /// Resolved the moment the instance exists, so a failure loading the rest of the instance
    /// table can still destroy it.
    destroy_instance: ?dispatch.Fn(c.PFN_vkDestroyInstance) = null,
    instance_fns: dispatch.Instance = undefined,

    debug_fns: dispatch.DebugUtils = undefined,
    messenger: c.VkDebugUtilsMessengerEXT = null,
    /// Whether a frame was ever handed to the presentation engine, for `teardown`.
    has_presented: bool = false,
    /// Borrowed by both messengers — the one covering instance creation and destruction, and the
    /// one for everything between — so it lives exactly as long as the device does.
    messages: Messages = .{},

    surface_fns: dispatch.Surface = undefined,
    surface: c.VkSurfaceKHR = null,

    physical: c.VkPhysicalDevice = null,
    adapter: Adapter = .{},
    queue_family: u32 = 0,

    device: c.VkDevice = null,
    device_fns: dispatch.Device = undefined,
    queue: c.VkQueue = null,
    timeline_semaphore: c.VkSemaphore = null,
    command_pool: c.VkCommandPool = null,

    /// Every submission in queue order, each holding its native command buffer until a wait or
    /// a poll has seen it finish.
    timeline: lifetime.Timeline(c.VkCommandBuffer) = .{},
    /// Sticky. A lost device is waited on for nothing and begins nothing more (§8).
    lost: bool = false,

    command_buffers: std.ArrayList(*CommandBuffer) = .empty,
    free_command_buffers: std.ArrayList(*CommandBuffer) = .empty,
    render_passes: std.ArrayList(*RenderPass) = .empty,
    free_render_passes: std.ArrayList(*RenderPass) = .empty,
    /// How many native command buffers the pool has allocated. `free_native` always has room for
    /// all of them, so returning one can never fail.
    native_count: usize = 0,
    free_native: std.ArrayList(c.VkCommandBuffer) = .empty,

    /// The chosen device's limits and memory types, read once when it is chosen.
    limits: c.VkPhysicalDeviceLimits = undefined,
    /// `samplerAnisotropy`, enabled when the device has it; it is not part of the floor.
    sampler_anisotropy: bool = false,
    memory_types: [32]memory.TypeFlags = @splat(.{}),
    memory_type_count: u32 = 0,
    /// Live `VkDeviceMemory` allocations, held under `maxMemoryAllocationCount` (§5.2).
    allocations: u32 = 0,
    /// Test only: what `capabilities` reports as `unified_memory`, so both of the renderer's
    /// memory paths can be exercised on one machine.
    unified_override: ?bool = null,

    buffers: core.HandlePool(resource.Buffer, BufferState) = .empty,
    textures: core.HandlePool(resource.Texture, TextureState) = .empty,
    samplers: core.HandlePool(resource.Sampler, SamplerState) = .empty,
    shaders: core.HandlePool(resource.ShaderModule, ShaderState) = .empty,
    bind_group_layouts: core.HandlePool(pipeline.BindGroupLayout, BindGroupLayoutState) = .empty,
    bind_groups: core.HandlePool(pipeline.BindGroup, BindGroupState) = .empty,
    pipeline_layouts: core.HandlePool(pipeline.PipelineLayout, PipelineLayoutState) = .empty,
    pipelines: core.HandlePool(pipeline.RenderPipeline, RenderPipelineState) = .empty,
    descriptor_pools: std.ArrayList(*DescriptorPool) = .empty,
    bind_group_layout_backings: std.ArrayList(*BindGroupLayoutBacking) = .empty,
    pipeline_layout_backings: std.ArrayList(*PipelineLayoutBacking) = .empty,
    /// The immutable empty layout occupies holes without renumbering later descriptor sets.
    empty_set_layout: c.VkDescriptorSetLayout = null,
    tearing_down: bool = false,
    retired: lifetime.Retirement(Retired) = .{},

    /// The stable handle every frame draws into: an offscreen target on a headless device.
    surface_texture: resource.TextureHandle = .none,
    surface_format: format.TextureFormat = .bgra8_unorm_srgb,
    frame_index: u64 = 0,
    frame_slot: u32 = 0,
    in_frame: bool = false,
    /// The marker each slot's previous frame left, or 0: what reusing the slot waits through.
    slot_markers: [max_frames_in_flight]u64 = @splat(0),
    /// Sticky, like `lost`: no automatic surface reconstruction (§8).
    surface_lost: bool = false,

    // Presentation, on a device created for a window (§8). Unused offscreen.
    swapchain_fns: dispatch.Swapchain = undefined,
    swapchain: c.VkSwapchainKHR = null,
    swapchain_images: []SwapchainImage = &.{},
    /// The color space negotiated with `surface_format`, kept for the device's lifetime.
    color_space: c.VkColorSpaceKHR = c.VK_COLOR_SPACE_SRGB_NONLINEAR_KHR,
    /// The image usage every swapchain is built with, fixed when the first one is.
    swapchain_usage: c.VkImageUsageFlags = 0,
    /// One per frame slot, handed to the acquisition that slot makes and consumed by the first
    /// submission of that frame to use the image, or else by the frame's marker.
    acquire_semaphores: [max_frames_in_flight]c.VkSemaphore = @splat(null),
    /// The image the open frame draws into.
    acquired: ?u32 = null,
    /// The open frame's acquire semaphore is signalled, or will be, and nothing has consumed it.
    acquire_pending: bool = false,
    /// A submission of the open frame that reached the queue drew into its image.
    frame_drew: bool = false,
    /// An image a frame acquired and drew nothing into, kept unpresented for the next frame (§8).
    held: ?u32 = null,
    /// The swapchain is built again before the next acquisition.
    rebuild_pending: bool = false,
    /// A zero extent was asked for: no frame opens until a nonzero one is.
    suspended: bool = false,
    /// The extent the host last asked for, which decides the swapchain's where the surface lets it.
    requested_extent: resource.Extent2D = .{ .width = 0, .height = 0 },

    /// In a test build validation is required, so every `-Drhi=vulkan` test that reaches a
    /// device through `rhi` runs validated, not only this file's own: a renderer's readback that
    /// provokes an error fails like a backend test does (`docs/design/meshes.md`, Step 7).
    pub fn init(gpa: Allocator, desc: interface.DeviceDesc) interface.InitError!*Device {
        return initWith(gpa, desc, .{ .validation = if (builtin.is_test) .required else .off });
    }

    pub fn initWith(gpa: Allocator, desc: interface.DeviceDesc, options: Options) interface.InitError!*Device {
        assert.debugOnly(
            desc.frames_in_flight >= 1 and desc.frames_in_flight <= max_frames_in_flight,
            "frames_in_flight must be 1..{d}, got {d}",
            .{ max_frames_in_flight, desc.frames_in_flight },
        );
        const wsi = try surfaceExtension(desc.surface);

        const self = try gpa.create(Device);
        self.* = .{ .gpa = gpa, .desc = desc, .options = options };
        errdefer self.teardown();

        try self.openLoader();
        try self.createInstance(wsi);
        if (options.validation == .required) try self.createMessenger();
        if (wsi != null) try self.createSurface();
        try self.chooseDevice(wsi != null);
        try self.createDevice(wsi != null);
        try self.createQueueObjects();
        try self.createEmptySetLayout();
        if (wsi == null) try self.createOffscreenSurface() else try self.createPresentation();

        log.info("rhi backend: vulkan on '{s}' ({t}, Vulkan {d}.{d}), queue family {d}, {s}{s}", .{
            self.adapter.name(),
            self.adapter.device_type,
            selection.versionMajor(self.adapter.api_version),
            selection.versionMinor(self.adapter.api_version),
            self.queue_family,
            if (wsi != null) "presenting" else "offscreen",
            if (options.validation == .required) ", validation required" else "",
        });
        return self;
    }

    pub fn capabilities(self: *Device) command.Capabilities {
        const limits = &self.limits;
        return .{
            .max_texture_dimension = limits.maxImageDimension2D,
            .max_bind_groups = pipeline.max_bind_groups,
            .max_inline_constant_bytes = pipeline.max_inline_constant_bytes,
            .max_vertex_buffers = pipeline.max_vertex_buffers,
            .unified_memory = self.unified_override orelse memory.unified(self.memory_types[0..self.memory_type_count]),
            // SPIR-V is compiled at build time; there is no runtime compiler (ADR-0038).
            .runtime_shader_compilation = false,
            .surface_format = self.surface_format,
            .uniform_buffer_offset_alignment = @intCast(limits.minUniformBufferOffsetAlignment),
            .storage_buffer_offset_alignment = @intCast(limits.minStorageBufferOffsetAlignment),
            .max_uniform_buffer_binding_size = limits.maxUniformBufferRange,
            .max_storage_buffer_binding_size = limits.maxStorageBufferRange,
        };
    }

    /// Waits for everything submitted, discards what was never submitted, waits for the queue to
    /// go idle, and releases the lot.
    pub fn deinit(self: *Device) void {
        self.waitIdle();
        // A recording never submitted never will be; nothing it could use waits for it any longer.
        for (self.command_buffers.items) |cb| {
            if (cb.open) {
                self.timeline.discard(cb.recording);
                cb.open = false;
            }
        }
        self.collect();
        if (!self.lost) {
            // The timeline covers submissions. Queue idleness after it is the boundary §8 names for
            // teardown; with nothing presented yet it adds no wait, and it is where that wait will be.
            const idle = self.device_fns.vkDeviceWaitIdle(self.device);
            if (idle == c.VK_ERROR_DEVICE_LOST) self.markLost("vkDeviceWaitIdle", false);
        }
        self.teardown();
    }

    /// Waits until the queue has finished everything submitted so far and recycles what that frees.
    /// It finishes nothing that was never submitted, and waits for nothing on a lost device.
    pub fn waitIdle(self: *Device) void {
        self.waitThrough(self.timeline.submitted);
    }

    fn waitThrough(self: *Device, serial: u64) void {
        if (!self.lost and self.timeline.waitTarget(serial) != null) {
            const info: c.VkSemaphoreWaitInfo = .{
                .sType = c.VK_STRUCTURE_TYPE_SEMAPHORE_WAIT_INFO,
                .semaphoreCount = 1,
                .pSemaphores = &self.timeline_semaphore,
                .pValues = &serial,
            };
            const waited = self.device_fns.vkWaitSemaphores(self.device, &info, std.math.maxInt(u64));
            if (waited == c.VK_SUCCESS) {
                self.timeline.complete(serial);
            } else if (waited == c.VK_ERROR_DEVICE_LOST) {
                self.markLost("vkWaitSemaphores", false);
            } else {
                log.warn("vulkan: waiting for submission {d} failed: {s}; nothing it used is released", .{
                    serial,
                    vk.resultName(waited),
                });
            }
        }
        self.collect();
    }

    /// Records whatever the queue has already finished, without waiting.
    fn poll(self: *Device) void {
        if (self.lost or self.timeline.completed == self.timeline.submitted) return;
        var value: u64 = 0;
        const read = self.device_fns.vkGetSemaphoreCounterValue(self.device, self.timeline_semaphore, &value);
        if (read == c.VK_SUCCESS) {
            self.timeline.complete(value);
        } else if (read == c.VK_ERROR_DEVICE_LOST) {
            self.markLost("vkGetSemaphoreCounterValue", false);
        }
        self.collect();
    }

    /// Returns every finished submission's command buffer to the free list, then releases every
    /// retired backing no unfinished recording could still use.
    fn collect(self: *Device) void {
        while (self.timeline.popCompleted()) |submission| {
            // A frame's marker submits no command buffer.
            if (submission.token != null) self.free_native.appendAssumeCapacity(submission.token);
        }
        const through = self.timeline.resolvedThrough();
        while (self.retired.next(through)) |backing| backing.release(self);
    }

    /// Backings destroyed and not yet released. Not part of the interface; tests read it.
    pub fn retiredCount(self: *const Device) usize {
        return self.retired.count();
    }

    fn markLost(self: *Device, comptime what: []const u8, was_injected: bool) void {
        if (!self.lost) {
            // Injected by a test, which expects it; an error-level line would fail that test.
            if (was_injected) {
                log.warn("vulkan: device lost at " ++ what ++ " (injected)", .{});
            } else {
                log.err("vulkan: device lost at " ++ what ++ "; nothing more can be rendered", .{});
            }
        }
        self.lost = true;
    }

    // -- resources -----------------------------------------------------------------------

    /// Resources the caller owns. The surface texture is the device's and is never destroyed through
    /// its handle, so it is not one of them.
    fn liveCount(self: *const Device) usize {
        const surface = @intFromBool(self.textures.getConst(self.surface_texture) != null);
        return @as(usize, self.buffers.count()) + self.textures.count() - surface + self.samplers.count() +
            self.shaders.count() + self.bind_group_layouts.count() + self.bind_groups.count() +
            self.pipeline_layouts.count() + self.pipelines.count();
    }

    /// Makes room to retire everything live plus `extra` more, before anything is published, so a
    /// destroy can never fail, leak or release early for want of memory.
    fn reserveRetirement(self: *Device, extra: usize) Allocator.Error!void {
        try self.retired.reserve(self.gpa, self.liveCount() + extra);
    }

    /// The caller's half of a destroy is done; the backing waits for every recording begun before it.
    fn retire(self: *Device, backing: Retired) void {
        self.retired.retire(backing, self.timeline.begun);
        self.collect();
    }

    /// The result a test substituted for `stage`, consumed.
    fn injectedResource(self: *Device, stage: ResourceStage) ?c.VkResult {
        const fault = self.faults.resource orelse return null;
        if (fault.stage != stage) return null;
        self.faults.resource = null;
        return fault.result;
    }

    const Allocation = struct { memory: c.VkDeviceMemory, type_index: u32 };
    const MemoryOwner = union(enum) { buffer: c.VkBuffer, image: c.VkImage };

    /// One allocation for one resource, from the best type its requirements allow (§5.2).
    fn allocate(
        self: *Device,
        requirements: c.VkMemoryRequirements,
        dedicated: c.VkMemoryDedicatedRequirements,
        owner: MemoryOwner,
        intent: resource.MemoryIntent,
    ) interface.ResourceError!Allocation {
        if (self.allocations >= self.limits.maxMemoryAllocationCount) {
            log.warn("vulkan: {d} memory allocations already reach the device's limit", .{self.allocations});
            return error.OutOfDeviceMemory;
        }
        const type_index = memory.chooseType(self.memory_types[0..self.memory_type_count], requirements.memoryTypeBits, intent) orelse {
            log.warn("vulkan: no memory type this resource allows can serve {t}", .{intent});
            return error.OutOfDeviceMemory;
        };
        const dedicated_info: c.VkMemoryDedicatedAllocateInfo = switch (owner) {
            .buffer => |b| .{ .sType = c.VK_STRUCTURE_TYPE_MEMORY_DEDICATED_ALLOCATE_INFO, .buffer = b },
            .image => |i| .{ .sType = c.VK_STRUCTURE_TYPE_MEMORY_DEDICATED_ALLOCATE_INFO, .image = i },
        };
        const use_dedicated = dedicated.requiresDedicatedAllocation != 0 or dedicated.prefersDedicatedAllocation != 0;
        const info: c.VkMemoryAllocateInfo = .{
            .sType = c.VK_STRUCTURE_TYPE_MEMORY_ALLOCATE_INFO,
            .pNext = if (use_dedicated) &dedicated_info else null,
            .allocationSize = requirements.size,
            .memoryTypeIndex = type_index,
        };
        var allocation: c.VkDeviceMemory = null;
        const allocated = self.injectedResource(.allocate_memory) orelse
            self.device_fns.vkAllocateMemory(self.device, &info, null, &allocation);
        if (allocated != c.VK_SUCCESS) return resourceFailure(allocated, "vkAllocateMemory");
        self.allocations += 1;
        return .{ .memory = allocation, .type_index = type_index };
    }

    fn freeMemory(self: *Device, allocation: c.VkDeviceMemory) void {
        self.device_fns.vkFreeMemory(self.device, allocation, null);
        self.allocations -= 1;
    }

    const MadeBuffer = struct {
        native: c.VkBuffer,
        allocation: c.VkDeviceMemory,
        mapped: ?[*]u8,
        explicit_sync: bool,
    };

    /// A buffer bound to its own memory and, when mappable, mapped for its whole life.
    fn makeBuffer(self: *Device, size: u64, usage: u32, intent: resource.MemoryIntent) interface.ResourceError!MadeBuffer {
        const fns = &self.device_fns;
        const info: c.VkBufferCreateInfo = .{
            .sType = c.VK_STRUCTURE_TYPE_BUFFER_CREATE_INFO,
            .size = size,
            .usage = usage,
            .sharingMode = c.VK_SHARING_MODE_EXCLUSIVE,
        };
        var native: c.VkBuffer = null;
        const created = self.injectedResource(.create_buffer) orelse fns.vkCreateBuffer(self.device, &info, null, &native);
        if (created != c.VK_SUCCESS) return resourceFailure(created, "vkCreateBuffer");
        errdefer fns.vkDestroyBuffer(self.device, native, null);

        var dedicated: c.VkMemoryDedicatedRequirements = .{ .sType = c.VK_STRUCTURE_TYPE_MEMORY_DEDICATED_REQUIREMENTS };
        var requirements: c.VkMemoryRequirements2 = .{ .sType = c.VK_STRUCTURE_TYPE_MEMORY_REQUIREMENTS_2, .pNext = &dedicated };
        const asked: c.VkBufferMemoryRequirementsInfo2 = .{ .sType = c.VK_STRUCTURE_TYPE_BUFFER_MEMORY_REQUIREMENTS_INFO_2, .buffer = native };
        fns.vkGetBufferMemoryRequirements2(self.device, &asked, &requirements);

        const allocation = try self.allocate(requirements.memoryRequirements, dedicated, .{ .buffer = native }, intent);
        errdefer self.freeMemory(allocation.memory);
        const bound = self.injectedResource(.bind_memory) orelse fns.vkBindBufferMemory(self.device, native, allocation.memory, 0);
        if (bound != c.VK_SUCCESS) return resourceFailure(bound, "vkBindBufferMemory");

        var mapped: ?[*]u8 = null;
        if (intent.isMappable()) {
            var data: ?*anyopaque = null;
            const mapping = self.injectedResource(.map_memory) orelse
                fns.vkMapMemory(self.device, allocation.memory, 0, c.VK_WHOLE_SIZE, 0, &data);
            if (mapping != c.VK_SUCCESS) return resourceFailure(mapping, "vkMapMemory");
            mapped = @ptrCast(data);
        }
        return .{
            .native = native,
            .allocation = allocation.memory,
            .mapped = mapped,
            .explicit_sync = mapped != null and !self.memory_types[allocation.type_index].host_coherent,
        };
    }

    pub fn createBuffer(self: *Device, desc: resource.BufferDesc) interface.ResourceError!resource.BufferHandle {
        if (desc.size == 0 or !desc.usage.any()) return error.InvalidDescriptor;
        try self.reserveRetirement(1);
        const made = try self.makeBuffer(desc.size, bufferUsage(desc.usage), desc.memory);
        errdefer Retired.release(.{ .buffer = .{ .native = made.native, .allocation = made.allocation } }, self);
        return self.buffers.add(self.gpa, .{
            .desc = desc,
            .native = made.native,
            .allocation = made.allocation,
            .mapped = made.mapped,
            .explicit_sync = made.explicit_sync,
        });
    }

    pub fn destroyBuffer(self: *Device, handle: resource.BufferHandle) void {
        const state = self.buffers.getConst(handle) orelse return;
        const backing: Retired = .{ .buffer = .{ .native = state.native, .allocation = state.allocation } };
        _ = self.buffers.remove(handle);
        self.retire(backing);
    }

    /// The whole buffer. A readback in memory that is not host-coherent is invalidated first, so
    /// completed work's bytes are what the caller reads (§5.2).
    pub fn mapBuffer(self: *Device, handle: resource.BufferHandle) interface.MapError![]u8 {
        const state = self.buffers.getConst(handle) orelse return error.InvalidHandle;
        const bytes = state.mapped orelse return error.NotMappable;
        if (state.explicit_sync and state.desc.memory == .readback) self.syncMapping(state.allocation, .invalidate);
        return bytes[0..@intCast(state.desc.size)];
    }

    /// The mapping stays; an upload in memory that is not host-coherent is flushed, so the queue
    /// sees what was written.
    pub fn unmapBuffer(self: *Device, handle: resource.BufferHandle) void {
        const state = self.buffers.getConst(handle) orelse return;
        if (state.explicit_sync and state.desc.memory == .upload) self.syncMapping(state.allocation, .flush);
    }

    /// Always the whole mapping: a superset of any range rounded to the device's atom, and always valid.
    fn syncMapping(self: *Device, allocation: c.VkDeviceMemory, direction: enum { flush, invalidate }) void {
        const range: c.VkMappedMemoryRange = .{
            .sType = c.VK_STRUCTURE_TYPE_MAPPED_MEMORY_RANGE,
            .memory = allocation,
            .size = c.VK_WHOLE_SIZE,
        };
        const synced = switch (direction) {
            .flush => self.device_fns.vkFlushMappedMemoryRanges(self.device, 1, &range),
            .invalidate => self.device_fns.vkInvalidateMappedMemoryRanges(self.device, 1, &range),
        };
        if (synced != c.VK_SUCCESS) log.warn("vulkan: {t} of a mapping failed: {s}", .{ direction, vk.resultName(synced) });
    }

    pub fn createTexture(self: *Device, desc: resource.TextureDesc) interface.ResourceError!resource.TextureHandle {
        if (desc.size.isEmpty() or !desc.usage.any()) return error.InvalidDescriptor;
        if (!resource.isValidSampleCount(desc.sample_count)) return error.InvalidDescriptor;
        // Rules 10 and 11 for a multisampled texture, refused here as on null and on Metal:
        // Vulkan would make a sampled one, and a program would then work on two backends of three.
        if (desc.sample_count > 1) {
            const u = desc.usage;
            if (desc.mip_levels != 1 or u.sampled or u.copy_src or u.copy_dst or !(u.render_target or u.depth_stencil))
                return error.InvalidDescriptor;
        }
        if (desc.usage.sampled and desc.format.isDepth() and
            (desc.format != .depth32_float or !desc.usage.depth_stencil or desc.sample_count != 1))
            return error.InvalidDescriptor;
        const levels = @max(desc.mip_levels, 1);
        if (levels > maxMipLevels(desc.size)) return error.InvalidDescriptor;
        if (desc.size.width > self.limits.maxImageDimension2D or desc.size.height > self.limits.maxImageDimension2D) {
            return error.InvalidDescriptor;
        }
        // ADR-0084, refused here as on null and Metal, then the device's own limits.
        if (!resource.validLayers(desc)) return error.InvalidDescriptor;
        if (desc.layers > self.limits.maxImageArrayLayers) return error.InvalidDescriptor;
        if (desc.kind == .cube and desc.size.width > self.limits.maxImageDimensionCube) return error.InvalidDescriptor;
        const vk_format = vkFormat(desc.format);
        var properties: c.VkFormatProperties = undefined;
        self.instance_fns.vkGetPhysicalDeviceFormatProperties(self.physical, vk_format, &properties);
        const needed = formatFeatures(desc.usage);
        if (properties.optimalTilingFeatures & needed != needed) {
            log.warn("vulkan: this device cannot use {t} for everything texture '{s}' declares", .{ desc.format, desc.label });
            return error.UnsupportedFormat;
        }
        // The format's own sample counts, which the device limits alone do not promise (`render3d.md` §4.2).
        if (desc.sample_count > 1) {
            var image_properties: c.VkImageFormatProperties = undefined;
            const queried = self.instance_fns.vkGetPhysicalDeviceImageFormatProperties(
                self.physical,
                vk_format,
                c.VK_IMAGE_TYPE_2D,
                c.VK_IMAGE_TILING_OPTIMAL,
                imageUsage(desc.usage),
                0,
                &image_properties,
            );
            if (queried != c.VK_SUCCESS or image_properties.sampleCounts & sampleCountBit(desc.sample_count) == 0) {
                log.warn("vulkan: this device cannot make {t} with {d} samples for texture '{s}'", .{ desc.format, desc.sample_count, desc.label });
                return error.UnsupportedFormat;
            }
        }
        try self.reserveRetirement(1);

        const fns = &self.device_fns;
        const info: c.VkImageCreateInfo = .{
            .sType = c.VK_STRUCTURE_TYPE_IMAGE_CREATE_INFO,
            .flags = if (desc.kind == .cube) c.VK_IMAGE_CREATE_CUBE_COMPATIBLE_BIT else 0,
            .imageType = c.VK_IMAGE_TYPE_2D,
            .format = vk_format,
            .extent = .{ .width = desc.size.width, .height = desc.size.height, .depth = 1 },
            .mipLevels = levels,
            .arrayLayers = desc.layers,
            .samples = sampleCountBit(desc.sample_count),
            .tiling = c.VK_IMAGE_TILING_OPTIMAL,
            .usage = imageUsage(desc.usage),
            .sharingMode = c.VK_SHARING_MODE_EXCLUSIVE,
            .initialLayout = c.VK_IMAGE_LAYOUT_UNDEFINED,
        };
        var image: c.VkImage = null;
        const created = self.injectedResource(.create_image) orelse fns.vkCreateImage(self.device, &info, null, &image);
        if (created != c.VK_SUCCESS) return resourceFailure(created, "vkCreateImage");
        errdefer fns.vkDestroyImage(self.device, image, null);

        var dedicated: c.VkMemoryDedicatedRequirements = .{ .sType = c.VK_STRUCTURE_TYPE_MEMORY_DEDICATED_REQUIREMENTS };
        var requirements: c.VkMemoryRequirements2 = .{ .sType = c.VK_STRUCTURE_TYPE_MEMORY_REQUIREMENTS_2, .pNext = &dedicated };
        const asked: c.VkImageMemoryRequirementsInfo2 = .{ .sType = c.VK_STRUCTURE_TYPE_IMAGE_MEMORY_REQUIREMENTS_INFO_2, .image = image };
        fns.vkGetImageMemoryRequirements2(self.device, &asked, &requirements);

        // No RHI call maps a texture, so its memory is device-local whatever the descriptor's intent.
        const allocation = try self.allocate(requirements.memoryRequirements, dedicated, .{ .image = image }, .device_local);
        errdefer self.freeMemory(allocation.memory);
        const bound = self.injectedResource(.bind_memory) orelse fns.vkBindImageMemory(self.device, image, allocation.memory, 0);
        if (bound != c.VK_SUCCESS) return resourceFailure(bound, "vkBindImageMemory");

        // A view only for an image something reads through one — sampled, or an attachment. Vulkan
        // refuses a view of an image declared for copies alone, and nothing would use one.
        var view: c.VkImageView = null;
        errdefer if (view != null) fns.vkDestroyImageView(self.device, view, null);
        if (desc.usage.sampled or desc.usage.render_target or desc.usage.depth_stencil) {
            // Every level and the format's own aspects, as the descriptor declares them (§5.2).
            const view_info: c.VkImageViewCreateInfo = .{
                .sType = c.VK_STRUCTURE_TYPE_IMAGE_VIEW_CREATE_INFO,
                .image = image,
                .viewType = viewType(desc.kind),
                .format = vk_format,
                .subresourceRange = .{ .aspectMask = aspectMask(desc.format), .levelCount = levels, .layerCount = desc.layers },
            };
            const viewed = self.injectedResource(.create_view) orelse fns.vkCreateImageView(self.device, &view_info, null, &view);
            if (viewed != c.VK_SUCCESS) {
                view = null;
                return resourceFailure(viewed, "vkCreateImageView");
            }
        }

        // A layered render target is drawn into one layer at a time, through a 2D view of that
        // layer's first level each (ADR-0084).
        var layer_views: []c.VkImageView = &.{};
        var made: usize = 0;
        errdefer {
            for (layer_views[0..made]) |layer_view| fns.vkDestroyImageView(self.device, layer_view, null);
            if (layer_views.len > 0) self.gpa.free(layer_views);
        }
        if (desc.kind != .d2 and desc.usage.render_target) {
            layer_views = try self.gpa.alloc(c.VkImageView, desc.layers);
            for (layer_views, 0..) |*layer_view, layer| {
                const layer_info: c.VkImageViewCreateInfo = .{
                    .sType = c.VK_STRUCTURE_TYPE_IMAGE_VIEW_CREATE_INFO,
                    .image = image,
                    .viewType = c.VK_IMAGE_VIEW_TYPE_2D,
                    .format = vk_format,
                    .subresourceRange = .{ .aspectMask = aspectMask(desc.format), .levelCount = 1, .baseArrayLayer = @intCast(layer), .layerCount = 1 },
                };
                const viewed = self.injectedResource(.create_view) orelse fns.vkCreateImageView(self.device, &layer_info, null, layer_view);
                if (viewed != c.VK_SUCCESS) return resourceFailure(viewed, "vkCreateImageView");
                made += 1;
            }
        }

        const state: TextureState = .{ .desc = desc, .image = image, .view = view, .layer_views = layer_views, .allocation = allocation.memory };
        // An image starts undefined; any other declared state is reached by a transition of its own,
        // queued in order before anything that could use the texture (§5.2).
        if (desc.initial_state != .undefined) try self.transitionAtCreation(&state);
        return self.textures.add(self.gpa, state) catch |err| {
            // The transition may be queued: wait it out before the errdefers release the image.
            self.waitIdle();
            return err;
        };
    }

    fn transitionAtCreation(self: *Device, state: *const TextureState) interface.ResourceError!void {
        const cb = self.beginCommandBuffer() catch |err| return switch (err) {
            error.OutOfMemory => error.OutOfMemory,
            error.DeviceLost, error.ValidationFailed => error.OutOfDeviceMemory,
        };
        const barrier = [_]c.VkImageMemoryBarrier2{imageBarrier(state, .undefined, state.desc.initial_state)};
        const dependency: c.VkDependencyInfo = .{
            .sType = c.VK_STRUCTURE_TYPE_DEPENDENCY_INFO,
            .imageMemoryBarrierCount = barrier.len,
            .pImageMemoryBarriers = &barrier,
        };
        self.device_fns.vkCmdPipelineBarrier2(cb.native, &dependency);
        if (self.injectedResource(.initial_transition)) |result| {
            cb.discard();
            return resourceFailure(result, "queueing a texture's initial transition");
        }
        cb.submit() catch |err| return switch (err) {
            error.OutOfMemory => error.OutOfMemory,
            error.DeviceLost, error.ValidationFailed => error.OutOfDeviceMemory,
        };
    }

    pub fn destroyTexture(self: *Device, handle: resource.TextureHandle) void {
        const state = self.textures.getConst(handle) orelse return;
        // The frame loop owns the surface, not whoever holds its handle.
        if (state.is_surface) return;
        const backing: Retired = .{ .texture = .{ .image = state.image, .view = state.view, .layer_views = state.layer_views, .allocation = state.allocation } };
        _ = self.textures.remove(handle);
        self.retire(backing);
    }

    pub fn createSampler(self: *Device, desc: resource.SamplerDesc) interface.ResourceError!resource.SamplerHandle {
        if (!desc.valid()) return error.InvalidDescriptor;
        try self.reserveRetirement(1);
        // A quality request: a device without the feature, or with a lower cap, samples with
        // what it has (`resource.SamplerDesc.max_anisotropy`).
        const anisotropy: f32 = if (self.sampler_anisotropy)
            @min(@as(f32, @floatFromInt(desc.max_anisotropy)), self.limits.maxSamplerAnisotropy)
        else
            1;
        const info: c.VkSamplerCreateInfo = .{
            .sType = c.VK_STRUCTURE_TYPE_SAMPLER_CREATE_INFO,
            .magFilter = samplerFilter(desc.mag_filter),
            .minFilter = samplerFilter(desc.min_filter),
            .mipmapMode = samplerMipmap(desc.mip_filter),
            .addressModeU = samplerAddress(desc.address_u),
            .addressModeV = samplerAddress(desc.address_v),
            .addressModeW = c.VK_SAMPLER_ADDRESS_MODE_CLAMP_TO_EDGE,
            .compareEnable = if (desc.compare != null) c.VK_TRUE else c.VK_FALSE,
            .compareOp = compareFunction(desc.compare orelse .always),
            // Every level, as Metal's default clamp allows.
            .maxLod = c.VK_LOD_CLAMP_NONE,
            .anisotropyEnable = if (anisotropy > 1) c.VK_TRUE else c.VK_FALSE,
            .maxAnisotropy = anisotropy,
        };
        var native: c.VkSampler = null;
        const created = self.injectedResource(.create_sampler) orelse
            self.device_fns.vkCreateSampler(self.device, &info, null, &native);
        if (created != c.VK_SUCCESS) return resourceFailure(created, "vkCreateSampler");
        errdefer self.device_fns.vkDestroySampler(self.device, native, null);
        return self.samplers.add(self.gpa, .{ .native = native, .desc = desc });
    }

    pub fn destroySampler(self: *Device, handle: resource.SamplerHandle) void {
        const state = self.samplers.getConst(handle) orelse return;
        const native = state.native;
        _ = self.samplers.remove(handle);
        self.retire(.{ .sampler = native });
    }

    // -- shaders and persistent bindings ----------------------------------------------

    pub fn createShaderModule(self: *Device, desc: resource.ShaderModuleDesc) interface.ResourceError!resource.ShaderModuleHandle {
        spirv.validate(desc.bytes) catch {
            log.warn("vulkan: shader module '{s}' is not a bounded SPIR-V 1.6-or-earlier envelope", .{desc.label});
            return error.ShaderCompilationFailed;
        };
        try self.reserveRetirement(1);

        // VkShaderModuleCreateInfo requires a four-byte-aligned pCode even though the RHI
        // accepts an ordinary byte slice. Retaining this copy also lets pipeline creation
        // validate the selected entry without asking the driver to diagnose caller input.
        const bytes = try self.gpa.alignedAlloc(u8, .fromByteUnits(4), desc.bytes.len);
        errdefer self.gpa.free(bytes);
        @memcpy(bytes, desc.bytes);
        const info: c.VkShaderModuleCreateInfo = .{
            .sType = c.VK_STRUCTURE_TYPE_SHADER_MODULE_CREATE_INFO,
            .codeSize = bytes.len,
            .pCode = @ptrCast(bytes.ptr),
        };
        var native: c.VkShaderModule = null;
        const created = self.injectedResource(.create_shader) orelse
            self.device_fns.vkCreateShaderModule(self.device, &info, null, &native);
        if (created != c.VK_SUCCESS) return shaderFailure(created, "vkCreateShaderModule");
        errdefer self.device_fns.vkDestroyShaderModule(self.device, native, null);
        return self.shaders.add(self.gpa, .{ .native = native, .bytes = bytes });
    }

    pub fn createShaderModuleFromSource(_: *Device, _: resource.ShaderSourceDesc) interface.ResourceError!resource.ShaderModuleHandle {
        return error.RuntimeCompilationUnsupported;
    }

    pub fn destroyShaderModule(self: *Device, handle: resource.ShaderModuleHandle) void {
        const state = self.shaders.getConst(handle) orelse return;
        const retired = state.*;
        _ = self.shaders.remove(handle);
        self.retire(.{ .shader = retired });
    }

    fn releaseBindGroupLayout(self: *Device, backing: *BindGroupLayoutBacking) void {
        if (backing.released or self.tearing_down) return;
        self.device_fns.vkDestroyDescriptorSetLayout(self.device, backing.native, null);
        self.gpa.free(backing.entries);
        backing.released = true;
        backing.native = null;
    }

    fn dropBindGroupLayout(self: *Device, backing: *BindGroupLayoutBacking) void {
        assert.debugOnly(backing.refs > 0, "bind-group layout reference underflow", .{});
        backing.refs -= 1;
        if (backing.refs == 0 and !self.tearing_down) {
            self.retired.retire(.{ .bind_group_layout = backing }, self.timeline.begun);
        }
    }

    pub fn createBindGroupLayout(self: *Device, desc: pipeline.BindGroupLayoutDesc) interface.ResourceError!pipeline.BindGroupLayoutHandle {
        for (desc.entries, 0..) |entry, i| {
            if (!entry.visibility.any()) return error.InvalidDescriptor;
            for (desc.entries[0..i]) |earlier| {
                if (earlier.binding == entry.binding) return error.InvalidDescriptor;
            }
        }
        if (!layoutWithinLimits(&self.limits, desc.entries)) return error.InvalidDescriptor;
        try self.reserveRetirement(1);

        const entries = try self.gpa.dupe(pipeline.BindGroupLayoutEntry, desc.entries);
        var entries_owned_by_backing = false;
        errdefer if (!entries_owned_by_backing) self.gpa.free(entries);
        const native_entries = try self.gpa.alloc(c.VkDescriptorSetLayoutBinding, entries.len);
        defer self.gpa.free(native_entries);
        for (entries, native_entries) |entry, *native| {
            native.* = .{
                .binding = entry.binding,
                .descriptorType = descriptorType(entry.type),
                .descriptorCount = 1,
                .stageFlags = shaderStages(entry.visibility),
            };
        }
        const info: c.VkDescriptorSetLayoutCreateInfo = .{
            .sType = c.VK_STRUCTURE_TYPE_DESCRIPTOR_SET_LAYOUT_CREATE_INFO,
            .bindingCount = @intCast(native_entries.len),
            .pBindings = native_entries.ptr,
        };
        var native: c.VkDescriptorSetLayout = null;
        const created = self.injectedResource(.create_bind_group_layout) orelse
            self.device_fns.vkCreateDescriptorSetLayout(self.device, &info, null, &native);
        if (created != c.VK_SUCCESS) return descriptorFailure(created, "vkCreateDescriptorSetLayout");
        var native_owned_by_backing = false;
        errdefer if (!native_owned_by_backing) self.device_fns.vkDestroyDescriptorSetLayout(self.device, native, null);

        const backing = try self.gpa.create(BindGroupLayoutBacking);
        var backing_tracked = false;
        errdefer if (!backing_tracked) self.gpa.destroy(backing);
        backing.* = .{ .native = native, .entries = entries };
        try self.bind_group_layout_backings.append(self.gpa, backing);
        backing_tracked = true;
        entries_owned_by_backing = true;
        native_owned_by_backing = true;
        return self.bind_group_layouts.add(self.gpa, .{ .backing = backing }) catch |err| {
            self.releaseBindGroupLayout(backing);
            return err;
        };
    }

    pub fn destroyBindGroupLayout(self: *Device, handle: pipeline.BindGroupLayoutHandle) void {
        const state = self.bind_group_layouts.getConst(handle) orelse return;
        const backing = state.backing;
        _ = self.bind_group_layouts.remove(handle);
        self.dropBindGroupLayout(backing);
        self.collect();
    }

    const descriptor_sets_per_pool: u32 = 64;
    const descriptors_per_kind_per_pool: u32 = 256;

    fn createDescriptorPool(self: *Device) interface.ResourceError!*DescriptorPool {
        const sizes = [_]c.VkDescriptorPoolSize{
            .{ .type = c.VK_DESCRIPTOR_TYPE_UNIFORM_BUFFER, .descriptorCount = descriptors_per_kind_per_pool },
            .{ .type = c.VK_DESCRIPTOR_TYPE_STORAGE_BUFFER, .descriptorCount = descriptors_per_kind_per_pool },
            .{ .type = c.VK_DESCRIPTOR_TYPE_SAMPLED_IMAGE, .descriptorCount = descriptors_per_kind_per_pool },
            .{ .type = c.VK_DESCRIPTOR_TYPE_SAMPLER, .descriptorCount = descriptors_per_kind_per_pool },
        };
        const info: c.VkDescriptorPoolCreateInfo = .{
            .sType = c.VK_STRUCTURE_TYPE_DESCRIPTOR_POOL_CREATE_INFO,
            .flags = @as(u32, c.VK_DESCRIPTOR_POOL_CREATE_FREE_DESCRIPTOR_SET_BIT),
            .maxSets = descriptor_sets_per_pool,
            .poolSizeCount = sizes.len,
            .pPoolSizes = &sizes,
        };
        var native: c.VkDescriptorPool = null;
        const created = self.injectedResource(.create_descriptor_pool) orelse
            self.device_fns.vkCreateDescriptorPool(self.device, &info, null, &native);
        if (created != c.VK_SUCCESS) return descriptorFailure(created, "vkCreateDescriptorPool");
        errdefer self.device_fns.vkDestroyDescriptorPool(self.device, native, null);
        const pool = try self.gpa.create(DescriptorPool);
        errdefer self.gpa.destroy(pool);
        pool.* = .{ .native = native };
        try self.descriptor_pools.append(self.gpa, pool);
        return pool;
    }

    fn allocateDescriptorSet(
        self: *Device,
        set_layout: c.VkDescriptorSetLayout,
    ) interface.ResourceError!struct { set: c.VkDescriptorSet, pool: *DescriptorPool } {
        if (self.injectedResource(.allocate_descriptor_set)) |result| {
            return descriptorFailure(result, "vkAllocateDescriptorSets");
        }
        for (self.descriptor_pools.items) |pool| {
            if (pool.live_sets == descriptor_sets_per_pool) continue;
            const info: c.VkDescriptorSetAllocateInfo = .{
                .sType = c.VK_STRUCTURE_TYPE_DESCRIPTOR_SET_ALLOCATE_INFO,
                .descriptorPool = pool.native,
                .descriptorSetCount = 1,
                .pSetLayouts = &set_layout,
            };
            var set: c.VkDescriptorSet = null;
            const allocated = self.device_fns.vkAllocateDescriptorSets(self.device, &info, &set);
            if (allocated == c.VK_SUCCESS) {
                pool.live_sets += 1;
                return .{ .set = set, .pool = pool };
            }
            if (allocated != c.VK_ERROR_OUT_OF_POOL_MEMORY and allocated != c.VK_ERROR_FRAGMENTED_POOL) {
                return descriptorFailure(allocated, "vkAllocateDescriptorSets");
            }
        }

        const pool = try self.createDescriptorPool();
        const info: c.VkDescriptorSetAllocateInfo = .{
            .sType = c.VK_STRUCTURE_TYPE_DESCRIPTOR_SET_ALLOCATE_INFO,
            .descriptorPool = pool.native,
            .descriptorSetCount = 1,
            .pSetLayouts = &set_layout,
        };
        var set: c.VkDescriptorSet = null;
        const allocated = self.device_fns.vkAllocateDescriptorSets(self.device, &info, &set);
        if (allocated != c.VK_SUCCESS) return descriptorFailure(allocated, "vkAllocateDescriptorSets from a fresh pool");
        pool.live_sets = 1;
        return .{ .set = set, .pool = pool };
    }

    pub fn createBindGroup(self: *Device, desc: pipeline.BindGroupDesc) interface.ResourceError!pipeline.BindGroupHandle {
        const layout_state = self.bind_group_layouts.getConst(desc.layout) orelse return error.InvalidDescriptor;
        const layout_backing = layout_state.backing;
        if (desc.entries.len != layout_backing.entries.len) return error.InvalidDescriptor;

        for (layout_backing.entries) |wanted| {
            const found = findBindGroupEntry(desc.entries, wanted.binding) orelse return error.InvalidDescriptor;
            if (@as(pipeline.BindingType, found.resource) != wanted.type) return error.InvalidDescriptor;
            switch (found.resource) {
                .sampled_texture => |handle| {
                    const texture = self.textures.getConst(handle) orelse return error.InvalidDescriptor;
                    const actual: pipeline.TextureBindingType = if (texture.desc.format.isDepth()) .depth else .color;
                    if (actual != wanted.texture) return error.InvalidDescriptor;
                    // ADR-0084: a cube in a 2D slot is undefined behaviour Vulkan would accept.
                    if (pipeline.TextureDimension.of(texture.desc.kind) != wanted.dimension) return error.InvalidDescriptor;
                },
                .sampler => |handle| {
                    const sampler = self.samplers.getConst(handle) orelse return error.InvalidDescriptor;
                    const actual: pipeline.SamplerBindingType = if (sampler.desc.compare != null) .comparison else .filtering;
                    if (actual != wanted.sampler) return error.InvalidDescriptor;
                },
                else => {},
            }
        }
        for (desc.entries, 0..) |entry, i| {
            for (desc.entries[0..i]) |earlier| {
                if (earlier.binding == entry.binding) return error.InvalidDescriptor;
            }
            try self.validateBinding(entry);
        }
        try self.reserveRetirement(1);

        const entries = try self.gpa.dupe(pipeline.BindGroupEntry, desc.entries);
        errdefer self.gpa.free(entries);
        const allocated = try self.allocateDescriptorSet(layout_backing.native);
        errdefer {
            _ = self.device_fns.vkFreeDescriptorSets(self.device, allocated.pool.native, 1, &allocated.set);
            allocated.pool.live_sets -= 1;
        }

        const writes = try self.gpa.alloc(c.VkWriteDescriptorSet, entries.len);
        defer self.gpa.free(writes);
        const buffers = try self.gpa.alloc(c.VkDescriptorBufferInfo, entries.len);
        defer self.gpa.free(buffers);
        const images = try self.gpa.alloc(c.VkDescriptorImageInfo, entries.len);
        defer self.gpa.free(images);
        for (entries, 0..) |entry, i| {
            writes[i] = .{
                .sType = c.VK_STRUCTURE_TYPE_WRITE_DESCRIPTOR_SET,
                .dstSet = allocated.set,
                .dstBinding = entry.binding,
                .descriptorCount = 1,
                .descriptorType = descriptorType(@as(pipeline.BindingType, entry.resource)),
            };
            switch (entry.resource) {
                .uniform_buffer, .storage_buffer => |binding| {
                    const state = self.buffers.getConst(binding.buffer).?;
                    buffers[i] = .{
                        .buffer = state.native,
                        .offset = binding.offset,
                        .range = resolvedBindingSize(binding, state.desc.size).?,
                    };
                    writes[i].pBufferInfo = &buffers[i];
                },
                .sampled_texture => |handle| {
                    const texture = self.textures.getConst(handle).?;
                    images[i] = .{
                        .imageView = texture.view,
                        .imageLayout = if (texture.desc.format.isDepth())
                            c.VK_IMAGE_LAYOUT_DEPTH_STENCIL_READ_ONLY_OPTIMAL
                        else
                            c.VK_IMAGE_LAYOUT_SHADER_READ_ONLY_OPTIMAL,
                    };
                    writes[i].pImageInfo = &images[i];
                },
                .sampler => |handle| {
                    images[i] = .{ .sampler = self.samplers.getConst(handle).?.native };
                    writes[i].pImageInfo = &images[i];
                },
            }
        }
        self.device_fns.vkUpdateDescriptorSets(self.device, @intCast(writes.len), writes.ptr, 0, null);

        layout_backing.refs += 1;
        return self.bind_groups.add(self.gpa, .{
            .native = allocated.set,
            .pool = allocated.pool,
            .layout = layout_backing,
            .entries = entries,
        }) catch |err| {
            layout_backing.refs -= 1;
            return err;
        };
    }

    fn validateBinding(self: *Device, entry: pipeline.BindGroupEntry) interface.ResourceError!void {
        switch (entry.resource) {
            .uniform_buffer => |binding| {
                const state = self.buffers.getConst(binding.buffer) orelse return error.InvalidDescriptor;
                if (!state.desc.usage.uniform or
                    !bindingRangeValid(binding, state.desc.size, self.capabilities().uniform_buffer_offset_alignment, self.capabilities().max_uniform_buffer_binding_size))
                    return error.InvalidDescriptor;
            },
            .storage_buffer => |binding| {
                const state = self.buffers.getConst(binding.buffer) orelse return error.InvalidDescriptor;
                if (!state.desc.usage.storage or
                    !bindingRangeValid(binding, state.desc.size, self.capabilities().storage_buffer_offset_alignment, self.capabilities().max_storage_buffer_binding_size))
                    return error.InvalidDescriptor;
            },
            .sampled_texture => |handle| {
                const state = self.textures.getConst(handle) orelse return error.InvalidDescriptor;
                if (!state.desc.usage.sampled or state.view == null) return error.InvalidDescriptor;
            },
            .sampler => |handle| if (self.samplers.getConst(handle) == null) return error.InvalidDescriptor,
        }
    }

    pub fn destroyBindGroup(self: *Device, handle: pipeline.BindGroupHandle) void {
        const state = self.bind_groups.getConst(handle) orelse return;
        const retired = state.*;
        _ = self.bind_groups.remove(handle);
        self.retire(.{ .bind_group = retired });
    }

    fn releasePipelineLayout(self: *Device, backing: *PipelineLayoutBacking) void {
        if (backing.released or self.tearing_down) return;
        self.device_fns.vkDestroyPipelineLayout(self.device, backing.native, null);
        for (backing.groups) |group| {
            if (group) |present| self.dropBindGroupLayout(present);
        }
        self.gpa.free(backing.groups);
        backing.released = true;
        backing.native = null;
    }

    fn dropPipelineLayout(self: *Device, backing: *PipelineLayoutBacking) void {
        assert.debugOnly(backing.refs > 0, "pipeline layout reference underflow", .{});
        backing.refs -= 1;
        if (backing.refs == 0 and !self.tearing_down) {
            self.retired.retire(.{ .pipeline_layout = backing }, self.timeline.begun);
        }
    }

    pub fn createPipelineLayout(self: *Device, desc: pipeline.PipelineLayoutDesc) interface.ResourceError!pipeline.PipelineLayoutHandle {
        if (desc.bind_group_layouts.len > pipeline.max_bind_groups or
            desc.inline_constant_bytes > pipeline.max_inline_constant_bytes) return error.InvalidDescriptor;
        try self.reserveRetirement(1);

        const groups = try self.gpa.alloc(?*BindGroupLayoutBacking, desc.bind_group_layouts.len);
        var groups_owned_by_backing = false;
        errdefer if (!groups_owned_by_backing) self.gpa.free(groups);
        const native_groups = try self.gpa.alloc(c.VkDescriptorSetLayout, groups.len);
        defer self.gpa.free(native_groups);
        for (desc.bind_group_layouts, groups, native_groups) |handle, *group, *native| {
            if (handle.isNone()) {
                group.* = null;
                native.* = self.empty_set_layout;
            } else {
                const state = self.bind_group_layouts.getConst(handle) orelse return error.InvalidDescriptor;
                group.* = state.backing;
                native.* = state.backing.native;
            }
        }
        if (!pipelineLayoutWithinLimits(&self.limits, groups)) return error.InvalidDescriptor;

        const padded_constants = std.mem.alignForward(u32, desc.inline_constant_bytes, 4);
        const push_range: c.VkPushConstantRange = .{
            .stageFlags = c.VK_SHADER_STAGE_VERTEX_BIT | c.VK_SHADER_STAGE_FRAGMENT_BIT,
            .size = padded_constants,
        };
        const info: c.VkPipelineLayoutCreateInfo = .{
            .sType = c.VK_STRUCTURE_TYPE_PIPELINE_LAYOUT_CREATE_INFO,
            .setLayoutCount = @intCast(native_groups.len),
            .pSetLayouts = native_groups.ptr,
            .pushConstantRangeCount = if (padded_constants == 0) 0 else 1,
            .pPushConstantRanges = if (padded_constants == 0) null else &push_range,
        };
        var native: c.VkPipelineLayout = null;
        const created = self.injectedResource(.create_pipeline_layout) orelse
            self.device_fns.vkCreatePipelineLayout(self.device, &info, null, &native);
        if (created != c.VK_SUCCESS) return descriptorFailure(created, "vkCreatePipelineLayout");
        var native_owned_by_backing = false;
        errdefer if (!native_owned_by_backing) self.device_fns.vkDestroyPipelineLayout(self.device, native, null);

        const backing = try self.gpa.create(PipelineLayoutBacking);
        var backing_tracked = false;
        errdefer if (!backing_tracked) self.gpa.destroy(backing);
        backing.* = .{
            .native = native,
            .groups = groups,
            .inline_constant_bytes = desc.inline_constant_bytes,
        };
        try self.pipeline_layout_backings.append(self.gpa, backing);
        backing_tracked = true;
        groups_owned_by_backing = true;
        native_owned_by_backing = true;
        for (groups) |group| {
            if (group) |present| present.refs += 1;
        }
        return self.pipeline_layouts.add(self.gpa, .{ .backing = backing }) catch |err| {
            self.releasePipelineLayout(backing);
            return err;
        };
    }

    pub fn destroyPipelineLayout(self: *Device, handle: pipeline.PipelineLayoutHandle) void {
        const state = self.pipeline_layouts.getConst(handle) orelse return;
        const backing = state.backing;
        _ = self.pipeline_layouts.remove(handle);
        self.dropPipelineLayout(backing);
        self.collect();
    }

    pub fn createRenderPipeline(self: *Device, desc: pipeline.RenderPipelineDesc) interface.ResourceError!pipeline.RenderPipelineHandle {
        const vertex_shader = self.shaders.getConst(desc.vertex_shader) orelse return error.InvalidDescriptor;
        if (!desc.stagesValid()) return error.InvalidDescriptor;
        const fragment_shader = if (desc.fragment_shader.isNone()) null else self.shaders.getConst(desc.fragment_shader) orelse return error.InvalidDescriptor;
        const layout_backing = (self.pipeline_layouts.getConst(desc.layout) orelse return error.InvalidDescriptor).backing;
        if (!resource.isValidSampleCount(desc.sample_count)) return error.InvalidDescriptor;
        if (desc.color_targets.len == 0 and desc.depth_stencil == null) return error.InvalidDescriptor;
        // Conformance requires 4 in both, so a device without it is recorded, not accommodated.
        const bit = sampleCountBit(desc.sample_count);
        if (self.limits.framebufferColorSampleCounts & bit == 0 or self.limits.framebufferDepthSampleCounts & bit == 0) {
            return error.UnsupportedFormat;
        }

        const fragment_found = if (fragment_shader) |shader| spirv.hasEntry(shader.bytes, .fragment, desc.fragment_entry) catch false else true;
        if (!(spirv.hasEntry(vertex_shader.bytes, .vertex, desc.vertex_entry) catch false) or !fragment_found) {
            log.warn("vulkan: pipeline '{s}' selects a missing or wrong-stage shader entry", .{desc.label});
            return error.InvalidDescriptor;
        }
        if (!pipelineDescriptorValid(&self.limits, desc)) return error.InvalidDescriptor;
        try self.reserveRetirement(1);

        const vertex_name = try self.gpa.dupeZ(u8, desc.vertex_entry);
        defer self.gpa.free(vertex_name);
        const fragment_name = try self.gpa.dupeZ(u8, desc.fragment_entry);
        defer self.gpa.free(fragment_name);
        const stages = [_]c.VkPipelineShaderStageCreateInfo{
            .{
                .sType = c.VK_STRUCTURE_TYPE_PIPELINE_SHADER_STAGE_CREATE_INFO,
                .stage = c.VK_SHADER_STAGE_VERTEX_BIT,
                .module = vertex_shader.native,
                .pName = vertex_name.ptr,
            },
            .{
                .sType = c.VK_STRUCTURE_TYPE_PIPELINE_SHADER_STAGE_CREATE_INFO,
                .stage = c.VK_SHADER_STAGE_FRAGMENT_BIT,
                .module = if (fragment_shader) |shader| shader.native else null,
                .pName = fragment_name.ptr,
            },
        };
        // A depth-only pipeline is the vertex stage alone.
        const stage_count: u32 = if (fragment_shader == null) 1 else stages.len;

        const bindings = try self.gpa.alloc(c.VkVertexInputBindingDescription, desc.vertex_buffers.len);
        defer self.gpa.free(bindings);
        var attribute_count: usize = 0;
        for (desc.vertex_buffers) |binding| attribute_count += binding.attributes.len;
        const attributes = try self.gpa.alloc(c.VkVertexInputAttributeDescription, attribute_count);
        defer self.gpa.free(attributes);
        var next_attribute: usize = 0;
        for (desc.vertex_buffers, 0..) |binding, binding_index| {
            bindings[binding_index] = .{
                .binding = binding.slot,
                .stride = binding.stride,
                .inputRate = vertexStep(binding.step_mode),
            };
            for (binding.attributes) |attribute| {
                attributes[next_attribute] = .{
                    .location = attribute.location,
                    .binding = binding.slot,
                    .format = vertexFormat(attribute.format),
                    .offset = attribute.offset,
                };
                next_attribute += 1;
            }
        }
        const vertex_input: c.VkPipelineVertexInputStateCreateInfo = .{
            .sType = c.VK_STRUCTURE_TYPE_PIPELINE_VERTEX_INPUT_STATE_CREATE_INFO,
            .vertexBindingDescriptionCount = @intCast(bindings.len),
            .pVertexBindingDescriptions = bindings.ptr,
            .vertexAttributeDescriptionCount = @intCast(attributes.len),
            .pVertexAttributeDescriptions = attributes.ptr,
        };
        const assembly: c.VkPipelineInputAssemblyStateCreateInfo = .{
            .sType = c.VK_STRUCTURE_TYPE_PIPELINE_INPUT_ASSEMBLY_STATE_CREATE_INFO,
            .topology = primitiveTopology(desc.primitive.topology),
        };
        const viewport: c.VkPipelineViewportStateCreateInfo = .{
            .sType = c.VK_STRUCTURE_TYPE_PIPELINE_VIEWPORT_STATE_CREATE_INFO,
            .viewportCount = 1,
            .scissorCount = 1,
        };
        const biased = if (desc.depth_stencil) |depth| depth.bias.enabled() else false;
        const raster: c.VkPipelineRasterizationStateCreateInfo = .{
            .sType = c.VK_STRUCTURE_TYPE_PIPELINE_RASTERIZATION_STATE_CREATE_INFO,
            .polygonMode = c.VK_POLYGON_MODE_FILL,
            .cullMode = cullMode(desc.primitive.cull_mode),
            // Vulkan judges facing in framebuffer coordinates, after the viewport. The negative-height
            // viewport (§6) already turns Foundry's y-up winding into the same winding there, so the
            // descriptor's front face maps directly (Step 6 Resolution).
            .frontFace = frontFace(desc.primitive.front_face),
            .depthBiasEnable = if (biased) c.VK_TRUE else c.VK_FALSE,
            .depthBiasConstantFactor = if (desc.depth_stencil) |depth| depth.bias.constant else 0,
            .depthBiasClamp = if (desc.depth_stencil) |depth| depth.bias.clamp else 0,
            .depthBiasSlopeFactor = if (desc.depth_stencil) |depth| depth.bias.slope else 0,
            .lineWidth = 1,
        };
        const multisample: c.VkPipelineMultisampleStateCreateInfo = .{
            .sType = c.VK_STRUCTURE_TYPE_PIPELINE_MULTISAMPLE_STATE_CREATE_INFO,
            .rasterizationSamples = sampleCountBit(desc.sample_count),
        };
        const depth_desc = desc.depth_stencil orelse pipeline.DepthStencilState{ .format = .depth32_float };
        const depth_stencil: c.VkPipelineDepthStencilStateCreateInfo = .{
            .sType = c.VK_STRUCTURE_TYPE_PIPELINE_DEPTH_STENCIL_STATE_CREATE_INFO,
            .depthTestEnable = if (desc.depth_stencil != null) c.VK_TRUE else c.VK_FALSE,
            .depthWriteEnable = if (depth_desc.depth_write_enabled) c.VK_TRUE else c.VK_FALSE,
            .depthCompareOp = compareFunction(depth_desc.depth_compare),
        };

        const targets = try self.gpa.alloc(c.VkPipelineColorBlendAttachmentState, desc.color_targets.len);
        defer self.gpa.free(targets);
        const color_formats = try self.gpa.alloc(c.VkFormat, desc.color_targets.len);
        defer self.gpa.free(color_formats);
        for (desc.color_targets, targets, color_formats) |target, *native, *native_format| {
            const blend = target.blend orelse pipeline.BlendState{};
            native.* = .{
                .blendEnable = if (target.blend != null) c.VK_TRUE else c.VK_FALSE,
                .srcColorBlendFactor = blendFactor(blend.color.src),
                .dstColorBlendFactor = blendFactor(blend.color.dst),
                .colorBlendOp = blendOp(blend.color.op),
                .srcAlphaBlendFactor = blendFactor(blend.alpha.src),
                .dstAlphaBlendFactor = blendFactor(blend.alpha.dst),
                .alphaBlendOp = blendOp(blend.alpha.op),
                .colorWriteMask = colorWriteMask(target.write_mask),
            };
            native_format.* = vkFormat(target.format);
        }
        const color_blend: c.VkPipelineColorBlendStateCreateInfo = .{
            .sType = c.VK_STRUCTURE_TYPE_PIPELINE_COLOR_BLEND_STATE_CREATE_INFO,
            .attachmentCount = @intCast(targets.len),
            .pAttachments = targets.ptr,
        };
        // A biased pipeline's bias is dynamic, so a pass can change it per tile; core 1.0.
        const dynamic_states = [_]c.VkDynamicState{ c.VK_DYNAMIC_STATE_VIEWPORT, c.VK_DYNAMIC_STATE_SCISSOR, c.VK_DYNAMIC_STATE_DEPTH_BIAS };
        const dynamic: c.VkPipelineDynamicStateCreateInfo = .{
            .sType = c.VK_STRUCTURE_TYPE_PIPELINE_DYNAMIC_STATE_CREATE_INFO,
            .dynamicStateCount = if (biased) dynamic_states.len else dynamic_states.len - 1,
            .pDynamicStates = &dynamic_states,
        };
        const depth_format = if (desc.depth_stencil) |depth| vkFormat(depth.format) else c.VK_FORMAT_UNDEFINED;
        const rendering: c.VkPipelineRenderingCreateInfo = .{
            .sType = c.VK_STRUCTURE_TYPE_PIPELINE_RENDERING_CREATE_INFO,
            .colorAttachmentCount = @intCast(color_formats.len),
            .pColorAttachmentFormats = color_formats.ptr,
            .depthAttachmentFormat = depth_format,
            .stencilAttachmentFormat = if (desc.depth_stencil) |depth|
                if (depth.format.hasStencil()) depth_format else c.VK_FORMAT_UNDEFINED
            else
                c.VK_FORMAT_UNDEFINED,
        };
        const info: c.VkGraphicsPipelineCreateInfo = .{
            .sType = c.VK_STRUCTURE_TYPE_GRAPHICS_PIPELINE_CREATE_INFO,
            .pNext = &rendering,
            .stageCount = stage_count,
            .pStages = &stages,
            .pVertexInputState = &vertex_input,
            .pInputAssemblyState = &assembly,
            .pViewportState = &viewport,
            .pRasterizationState = &raster,
            .pMultisampleState = &multisample,
            .pDepthStencilState = &depth_stencil,
            .pColorBlendState = &color_blend,
            .pDynamicState = &dynamic,
            .layout = layout_backing.native,
        };
        var native: c.VkPipeline = null;
        const created = self.injectedResource(.create_render_pipeline) orelse
            self.device_fns.vkCreateGraphicsPipelines(self.device, null, 1, &info, null, &native);
        if (created != c.VK_SUCCESS) return pipelineFailure(created, "vkCreateGraphicsPipelines");
        errdefer self.device_fns.vkDestroyPipeline(self.device, native, null);

        layout_backing.refs += 1;
        return self.pipelines.add(self.gpa, .{
            .native = native,
            .layout = layout_backing,
            .primitive = desc.primitive,
            .depth_bias = if (biased) desc.depth_stencil.?.bias else null,
        }) catch |err| {
            layout_backing.refs -= 1;
            return err;
        };
    }

    pub fn destroyRenderPipeline(self: *Device, handle: pipeline.RenderPipelineHandle) void {
        const state = self.pipelines.getConst(handle) orelse return;
        const retired = state.*;
        _ = self.pipelines.remove(handle);
        self.retire(.{ .render_pipeline = retired });
    }

    // -- frames ---------------------------------------------------------------------------

    fn surfaceDesc(self: *const Device, size: resource.Extent2D) resource.TextureDesc {
        return .{
            .label = "surface",
            .size = size,
            .format = self.surface_format,
            .usage = .{ .render_target = true, .sampled = true, .copy_src = true, .copy_dst = true },
        };
    }

    fn createOffscreenSurface(self: *Device) interface.InitError!void {
        self.surface_texture = self.createTexture(self.surfaceDesc(self.desc.surface_size)) catch |err| return switch (err) {
            error.OutOfMemory => error.OutOfMemory,
            else => error.DeviceCreationFailed,
        };
        self.textures.get(self.surface_texture).?.is_surface = true;
    }

    /// Opens a frame on the ring's next slot, after waiting through the marker that slot's previous
    /// frame left: everything submitted before it, uploads outside frames included, has finished
    /// (`rhi.md` §7). A window's frame then rebuilds a swapchain that needs it and takes the image
    /// an earlier frame held, or acquires one (§8). A failure opens no frame and spends no index.
    pub fn beginFrame(self: *Device) interface.FrameError!command.FrameContext {
        if (self.lost) return error.DeviceLost;
        if (self.surface_lost) return error.SurfaceLost;
        assert.debugOnly(!self.in_frame, "beginFrame while frame {d} is still open", .{self.frame_index});
        if (self.suspended) return error.SurfaceUnavailable;
        const index = self.frame_index + 1;
        const slot: u32 = @intCast((index - 1) % self.desc.frames_in_flight);

        const marker = self.slot_markers[slot];
        if (marker != 0) {
            self.slot_markers[slot] = 0;
            self.waitThrough(marker);
            if (self.lost) return error.DeviceLost;
        }
        // Before anything is acquired, room for the marker `endFrame` must leave (§8).
        self.timeline.reserveMarker(self.gpa) catch return error.OutOfMemory;
        if (self.faults.begin_frame) |err| {
            self.faults.begin_frame = null;
            return err;
        }
        if (self.surface != null) try self.takeImage(slot);

        self.in_frame = true;
        self.frame_index = index;
        self.frame_slot = slot;
        return .{ .surface_texture = self.surface_texture, .slot = slot, .index = index };
    }

    /// Closes the frame with its marker. On every path the slot is left something to wait through:
    /// the marker, or, when the marker could not be queued, the newest submission the frame made.
    /// A window's frame presents its image if a submission drew into it, and holds it otherwise.
    pub fn endFrame(self: *Device) interface.FrameError!void {
        if (!self.in_frame) return;
        self.in_frame = false;
        self.slot_markers[self.frame_slot] = self.timeline.submitted;
        if (self.surface == null) {
            self.slot_markers[self.frame_slot] = try self.submitMarker(null, null);
        } else {
            try self.closeWindowFrame();
        }
        if (self.faults.end_frame) |err| {
            self.faults.end_frame = null;
            return err;
        }
    }

    /// A submission of no commands that signals the next timeline value after everything queued
    /// before it: what a frame leaves its slot to wait on. It can also consume an acquire semaphore
    /// and signal a present-wait semaphore (§8).
    fn submitMarker(self: *Device, wait: c.VkSemaphore, signal: c.VkSemaphore) interface.FrameError!u64 {
        if (self.lost) return error.DeviceLost;
        // Already reserved by `beginFrame` and every recording begun since; this allocates nothing.
        self.timeline.reserveMarker(self.gpa) catch return error.OutOfMemory;
        const serial = self.timeline.submitted + 1;
        const waits = [_]c.VkSemaphoreSubmitInfo{.{
            .sType = c.VK_STRUCTURE_TYPE_SEMAPHORE_SUBMIT_INFO,
            .semaphore = wait,
            .stageMask = c.VK_PIPELINE_STAGE_2_ALL_COMMANDS_BIT,
        }};
        const signals = [_]c.VkSemaphoreSubmitInfo{
            .{
                .sType = c.VK_STRUCTURE_TYPE_SEMAPHORE_SUBMIT_INFO,
                .semaphore = self.timeline_semaphore,
                .value = serial,
                .stageMask = c.VK_PIPELINE_STAGE_2_ALL_COMMANDS_BIT,
            },
            .{
                .sType = c.VK_STRUCTURE_TYPE_SEMAPHORE_SUBMIT_INFO,
                .semaphore = signal,
                .stageMask = c.VK_PIPELINE_STAGE_2_ALL_COMMANDS_BIT,
            },
        };
        const info: c.VkSubmitInfo2 = .{
            .sType = c.VK_STRUCTURE_TYPE_SUBMIT_INFO_2,
            .waitSemaphoreInfoCount = if (wait != null) 1 else 0,
            .pWaitSemaphoreInfos = &waits,
            .signalSemaphoreInfoCount = if (signal != null) 2 else 1,
            .pSignalSemaphoreInfos = &signals,
        };
        const fault = self.faults.marker;
        self.faults.marker = null;
        const queued = fault orelse self.device_fns.vkQueueSubmit2(self.queue, 1, &info, null);
        if (queued != c.VK_SUCCESS) {
            if (queued == c.VK_ERROR_DEVICE_LOST) {
                self.markLost("queueing a frame's marker", fault != null);
                return error.DeviceLost;
            }
            log.warn("vulkan: queueing a frame's marker failed: {s}", .{vk.resultName(queued)});
            return error.OutOfMemory;
        }
        const submitted = self.timeline.submitMarker(null);
        assert.debugOnly(submitted == serial, "marker {d} signalled timeline value {d}", .{ submitted, serial });
        return serial;
    }

    /// Applied between frames. A headless surface is rebuilt behind the same handle, and the target
    /// it replaces is retired after the frames that drew into it; an empty extent changes nothing. A
    /// window's zero extent suspends it, and any other extent is applied by the next frame to open.
    pub fn resizeSurface(self: *Device, size: resource.Extent2D) interface.FrameError!void {
        if (self.lost) return error.DeviceLost;
        if (self.surface_lost) return error.SurfaceLost;
        if (self.surface == null) {
            if (size.isEmpty()) return;
            return self.resizeOffscreen(size);
        }
        self.suspended = size.isEmpty();
        if (self.suspended) return;
        self.requested_extent = size;
        const built = self.textures.getConst(self.surface_texture).?.desc.size;
        if (self.swapchain == null or !built.eql(size)) self.rebuild_pending = true;
    }

    fn resizeOffscreen(self: *Device, size: resource.Extent2D) interface.FrameError!void {
        const current = self.textures.getConst(self.surface_texture) orelse return;
        if (current.desc.size.eql(size)) return;
        const replacement = self.createTexture(self.surfaceDesc(size)) catch return error.OutOfMemory;
        const fresh = self.textures.getConst(replacement).?.*;
        _ = self.textures.remove(replacement);
        const surface = self.textures.get(self.surface_texture).?;
        const old: Retired = .{ .texture = .{ .image = surface.image, .view = surface.view, .allocation = surface.allocation } };
        surface.image = fresh.image;
        surface.view = fresh.view;
        surface.allocation = fresh.allocation;
        surface.desc.size = size;
        surface.last_write = 0;
        self.retire(old);
    }

    // -- presentation ----------------------------------------------------------------------

    /// Negotiates the surface format, creates each slot's acquire semaphore and the stable surface
    /// handle, and builds the first swapchain. A window with no extent yet starts with its swapchain
    /// pending, as a minimised one does.
    fn createPresentation(self: *Device) interface.InitError!void {
        self.swapchain_fns = dispatch.load(dispatch.Swapchain, self.instance_fns.vkGetDeviceProcAddr, self.device) catch
            return error.DeviceCreationFailed;
        try self.chooseSurfaceFormat();

        var caps: c.VkSurfaceCapabilitiesKHR = undefined;
        const asked = self.surface_fns.vkGetPhysicalDeviceSurfaceCapabilitiesKHR(self.physical, self.surface, &caps);
        if (asked != c.VK_SUCCESS) return failed(asked, "vkGetPhysicalDeviceSurfaceCapabilitiesKHR");
        // Colour attachment is guaranteed; reading the image back is kept where the surface allows it.
        var usage: resource.TextureUsage = .{ .render_target = true };
        self.swapchain_usage = c.VK_IMAGE_USAGE_COLOR_ATTACHMENT_BIT;
        if (caps.supportedUsageFlags & c.VK_IMAGE_USAGE_TRANSFER_SRC_BIT != 0) {
            usage.copy_src = true;
            self.swapchain_usage |= c.VK_IMAGE_USAGE_TRANSFER_SRC_BIT;
        }

        const semaphore_info: c.VkSemaphoreCreateInfo = .{ .sType = c.VK_STRUCTURE_TYPE_SEMAPHORE_CREATE_INFO };
        for (self.acquire_semaphores[0..self.desc.frames_in_flight]) |*semaphore| {
            const created = self.device_fns.vkCreateSemaphore(self.device, &semaphore_info, null, semaphore);
            if (created != c.VK_SUCCESS) {
                semaphore.* = null;
                return failed(created, "creating an acquire semaphore");
            }
        }

        self.surface_texture = try self.textures.add(self.gpa, .{
            .desc = .{ .label = "surface", .size = self.desc.surface_size, .format = self.surface_format, .usage = usage },
            .is_surface = true,
            .swapchain = true,
            .image = null,
            .view = null,
            .allocation = null,
        });
        self.requested_extent = self.desc.surface_size;
        self.rebuildSwapchain() catch |err| switch (err) {
            error.SurfaceUnavailable => {},
            error.OutOfMemory => return error.OutOfMemory,
            error.SurfaceLost, error.DeviceLost => return error.DeviceCreationFailed,
        };
    }

    /// The first of BGRA8 and RGBA8 sRGB the surface offers with the sRGB color space, kept for the
    /// device's lifetime. Rendering with other colour semantics is refused, not attempted (§8).
    fn chooseSurfaceFormat(self: *Device) interface.InitError!void {
        const Context = struct { device: *Device };
        const Fetch = struct {
            fn call(context: Context, count: *u32, items: ?[*]c.VkSurfaceFormatKHR) c.VkResult {
                const dev = context.device;
                return dev.surface_fns.vkGetPhysicalDeviceSurfaceFormatsKHR(dev.physical, dev.surface, count, items);
            }
        };
        const context: Context = .{ .device = self };
        const offered = try enumerate(self.gpa, c.VkSurfaceFormatKHR, context, Fetch.call, "vkGetPhysicalDeviceSurfaceFormatsKHR");
        defer self.gpa.free(offered);
        for ([_]format.TextureFormat{ .bgra8_unorm_srgb, .rgba8_unorm_srgb }) |candidate| {
            for (offered) |surface_format| {
                if (surface_format.format == vkFormat(candidate) and
                    surface_format.colorSpace == c.VK_COLOR_SPACE_SRGB_NONLINEAR_KHR)
                {
                    self.surface_format = candidate;
                    self.color_space = surface_format.colorSpace;
                    return;
                }
            }
        }
        log.warn("vulkan: the window's surface offers neither BGRA8 nor RGBA8 sRGB in the sRGB color space", .{});
        return error.SurfaceUnsupported;
    }

    /// Gives the frame about to open an image: the one an earlier frame held, or a new acquisition
    /// bounded by `acquire_timeout_ns`, after a pending rebuild.
    fn takeImage(self: *Device, slot: u32) interface.FrameError!void {
        if (self.rebuild_pending or self.swapchain == null) try self.rebuildSwapchain();
        const image = if (self.held) |held| blk: {
            // The frame that held it consumed its acquire signal; this one has none to consume.
            self.held = null;
            break :blk held;
        } else blk: {
            const fault = self.takePresentationFault(.acquire);
            var index: u32 = 0;
            var result = if (fault != null and fault.? != .suboptimal)
                fault.?.native()
            else
                self.swapchain_fns.vkAcquireNextImageKHR(
                    self.device,
                    self.swapchain,
                    acquire_timeout_ns,
                    self.acquire_semaphores[slot],
                    null,
                    &index,
                );
            if (fault != null and fault.? == .suboptimal and result == c.VK_SUCCESS) result = c.VK_SUBOPTIMAL_KHR;
            switch (result) {
                c.VK_SUCCESS => {},
                // The image is acquired and its semaphore will be signalled: finish this frame first.
                c.VK_SUBOPTIMAL_KHR => self.rebuild_pending = true,
                c.VK_TIMEOUT, c.VK_NOT_READY => return error.SurfaceUnavailable,
                c.VK_ERROR_OUT_OF_DATE_KHR => {
                    self.rebuild_pending = true;
                    return error.SurfaceUnavailable;
                },
                else => return self.presentationFailure(result, "vkAcquireNextImageKHR", fault != null),
            }
            self.acquire_pending = true;
            break :blk index;
        };
        const state = self.textures.get(self.surface_texture).?;
        state.image = self.swapchain_images[image].image;
        state.view = self.swapchain_images[image].view;
        state.last_write = 0;
        self.acquired = image;
        self.frame_drew = false;
    }

    /// Leaves the slot its marker, which consumes whatever acquire signal no submission did. The
    /// marker signals the image's present-wait semaphore and the image is presented if a submission
    /// drew into it; otherwise the image is held, unpresented, for the next frame (§8).
    fn closeWindowFrame(self: *Device) interface.FrameError!void {
        const image = self.acquired orelse return;
        self.acquired = null;
        const drew = self.frame_drew;
        self.frame_drew = false;
        const wait = if (self.acquire_pending) self.acquire_semaphores[self.frame_slot] else null;
        const signal = if (drew) self.swapchain_images[image].present_wait else null;
        self.slot_markers[self.frame_slot] = self.submitMarker(wait, signal) catch |err| {
            // Synchronization this frame promised may now never be signalled, so nothing may wait
            // on it again: the device is latched as failed and torn down without those waits.
            if (!self.lost) {
                log.warn("vulkan: a frame that could not close leaves the device unusable", .{});
                self.lost = true;
            }
            return err;
        };
        self.acquire_pending = false;
        if (!drew) {
            self.held = image;
            return;
        }
        return self.presentImage(image);
    }

    fn presentImage(self: *Device, image: u32) interface.FrameError!void {
        const indices = [_]u32{image};
        const info: c.VkPresentInfoKHR = .{
            .sType = c.VK_STRUCTURE_TYPE_PRESENT_INFO_KHR,
            .waitSemaphoreCount = 1,
            .pWaitSemaphores = &self.swapchain_images[image].present_wait,
            .swapchainCount = 1,
            .pSwapchains = &self.swapchain,
            .pImageIndices = &indices,
        };
        const fault = self.takePresentationFault(.present);
        const presented = self.swapchain_fns.vkQueuePresentKHR(self.queue, &info);
        self.has_presented = true;
        const result = if (fault) |injected_result| injected_result.native() else presented;
        switch (result) {
            c.VK_SUCCESS => {},
            c.VK_SUBOPTIMAL_KHR => self.rebuild_pending = true,
            // Presentation was skipped, and nothing is wrong: the frame still closed with its marker.
            c.VK_ERROR_OUT_OF_DATE_KHR => {
                self.rebuild_pending = true;
                return error.SurfaceUnavailable;
            },
            else => {
                // An image the presentation engine did not take stays acquired; only a rebuild,
                // releasing it with its swapchain, gives it back.
                self.rebuild_pending = true;
                return self.presentationFailure(result, "vkQueuePresentKHR", fault != null);
            },
        }
    }

    /// Builds the swapchain again, between frames, after everything submitted has finished and the
    /// queue has gone idle. Unextended presentation signals no completion, so that idle wait is the
    /// practical boundary Khronos documents, not proof the last presentation finished (§8). A zero
    /// extent keeps the current swapchain and opens nothing; a failed creation leaves none, since
    /// passing the old swapchain retires it either way, and the rebuild stays pending.
    fn rebuildSwapchain(self: *Device) interface.FrameError!void {
        assert.debugOnly(!self.in_frame, "a swapchain rebuilt inside frame {d}", .{self.frame_index});
        self.rebuild_pending = true;
        try self.waitForPresentation();

        var caps: c.VkSurfaceCapabilitiesKHR = undefined;
        const asked = self.surface_fns.vkGetPhysicalDeviceSurfaceCapabilitiesKHR(self.physical, self.surface, &caps);
        if (asked != c.VK_SUCCESS) return self.presentationFailure(asked, "vkGetPhysicalDeviceSurfaceCapabilitiesKHR", false);
        const extent = swapchainExtent(&caps, self.requested_extent);
        if (extent.width == 0 or extent.height == 0) return error.SurfaceUnavailable;
        if (caps.supportedUsageFlags & self.swapchain_usage != self.swapchain_usage) {
            log.err("vulkan: the window's surface no longer supports the usage its swapchain was built with", .{});
            self.surface_lost = true;
            return error.SurfaceLost;
        }

        const info: c.VkSwapchainCreateInfoKHR = .{
            .sType = c.VK_STRUCTURE_TYPE_SWAPCHAIN_CREATE_INFO_KHR,
            .surface = self.surface,
            .minImageCount = swapchainImageCount(&caps),
            .imageFormat = vkFormat(self.surface_format),
            .imageColorSpace = self.color_space,
            .imageExtent = extent,
            .imageArrayLayers = 1,
            .imageUsage = self.swapchain_usage,
            .imageSharingMode = c.VK_SHARING_MODE_EXCLUSIVE,
            .preTransform = caps.currentTransform,
            .compositeAlpha = compositeAlpha(caps.supportedCompositeAlpha),
            .presentMode = c.VK_PRESENT_MODE_FIFO_KHR,
            .clipped = c.VK_TRUE,
            .oldSwapchain = self.swapchain,
        };
        const fault = self.takePresentationFault(.create_swapchain);
        const stage_fault = self.injected(.create_swapchain);
        var created: c.VkSwapchainKHR = null;
        const result = if (fault) |injected_result|
            injected_result.native()
        else
            stage_fault orelse self.swapchain_fns.vkCreateSwapchainKHR(self.device, &info, null, &created);
        self.releaseSwapchain();
        if (result != c.VK_SUCCESS) {
            return self.presentationFailure(result, "vkCreateSwapchainKHR", fault != null or stage_fault != null);
        }
        self.swapchain = created;
        errdefer self.releaseSwapchain();
        try self.adoptImages(extent);
        self.rebuild_pending = false;
    }

    /// Everything submitted has finished, and then the queue is idle.
    fn waitForPresentation(self: *Device) interface.FrameError!void {
        self.waitIdle();
        if (self.lost) return error.DeviceLost;
        const idle = self.device_fns.vkQueueWaitIdle(self.queue);
        if (idle != c.VK_SUCCESS) return self.presentationFailure(idle, "vkQueueWaitIdle", false);
    }

    /// A view and a present-wait semaphore for each of the new swapchain's images.
    fn adoptImages(self: *Device, extent: c.VkExtent2D) interface.FrameError!void {
        const Context = struct { device: *Device };
        const Fetch = struct {
            fn call(context: Context, count: *u32, items: ?[*]c.VkImage) c.VkResult {
                const dev = context.device;
                return dev.swapchain_fns.vkGetSwapchainImagesKHR(dev.device, dev.swapchain, count, items);
            }
        };
        const context: Context = .{ .device = self };
        // Listing images fails only for want of memory, whatever `enumerate` calls it.
        const images = enumerate(self.gpa, c.VkImage, context, Fetch.call, "vkGetSwapchainImagesKHR") catch
            return error.OutOfMemory;
        defer self.gpa.free(images);

        const entries = try self.gpa.alloc(SwapchainImage, images.len);
        for (entries, images) |*entry, image| entry.* = .{ .image = image };
        self.swapchain_images = entries;

        const semaphore_info: c.VkSemaphoreCreateInfo = .{ .sType = c.VK_STRUCTURE_TYPE_SEMAPHORE_CREATE_INFO };
        for (entries) |*entry| {
            const view_info: c.VkImageViewCreateInfo = .{
                .sType = c.VK_STRUCTURE_TYPE_IMAGE_VIEW_CREATE_INFO,
                .image = entry.image,
                .viewType = c.VK_IMAGE_VIEW_TYPE_2D,
                .format = vkFormat(self.surface_format),
                .subresourceRange = .{
                    .aspectMask = c.VK_IMAGE_ASPECT_COLOR_BIT,
                    .levelCount = 1,
                    .layerCount = 1,
                },
            };
            const viewed = self.device_fns.vkCreateImageView(self.device, &view_info, null, &entry.view);
            if (viewed != c.VK_SUCCESS) {
                entry.view = null;
                return self.presentationFailure(viewed, "creating a swapchain image view", false);
            }
            const created = self.device_fns.vkCreateSemaphore(self.device, &semaphore_info, null, &entry.present_wait);
            if (created != c.VK_SUCCESS) {
                entry.present_wait = null;
                return self.presentationFailure(created, "creating a present-wait semaphore", false);
            }
        }
        self.textures.get(self.surface_texture).?.desc.size = .{ .width = extent.width, .height = extent.height };
    }

    /// Releases the swapchain with its views, present-wait semaphores and any image a frame held.
    /// The queue is idle, or the device is lost.
    fn releaseSwapchain(self: *Device) void {
        for (self.swapchain_images) |entry| {
            if (entry.view != null) self.device_fns.vkDestroyImageView(self.device, entry.view, null);
            if (entry.present_wait != null) self.device_fns.vkDestroySemaphore(self.device, entry.present_wait, null);
        }
        self.gpa.free(self.swapchain_images);
        self.swapchain_images = &.{};
        if (self.swapchain != null) self.swapchain_fns.vkDestroySwapchainKHR(self.device, self.swapchain, null);
        self.swapchain = null;
        self.held = null;
        if (self.textures.get(self.surface_texture)) |state| {
            state.image = null;
            state.view = null;
        }
    }

    fn takePresentationFault(self: *Device, call: PresentationCall) ?PresentationResult {
        const fault = self.faults.presentation orelse return null;
        if (fault.call != call) return null;
        self.faults.presentation = null;
        return fault.result;
    }

    /// The outcome §8 gives a presentation call's failure: device loss and surface loss are sticky,
    /// running out of memory is reported as that, and a result no row names is treated as surface
    /// loss, since nothing reconstructs a surface automatically.
    fn presentationFailure(self: *Device, result: c.VkResult, comptime what: []const u8, was_injected: bool) interface.FrameError {
        switch (result) {
            c.VK_ERROR_DEVICE_LOST => {
                self.markLost(what, was_injected);
                return error.DeviceLost;
            },
            c.VK_ERROR_OUT_OF_HOST_MEMORY, c.VK_ERROR_OUT_OF_DEVICE_MEMORY => {
                log.warn("vulkan: " ++ what ++ " failed: {s}", .{vk.resultName(result)});
                return error.OutOfMemory;
            },
            else => {
                if (!self.surface_lost) {
                    if (was_injected) {
                        log.warn("vulkan: surface lost at " ++ what ++ " (injected)", .{});
                    } else {
                        log.err("vulkan: surface lost at " ++ what ++ ": {s}", .{vk.resultName(result)});
                    }
                }
                self.surface_lost = true;
                return error.SurfaceLost;
            },
        }
    }

    // -- recording -----------------------------------------------------------------

    pub fn beginCommandBuffer(self: *Device) interface.CommandError!*CommandBuffer {
        if (self.lost) return error.DeviceLost;
        // Work that finished since the last look frees its command buffer for this recording, so
        // uploads outside a frame recycle without waiting for one.
        self.poll();

        const gpa = self.gpa;
        const recording = try self.timeline.begin(gpa);
        errdefer self.timeline.discard(recording);
        // Inside a frame, keep room for every open recording and the frame's own marker, so that
        // closing the frame never needs memory it may not get (§8).
        if (self.in_frame) try self.timeline.reserveMarker(gpa);

        const cb = if (self.free_command_buffers.pop()) |reused| reused else blk: {
            const fresh = try gpa.create(CommandBuffer);
            errdefer gpa.destroy(fresh);
            // Room to recycle it is reserved with it, so returning it can never fail.
            try self.free_command_buffers.ensureTotalCapacity(gpa, self.command_buffers.items.len + 1);
            try self.command_buffers.append(gpa, fresh);
            break :blk fresh;
        };
        cb.* = .{ .device = self, .native = null, .recording = recording, .open = false };
        errdefer self.free_command_buffers.appendAssumeCapacity(cb);

        const native = try self.acquireNative();
        errdefer self.free_native.appendAssumeCapacity(native);

        const begin_info: c.VkCommandBufferBeginInfo = .{
            .sType = c.VK_STRUCTURE_TYPE_COMMAND_BUFFER_BEGIN_INFO,
            .flags = @as(u32, c.VK_COMMAND_BUFFER_USAGE_ONE_TIME_SUBMIT_BIT),
        };
        const begun = self.device_fns.vkBeginCommandBuffer(native, &begin_info);
        if (begun != c.VK_SUCCESS) return self.commandFailure(begun, "vkBeginCommandBuffer", false);

        cb.native = native;
        cb.open = true;
        // Queue order is only an execution dependency. Make every earlier submission's writes
        // available and visible to this one, irrespective of the order recordings were begun.
        cb.memoryBarrier(
            c.VK_PIPELINE_STAGE_2_ALL_COMMANDS_BIT,
            c.VK_ACCESS_2_MEMORY_WRITE_BIT,
            c.VK_PIPELINE_STAGE_2_ALL_COMMANDS_BIT,
            c.VK_ACCESS_2_MEMORY_READ_BIT | c.VK_ACCESS_2_MEMORY_WRITE_BIT,
        );
        return cb;
    }

    /// A native command buffer ready to begin: a finished or unsubmitted one, or a new one. The
    /// pool resets a finished buffer when it is begun again.
    fn acquireNative(self: *Device) interface.CommandError!c.VkCommandBuffer {
        if (self.free_native.pop()) |reused| return reused;

        try self.free_native.ensureTotalCapacity(self.gpa, self.native_count + 1);
        const info: c.VkCommandBufferAllocateInfo = .{
            .sType = c.VK_STRUCTURE_TYPE_COMMAND_BUFFER_ALLOCATE_INFO,
            .commandPool = self.command_pool,
            .level = c.VK_COMMAND_BUFFER_LEVEL_PRIMARY,
            .commandBufferCount = 1,
        };
        var native: c.VkCommandBuffer = null;
        const allocated = self.device_fns.vkAllocateCommandBuffers(self.device, &info, &native);
        if (allocated != c.VK_SUCCESS) return self.commandFailure(allocated, "vkAllocateCommandBuffers", false);
        self.native_count += 1;
        return native;
    }

    /// A recording the queue will never run: closing or submitting it failed. `submit` consumes a
    /// command buffer whatever it returns, so the recording is discarded here. A submission that
    /// fails leaves its command buffer unexecuted, and beginning it again resets it.
    fn refuseSubmission(
        self: *Device,
        cb: *CommandBuffer,
        result: c.VkResult,
        comptime what: []const u8,
        was_injected: bool,
    ) interface.CommandError {
        self.timeline.discard(cb.recording);
        self.free_native.appendAssumeCapacity(cb.native);
        self.free_command_buffers.appendAssumeCapacity(cb);
        return self.commandFailure(result, what, was_injected);
    }

    /// The error a failed recording call maps to. Apart from device loss, those calls only fail
    /// for want of host or device memory.
    fn commandFailure(self: *Device, result: c.VkResult, comptime what: []const u8, was_injected: bool) interface.CommandError {
        if (result == c.VK_ERROR_DEVICE_LOST) {
            self.markLost(what, was_injected);
            return error.DeviceLost;
        }
        log.warn("vulkan: " ++ what ++ " failed: {s}", .{vk.resultName(result)});
        return error.OutOfMemory;
    }

    // -- initialization ------------------------------------------------------------

    /// The result a test substituted for `stage`, if any.
    fn injected(self: *const Device, stage: Stage) ?c.VkResult {
        const at = self.options.fail_at orelse return null;
        return if (at == stage) self.options.fail_with else null;
    }

    /// The instance extension a surface kind needs, or null offscreen. A kind this backend cannot
    /// use, or one whose payload is missing, is refused before anything is loaded.
    fn surfaceExtension(surface: platform.NativeSurfaceHandle) interface.InitError!?[*:0]const u8 {
        switch (surface.kind) {
            .none => return null,
            .win32_hwnd => if (comptime builtin.os.tag == .windows) {
                if (surface.win32() != null) return c.VK_KHR_WIN32_SURFACE_EXTENSION_NAME;
            },
            .xlib_window => if (comptime builtin.os.tag == .linux) {
                if (surface.xlib() != null) return c.VK_KHR_XLIB_SURFACE_EXTENSION_NAME;
            },
            .wayland_surface => if (comptime builtin.os.tag == .linux) {
                if (surface.wayland() != null) return c.VK_KHR_WAYLAND_SURFACE_EXTENSION_NAME;
            },
            // `native_window` is a request; no handle carries it.
            .metal_layer, .native_window => {},
        }
        log.warn("vulkan backend cannot use a '{t}' surface on this system", .{surface.kind});
        return error.SurfaceUnsupported;
    }

    fn openLoader(self: *Device) interface.InitError!void {
        if (self.injected(.open_loader) != null) {
            log.warn("vulkan: the system Vulkan loader could not be opened (injected)", .{});
            return error.DeviceCreationFailed;
        }
        self.loader = platform.os.Library.openSystem(self.gpa, dispatch.loader_name) catch |err| switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            else => {
                log.warn("vulkan: no system Vulkan loader ('{s}': {t}); a Vulkan driver is not installed", .{
                    dispatch.loader_name,
                    err,
                });
                return error.DeviceCreationFailed;
            },
        };

        const get = (if (self.injected(.load_global) != null) null else self.loader.?.symbol(
            dispatch.GetInstanceProcAddr,
            "vkGetInstanceProcAddr",
        )) orelse {
            log.warn("vulkan: '{s}' exports no vkGetInstanceProcAddr", .{dispatch.loader_name});
            return error.DeviceCreationFailed;
        };
        self.get_instance_proc_addr = get;
        self.global = dispatch.load(dispatch.Global, get, @as(c.VkInstance, null)) catch
            return error.DeviceCreationFailed;
    }

    fn createInstance(self: *Device, wsi: ?[*:0]const u8) interface.InitError!void {
        const gpa = self.gpa;
        const validation = self.options.validation == .required;
        const layer = self.options.validation_layer;

        var version: u32 = 0;
        const versioned = self.injected(.instance_version) orelse self.global.vkEnumerateInstanceVersion(&version);
        if (versioned != c.VK_SUCCESS) return failed(versioned, "vkEnumerateInstanceVersion");
        if (!selection.meetsFloor(version)) {
            log.warn("vulkan: the loader offers Vulkan {d}.{d}, and Foundry needs 1.3", .{
                selection.versionMajor(version),
                selection.versionMinor(version),
            });
            return error.DeviceCreationFailed;
        }

        if (validation) {
            const layers = try self.listLayers();
            defer gpa.free(layers);
            if (!named("layerName", layers, layer)) {
                log.warn("vulkan: validation was required, and '{s}' is not installed", .{layer});
                return error.DeviceCreationFailed;
            }
        }

        var wanted_buf: [4][*:0]const u8 = undefined;
        var wanted_len: usize = 0;
        if (wsi) |extension| {
            wanted_buf[wanted_len] = c.VK_KHR_SURFACE_EXTENSION_NAME;
            wanted_buf[wanted_len + 1] = extension;
            wanted_len += 2;
        }
        if (validation) {
            wanted_buf[wanted_len] = c.VK_EXT_DEBUG_UTILS_EXTENSION_NAME;
            wanted_buf[wanted_len + 1] = c.VK_EXT_LAYER_SETTINGS_EXTENSION_NAME;
            wanted_len += 2;
        }
        const wanted = wanted_buf[0..wanted_len];

        if (wanted.len > 0) {
            const available = try self.listInstanceExtensions(null);
            defer gpa.free(available);
            // The layer's own extensions, `VK_EXT_layer_settings` among them, are listed by the layer.
            const from_layer = if (validation) try self.listInstanceExtensions(layer.ptr) else try gpa.alloc(c.VkExtensionProperties, 0);
            defer gpa.free(from_layer);

            var missing = false;
            for (wanted) |extension| {
                if (named("extensionName", available, std.mem.span(extension))) continue;
                if (named("extensionName", from_layer, std.mem.span(extension))) continue;
                log.warn("vulkan: instance extension '{s}' is not available", .{extension});
                missing = true;
            }
            if (missing) return error.DeviceCreationFailed;
        }

        const app: c.VkApplicationInfo = .{
            .sType = c.VK_STRUCTURE_TYPE_APPLICATION_INFO,
            .pApplicationName = "Foundry",
            .pEngineName = "Foundry",
            .apiVersion = selection.min_api_version,
        };
        const layer_names = [_][*:0]const u8{layer.ptr};
        const sync_on: c.VkBool32 = c.VK_TRUE;
        const settings = [_]c.VkLayerSettingEXT{.{
            .pLayerName = layer.ptr,
            .pSettingName = "validate_sync",
            .type = c.VK_LAYER_SETTING_TYPE_BOOL32_EXT,
            .valueCount = 1,
            .pValues = &sync_on,
        }};
        const settings_info: c.VkLayerSettingsCreateInfoEXT = .{
            .sType = c.VK_STRUCTURE_TYPE_LAYER_SETTINGS_CREATE_INFO_EXT,
            .settingCount = settings.len,
            .pSettings = &settings,
        };
        // Reports what happens inside `vkCreateInstance` and `vkDestroyInstance`, which the
        // persistent messenger cannot see: that is where leaked objects are reported.
        const creation_messenger = self.messengerInfo(&settings_info);
        const info: c.VkInstanceCreateInfo = .{
            .sType = c.VK_STRUCTURE_TYPE_INSTANCE_CREATE_INFO,
            .pNext = if (validation) &creation_messenger else null,
            .pApplicationInfo = &app,
            .enabledLayerCount = if (validation) 1 else 0,
            .ppEnabledLayerNames = @ptrCast(&layer_names),
            .enabledExtensionCount = @intCast(wanted.len),
            .ppEnabledExtensionNames = @ptrCast(wanted.ptr),
        };
        const created = self.injected(.create_instance) orelse self.global.vkCreateInstance(&info, null, &self.instance);
        if (created != c.VK_SUCCESS) {
            self.instance = null;
            return failed(created, "vkCreateInstance");
        }

        const get = self.get_instance_proc_addr.?;
        self.destroy_instance = dispatch.lookup(c.PFN_vkDestroyInstance, get, self.instance, "vkDestroyInstance");
        if (self.injected(.load_instance)) |result| return failed(result, "loading instance functions");
        self.instance_fns = dispatch.load(dispatch.Instance, get, self.instance) catch
            return error.DeviceCreationFailed;
    }

    fn messengerInfo(self: *Device, next: ?*const anyopaque) c.VkDebugUtilsMessengerCreateInfoEXT {
        return .{
            .sType = c.VK_STRUCTURE_TYPE_DEBUG_UTILS_MESSENGER_CREATE_INFO_EXT,
            .pNext = next,
            .messageSeverity = @as(u32, c.VK_DEBUG_UTILS_MESSAGE_SEVERITY_ERROR_BIT_EXT) |
                @as(u32, c.VK_DEBUG_UTILS_MESSAGE_SEVERITY_WARNING_BIT_EXT) |
                @as(u32, c.VK_DEBUG_UTILS_MESSAGE_SEVERITY_INFO_BIT_EXT),
            .messageType = @as(u32, c.VK_DEBUG_UTILS_MESSAGE_TYPE_GENERAL_BIT_EXT) |
                @as(u32, c.VK_DEBUG_UTILS_MESSAGE_TYPE_VALIDATION_BIT_EXT) |
                @as(u32, c.VK_DEBUG_UTILS_MESSAGE_TYPE_PERFORMANCE_BIT_EXT),
            .pfnUserCallback = &onMessage,
            .pUserData = &self.messages,
        };
    }

    fn createMessenger(self: *Device) interface.InitError!void {
        self.debug_fns = dispatch.load(dispatch.DebugUtils, self.get_instance_proc_addr.?, self.instance) catch
            return error.DeviceCreationFailed;
        const info = self.messengerInfo(null);
        const created = self.injected(.create_messenger) orelse
            self.debug_fns.vkCreateDebugUtilsMessengerEXT(self.instance, &info, null, &self.messenger);
        if (created != c.VK_SUCCESS) {
            self.messenger = null;
            return failed(created, "vkCreateDebugUtilsMessengerEXT");
        }
    }

    fn createSurface(self: *Device) interface.InitError!void {
        const get = self.get_instance_proc_addr.?;
        self.surface_fns = dispatch.load(dispatch.Surface, get, self.instance) catch
            return error.DeviceCreationFailed;
        if (self.injected(.create_surface)) |result| return failed(result, "creating the window surface");

        const window = self.desc.surface;
        const created: c.VkResult = switch (window.kind) {
            .win32_hwnd => if (comptime builtin.os.tag == .windows) blk: {
                const fns = dispatch.load(dispatch.Win32Surface, get, self.instance) catch
                    return error.DeviceCreationFailed;
                const payload = window.win32().?;
                var info: c.VkWin32SurfaceCreateInfoKHR = .{ .sType = c.VK_STRUCTURE_TYPE_WIN32_SURFACE_CREATE_INFO_KHR };
                // `HINSTANCE` and `HWND` are handles, not addresses of the structs `windows.h`
                // types them as, so their values have no alignment to check: copy the bits.
                handleInto(&info.hinstance, payload.hinstance);
                handleInto(&info.hwnd, payload.hwnd);
                break :blk fns.vkCreateWin32SurfaceKHR(self.instance, &info, null, &self.surface);
            } else unreachable,
            .xlib_window => if (comptime builtin.os.tag == .linux) blk: {
                const fns = dispatch.load(dispatch.XlibSurface, get, self.instance) catch
                    return error.DeviceCreationFailed;
                const payload = window.xlib().?;
                const info: c.VkXlibSurfaceCreateInfoKHR = .{
                    .sType = c.VK_STRUCTURE_TYPE_XLIB_SURFACE_CREATE_INFO_KHR,
                    .dpy = @ptrCast(payload.display),
                    .window = @intCast(payload.window),
                };
                break :blk fns.vkCreateXlibSurfaceKHR(self.instance, &info, null, &self.surface);
            } else unreachable,
            .wayland_surface => if (comptime builtin.os.tag == .linux) blk: {
                const fns = dispatch.load(dispatch.WaylandSurface, get, self.instance) catch
                    return error.DeviceCreationFailed;
                const payload = window.wayland().?;
                const info: c.VkWaylandSurfaceCreateInfoKHR = .{
                    .sType = c.VK_STRUCTURE_TYPE_WAYLAND_SURFACE_CREATE_INFO_KHR,
                    .display = @ptrCast(payload.display),
                    .surface = @ptrCast(payload.surface),
                };
                break :blk fns.vkCreateWaylandSurfaceKHR(self.instance, &info, null, &self.surface);
            } else unreachable,
            // `surfaceExtension` refused every other kind before anything was created.
            .none, .metal_layer, .native_window => unreachable,
        };
        if (created != c.VK_SUCCESS) {
            self.surface = null;
            return failed(created, "creating the window surface");
        }
    }

    fn chooseDevice(self: *Device, presenting: bool) interface.InitError!void {
        const gpa = self.gpa;
        const needs: selection.Needs = .{ .present = presenting };

        const physicals = try self.listPhysicalDevices();
        defer gpa.free(physicals);

        const candidates = try gpa.alloc(selection.Candidate, physicals.len);
        defer gpa.free(candidates);
        for (physicals, candidates, 0..) |physical, *candidate, i| {
            candidate.* = try self.readCandidate(physical, @intCast(i), needs);
        }

        const chosen = if (self.injected(.select_device) != null) null else selection.choose(candidates, needs);
        for (physicals, candidates) |physical, candidate| {
            const lacking = selection.unmet(candidate, needs);
            if (lacking.none()) continue;
            var props: c.VkPhysicalDeviceProperties = undefined;
            self.instance_fns.vkGetPhysicalDeviceProperties(physical, &props);
            var reasons: [256]u8 = undefined;
            log.info("vulkan: '{s}' is refused; it lacks {s}", .{
                std.mem.sliceTo(&props.deviceName, 0),
                lacking.describe(&reasons),
            });
        }
        const index = chosen orelse {
            if (self.injected(.select_device) != null) {
                log.warn("vulkan: device selection refused every device (injected)", .{});
            } else {
                log.warn("vulkan: none of the {d} Vulkan devices meets Foundry's floor{s}", .{
                    physicals.len,
                    if (presenting) " and presents to this window" else "",
                });
            }
            return error.DeviceCreationFailed;
        };

        self.physical = physicals[index];
        self.queue_family = candidates[index].queue_family.?;
        var props: c.VkPhysicalDeviceProperties = undefined;
        self.instance_fns.vkGetPhysicalDeviceProperties(self.physical, &props);
        self.adapter = .{
            .name_buf = props.deviceName,
            .device_type = candidates[index].device_type,
            .vendor_id = props.vendorID,
            .device_id = props.deviceID,
            .api_version = props.apiVersion,
            .driver_version = props.driverVersion,
        };
        self.limits = props.limits;

        var properties: c.VkPhysicalDeviceMemoryProperties = undefined;
        self.instance_fns.vkGetPhysicalDeviceMemoryProperties(self.physical, &properties);
        self.memory_type_count = @min(properties.memoryTypeCount, self.memory_types.len);
        for (properties.memoryTypes[0..self.memory_type_count], self.memory_types[0..self.memory_type_count]) |native, *flags| {
            const bits = native.propertyFlags;
            flags.* = .{
                .device_local = bits & @as(u32, c.VK_MEMORY_PROPERTY_DEVICE_LOCAL_BIT) != 0,
                .host_visible = bits & @as(u32, c.VK_MEMORY_PROPERTY_HOST_VISIBLE_BIT) != 0,
                .host_coherent = bits & @as(u32, c.VK_MEMORY_PROPERTY_HOST_COHERENT_BIT) != 0,
                .host_cached = bits & @as(u32, c.VK_MEMORY_PROPERTY_HOST_CACHED_BIT) != 0,
            };
        }
    }

    fn readCandidate(
        self: *Device,
        physical: c.VkPhysicalDevice,
        index: u32,
        needs: selection.Needs,
    ) interface.InitError!selection.Candidate {
        const gpa = self.gpa;
        var props: c.VkPhysicalDeviceProperties = undefined;
        self.instance_fns.vkGetPhysicalDeviceProperties(physical, &props);

        var candidate: selection.Candidate = .{
            .index = index,
            .device_type = deviceType(props.deviceType),
            .vendor_id = props.vendorID,
            .device_id = props.deviceID,
            .api_version = props.apiVersion,
            .dynamic_rendering = false,
            .synchronization2 = false,
            .shader_demote_to_helper_invocation = false,
            .timeline_semaphore = false,
            .depth_bias_clamp = false,
            .swapchain = false,
            .graphics = false,
            .queue_family = null,
        };

        // The 1.2 and 1.3 feature structures may only be passed to a device that has them.
        if (selection.meetsFloor(props.apiVersion)) {
            var v13: c.VkPhysicalDeviceVulkan13Features = .{ .sType = c.VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_VULKAN_1_3_FEATURES };
            var v12: c.VkPhysicalDeviceVulkan12Features = .{ .sType = c.VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_VULKAN_1_2_FEATURES, .pNext = &v13 };
            var features: c.VkPhysicalDeviceFeatures2 = .{ .sType = c.VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_FEATURES_2, .pNext = &v12 };
            self.instance_fns.vkGetPhysicalDeviceFeatures2(physical, &features);
            candidate.dynamic_rendering = v13.dynamicRendering != 0;
            candidate.synchronization2 = v13.synchronization2 != 0;
            candidate.shader_demote_to_helper_invocation = v13.shaderDemoteToHelperInvocation != 0;
            candidate.timeline_semaphore = v12.timelineSemaphore != 0;
            candidate.depth_bias_clamp = features.features.depthBiasClamp != 0;
        }

        const families = try self.listQueueFamilies(physical);
        defer gpa.free(families);
        const usable = try gpa.alloc(selection.QueueFamily, families.len);
        defer gpa.free(usable);
        for (families, usable, 0..) |family, *entry, i| {
            entry.* = .{ .graphics = (family.queueFlags & @as(u32, c.VK_QUEUE_GRAPHICS_BIT)) != 0 };
            if (entry.graphics) candidate.graphics = true;
            if (needs.present) entry.present = self.presentsTo(physical, @intCast(i));
        }
        candidate.queue_family = selection.queueFamily(usable, needs);

        if (needs.present) {
            const extensions = try self.listDeviceExtensions(physical);
            defer gpa.free(extensions);
            candidate.swapchain = named("extensionName", extensions, c.VK_KHR_SWAPCHAIN_EXTENSION_NAME);
        }
        return candidate;
    }

    fn presentsTo(self: *Device, physical: c.VkPhysicalDevice, family: u32) bool {
        var supported: c.VkBool32 = c.VK_FALSE;
        const asked = self.surface_fns.vkGetPhysicalDeviceSurfaceSupportKHR(physical, family, self.surface, &supported);
        if (asked != c.VK_SUCCESS) {
            log.info("vulkan: could not ask whether queue family {d} presents: {s}", .{ family, vk.resultName(asked) });
            return false;
        }
        return supported != 0;
    }

    fn createDevice(self: *Device, presenting: bool) interface.InitError!void {
        const priority: f32 = 1.0;
        const queue_info: c.VkDeviceQueueCreateInfo = .{
            .sType = c.VK_STRUCTURE_TYPE_DEVICE_QUEUE_CREATE_INFO,
            .queueFamilyIndex = self.queue_family,
            .queueCount = 1,
            .pQueuePriorities = &priority,
        };
        // The floor's features, and one optional one a sampler asks for when the device has it.
        var supported: c.VkPhysicalDeviceFeatures2 = .{ .sType = c.VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_FEATURES_2 };
        self.instance_fns.vkGetPhysicalDeviceFeatures2(self.physical, &supported);
        self.sampler_anisotropy = supported.features.samplerAnisotropy != 0;
        var v13: c.VkPhysicalDeviceVulkan13Features = .{
            .sType = c.VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_VULKAN_1_3_FEATURES,
            .synchronization2 = c.VK_TRUE,
            .dynamicRendering = c.VK_TRUE,
            // `render3d`'s mask fragment discards, which SPIR-V 1.6 spells as a demote.
            .shaderDemoteToHelperInvocation = c.VK_TRUE,
        };
        var v12: c.VkPhysicalDeviceVulkan12Features = .{
            .sType = c.VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_VULKAN_1_2_FEATURES,
            .pNext = &v13,
            .timelineSemaphore = c.VK_TRUE,
        };
        var features: c.VkPhysicalDeviceFeatures2 = .{
            .sType = c.VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_FEATURES_2,
            .pNext = &v12,
            .features = .{ .depthBiasClamp = c.VK_TRUE, .samplerAnisotropy = if (self.sampler_anisotropy) c.VK_TRUE else c.VK_FALSE },
        };
        const extensions = [_][*:0]const u8{c.VK_KHR_SWAPCHAIN_EXTENSION_NAME};
        const info: c.VkDeviceCreateInfo = .{
            .sType = c.VK_STRUCTURE_TYPE_DEVICE_CREATE_INFO,
            .pNext = &features,
            .queueCreateInfoCount = 1,
            .pQueueCreateInfos = &queue_info,
            .enabledExtensionCount = if (presenting) extensions.len else 0,
            .ppEnabledExtensionNames = @ptrCast(&extensions),
        };
        const created = self.injected(.create_device) orelse
            self.instance_fns.vkCreateDevice(self.physical, &info, null, &self.device);
        if (created != c.VK_SUCCESS) {
            self.device = null;
            return failed(created, "vkCreateDevice");
        }

        if (self.injected(.load_device)) |result| return failed(result, "loading device functions");
        self.device_fns = dispatch.load(dispatch.Device, self.instance_fns.vkGetDeviceProcAddr, self.device) catch
            return error.DeviceCreationFailed;
        self.device_fns.vkGetDeviceQueue(self.device, self.queue_family, 0, &self.queue);
    }

    fn createQueueObjects(self: *Device) interface.InitError!void {
        const type_info: c.VkSemaphoreTypeCreateInfo = .{
            .sType = c.VK_STRUCTURE_TYPE_SEMAPHORE_TYPE_CREATE_INFO,
            .semaphoreType = c.VK_SEMAPHORE_TYPE_TIMELINE,
            .initialValue = 0,
        };
        const semaphore_info: c.VkSemaphoreCreateInfo = .{
            .sType = c.VK_STRUCTURE_TYPE_SEMAPHORE_CREATE_INFO,
            .pNext = &type_info,
        };
        const timed = self.injected(.create_timeline) orelse
            self.device_fns.vkCreateSemaphore(self.device, &semaphore_info, null, &self.timeline_semaphore);
        if (timed != c.VK_SUCCESS) {
            self.timeline_semaphore = null;
            return failed(timed, "creating the timeline semaphore");
        }

        const pool_info: c.VkCommandPoolCreateInfo = .{
            .sType = c.VK_STRUCTURE_TYPE_COMMAND_POOL_CREATE_INFO,
            .flags = @as(u32, c.VK_COMMAND_POOL_CREATE_RESET_COMMAND_BUFFER_BIT),
            .queueFamilyIndex = self.queue_family,
        };
        const pooled = self.injected(.create_command_pool) orelse
            self.device_fns.vkCreateCommandPool(self.device, &pool_info, null, &self.command_pool);
        if (pooled != c.VK_SUCCESS) {
            self.command_pool = null;
            return failed(pooled, "vkCreateCommandPool");
        }
    }

    fn createEmptySetLayout(self: *Device) interface.InitError!void {
        const info: c.VkDescriptorSetLayoutCreateInfo = .{
            .sType = c.VK_STRUCTURE_TYPE_DESCRIPTOR_SET_LAYOUT_CREATE_INFO,
        };
        const created = self.injected(.create_empty_set_layout) orelse
            self.device_fns.vkCreateDescriptorSetLayout(self.device, &info, null, &self.empty_set_layout);
        if (created != c.VK_SUCCESS) {
            self.empty_set_layout = null;
            return failed(created, "creating the empty descriptor-set layout");
        }
    }

    /// Releases everything this device created, newest first, then the device itself. Waits for
    /// nothing: `deinit` has already waited, and a device that failed to initialize submitted
    /// nothing. Destroying the pool frees every command buffer it allocated.
    fn teardown(self: *Device) void {
        const gpa = self.gpa;
        // One driver faults in `vkDestroyDevice` after presenting. There, everything below is still
        // released, but the empty device stays, with the instance and the library its threads may be
        // running in, for the system to take back when the process ends.
        const keep_device = self.device != null and self.has_presented and
            selection.faultsDestroyingDevice(builtin.os.tag, self.adapter.vendor_id, self.adapter.driver_version);
        if (self.device != null) {
            // Dependency backings are destroyed in one ordered sweep below. A lost device may
            // leave retirement entries unresolved, so ref drops during this sweep must not append
            // new entries or destroy a set layout ahead of a descriptor pool that still uses it.
            self.tearing_down = true;
            // Only a device whose table loaded can have made a resource, so these loops are empty
            // on every path that could not call them.
            for (self.retired.entries.items) |entry| entry.backing.release(self);

            var pipelines = self.pipelines.iterator();
            while (pipelines.next()) |entry| self.device_fns.vkDestroyPipeline(self.device, entry.value.native, null);
            var shaders = self.shaders.iterator();
            while (shaders.next()) |entry| {
                self.device_fns.vkDestroyShaderModule(self.device, entry.value.native, null);
                gpa.free(entry.value.bytes);
            }
            var bind_groups = self.bind_groups.iterator();
            while (bind_groups.next()) |entry| {
                _ = self.device_fns.vkFreeDescriptorSets(self.device, entry.value.pool.native, 1, &entry.value.native);
                gpa.free(entry.value.entries);
            }
            for (self.descriptor_pools.items) |pool| {
                self.device_fns.vkDestroyDescriptorPool(self.device, pool.native, null);
                gpa.destroy(pool);
            }
            // Pipeline layouts before the descriptor-set layouts they contain.
            for (self.pipeline_layout_backings.items) |backing| {
                if (!backing.released) {
                    self.device_fns.vkDestroyPipelineLayout(self.device, backing.native, null);
                    gpa.free(backing.groups);
                }
                gpa.destroy(backing);
            }
            for (self.bind_group_layout_backings.items) |backing| {
                if (!backing.released) {
                    self.device_fns.vkDestroyDescriptorSetLayout(self.device, backing.native, null);
                    gpa.free(backing.entries);
                }
                gpa.destroy(backing);
            }
            if (self.empty_set_layout != null) {
                self.device_fns.vkDestroyDescriptorSetLayout(self.device, self.empty_set_layout, null);
            }

            var buffers = self.buffers.iterator();
            while (buffers.next()) |e| Retired.release(.{ .buffer = .{ .native = e.value.native, .allocation = e.value.allocation } }, self);
            var textures = self.textures.iterator();
            while (textures.next()) |e| {
                // A swapchain image belongs to its swapchain, released below.
                if (e.value.swapchain) continue;
                Retired.release(.{ .texture = .{
                    .image = e.value.image,
                    .view = e.value.view,
                    .layer_views = e.value.layer_views,
                    .allocation = e.value.allocation,
                } }, self);
            }
            var samplers = self.samplers.iterator();
            while (samplers.next()) |e| Retired.release(.{ .sampler = e.value.native }, self);
            // Views and present-wait semaphores, then the swapchain, then the slots' acquire
            // semaphores: `deinit` waited for the queue to go idle first, or the device is lost.
            self.releaseSwapchain();
            for (self.acquire_semaphores) |semaphore| {
                if (semaphore != null) self.device_fns.vkDestroySemaphore(self.device, semaphore, null);
            }
            if (self.command_pool != null) self.device_fns.vkDestroyCommandPool(self.device, self.command_pool, null);
            if (self.timeline_semaphore != null) self.device_fns.vkDestroySemaphore(self.device, self.timeline_semaphore, null);
            if (keep_device) {
                log.info("vulkan: this Intel driver faults when a device that has presented is destroyed, so it is left to the system", .{});
            } else {
                self.instance_fns.vkDestroyDevice(self.device, null);
            }
        }
        if (self.surface != null) self.surface_fns.vkDestroySurfaceKHR(self.instance, self.surface, null);
        if (self.messenger != null) self.debug_fns.vkDestroyDebugUtilsMessengerEXT(self.instance, self.messenger, null);
        if (self.instance != null and !keep_device) {
            if (self.destroy_instance) |destroy| {
                destroy(self.instance, null);
            } else {
                log.warn("vulkan: the loader provides no 'vkDestroyInstance', so the instance leaks", .{});
            }
        }
        // Last: every function called above lives in it.
        if (!keep_device) {
            if (self.loader) |*library| library.close();
        }

        self.timeline.deinit(gpa);
        for (self.command_buffers.items) |cb| gpa.destroy(cb);
        self.command_buffers.deinit(gpa);
        self.free_command_buffers.deinit(gpa);
        for (self.render_passes.items) |rp| gpa.destroy(rp);
        self.render_passes.deinit(gpa);
        self.free_render_passes.deinit(gpa);
        self.free_native.deinit(gpa);
        self.retired.deinit(gpa);
        self.buffers.deinit(gpa);
        self.textures.deinit(gpa);
        self.samplers.deinit(gpa);
        self.shaders.deinit(gpa);
        self.bind_group_layouts.deinit(gpa);
        self.bind_groups.deinit(gpa);
        self.pipeline_layouts.deinit(gpa);
        self.pipelines.deinit(gpa);
        self.descriptor_pools.deinit(gpa);
        self.bind_group_layout_backings.deinit(gpa);
        self.pipeline_layout_backings.deinit(gpa);
        gpa.destroy(self);
    }

    // -- enumeration -----------------------------------------------------------------

    fn listLayers(self: *Device) interface.InitError![]c.VkLayerProperties {
        const Fetch = struct {
            fn call(device: *Device, count: *u32, items: ?[*]c.VkLayerProperties) c.VkResult {
                return device.injected(.instance_layers) orelse
                    device.global.vkEnumerateInstanceLayerProperties(count, items);
            }
        };
        return enumerate(self.gpa, c.VkLayerProperties, self, Fetch.call, "vkEnumerateInstanceLayerProperties");
    }

    fn listInstanceExtensions(self: *Device, layer: ?[*:0]const u8) interface.InitError![]c.VkExtensionProperties {
        const Context = struct { device: *Device, layer: ?[*:0]const u8 };
        const Fetch = struct {
            fn call(context: Context, count: *u32, items: ?[*]c.VkExtensionProperties) c.VkResult {
                return context.device.injected(.instance_extensions) orelse
                    context.device.global.vkEnumerateInstanceExtensionProperties(context.layer, count, items);
            }
        };
        const context: Context = .{ .device = self, .layer = layer };
        return enumerate(self.gpa, c.VkExtensionProperties, context, Fetch.call, "vkEnumerateInstanceExtensionProperties");
    }

    fn listPhysicalDevices(self: *Device) interface.InitError![]c.VkPhysicalDevice {
        const Fetch = struct {
            fn call(device: *Device, count: *u32, items: ?[*]c.VkPhysicalDevice) c.VkResult {
                return device.injected(.enumerate_devices) orelse
                    device.instance_fns.vkEnumeratePhysicalDevices(device.instance, count, items);
            }
        };
        return enumerate(self.gpa, c.VkPhysicalDevice, self, Fetch.call, "vkEnumeratePhysicalDevices");
    }

    fn listQueueFamilies(self: *Device, physical: c.VkPhysicalDevice) interface.InitError![]c.VkQueueFamilyProperties {
        const Context = struct { device: *Device, physical: c.VkPhysicalDevice };
        const Fetch = struct {
            fn call(context: Context, count: *u32, items: ?[*]c.VkQueueFamilyProperties) c.VkResult {
                context.device.instance_fns.vkGetPhysicalDeviceQueueFamilyProperties(context.physical, count, items);
                return c.VK_SUCCESS;
            }
        };
        const context: Context = .{ .device = self, .physical = physical };
        return enumerate(self.gpa, c.VkQueueFamilyProperties, context, Fetch.call, "vkGetPhysicalDeviceQueueFamilyProperties");
    }

    fn listDeviceExtensions(self: *Device, physical: c.VkPhysicalDevice) interface.InitError![]c.VkExtensionProperties {
        const Context = struct { device: *Device, physical: c.VkPhysicalDevice };
        const Fetch = struct {
            fn call(context: Context, count: *u32, items: ?[*]c.VkExtensionProperties) c.VkResult {
                return context.device.instance_fns.vkEnumerateDeviceExtensionProperties(context.physical, null, count, items);
            }
        };
        const context: Context = .{ .device = self, .physical = physical };
        return enumerate(self.gpa, c.VkExtensionProperties, context, Fetch.call, "vkEnumerateDeviceExtensionProperties");
    }
};

// -- command buffer ------------------------------------------------------------------

test "M24: staged per-frame vertex updates use the waited frame ring" {
    try @import("../../frame_vertices.zig").updateProof(@This());
}

pub const CommandBuffer = struct {
    device: *Device,
    native: c.VkCommandBuffer,
    /// This recording's number in the device's timeline.
    recording: u64,
    /// Begun, and neither submitted nor discarded.
    open: bool,
    /// The recording names a swapchain image, so its submission may have to consume the frame's
    /// acquire signal; `draws_surface` when it renders into one, which is what earns a present.
    uses_surface: bool = false,
    draws_surface: bool = false,

    /// Closes the recording and hands it to the queue, signalling the timeline with its serial.
    /// Consumes the command buffer whatever it returns. A second submit is a caller's mistake the
    /// null backend reports as rule 8; this backend queues nothing twice.
    pub fn submit(self: *CommandBuffer) interface.CommandError!void {
        if (!self.open) return;
        const dev = self.device;
        self.open = false;
        if (dev.lost) return dev.refuseSubmission(self, c.VK_ERROR_DEVICE_LOST, "submit", false);

        const ended = dev.device_fns.vkEndCommandBuffer(self.native);
        if (ended != c.VK_SUCCESS) return dev.refuseSubmission(self, ended, "vkEndCommandBuffer", false);

        const serial = dev.timeline.submitted + 1;
        const buffers = [_]c.VkCommandBufferSubmitInfo{.{
            .sType = c.VK_STRUCTURE_TYPE_COMMAND_BUFFER_SUBMIT_INFO,
            .commandBuffer = self.native,
        }};
        // The first submission to use the frame's newly acquired image waits for it to be ready (§8).
        const waits_for_image = self.uses_surface and dev.acquire_pending;
        const waits = [_]c.VkSemaphoreSubmitInfo{.{
            .sType = c.VK_STRUCTURE_TYPE_SEMAPHORE_SUBMIT_INFO,
            .semaphore = dev.acquire_semaphores[dev.frame_slot],
            .stageMask = c.VK_PIPELINE_STAGE_2_ALL_COMMANDS_BIT,
        }};
        const signals = [_]c.VkSemaphoreSubmitInfo{.{
            .sType = c.VK_STRUCTURE_TYPE_SEMAPHORE_SUBMIT_INFO,
            .semaphore = dev.timeline_semaphore,
            .value = serial,
            .stageMask = c.VK_PIPELINE_STAGE_2_ALL_COMMANDS_BIT,
        }};
        const info: c.VkSubmitInfo2 = .{
            .sType = c.VK_STRUCTURE_TYPE_SUBMIT_INFO_2,
            .waitSemaphoreInfoCount = if (waits_for_image) 1 else 0,
            .pWaitSemaphoreInfos = &waits,
            .commandBufferInfoCount = buffers.len,
            .pCommandBufferInfos = &buffers,
            .signalSemaphoreInfoCount = signals.len,
            .pSignalSemaphoreInfos = &signals,
        };
        const fault = dev.faults.submit;
        dev.faults.submit = null;
        const queued = fault orelse dev.device_fns.vkQueueSubmit2(dev.queue, 1, &info, null);
        if (queued != c.VK_SUCCESS) return dev.refuseSubmission(self, queued, "vkQueueSubmit2", fault != null);

        const submitted = dev.timeline.submit(self.recording, self.native);
        assert.debugOnly(submitted == serial, "submission {d} signalled timeline value {d}", .{ submitted, serial });
        if (waits_for_image) dev.acquire_pending = false;
        // Only a draw that reached the queue has rendered the image; a discarded one never has.
        if (self.draws_surface and dev.in_frame) dev.frame_drew = true;
        dev.free_command_buffers.appendAssumeCapacity(self);
    }

    /// Opens a dynamic-rendering pass. Each attachment first moves from the state it is declared to
    /// arrive in to its attachment layout, and `end` moves it to its declared final state (§7). The
    /// render area is the attachments' common extent, and viewport and scissor start covering it,
    /// as Metal's do.
    pub fn beginRenderPass(self: *CommandBuffer, desc: command.RenderPassDesc) interface.CommandError!*RenderPass {
        const dev = self.device;
        const gpa = dev.gpa;
        const pass = if (dev.free_render_passes.pop()) |reused| reused else blk: {
            const fresh = try gpa.create(RenderPass);
            errdefer gpa.destroy(fresh);
            // Room to recycle it is reserved with it, so `end` can never fail to return it.
            try dev.free_render_passes.ensureTotalCapacity(gpa, dev.render_passes.items.len + 1);
            try dev.render_passes.append(gpa, fresh);
            break :blk fresh;
        };
        pass.* = .{ .device = dev, .cmd = self, .live = self.open };
        if (!self.open) return pass;

        var barriers: [max_pass_textures]c.VkImageMemoryBarrier2 = undefined;
        var barrier_count: usize = 0;
        var area: ?resource.Extent2D = null;

        var colors: [max_attachments]c.VkRenderingAttachmentInfo = undefined;
        const color_count = @min(desc.color.len, max_attachments);
        for (desc.color[0..color_count], colors[0..color_count]) |attachment, *native| {
            const state = dev.textures.get(attachment.texture);
            native.* = .{
                .sType = c.VK_STRUCTURE_TYPE_RENDERING_ATTACHMENT_INFO,
                .imageView = if (state) |s| attachmentView(s, attachment.layer) else null,
                .imageLayout = c.VK_IMAGE_LAYOUT_COLOR_ATTACHMENT_OPTIMAL,
                .loadOp = loadOp(attachment.load),
                .storeOp = storeOp(attachment.store),
                .clearValue = clearValue(attachment.load),
            };
            const s = state orelse continue;
            if (s.swapchain) {
                self.uses_surface = true;
                self.draws_surface = true;
            }
            if (attachment.initial_state != .render_target) {
                barriers[barrier_count] = imageBarrier(s, attachment.initial_state, .render_target);
                barrier_count += 1;
            }
            // The barrier into the attachment layout isolates the pass from any earlier transfer.
            s.last_write = 0;
            area = commonExtent(area, s.desc.size);
            pass.addFinal(attachment.texture, .render_target, attachment.final_state);

            // A resolve target is written by the pass, in the attachment layout, and then leaves
            // for its own final state like any attachment (`render3d.md` §4.2).
            const resolve = attachment.resolve orelse continue;
            const r = dev.textures.get(resolve.texture) orelse continue;
            native.resolveMode = c.VK_RESOLVE_MODE_AVERAGE_BIT;
            native.resolveImageView = r.view;
            native.resolveImageLayout = c.VK_IMAGE_LAYOUT_COLOR_ATTACHMENT_OPTIMAL;
            if (r.swapchain) {
                self.uses_surface = true;
                self.draws_surface = true;
            }
            if (resolve.initial_state != .render_target) {
                barriers[barrier_count] = imageBarrier(r, resolve.initial_state, .render_target);
                barrier_count += 1;
            }
            r.last_write = 0;
            pass.addFinal(resolve.texture, .render_target, resolve.final_state);
        }

        var depth: c.VkRenderingAttachmentInfo = undefined;
        var depth_ptr: ?*const c.VkRenderingAttachmentInfo = null;
        var stencil_ptr: ?*const c.VkRenderingAttachmentInfo = null;
        if (desc.depth) |attachment| {
            if (dev.textures.get(attachment.texture)) |s| {
                depth = .{
                    .sType = c.VK_STRUCTURE_TYPE_RENDERING_ATTACHMENT_INFO,
                    .imageView = s.view,
                    .imageLayout = c.VK_IMAGE_LAYOUT_DEPTH_STENCIL_ATTACHMENT_OPTIMAL,
                    .loadOp = loadOp(attachment.load),
                    .storeOp = storeOp(attachment.store),
                    .clearValue = clearValue(attachment.load),
                };
                depth_ptr = &depth;
                if (s.desc.format.hasStencil()) stencil_ptr = &depth;
                if (attachment.initial_state != .depth_stencil) {
                    barriers[barrier_count] = imageBarrier(s, attachment.initial_state, .depth_stencil);
                    barrier_count += 1;
                }
                s.last_write = 0;
                area = commonExtent(area, s.desc.size);
                pass.addFinal(attachment.texture, .depth_stencil, attachment.final_state);
            }
        }
        if (barrier_count > 0) self.imageBarriers(barriers[0..barrier_count]);

        const extent = area orelse resource.Extent2D{ .width = 1, .height = 1 };
        const info: c.VkRenderingInfo = .{
            .sType = c.VK_STRUCTURE_TYPE_RENDERING_INFO,
            .renderArea = .{ .extent = .{ .width = extent.width, .height = extent.height } },
            .layerCount = 1,
            .colorAttachmentCount = @intCast(color_count),
            .pColorAttachments = &colors,
            .pDepthAttachment = depth_ptr,
            .pStencilAttachment = stencil_ptr,
        };
        dev.device_fns.vkCmdBeginRendering(self.native, &info);
        pass.setViewport(.{ .width = @floatFromInt(extent.width), .height = @floatFromInt(extent.height) });
        pass.setScissor(.{ .width = extent.width, .height = extent.height });
        return pass;
    }

    /// §7's texture states as synchronization2 barriers, recorded in batches.
    pub fn textureBarrier(self: *CommandBuffer, barriers: []const command.TextureBarrier) interface.CommandError!void {
        if (!self.open) return;
        const dev = self.device;
        var batch: [16]c.VkImageMemoryBarrier2 = undefined;
        var len: usize = 0;
        for (barriers) |b| {
            // A dead handle is rule 9's to report; a real backend records nothing through it.
            const state = dev.textures.getConst(b.texture) orelse continue;
            if (state.swapchain) self.uses_surface = true;
            batch[len] = imageBarrier(state, b.from, b.to);
            len += 1;
            if (len == batch.len) {
                self.imageBarriers(batch[0..len]);
                len = 0;
            }
        }
        if (len > 0) self.imageBarriers(batch[0..len]);
    }

    fn imageBarriers(self: *CommandBuffer, barriers: []const c.VkImageMemoryBarrier2) void {
        const dependency: c.VkDependencyInfo = .{
            .sType = c.VK_STRUCTURE_TYPE_DEPENDENCY_INFO,
            .imageMemoryBarrierCount = @intCast(barriers.len),
            .pImageMemoryBarriers = barriers.ptr,
        };
        self.device.device_fns.vkCmdPipelineBarrier2(self.native, &dependency);
    }

    fn memoryBarrier(self: *CommandBuffer, src_stage: u64, src_access: u64, dst_stage: u64, dst_access: u64) void {
        const barrier: c.VkMemoryBarrier2 = .{
            .sType = c.VK_STRUCTURE_TYPE_MEMORY_BARRIER_2,
            .srcStageMask = src_stage,
            .srcAccessMask = src_access,
            .dstStageMask = dst_stage,
            .dstAccessMask = dst_access,
        };
        const dependency: c.VkDependencyInfo = .{
            .sType = c.VK_STRUCTURE_TYPE_DEPENDENCY_INFO,
            .memoryBarrierCount = 1,
            .pMemoryBarriers = &barrier,
        };
        self.device.device_fns.vkCmdPipelineBarrier2(self.native, &dependency);
    }

    fn transferWriteBarrier(self: *CommandBuffer) void {
        self.memoryBarrier(
            c.VK_PIPELINE_STAGE_2_TRANSFER_BIT,
            c.VK_ACCESS_2_TRANSFER_WRITE_BIT,
            c.VK_PIPELINE_STAGE_2_TRANSFER_BIT,
            c.VK_ACCESS_2_TRANSFER_READ_BIT | c.VK_ACCESS_2_TRANSFER_WRITE_BIT,
        );
    }

    /// Buffers have no layouts and the one queue needs no ownership transfer, but their declared
    /// state still supplies the memory dependency between a copy and its consumer (§7).
    pub fn bufferBarrier(self: *CommandBuffer, barriers: []const command.BufferBarrier) interface.CommandError!void {
        if (!self.open) return;
        const dev = self.device;
        var batch: [16]c.VkBufferMemoryBarrier2 = undefined;
        var len: usize = 0;
        for (barriers) |b| {
            const state = dev.buffers.getConst(b.buffer) orelse continue;
            const src = bufferState(b.from, state.desc.usage);
            const dst = bufferState(b.to, state.desc.usage);
            batch[len] = .{
                .sType = c.VK_STRUCTURE_TYPE_BUFFER_MEMORY_BARRIER_2,
                .srcStageMask = src.stages,
                .srcAccessMask = src.access,
                .dstStageMask = dst.stages,
                .dstAccessMask = dst.access,
                .srcQueueFamilyIndex = c.VK_QUEUE_FAMILY_IGNORED,
                .dstQueueFamilyIndex = c.VK_QUEUE_FAMILY_IGNORED,
                .buffer = state.native,
                .size = c.VK_WHOLE_SIZE,
            };
            len += 1;
            if (len == batch.len) {
                self.bufferBarriers(batch[0..len]);
                len = 0;
            }
        }
        if (len > 0) self.bufferBarriers(batch[0..len]);
    }

    fn bufferBarriers(self: *CommandBuffer, barriers: []const c.VkBufferMemoryBarrier2) void {
        const dependency: c.VkDependencyInfo = .{
            .sType = c.VK_STRUCTURE_TYPE_DEPENDENCY_INFO,
            .bufferMemoryBarrierCount = @intCast(barriers.len),
            .pBufferMemoryBarriers = barriers.ptr,
        };
        self.device.device_fns.vkCmdPipelineBarrier2(self.native, &dependency);
    }

    pub fn copyBufferToBuffer(self: *CommandBuffer, copy: command.BufferCopy) interface.CommandError!void {
        // A zero-sized copy copies nothing, and Vulkan does not accept one.
        if (!self.open or copy.size == 0) return;
        const dev = self.device;
        const src = dev.buffers.getConst(copy.src) orelse return;
        const dst = dev.buffers.getConst(copy.dst) orelse return;
        if (src.last_write == self.recording or dst.last_write == self.recording) self.transferWriteBarrier();
        const region = [_]c.VkBufferCopy{.{ .srcOffset = copy.src_offset, .dstOffset = copy.dst_offset, .size = copy.size }};
        dev.device_fns.vkCmdCopyBuffer(self.native, src.native, dst.native, region.len, &region);
        dev.buffers.get(copy.dst).?.last_write = self.recording;
        self.hostReadBarrier(dst);
    }

    /// Readback (`rhi.md` §8). The contract's pitch is whole texels and its offset a multiple of
    /// the texel size and of 4, so, unlike an upload, no layout needs repacking.
    pub fn copyTextureToBuffer(self: *CommandBuffer, copy: command.TextureToBufferCopy) interface.CommandError!void {
        if (!self.open or copy.size.isEmpty()) return;
        const dev = self.device;
        const src = dev.textures.getConst(copy.src) orelse return;
        const dst = dev.buffers.getConst(copy.dst) orelse return;
        if (src.last_write == self.recording or dst.last_write == self.recording) self.transferWriteBarrier();

        const region = [_]c.VkBufferImageCopy{.{
            .bufferOffset = copy.dst_offset,
            // In texels, where zero means tightly packed: the RHI's zero means the same.
            .bufferRowLength = copy.dst_bytes_per_row / src.desc.format.bytesPerTexel(),
            .imageSubresource = .{ .aspectMask = c.VK_IMAGE_ASPECT_COLOR_BIT, .mipLevel = copy.src_mip_level, .baseArrayLayer = copy.src_layer, .layerCount = 1 },
            .imageOffset = .{ .x = @intCast(copy.src_origin.x), .y = @intCast(copy.src_origin.y) },
            .imageExtent = .{ .width = copy.size.width, .height = copy.size.height, .depth = 1 },
        }};
        dev.device_fns.vkCmdCopyImageToBuffer(self.native, src.image, c.VK_IMAGE_LAYOUT_TRANSFER_SRC_OPTIMAL, dst.native, region.len, &region);
        dev.buffers.get(copy.dst).?.last_write = self.recording;
        self.hostReadBarrier(dst);
    }

    /// A fence makes device writes available, not visible to the host: a copy into a buffer the
    /// host will map needs its writes made visible to host reads before `waitIdle` hands it over.
    fn hostReadBarrier(self: *CommandBuffer, dst: *const BufferState) void {
        if (dst.desc.memory != .readback) return;
        self.memoryBarrier(
            c.VK_PIPELINE_STAGE_2_TRANSFER_BIT,
            c.VK_ACCESS_2_TRANSFER_WRITE_BIT,
            c.VK_PIPELINE_STAGE_2_HOST_BIT,
            c.VK_ACCESS_2_HOST_READ_BIT,
        );
    }

    /// A texture upload. A source layout Vulkan cannot express — a stride or offset that is not a
    /// whole number of texels — is first repacked on the GPU into a staging buffer this recording
    /// owns, and that buffer is retired with the recording (§5.3, `layout.zig`).
    pub fn copyBufferToTexture(self: *CommandBuffer, copy: command.BufferToTextureCopy) interface.CommandError!void {
        if (!self.open or copy.size.isEmpty()) return;
        const dev = self.device;
        const fns = &dev.device_fns;
        const src = dev.buffers.getConst(copy.src) orelse return;
        const dst = dev.textures.getConst(copy.dst) orelse return;
        const bytes_per_texel = dst.desc.format.bytesPerTexel();

        if (src.last_write == self.recording or dst.last_write == self.recording) self.transferWriteBarrier();

        var source_buffer = src.native;
        var source_offset: u64 = 0;
        var row_texels: u32 = copy.size.width;
        switch (layout.plan(copy.src_offset, copy.src_bytes_per_row, copy.size.width, copy.size.height, bytes_per_texel)) {
            .direct => |direct| {
                source_offset = direct.offset;
                row_texels = direct.row_texels;
            },
            .repack => |repack| {
                dev.reserveRetirement(1) catch return error.OutOfMemory;
                const usage = @as(u32, c.VK_BUFFER_USAGE_TRANSFER_SRC_BIT) | @as(u32, c.VK_BUFFER_USAGE_TRANSFER_DST_BIT);
                const staging = dev.makeBuffer(repack.packed_size, usage, .device_local) catch return error.OutOfMemory;
                // After this recording, never before it: released once it finishes or is discarded.
                dev.retired.retire(.{ .buffer = .{ .native = staging.native, .allocation = staging.allocation } }, self.recording);

                var regions: [64]c.VkBufferCopy = undefined;
                var row: u32 = 0;
                while (row < repack.rows) {
                    const count: u32 = @min(regions.len, repack.rows - row);
                    for (regions[0..count], row..) |*region, at| {
                        region.* = .{
                            .srcOffset = layout.rowOffset(copy.src_offset, repack.stride, @intCast(at)),
                            .dstOffset = @as(u64, @intCast(at)) * repack.row_bytes,
                            .size = repack.row_bytes,
                        };
                    }
                    fns.vkCmdCopyBuffer(self.native, src.native, staging.native, count, &regions);
                    row += count;
                }
                // The row copies wrote this staging buffer; the image copy below reads it.
                self.transferWriteBarrier();
                source_buffer = staging.native;
            },
        }

        // A copy writes one aspect; a depth format's is its depth.
        const aspect: u32 = if (dst.desc.format.isDepth()) @as(u32, c.VK_IMAGE_ASPECT_DEPTH_BIT) else @as(u32, c.VK_IMAGE_ASPECT_COLOR_BIT);
        const region = [_]c.VkBufferImageCopy{.{
            .bufferOffset = source_offset,
            .bufferRowLength = row_texels,
            .imageSubresource = .{ .aspectMask = aspect, .mipLevel = copy.dst_mip_level, .baseArrayLayer = copy.dst_layer, .layerCount = 1 },
            .imageOffset = .{ .x = @intCast(copy.dst_origin.x), .y = @intCast(copy.dst_origin.y) },
            .imageExtent = .{ .width = copy.size.width, .height = copy.size.height, .depth = 1 },
        }};
        fns.vkCmdCopyBufferToImage(self.native, source_buffer, dst.image, c.VK_IMAGE_LAYOUT_TRANSFER_DST_OPTIMAL, region.len, &region);
        dev.textures.get(copy.dst).?.last_write = self.recording;
    }

    /// Abandons a recording that will never be submitted. Nothing on the queue refers to its
    /// command buffer, so it is reset and free to begin again at once.
    pub fn discard(self: *CommandBuffer) void {
        if (!self.open) return;
        const dev = self.device;
        self.open = false;
        dev.timeline.discard(self.recording);
        if (!dev.lost) {
            const reset = dev.device_fns.vkResetCommandBuffer(self.native, 0);
            if (reset == c.VK_ERROR_DEVICE_LOST) dev.markLost("vkResetCommandBuffer", false);
        }
        dev.free_native.appendAssumeCapacity(self.native);
        dev.free_command_buffers.appendAssumeCapacity(self);
    }
};

// -- helpers -------------------------------------------------------------------------

/// Logs why initialization stopped at a Vulkan call, and returns the error that maps to.
fn failed(result: c.VkResult, comptime what: []const u8) interface.InitError {
    if (result == c.VK_ERROR_OUT_OF_HOST_MEMORY) return error.OutOfMemory;
    log.warn("vulkan: " ++ what ++ " failed: {s} ({d})", .{ vk.resultName(result), result });
    return error.DeviceCreationFailed;
}

/// Vulkan's two-call enumeration: ask how many, allocate, fetch, and start again if the set
/// changed in between. The caller frees the result.
fn enumerate(
    gpa: Allocator,
    comptime T: type,
    context: anytype,
    comptime fetch: fn (@TypeOf(context), *u32, ?[*]T) c.VkResult,
    comptime what: []const u8,
) interface.InitError![]T {
    for (0..8) |_| {
        var count: u32 = 0;
        const counted = fetch(context, &count, null);
        if (counted != c.VK_SUCCESS) return failed(counted, what);

        const items = try gpa.alloc(T, count);
        var written = count;
        const fetched = fetch(context, &written, items.ptr);
        if (fetched == c.VK_SUCCESS and written == count) return items;
        gpa.free(items);
        if (fetched != c.VK_SUCCESS and fetched != c.VK_INCOMPLETE) return failed(fetched, what);
    }
    log.warn("vulkan: " ++ what ++ " kept changing while it was read", .{});
    return error.DeviceCreationFailed;
}

/// Whether any of `items` has `field`, a NUL-padded name array, equal to `name`.
fn named(comptime field: []const u8, items: anytype, name: []const u8) bool {
    for (items) |*item| {
        if (std.mem.eql(u8, std.mem.sliceTo(&@field(item, field), 0), name)) return true;
    }
    return false;
}

/// The error a failed resource call maps to, logged unless it is plain host exhaustion.
fn resourceFailure(result: c.VkResult, comptime what: []const u8) interface.ResourceError {
    return switch (result) {
        c.VK_ERROR_OUT_OF_HOST_MEMORY => error.OutOfMemory,
        c.VK_ERROR_FORMAT_NOT_SUPPORTED => error.UnsupportedFormat,
        else => blk: {
            log.warn("vulkan: " ++ what ++ " failed: {s}", .{vk.resultName(result)});
            break :blk error.OutOfDeviceMemory;
        },
    };
}

fn shaderFailure(result: c.VkResult, comptime what: []const u8) interface.ResourceError {
    return switch (result) {
        c.VK_ERROR_OUT_OF_HOST_MEMORY => error.OutOfMemory,
        c.VK_ERROR_OUT_OF_DEVICE_MEMORY => error.OutOfDeviceMemory,
        else => blk: {
            log.warn("vulkan: " ++ what ++ " rejected SPIR-V: {s}", .{vk.resultName(result)});
            break :blk error.ShaderCompilationFailed;
        },
    };
}

fn descriptorFailure(result: c.VkResult, comptime what: []const u8) interface.ResourceError {
    return switch (result) {
        c.VK_ERROR_OUT_OF_HOST_MEMORY => error.OutOfMemory,
        c.VK_ERROR_OUT_OF_DEVICE_MEMORY, c.VK_ERROR_OUT_OF_POOL_MEMORY, c.VK_ERROR_FRAGMENTED_POOL => error.OutOfDeviceMemory,
        else => blk: {
            log.warn("vulkan: " ++ what ++ " failed: {s}", .{vk.resultName(result)});
            break :blk error.InvalidDescriptor;
        },
    };
}

fn pipelineFailure(result: c.VkResult, comptime what: []const u8) interface.ResourceError {
    return switch (result) {
        c.VK_ERROR_OUT_OF_HOST_MEMORY => error.OutOfMemory,
        c.VK_ERROR_OUT_OF_DEVICE_MEMORY => error.OutOfDeviceMemory,
        else => blk: {
            log.warn("vulkan: " ++ what ++ " rejected the pipeline: {s}", .{vk.resultName(result)});
            break :blk error.InvalidDescriptor;
        },
    };
}

fn descriptorType(binding_type: pipeline.BindingType) c.VkDescriptorType {
    return switch (binding_type) {
        .uniform_buffer => c.VK_DESCRIPTOR_TYPE_UNIFORM_BUFFER,
        .storage_buffer => c.VK_DESCRIPTOR_TYPE_STORAGE_BUFFER,
        .sampled_texture => c.VK_DESCRIPTOR_TYPE_SAMPLED_IMAGE,
        .sampler => c.VK_DESCRIPTOR_TYPE_SAMPLER,
    };
}

fn shaderStages(stages: pipeline.ShaderStages) c.VkShaderStageFlags {
    var flags: u32 = 0;
    if (stages.vertex) flags |= @as(u32, c.VK_SHADER_STAGE_VERTEX_BIT);
    if (stages.fragment) flags |= @as(u32, c.VK_SHADER_STAGE_FRAGMENT_BIT);
    return flags;
}

// -- render pass --------------------------------------------------------------------

/// Colour attachments a pass may name; the RHI's other backends allow the same eight.
const max_attachments = 8;
/// Every texture one pass can name: its colour attachments, a resolve target for each, and depth.
const max_pass_textures = max_attachments * 2 + 1;

/// The RHI's sample counts, 1 and 4 (`render3d.md` §4.2), as Vulkan's flag bits.
fn sampleCountBit(count: u32) c.VkSampleCountFlagBits {
    return switch (count) {
        4 => c.VK_SAMPLE_COUNT_4_BIT,
        else => c.VK_SAMPLE_COUNT_1_BIT,
    };
}

/// The frame ring's slots, as the other backends allow (`interface.DeviceDesc.frames_in_flight`).
const max_frames_in_flight = 4;

/// How long `beginFrame` waits for a swapchain image before reporting the surface unavailable, so a
/// window that presents nothing cannot stall input handling (§8).
const acquire_timeout_ns: u64 = 100 * std.time.ns_per_ms;

/// The surface decides the extent, unless it reports the special value that leaves it to the
/// swapchain; then the host's request is clamped to what the surface allows.
fn swapchainExtent(caps: *const c.VkSurfaceCapabilitiesKHR, requested: resource.Extent2D) c.VkExtent2D {
    if (caps.currentExtent.width != std.math.maxInt(u32)) return caps.currentExtent;
    return .{
        .width = @max(caps.minImageExtent.width, @min(requested.width, caps.maxImageExtent.width)),
        .height = @max(caps.minImageExtent.height, @min(requested.height, caps.maxImageExtent.height)),
    };
}

/// One more image than the surface's minimum, so a frame can acquire while another is presented,
/// within the surface's maximum when it has one. Independent of `frames_in_flight` (§8).
fn swapchainImageCount(caps: *const c.VkSurfaceCapabilitiesKHR) u32 {
    const wanted = caps.minImageCount + 1;
    return if (caps.maxImageCount != 0) @min(wanted, caps.maxImageCount) else wanted;
}

/// Opaque where the surface allows it; otherwise the first mode it does, so a compositor that only
/// inherits or premultiplies still gets a swapchain.
fn compositeAlpha(supported: c.VkCompositeAlphaFlagsKHR) c.VkCompositeAlphaFlagBitsKHR {
    for ([_]c.VkCompositeAlphaFlagBitsKHR{
        c.VK_COMPOSITE_ALPHA_OPAQUE_BIT_KHR,
        c.VK_COMPOSITE_ALPHA_INHERIT_BIT_KHR,
        c.VK_COMPOSITE_ALPHA_PRE_MULTIPLIED_BIT_KHR,
        c.VK_COMPOSITE_ALPHA_POST_MULTIPLIED_BIT_KHR,
    }) |mode| {
        if (supported & mode != 0) return mode;
    }
    return c.VK_COMPOSITE_ALPHA_OPAQUE_BIT_KHR;
}

pub const RenderPass = struct {
    device: *Device,
    cmd: *CommandBuffer,
    /// False once ended, and for a pass begun on a recording that was no longer open: nothing more
    /// is recorded through it.
    live: bool,
    ended: bool = false,
    finals: [max_pass_textures]command.TextureBarrier = undefined,
    final_count: usize = 0,

    /// The bound pipeline's layout. Vulkan scopes set bindings and push constants to it (§9).
    layout: ?*PipelineLayoutBacking = null,
    groups: [pipeline.max_bind_groups]pipeline.BindGroupHandle = @splat(.none),
    dirty_groups: u8 = 0,
    /// The caller's bytes, padded privately to Vulkan's four-byte granularity (§6).
    constants: [pipeline.max_inline_constant_bytes]u8 = @splat(0),
    constant_bytes: u32 = 0,
    constants_dirty: bool = false,
    /// Whether the bound pipeline's depth bias is dynamic state a pass may change.
    biased: bool = false,

    fn addFinal(self: *RenderPass, texture: resource.TextureHandle, from: resource.ResourceState, to: resource.ResourceState) void {
        self.finals[self.final_count] = .{ .texture = texture, .from = from, .to = to };
        self.final_count += 1;
    }

    pub fn setPipeline(self: *RenderPass, handle: pipeline.RenderPipelineHandle) void {
        if (!self.live) return;
        const state = self.device.pipelines.getConst(handle) orelse return;
        if (self.layout != state.layout) {
            // A different layout invalidates what the old one scoped: every group is bound again,
            // and the constants must be set again before the next draw (`rhi.md` §9).
            self.layout = state.layout;
            self.dirty_groups = (1 << pipeline.max_bind_groups) - 1;
            self.constant_bytes = 0;
            self.constants_dirty = false;
        }
        self.device.device_fns.vkCmdBindPipeline(self.cmd.native, c.VK_PIPELINE_BIND_POINT_GRAPHICS, state.native);
        // Dynamic state must be set before a draw; the pipeline's own is what Metal restores too.
        self.biased = state.depth_bias != null;
        if (state.depth_bias) |bias| self.device.device_fns.vkCmdSetDepthBias(self.cmd.native, bias.constant, bias.clamp, bias.slope);
    }

    /// Only after a biased pipeline: Vulkan ignores a dynamic bias where bias is disabled, which
    /// the null backend refuses (`shadows-local.md` §3).
    pub fn setDepthBias(self: *RenderPass, bias: pipeline.DepthBias) void {
        if (!self.live or !self.biased or !bias.isFinite()) return;
        self.device.device_fns.vkCmdSetDepthBias(self.cmd.native, bias.constant, bias.clamp, bias.slope);
    }

    /// Remembered, and bound at the next draw against whichever layout is bound then.
    pub fn setBindGroup(self: *RenderPass, index: u32, group: pipeline.BindGroupHandle) void {
        if (!self.live or index >= pipeline.max_bind_groups) return;
        self.groups[index] = group;
        self.dirty_groups |= @as(u8, 1) << @intCast(index);
    }

    pub fn setVertexBuffer(self: *RenderPass, slot: u32, buffer: resource.BufferHandle, offset: u64) void {
        if (!self.live or slot >= pipeline.max_vertex_buffers) return;
        const state = self.device.buffers.getConst(buffer) orelse return;
        const natives = [_]c.VkBuffer{state.native};
        const offsets = [_]u64{offset};
        self.device.device_fns.vkCmdBindVertexBuffers(self.cmd.native, slot, 1, &natives, &offsets);
    }

    pub fn setIndexBuffer(self: *RenderPass, buffer: resource.BufferHandle, index_format: format.IndexFormat, offset: u64) void {
        if (!self.live) return;
        const state = self.device.buffers.getConst(buffer) orelse return;
        self.device.device_fns.vkCmdBindIndexBuffer(self.cmd.native, state.native, offset, indexType(index_format));
    }

    /// Copied at the call, whole-block. Pushed at the next draw, when the layout it belongs to is
    /// known; nothing past the caller's slice is read.
    pub fn setInlineConstants(self: *RenderPass, bytes: []const u8) void {
        if (!self.live or bytes.len > pipeline.max_inline_constant_bytes) return;
        @memcpy(self.constants[0..bytes.len], bytes);
        const padded = std.mem.alignForward(usize, bytes.len, 4);
        @memset(self.constants[bytes.len..padded], 0);
        self.constant_bytes = @intCast(padded);
        self.constants_dirty = true;
    }

    /// Foundry's clip space is y-up and Vulkan's y-down. A viewport of negative height anchored at
    /// the rectangle's bottom edge maps one onto the other, and pipelines invert their front face
    /// to match (§6).
    pub fn setViewport(self: *RenderPass, viewport: command.Viewport) void {
        if (!self.live) return;
        const native = [_]c.VkViewport{.{
            .x = viewport.x,
            .y = viewport.y + viewport.height,
            .width = viewport.width,
            .height = -viewport.height,
            .minDepth = viewport.min_depth,
            .maxDepth = viewport.max_depth,
        }};
        self.device.device_fns.vkCmdSetViewport(self.cmd.native, 0, 1, &native);
    }

    /// Framebuffer coordinates, top-left origin, which the viewport's flip does not move.
    pub fn setScissor(self: *RenderPass, rect: command.ScissorRect) void {
        if (!self.live) return;
        const native = [_]c.VkRect2D{.{
            .offset = .{ .x = std.math.cast(i32, rect.x) orelse std.math.maxInt(i32), .y = std.math.cast(i32, rect.y) orelse std.math.maxInt(i32) },
            .extent = .{ .width = rect.width, .height = rect.height },
        }};
        self.device.device_fns.vkCmdSetScissor(self.cmd.native, 0, 1, &native);
    }

    pub fn draw(self: *RenderPass, params: command.Draw) void {
        if (!self.flush()) return;
        self.device.device_fns.vkCmdDraw(self.cmd.native, params.vertex_count, params.instance_count, params.first_vertex, params.first_instance);
    }

    pub fn drawIndexed(self: *RenderPass, params: command.DrawIndexed) void {
        if (!self.flush()) return;
        self.device.device_fns.vkCmdDrawIndexed(
            self.cmd.native,
            params.index_count,
            params.instance_count,
            params.first_index,
            params.base_vertex,
            params.first_instance,
        );
    }

    /// Binds what changed since the last draw against the bound layout. False when nothing valid
    /// could be drawn: no pipeline, or a pass that records nothing.
    fn flush(self: *RenderPass) bool {
        if (!self.live) return false;
        const bound_layout = self.layout orelse return false;
        const dev = self.device;
        for (0..pipeline.max_bind_groups) |i| {
            if ((self.dirty_groups >> @intCast(i)) & 1 == 0) continue;
            // A hole in the layout is an empty set nothing reads; nothing is bound there.
            if (i >= bound_layout.groups.len or bound_layout.groups[i] == null) continue;
            const group = dev.bind_groups.getConst(self.groups[i]) orelse continue;
            const set = [_]c.VkDescriptorSet{group.native};
            dev.device_fns.vkCmdBindDescriptorSets(self.cmd.native, c.VK_PIPELINE_BIND_POINT_GRAPHICS, bound_layout.native, @intCast(i), 1, &set, 0, null);
        }
        self.dirty_groups = 0;
        if (self.constants_dirty) {
            self.constants_dirty = false;
            // Bytes a layout does not declare go nowhere (`rhi.md` §9).
            const size = @min(self.constant_bytes, std.mem.alignForward(u32, bound_layout.inline_constant_bytes, 4));
            if (size > 0) {
                dev.device_fns.vkCmdPushConstants(
                    self.cmd.native,
                    bound_layout.native,
                    c.VK_SHADER_STAGE_VERTEX_BIT | c.VK_SHADER_STAGE_FRAGMENT_BIT,
                    0,
                    size,
                    &self.constants,
                );
            }
        }
        return true;
    }

    /// Ends rendering, moves each attachment to its declared final state, and returns the pass.
    pub fn end(self: *RenderPass) void {
        if (self.ended) return;
        self.ended = true;
        const dev = self.device;
        if (self.live) {
            self.live = false;
            dev.device_fns.vkCmdEndRendering(self.cmd.native);
            var barriers: [max_pass_textures]c.VkImageMemoryBarrier2 = undefined;
            var count: usize = 0;
            for (self.finals[0..self.final_count]) |final| {
                if (final.from == final.to) continue;
                // Destroyed during the pass: its backing waits for this recording, and nothing can
                // name it again, so no layout is owed.
                const state = dev.textures.getConst(final.texture) orelse continue;
                barriers[count] = imageBarrier(state, final.from, final.to);
                count += 1;
            }
            if (count > 0) self.cmd.imageBarriers(barriers[0..count]);
        }
        dev.free_render_passes.appendAssumeCapacity(self);
    }
};

fn commonExtent(so_far: ?resource.Extent2D, size: resource.Extent2D) resource.Extent2D {
    const current = so_far orelse return size;
    return .{ .width = @min(current.width, size.width), .height = @min(current.height, size.height) };
}

fn loadOp(action: command.LoadAction) c.VkAttachmentLoadOp {
    return switch (action) {
        .load => c.VK_ATTACHMENT_LOAD_OP_LOAD,
        .clear => c.VK_ATTACHMENT_LOAD_OP_CLEAR,
        .discard => c.VK_ATTACHMENT_LOAD_OP_DONT_CARE,
    };
}

fn storeOp(action: command.StoreAction) c.VkAttachmentStoreOp {
    return switch (action) {
        .store => c.VK_ATTACHMENT_STORE_OP_STORE,
        .discard => c.VK_ATTACHMENT_STORE_OP_DONT_CARE,
    };
}

fn clearValue(action: command.LoadAction) c.VkClearValue {
    return switch (action) {
        .clear => |value| switch (value) {
            .color => |rgba| .{ .color = .{ .float32 = rgba } },
            .depth_stencil => |ds| .{ .depthStencil = .{ .depth = ds.depth, .stencil = ds.stencil } },
        },
        .load, .discard => std.mem.zeroes(c.VkClearValue),
    };
}

fn indexType(index_format: format.IndexFormat) c.VkIndexType {
    return switch (index_format) {
        .uint16 => c.VK_INDEX_TYPE_UINT16,
        .uint32 => c.VK_INDEX_TYPE_UINT32,
    };
}

const DescriptorCounts = struct {
    uniform: u32 = 0,
    storage: u32 = 0,
    image: u32 = 0,
    sampler: u32 = 0,
    resources: u32 = 0,
};

fn addLayoutCounts(
    entries: []const pipeline.BindGroupLayoutEntry,
    total: *DescriptorCounts,
    vertex: *DescriptorCounts,
    fragment: *DescriptorCounts,
) void {
    for (entries) |entry| {
        switch (entry.type) {
            .uniform_buffer => {
                total.uniform += 1;
                if (entry.visibility.vertex) vertex.uniform += 1;
                if (entry.visibility.fragment) fragment.uniform += 1;
            },
            .storage_buffer => {
                total.storage += 1;
                if (entry.visibility.vertex) vertex.storage += 1;
                if (entry.visibility.fragment) fragment.storage += 1;
            },
            .sampled_texture => {
                total.image += 1;
                if (entry.visibility.vertex) vertex.image += 1;
                if (entry.visibility.fragment) fragment.image += 1;
            },
            .sampler => {
                total.sampler += 1;
                if (entry.visibility.vertex) vertex.sampler += 1;
                if (entry.visibility.fragment) fragment.sampler += 1;
            },
        }
        if (entry.visibility.vertex) vertex.resources += 1;
        if (entry.visibility.fragment) fragment.resources += 1;
    }
}

fn countsWithinLimits(
    limits: *const c.VkPhysicalDeviceLimits,
    total: DescriptorCounts,
    vertex: DescriptorCounts,
    fragment: DescriptorCounts,
) bool {
    if (total.uniform > limits.maxDescriptorSetUniformBuffers or
        total.storage > limits.maxDescriptorSetStorageBuffers or
        total.image > limits.maxDescriptorSetSampledImages or
        total.sampler > limits.maxDescriptorSetSamplers) return false;
    for ([_]DescriptorCounts{ vertex, fragment }) |stage| {
        if (stage.uniform > limits.maxPerStageDescriptorUniformBuffers or
            stage.storage > limits.maxPerStageDescriptorStorageBuffers or
            stage.image > limits.maxPerStageDescriptorSampledImages or
            stage.sampler > limits.maxPerStageDescriptorSamplers or
            stage.resources > limits.maxPerStageResources) return false;
    }
    return true;
}

fn layoutWithinLimits(limits: *const c.VkPhysicalDeviceLimits, entries: []const pipeline.BindGroupLayoutEntry) bool {
    var total: DescriptorCounts = .{};
    var vertex: DescriptorCounts = .{};
    var fragment: DescriptorCounts = .{};
    addLayoutCounts(entries, &total, &vertex, &fragment);
    return countsWithinLimits(limits, total, vertex, fragment);
}

/// Vulkan's descriptor-set limits apply to the sum of every set in a pipeline layout, not
/// merely to each set layout in isolation. Keep this refusal ahead of the validation layer.
fn pipelineLayoutWithinLimits(limits: *const c.VkPhysicalDeviceLimits, groups: []const ?*BindGroupLayoutBacking) bool {
    var total: DescriptorCounts = .{};
    var vertex: DescriptorCounts = .{};
    var fragment: DescriptorCounts = .{};
    for (groups) |group| {
        if (group) |present| addLayoutCounts(present.entries, &total, &vertex, &fragment);
    }
    return countsWithinLimits(limits, total, vertex, fragment);
}

fn findBindGroupEntry(entries: []const pipeline.BindGroupEntry, binding: u32) ?pipeline.BindGroupEntry {
    for (entries) |entry| {
        if (entry.binding == binding) return entry;
    }
    return null;
}

fn resolvedBindingSize(binding: pipeline.BufferBinding, buffer_size: u64) ?u64 {
    if (binding.offset >= buffer_size) return null;
    const remaining = buffer_size - binding.offset;
    const size = if (binding.size == 0) remaining else binding.size;
    if (size == 0 or size > remaining) return null;
    return size;
}

fn bindingRangeValid(binding: pipeline.BufferBinding, buffer_size: u64, alignment: u32, maximum: u64) bool {
    if (alignment == 0 or binding.offset % alignment != 0) return false;
    const size = resolvedBindingSize(binding, buffer_size) orelse return false;
    return size <= maximum;
}

fn pipelineDescriptorValid(limits: *const c.VkPhysicalDeviceLimits, desc: pipeline.RenderPipelineDesc) bool {
    if (desc.vertex_buffers.len > pipeline.max_vertex_buffers or
        desc.vertex_buffers.len > limits.maxVertexInputBindings or
        desc.color_targets.len > limits.maxColorAttachments) return false;
    _ = pipeline.vertexBufferMask(desc.vertex_buffers) orelse return false;

    var attribute_count: usize = 0;
    for (desc.vertex_buffers) |binding| {
        if (binding.slot >= limits.maxVertexInputBindings or
            binding.stride == 0 or binding.stride > limits.maxVertexInputBindingStride) return false;
        attribute_count += binding.attributes.len;
        for (binding.attributes, 0..) |attribute, i| {
            if (attribute.location >= limits.maxVertexInputAttributes or
                attribute.offset > limits.maxVertexInputAttributeOffset or
                attribute.offset +| attribute.format.size() > binding.stride) return false;
            for (binding.attributes[0..i]) |earlier| {
                if (earlier.location == attribute.location) return false;
            }
        }
    }
    if (attribute_count > limits.maxVertexInputAttributes) return false;
    // Locations are one namespace across all vertex buffers.
    for (desc.vertex_buffers, 0..) |binding, binding_index| {
        for (binding.attributes) |attribute| {
            for (desc.vertex_buffers[0..binding_index]) |earlier_binding| {
                for (earlier_binding.attributes) |earlier| {
                    if (earlier.location == attribute.location) return false;
                }
            }
        }
    }
    for (desc.color_targets) |target| {
        if (!target.format.isColor()) return false;
    }
    if (desc.depth_stencil) |depth| {
        if (!depth.format.isDepth()) return false;
        if (!std.math.isFinite(depth.bias.constant) or !std.math.isFinite(depth.bias.slope) or !std.math.isFinite(depth.bias.clamp)) return false;
    }
    return true;
}

fn vertexFormat(vertex_format: format.VertexFormat) c.VkFormat {
    return switch (vertex_format) {
        .float32 => c.VK_FORMAT_R32_SFLOAT,
        .float32x2 => c.VK_FORMAT_R32G32_SFLOAT,
        .float32x3 => c.VK_FORMAT_R32G32B32_SFLOAT,
        .float32x4 => c.VK_FORMAT_R32G32B32A32_SFLOAT,
        .unorm8x4 => c.VK_FORMAT_R8G8B8A8_UNORM,
        .uint8x4 => c.VK_FORMAT_R8G8B8A8_UINT,
        .uint16x2 => c.VK_FORMAT_R16G16_UINT,
        .uint32 => c.VK_FORMAT_R32_UINT,
    };
}

fn vertexStep(step: pipeline.VertexStepMode) c.VkVertexInputRate {
    return switch (step) {
        .vertex => c.VK_VERTEX_INPUT_RATE_VERTEX,
        .instance => c.VK_VERTEX_INPUT_RATE_INSTANCE,
    };
}

fn primitiveTopology(topology: pipeline.PrimitiveTopology) c.VkPrimitiveTopology {
    return switch (topology) {
        .triangle_list => c.VK_PRIMITIVE_TOPOLOGY_TRIANGLE_LIST,
        .triangle_strip => c.VK_PRIMITIVE_TOPOLOGY_TRIANGLE_STRIP,
        .line_list => c.VK_PRIMITIVE_TOPOLOGY_LINE_LIST,
        .point_list => c.VK_PRIMITIVE_TOPOLOGY_POINT_LIST,
    };
}

fn cullMode(mode: pipeline.CullMode) c.VkCullModeFlags {
    return switch (mode) {
        .none => c.VK_CULL_MODE_NONE,
        .front => c.VK_CULL_MODE_FRONT_BIT,
        .back => c.VK_CULL_MODE_BACK_BIT,
    };
}

fn frontFace(face: pipeline.FrontFace) c.VkFrontFace {
    return switch (face) {
        .counter_clockwise => c.VK_FRONT_FACE_COUNTER_CLOCKWISE,
        .clockwise => c.VK_FRONT_FACE_CLOCKWISE,
    };
}

fn compareFunction(compare: pipeline.CompareFunction) c.VkCompareOp {
    return switch (compare) {
        .never => c.VK_COMPARE_OP_NEVER,
        .less => c.VK_COMPARE_OP_LESS,
        .equal => c.VK_COMPARE_OP_EQUAL,
        .less_equal => c.VK_COMPARE_OP_LESS_OR_EQUAL,
        .greater => c.VK_COMPARE_OP_GREATER,
        .not_equal => c.VK_COMPARE_OP_NOT_EQUAL,
        .greater_equal => c.VK_COMPARE_OP_GREATER_OR_EQUAL,
        .always => c.VK_COMPARE_OP_ALWAYS,
    };
}

fn blendFactor(factor: pipeline.BlendFactor) c.VkBlendFactor {
    return switch (factor) {
        .zero => c.VK_BLEND_FACTOR_ZERO,
        .one => c.VK_BLEND_FACTOR_ONE,
        .src_alpha => c.VK_BLEND_FACTOR_SRC_ALPHA,
        .one_minus_src_alpha => c.VK_BLEND_FACTOR_ONE_MINUS_SRC_ALPHA,
        .dst_alpha => c.VK_BLEND_FACTOR_DST_ALPHA,
        .one_minus_dst_alpha => c.VK_BLEND_FACTOR_ONE_MINUS_DST_ALPHA,
        .src_color => c.VK_BLEND_FACTOR_SRC_COLOR,
        .one_minus_src_color => c.VK_BLEND_FACTOR_ONE_MINUS_SRC_COLOR,
    };
}

fn blendOp(op: pipeline.BlendOp) c.VkBlendOp {
    return switch (op) {
        .add => c.VK_BLEND_OP_ADD,
        .subtract => c.VK_BLEND_OP_SUBTRACT,
        .reverse_subtract => c.VK_BLEND_OP_REVERSE_SUBTRACT,
        .min => c.VK_BLEND_OP_MIN,
        .max => c.VK_BLEND_OP_MAX,
    };
}

fn colorWriteMask(mask: pipeline.ColorWriteMask) c.VkColorComponentFlags {
    var flags: u32 = 0;
    if (mask.r) flags |= @as(u32, c.VK_COLOR_COMPONENT_R_BIT);
    if (mask.g) flags |= @as(u32, c.VK_COLOR_COMPONENT_G_BIT);
    if (mask.b) flags |= @as(u32, c.VK_COLOR_COMPONENT_B_BIT);
    if (mask.a) flags |= @as(u32, c.VK_COLOR_COMPONENT_A_BIT);
    return flags;
}

/// The most mip levels an extent can have: down to 1x1, and never more.
fn maxMipLevels(size: resource.Extent2D) u32 {
    return std.math.log2_int(u32, @max(size.width, size.height)) + 1;
}

fn imageBarrier(state: *const TextureState, from: resource.ResourceState, to: resource.ResourceState) c.VkImageMemoryBarrier2 {
    const src = stateFor(state, from);
    const dst = stateFor(state, to);
    return .{
        .sType = c.VK_STRUCTURE_TYPE_IMAGE_MEMORY_BARRIER_2,
        .srcStageMask = src.stages,
        .srcAccessMask = src.access,
        .dstStageMask = dst.stages,
        .dstAccessMask = dst.access,
        .oldLayout = src.layout,
        .newLayout = dst.layout,
        .srcQueueFamilyIndex = c.VK_QUEUE_FAMILY_IGNORED,
        .dstQueueFamilyIndex = c.VK_QUEUE_FAMILY_IGNORED,
        .image = state.image,
        .subresourceRange = .{
            .aspectMask = aspectMask(state.desc.format),
            .levelCount = @max(state.desc.mip_levels, 1),
            .layerCount = state.desc.layers,
        },
    };
}

fn viewType(kind: resource.TextureKind) c.VkImageViewType {
    return switch (kind) {
        .d2 => c.VK_IMAGE_VIEW_TYPE_2D,
        .d2_array => c.VK_IMAGE_VIEW_TYPE_2D_ARRAY,
        .cube => c.VK_IMAGE_VIEW_TYPE_CUBE,
    };
}

/// The view a pass draws into: a layered texture's view of that layer (ADR-0084), or the whole.
fn attachmentView(state: *const TextureState, layer: u32) c.VkImageView {
    if (state.layer_views.len == 0) return state.view;
    return state.layer_views[@min(layer, state.layer_views.len - 1)];
}

fn vkFormat(f: format.TextureFormat) c.VkFormat {
    return switch (f) {
        .r8_unorm => c.VK_FORMAT_R8_UNORM,
        .rg8_unorm => c.VK_FORMAT_R8G8_UNORM,
        .rgba8_unorm => c.VK_FORMAT_R8G8B8A8_UNORM,
        .rgba8_unorm_srgb => c.VK_FORMAT_R8G8B8A8_SRGB,
        .bgra8_unorm => c.VK_FORMAT_B8G8R8A8_UNORM,
        .bgra8_unorm_srgb => c.VK_FORMAT_B8G8R8A8_SRGB,
        .r16_float => c.VK_FORMAT_R16_SFLOAT,
        .rgba16_float => c.VK_FORMAT_R16G16B16A16_SFLOAT,
        .r32_float => c.VK_FORMAT_R32_SFLOAT,
        .rgba32_float => c.VK_FORMAT_R32G32B32A32_SFLOAT,
        .depth32_float => c.VK_FORMAT_D32_SFLOAT,
        .depth32_float_stencil8 => c.VK_FORMAT_D32_SFLOAT_S8_UINT,
    };
}

/// Usage maps exactly (§5.2): one Vulkan bit per declared RHI flag, and nothing inferred.
fn bufferUsage(u: resource.BufferUsage) u32 {
    var bits: u32 = 0;
    if (u.vertex) bits |= @as(u32, c.VK_BUFFER_USAGE_VERTEX_BUFFER_BIT);
    if (u.index) bits |= @as(u32, c.VK_BUFFER_USAGE_INDEX_BUFFER_BIT);
    if (u.uniform) bits |= @as(u32, c.VK_BUFFER_USAGE_UNIFORM_BUFFER_BIT);
    if (u.storage) bits |= @as(u32, c.VK_BUFFER_USAGE_STORAGE_BUFFER_BIT);
    if (u.copy_src) bits |= @as(u32, c.VK_BUFFER_USAGE_TRANSFER_SRC_BIT);
    if (u.copy_dst) bits |= @as(u32, c.VK_BUFFER_USAGE_TRANSFER_DST_BIT);
    return bits;
}

fn imageUsage(u: resource.TextureUsage) u32 {
    var bits: u32 = 0;
    if (u.sampled) bits |= @as(u32, c.VK_IMAGE_USAGE_SAMPLED_BIT);
    if (u.render_target) bits |= @as(u32, c.VK_IMAGE_USAGE_COLOR_ATTACHMENT_BIT);
    if (u.depth_stencil) bits |= @as(u32, c.VK_IMAGE_USAGE_DEPTH_STENCIL_ATTACHMENT_BIT);
    if (u.copy_src) bits |= @as(u32, c.VK_IMAGE_USAGE_TRANSFER_SRC_BIT);
    if (u.copy_dst) bits |= @as(u32, c.VK_IMAGE_USAGE_TRANSFER_DST_BIT);
    return bits;
}

/// The format features a texture's declared usage needs, checked against the device (§5.2).
fn formatFeatures(u: resource.TextureUsage) u32 {
    var bits: u32 = 0;
    if (u.sampled) bits |= @as(u32, c.VK_FORMAT_FEATURE_SAMPLED_IMAGE_BIT);
    if (u.render_target) bits |= @as(u32, c.VK_FORMAT_FEATURE_COLOR_ATTACHMENT_BIT);
    if (u.depth_stencil) bits |= @as(u32, c.VK_FORMAT_FEATURE_DEPTH_STENCIL_ATTACHMENT_BIT);
    if (u.copy_src) bits |= @as(u32, c.VK_FORMAT_FEATURE_TRANSFER_SRC_BIT);
    if (u.copy_dst) bits |= @as(u32, c.VK_FORMAT_FEATURE_TRANSFER_DST_BIT);
    return bits;
}

fn aspectMask(f: format.TextureFormat) u32 {
    if (f.hasStencil()) return @as(u32, c.VK_IMAGE_ASPECT_DEPTH_BIT) | @as(u32, c.VK_IMAGE_ASPECT_STENCIL_BIT);
    if (f.isDepth()) return @as(u32, c.VK_IMAGE_ASPECT_DEPTH_BIT);
    return @as(u32, c.VK_IMAGE_ASPECT_COLOR_BIT);
}

fn samplerFilter(f: resource.FilterMode) c.VkFilter {
    return switch (f) {
        .nearest => c.VK_FILTER_NEAREST,
        .linear => c.VK_FILTER_LINEAR,
    };
}

fn samplerMipmap(f: resource.FilterMode) c.VkSamplerMipmapMode {
    return switch (f) {
        .nearest => c.VK_SAMPLER_MIPMAP_MODE_NEAREST,
        .linear => c.VK_SAMPLER_MIPMAP_MODE_LINEAR,
    };
}

fn samplerAddress(m: resource.AddressMode) c.VkSamplerAddressMode {
    return switch (m) {
        .clamp_to_edge => c.VK_SAMPLER_ADDRESS_MODE_CLAMP_TO_EDGE,
        .repeat => c.VK_SAMPLER_ADDRESS_MODE_REPEAT,
        .mirror_repeat => c.VK_SAMPLER_ADDRESS_MODE_MIRRORED_REPEAT,
    };
}

/// §7's table: the layout, access and pipeline stages a declared texture state means.
const StateAccess = struct { layout: c.VkImageLayout, access: u64, stages: u64 };

/// A declared state for this texture. `present` belongs to swapchain images: a device without
/// presentation has no present layout, so its offscreen surface rests in the transfer-source layout
/// there instead, where it can still be read.
fn stateFor(state: *const TextureState, declared: resource.ResourceState) StateAccess {
    if (declared == .shader_read and state.desc.format.isDepth()) {
        return .{
            .layout = c.VK_IMAGE_LAYOUT_DEPTH_STENCIL_READ_ONLY_OPTIMAL,
            .access = c.VK_ACCESS_2_SHADER_SAMPLED_READ_BIT,
            .stages = c.VK_PIPELINE_STAGE_2_VERTEX_SHADER_BIT | c.VK_PIPELINE_STAGE_2_FRAGMENT_SHADER_BIT,
        };
    }
    return textureState(if (declared == .present and !state.swapchain) .copy_src else declared);
}

fn textureState(state: resource.ResourceState) StateAccess {
    return switch (state) {
        // No preserved content and no access: the source of a transition that discards.
        .undefined => .{ .layout = c.VK_IMAGE_LAYOUT_UNDEFINED, .access = 0, .stages = 0 },
        .render_target => .{
            .layout = c.VK_IMAGE_LAYOUT_COLOR_ATTACHMENT_OPTIMAL,
            .access = c.VK_ACCESS_2_COLOR_ATTACHMENT_READ_BIT | c.VK_ACCESS_2_COLOR_ATTACHMENT_WRITE_BIT,
            .stages = c.VK_PIPELINE_STAGE_2_COLOR_ATTACHMENT_OUTPUT_BIT,
        },
        .depth_stencil => .{
            .layout = c.VK_IMAGE_LAYOUT_DEPTH_STENCIL_ATTACHMENT_OPTIMAL,
            .access = c.VK_ACCESS_2_DEPTH_STENCIL_ATTACHMENT_READ_BIT | c.VK_ACCESS_2_DEPTH_STENCIL_ATTACHMENT_WRITE_BIT,
            .stages = c.VK_PIPELINE_STAGE_2_EARLY_FRAGMENT_TESTS_BIT | c.VK_PIPELINE_STAGE_2_LATE_FRAGMENT_TESTS_BIT,
        },
        // Either graphics stage may sample, since a binding's visibility is not known here.
        .shader_read => .{
            .layout = c.VK_IMAGE_LAYOUT_SHADER_READ_ONLY_OPTIMAL,
            .access = c.VK_ACCESS_2_SHADER_SAMPLED_READ_BIT,
            .stages = c.VK_PIPELINE_STAGE_2_VERTEX_SHADER_BIT | c.VK_PIPELINE_STAGE_2_FRAGMENT_SHADER_BIT,
        },
        .copy_src => .{
            .layout = c.VK_IMAGE_LAYOUT_TRANSFER_SRC_OPTIMAL,
            .access = c.VK_ACCESS_2_TRANSFER_READ_BIT,
            .stages = c.VK_PIPELINE_STAGE_2_TRANSFER_BIT,
        },
        .copy_dst => .{
            .layout = c.VK_IMAGE_LAYOUT_TRANSFER_DST_OPTIMAL,
            .access = c.VK_ACCESS_2_TRANSFER_WRITE_BIT,
            .stages = c.VK_PIPELINE_STAGE_2_TRANSFER_BIT,
        },
        // A WSI semaphore dependency, not a shader access (§8).
        .present => .{ .layout = c.VK_IMAGE_LAYOUT_PRESENT_SRC_KHR, .access = 0, .stages = 0 },
    };
}

/// A buffer state has no layout, but still determines the access and pipeline stages on either
/// side of a memory dependency. Rule 11 has already rejected a state its usage cannot support.
fn bufferState(state: resource.ResourceState, usage: resource.BufferUsage) StateAccess {
    return switch (state) {
        .undefined => .{ .layout = c.VK_IMAGE_LAYOUT_UNDEFINED, .access = 0, .stages = 0 },
        .copy_src => .{
            .layout = c.VK_IMAGE_LAYOUT_UNDEFINED,
            .access = c.VK_ACCESS_2_TRANSFER_READ_BIT,
            .stages = c.VK_PIPELINE_STAGE_2_TRANSFER_BIT,
        },
        .copy_dst => .{
            .layout = c.VK_IMAGE_LAYOUT_UNDEFINED,
            .access = c.VK_ACCESS_2_TRANSFER_WRITE_BIT,
            .stages = c.VK_PIPELINE_STAGE_2_TRANSFER_BIT,
        },
        .shader_read => blk: {
            var access: u64 = 0;
            var stages: u64 = 0;
            if (usage.vertex) {
                access |= c.VK_ACCESS_2_VERTEX_ATTRIBUTE_READ_BIT;
                stages |= c.VK_PIPELINE_STAGE_2_VERTEX_ATTRIBUTE_INPUT_BIT;
            }
            if (usage.index) {
                access |= c.VK_ACCESS_2_INDEX_READ_BIT;
                stages |= c.VK_PIPELINE_STAGE_2_INDEX_INPUT_BIT;
            }
            if (usage.uniform) {
                access |= c.VK_ACCESS_2_UNIFORM_READ_BIT;
                stages |= c.VK_PIPELINE_STAGE_2_VERTEX_SHADER_BIT | c.VK_PIPELINE_STAGE_2_FRAGMENT_SHADER_BIT;
            }
            if (usage.storage) {
                access |= c.VK_ACCESS_2_SHADER_STORAGE_READ_BIT;
                stages |= c.VK_PIPELINE_STAGE_2_VERTEX_SHADER_BIT | c.VK_PIPELINE_STAGE_2_FRAGMENT_SHADER_BIT;
            }
            break :blk .{ .layout = c.VK_IMAGE_LAYOUT_UNDEFINED, .access = access, .stages = stages };
        },
        // The validation backend refuses these for buffers. Stay conservative if invalid input
        // nevertheless reaches a release Vulkan build; do not assert on a caller-controlled enum.
        .render_target, .depth_stencil, .present => .{
            .layout = c.VK_IMAGE_LAYOUT_UNDEFINED,
            .access = c.VK_ACCESS_2_MEMORY_READ_BIT | c.VK_ACCESS_2_MEMORY_WRITE_BIT,
            .stages = c.VK_PIPELINE_STAGE_2_ALL_COMMANDS_BIT,
        },
    };
}

/// Stores an opaque OS handle in a field the C headers type as a pointer to a struct.
fn handleInto(field: anytype, handle: *anyopaque) void {
    const bits: *usize = @ptrCast(field);
    bits.* = @intFromPtr(handle);
}

fn deviceType(device_type: c.VkPhysicalDeviceType) selection.DeviceType {
    return switch (device_type) {
        c.VK_PHYSICAL_DEVICE_TYPE_DISCRETE_GPU => .discrete,
        c.VK_PHYSICAL_DEVICE_TYPE_INTEGRATED_GPU => .integrated,
        c.VK_PHYSICAL_DEVICE_TYPE_VIRTUAL_GPU => .virtual,
        c.VK_PHYSICAL_DEVICE_TYPE_CPU => .cpu,
        else => .other,
    };
}

/// Validation's voice. Copies nothing it is given past the call: the message is formatted into
/// the log line before this returns (§10).
fn onMessage(
    severity: c.VkDebugUtilsMessageSeverityFlagBitsEXT,
    types: c.VkDebugUtilsMessageTypeFlagsEXT,
    data: [*c]const c.VkDebugUtilsMessengerCallbackDataEXT,
    user: ?*anyopaque,
) callconv(.c) c.VkBool32 {
    _ = types;
    const messages: *Messages = @ptrCast(@alignCast(user orelse return c.VK_FALSE));
    const text: []const u8 = if (data != null and data.*.pMessage != null)
        std.mem.span(@as([*:0]const u8, @ptrCast(data.*.pMessage)))
    else
        "(no message)";

    const bits: u32 = @bitCast(severity);
    if ((bits & @as(u32, c.VK_DEBUG_UTILS_MESSAGE_SEVERITY_ERROR_BIT_EXT)) != 0) {
        _ = messages.errors.fetchAdd(1, .monotonic);
        log.err("vulkan validation: {s}", .{text});
    } else if ((bits & @as(u32, c.VK_DEBUG_UTILS_MESSAGE_SEVERITY_WARNING_BIT_EXT)) != 0) {
        _ = messages.warnings.fetchAdd(1, .monotonic);
        log.warn("vulkan validation: {s}", .{text});
    } else {
        // Counted, not printed: the loader describes every layer and driver it considers.
        _ = messages.infos.fetchAdd(1, .monotonic);
    }
    // Never abort the call that was reported; the report is the point.
    return c.VK_FALSE;
}

// -- tests ---------------------------------------------------------------------------
//
// Against this machine's real driver, with validation required: a test that provokes a
// validation error fails through Zig's test runner, and one on a machine without the layer
// fails rather than skipping (`vulkan.md` §10).

const testing = std.testing;

fn validated(desc: interface.DeviceDesc) !*Device {
    return Device.initWith(testing.allocator, desc, .{ .validation = .required });
}

/// No error so far, and the messenger was live: a quiet run that heard nothing proves nothing.
/// Errors raised during teardown are still caught, by the test runner, through `log.err`.
fn expectValidationHeard(dev: *Device) !void {
    try testing.expectEqual(@as(u32, 0), dev.messages.errors.load(.monotonic));
    try testing.expect(dev.messages.infos.load(.monotonic) + dev.messages.warnings.load(.monotonic) > 0);
}

test "an offscreen device comes up under required validation, names its adapter, and tears down clean" {
    const dev = try validated(.{});
    defer dev.deinit();

    try testing.expect(dev.adapter.name().len > 0);
    try testing.expect(selection.meetsFloor(dev.adapter.api_version));
    try testing.expect(dev.surface == null);
    try testing.expect(dev.queue != null);
    try testing.expect(dev.timeline_semaphore != null);
    try testing.expect(dev.command_pool != null);
    try expectValidationHeard(dev);
}

test "empty work is submitted, waited for, and its command buffer begun again" {
    const dev = try validated(.{});
    defer dev.deinit();

    const cb = try dev.beginCommandBuffer();
    const recording = cb.recording;
    try cb.submit();
    try testing.expectEqual(@as(u64, 1), dev.timeline.submitted);

    dev.waitIdle();
    try testing.expectEqual(@as(u64, 1), dev.timeline.completed);
    try testing.expectEqual(recording, dev.timeline.resolvedThrough());

    const again = try dev.beginCommandBuffer();
    try testing.expectEqual(@as(usize, 1), dev.native_count);
    try again.submit();
    dev.waitIdle();
    try testing.expectEqual(@as(u64, 2), dev.timeline.completed);
    try expectValidationHeard(dev);
}

test "recordings finish in the order they began, whatever order they reach the queue" {
    const dev = try validated(.{});
    defer dev.deinit();

    const first = try dev.beginCommandBuffer();
    const second = try dev.beginCommandBuffer();
    const second_recording = second.recording;
    try second.submit();
    dev.waitIdle();
    // The second has finished, but the first is still open and may use anything destroyed
    // since it began.
    try testing.expectEqual(@as(u64, 1), dev.timeline.completed);
    try testing.expectEqual(@as(u64, 0), dev.timeline.resolvedThrough());

    try first.submit();
    dev.waitIdle();
    try testing.expectEqual(second_recording, dev.timeline.resolvedThrough());
    try testing.expectEqual(@as(usize, 2), dev.native_count);
    try expectValidationHeard(dev);
}

test "finished work is reclaimed by the next recording without a wait of its own" {
    const dev = try validated(.{});
    defer dev.deinit();

    const cb = try dev.beginCommandBuffer();
    try cb.submit();
    // Wait on the semaphore directly, as time passing would, without telling the timeline.
    const serial: u64 = 1;
    const info: c.VkSemaphoreWaitInfo = .{
        .sType = c.VK_STRUCTURE_TYPE_SEMAPHORE_WAIT_INFO,
        .semaphoreCount = 1,
        .pSemaphores = &dev.timeline_semaphore,
        .pValues = &serial,
    };
    try testing.expectEqual(c.VK_SUCCESS, dev.device_fns.vkWaitSemaphores(dev.device, &info, std.math.maxInt(u64)));
    try testing.expectEqual(@as(u64, 0), dev.timeline.completed);

    const next = try dev.beginCommandBuffer();
    try testing.expectEqual(@as(u64, 1), dev.timeline.completed);
    try testing.expectEqual(@as(usize, 1), dev.native_count);
    next.discard();
    try expectValidationHeard(dev);
}

test "a discarded recording holds nothing back, and its command buffer begins again at once" {
    const dev = try validated(.{});
    defer dev.deinit();

    const cb = try dev.beginCommandBuffer();
    const recording = cb.recording;
    cb.discard();
    try testing.expectEqual(recording, dev.timeline.resolvedThrough());
    try testing.expectEqual(@as(u64, 0), dev.timeline.submitted);

    const again = try dev.beginCommandBuffer();
    try testing.expectEqual(@as(usize, 1), dev.native_count);
    try again.submit();
    dev.waitIdle();
    try testing.expectEqual(@as(u64, 1), dev.timeline.completed);
    try expectValidationHeard(dev);
}

test "a recording still open at teardown is discarded, not waited for" {
    const dev = try validated(.{});
    defer dev.deinit();
    _ = try dev.beginCommandBuffer();
    try expectValidationHeard(dev);
}

test "a submission the queue refuses is consumed and holds nothing back" {
    const dev = try validated(.{});
    defer dev.deinit();

    const cb = try dev.beginCommandBuffer();
    const recording = cb.recording;
    dev.faults.submit = c.VK_ERROR_OUT_OF_DEVICE_MEMORY;
    try testing.expectError(error.OutOfMemory, cb.submit());
    try testing.expectEqual(@as(u64, 0), dev.timeline.submitted);
    try testing.expectEqual(recording, dev.timeline.resolvedThrough());
    try testing.expect(!dev.lost);

    // The device still works, and the refused command buffer is the one that begins next.
    const next = try dev.beginCommandBuffer();
    try testing.expectEqual(@as(usize, 1), dev.native_count);
    try next.submit();
    dev.waitIdle();
    try testing.expectEqual(@as(u64, 1), dev.timeline.completed);
    try expectValidationHeard(dev);
}

test "a lost device is sticky: nothing more begins, and nothing is waited for" {
    const dev = try validated(.{});
    defer dev.deinit();

    const finished = try dev.beginCommandBuffer();
    try finished.submit();
    // Real work completes first, so tearing down without waiting is still valid on this healthy
    // driver.
    dev.waitIdle();

    const cb = try dev.beginCommandBuffer();
    dev.faults.submit = c.VK_ERROR_DEVICE_LOST;
    try testing.expectError(error.DeviceLost, cb.submit());
    try testing.expect(dev.lost);
    try testing.expectError(error.DeviceLost, dev.beginCommandBuffer());
    dev.waitIdle();
    try expectValidationHeard(dev);
}

test "initialization that fails at any stage unwinds everything before it" {
    inline for (@typeInfo(Stage).@"enum".fields) |field| {
        const stage = @field(Stage, field.name);
        const result = Device.initWith(testing.allocator, .{}, .{ .validation = .required, .fail_at = stage });
        if (stage == .create_surface or stage == .create_swapchain) {
            // Offscreen, there is no surface or swapchain stage to fail; the window test covers them.
            (try result).deinit();
        } else {
            try testing.expectError(error.DeviceCreationFailed, result);
        }
    }
    // A driver out of host memory is reported as exactly that.
    try testing.expectError(error.OutOfMemory, Device.initWith(testing.allocator, .{}, .{
        .validation = .required,
        .fail_at = .create_device,
        .fail_with = c.VK_ERROR_OUT_OF_HOST_MEMORY,
    }));
}

test "validation that was required and is not installed is refused, not skipped" {
    try testing.expectError(error.DeviceCreationFailed, Device.initWith(testing.allocator, .{}, .{
        .validation = .required,
        .validation_layer = "VK_LAYER_FOUNDRY_not_installed",
    }));
}

test "every host allocation initialization makes can fail without leaking" {
    var fail_index: usize = 0;
    while (true) : (fail_index += 1) {
        var failing = std.testing.FailingAllocator.init(testing.allocator, .{ .fail_index = fail_index });
        if (Device.initWith(failing.allocator(), .{}, .{ .validation = .required })) |dev| {
            dev.deinit();
            try testing.expect(fail_index > 0);
            break;
        } else |err| {
            try testing.expectEqual(error.OutOfMemory, err);
        }
    }
}

test "a recording that cannot begin for want of memory leaves nothing open" {
    var failing = std.testing.FailingAllocator.init(testing.allocator, .{});
    const dev = try Device.initWith(failing.allocator(), .{}, .{ .validation = .required });
    defer dev.deinit();

    var extra: usize = 0;
    while (true) : (extra += 1) {
        failing.fail_index = failing.alloc_index + extra;
        const cb = dev.beginCommandBuffer() catch |err| {
            try testing.expectEqual(error.OutOfMemory, err);
            try testing.expectEqual(@as(usize, 0), dev.timeline.open.items.len);
            continue;
        };
        failing.fail_index = std.math.maxInt(usize);
        try cb.submit();
        dev.waitIdle();
        break;
    }
    try testing.expectEqual(@as(u64, 1), dev.timeline.completed);
}

test "a surface this backend cannot use is refused before anything is loaded" {
    var not_a_window: u8 = 0;
    const foreign: platform.SurfaceKind = if (builtin.os.tag == .windows) .xlib_window else .win32_hwnd;
    for ([_]platform.SurfaceKind{ .metal_layer, .native_window, foreign }) |kind| {
        try testing.expectError(error.SurfaceUnsupported, Device.init(testing.allocator, .{
            .surface = .{ .kind = kind, .ptr = &not_a_window },
        }));
    }
}

test "a device for a real window takes a queue that presents to it" {
    const p = try platform.Platform.init(testing.allocator, .{});
    defer p.deinit();
    const window = try p.openWindow(.{
        .title = "Foundry Vulkan device test",
        .logical_width = 320,
        .logical_height = 240,
        .surface = .native_window,
    });
    defer p.closeWindow(window);
    const surface = p.nativeSurface(window) orelse return error.TestUnexpectedResult;

    {
        const dev = try validated(.{ .surface = surface, .surface_size = .{ .width = 320, .height = 240 } });
        defer dev.deinit();

        try testing.expect(dev.surface != null);
        var presents: c.VkBool32 = c.VK_FALSE;
        try testing.expectEqual(c.VK_SUCCESS, dev.surface_fns.vkGetPhysicalDeviceSurfaceSupportKHR(
            dev.physical,
            dev.queue_family,
            dev.surface,
            &presents,
        ));
        try testing.expect(presents != 0);

        const cb = try dev.beginCommandBuffer();
        try cb.submit();
        dev.waitIdle();
        try expectValidationHeard(dev);
    }

    // Failing at the surface, and after it, unwinds the surface too.
    for ([_]Stage{ .create_surface, .select_device, .create_command_pool, .create_swapchain }) |stage| {
        try testing.expectError(error.DeviceCreationFailed, Device.initWith(testing.allocator, .{ .surface = surface }, .{
            .validation = .required,
            .fail_at = stage,
        }));
    }
}

// -- resources, copies and retirement (Step 4) ----------------------------------------

fn finish(dev: *Device, cb: *CommandBuffer) !void {
    try cb.submit();
    dev.waitIdle();
}

fn fill(dev: *Device, buffer: resource.BufferHandle, bytes: []const u8) !void {
    const mapped = try dev.mapBuffer(buffer);
    @memcpy(mapped[0..bytes.len], bytes);
    dev.unmapBuffer(buffer);
}

/// One level of `texture`, read back through a copy no RHI operation offers; §10 allows a private
/// helper for exactly this. Expects the texture in `copy_dst`, and leaves it there. The caller frees.
fn readTexels(dev: *Device, texture: resource.TextureHandle, level: u32) ![]u8 {
    const desc = dev.textures.getConst(texture).?.desc;
    const extent = desc.size.mipLevel(level);
    const size = @as(u64, extent.width) * extent.height * desc.format.bytesPerTexel();
    const readback = try dev.createBuffer(.{ .label = "texel readback", .size = size, .usage = .{ .copy_dst = true }, .memory = .readback });
    defer dev.destroyBuffer(readback);

    const cb = try dev.beginCommandBuffer();
    try cb.textureBarrier(&.{.{ .texture = texture, .from = .copy_dst, .to = .copy_src }});
    const region = [_]c.VkBufferImageCopy{.{
        .imageSubresource = .{ .aspectMask = aspectMask(desc.format), .mipLevel = level, .layerCount = 1 },
        .imageExtent = .{ .width = extent.width, .height = extent.height, .depth = 1 },
    }};
    dev.device_fns.vkCmdCopyImageToBuffer(
        cb.native,
        dev.textures.getConst(texture).?.image,
        c.VK_IMAGE_LAYOUT_TRANSFER_SRC_OPTIMAL,
        dev.buffers.getConst(readback).?.native,
        region.len,
        &region,
    );
    try cb.textureBarrier(&.{.{ .texture = texture, .from = .copy_src, .to = .copy_dst }});
    try finish(dev, cb);
    return testing.allocator.dupe(u8, try dev.mapBuffer(readback));
}

test "bytes written to an upload buffer reach a readback buffer through device-local memory" {
    const dev = try validated(.{});
    defer dev.deinit();

    var pattern: [256]u8 = undefined;
    for (&pattern, 0..) |*b, i| b.* = @truncate(i *% 37 +% 11);

    const upload = try dev.createBuffer(.{ .label = "upload", .size = 256, .usage = .{ .copy_src = true }, .memory = .upload });
    const device_local = try dev.createBuffer(.{ .label = "device", .size = 300, .usage = .{ .copy_src = true, .copy_dst = true } });
    const readback = try dev.createBuffer(.{ .label = "readback", .size = 256, .usage = .{ .copy_dst = true }, .memory = .readback });
    try testing.expectError(error.NotMappable, dev.mapBuffer(device_local));
    try fill(dev, upload, &pattern);

    // Two independent uploads outside a frame: the second submission's opening dependency makes
    // the first one's transfer writes visible even though no host wait separates them.
    const upload_cb = try dev.beginCommandBuffer();
    try upload_cb.copyBufferToBuffer(.{ .src = upload, .dst = device_local, .dst_offset = 17, .size = 256 });
    try upload_cb.submit();
    const readback_cb = try dev.beginCommandBuffer();
    try readback_cb.copyBufferToBuffer(.{ .src = device_local, .src_offset = 20, .dst = readback, .dst_offset = 3, .size = 253 });
    // Nothing, recorded as nothing.
    try readback_cb.copyBufferToBuffer(.{ .src = upload, .dst = readback, .size = 0 });
    try finish(dev, readback_cb);

    try testing.expectEqualSlices(u8, pattern[3..], (try dev.mapBuffer(readback))[3..256]);
    try expectValidationHeard(dev);
}

test "flushing an upload and invalidating a readback are valid wherever memory needs them" {
    const dev = try validated(.{});
    defer dev.deinit();

    const pattern = "memory that is not host-coherent is flushed and invalidated";
    const upload = try dev.createBuffer(.{ .size = pattern.len, .usage = .{ .copy_src = true }, .memory = .upload });
    const readback = try dev.createBuffer(.{ .size = pattern.len, .usage = .{ .copy_dst = true }, .memory = .readback });
    // Forced: this machine's host-visible memory may well be coherent, and the path must still run.
    dev.buffers.get(upload).?.explicit_sync = true;
    dev.buffers.get(readback).?.explicit_sync = true;
    try fill(dev, upload, pattern);

    const cb = try dev.beginCommandBuffer();
    try cb.copyBufferToBuffer(.{ .src = upload, .dst = readback, .size = pattern.len });
    try finish(dev, cb);
    try testing.expectEqualStrings(pattern, try dev.mapBuffer(readback));
    try expectValidationHeard(dev);
}

test "a texture receives exactly the texels a copy names, however its source rows are laid out" {
    const dev = try validated(.{});
    defer dev.deinit();

    // Created in `copy_dst`, so its initial transition runs too.
    const texture = try dev.createTexture(.{
        .label = "target",
        .size = .{ .width = 5, .height = 3 },
        .format = .rgba8_unorm,
        .usage = .{ .copy_src = true, .copy_dst = true },
        .mip_levels = 2,
        .initial_state = .copy_dst,
    });

    // Level 0 whole, tightly packed: read where it is.
    var tight: [5 * 3 * 4]u8 = undefined;
    for (&tight, 0..) |*b, i| b.* = @truncate(i + 1);
    // 4x2 at (1, 1), three bytes in and rows 22 bytes apart: two bytes of padding a row, repacked.
    var padded: [3 + 22 + 16]u8 = @splat(0xee);
    for (0..2) |row| {
        for (0..16) |k| padded[3 + row * 22 + k] = @truncate(200 + row * 16 + k);
    }
    // Level 1, 2x1, rows a whole texel apart: read where it is.
    var level_one: [12 + 8]u8 = @splat(0xdd);
    for (0..8) |k| level_one[k] = @truncate(100 + k);

    var expected = tight;
    for (0..2) |row| {
        for (0..4) |col| {
            for (0..4) |k| expected[((1 + row) * 5 + 1 + col) * 4 + k] = padded[3 + row * 22 + col * 4 + k];
        }
    }

    const sources = [_][]const u8{ &tight, &padded, &level_one };
    var buffers: [3]resource.BufferHandle = undefined;
    for (sources, &buffers) |bytes, *buffer| {
        buffer.* = try dev.createBuffer(.{ .size = bytes.len, .usage = .{ .copy_src = true }, .memory = .upload });
        try fill(dev, buffer.*, bytes);
    }

    const cb = try dev.beginCommandBuffer();
    try cb.copyBufferToTexture(.{ .src = buffers[0], .dst = texture, .size = .{ .width = 5, .height = 3 } });
    try cb.copyBufferToTexture(.{
        .src = buffers[1],
        .src_offset = 3,
        .src_bytes_per_row = 22,
        .dst = texture,
        .dst_origin = .{ .x = 1, .y = 1 },
        .size = .{ .width = 4, .height = 2 },
    });
    try cb.copyBufferToTexture(.{
        .src = buffers[2],
        .src_bytes_per_row = 12,
        .dst = texture,
        .dst_mip_level = 1,
        .size = .{ .width = 2, .height = 1 },
    });
    try testing.expectEqual(@as(usize, 1), dev.retiredCount());
    try finish(dev, cb);
    try testing.expectEqual(@as(usize, 0), dev.retiredCount());

    const level0 = try readTexels(dev, texture, 0);
    defer testing.allocator.free(level0);
    try testing.expectEqualSlices(u8, &expected, level0);
    const level1 = try readTexels(dev, texture, 1);
    defer testing.allocator.free(level1);
    try testing.expectEqualSlices(u8, level_one[0..8], level1);
    try expectValidationHeard(dev);
}

test "a resource destroyed while a recording uses it waits for that recording, submitted or discarded" {
    const dev = try validated(.{});
    defer dev.deinit();

    for ([_]bool{ true, false }) |submitted| {
        const src = try dev.createBuffer(.{ .size = 64, .usage = .{ .copy_src = true }, .memory = .upload });
        const dst = try dev.createBuffer(.{ .size = 64, .usage = .{ .copy_dst = true } });
        const texture = try dev.createTexture(.{
            .size = .{ .width = 4, .height = 4 },
            .format = .rgba8_unorm,
            .usage = .{ .copy_dst = true },
            .initial_state = .copy_dst,
        });
        const sampler = try dev.createSampler(.{});
        dev.waitIdle();

        const cb = try dev.beginCommandBuffer();
        try cb.copyBufferToBuffer(.{ .src = src, .dst = dst, .size = 64 });
        try cb.copyBufferToTexture(.{ .src = src, .dst = texture, .size = .{ .width = 4, .height = 4 } });
        dev.destroyBuffer(src);
        dev.destroyBuffer(dst);
        dev.destroyTexture(texture);
        dev.destroySampler(sampler);
        try testing.expectEqual(@as(usize, 4), dev.retiredCount());

        if (submitted) try cb.submit() else cb.discard();
        // Queued or abandoned, nothing has looked since: everything still waits.
        try testing.expectEqual(@as(usize, 4), dev.retiredCount());
        dev.waitIdle();
        try testing.expectEqual(@as(usize, 0), dev.retiredCount());
    }
    try testing.expectEqual(@as(usize, 0), dev.liveCount());
    try expectValidationHeard(dev);
}

test "a resource whose creation fails at any Vulkan call leaves nothing behind" {
    const dev = try validated(.{});
    defer dev.deinit();
    const baseline = dev.allocations;

    for ([_]struct { result: c.VkResult, err: interface.ResourceError }{
        .{ .result = c.VK_ERROR_OUT_OF_DEVICE_MEMORY, .err = error.OutOfDeviceMemory },
        .{ .result = c.VK_ERROR_OUT_OF_HOST_MEMORY, .err = error.OutOfMemory },
    }) |injected| {
        for ([_]ResourceStage{ .create_buffer, .allocate_memory, .bind_memory, .map_memory }) |stage| {
            dev.faults.resource = .{ .stage = stage, .result = injected.result };
            try testing.expectError(injected.err, dev.createBuffer(.{ .size = 64, .usage = .{ .copy_src = true }, .memory = .upload }));
            try testing.expect(dev.faults.resource == null);
        }
        for ([_]ResourceStage{ .create_image, .allocate_memory, .bind_memory, .create_view, .initial_transition }) |stage| {
            dev.faults.resource = .{ .stage = stage, .result = injected.result };
            try testing.expectError(injected.err, dev.createTexture(.{
                .size = .{ .width = 8, .height = 8 },
                .format = .rgba8_unorm,
                .usage = .{ .sampled = true, .copy_dst = true },
                .initial_state = .copy_dst,
            }));
            try testing.expect(dev.faults.resource == null);
        }
        dev.faults.resource = .{ .stage = .create_sampler, .result = injected.result };
        try testing.expectError(injected.err, dev.createSampler(.{}));
    }
    dev.waitIdle();
    try testing.expectEqual(baseline, dev.allocations);
    try testing.expectEqual(@as(usize, 0), dev.liveCount());
    try expectValidationHeard(dev);
}

fn resourcesUnderPressure(dev: *Device, upload: resource.BufferHandle) !void {
    const buffer = try dev.createBuffer(.{ .size = 64, .usage = .{ .copy_dst = true } });
    defer dev.destroyBuffer(buffer);
    const texture = try dev.createTexture(.{
        .size = .{ .width = 2, .height = 2 },
        .format = .rgba8_unorm,
        .usage = .{ .copy_dst = true },
        .initial_state = .copy_dst,
    });
    defer dev.destroyTexture(texture);
    const sampler = try dev.createSampler(.{});
    defer dev.destroySampler(sampler);

    const cb = try dev.beginCommandBuffer();
    errdefer cb.discard();
    // Three bytes in: the repacked path, with its staging buffer.
    try cb.copyBufferToTexture(.{ .src = upload, .src_offset = 3, .dst = texture, .size = .{ .width = 2, .height = 2 } });
    try cb.submit();
}

test "every host allocation creating resources or repacking a copy makes can fail without leaking" {
    var failing = std.testing.FailingAllocator.init(testing.allocator, .{});
    const dev = try Device.initWith(failing.allocator(), .{}, .{ .validation = .required });
    defer dev.deinit();
    const upload = try dev.createBuffer(.{ .size = 3 + 16, .usage = .{ .copy_src = true }, .memory = .upload });

    var extra: usize = 0;
    while (true) : (extra += 1) {
        failing.fail_index = failing.alloc_index + extra;
        const outcome = resourcesUnderPressure(dev, upload);
        failing.fail_index = std.math.maxInt(usize);
        dev.waitIdle();
        if (outcome) |_| break else |err| try testing.expectEqual(error.OutOfMemory, err);
    }
    try testing.expectEqual(@as(usize, 0), dev.retiredCount());
    try testing.expectEqual(@as(usize, 1), dev.liveCount());
}

test "capabilities report this device's own limits, and no runtime shader compiler" {
    const dev = try validated(.{});
    defer dev.deinit();

    const caps = dev.capabilities();
    try testing.expect(caps.max_texture_dimension >= 4096);
    for ([_]u32{ caps.uniform_buffer_offset_alignment, caps.storage_buffer_offset_alignment }) |alignment| {
        try testing.expect(std.math.isPowerOfTwo(alignment) and alignment <= 256);
    }
    try testing.expect(caps.max_uniform_buffer_binding_size >= 16384);
    try testing.expect(caps.max_storage_buffer_binding_size >= 1 << 27);
    try testing.expect(!caps.runtime_shader_compilation);
    try testing.expectEqual(memory.unified(dev.memory_types[0..dev.memory_type_count]), caps.unified_memory);

    // Both of the renderer's memory paths can be asked for on one machine.
    dev.unified_override = true;
    try testing.expect(dev.capabilities().unified_memory);
    dev.unified_override = false;
    try testing.expect(!dev.capabilities().unified_memory);
}

test "a descriptor Vulkan cannot build is refused before anything is created" {
    const dev = try validated(.{});
    defer dev.deinit();
    const baseline = dev.allocations;
    const max = dev.limits.maxImageDimension2D;

    for ([_]resource.TextureDesc{
        .{ .size = .{ .width = 0, .height = 4 }, .format = .rgba8_unorm, .usage = .{ .sampled = true } },
        .{ .size = .{ .width = 4, .height = 4 }, .format = .rgba8_unorm, .usage = .{} },
        // 8x8 has four levels, down to 1x1.
        .{ .size = .{ .width = 8, .height = 8 }, .format = .rgba8_unorm, .usage = .{ .sampled = true }, .mip_levels = 5 },
        .{ .size = .{ .width = max + 1, .height = 1 }, .format = .rgba8_unorm, .usage = .{ .sampled = true } },
    }) |desc| try testing.expectError(error.InvalidDescriptor, dev.createTexture(desc));
    try testing.expectError(error.InvalidDescriptor, dev.createBuffer(.{ .size = 0, .usage = .{ .vertex = true } }));
    try testing.expectError(error.InvalidDescriptor, dev.createBuffer(.{ .size = 16, .usage = .{} }));

    // The VkBuffer itself is cleaned up when its one allocation would exceed the device's count.
    {
        dev.allocations = dev.limits.maxMemoryAllocationCount;
        defer dev.allocations = baseline;
        try testing.expectError(error.OutOfDeviceMemory, dev.createBuffer(.{ .size = 16, .usage = .{ .copy_dst = true } }));
    }

    try testing.expectEqual(baseline, dev.allocations);
    try testing.expectEqual(@as(usize, 0), dev.liveCount());
    try expectValidationHeard(dev);
}

// -- shaders, persistent bindings and pipelines (Step 5) ------------------------------

const builtin_stages = struct {
    const sprite_vertex = @embedFile("sprite_vertex_spirv");
    const sprite_fragment = @embedFile("sprite_fragment_spirv");
    const quad_vertex = @embedFile("quad_vertex_spirv");
    const quad_fragment = @embedFile("quad_fragment_spirv");
    const layered_vertex = @embedFile("layered_vertex_spirv");
    const cube_fragment = @embedFile("cube_fragment_spirv");
    const array_fragment = @embedFile("array_fragment_spirv");
};

fn createSpritePipeline(
    dev: *Device,
    pipeline_layout: pipeline.PipelineLayoutHandle,
    vertex: resource.ShaderModuleHandle,
    fragment: resource.ShaderModuleHandle,
) !pipeline.RenderPipelineHandle {
    return dev.createRenderPipeline(.{
        .label = "sprite pipeline",
        .layout = pipeline_layout,
        .vertex_shader = vertex,
        .vertex_entry = "main",
        .fragment_shader = fragment,
        .fragment_entry = "main",
        .vertex_buffers = &.{.{
            .stride = 20,
            .attributes = &.{
                .{ .location = 0, .offset = 0, .format = .float32x2 },
                .{ .location = 1, .offset = 8, .format = .float32x2 },
                .{ .location = 2, .offset = 16, .format = .unorm8x4 },
            },
        }},
        .color_targets = &.{.{
            .format = .bgra8_unorm_srgb,
            .blend = pipeline.BlendState.premultiplied_alpha,
        }},
    });
}

test "the four produced stages carry the documented shader ABI" {
    try spirv.validateProfile(builtin_stages.sprite_vertex, .sprite_vertex);
    try spirv.validateProfile(builtin_stages.sprite_fragment, .sprite_fragment);
    try spirv.validateProfile(builtin_stages.quad_vertex, .quad_vertex);
    try spirv.validateProfile(builtin_stages.quad_fragment, .quad_fragment);
}

// -- M41: cubes and arrays, as the Metal backend's tests prove them (`environment.md` §3) ----

const face_colors = [6][4]u8{
    .{ 255, 0, 0, 255 },   .{ 0, 255, 0, 255 },   .{ 0, 0, 255, 255 },
    .{ 255, 255, 0, 255 }, .{ 0, 255, 255, 255 }, .{ 255, 0, 255, 255 },
};

/// A 2×2 texture of `kind` with `colors.len` layers, layer `i` filled with `colors[i]`, each
/// written by its own copy, left in `copy_dst`.
fn solidLayers(dev: *Device, kind: resource.TextureKind, colors: []const [4]u8, extra: resource.TextureUsage) !resource.TextureHandle {
    const extent: resource.Extent2D = .{ .width = 2, .height = 2 };
    var usage = extra;
    usage.sampled = true;
    usage.copy_dst = true;
    const texture = try dev.createTexture(.{ .label = "layers", .size = extent, .format = .rgba8_unorm, .usage = usage, .kind = kind, .layers = @intCast(colors.len) });
    errdefer dev.destroyTexture(texture);
    const staging = try dev.createBuffer(.{ .label = "layers staging", .size = colors.len * 16, .usage = .{ .copy_src = true }, .memory = .upload });
    defer dev.destroyBuffer(staging);
    const bytes = try dev.mapBuffer(staging);
    for (colors, 0..) |color, layer| for (0..4) |t| {
        bytes[layer * 16 + t * 4 ..][0..4].* = color;
    };
    dev.unmapBuffer(staging);
    const cb = try dev.beginCommandBuffer();
    try cb.textureBarrier(&.{.{ .texture = texture, .from = .undefined, .to = .copy_dst }});
    for (0..colors.len) |layer| try cb.copyBufferToTexture(.{ .src = staging, .src_offset = layer * 16, .dst = texture, .dst_layer = @intCast(layer), .size = extent });
    try finish(dev, cb);
    return texture;
}

/// `texture` sampled by `fragment` into a `width`×1 target, one pixel per direction or layer.
fn renderLayers(dev: *Device, texture: resource.TextureHandle, dimension: pipeline.TextureDimension, fragment_bytes: []const u8, filter: resource.FilterMode, comptime width: u32) ![width][4]u8 {
    const vertex = try dev.createShaderModule(.{ .label = "layered vertex", .bytes = builtin_stages.layered_vertex });
    defer dev.destroyShaderModule(vertex);
    const fragment = try dev.createShaderModule(.{ .label = "layered fragment", .bytes = fragment_bytes });
    defer dev.destroyShaderModule(fragment);
    const sampler = try dev.createSampler(.{ .min_filter = filter, .mag_filter = filter });
    defer dev.destroySampler(sampler);
    const group_layout = try dev.createBindGroupLayout(.{ .entries = &.{
        .{ .binding = 0, .type = .sampled_texture, .visibility = .{ .fragment = true }, .dimension = dimension },
        .{ .binding = 1, .type = .sampler, .visibility = .{ .fragment = true } },
    } });
    defer dev.destroyBindGroupLayout(group_layout);
    const pipeline_layout = try dev.createPipelineLayout(.{ .bind_group_layouts = &.{group_layout} });
    defer dev.destroyPipelineLayout(pipeline_layout);
    const group = try dev.createBindGroup(.{ .layout = group_layout, .entries = &.{
        .{ .binding = 0, .resource = .{ .sampled_texture = texture } },
        .{ .binding = 1, .resource = .{ .sampler = sampler } },
    } });
    defer dev.destroyBindGroup(group);
    const pso = try dev.createRenderPipeline(.{
        .label = "layered",
        .layout = pipeline_layout,
        .vertex_shader = vertex,
        .vertex_entry = "main",
        .fragment_shader = fragment,
        .fragment_entry = "main",
        .color_targets = &.{.{ .format = .rgba8_unorm }},
    });
    defer dev.destroyRenderPipeline(pso);
    const extent: resource.Extent2D = .{ .width = width, .height = 1 };
    const target = try dev.createTexture(.{ .label = "target", .size = extent, .format = .rgba8_unorm, .usage = .{ .render_target = true, .copy_src = true } });
    defer dev.destroyTexture(target);
    const readback = try dev.createBuffer(.{ .label = "readback", .size = width * 4, .usage = .{ .copy_dst = true }, .memory = .readback });
    defer dev.destroyBuffer(readback);

    const cb = try dev.beginCommandBuffer();
    const pass = try cb.beginRenderPass(.{ .label = "layered", .color = &.{.{ .texture = target, .final_state = .copy_src }} });
    pass.setPipeline(pso);
    pass.setBindGroup(0, group);
    pass.setViewport(.{ .width = width, .height = 1 });
    pass.setScissor(.{ .width = width, .height = 1 });
    pass.draw(.{ .vertex_count = 6 });
    pass.end();
    try cb.copyTextureToBuffer(.{ .src = target, .size = extent, .dst = readback });
    try finish(dev, cb);
    var out: [width][4]u8 = undefined;
    @memcpy(std.mem.sliceAsBytes(&out), (try dev.mapBuffer(readback))[0 .. width * 4]);
    dev.unmapBuffer(readback);
    return out;
}

test "the layered test stages carry their shader ABI" {
    try spirv.validateProfile(builtin_stages.layered_vertex, .layered_vertex);
    try spirv.validateProfile(builtin_stages.cube_fragment, .cube_fragment);
    try spirv.validateProfile(builtin_stages.array_fragment, .array_fragment);
}

test "M41: a cube's faces are written, one drawn into, and each read back on its own layer" {
    const dev = try validated(.{});
    defer dev.deinit();
    const cube = try solidLayers(dev, .cube, &face_colors, .{ .render_target = true, .copy_src = true });
    defer dev.destroyTexture(cube);
    const readback = try dev.createBuffer(.{ .label = "faces", .size = 6 * 16, .usage = .{ .copy_dst = true }, .memory = .readback });
    defer dev.destroyBuffer(readback);

    const drawn = [4]u8{ 10, 20, 30, 255 };
    const cb = try dev.beginCommandBuffer();
    const pass = try cb.beginRenderPass(.{ .label = "face 3", .color = &.{.{
        .texture = cube,
        .layer = 3,
        .load = .{ .clear = .{ .color = .{ 10.0 / 255.0, 20.0 / 255.0, 30.0 / 255.0, 1 } } },
        .initial_state = .copy_dst,
        .final_state = .copy_src,
    }} });
    pass.end();
    for (0..6) |face| try cb.copyTextureToBuffer(.{ .src = cube, .src_layer = @intCast(face), .size = .{ .width = 2, .height = 2 }, .dst = readback, .dst_offset = face * 16 });
    try finish(dev, cb);
    const got = try dev.mapBuffer(readback);
    defer dev.unmapBuffer(readback);
    for (0..6) |face| for (0..4) |t| {
        const expected = if (face == 3) drawn else face_colors[face];
        try testing.expectEqual(expected, got[face * 16 + t * 4 ..][0..4].*);
    };
    try expectValidationHeard(dev);
}

test "M41: a cube is sampled by direction in the RHI's face order, and blends across a seam" {
    const dev = try validated(.{});
    defer dev.deinit();
    const cube = try solidLayers(dev, .cube, &face_colors, .{});
    defer dev.destroyTexture(cube);
    const cb = try dev.beginCommandBuffer();
    try cb.textureBarrier(&.{.{ .texture = cube, .from = .copy_dst, .to = .shader_read }});
    try finish(dev, cb);
    const nearest = try renderLayers(dev, cube, .cube, builtin_stages.cube_fragment, .nearest, 6);
    for (nearest, face_colors) |got, want| try testing.expectEqual(want, got);
    const linear = try renderLayers(dev, cube, .cube, builtin_stages.cube_fragment, .linear, 7);
    for (0..4) |channel| {
        const mean = @divTrunc(@as(i32, face_colors[0][channel]) + face_colors[4][channel], 2);
        try testing.expect(@abs(@as(i32, linear[6][channel]) - mean) <= 3);
    }
    try expectValidationHeard(dev);
}

test "M41: an array is sampled by layer, and a texture of another kind is refused its slot" {
    const dev = try validated(.{});
    defer dev.deinit();
    const array = try solidLayers(dev, .d2_array, face_colors[0..3], .{});
    defer dev.destroyTexture(array);
    const cb = try dev.beginCommandBuffer();
    try cb.textureBarrier(&.{.{ .texture = array, .from = .copy_dst, .to = .shader_read }});
    try finish(dev, cb);
    const got = try renderLayers(dev, array, .d2_array, builtin_stages.array_fragment, .nearest, 3);
    for (got, face_colors[0..3]) |texel, want| try testing.expectEqual(want, texel);

    const flat = try dev.createBindGroupLayout(.{ .entries = &.{.{ .binding = 0, .type = .sampled_texture, .visibility = .{ .fragment = true } }} });
    defer dev.destroyBindGroupLayout(flat);
    try testing.expectError(error.InvalidDescriptor, dev.createBindGroup(.{ .layout = flat, .entries = &.{.{ .binding = 0, .resource = .{ .sampled_texture = array } }} }));
    try testing.expectError(error.InvalidDescriptor, dev.createTexture(.{ .size = .{ .width = 2, .height = 1 }, .format = .rgba8_unorm, .usage = .{ .sampled = true }, .kind = .cube, .layers = 6 }));
    try expectValidationHeard(dev);
}

test "malformed shader envelopes and wrong-stage entries are refused before a pipeline call" {
    const dev = try validated(.{});
    defer dev.deinit();

    try testing.expectError(error.ShaderCompilationFailed, dev.createShaderModule(.{ .bytes = "not SPIR-V" }));
    var corrupted = builtin_stages.sprite_vertex[0..24].*;
    corrupted[0] = 0;
    try testing.expectError(error.ShaderCompilationFailed, dev.createShaderModule(.{ .bytes = &corrupted }));
    try testing.expectError(error.RuntimeCompilationUnsupported, dev.createShaderModuleFromSource(.{ .source = "void main(){}" }));

    const vertex = try dev.createShaderModule(.{ .label = "sprite vertex", .bytes = builtin_stages.sprite_vertex });
    const fragment = try dev.createShaderModule(.{ .label = "sprite fragment", .bytes = builtin_stages.sprite_fragment });
    const group_layout = try dev.createBindGroupLayout(.{ .entries = &.{
        .{ .binding = 0, .type = .sampled_texture, .visibility = .{ .fragment = true } },
        .{ .binding = 1, .type = .sampler, .visibility = .{ .fragment = true } },
    } });
    const layout_handle = try dev.createPipelineLayout(.{
        .bind_group_layouts = &.{group_layout},
        .inline_constant_bytes = 64,
    });
    try testing.expectError(error.InvalidDescriptor, dev.createRenderPipeline(.{
        .layout = layout_handle,
        .vertex_shader = vertex,
        .vertex_entry = "vertexMain",
        .fragment_shader = fragment,
        .fragment_entry = "main",
    }));
    try testing.expectError(error.InvalidDescriptor, dev.createRenderPipeline(.{
        .layout = layout_handle,
        .vertex_shader = fragment,
        .vertex_entry = "main",
        .fragment_shader = fragment,
        .fragment_entry = "main",
    }));

    dev.destroyPipelineLayout(layout_handle);
    dev.destroyBindGroupLayout(group_layout);
    dev.destroyShaderModule(fragment);
    dev.destroyShaderModule(vertex);
    try expectValidationHeard(dev);
}

test "persistent descriptor sets preserve holes, aligned ranges and dependency lifetimes" {
    const dev = try validated(.{});
    defer dev.deinit();

    const vertex = try dev.createShaderModule(.{ .label = "sprite vertex", .bytes = builtin_stages.sprite_vertex });
    const fragment = try dev.createShaderModule(.{ .label = "sprite fragment", .bytes = builtin_stages.sprite_fragment });
    const group_layout = try dev.createBindGroupLayout(.{ .label = "material", .entries = &.{
        .{ .binding = 0, .type = .sampled_texture, .visibility = .{ .fragment = true } },
        .{ .binding = 1, .type = .sampler, .visibility = .{ .fragment = true } },
    } });
    const pipeline_layout = try dev.createPipelineLayout(.{
        .bind_group_layouts = &.{group_layout},
        .inline_constant_bytes = 64,
    });
    const hole_layout = try dev.createPipelineLayout(.{ .bind_group_layouts = &.{ .none, .none, group_layout } });
    const hole_backing = dev.pipeline_layouts.getConst(hole_layout).?.backing;
    try testing.expect(hole_backing.groups[0] == null and hole_backing.groups[1] == null);
    try testing.expect(hole_backing.groups[2].? == dev.bind_group_layouts.getConst(group_layout).?.backing);

    const texture = try dev.createTexture(.{
        .size = .{ .width = 4, .height = 4 },
        .format = .rgba8_unorm_srgb,
        .usage = .{ .sampled = true },
        .initial_state = .shader_read,
    });
    const sampler = try dev.createSampler(.{});
    const group = try dev.createBindGroup(.{ .layout = group_layout, .entries = &.{
        .{ .binding = 1, .resource = .{ .sampler = sampler } },
        .{ .binding = 0, .resource = .{ .sampled_texture = texture } },
    } });
    const render_pipeline = try createSpritePipeline(dev, pipeline_layout, vertex, fragment);
    dev.waitIdle();

    // Handles die now; backings wait for the open recording and for their dependency refs.
    const cb = try dev.beginCommandBuffer();
    dev.destroyRenderPipeline(render_pipeline);
    dev.destroyPipelineLayout(pipeline_layout);
    dev.destroyPipelineLayout(hole_layout);
    dev.destroyBindGroup(group);
    dev.destroyBindGroupLayout(group_layout);
    dev.destroyShaderModule(vertex);
    dev.destroyShaderModule(fragment);
    dev.destroyTexture(texture);
    dev.destroySampler(sampler);
    try testing.expect(dev.retiredCount() > 0);
    try cb.submit();
    dev.waitIdle();
    try testing.expectEqual(@as(usize, 0), dev.retiredCount());
    try testing.expectEqual(@as(usize, 0), dev.liveCount());
    try expectValidationHeard(dev);
}

test "buffer bindings use resolved aligned ranges and descriptor pools grow without resetting live sets" {
    const dev = try validated(.{});
    defer dev.deinit();
    const caps = dev.capabilities();
    const alignment = @max(caps.uniform_buffer_offset_alignment, caps.storage_buffer_offset_alignment);
    const buffer_size = @as(u64, alignment) * 2 + 16;
    const buffer = try dev.createBuffer(.{
        .size = buffer_size,
        .usage = .{ .uniform = true, .storage = true },
        .memory = .upload,
    });
    const layout_handle = try dev.createBindGroupLayout(.{ .entries = &.{
        .{ .binding = 7, .type = .uniform_buffer, .visibility = .both },
        .{ .binding = 9, .type = .storage_buffer, .visibility = .{ .vertex = true } },
    } });
    try testing.expectError(error.InvalidDescriptor, dev.createBindGroup(.{ .layout = layout_handle, .entries = &.{
        .{ .binding = 7, .resource = .{ .uniform_buffer = .{ .buffer = buffer, .offset = 1, .size = 16 } } },
        .{ .binding = 9, .resource = .{ .storage_buffer = .{ .buffer = buffer, .offset = alignment, .size = 16 } } },
    } }));
    const group = try dev.createBindGroup(.{ .layout = layout_handle, .entries = &.{
        .{ .binding = 7, .resource = .{ .uniform_buffer = .{ .buffer = buffer, .offset = alignment, .size = 0 } } },
        .{ .binding = 9, .resource = .{ .storage_buffer = .{ .buffer = buffer, .offset = alignment, .size = 16 } } },
    } });
    const stored_binding = dev.bind_groups.getConst(group).?.entries[0].resource.uniform_buffer;
    try testing.expectEqual(buffer_size - alignment, resolvedBindingSize(stored_binding, buffer_size).?);

    // Each set is legal alone, but Vulkan applies maxDescriptorSet* to their aggregate in a
    // pipeline layout. A backend must refuse that caller-controlled descriptor before the driver.
    const saved_uniform_limit = dev.limits.maxDescriptorSetUniformBuffers;
    dev.limits.maxDescriptorSetUniformBuffers = 1;
    try testing.expectError(error.InvalidDescriptor, dev.createPipelineLayout(.{
        .bind_group_layouts = &.{ layout_handle, layout_handle },
    }));
    dev.limits.maxDescriptorSetUniformBuffers = saved_uniform_limit;

    const empty_layout = try dev.createBindGroupLayout(.{ .entries = &.{} });
    var groups: [Device.descriptor_sets_per_pool + 1]pipeline.BindGroupHandle = undefined;
    for (&groups) |*handle| handle.* = try dev.createBindGroup(.{ .layout = empty_layout, .entries = &.{} });
    try testing.expectEqual(@as(usize, 2), dev.descriptor_pools.items.len);
    try testing.expectEqual(Device.descriptor_sets_per_pool, dev.descriptor_pools.items[0].live_sets);
    for (groups) |handle| dev.destroyBindGroup(handle);
    dev.destroyBindGroup(group);
    dev.destroyBindGroupLayout(empty_layout);
    dev.destroyBindGroupLayout(layout_handle);
    dev.destroyBuffer(buffer);
    try testing.expectEqual(@as(u32, 0), dev.descriptor_pools.items[0].live_sets);
    try expectValidationHeard(dev);
}

test "every Vulkan call added for shaders bindings and pipelines unwinds before publishing a handle" {
    const dev = try validated(.{});
    defer dev.deinit();

    dev.faults.resource = .{ .stage = .create_shader, .result = c.VK_ERROR_OUT_OF_DEVICE_MEMORY };
    try testing.expectError(error.OutOfDeviceMemory, dev.createShaderModule(.{ .bytes = builtin_stages.sprite_vertex }));
    dev.faults.resource = .{ .stage = .create_bind_group_layout, .result = c.VK_ERROR_OUT_OF_HOST_MEMORY };
    try testing.expectError(error.OutOfMemory, dev.createBindGroupLayout(.{ .entries = &.{} }));

    const vertex = try dev.createShaderModule(.{ .bytes = builtin_stages.sprite_vertex });
    const fragment = try dev.createShaderModule(.{ .bytes = builtin_stages.sprite_fragment });
    const group_layout = try dev.createBindGroupLayout(.{ .entries = &.{
        .{ .binding = 0, .type = .sampled_texture, .visibility = .{ .fragment = true } },
        .{ .binding = 1, .type = .sampler, .visibility = .{ .fragment = true } },
    } });
    const texture = try dev.createTexture(.{
        .size = .{ .width = 2, .height = 2 },
        .format = .rgba8_unorm_srgb,
        .usage = .{ .sampled = true },
        .initial_state = .shader_read,
    });
    const sampler = try dev.createSampler(.{});
    const group_desc: pipeline.BindGroupDesc = .{ .layout = group_layout, .entries = &.{
        .{ .binding = 0, .resource = .{ .sampled_texture = texture } },
        .{ .binding = 1, .resource = .{ .sampler = sampler } },
    } };

    dev.faults.resource = .{ .stage = .create_descriptor_pool, .result = c.VK_ERROR_OUT_OF_DEVICE_MEMORY };
    try testing.expectError(error.OutOfDeviceMemory, dev.createBindGroup(group_desc));
    dev.faults.resource = .{ .stage = .allocate_descriptor_set, .result = c.VK_ERROR_OUT_OF_HOST_MEMORY };
    try testing.expectError(error.OutOfMemory, dev.createBindGroup(group_desc));
    const group = try dev.createBindGroup(group_desc);

    const layout_desc: pipeline.PipelineLayoutDesc = .{
        .bind_group_layouts = &.{group_layout},
        .inline_constant_bytes = 64,
    };
    dev.faults.resource = .{ .stage = .create_pipeline_layout, .result = c.VK_ERROR_OUT_OF_DEVICE_MEMORY };
    try testing.expectError(error.OutOfDeviceMemory, dev.createPipelineLayout(layout_desc));
    const pipeline_layout = try dev.createPipelineLayout(layout_desc);
    dev.faults.resource = .{ .stage = .create_render_pipeline, .result = c.VK_ERROR_OUT_OF_HOST_MEMORY };
    try testing.expectError(error.OutOfMemory, createSpritePipeline(dev, pipeline_layout, vertex, fragment));
    try testing.expect(dev.faults.resource == null);

    dev.destroyPipelineLayout(pipeline_layout);
    dev.destroyBindGroup(group);
    dev.destroySampler(sampler);
    dev.destroyTexture(texture);
    dev.destroyBindGroupLayout(group_layout);
    dev.destroyShaderModule(fragment);
    dev.destroyShaderModule(vertex);
    dev.waitIdle();
    try testing.expectEqual(@as(usize, 0), dev.liveCount());
    try testing.expectEqual(@as(usize, 0), dev.retiredCount());
    try expectValidationHeard(dev);
}

fn step5ObjectsUnderPressure(dev: *Device) !void {
    const vertex = try dev.createShaderModule(.{ .bytes = builtin_stages.sprite_vertex });
    defer dev.destroyShaderModule(vertex);
    const fragment = try dev.createShaderModule(.{ .bytes = builtin_stages.sprite_fragment });
    defer dev.destroyShaderModule(fragment);
    const group_layout = try dev.createBindGroupLayout(.{ .entries = &.{
        .{ .binding = 0, .type = .sampled_texture, .visibility = .{ .fragment = true } },
        .{ .binding = 1, .type = .sampler, .visibility = .{ .fragment = true } },
    } });
    defer dev.destroyBindGroupLayout(group_layout);
    const texture = try dev.createTexture(.{
        .size = .{ .width = 2, .height = 2 },
        .format = .rgba8_unorm_srgb,
        .usage = .{ .sampled = true },
        .initial_state = .shader_read,
    });
    defer dev.destroyTexture(texture);
    const sampler = try dev.createSampler(.{});
    defer dev.destroySampler(sampler);
    const group = try dev.createBindGroup(.{ .layout = group_layout, .entries = &.{
        .{ .binding = 0, .resource = .{ .sampled_texture = texture } },
        .{ .binding = 1, .resource = .{ .sampler = sampler } },
    } });
    defer dev.destroyBindGroup(group);
    const pipeline_layout = try dev.createPipelineLayout(.{
        .bind_group_layouts = &.{group_layout},
        .inline_constant_bytes = 64,
    });
    defer dev.destroyPipelineLayout(pipeline_layout);
    const render_pipeline = try createSpritePipeline(dev, pipeline_layout, vertex, fragment);
    defer dev.destroyRenderPipeline(render_pipeline);
}

test "every host allocation in the Step 5 object graph can fail without a leak" {
    var failing = std.testing.FailingAllocator.init(testing.allocator, .{});
    const dev = try Device.initWith(failing.allocator(), .{}, .{ .validation = .required });
    defer dev.deinit();

    var extra: usize = 0;
    while (true) : (extra += 1) {
        failing.fail_index = failing.alloc_index + extra;
        const outcome = step5ObjectsUnderPressure(dev);
        failing.fail_index = std.math.maxInt(usize);
        dev.waitIdle();
        if (outcome) |_| break else |err| try testing.expectEqual(error.OutOfMemory, err);
        try testing.expectEqual(@as(usize, 0), dev.liveCount());
        try testing.expectEqual(@as(usize, 0), dev.retiredCount());
    }
    try testing.expectEqual(@as(usize, 0), dev.liveCount());
    try testing.expectEqual(@as(usize, 0), dev.retiredCount());
    try expectValidationHeard(dev);
}

// -- drawing offscreen (Step 6) -------------------------------------------------------

const SpriteVertex = extern struct { position: [2]f32, uv: [2]f32, color: [4]u8 };

/// Column-major, as the sprite stage reads its push block.
fn scaleMatrix(x: f32, y: f32) [64]u8 {
    return @bitCast([16]f32{ x, 0, 0, 0, 0, y, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1 });
}

fn corner(x: f32, y: f32, u: f32, v: f32, color: [4]u8) SpriteVertex {
    return .{ .position = .{ x, y }, .uv = .{ u, v }, .color = color };
}

/// Two triangles, counter-clockwise with +y up, covering the clip-space rectangle.
fn quad(x0: f32, y0: f32, x1: f32, y1: f32, color: [4]u8) [6]SpriteVertex {
    return .{
        corner(x0, y0, 0, 1, color), corner(x1, y0, 1, 1, color), corner(x1, y1, 1, 0, color),
        corner(x0, y0, 0, 1, color), corner(x1, y1, 1, 0, color), corner(x0, y1, 0, 0, color),
    };
}

fn texelAt(pixels: []const u8, size: u32, x: u32, y: u32) [4]u8 {
    const at = (y * size + x) * 4;
    return pixels[at..][0..4].*;
}

/// render2d's sprite contract on a device — its two produced stages, its material layout, a
/// 64-byte constant block and a nearest sampler — with what the probes draw with.
const Canvas = struct {
    dev: *Device,
    vertex: resource.ShaderModuleHandle,
    fragment: resource.ShaderModuleHandle,
    group_layout: pipeline.BindGroupLayoutHandle,
    pipeline_layout: pipeline.PipelineLayoutHandle,
    sampler: resource.SamplerHandle,

    fn init(dev: *Device) !Canvas {
        const group_layout = try dev.createBindGroupLayout(.{ .label = "material", .entries = &.{
            .{ .binding = 0, .type = .sampled_texture, .visibility = .{ .fragment = true } },
            .{ .binding = 1, .type = .sampler, .visibility = .{ .fragment = true } },
        } });
        return .{
            .dev = dev,
            .vertex = try dev.createShaderModule(.{ .label = "sprite vertex", .bytes = builtin_stages.sprite_vertex }),
            .fragment = try dev.createShaderModule(.{ .label = "sprite fragment", .bytes = builtin_stages.sprite_fragment }),
            .group_layout = group_layout,
            .pipeline_layout = try dev.createPipelineLayout(.{ .bind_group_layouts = &.{group_layout}, .inline_constant_bytes = 64 }),
            .sampler = try dev.createSampler(.{}),
        };
    }

    const PipelineOptions = struct {
        target: format.TextureFormat = .rgba8_unorm,
        blend: ?pipeline.BlendState = null,
        depth: ?pipeline.DepthStencilState = null,
        cull: pipeline.CullMode = .none,
        samples: u32 = 1,
    };

    fn pipelineWith(self: Canvas, options: PipelineOptions) !pipeline.RenderPipelineHandle {
        return self.dev.createRenderPipeline(.{
            .label = "probe sprite",
            .layout = self.pipeline_layout,
            .vertex_shader = self.vertex,
            .vertex_entry = "main",
            .fragment_shader = self.fragment,
            .fragment_entry = "main",
            .vertex_buffers = &.{.{ .stride = @sizeOf(SpriteVertex), .attributes = &.{
                .{ .location = 0, .offset = 0, .format = .float32x2 },
                .{ .location = 1, .offset = 8, .format = .float32x2 },
                .{ .location = 2, .offset = 16, .format = .unorm8x4 },
            } }},
            .color_targets = &.{.{ .format = options.target, .blend = options.blend }},
            .depth_stencil = options.depth,
            .primitive = .{ .cull_mode = options.cull },
            .sample_count = options.samples,
        });
    }

    /// A 1x1 texture holding `texel`, uploaded, made readable and grouped with the sampler.
    fn swatch(self: Canvas, texture_format: format.TextureFormat, texel: [4]u8) !pipeline.BindGroupHandle {
        const dev = self.dev;
        const texture = try dev.createTexture(.{
            .label = "swatch",
            .size = .{ .width = 1, .height = 1 },
            .format = texture_format,
            .usage = .{ .sampled = true, .copy_dst = true },
            .initial_state = .copy_dst,
        });
        const upload = try dev.createBuffer(.{ .size = 4, .usage = .{ .copy_src = true }, .memory = .upload });
        defer dev.destroyBuffer(upload);
        try fill(dev, upload, &texel);
        const cb = try dev.beginCommandBuffer();
        try cb.copyBufferToTexture(.{ .src = upload, .dst = texture, .size = .{ .width = 1, .height = 1 } });
        try cb.textureBarrier(&.{.{ .texture = texture, .from = .copy_dst, .to = .shader_read }});
        try finish(dev, cb);
        return self.group(texture);
    }

    fn group(self: Canvas, texture: resource.TextureHandle) !pipeline.BindGroupHandle {
        return self.dev.createBindGroup(.{ .layout = self.group_layout, .entries = &.{
            .{ .binding = 0, .resource = .{ .sampled_texture = texture } },
            .{ .binding = 1, .resource = .{ .sampler = self.sampler } },
        } });
    }

    /// A target the probes render into and read back. It rests in `copy_dst` between passes.
    fn target(self: Canvas, size: u32, target_format: format.TextureFormat) !resource.TextureHandle {
        return self.dev.createTexture(.{
            .label = "probe target",
            .size = .{ .width = size, .height = size },
            .format = target_format,
            .usage = .{ .render_target = true, .sampled = true, .copy_src = true, .copy_dst = true },
            .initial_state = .copy_dst,
        });
    }

    /// Host-visible vertices, bound where they are: the direct path a unified-memory renderer takes.
    fn vertices(self: Canvas, list: []const SpriteVertex) !resource.BufferHandle {
        const buffer = try self.dev.createBuffer(.{ .size = @sizeOf(SpriteVertex) * list.len, .usage = .{ .vertex = true }, .memory = .upload });
        try fill(self.dev, buffer, std.mem.sliceAsBytes(list));
        return buffer;
    }
};

const Probe = struct {
    target: resource.TextureHandle,
    render_pipeline: pipeline.RenderPipelineHandle = .none,
    group: pipeline.BindGroupHandle = .none,
    vertices: resource.BufferHandle = .none,
    vertex_count: u32 = 6,
    constants: [64]u8 = scaleMatrix(1, 1),
    depth: ?command.DepthAttachment = null,
    load: command.LoadAction = .{ .clear = .{ .color = .{ 0, 0, 0, 1 } } },
    draw: bool = true,
};

/// One recording: a pass over `probe.target` that draws once, then level 0 read back.
fn render(dev: *Device, probe: Probe) ![]u8 {
    const cb = try dev.beginCommandBuffer();
    const pass = try cb.beginRenderPass(.{
        .color = &.{.{ .texture = probe.target, .load = probe.load, .initial_state = .copy_dst, .final_state = .copy_dst }},
        .depth = probe.depth,
    });
    if (probe.draw) {
        pass.setPipeline(probe.render_pipeline);
        pass.setBindGroup(0, probe.group);
        pass.setVertexBuffer(0, probe.vertices, 0);
        pass.setInlineConstants(&probe.constants);
        pass.draw(.{ .vertex_count = probe.vertex_count });
    }
    pass.end();
    try finish(dev, cb);
    return readTexels(dev, probe.target, 0);
}

const red = [4]u8{ 255, 0, 0, 255 };
const green = [4]u8{ 0, 255, 0, 255 };
const blue = [4]u8{ 0, 0, 255, 255 };
const black = [4]u8{ 0, 0, 0, 255 };
const white = [4]u8{ 255, 255, 255, 255 };

test "a sprite lands where Foundry's clip space puts it, the right way up" {
    const dev = try validated(.{});
    defer dev.deinit();
    const canvas = try Canvas.init(dev);

    // The top-left quadrant of clip space: x from -1 to 0 and y from 0 to +1, with +y up.
    const top_left = quad(-1, 0, 0, 1, red);
    const pixels = try render(dev, .{
        .target = try canvas.target(16, .rgba8_unorm),
        .render_pipeline = try canvas.pipelineWith(.{}),
        .group = try canvas.swatch(.rgba8_unorm, white),
        .vertices = try canvas.vertices(&top_left),
    });
    defer testing.allocator.free(pixels);

    try testing.expectEqual(red, texelAt(pixels, 16, 0, 0));
    try testing.expectEqual(red, texelAt(pixels, 16, 7, 7));
    try testing.expectEqual(black, texelAt(pixels, 16, 8, 7));
    try testing.expectEqual(black, texelAt(pixels, 16, 7, 8));
    try testing.expectEqual(black, texelAt(pixels, 16, 15, 15));
    try expectValidationHeard(dev);
}

test "an indexed draw takes its constants, and a scissor clips it" {
    const dev = try validated(.{});
    defer dev.deinit();
    const canvas = try Canvas.init(dev);
    const target = try canvas.target(16, .rgba8_unorm);

    const corners = [_]SpriteVertex{
        corner(-1, -1, 0, 1, green), corner(1, -1, 1, 1, green),
        corner(1, 1, 1, 0, green),   corner(-1, 1, 0, 0, green),
    };
    const vertices = try canvas.vertices(&corners);
    const indices = try dev.createBuffer(.{ .size = 12, .usage = .{ .index = true }, .memory = .upload });
    try fill(dev, indices, std.mem.sliceAsBytes(&[_]u16{ 0, 1, 2, 0, 2, 3 }));
    const halved = scaleMatrix(0.5, 0.5);

    const cb = try dev.beginCommandBuffer();
    const pass = try cb.beginRenderPass(.{
        .color = &.{.{ .texture = target, .initial_state = .copy_dst, .final_state = .copy_dst }},
    });
    pass.setPipeline(try canvas.pipelineWith(.{}));
    pass.setBindGroup(0, try canvas.swatch(.rgba8_unorm, white));
    pass.setVertexBuffer(0, vertices, 0);
    pass.setIndexBuffer(indices, .uint16, 0);
    pass.setInlineConstants(&halved);
    pass.setScissor(.{ .x = 0, .y = 0, .width = 8, .height = 16 });
    pass.drawIndexed(.{ .index_count = 6 });
    pass.end();
    try finish(dev, cb);
    const pixels = try readTexels(dev, target, 0);
    defer testing.allocator.free(pixels);

    // Halved, the quad covers pixels 4 to 11 on both axes, and the scissor keeps columns below 8.
    try testing.expectEqual(green, texelAt(pixels, 16, 4, 4));
    try testing.expectEqual(green, texelAt(pixels, 16, 7, 11));
    try testing.expectEqual(black, texelAt(pixels, 16, 8, 4));
    try testing.expectEqual(black, texelAt(pixels, 16, 3, 4));
    try testing.expectEqual(black, texelAt(pixels, 16, 4, 12));
    try expectValidationHeard(dev);
}

fn srgbToLinear(v: f32) f32 {
    return if (v <= 0.04045) v / 12.92 else std.math.pow(f32, (v + 0.055) / 1.055, 2.4);
}

fn linearToSrgb(v: f32) f32 {
    return if (v <= 0.0031308) v * 12.92 else 1.055 * std.math.pow(f32, v, 1.0 / 2.4) - 0.055;
}

test "sRGB decodes when sampled, blends premultiplied in linear light, and encodes when written" {
    const dev = try validated(.{});
    defer dev.deinit();
    const canvas = try Canvas.init(dev);

    const everywhere = quad(-1, -1, 1, 1, white);
    const pixels = try render(dev, .{
        .target = try canvas.target(4, .rgba8_unorm_srgb),
        .render_pipeline = try canvas.pipelineWith(.{ .target = .rgba8_unorm_srgb, .blend = pipeline.BlendState.premultiplied_alpha }),
        .group = try canvas.swatch(.rgba8_unorm_srgb, .{ 188, 188, 188, 128 }),
        .vertices = try canvas.vertices(&everywhere),
    });
    defer testing.allocator.free(pixels);

    // The fragment stage premultiplies the decoded texel; the blend lays it over opaque black.
    const alpha: f32 = 128.0 / 255.0;
    const expected: f32 = linearToSrgb(srgbToLinear(188.0 / 255.0) * alpha) * 255.0;
    const got = texelAt(pixels, 4, 1, 1);
    for (got[0..3]) |channel| try testing.expectApproxEqAbs(expected, @as(f32, @floatFromInt(channel)), 2.0);
    try testing.expectEqual(@as(u8, 255), got[3]);
    try expectValidationHeard(dev);
}

test "a depth attachment clears, and its test decides what draws" {
    const dev = try validated(.{});
    defer dev.deinit();
    const canvas = try Canvas.init(dev);
    const target = try canvas.target(4, .rgba8_unorm);
    const depth = try dev.createTexture(.{
        .label = "probe depth",
        .size = .{ .width = 4, .height = 4 },
        .format = .depth32_float,
        .usage = .{ .depth_stencil = true },
    });
    const render_pipeline = try canvas.pipelineWith(.{ .depth = .{ .format = .depth32_float, .depth_compare = .less } });
    const group = try canvas.swatch(.rgba8_unorm, white);
    const everywhere = quad(-1, -1, 1, 1, red);
    const vertices = try canvas.vertices(&everywhere);

    // The sprite stage writes depth 0: nearer than a clear of 1, and not nearer than a clear of 0.
    for ([_]struct { clear: f32, expected: [4]u8 }{
        .{ .clear = 1.0, .expected = red },
        .{ .clear = 0.0, .expected = black },
    }) |case| {
        const pixels = try render(dev, .{
            .target = target,
            .render_pipeline = render_pipeline,
            .group = group,
            .vertices = vertices,
            .depth = .{ .texture = depth, .load = .{ .clear = .{ .depth_stencil = .{ .depth = case.clear } } } },
        });
        defer testing.allocator.free(pixels);
        try testing.expectEqual(case.expected, texelAt(pixels, 4, 1, 2));
    }
    try expectValidationHeard(dev);
}

test "back faces are culled by Foundry's winding, not by Vulkan's" {
    const dev = try validated(.{});
    defer dev.deinit();
    const canvas = try Canvas.init(dev);
    const target = try canvas.target(16, .rgba8_unorm);
    const group = try canvas.swatch(.rgba8_unorm, white);
    // Left: counter-clockwise with +y up. Right: clockwise.
    const triangles = [_]SpriteVertex{
        corner(-1, -1, 0, 1, blue),  corner(0, -1, 0, 1, blue),  corner(-1, 1, 0, 1, blue),
        corner(0.2, -1, 0, 1, blue), corner(0.2, 1, 0, 1, blue), corner(1, -1, 0, 1, blue),
    };
    const vertices = try canvas.vertices(&triangles);

    for ([_]struct { cull: pipeline.CullMode, right: [4]u8 }{
        .{ .cull = .none, .right = blue },
        .{ .cull = .back, .right = black },
    }) |case| {
        const pixels = try render(dev, .{
            .target = target,
            .render_pipeline = try canvas.pipelineWith(.{ .cull = case.cull }),
            .group = group,
            .vertices = vertices,
        });
        defer testing.allocator.free(pixels);
        // +y is up, so both triangles' interiors sit near the bottom row.
        try testing.expectEqual(blue, texelAt(pixels, 16, 1, 14));
        try testing.expectEqual(case.right, texelAt(pixels, 16, 14, 14));
    }
    try expectValidationHeard(dev);
}

test "a stored target is loaded by a later pass and sampled by another" {
    const dev = try validated(.{});
    defer dev.deinit();
    const canvas = try Canvas.init(dev);
    const source = try canvas.target(4, .rgba8_unorm);

    const cleared = try render(dev, .{ .target = source, .draw = false, .load = .{ .clear = .{ .color = .{ 1, 0, 0, 1 } } } });
    defer testing.allocator.free(cleared);
    try testing.expectEqual(red, texelAt(cleared, 4, 3, 3));
    const loaded = try render(dev, .{ .target = source, .draw = false, .load = .load });
    defer testing.allocator.free(loaded);
    try testing.expectEqualSlices(u8, cleared, loaded);

    const cb = try dev.beginCommandBuffer();
    try cb.textureBarrier(&.{.{ .texture = source, .from = .copy_dst, .to = .shader_read }});
    try finish(dev, cb);
    const everywhere = quad(-1, -1, 1, 1, white);
    const sampled = try render(dev, .{
        .target = try canvas.target(4, .rgba8_unorm),
        .render_pipeline = try canvas.pipelineWith(.{}),
        .group = try canvas.group(source),
        .vertices = try canvas.vertices(&everywhere),
    });
    defer testing.allocator.free(sampled);
    try testing.expectEqual(red, texelAt(sampled, 4, 2, 1));
    try expectValidationHeard(dev);
}

test "a drawing recording that is refused or discarded releases what it used, and nothing sooner" {
    const dev = try validated(.{});
    defer dev.deinit();
    const canvas = try Canvas.init(dev);

    for ([_]bool{ true, false }) |refused| {
        const target = try canvas.target(4, .rgba8_unorm);
        const render_pipeline = try canvas.pipelineWith(.{});
        const group = try canvas.swatch(.rgba8_unorm, white);
        const everywhere = quad(-1, -1, 1, 1, red);
        const vertices = try canvas.vertices(&everywhere);
        const halved = scaleMatrix(0.5, 0.5);

        const cb = try dev.beginCommandBuffer();
        const pass = try cb.beginRenderPass(.{
            .color = &.{.{ .texture = target, .initial_state = .copy_dst, .final_state = .copy_dst }},
        });
        pass.setPipeline(render_pipeline);
        pass.setBindGroup(0, group);
        pass.setVertexBuffer(0, vertices, 0);
        pass.setInlineConstants(&halved);
        pass.draw(.{ .vertex_count = 6 });
        pass.end();

        dev.destroyRenderPipeline(render_pipeline);
        dev.destroyBindGroup(group);
        dev.destroyBuffer(vertices);
        dev.destroyTexture(target);
        try testing.expect(dev.retiredCount() >= 4);

        if (refused) {
            dev.faults.submit = c.VK_ERROR_OUT_OF_DEVICE_MEMORY;
            try testing.expectError(error.OutOfMemory, cb.submit());
        } else {
            cb.discard();
        }
        try testing.expect(dev.retiredCount() >= 4);
        dev.waitIdle();
        try testing.expectEqual(@as(usize, 0), dev.retiredCount());
    }
    try expectValidationHeard(dev);
}

test "a pass that cannot be allocated leaves its recording discardable" {
    var failing = std.testing.FailingAllocator.init(testing.allocator, .{});
    const dev = try Device.initWith(failing.allocator(), .{}, .{ .validation = .required });
    defer dev.deinit();

    const cb = try dev.beginCommandBuffer();
    failing.fail_index = failing.alloc_index;
    try testing.expectError(error.OutOfMemory, cb.beginRenderPass(.{}));
    failing.fail_index = std.math.maxInt(usize);
    cb.discard();
    dev.waitIdle();
    try testing.expectEqual(@as(u64, 0), dev.timeline.submitted);
}

// -- frames (Step 7) ------------------------------------------------------------------

/// The surface read back after frames: out of `present`, into `copy_dst` where `readTexels` wants it.
fn readSurface(dev: *Device) ![]u8 {
    const cb = try dev.beginCommandBuffer();
    try cb.textureBarrier(&.{.{ .texture = dev.surface_texture, .from = .present, .to = .copy_dst }});
    try finish(dev, cb);
    return readTexels(dev, dev.surface_texture, 0);
}

/// One frame as `app.Engine.renderFrame` records it: undefined in, cleared, present out.
fn clearFrame(dev: *Device, color: [4]f32) !command.FrameContext {
    const frame = try dev.beginFrame();
    const cb = try dev.beginCommandBuffer();
    const pass = try cb.beginRenderPass(.{ .color = &.{.{
        .texture = frame.surface_texture,
        .load = .{ .clear = .{ .color = color } },
        .initial_state = .undefined,
        .final_state = .present,
    }} });
    pass.end();
    try cb.submit();
    try dev.endFrame();
    return frame;
}

test "a headless device's frames draw into one surface texture and cycle their slots" {
    const dev = try validated(.{ .surface_size = .{ .width = 8, .height = 6 } });
    defer dev.deinit();
    try testing.expectEqual(format.TextureFormat.bgra8_unorm_srgb, dev.capabilities().surface_format);

    var previous: u64 = 0;
    for (0..5) |i| {
        const frame = try clearFrame(dev, .{ 0, 0, 1, 1 });
        try testing.expectEqual(previous + 1, frame.index);
        previous = frame.index;
        try testing.expectEqual(@as(u32, @intCast(i % 2)), frame.slot);
        try testing.expect(frame.surface_texture.eql(dev.surface_texture));
    }
    dev.waitIdle();
    const pixels = try readSurface(dev);
    defer testing.allocator.free(pixels);
    try testing.expectEqual(@as(usize, 8 * 6 * 4), pixels.len);
    // BGRA: opaque blue.
    try testing.expectEqual([4]u8{ 255, 0, 0, 255 }, texelAt(pixels, 8, 3, 2));
    // The frame loop owns the surface; destroying its handle is refused quietly.
    dev.destroyTexture(dev.surface_texture);
    try testing.expect(dev.textures.contains(dev.surface_texture));
    try expectValidationHeard(dev);
}

test "the headless surface resizes behind the same handle, and the old target waits for its frames" {
    const dev = try validated(.{ .surface_size = .{ .width = 8, .height = 8 } });
    defer dev.deinit();

    _ = try clearFrame(dev, .{ 1, 0, 0, 1 });
    const handle = dev.surface_texture;
    try dev.resizeSurface(.{ .width = 4, .height = 2 });
    try dev.resizeSurface(.{ .width = 0, .height = 0 });
    try testing.expect(handle.eql(dev.surface_texture));
    _ = try clearFrame(dev, .{ 0, 1, 0, 1 });
    dev.waitIdle();
    try testing.expectEqual(@as(usize, 0), dev.retiredCount());

    const pixels = try readSurface(dev);
    defer testing.allocator.free(pixels);
    try testing.expectEqual(@as(usize, 4 * 2 * 4), pixels.len);
    try testing.expectEqual([4]u8{ 0, 255, 0, 255 }, texelAt(pixels, 4, 3, 1));
    try expectValidationHeard(dev);
}

test "a failed acquisition opens no frame, and a frame that fails to close still leaves a marker" {
    const dev = try validated(.{});
    defer dev.deinit();

    dev.faults.begin_frame = error.SurfaceUnavailable;
    try testing.expectError(error.SurfaceUnavailable, dev.beginFrame());
    try testing.expectEqual(@as(u64, 0), dev.frame_index);
    try testing.expect(!dev.in_frame);

    const first = try dev.beginFrame();
    try testing.expectEqual(@as(u64, 1), first.index);
    const cb = try dev.beginCommandBuffer();
    try cb.submit();
    dev.faults.marker = c.VK_ERROR_OUT_OF_DEVICE_MEMORY;
    try testing.expectError(error.OutOfMemory, dev.endFrame());
    try testing.expect(!dev.in_frame);
    // Without a marker of its own, the slot waits for what the frame submitted.
    try testing.expectEqual(dev.timeline.submitted, dev.slot_markers[first.slot]);

    const second = try dev.beginFrame();
    dev.faults.end_frame = error.SurfaceLost;
    try testing.expectError(error.SurfaceLost, dev.endFrame());
    try testing.expectEqual(dev.timeline.submitted, dev.slot_markers[second.slot]);
    dev.waitIdle();
    try expectValidationHeard(dev);
}

test "a device lost as a frame closes is lost for every frame after it" {
    const dev = try validated(.{});
    defer dev.deinit();

    _ = try dev.beginFrame();
    dev.faults.marker = c.VK_ERROR_DEVICE_LOST;
    try testing.expectError(error.DeviceLost, dev.endFrame());
    try testing.expectError(error.DeviceLost, dev.beginFrame());
    try testing.expectError(error.DeviceLost, dev.resizeSurface(.{ .width = 2, .height = 2 }));
    try expectValidationHeard(dev);
}

test "a slot waits for everything submitted before its previous frame closed, uploads included" {
    const dev = try validated(.{});
    defer dev.deinit();

    // Before any frame: a copy whose buffers are destroyed at once and so wait on it.
    const src = try dev.createBuffer(.{ .size = 16, .usage = .{ .copy_src = true }, .memory = .upload });
    const dst = try dev.createBuffer(.{ .size = 16, .usage = .{ .copy_dst = true } });
    const cb = try dev.beginCommandBuffer();
    try cb.copyBufferToBuffer(.{ .src = src, .dst = dst, .size = 16 });
    try cb.submit();
    dev.destroyBuffer(src);
    dev.destroyBuffer(dst);

    _ = try clearFrame(dev, .{ 0, 0, 0, 1 });
    const marker = dev.slot_markers[0];
    try testing.expect(marker > 1);
    _ = try clearFrame(dev, .{ 0, 0, 0, 1 });

    // Slot 0 again: its wait covers the upload, so nothing the upload used is still retired.
    const frame = try dev.beginFrame();
    try testing.expectEqual(@as(u32, 0), frame.slot);
    try testing.expect(dev.timeline.completed >= marker);
    try testing.expectEqual(@as(usize, 0), dev.retiredCount());
    try dev.endFrame();
    try expectValidationHeard(dev);
}

test "a frame that cannot reserve its marker does not open" {
    var failing = std.testing.FailingAllocator.init(testing.allocator, .{});
    const dev = try Device.initWith(failing.allocator(), .{}, .{ .validation = .required });
    defer dev.deinit();

    failing.fail_index = failing.alloc_index;
    try testing.expectError(error.OutOfMemory, dev.beginFrame());
    failing.fail_index = std.math.maxInt(usize);
    try testing.expect(!dev.in_frame);
    try testing.expectEqual(@as(u64, 0), dev.frame_index);
    _ = try clearFrame(dev, .{ 0, 0, 0, 1 });
    dev.waitIdle();
}

// -- M19 Step 4: depth, multisampling and readback, proved by pixels ------------------------
//
// Metal's Step 3 tests on this driver, through the RHI's own readback. Two full-viewport quads
// whose depths cross along one vertical line under reversed-Z: red nearer left of it, blue right
// of it. No whole-draw order produces both halves (`render3d.md` §9).

const crossing_size = 64;

/// Column 32 at 4x: one red sample in four, averaged and rounded, as Metal resolves it.
const resolved_blend = [4]u8{ 64, 0, 191, 255 };

/// Inside column 32, off its centre and off every standard 4x sample position (.125, .375, .625,
/// .875), so no sample ties and draw order never decides. One of column 32's samples is red.
const crossing_px: f32 = 32.3;

/// The sprite stage's matrix, with a depth row: clip z = slope * x + 0.5 - slope * crossing.
fn depthRamp(slope: f32) [64]u8 {
    const crossing = crossing_px / (crossing_size / 2) - 1;
    return @bitCast([16]f32{ 1, 0, slope, 0, 0, 1, 0, 0, 0, 0, 1, 0, 0, 0, 0.5 - slope * crossing, 1 });
}

fn renderCrossing(dev: *Device, canvas: Canvas, samples: u32, red_first: bool) ![]u8 {
    const extent: resource.Extent2D = .{ .width = crossing_size, .height = crossing_size };
    const render_pipeline = try canvas.pipelineWith(.{
        .depth = .{ .format = .depth32_float, .depth_write_enabled = true, .depth_compare = .greater_equal },
        .samples = samples,
    });
    const group = try canvas.swatch(.rgba8_unorm, white);
    const red_quad = try canvas.vertices(&quad(-1, -1, 1, 1, red));
    const blue_quad = try canvas.vertices(&quad(-1, -1, 1, 1, blue));

    const target = try dev.createTexture(.{ .label = "crossing", .size = extent, .format = .rgba8_unorm, .usage = .{ .render_target = true, .copy_src = true } });
    const depth = try dev.createTexture(.{ .label = "crossing depth", .size = extent, .format = .depth32_float, .usage = .{ .depth_stencil = true }, .sample_count = samples });
    const readback = try dev.createBuffer(.{ .size = crossing_size * crossing_size * 4, .usage = .{ .copy_dst = true }, .memory = .readback });

    const clear: command.LoadAction = .{ .clear = .{ .color = .{ 0, 0, 0, 1 } } };
    const color: command.ColorAttachment = if (samples > 1) .{
        .texture = try dev.createTexture(.{ .label = "crossing 4x", .size = extent, .format = .rgba8_unorm, .usage = .{ .render_target = true }, .sample_count = samples }),
        .load = clear,
        .store = .discard,
        .resolve = .{ .texture = target, .final_state = .copy_src },
    } else .{ .texture = target, .load = clear, .final_state = .copy_src };

    const cb = try dev.beginCommandBuffer();
    const pass = try cb.beginRenderPass(.{
        .color = &.{color},
        .depth = .{ .texture = depth, .load = .{ .clear = .{ .depth_stencil = .{ .depth = 0 } } } },
    });
    pass.setPipeline(render_pipeline);
    pass.setBindGroup(0, group);
    const red_draw = .{ red_quad, depthRamp(-0.25) };
    const blue_draw = .{ blue_quad, depthRamp(0.25) };
    for (if (red_first) [2]@TypeOf(red_draw){ red_draw, blue_draw } else [2]@TypeOf(red_draw){ blue_draw, red_draw }) |d| {
        pass.setVertexBuffer(0, d[0], 0);
        pass.setInlineConstants(&d[1]);
        pass.draw(.{ .vertex_count = 6 });
    }
    pass.end();
    try cb.copyTextureToBuffer(.{ .src = target, .size = extent, .dst = readback });
    try finish(dev, cb);
    return testing.allocator.dupe(u8, try dev.mapBuffer(readback));
}

/// Red left of column 32 and blue right of it, exactly, on every row.
fn expectHalves(pixels: []const u8) !void {
    for (0..crossing_size) |y| {
        for (0..32) |x| try testing.expectEqual(red, texelAt(pixels, crossing_size, @intCast(x), @intCast(y)));
        for (33..crossing_size) |x| try testing.expectEqual(blue, texelAt(pixels, crossing_size, @intCast(x), @intCast(y)));
    }
}

test "depth decides visibility, whichever quad is drawn first" {
    const dev = try validated(.{});
    defer dev.deinit();
    const canvas = try Canvas.init(dev);

    const red_first = try renderCrossing(dev, canvas, 1, true);
    defer testing.allocator.free(red_first);
    const blue_first = try renderCrossing(dev, canvas, 1, false);
    defer testing.allocator.free(blue_first);
    try expectHalves(red_first);
    try testing.expectEqualSlices(u8, red_first, blue_first);
    // Column 32's centre is right of the crossing, so single-sampled it is pure blue.
    for (0..crossing_size) |y| try testing.expectEqual(blue, texelAt(red_first, crossing_size, 32, @intCast(y)));
    try expectValidationHeard(dev);
}

test "a 4x draw resolves, and only the crossing column blends" {
    const dev = try validated(.{});
    defer dev.deinit();
    const canvas = try Canvas.init(dev);

    const red_first = try renderCrossing(dev, canvas, 4, true);
    defer testing.allocator.free(red_first);
    const blue_first = try renderCrossing(dev, canvas, 4, false);
    defer testing.allocator.free(blue_first);
    try expectHalves(red_first);
    try testing.expectEqualSlices(u8, red_first, blue_first);
    // One red sample and three blue, averaged and rounded: exactly what Metal's resolve gives.
    for (0..crossing_size) |y| try testing.expectEqual(resolved_blend, texelAt(red_first, crossing_size, 32, @intCast(y)));
    try expectValidationHeard(dev);
}

test "a readback at an offset and a pitch writes its region and nothing else" {
    const dev = try validated(.{});
    defer dev.deinit();

    const width = 8;
    const height = 4;
    const texture = try dev.createTexture(.{
        .label = "pattern",
        .size = .{ .width = width, .height = height },
        .format = .rgba8_unorm,
        .usage = .{ .copy_dst = true, .copy_src = true },
    });
    var pattern: [width * height * 4]u8 = undefined;
    for (0..height) |y| for (0..width) |x| {
        pattern[(y * width + x) * 4 ..][0..4].* = .{ @intCast(x), @intCast(y), @intCast(y * width + x), 0xA5 };
    };
    const staging = try dev.createBuffer(.{ .size = pattern.len, .usage = .{ .copy_src = true }, .memory = .upload });
    try fill(dev, staging, &pattern);

    // Rows 16 bytes of texels and 8 of padding, starting 12 bytes in.
    const offset = 12;
    const pitch = 24;
    const readback = try dev.createBuffer(.{ .size = 64, .usage = .{ .copy_dst = true }, .memory = .readback });
    try fill(dev, readback, &(@as([64]u8, @splat(0xEE))));

    const cb = try dev.beginCommandBuffer();
    try cb.textureBarrier(&.{.{ .texture = texture, .from = .undefined, .to = .copy_dst }});
    try cb.copyBufferToTexture(.{ .src = staging, .dst = texture, .size = .{ .width = width, .height = height } });
    try cb.textureBarrier(&.{.{ .texture = texture, .from = .copy_dst, .to = .copy_src }});
    try cb.copyTextureToBuffer(.{
        .src = texture,
        .src_origin = .{ .x = 2, .y = 1 },
        .size = .{ .width = 4, .height = 2 },
        .dst = readback,
        .dst_offset = offset,
        .dst_bytes_per_row = pitch,
    });
    try finish(dev, cb);

    const got = try dev.mapBuffer(readback);
    for (got, 0..) |byte, i| {
        const in_region = i >= offset and i < offset + pitch * 2 and (i - offset) % pitch < 16;
        if (!in_region) {
            try testing.expectEqual(@as(u8, 0xEE), byte);
            continue;
        }
        const x = 2 + ((i - offset) % pitch) / 4;
        const y = 1 + (i - offset) / pitch;
        const expected = [4]u8{ @intCast(x), @intCast(y), @intCast(y * width + x), 0xA5 };
        try testing.expectEqual(expected[(i - offset) % 4], byte);
    }
    try expectValidationHeard(dev);
}

// -- M20: which level a sampler reads, and what a format's bytes mean, proved by pixels -----
//
// Metal's two tests, drawn with the sprite stages. A 64×64 texture whose seven levels are each a
// different solid colour is drawn as a quad covering 64, 32 and 16 pixels of a 64×64 target, so
// the level of detail is exactly 0, 1 and 2 and the colour read back names the level; then one
// byte is sampled as `rgba8_unorm` and as `rgba8_unorm_srgb`. The expected values are Metal's.

const sampled_size = 64;

/// Level `i`'s colour. Seven levels take a 64×64 texture down to 1×1.
const level_colors = [7][4]u8{
    .{ 255, 0, 0, 255 },   .{ 0, 255, 0, 255 },   .{ 0, 0, 255, 255 },     .{ 255, 255, 0, 255 },
    .{ 0, 255, 255, 255 }, .{ 255, 0, 255, 255 }, .{ 255, 255, 255, 255 },
};

/// A texture of `size`, every level filled with `colors[level]`, left readable by a shader.
fn solidLevels(dev: *Device, texture_format: format.TextureFormat, size: u32, colors: []const [4]u8) !resource.TextureHandle {
    const base: resource.Extent2D = .{ .width = size, .height = size };
    const texture = try dev.createTexture(.{
        .label = "levels",
        .size = base,
        .format = texture_format,
        .usage = .{ .sampled = true, .copy_dst = true },
        .mip_levels = @intCast(colors.len),
    });

    var total: u64 = 0;
    for (0..colors.len) |level| {
        const e = base.mipLevel(@intCast(level));
        total += @as(u64, e.width) * e.height * 4;
    }
    const staging = try dev.createBuffer(.{ .label = "levels staging", .size = total, .usage = .{ .copy_src = true }, .memory = .upload });
    defer dev.destroyBuffer(staging);
    const bytes = try dev.mapBuffer(staging);
    var at: usize = 0;
    for (colors, 0..) |color, level| {
        const e = base.mipLevel(@intCast(level));
        for (0..e.width * e.height) |_| {
            bytes[at..][0..4].* = color;
            at += 4;
        }
    }
    dev.unmapBuffer(staging);

    const cb = try dev.beginCommandBuffer();
    try cb.textureBarrier(&.{.{ .texture = texture, .from = .undefined, .to = .copy_dst }});
    var offset: u64 = 0;
    for (0..colors.len) |level| {
        const e = base.mipLevel(@intCast(level));
        try cb.copyBufferToTexture(.{ .src = staging, .src_offset = offset, .dst = texture, .dst_mip_level = @intCast(level), .size = e });
        offset += @as(u64, e.width) * e.height * 4;
    }
    try cb.textureBarrier(&.{.{ .texture = texture, .from = .copy_dst, .to = .shader_read }});
    try finish(dev, cb);
    return texture;
}

/// `texture` drawn through the canvas's nearest sampler as a centred quad `scale` of the
/// target's width, at `samples` per pixel, over opaque black; the target read back. The caller frees.
fn renderSampled(dev: *Device, canvas: Canvas, texture: resource.TextureHandle, scale: f32, samples: u32) ![]u8 {
    const extent: resource.Extent2D = .{ .width = sampled_size, .height = sampled_size };
    const render_pipeline = try canvas.pipelineWith(.{ .samples = samples });
    const group = try canvas.group(texture);
    const whole = try canvas.vertices(&quad(-1, -1, 1, 1, white));

    const target = try dev.createTexture(.{ .label = "sampled", .size = extent, .format = .rgba8_unorm, .usage = .{ .render_target = true, .copy_src = true } });
    const readback = try dev.createBuffer(.{ .size = sampled_size * sampled_size * 4, .usage = .{ .copy_dst = true }, .memory = .readback });

    const clear: command.LoadAction = .{ .clear = .{ .color = .{ 0, 0, 0, 1 } } };
    const color: command.ColorAttachment = if (samples > 1) .{
        .texture = try dev.createTexture(.{ .label = "sampled 4x", .size = extent, .format = .rgba8_unorm, .usage = .{ .render_target = true }, .sample_count = samples }),
        .load = clear,
        .store = .discard,
        .resolve = .{ .texture = target, .final_state = .copy_src },
    } else .{ .texture = target, .load = clear, .final_state = .copy_src };

    const cb = try dev.beginCommandBuffer();
    const pass = try cb.beginRenderPass(.{ .color = &.{color} });
    pass.setPipeline(render_pipeline);
    pass.setBindGroup(0, group);
    pass.setVertexBuffer(0, whole, 0);
    const constants = scaleMatrix(scale, scale);
    pass.setInlineConstants(&constants);
    pass.draw(.{ .vertex_count = 6 });
    pass.end();
    try cb.copyTextureToBuffer(.{ .src = target, .size = extent, .dst = readback });
    try finish(dev, cb);
    return testing.allocator.dupe(u8, try dev.mapBuffer(readback));
}

/// Drawn at 1:1, 1:2 and 1:4, every covered pixel is level 0's, 1's and 2's colour, and every
/// uncovered one is the clear colour.
fn expectLevelsSelected(samples: u32) !void {
    const dev = try validated(.{});
    defer dev.deinit();
    const canvas = try Canvas.init(dev);
    const texture = try solidLevels(dev, .rgba8_unorm, sampled_size, &level_colors);

    for ([_]f32{ 1, 0.5, 0.25 }, 0..) |scale, level| {
        const pixels = try renderSampled(dev, canvas, texture, scale, samples);
        defer testing.allocator.free(pixels);
        const covered: u32 = @intFromFloat(sampled_size * scale);
        const lo = (sampled_size - covered) / 2;
        for (0..sampled_size) |y| for (0..sampled_size) |x| {
            const inside = x >= lo and x < lo + covered and y >= lo and y < lo + covered;
            const expected = if (inside) level_colors[level] else black;
            try testing.expectEqual(expected, texelAt(pixels, sampled_size, @intCast(x), @intCast(y)));
        };
    }
    try expectValidationHeard(dev);
}

test "a minified draw reads the mip level its size selects" {
    try expectLevelsSelected(1);
}

test "a minified draw reads the same levels at 4x" {
    try expectLevelsSelected(4);
}

/// As Metal's test: 188 in a linear format, and 188 decoded from sRGB, which is 128.2 of 255.
const encoded_byte: u8 = 188;
const decoded_byte: u8 = 128;

fn expectColorSpaces(samples: u32) !void {
    const dev = try validated(.{});
    defer dev.deinit();
    const canvas = try Canvas.init(dev);

    const texel = [4]u8{ encoded_byte, encoded_byte, encoded_byte, 255 };
    for ([_]format.TextureFormat{ .rgba8_unorm, .rgba8_unorm_srgb }) |texture_format| {
        const texture = try solidLevels(dev, texture_format, 4, &.{texel});
        const pixels = try renderSampled(dev, canvas, texture, 1, samples);
        defer testing.allocator.free(pixels);
        const expected: u8 = if (texture_format.isSrgb()) decoded_byte else encoded_byte;
        for (0..sampled_size) |y| for (0..sampled_size) |x| {
            const got = texelAt(pixels, sampled_size, @intCast(x), @intCast(y));
            for (got[0..3]) |channel| try testing.expectEqual(expected, channel);
            try testing.expectEqual(@as(u8, 255), got[3]);
        };
    }
    try expectValidationHeard(dev);
}

test "the same bytes read back as themselves in a linear format and decoded in an sRGB one" {
    try expectColorSpaces(1);
}

test "the same bytes read back as themselves and decoded at 4x too" {
    try expectColorSpaces(4);
}

test "multisampling misuse is refused at creation, as on null" {
    const dev = try validated(.{});
    defer dev.deinit();

    const base: resource.TextureDesc = .{
        .label = "multisampled",
        .size = .{ .width = 16, .height = 16 },
        .format = .rgba8_unorm,
        .usage = .{ .render_target = true },
        .sample_count = 4,
    };
    dev.destroyTexture(try dev.createTexture(base));

    var two = base;
    two.sample_count = 2;
    var mipped = base;
    mipped.mip_levels = 2;
    var sampled = base;
    sampled.usage.sampled = true;
    var copied = base;
    copied.usage.copy_src = true;
    var unattached = base;
    unattached.usage = .{ .copy_dst = true };
    for ([_]resource.TextureDesc{ two, mipped, sampled, copied, unattached }) |desc| {
        try testing.expectError(error.InvalidDescriptor, dev.createTexture(desc));
    }

    const canvas = try Canvas.init(dev);
    try testing.expectError(error.InvalidDescriptor, canvas.pipelineWith(.{ .samples = 3 }));
    try expectValidationHeard(dev);
}
