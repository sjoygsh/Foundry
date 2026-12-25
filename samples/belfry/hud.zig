//! What a player sees over the game: the goal, the weights on the hoist, what the thing in reach
//! does, the tide's warning and the saving mark. The layout is content (`belfry:layouts.hud`), and
//! this binds its words and says which of them show.
const std = @import("std");
const kit = @import("kit.zig");
const Env = kit.Env;

const Allocator = std.mem.Allocator;

/// What the use key would do now.
pub const Prompt = union(enum) {
    /// The weight's own `name`: a string key, which a mod's weight brings its own of.
    take: []const u8,
    put_down,
    fit,
    ladder,
    lift,
    rope,
    push,
    /// The one the drop key does: let go of a ladder, a ledge or the block.
    let_go,
};

pub const Tide = union(enum) {
    calm,
    /// Whole seconds until the next stage.
    soon: u32,
    rising,
    /// Over the keeper's head.
    deep,
};

/// What a frame shows, from the host.
pub const Hud = struct {
    fitted: u32 = 0,
    weights: u32 = 3,
    /// The goal's second line, for the first seconds of a game.
    show_goal: bool = false,
    prompt: ?Prompt = null,
    tide: Tide = .calm,
};

/// `use`, `drop` and `pause` are the keys' names on the device in use (`controls.actionLabel`).
pub const Keys = struct { use: []const u8 = "", drop: []const u8 = "", pause: []const u8 = "" };

pub fn describe(env: *const Env, hud: Hud, keys: Keys, saving: bool) Allocator.Error!void {
    var s = try env.open(.hud) orelse return;
    const t = env.t;
    const left = hud.weights -| hud.fitted;
    try s.text("count", try t.with("hud.count", &.{ .int("fitted", hud.fitted), .int("total", hud.weights) }));
    try s.text("count_words", try countWords(env, hud));
    try s.text("goal", if (left == 0) try t.word("hud.goal_rope") else try t.with("hud.goal", &.{.int("left", left)}));
    s.visible("goal_detail", hud.show_goal and left != 0);
    s.visible("tide", hud.tide != .calm);
    switch (hud.tide) {
        .calm => {},
        .soon => |seconds| try s.text("tide", try t.with("hud.tide_soon", &.{.int("seconds", seconds)})),
        .rising => try s.text("tide", try t.word("hud.tide_rising")),
        .deep => try s.text("tide", try t.word("hud.tide_deep")),
    }
    try s.text("way_out", try t.with("hud.way_out", &.{.string("key", keys.pause)}));
    s.visible("prompt", hud.prompt != null);
    if (hud.prompt) |prompt| {
        try s.text("prompt_key", if (prompt == .let_go) keys.drop else keys.use);
        try s.text("prompt_words", switch (prompt) {
            .take => |weight| try t.with("prompt.take", &.{.string("thing", try t.word(weight))}),
            inline else => |_, tag| try t.word("prompt." ++ @tagName(tag)),
        });
    }
    s.visible("saving", saving);
    try env.run(.hud, &s, null);
}

/// "1 of 3 weights on the hoist", which the pause screen says too.
pub fn countWords(env: *const Env, hud: Hud) Allocator.Error![]const u8 {
    return env.t.with("hud.count_words", &.{ .int("fitted", hud.fitted), .int("total", hud.weights) });
}
