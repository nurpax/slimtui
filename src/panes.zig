const std = @import("std");
const bar = @import("scrollbar.zig");
const grid = @import("grid.zig");
const Context = @import("Context.zig");
const rich_text = @import("rich_text.zig");
const Id = Context.Id;

pub const Overrides = struct {
    fg: bool = false,
    bg: bool = false,
    bold: bool = false,
    italic: bool = false,
    underline: bool = false,
    strikethrough: bool = false,
    reverse: bool = false,
    dim: bool = false,

    pub fn apply(mask: Overrides, style: *grid.CellStyle, selected: grid.CellStyle) void {
        inline for (@typeInfo(Overrides).@"struct".field_names) |name| {
            if (@field(mask, name)) @field(style, name) = @field(selected, name);
        }
    }
};

pub const Row = struct {
    id: Context.IdKey,
    text: union(enum) { plain: []const u8, rich: rich_text.Rich, styled: rich_text.Text },
    /// Null uses the current text style when the list is drawn.
    style: ?grid.CellStyle = null,

    /// Borrows the label and ID until ctx.list returns. Labels are literal.
    pub inline fn init(id: Context.IdKey, label: anytype, style: ?grid.CellStyle) Row {
        const value = rich_text.input(label);
        return .{ .id = id, .style = style, .text = switch (@TypeOf(value)) {
            rich_text.Rich => .{ .rich = value },
            rich_text.Text => .{ .styled = value },
            else => .{ .plain = value },
        } };
    }
};
pub const ListOptions = struct {
    header: ?[]const u8 = null,
    empty: []const u8 = "",
    reveal: bool = false,
    navigate_from: ?Id = null,
};
pub const ContextRequest = struct {
    index: usize,
    pos: grid.Point,
};

pub const Result = struct {
    selected: ?usize,
    submitted: bool,
    /// Independent of selection and submission. The application chooses the action.
    context_request: ?ContextRequest = null,
    top: usize,
};

/// Application-owned scroll state for one row per item.
pub const Viewport = struct {
    top: usize = 0,
    max_top: usize = 0,

    pub fn atEnd(self: Viewport) bool {
        return self.top == self.max_top;
    }

    /// Keep a retained row anchored when a bounded history drops its oldest rows.
    pub fn discard(self: *Viewport, count: usize) void {
        self.top -|= count;
        self.max_top -|= count;
    }
};

pub const ViewportOptions = struct {
    scrollbar: bar.Mode = .never,
    wheel_area: ?grid.Rect = null,
    keyboard: bool = false,
    follow: bool = false,
    to_end: bool = false,
};

pub const Range = struct { start: usize, end: usize, area: grid.Rect };

pub fn scroll(top: usize, delta: i32, max_top: usize) usize {
    return @min(max_top, if (delta < 0) top -| @abs(delta) else top +| @abs(delta));
}

fn keyboardRequest(ctx: *Context, selected: ?usize, area: grid.Rect, top: usize, count: usize) ?ContextRequest {
    const index = selected orelse return null;
    if (count == 0 or !ctx.shortcut(Context.context_menu_key)) return null;
    // The wheel can move the selection offscreen. Anchor at the nearest edge.
    const offset: i32 = @intCast(@min(index -| top, count - 1));
    return .{ .index = index, .pos = .{ .x = area.x, .y = area.y +| offset } };
}

