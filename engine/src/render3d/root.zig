//! Foundry `render3d` — layer L3. GPU residency and the first 3D drawing boundary.
//!
//! Games submit meshes, rigid cameras and world transforms here; backend objects remain
//! below the RHI. CPU mesh bytes remain in `asset` (ADR-0053).
//!
//! Design: `docs/design/render3d.md` §6 and ADR-0054.

pub const camera = @import("camera.zig");
/// A small picture of a frame (`second3d.md` §8).
pub const capture = @import("capture.zig");
pub const content = @import("content.zig");
pub const frustum = @import("frustum.zig");
pub const geometry = @import("geometry.zig");
pub const instances = @import("instances.zig");
pub const loader = @import("loader.zig");
pub const particles = @import("particles.zig");
pub const lighting = @import("lighting.zig");
/// The tone pass's CPU references (`tone.md`, ADR-0092, ADR-0093).
pub const tone = @import("tone.zig");
pub const exposure = @import("exposure.zig");
pub const Exposure = exposure.Exposure;
pub const Measurement = tone.Measurement;
pub const renderer = @import("renderer.zig");
pub const shadow_atlas = @import("shadow_atlas.zig");
pub const uploads = @import("uploads.zig");

pub const Camera = camera.Camera;
pub const AlphaMode = renderer.AlphaMode;
pub const Capture = capture.Capture;
pub const CapturedPicture = capture.Picture;
pub const NoPicture = capture.NoPicture;
pub const Config = renderer.Config;
pub const Content = content.Content;
pub const ContentLimits = content.Limits;
pub const ModelState = content.ModelState;
pub const EnvironmentHandle = renderer.EnvironmentHandle;
pub const ToneHandle = renderer.ToneHandle;
pub const ToneDesc = renderer.ToneDesc;
pub const EnvironmentState = content.EnvironmentState;
pub const EnvironmentLight = lighting.EnvironmentLight;
pub const Error = renderer.Error;
pub const Extent2D = renderer.Extent2D;
pub const Filter = renderer.Filter;
pub const FrameView = renderer.FrameView;
pub const Geometry = geometry.Geometry;
pub const InstanceHandle = instances.InstanceHandle;
pub const MaterialSource = instances.MaterialSource;
pub const Instances = instances.Instances;
pub const InstanceLightHandle = instances.LightHandle;
pub const InstancesLimits = instances.Limits;
pub const Light = lighting.Light;
pub const max_lights = lighting.max_lights;
pub const MaterialDesc = renderer.MaterialDesc;
pub const MaterialHandle = renderer.MaterialHandle;
pub const MaterialFields = renderer.MaterialFields;
pub const MeshDraw = renderer.MeshDraw;
pub const MeshHandle = renderer.MeshHandle;
pub const ModelDraw = content.ModelDraw;
pub const ModelHandle = content.ModelHandle;
pub const Particles = particles.Particles;
pub const ParticleEmitterHandle = particles.EmitterHandle;
pub const ParticlesLimits = particles.Limits;
pub const meshLoader = loader.meshLoader;
pub const meshOf = loader.meshOf;
pub const Renderer = renderer.Renderer;
pub const ShaderStage = renderer.ShaderStage;
pub const ShadingModel = renderer.ShadingModel;
pub const ShadingVariants = renderer.ShadingVariants;
pub const SlotOverride = content.SlotOverride;
pub const RuntimeMaterial = content.RuntimeMaterial;
pub const TextureRef = content.TextureRef;
pub const Stats = renderer.Stats;
pub const StreamSet = renderer.StreamSet;
pub const TextureHandle = renderer.TextureHandle;
pub const TextureOptions = renderer.TextureOptions;
pub const TextureRegion = renderer.TextureRegion;
pub const textureLoader = loader.textureLoader;
pub const textureOf = loader.textureOf;
pub const UploadHandle = uploads.UploadHandle;
pub const UploadLimits = uploads.Limits;
pub const UploadResult = uploads.Result;
pub const Uploads = uploads.Uploads;
pub const UploadState = uploads.State;
pub const Wrap = renderer.Wrap;
pub const unlit_id = renderer.unlit_id;
pub const lit_id = renderer.lit_id;
pub const particle_id = renderer.particle_id;
pub const ShadingFeatures = renderer.ShadingFeatures;

test {
    _ = camera;
    _ = capture;
    _ = content;
    _ = frustum;
    _ = geometry;
    _ = instances;
    _ = loader;
    _ = particles;
    _ = lighting;
    _ = tone;
    _ = exposure;
    _ = renderer;
    _ = shadow_atlas;
    _ = uploads;
}
