//! Foundry `asset` — layer L2. Bytes on disk become things the engine can use.
//!
//! Depends on `core`, `data`, `platform` and `anim`, the last for `Rigs` alone (ADR-0071) — the
//! module with both a filesystem and the content model, which is what makes it the seam between
//! them. **`data` cannot open a file and `render2d` should not, so opening files on content's
//! behalf is this module's job and nobody else's.**
//!
//! Everything is addressed by `ContentId` and nothing by path (ADR-0021). `Registry.acquire`
//! is the only entry point, and there is no way to ask what is at a path — a record found by
//! ID may say where its own bytes live, and that is location rather than identity.
//!
//! The split with `render2d` is that this module owns nothing on the GPU. It decodes an
//! `Image` in ordinary memory and holds a loader's product as one opaque word; the renderer
//! turns an image into a texture and owns it from there (`docs/design/render2d.md` §8).
//! The same split holds for 3D: `Mesh` is a validated borrowed view of CPU bytes, and
//! `render3d` will copy those bytes into residency (`docs/design/render3d.md` §5).
//!
//! Everything here parses input from files, which means input from mods, which means
//! **untrusted input**: validated and refused, never asserted (CLAUDE.md §5).
//!
//! Design: `docs/design/assets.md`.

const std = @import("std");
const data = @import("data");

pub const image = @import("image.zig");
pub const skeleton = @import("skeleton.zig");
pub const animation = @import("animation.zig");
pub const Skeleton = skeleton.Skeleton;
pub const Animation = animation.Animation;
pub const skeletonLoader = skeleton.skeletonLoader;
pub const animationLoader = animation.animationLoader;
/// `foundry:animation_set`, what a clip means (ADR-0071). Here for `tilemap`'s reason.
pub const animation_set = @import("animation_set.zig");
/// `foundry:animation_machine`, what a figure does with its clips (ADR-0072).
pub const animation_machine = @import("animation_machine.zig");
/// Rigs built from those sets, below any renderer, so that a tick can use one.
pub const rigs = @import("rigs.zig");
pub const MachineHandle = rigs.MachineHandle;
pub const RigHandle = rigs.RigHandle;
pub const Rigs = rigs.Rigs;
pub const collision_mesh = @import("collision_mesh.zig");
pub const CollisionMesh = collision_mesh.CollisionMesh;
pub const collisionMeshLoader = collision_mesh.collisionMeshLoader;
/// `foundry:collision_hull`, a hull's points (ADR-0078, M38).
pub const collision_hull = @import("collision_hull.zig");
pub const CollisionHull = collision_hull.CollisionHull;
pub const collisionHullLoader = collision_hull.collisionHullLoader;
pub const mesh = @import("mesh.zig");
pub const mesh_file = @import("mesh_file.zig");
pub const mips = @import("mips.zig");
/// A texture's decode, shared by both renderers' split loaders (M27).
pub const texture_decode = @import("texture_decode.zig");
pub const png = @import("png.zig");
pub const registry = @import("registry.zig");
pub const schemas = @import("schemas.zig");
pub const script = @import("script.zig");
pub const sound = @import("sound.zig");
pub const tilegrid = @import("tilegrid.zig");
pub const tilemap = @import("tilemap.zig");
/// `foundry:ui_theme`, the record type a game's look is (ADR-0041). Here for `tilemap`'s
/// reason: `fpack` checks it without a renderer.
pub const ui_theme = @import("ui_theme.zig");
/// `foundry:ui_layout`, where a game screen's widgets go (ADR-0096). Here for `ui_theme`'s
/// reason: `fpack` checks a layout, and `ui` has no `data`.
pub const ui_layout = @import("ui_layout.zig");
/// `foundry:particle_emitter`, an effect as content (ADR-0064). Here for `ui_theme`'s reason:
/// `fpack` checks it with no renderer, and `particles` at L1 holds no schema.
pub const light = @import("light.zig");
/// `foundry:environment` and its prefilter (ADR-0083). Here for `light`'s reason.
pub const environment = @import("environment.zig");
/// `foundry:tone` and `foundry:color_grade` (ADR-0093). Here for `light`'s reason.
pub const tone = @import("tone.zig");
/// `foundry:color_lut`, its `.cube` parser, `.flut` format and loader (ADR-0093).
pub const color_lut = @import("color_lut.zig");
/// `foundry:font`, its `.ffnt` format and loader (ADR-0094).
pub const font = @import("font.zig");
/// The TrueType reader `author` compiles a `.ttf` with (ADR-0094).
pub const sfnt = @import("sfnt.zig");
/// Glyph coverage by exact area, unhinted (ADR-0094).
pub const raster = @import("raster.zig");
/// Small TrueType files written in memory, for tests here and in `author`.
pub const sfnt_fixture = @import("sfnt_fixture.zig");
/// Real fonts for other modules' tests: embedded only where a test names one.
pub const test_fonts = struct {
    pub const go_regular = @embedFile("testdata/fonts/Go-Regular.ttf");
};
pub const particle_emitter = @import("particle_emitter.zig");
pub const ParticleEmitter = particle_emitter.ParticleEmitter;
/// Ogg, the container a Vorbis file is (ADR-0065).
pub const ogg = @import("ogg.zig");
/// Vorbis I, the codec inside it (ADR-0065).
pub const vorbis = @import("vorbis.zig");
/// MikkTSpace tangents, a Zig port of the reference (ADR-0086).
pub const tangents = @import("tangents.zig");
/// `foundry:music_playlist` and `foundry:music_stinger`, a soundtrack as content (ADR-0066).
/// Here for `particle_emitter`'s reason: `fpack` checks them with no mixer.
pub const music = @import("music.zig");
/// `foundry:audio_bus`, the effect records, `foundry:audio_attenuation` and how a sound is
/// mixed (ADR-0067, ADR-0068). Here for the same reason.
pub const mix = @import("mix.zig");
/// `foundry:nav_mesh`, the recipe for a navigation mesh built at load (ADR-0069). Here for
/// the same reason: `fpack` checks it with no `nav` linked.
pub const nav_mesh = @import("nav_mesh.zig");
pub const wav = @import("wav.zig");

