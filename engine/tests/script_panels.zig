//! M49 Step 9's exit (`docs/design/lua-3d.md` §16): a script's layout runs in two languages, and a
//! rebinding is saved only with the grant. And that what it switched is put back, and what it opened
//! or acquired is closed, however it ends.

const std = @import("std");
const abi = @import("abi");
const app = @import("app");
const core = @import("core");
const mod = @import("mod");
const platform = @import("platform");
const script = @import("script");
const whole = @import("script_whole.zig");

const testing = std.testing;
const gpa = testing.allocator;
const id = core.ContentId.fromString;
const Scripted = whole.Scripted;

/// Everything a host can give but the player's own file.
const no_bindings: abi.PolicySource = .{ .of = &struct {
    fn of(_: ?*anyopaque, _: core.ContentId) abi.Policy {
        var policy: abi.Policy = .{ .grants = .initFull() };
        policy.grants.remove(.bindings);
        return policy;
    }
}.of };

fn faultedWith(s: *Scripted, want: []const u8) !void {
    const said = std.mem.sliceTo(&s.slot.message_buf, 0);
    testing.expect(s.slot.status == .faulted and std.mem.indexOf(u8, said, want) != null) catch |err| {
        std.debug.print("{t}: {s}\n", .{ s.slot.status, said });
        return err;
    };
}

test "a script's layout runs in two languages, and its words are the player's" {
    var s: Scripted = undefined;
    try s.init(
        \\local function lamps(n) return assert(foundry.string_format("demo:words", "lamps", { n = n })) end
        \\return { state_version = 1, init = function() return {} end, update = function() end,
        \\frame = function(state, frame, own, view)
        \\    view.n = (view.n or 0) + 1
        \\    view.panel = view.panel or assert(foundry.ui_screen_open("demo:layouts.panel"))
        \\    local panel = view.panel
        \\    assert(foundry.ui_screen_begin(panel))
        \\    foundry.ui_screen_text(panel, "title", nil, lamps(view.n))
        \\    foundry.ui_screen_value(panel, "bright", nil, 0.5)
        \\    foundry.ui_screen_checked(panel, "loud", nil, true)
        \\    foundry.ui_screen_choice(panel, "hue", nil, { "A", "B", "AA" }, 1)
        \\    foundry.ui_screen_field(panel, "who", nil, "AB", 8)
        \\    foundry.ui_screen_value(panel, "done", nil, 0.25)
        \\    foundry.ui_screen_count(panel, "rows", 2)
        \\    for i = 0, 1 do foundry.ui_screen_text(panel, "row", i, "B") end
        \\    assert(foundry.ui_screen_run(panel))
        \\    local report = foundry.ui_screen_report(panel)
        \\    assert(report.missing == 0 and report.unused == 0)
        \\    assert(foundry.ui_screen_clicked(panel, "more") == false and foundry.ui_screen_changed(panel, "bright").changed == false)
        \\    assert(foundry.ui_screen_field_text(panel, "who", nil) == "AB")
        \\    local none, why = foundry.ui_screen_item(panel, "row")
        \\    assert(none == nil and why == "not_found")
        \\
        \\    local more = foundry.string_format("demo:words", "more")
        \\    if view.n == 1 then
        \\        assert(foundry.locale_current() == "en" and more == "More" and lamps(1) == "A" and lamps(5) == "AA")
        \\        none, why = foundry.string_format("demo:words", "nothing")
        \\        assert(none == nil and why == "not_found")
        \\        local tags, cursor = "", nil
        \\        while true do
        \\            local language, next = foundry.locale_next(cursor)
        \\            if not language then assert(next == "end") break end
        \\            tags, cursor = tags .. language.tag .. (language.chosen and "* " or " "), next
        \\        end
        \\        assert(tags == "en* ka ")
        \\        assert(foundry.locale_choose("ka"))
        \\        assert(select(2, foundry.locale_choose("xx")) == "not_found")
        \\    elseif view.n == 3 then
        \\        assert(foundry.locale_current() == "ka" and more == "აბა")
        \\        error("both")
        \\    end
        \\end }
    , whole.generous);
    defer s.deinit();
    try s.run(2);
    try testing.expectEqual(@as(u64, 1), s.used(.screens));
    try s.w.frame();
    try faultedWith(&s, "both");
    try s.w.frame();
    try s.expectNothing();
}

