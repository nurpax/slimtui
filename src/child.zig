const std = @import("std");
const grid = @import("grid.zig");
const bar = @import("scrollbar.zig");
const Context = @import("Context.zig");
const Window = @import("window.zig").Window;

pub const Options = struct {
    area: ?grid.Rect = null,
    width: i32 = 0,
    height: i32 = 0,
    border: bool = false,
    /// Give the child surface click and Tab focus. It is the last item
    /// after beginChild until another item is submitted.
    focusable: bool = false,
    scroll_y: bool = true,
    scroll_x: bool = false,
    scrollbar_y: bar.Mode = .auto,
    scrollbar_x: bar.Mode = .auto,
};

pub const Extent = struct {
    width: usize = 0,
    height: usize = 0,
};

pub const State = struct {
    extent: Extent = .{},
    x: usize = 0,
    y: usize = 0,
    last_focus: ?u64 = null,
    caret: @import("text_input.zig").Caret = .{},
    parent: ?u64 = null,
    frame: ?u64 = null,
};

fn show(enabled: bool, mode: bar.Mode, overflow: bool) bool {
    return enabled and (mode == .always or (mode == .auto and overflow));
}

pub const Bars = struct {
    x: bool = false,
    y: bool = false,

    pub fn resolve(area: grid.Rect, opts: Options, extent: Extent) Bars {
        var result: Bars = .{};
        // A bar may induce overflow on the other axis. Always leave a content cell.
        for (0..2) |_| {
            result.y = area.width > 1 and show(opts.scroll_y, opts.scrollbar_y, extent.height > area.height - @as(i32, @intFromBool(result.x)));
            result.x = area.height > 1 and show(opts.scroll_x, opts.scrollbar_x, extent.width > area.width - @as(i32, @intFromBool(result.y)));
        }
        return result;
    }
};