pub fn drawList(ctx: *Context, id: Id, area: grid.Rect, rows: []const Row, selected: ?usize, opts: ListOptions, eligible: bool, old_top: usize, nav: ?Context.Key) Result {
    const count = rows.len;
    const body = area.insetRows(@intFromBool(opts.header != null), 0);
    const height = body.rows();
    var index = if (selected != null and selected.? < count) selected else null;
    var top = @min(old_top, count -| height);
    var submitted = false;
    if (eligible) {
        if (height != 0) top = ctx.scrollWheel(area, top, count -| height);
        if (nav != null and count > 0) {
            const page = @max(1, height);
            index = switch (nav.?) {
                .home => 0,
                .end => count - 1,
                .up, .page_up => if (index) |i| i -| (if (nav.? == .up) @as(usize, 1) else page) else count - 1,
                .down, .page_down => if (index) |i| @min(count - 1, i +| (if (nav.? == .down) @as(usize, 1) else page)) else 0,
                else => index,
            };
        }
        if ((opts.reveal or nav != null) and height != 0) {
            if (index) |i| {
                const extra = @min(4, height / 4);
                if (i < top) top = i -| extra;
                if (i >= top + height) top = @min(count -| height, i + 1 - height + extra);
            } else top = 0;
        }
    }

    if (opts.header) |header| ctx.line(area, 0, header, ctx.style.list_header);
    if (count == 0) {
        var empty_style = ctx.style.text;
        empty_style.dim = true;
        ctx.line(body, 0, opts.empty, empty_style);
    }
    var content = body;
    if (count > height and height >= 2 and area.width >= 12) {
        content.width -= 1;
        top = bar.draw(ctx, id, .y, body.takeColumns(-1), top, count - height, eligible);
    }
    const visible = rows[top..@min(count, top + height)];
    const right_click = if (eligible) ctx.itemRightClick() else null;
    const pressed_row = if (ctx.before.right_press) |press| press.row else null;
    var request = if (eligible and ctx.route.focused == id)
        keyboardRequest(ctx, index, content, top, visible.len)
    else
        null;
    // Determine the click before painting so only the new selection is highlighted.
    for (visible, 0..) |row, i| {
        const row_id = ctx.getId(row.id);
        const row_offset: i32 = @intCast(i);
        const bounds: grid.Rect = .{ .x = area.x, .y = body.y +| row_offset, .width = content.width, .height = 1 };
        if (!ctx.claimId(row_id, bounds) or !eligible) continue;
        const event = ctx.transition orelse continue;
        switch (event) {
            .right_down => |p| {
                if (ctx.route.right_press) |*press| {
                    if (press.id == id and bounds.contains(p) and ctx.window.hit_clip.contains(p)) press.row = row_id;
                }
            },
            .right_up => if (right_click) |p| {
                if (pressed_row == row_id and bounds.contains(p))
                    request = .{ .index = top + i, .pos = p };
            },
            .mouse_down => |p| if (ctx.route.held == id and bounds.contains(p) and ctx.window.hit_clip.contains(p)) {
                ctx.route.held_row = row_id;
            },
            .mouse_up => |p| if (ctx.route.activate == id and ctx.route.held_row == row_id and bounds.contains(p) and ctx.window.hit_clip.contains(p)) {
                index = top + i;
                if (ctx.route.last_click) |last| {
                    submitted = last.row == row_id and std.meta.eql(last.pos, p) and ctx.now >= last.time and ctx.now - last.time <= 400 * std.time.ns_per_ms;
                }
                ctx.route.last_click = if (submitted) null else .{ .row = row_id, .time = ctx.now, .pos = p };
            },
            else => {},
        }
    }
    for (visible, 0..) |row, i| {
        const active = index == top + i;
        const marker, const label = content.splitAtColumn(2);
        var style = row.style orelse ctx.style.text;
        const mask = ctx.style.list_selected_overrides;
        if (active) {
            style.bold = ctx.style.list_selected.bold;
            mask.apply(&style, ctx.style.list_selected);
        }
        ctx.line(marker, i, if (active) "> " else "  ", style);
        const draw = ctx.drawList();
        const first = draw.commands.items.len;
        switch (row.text) {
            inline else => |value| draw.line(label, i, value, style),
        }
        if (active) {
            for (draw.commands.items[first..]) |*cmd| mask.apply(&cmd.paint.style, ctx.style.list_selected);
        }
    }
    return .{ .selected = index, .submitted = submitted, .top = top, .context_request = request };
}