test "a rebinding is saved only with the grant, and what is in its way is named" {
    inline for (.{ whole.generous, no_bindings }, .{ true, false }) |policy, granted| {
        var s: Scripted = undefined;
        try s.init("local granted = " ++ (if (granted) "true" else "false") ++
            \\
            \\return { state_version = 1, init = function() return {} end, update = function() end,
            \\frame = function(state, frame, own, view)
            \\    if view.done then return end
            \\    view.done = true
            \\    local none, why, change = foundry.input_binding_set("demo:action.use", { { source = "key.space" } })
            \\    if not granted then
            \\        assert(none == nil and why == "refused" and change == nil)
            \\        assert(select(2, foundry.input_binding_clear("demo:action.use")) == "refused")
            \\        return
            \\    end
            \\    assert(none == nil and why == "already_exists" and change.conflict == foundry.id_from_string("demo:action.jump"))
            \\    change = foundry.input_binding_set("demo:action.use", { { source = "key.k" } })
            \\    assert(change.saved == "saved" and change.conflict == nil)
            \\    assert(foundry.input_binding_set("demo:action.use", { { source = "key.k" } }).saved == "unchanged")
            \\end }
        , policy);
        defer s.deinit();
        try s.run(2);
        const os = s.w.engine.os;
        const root = try os.userDataDirAlloc(gpa);
        defer gpa.free(root);
        const path = try platform.os.joinPath(gpa, &.{ root, app.input_bindings.leaf });
        defer gpa.free(path);
        const bytes: ?[]u8 = os.readFile(gpa, path, 1 << 20) catch null;
        defer if (bytes) |b| gpa.free(b);
        try testing.expectEqual(granted, bytes != null);
        if (bytes) |b| try testing.expect(std.mem.indexOf(u8, b, "key.k") != null);

        // The player's, so it stays when the script has gone.
        try s.edit("return { state_version = 1, init = function() end, update = function() end }");
        try s.run(2);
        try s.expectNothing();
        const bindings = s.w.engine.inputMap().action(id("demo:action.use")).?.bindings();
        var name: [@import("input").source.max_name]u8 = undefined;
        try testing.expectEqualStrings(if (granted) "key.k" else "key.e", bindings[0].source.name(&name));
    }
}

