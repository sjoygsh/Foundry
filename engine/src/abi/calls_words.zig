//! v10's scalable text and strings (`docs/design/public-api-v10.md` §10, ADR-0094, ADR-0099,
//! ADR-0100).
//!
//! **Which language a player reads is not the simulation's business.** Two players of one game see
//! different words, and a measure of them differs with the words and with the fonts a language falls
//! back on. So all of this is refused in a system (I9).

const std = @import("std");
const asset = @import("asset");
const locale = @import("locale");
const render2d = @import("render2d");

const calls_content = @import("calls_content.zig");
const calls_policy = @import("calls_policy.zig");
const calls_render = @import("calls_render.zig");
const calls_ui = @import("calls_ui.zig");
const render_types = @import("render_types.zig");
const types = @import("types.zig");
const w = @import("words_types.zig");

const ContentId = types.ContentId;
const Mod = types.Mod;
const Result = types.Result;
const Str = types.Str;

const min_pixel_size = render2d.glyphs.min_pixel_size;
const max_pixel_size = render2d.glyphs.max_pixel_size;

pub fn Of(comptime H: type) type {
    return struct {
        const Text = struct {
            engine: *EngineOf(H),
            renderer: *render2d.Renderer,
            face: render2d.Face,
            bytes: []const u8,
            options: render2d.TextOptions,
        };

        /// What drawing and measuring share, so a string measures as it draws.
        fn prepare(
            style: ?*const w.TextStyle,
            value: Str,
            options: ?*const render_types.TextOptions,
            fallbacks: *[render2d.max_fallbacks]asset.AssetHandle,
        ) union(enum) { text: Text, refused: Result } {
            const s = style orelse return .{ .refused = .invalid_argument };
            const o = options orelse return .{ .refused = .invalid_argument };
            const h = H.current() orelse return .{ .refused = .unavailable };
            const engine = h.engine orelse return .{ .refused = .unavailable };
            const renderer = h.renderer orelse return .{ .refused = .unavailable };
            if (H.inSystem()) return .{ .refused = .refused };
            if (s.size != @sizeOf(w.TextStyle) or !std.mem.allEqual(u8, &s.reserved, 0) or s.font.isNone() or
                s.pixel_size < min_pixel_size or s.pixel_size > max_pixel_size or
                !std.math.isFinite(s.wrap_width) or s.wrap_width < 0) return .{ .refused = .invalid_argument };
            const bytes = calls_ui.Of(H).text(value) orelse return .{ .refused = .invalid_argument };
            var mapped = calls_render.textOptionsValue(o.*) catch return .{ .refused = .invalid_argument };
            mapped.wrap_width = s.wrap_width;
            mapped.distance = types.boolIn(s.distance);
            mapped.alignment = switch (s.alignment) {
                w.align_left => .left,
                w.align_center => .center,
                w.align_right => .right,
                else => return .{ .refused = .invalid_argument },
            };
            const face = h.fonts.face(engine, s.font, @intCast(s.pixel_size), fallbacks) catch return .{ .refused = .out_of_memory };
            return .{ .text = .{
                .engine = engine,
                .renderer = renderer,
                .face = face orelse return .{ .refused = .not_found },
                .bytes = bytes,
                .options = mapped,
            } };
        }

        pub fn renderDrawFaceText(style: ?*const w.TextStyle, value: Str, options: ?*const render_types.TextOptions) callconv(.c) Result {
            var fallbacks: [render2d.max_fallbacks]asset.AssetHandle = undefined;
            const t = switch (prepare(style, value, options, &fallbacks)) {
                .text => |t| t,
                .refused => |r| return r,
            };
            t.renderer.drawFaceText(&t.engine.assets, t.face, t.bytes, t.options) catch |err| return switch (err) {
                error.InvalidFont => .not_found,
                else => calls_render.renderFailure(err),
            };
            return .ok;
        }

        pub fn renderMeasureFaceText(style: ?*const w.TextStyle, value: Str, options: ?*const render_types.TextOptions, out: ?*render_types.Vec2) callconv(.c) Result {
            const dst = out orelse return .invalid_argument;
            var fallbacks: [render2d.max_fallbacks]asset.AssetHandle = undefined;
            const t = switch (prepare(style, value, options, &fallbacks)) {
                .text => |t| t,
                .refused => |r| return r,
            };
            const fonts = render2d.resolveFace(&t.engine.assets, t.face) orelse return .not_found;
            const size = render2d.measureFace(fonts.fonts(), t.face, t.bytes, t.options);
            dst.* = .{ .x = size.x, .y = size.y };
            return .ok;
        }

        // -- strings -------------------------------------------------------------------

        pub fn stringFormat(
            domain: ContentId,
            key: Str,
            args: ?[*]const w.StringArg,
            count: u32,
            buffer: ?[*]u8,
            capacity: u64,
            length: ?*u64,
        ) callconv(.c) Result {
            const needed = length orelse return .invalid_argument;
            if ((count != 0 and args == null) or (capacity != 0 and buffer == null)) return .invalid_argument;
            const h = H.current() orelse return .unavailable;
            const engine = h.engine orelse return .unavailable;
            if (H.inSystem()) return .refused;
            const name = key.utf8() orelse return .invalid_argument;
            if (domain.isNone() or name.len == 0) return .invalid_argument;
            if (count > locale.message.max_arguments) return .limit;
            var given: [locale.message.max_arguments]locale.Arg = undefined;
            for (given[0..count], 0..) |*arg, i| arg.* = argOf(args.?[i]) orelse return .invalid_argument;

            const strings = engine.strings();
            const found = strings.find(.{ .id = domain, .name = "" }, name) orelse return .not_found;
            var written: std.Io.Writer.Allocating = .init(engine.gpa);
            defer written.deinit();
            _ = strings.formatFound(&written.writer, found, given[0..count]) catch return .out_of_memory;
            const bytes = written.written();
            // Written whether or not it fits, as `id_copy_string` does: it is how long to make room.
            needed.* = bytes.len;
            if (bytes.len > capacity) return .limit;
            if (bytes.len != 0) @memcpy(buffer.?[0..bytes.len], bytes);
            return .ok;
        }

        fn argOf(arg: w.StringArg) ?locale.Arg {
            const name = arg.name.utf8() orelse return null;
            if (name.len == 0 or name.len > locale.message.max_name_len or arg.reserved != 0) return null;
            return switch (arg.kind) {
                w.arg_int => .int(name, arg.integer),
                w.arg_float => .float(name, arg.number),
                w.arg_string => .string(name, arg.text.utf8() orelse return null),
                else => null,
            };
        }

        pub fn localeCurrent(out: ?*Str) callconv(.c) Result {
            const dst = out orelse return .invalid_argument;
            const h = H.current() orelse return .unavailable;
            const engine = h.engine orelse return .unavailable;
            if (H.inSystem()) return .refused;
            dst.* = .from(if (engine.chosenLocale()) |chosen|
                chosen.tag
            else if (engine.strings().chain.pseudo)
                locale.strings.pseudo_tag
            else
                "");
            return .ok;
        }

        pub fn localeNext(cursor: ?*types.Cursor, out: ?*w.Locale) callconv(.c) Result {
            const c = cursor orelse return .invalid_argument;
            const dst = out orelse return .invalid_argument;
            const h = H.current() orelse return .unavailable;
            const engine = h.engine orelse return .unavailable;
            if (dst.size != @sizeOf(w.Locale)) return .invalid_argument;
            if (H.inSystem()) return .refused;
            const all = engine.strings().locales;
            const generation = calls_content.walkGeneration(engine.contentGeneration(), @intCast(all.len));
            if (!c.isBegin() and c.generation() != generation) return .invalid_argument;
            const at = c.index();
            if (at >= all.len) return .end;
            dst.* = .{
                .chosen = types.boolOut(engine.chosenLocale() == &all[at]),
                .tag = .from(all[at].tag),
                .name = .from(all[at].name),
            };
            c.* = .at(generation, at + 1);
            return .ok;
        }

        pub fn localeChoose(self: Mod, tag: Str) callconv(.c) Result {
            const h = H.current() orelse return .unavailable;
            const engine = h.engine orelse return .unavailable;
            const status = calls_policy.asker(h, self);
            if (status != .ok) return status;
            if (!h.policyOf(self).grants.contains(.language) or H.inSystem()) return .refused;
            const wanted = tag.utf8() orelse return .invalid_argument;
            // The engine keeps a tag nothing has, for a preference file whose mod is switched off.
            // A mod is choosing from what is here.
            if (wanted.len != 0 and !locale.tag.eql(wanted, locale.strings.pseudo_tag) and
                engine.strings().localeIndex(wanted) == null) return .not_found;
            engine.setLocale(wanted) catch return .invalid_argument;
            return .ok;
        }
    };
}

fn EngineOf(comptime H: type) type {
    return @typeInfo(@typeInfo(@FieldType(H, "engine")).optional.child).pointer.child;
}
