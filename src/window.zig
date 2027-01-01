const std = @import("std");
const grid = @import("grid.zig");
const Context = @import("Context.zig");
const Style = Context.Style;
const DrawList = @import("DrawList.zig");

pub const Options = struct {
    /// Outer rectangle in screen cells for this frame. Overrides the opening
    /// anchor, `pos`, `width` and `height`. An empty area keeps the popup open.
    area: ?grid.Rect = null,
    pos: ?grid.Point = null,
    width: i32 = 0,
    height: i32 = 0,
    title_bar: bool = true,
    border: bool = true,
    /// Ordinary popups only. Modals use explicit shortcuts or close_on_unhandled_key.
    dismiss_key: ?@import("Context.zig").Key = .escape,
    close_on_unhandled_key: bool = false,
    close_on_click_outside: bool = false,
};

/// Frame-local drawing and layout, separate from the retained popup stack.
pub const Window = struct {
    parent: ?*Window = null,
    pane: ?*@import("child.zig").Frame = null,
    child: ?*Window = null,
    outer: grid.Rect,
    content: grid.Rect,
    list: DrawList,
    hit_clip: grid.Rect,
    splits: @import("split.zig").Layout = .{},
    cursor: grid.Point,
    last: grid.Rect = .{ .x = 0, .y = 0, .width = 0, .height = 0 },
    last_item_id: ?u64 = null,
    last_item_visible: bool = false,
    depth: usize = 0,
    tab_stop_count: usize = 0,

    pub fn root(ctx: *Context, size: grid.Size, method: grid.WidthMethod) *Window {
        const rect: grid.Rect = .{ .x = 0, .y = 0, .width = size.width, .height = size.height };
        return create(ctx, rect, rect, method);
    }

    fn create(ctx: *Context, outer: grid.Rect, content: grid.Rect, method: grid.WidthMethod) *Window {
        const arena = ctx.scratch.allocator();
        const win = arena.create(Window) catch grid.oom();
        win.* = .{
            .outer = outer,
            .content = content,
            .cursor = .{ .x = content.x, .y = content.y },
            .hit_clip = content.intersect(.{ .x = 0, .y = 0, .width = ctx.size.width, .height = ctx.size.height }),
            .list = .{ .ctx = ctx, .arena = arena, .clip = content, .width_method = method },
        };
        return win;
    }

    pub fn overlay(parent: *Window, size: grid.Size, name: []const u8, opts: Options, style: *const Style) *Window {
        const w = if (opts.width == 0) size.width else std.math.clamp(opts.width, 0, size.width);
        const h = if (opts.height == 0) size.height else std.math.clamp(opts.height, 0, size.height);
        const pos = opts.pos orelse grid.Point{ .x = @divTrunc(size.width - w, 2), .y = @divTrunc(size.height - h, 2) };
        const outer = opts.area orelse grid.Rect{ .x = pos.x, .y = pos.y, .width = w, .height = h };
        const edge: i32 = @intFromBool(opts.border);
        var content = outer.insetRows(@intFromBool(opts.border or opts.title_bar), edge);
        content.x +|= edge;
        content.width = @max(0, content.width - 2 * edge);
        const win = create(parent.list.ctx, outer, content, parent.list.width_method);
        win.parent = parent;
        win.depth = parent.depth + 1;
        parent.child = win;
        win.decorate(name, opts, style);
        return win;
    }

    fn decorate(win: *Window, name: []const u8, opts: Options, style: *const Style) void {
        const r = win.outer;
        if (r.width == 0 or r.height == 0) return;
        win.list.clip = r;
        defer win.list.clip = win.content;
        win.list.clearRect(r, style.window_background.bg orelse .default);
        if (opts.border) {
            win.list.rect(r, style.window_box, style.window_border);
            win.splits.border(&win.list, r, style.window_box, style.window_border, opts.title_bar);
        }
        if (opts.title_bar) {
            const label = name[0 .. std.mem.find(u8, name, "##") orelse name.len];
            const bar: grid.Rect = .{ .x = win.content.x, .y = r.y, .width = win.content.width, .height = 1 };
            win.list.clip = bar;
            win.list.fillRect(bar, " ", style.window_title);
            win.list.text(bar.x +| 1, bar.y, label, style.window_title);
        }
    }
};