/// A child borrows the layer's draw list, tab order and divider geometry.
/// Save only layout state. Popup windows have their own layer.
pub const Frame = struct {
    id: u64,
    options: Options,
    state: State,
    extent: Extent = .{},
    origin: grid.Point,
    body: grid.Rect,
    parent: ?*Frame,
    parent_outer: grid.Rect,
    parent_content: grid.Rect,
    parent_cursor: grid.Point,
    parent_last: grid.Rect,
    parent_clip: grid.Rect,
    parent_hit_clip: grid.Rect,
    appearing: bool,
    surface: ?u64 = null,
    reveal: ?grid.Rect = null,
    group: ?struct {
        id: u64,
        start: grid.Point,
        bottom: i32,
        first_command: usize,
        options: Context.SelectableOptions,
    } = null,
    depth: usize,
    target_start: usize,
    target_end: ?usize = null,

    /// Reserve the previous frame's bars before laying out any content. A
    /// change in measured overflow requests a follow-up when the child ends.
    pub fn enter(frame: *Frame, ctx: *Context, id: u64, opts: Options, outer: grid.Rect, inside: grid.Rect, previous: State, enabled: bool) void {
        const win = ctx.window;
        var state = previous;
        const bars = Bars.resolve(inside, opts, state.extent);
        var body = inside;
        body.width -= @intFromBool(bars.y);
        body.height -= @intFromBool(bars.x);
        const maximum_y = state.extent.height -| body.rows();
        const maximum_x = state.extent.width -| body.columns();
        state.y = if (opts.scroll_y) @min(state.y, maximum_y) else 0;
        state.x = if (opts.scroll_x) @min(state.x, maximum_x) else 0;
        if (opts.border) {
            win.list.rect(outer, ctx.style.window_box, ctx.style.window_border);
            win.splits.border(&win.list, outer, ctx.style.window_box, ctx.style.window_border, false);
        }
        if (bars.y) state.y = bar.draw(ctx, id, .y, inside.takeColumns(-1).takeRows(body.height), state.y, maximum_y, enabled);
        if (bars.x) state.x = bar.draw(ctx, id, .x, inside.lastRow().takeColumns(body.width), state.x, maximum_x, enabled);
        const scroll_x: i32 = @intCast(state.x);
        const scroll_y: i32 = @intCast(state.y);
        const origin: grid.Point = .{ .x = body.x -| scroll_x, .y = body.y -| scroll_y };
        frame.* = .{
            .id = id,
            .options = opts,
            .state = state,
            .origin = origin,
            .body = body,
            .parent_outer = win.outer,
            .parent_content = win.content,
            .parent_cursor = win.cursor,
            .parent_last = win.last,
            .parent_clip = win.list.clip,
            .parent_hit_clip = win.hit_clip,
            .parent = win.pane,
            .appearing = state.frame != ctx.frame_number,
            .depth = win.depth,
            .target_start = ctx.current.items.len,
        };
        frame.state.parent = if (win.pane) |p| p.id else null;
        win.pane = frame;
        win.outer = outer;
        win.content = body;
        win.cursor = origin;
        win.last = .{ .x = origin.x, .y = origin.y, .width = 0, .height = 0 };
        win.list.clip = frame.parent_clip.intersect(body);
        win.hit_clip = frame.parent_hit_clip.intersect(body);
        win.last_item_id = null;
    }

    pub fn finish(frame: *Frame, ctx: *Context) void {
        const win = ctx.window;
        const body = win.content;
        const opts = frame.options;
        const state = &frame.state;
        const edge: i32 = @intFromBool(opts.border);
        var inside = win.outer.insetRows(edge, edge);
        inside.width = @max(0, inside.width - 2 * edge);
        const bars = Bars.resolve(inside, opts, frame.extent);
        if (bars.y != (body.width < inside.width) or bars.x != (body.height < inside.height)) ctx.follow_up = true;
        const max_y = frame.extent.height -| body.rows();
        const max_x = frame.extent.width -| body.columns();
        var y = @min(state.y, max_y);
        var x = @min(state.x, max_x);
        // Inner lists and viewports get first refusal, then enclosing children.
        win.hit_clip = frame.parent_hit_clip;
        if (opts.scroll_y and !ctx.disabled) y = ctx.scrollWheel(win.outer, y, max_y);
        // Custom content can handle keys first. The window scrolls only on its own surface.
        if (frame.surface != null and ctx.focusedId() == frame.surface) {
            if (opts.scroll_y and max_y > 0) {
                if (ctx.shortcut(.up)) y -|= 1;
                if (ctx.shortcut(.down)) y = @min(max_y, y +| 1);
                if (ctx.shortcut(.page_up)) y -|= body.rows();
                if (ctx.shortcut(.page_down)) y = @min(max_y, y +| body.rows());
                if (ctx.shortcut(.home)) y = 0;
                if (ctx.shortcut(.end)) y = max_y;
            }
            if (opts.scroll_x and max_x > 0) {
                if (ctx.shortcut(.left)) x -|= 1;
                if (ctx.shortcut(.right)) x = @min(max_x, x +| 1);
            }
        }
        if (frame.reveal) |rect| {
            if (opts.scroll_y) y = Context.revealAxis(state.y, max_y, body.y, body.rows(), rect.y, rect.rows());
        }
        if (state.y != y or state.x != x) ctx.follow_up = true;
        state.y = y;
        state.x = x;
        state.extent = frame.extent;
    }

    pub fn measure(self: *Frame, r: grid.Rect) void {
        if (self.group) |*group| group.bottom = @max(group.bottom, r.y +| r.height);
        const right: usize = @intCast(@max(0, r.x +| r.width -| self.origin.x));
        const bottom: usize = @intCast(@max(0, r.y +| r.height -| self.origin.y));
        self.extent.width = @max(self.extent.width, right);
        self.extent.height = @max(self.extent.height, bottom);
    }

    pub fn restore(self: *Frame, win: *Window) void {
        win.pane = self.parent;
        win.outer = self.parent_outer;
        win.content = self.parent_content;
        win.cursor = self.parent_cursor;
        win.last = self.parent_last;
        win.last_item_id = self.id;
        win.list.clip = self.parent_clip;
        win.hit_clip = self.parent_hit_clip;
    }
};
