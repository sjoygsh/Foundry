//! What v10's input writes and outputs take and answer (`docs/design/public-api-v10.md` §11), exactly
//! as `foundry.h` states them.

const core = @import("core");

/// `FoundryBindingChange`.
pub const BindingChange = extern struct {
    size: u32 = @sizeOf(BindingChange),
    /// `FOUNDRY_BINDINGS_*`.
    saved: i32 = bindings_unchanged,
    conflict: core.ContentId = .none,
};

pub const bindings_unchanged: i32 = 0;
pub const bindings_saved: i32 = 1;
pub const bindings_this_run: i32 = 2;

/// `FOUNDRY_AUDIO_OUTPUT_DEFAULT`.
pub const output_default: u32 = 0xFFFF_FFFF;