pub const Image = image.Image;
pub const DecodeError = png.DecodeError;
pub const Limits = png.Limits;

pub const ColorSpace = mips.ColorSpace;
pub const MipChain = mips.Chain;

pub const Mesh = mesh.Mesh;
pub const MeshAabb = mesh.Aabb;
pub const MeshBuilder = mesh.Builder;
pub const MeshBuilderLimits = mesh.BuilderLimits;
pub const OwnedMesh = mesh.OwnedMesh;
pub const MeshError = mesh.Error;
pub const MeshIndexFormat = mesh.IndexFormat;
pub const MeshSemantic = mesh.Semantic;
pub const MeshStream = mesh.Stream;
pub const Submesh = mesh.Submesh;
pub const MeshVertexFormat = mesh.VertexFormat;
pub const MeshFileLimits = mesh_file.Limits;
pub const MeshFileReadError = mesh_file.ReadError;
pub const MeshFileView = mesh_file.View;

pub const Sound = sound.Sound;
/// Prefixed, because `png` already owns the unqualified names at this level. The two are
/// deliberately separate sets: a corrupt image and a corrupt sound have nothing in common
/// but the sentence they produce.
pub const SoundDecodeError = wav.DecodeError;
pub const SoundLimits = wav.Limits;

pub const AcquireError = registry.AcquireError;
pub const Asset = registry.Asset;
pub const AssetHandle = registry.AssetHandle;
pub const LoadError = registry.LoadError;
pub const Loader = registry.Loader;
pub const Payload = registry.Payload;
pub const Registry = registry.Registry;
pub const AssetInfo = registry.Registry.AssetInfo;
/// Two-phase loading (ADR-0062): a loader's optional split, what its decode hands its
/// finish, the budget a finish charges, and what a request's entry is doing.
pub const Split = registry.Split;
pub const AfterFinish = registry.AfterFinish;
pub const Decoded = registry.Decoded;
pub const adoptDecoded = registry.adoptDecoded;
pub const Budget = registry.Budget;
pub const State = registry.State;
pub const PumpBudget = registry.PumpBudget;
pub const PumpStats = registry.PumpStats;

pub const ScriptSource = script.Source;
pub const ScriptSourceLoader = script.SourceLoader;

pub const TileGrid = tilegrid.TileGrid;
/// The loader for `foundry:tilegrid`. Registered by whoever wants grids (I6); it needs no
/// renderer, because a grid of tile ids is not a GPU object.
pub const tilegridLoader = tilegrid.tilegridLoader;

/// One merged content record, as a loader is handed it.
///
/// Re-exported because `render2d` is granted `asset` and not `data` (ADR-0007), and a
/// module that registers a loader has to be able to name what its `load` receives.
pub const Record = data.store.Record;

/// The merged content store a registry reads records from.
///
/// Re-exported for the same reason and one step further: `Registry.init` takes one, so
/// without this a module granted `asset` and not `data` cannot name a parameter of this
/// module's own public constructor.
pub const Store = data.store.Store;

/// A record's packed fields, and a list field's elements, read in place.
///
/// Re-exported for `Record`'s reason: `render3d` reads `foundry:model` and
/// `foundry:material` records (`meshes.md` §8) and is granted `asset`, not `data`.
pub const RecordFields = data.fpk.Fields;
pub const RecordList = data.fpk.List;

test {
    _ = skeleton;
    _ = animation;
    _ = animation_set;
    _ = rigs;
    _ = animation_machine;
    _ = @import("animation_asset_tests.zig");
    _ = collision_mesh;
    _ = collision_hull;
    _ = image;
    _ = mesh;
    _ = mesh_file;
    _ = mips;
    _ = png;
    _ = registry;
    _ = schemas;
    _ = script;
    _ = sound;
    _ = tilegrid;
    _ = texture_decode;
    _ = tilemap;
    _ = ui_theme;
    _ = ui_layout;
    _ = particle_emitter;
    _ = light;
    _ = environment;
    _ = tone;
    _ = color_lut;
    _ = font;
    _ = sfnt;
    _ = raster;
    _ = ogg;
    _ = vorbis;
    _ = tangents;
    _ = music;
    _ = mix;
    _ = nav_mesh;
    _ = wav;
}