test "a context and a rumble go back as they were, whichever way a script ends" {
    inline for (.{ "", "if step.tick == 3 then error('done') end" }) |end| {
        var s: Scripted = undefined;
        try s.init(
            \\return { state_version = 1, init = function() return {} end,
            \\setup = function(state, own)
            \\    assert(foundry.input_context_set("demo:context.play", true))
            \\    assert(foundry.input_context_set("demo:context.play", false))
            \\    assert(foundry.input_context_set("demo:context.play", true))
            \\    assert(foundry.input_context_set("demo:context.play", false))
            \\    assert(foundry.input_context_set("demo:context.menu", true))
            \\    assert(foundry.input_context_set("demo:context.menu", true))
            \\    local none, why = foundry.input_rumble(0, 0.5, 0.5, 5000)
            \\    if none then own.pad = true else assert(why == "not_found") end
            \\end,
            \\update = function(state, step, own)
            \\    own.n = (own.n or 0) + 1
            \\    if own.n == 1 then assert(foundry.input_rumble(0, 0, 0, 0)) end
            \\    if own.n == 2 then assert(foundry.input_rumble(0, 0.25, 0, 5000)) end
        ++ "\n" ++ end ++ "\nend }", whole.generous);
        defer s.deinit();
        const engine = s.w.engine;
        const pad = (try engine.platform.connectGamepad(1, .{})).?;
        // Play was on already, so asking for it is not the script's to undo.
        // Stilled by the script, a pad is nothing to put back: the two contexts are.
        var stilled = false;
        for (0..3) |_| {
            try s.run(1);
            if (engine.platform.lastRumble(pad).?.low != 0) continue;
            stilled = true;
            try testing.expectEqual(@as(u32, 2), s.slot.made.count);
        }
        try testing.expect(stilled);
        try testing.expect(!engine.actions.isEnabled(id("demo:context.play")) and engine.actions.isEnabled(id("demo:context.menu")));
        try testing.expectEqual(@as(f32, 0.25), engine.platform.lastRumble(pad).?.low);
        try testing.expectEqual(@as(u32, 3), s.slot.made.count);
        if (end.len == 0) try s.edit("return { state_version = 1, init = function() end, update = function() end }");
        for (0..3) |_| try s.w.frame();
        try testing.expect(engine.actions.isEnabled(id("demo:context.play")) and !engine.actions.isEnabled(id("demo:context.menu")));
        try testing.expectEqual(@as(f32, 0), engine.platform.lastRumble(pad).?.low);
        try s.expectNothing();
    }
}

test "widgets give back what they were given, changed or not" {
    var s: Scripted = undefined;
    try s.init(
        \\local function same(...) return ... end
        \\return { state_version = 1, init = function() return {} end, update = function() end,
        \\frame = function(state, frame, own, view)
        \\    local wide = { x = 0, y = 0, w = 600, h = 460 }
        \\    foundry.ui_begin_panel("p", wide)
        \\    local on, changed = foundry.ui_checkbox("A", true)
        \\    assert(on == true and changed == false)
        \\    local value, moved = foundry.ui_slider("B", 0.5, 0, 1)
        \\    assert(value == 0.5 and moved == false)
        \\    assert(foundry.ui_slider_int("AB", -3, -5, 5) == -3)
        \\    local words, edited = foundry.ui_text_field("words", "héllo", 32)
        \\    assert(words == "héllo" and edited == false)
        \\    assert(foundry.ui_text_area("area", "", 64, 2) == "")
        \\    assert(foundry.ui_tabs("tabs", { "A", "B" }, 1) == 1)
        \\    assert(foundry.ui_dropdown("drop", { "A", "B" }, 1) == 1 and foundry.ui_stepper("step", { "A", "B" }, 0) == 0)
        \\    assert(foundry.ui_radio_group("radio", { "A", "B" }, "horizontal", 1) == 1)
        \\    assert(foundry.ui_selectable("A", true) == false and foundry.ui_collapsing_header("BA", false) == false)
        \\    foundry.ui_begin_row("row", 16) foundry.ui_label("A") foundry.ui_spacer(4) foundry.ui_label("B") foundry.ui_end_row()
        \\    foundry.ui_separator() foundry.ui_progress(0.5) foundry.ui_tooltip("A")
        \\    foundry.ui_text_ex("AA AA", { alignment = "center", color = { r = 1, g = 0, b = 0, a = 1 }, has_color = true })
        \\    foundry.ui_plot({ 1, 2, 3 }, { min = 0, has_min = true }) foundry.ui_plot(string.pack("ff", 1, 2))
        \\    foundry.ui_begin_disabled() foundry.ui_button("B") foundry.ui_end_disabled()
        \\    assert(foundry.ui_region_remaining().h > 0 and foundry.ui_style_get().line_height == 14)
        \\    assert(not foundry.ui_wants_keyboard())
        \\    assert(foundry.ui_reorder_button("AA", 0, 2, "up").moved == false)
        \\    assert(foundry.ui_popup_begin("pop", wide, { x = 90, y = 40 }, "below") == false)
        \\    assert(foundry.ui_modal_begin("modal", { x = 90, y = 40 }) == false)
        \\    local at = foundry.ui_animate("glow", 0, 1, 0.5, "linear")
        \\    assert(at >= 0 and at <= 1)
        \\    local none, why = foundry.ui_icon("star", { x = 8, y = 8 }, { r = 1, g = 1, b = 1, a = 1 })
        \\    assert(none == nil and why == "refused")
        \\    foundry.ui_end_panel()
        \\
        \\    local style = { font = "demo:fonts.body", pixel_size = 16 }
        \\    assert(foundry.render_draw_face_text(style, "AB", { position = { x = 4, y = 4 } }))
        \\    assert(foundry.render_measure_face_text(style, "ABA").x > foundry.render_measure_face_text(style, "A").x)
        \\    assert(foundry.render_stats().glyphs >= 0 and foundry.render_camera_get().zoom > 0)
        \\    local there = foundry.render_world_to_screen({ x = 3, y = 4 })
        \\    local back = foundry.render_screen_to_world(there)
        \\    assert(math.abs(back.x - 3) < 0.001 and math.abs(back.y - 4) < 0.001)
        \\
        \\    local cursor, seen = nil, 0
        \\    while true do
        \\        local package, next = foundry.package_next(cursor)
        \\        if not package then break end
        \\        assert(foundry.package_order(package) == seen and #foundry.package_name(package) > 0 and foundry.package_version(package) >= 0)
        \\        assert(foundry.package_find(foundry.package_id(package)) == package)
        \\        seen, cursor = seen + 1, next
        \\    end
        \\    assert(seen == foundry.package_count())
        \\    assert(select(2, foundry.save_package_report()) == "unavailable")
        \\    view.n = (view.n or 0) + 1
        \\    if view.n == 3 then foundry.ui_text_field("words", "too long", 4) end
        \\end }
    , whole.generous);
    defer s.deinit();
    try s.run(2);
    try testing.expect(s.w.ui_commands > 20);
    try s.w.frame();
    try faultedWith(&s, "argument 2 is longer than the bytes it may have");
}

// The host closes what a mod leaves open, and the third frame in a row is its last, for good: no edit
// would bring its frames back. So the script stops at the first, and says which.
test "a frame that leaves something open is told what, and an edit brings its frames back" {
    const cases = [_]struct { open: []const u8, wants: ?[]const u8 }{
        .{ .open = "foundry.ui_push_id('a')", .wants = "ui_pop_id" },
        .{ .open = "foundry.ui_begin_panel('p', wide)", .wants = "ui_end_panel" },
        .{ .open = "foundry.ui_begin_panel('p', wide) foundry.ui_begin_row('r', 16) foundry.ui_end_panel()", .wants = "ui_end_panel" },
        .{ .open = "foundry.ui_begin_row('r', 16)", .wants = "ui_end_row" },
        .{ .open = "foundry.ui_begin_scroll('s', wide, 400)", .wants = "ui_end_scroll" },
        .{ .open = "foundry.ui_popup_open('pop') foundry.ui_popup_begin('pop', wide, { x = 90, y = 40 }, 'below')", .wants = "ui_popup_end" },
        .{ .open = "foundry.ui_popup_open('modal') foundry.ui_modal_begin('modal', { x = 90, y = 40 })", .wants = "ui_popup_end" },
        .{ .open = "foundry.ui_begin_disabled() foundry.ui_begin_disabled() foundry.ui_end_disabled()", .wants = "ui_end_disabled" },
        .{ .open = "foundry.ui_screen_begin(foundry.ui_screen_open('demo:layouts.panel'))", .wants = "ui_screen_run" },
        // Nothing is open here: a popup nobody opened, a call that was refused, and a screen that is gone.
        .{ .open = "assert(not foundry.ui_popup_begin('shut', wide, { x = 90, y = 40 }, 'below'))", .wants = null },
        .{ .open = "assert(foundry.ui_end_panel() == nil) foundry.ui_begin_disabled() foundry.ui_end_disabled()", .wants = null },
        .{ .open = "local at = foundry.ui_screen_open('demo:layouts.panel') foundry.ui_screen_begin(at) foundry.ui_screen_close(at)", .wants = null },
    };
    const rest = "return { state_version = 1, init = function() return {} end, update = function() end, frame = function(state, frame, own, view) local wide = { x = 0, y = 0, w = 600, h = 460 } ";
    var s: Scripted = undefined;
    try s.init(rest ++ "end }", whole.generous);
    defer s.deinit();
    inline for (cases) |case| {
        errdefer std.debug.print("{s}: {t}, {s}\n", .{ case.open, s.slot.status, std.mem.sliceTo(&s.slot.message_buf, 0) });
        try s.edit(rest ++ case.open ++ " end }");
        for (0..4) |_| try s.w.frame();
        if (case.wants) |wants| {
            try testing.expectEqual(script.Status.faulted, s.slot.status);
            const said = std.mem.sliceTo(&s.slot.message_buf, 0);
            try testing.expect(std.mem.indexOf(u8, said, "frame returned with something open") != null);
            try testing.expect(std.mem.indexOf(u8, said, "foundry." ++ wants) != null);
        } else {
            try testing.expectEqual(script.Status.ready, s.slot.status);
            try testing.expectEqual(@as(u32, 0), s.slot.made.count);
        }
    }
    // And its frames are still called.
    try s.edit(rest ++ "error('reached') end }");
    for (0..2) |_| try s.w.frame();
    try testing.expect(std.mem.indexOf(u8, std.mem.sliceTo(&s.slot.message_buf, 0), "reached") != null);
}

test "a layer is as wide as it is, and no wider" {
    inline for (.{ "-32768", "32767", "32768", "-32769" }, .{ true, true, false, false }) |layer, fits| {
        var s: Scripted = undefined;
        try s.init("return { state_version = 1, init = function() return {} end, update = function() end, frame = function(state, frame, own, view)\n" ++
            "assert(foundry.render_draw_face_text({ font = 'demo:fonts.body', pixel_size = 16 }, 'A', { position = { x = 1, y = 1 }, layer = " ++ layer ++ " })) end }", whole.generous);
        defer s.deinit();
        if (fits) {
            try s.run(2);
        } else {
            for (0..2) |_| try s.w.frame();
            try faultedWith(&s, "layer is out of range");
        }
    }
}

test "a script's sprites, and each reference it took, are given back" {
    var s: Scripted = undefined;
    try s.init(
        \\return { state_version = 1, init = function() return {} end, update = function() end,
        \\setup = function(state, own)
        \\    own.asset = assert(foundry.asset_acquire("demo:textures.crate"))
        \\    assert(foundry.asset_acquire("demo:textures.crate") == own.asset and foundry.asset_acquire("demo:textures.crate"))
        \\    assert(foundry.asset_release(own.asset))
        \\    own.tile = assert(foundry.render_texture_of_asset(own.asset))
        \\    local extra = assert(foundry.render_texture_of_asset(own.asset))
        \\    assert(foundry.render_destroy_texture(extra))
        \\end,
        \\frame = function(state, frame, own)
        \\    assert(foundry.render_draw_sprite({ texture = own.tile, position = { x = 10, y = 10 }, size = { x = 16, y = 16 }, layer = -2, blend = "additive" }))
        \\end }
    , whole.generous);
    defer s.deinit();
    try s.run(2);
    try testing.expect(s.w.drawn_2d > 0);
    const tile = s.w.engine.assets.find(id("demo:textures.crate")).?;
    try testing.expectEqual(@as(u32, 3), s.w.engine.assets.refCount(tile));
    try s.edit("return { state_version = 1, init = function() end, update = function() end }");
    try s.run(2);
    try s.expectNothing();
    try testing.expectEqual(@as(?u32, 0), if (s.w.engine.assets.find(id("demo:textures.crate"))) |left| s.w.engine.assets.refCount(left) else 0);
}
