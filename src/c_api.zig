const std = @import("std");
const tui = @import("slimtui");
const Context = tui.Context;
const Framebuffer = tui.Framebuffer;
// The C binding owns its handles independently of any application context.
const gpa = std.heap.c_allocator;

fn oom() noreturn {
    @panic("out of memory");
}

export fn st_create() *Context {
    const ctx = gpa.create(Context) catch oom();
    ctx.* = Context.init(gpa);
    return ctx;
}
export fn st_destroy(ctx: *Context) void {
    ctx.deinit();
    gpa.destroy(ctx);
}
export fn st_framebuffer_create(w: i32, h: i32) ?*Framebuffer {
    const fb = gpa.create(Framebuffer) catch oom();
    fb.* = Framebuffer.init(gpa, w, h) catch |err| switch (err) {
        error.InvalidSize => {
            gpa.destroy(fb);
            return null;
        },
        else => oom(),
    };
    return fb;
}
export fn st_framebuffer_destroy(fb: *Framebuffer) void {
    fb.deinit();
    gpa.destroy(fb);
}
export fn st_row_text(fb: *const Framebuffer, row: i32, len: *usize) ?[*]u8 {
    const bytes = fb.rowText(gpa, row) catch |err| switch (err) {
        error.InvalidRow => return null,
        error.OutOfMemory => oom(),
    };
    len.* = bytes.len;
    return bytes.ptr;
}
export fn st_free_text(bytes: [*]u8, len: usize) void {
    gpa.free(bytes[0..len]);
}

const Event = extern struct {
    kind: enum(c_int) { key, text, paste, mouse_down, mouse_up, mouse_drag, wheel, right_down, right_up, _ },
    x: i32,
    y: i32,
    text: ?[*:0]const u8,
    lines: i32,
    key: u32,

    fn decode(e: Event) ?tui.Event {
        return switch (e.kind) {
            .mouse_down => .{ .mouse_down = .{ .x = e.x, .y = e.y } },
            .mouse_up => .{ .mouse_up = .{ .x = e.x, .y = e.y } },
            .right_down => .{ .right_down = .{ .x = e.x, .y = e.y } },
            .right_up => .{ .right_up = .{ .x = e.x, .y = e.y } },
            .mouse_drag => .{ .mouse_drag = .{ .x = e.x, .y = e.y } },
            .wheel => .{ .wheel = .{ .pos = .{ .x = e.x, .y = e.y }, .lines = e.lines } },
            .text => .{ .text = std.mem.span(e.text orelse return null) },
            .paste => .{ .paste = std.mem.span(e.text orelse return null) },
            .key => .press(tui.Key.decode(e.key) orelse return null),
            else => null,
        };
    }
};

const ClipboardWrite = *const fn (*anyopaque, [*]const u8, usize) callconv(.c) bool;
const ClipboardHost = struct {
    host: *anyopaque,
    write: ClipboardWrite,

    pub fn copyToClipboard(self: *ClipboardHost, bytes: []const u8) !void {
        if (!self.write(self.host, bytes.ptr, bytes.len)) return error.ClipboardWriteFailed;
    }
};

export fn st_begin_frame(ctx: *Context, fb: *const Framebuffer, events: ?[*]const Event, count: usize, now: u64, host: *anyopaque, write: ?ClipboardWrite) bool {
    if (ctx.in_frame or (count != 0 and events == null)) return false;
    const decoded = gpa.alloc(tui.Event, count) catch oom();
    defer gpa.free(decoded);
    for (decoded, 0..) |*event, i| event.* = events.?[i].decode() orelse return false;
    ctx.beginFrame(.{ .size = fb.size(), .events = decoded, .now = now });
    if (write) |callback| {
        const sink = ctx.scratch.allocator().create(ClipboardHost) catch oom();
        sink.* = .{ .host = host, .write = callback };
        ctx.clipboard = tui.Clipboard.init(sink);
    }
    return true;
}
export fn st_in_frame(ctx: *const Context) bool {
    return ctx.in_frame;
}
export fn st_abort_frame(ctx: *Context) void {
    if (ctx.in_frame) ctx.abortFrame();
}
export fn st_end_frame(ctx: *Context, fb: *Framebuffer) ?[*:0]const u8 {
    if (!ctx.in_frame) return "no active frame";
    ctx.endFrame(fb) catch |err| switch (err) {
        error.SizeMismatch => return "framebuffer size changed during frame",
        error.UnbalancedScope => {
            const problem = ctx.scope_error.?;
            if (problem.closing) |closing| return switch (closing) {
                .clip => "mismatched context clip",
                .draw_clip => "mismatched draw list clip",
                .id => "pop_id without matching push_id",
                .disabled => "end_disabled without matching begin_disabled",
                .selectable => "end_selectable_group without matching begin",
                .child => "end_child without matching begin",
                .popup => "end_popup without matching begin",
            };
            return switch (problem.open.?) {
                .clip => "unclosed context clip",
                .draw_clip => "unclosed draw list clip",
                .id => "unclosed ID scope",
                .disabled => "unclosed disabled scope",
                .selectable => "unclosed selectable group",
                .child => "unclosed child",
                .popup => "unclosed popup",
            };
        },
    };
    return null;
}
export fn st_had_input(ctx: *const Context) bool {
    return ctx.hadInput();
}
export fn st_has_pending_input(ctx: *const Context) bool {
    return ctx.hasPendingInput();
}
export fn st_frame_pending(ctx: *const Context) bool {
    return ctx.framePending();
}
export fn st_now_ns(ctx: *const Context) u64 {
    return ctx.now;
}
export fn st_next_wake(ctx: *const Context, deadline: *u64) bool {
    deadline.* = ctx.nextWake() orelse return false;
    return true;
}
export fn st_wake_at(ctx: *Context, deadline: u64) void {
    ctx.wakeAt(deadline);
}
export fn st_wake_after(ctx: *Context, delay: u64) void {
    ctx.wakeAfter(delay);
}
export fn st_copy_to_clipboard(ctx: *Context, text: [*:0]const u8) ?[*:0]const u8 {
    if (!ctx.in_frame) return "no active frame";
    ctx.copyToClipboard(std.mem.span(text)) catch |err| return clipboardError(err);
    return null;
}
fn clipboardError(err: anyerror) [*:0]const u8 {
    return switch (err) {
        error.ClipboardUnavailable => "no clipboard for this frame",
        else => "clipboard operation failed",
    };
}
export fn st_set_edit_binding(ctx: *Context, action: [*:0]const u8, bits: u32) bool {
    inline for (@typeInfo(tui.EditBindings).@"struct".field_names) |name| {
        if (std.mem.eql(u8, std.mem.span(action), name)) {
            @field(ctx.edit_bindings, name) = if (bits == 0) null else tui.Key.decode(bits) orelse return false;
            return true;
        }
    }
    return false;
}
export fn st_quit_on_ctrl_c(ctx: *const Context) bool {
    return ctx.quit_on_ctrl_c;
}
export fn st_set_quit_on_ctrl_c(ctx: *Context, enabled: bool) void {
    ctx.quit_on_ctrl_c = enabled;
}
export fn st_request_quit(ctx: *Context) void {
    ctx.requestQuit();
}
export fn st_quit_requested(ctx: *const Context) bool {
    return ctx.quitRequested();
}
export fn st_get_item_id(ctx: *const Context, id: *u64) bool {
    id.* = ctx.getItemId() orelse return false;
    return true;
}
export fn st_focused_id(ctx: *const Context, id: *u64) bool {
    id.* = ctx.focusedId() orelse return false;
    return true;
}
const Rect = extern struct {
    x: i32,
    y: i32,
    width: i32,
    height: i32,
    fn rect(r: Rect) tui.Rect {
        return .{ .x = r.x, .y = r.y, .width = @max(0, r.width), .height = @max(0, r.height) };
    }
    fn from(r: tui.Rect) Rect {
        return .{ .x = r.x, .y = r.y, .width = @max(0, r.width), .height = @max(0, r.height) };
    }
};
const Conflict = extern struct { id: u64, first: Rect, duplicate: Rect };
export fn st_conflict(ctx: *const Context, index: usize, out: *Conflict) bool {
    const conflicts = ctx.idConflicts();
    if (index >= conflicts.len) return false;
    const c = conflicts[index];
    out.* = .{ .id = c.id, .first = Rect.from(c.first), .duplicate = Rect.from(c.duplicate) };
    return true;
}
export fn st_text(ctx: *Context, text: [*:0]const u8) void {
    ctx.text(std.mem.span(text));
}
export fn st_same_line(ctx: *Context) void {
    ctx.sameLine();
}

const ControlId = extern struct {
    str_id: ?[*:0]const u8,
    int_id: ?*const u64,

    fn decode(self: *const ControlId) ?tui.IdKey {
        if (self.str_id) |key| return .{ .str = std.mem.span(key) };
        if (self.int_id) |key| return .{ .int = key.* };
        return null;
    }
};

const ControlOptions = extern struct {
    id: ControlId,
    shortcut: u32,
    tab_stop: bool,

    fn decode(opts: ControlOptions) Context.Options {
        return .{
            .id = opts.id.decode(),
            .shortcut = if (opts.shortcut == 0) null else tui.Key.decode(opts.shortcut),
            .tab_stop = opts.tab_stop,
        };
    }
};

export fn st_button_ex(ctx: *Context, label: [*:0]const u8, opts: ControlOptions) bool {
    return ctx.buttonEx(std.mem.span(label), opts.decode());
}
export fn st_checkbox_ex(ctx: *Context, label: [*:0]const u8, value: *bool, opts: ControlOptions) bool {
    return ctx.checkboxEx(std.mem.span(label), value, opts.decode());
}

export fn st_push_id_str(ctx: *Context, key: [*:0]const u8) void {
    ctx.pushId(.{ .str = std.mem.span(key) });
}
export fn st_push_id_int(ctx: *Context, key: u64) void {
    ctx.pushId(.{ .int = key });
}
export fn st_pop_id(ctx: *Context) void {
    ctx.popId();
}
export fn st_begin_disabled(ctx: *Context, condition: bool) void {
    ctx.beginDisabled(condition);
}
export fn st_end_disabled(ctx: *Context) void {
    ctx.endDisabled();
}

export fn st_shortcut(ctx: *Context, bits: u32) bool {
    return ctx.shortcut(tui.Key.decode(bits) orelse return false);
}
export fn st_global_shortcut(ctx: *Context, bits: u32) bool {
    return ctx.globalShortcut(tui.Key.decode(bits) orelse return false);
}
const InputTextResult = extern struct {
    value: [*]const u8,
    value_len: usize,
    changed: bool,
    submitted: bool,
    clipboard_error: ?[*:0]const u8,

    fn from(result: tui.InputTextResult) InputTextResult {
        return .{
            .value = if (result.value.len == 0) "" else result.value.ptr,
            .value_len = result.value.len,
            .changed = result.changed,
            .submitted = result.submitted,
            .clipboard_error = if (result.clipboard_error) |err| clipboardError(err) else null,
        };
    }
};
const InputOptions = extern struct {
    id: ControlId,
    area: ?*const Rect,
    max_bytes: ?*const usize,
    width: i32,
    select_all_on_focus: bool,
    select_all: bool,
};
export fn st_input_text_ex(ctx: *Context, label: [*:0]const u8, value: [*:0]const u8, opts: InputOptions) InputTextResult {
    const result = ctx.inputTextEx(std.mem.span(label), std.mem.span(value), .{
        .id = opts.id.decode(),
        .area = if (opts.area) |area| area.rect() else null,
        .max_bytes = if (opts.max_bytes) |max| max.* else null,
        .width = opts.width,
        .select_all_on_focus = opts.select_all_on_focus,
        .select_all = opts.select_all,
    });
    return .from(result);
}

export fn st_rect_inset_rows(area: Rect, top: i32, bottom: i32) Rect {
    return .from(area.rect().insetRows(top, bottom));
}
export fn st_rect_inset_columns(area: Rect, left: i32, right: i32) Rect {
    return .from(area.rect().insetColumns(left, right));
}
export fn st_rect_sub_rect(area: Rect, x: i32, y: i32, width: i32, height: i32) Rect {
    return .from(area.rect().subRect(x, y, width, height));
}
export fn st_rect_take_rows(area: Rect, count: i32) Rect {
    return .from(area.rect().takeRows(count));
}
export fn st_rect_take_columns(area: Rect, count: i32) Rect {
    return .from(area.rect().takeColumns(count));
}
export fn st_rect_last_row(area: Rect) Rect {
    return .from(area.rect().lastRow());
}
export fn st_rect_split_at_column(area: Rect, offset: usize) Split {
    const left, const right = area.rect().splitAtColumn(offset);
    return .{ .first = .from(left), .second = .from(right) };
}
export fn st_rect_intersect(area: Rect, other: Rect) Rect {
    return .from(area.rect().intersect(other.rect()));
}
export fn st_rect_contains(area: Rect, x: i32, y: i32) bool {
    return area.rect().contains(.{ .x = x, .y = y });
}
export fn st_text_width(ctx: *Context, text: [*:0]const u8) usize {
    return ctx.textWidth(std.mem.span(text));
}
export fn st_content_rect(ctx: *const Context) Rect {
    return .from(ctx.contentRect());
}
const Point = extern struct { x: i32, y: i32 };
const Bar = enum(c_int) {
    auto,
    always,
    never,
    _,
    fn mode(self: Bar) tui.Scrollbar {
        return switch (self) {
            .always => .always,
            .never => .never,
            else => .auto,
        };
    }
};
const ChildOptions = extern struct {
    area: ?*const Rect,
    width: i32,
    height: i32,
    border: bool,
    focusable: bool,
    scroll_x: bool,
    no_scroll_y: bool,
    scrollbar_x: Bar,
    scrollbar_y: Bar,
};
const PopupOptions = extern struct {
    area: ?*const Rect,
    width: i32,
    height: i32,
    no_title_bar: bool,
    no_border: bool,

    fn decode(opts: PopupOptions) Context.PopupOptions {
        return .{
            .area = if (opts.area) |area| area.rect() else null,
            .width = opts.width,
            .height = opts.height,
            .title_bar = !opts.no_title_bar,
            .border = !opts.no_border,
        };
    }
};
export fn st_open_popup(ctx: *Context, name: [*:0]const u8) void {
    ctx.openPopup(std.mem.span(name));
}
export fn st_is_popup_open(ctx: *const Context, name: [*:0]const u8) bool {
    return ctx.isPopupOpen(std.mem.span(name));
}
export fn st_open_popup_at(ctx: *Context, name: [*:0]const u8, pos: Point) void {
    ctx.openPopupAt(std.mem.span(name), .{ .x = pos.x, .y = pos.y });
}
fn reportPoint(point: ?tui.Point, out: *Point) bool {
    const p = point orelse return false;
    out.* = .{ .x = p.x, .y = p.y };
    return true;
}
export fn st_item_mouse_press(ctx: *const Context, out: *Point) bool {
    return reportPoint(ctx.itemMousePress(), out);
}
export fn st_item_right_click(ctx: *const Context, out: *Point) bool {
    return reportPoint(ctx.itemRightClick(), out);
}
export fn st_item_context_request(ctx: *Context, out: *Point) bool {
    return reportPoint(ctx.itemContextRequest(), out);
}
export fn st_begin_popup_modal(ctx: *Context, name: [*:0]const u8, opts: PopupOptions) bool {
    return ctx.beginPopupModal(std.mem.span(name), opts.decode());
}
export fn st_begin_popup(ctx: *Context, name: [*:0]const u8, opts: PopupOptions) bool {
    return ctx.beginPopup(std.mem.span(name), opts.decode());
}
export fn st_begin_popup_context_item(ctx: *Context, opts: PopupOptions) bool {
    return ctx.beginPopupContextItem(opts.decode());
}
export fn st_menu_item(ctx: *Context, label: [*:0]const u8) bool {
    return ctx.menuItem(std.mem.span(label));
}
export fn st_separator(ctx: *Context) void {
    ctx.separator();
}
export fn st_close_current_popup(ctx: *Context) void {
    ctx.closeCurrentPopup();
}
export fn st_end_popup(ctx: *Context) void {
    ctx.endPopup();
}

export fn st_begin_child(ctx: *Context, name: [*:0]const u8, opts: ChildOptions) bool {
    return ctx.beginChild(std.mem.span(name), .{
        .area = if (opts.area) |r| r.rect() else null,
        .width = opts.width,
        .height = opts.height,
        .border = opts.border,
        .focusable = opts.focusable,
        .scroll_x = opts.scroll_x,
        .scroll_y = !opts.no_scroll_y,
        .scrollbar_x = opts.scrollbar_x.mode(),
        .scrollbar_y = opts.scrollbar_y.mode(),
    });
}
export fn st_end_child(ctx: *Context) void {
    ctx.endChild();
}
export fn st_is_window_focused(ctx: *const Context) bool {
    return ctx.isWindowFocused();
}
export fn st_is_child_focused(ctx: *const Context, name: [*:0]const u8) bool {
    return ctx.isChildFocused(std.mem.span(name));
}
export fn st_focus_window(ctx: *Context, name: [*:0]const u8) bool {
    return ctx.focusWindow(std.mem.span(name));
}
export fn st_window_rect(ctx: *const Context) Rect {
    return .from(ctx.windowRect());
}
export fn st_cursor_pos(ctx: *const Context) Point {
    const pos = ctx.cursorPos();
    return .{ .x = pos.x, .y = pos.y };
}
export fn st_cursor_screen_pos(ctx: *const Context) Point {
    const pos = ctx.cursorScreenPos();
    return .{ .x = pos.x, .y = pos.y };
}
export fn st_set_cursor_pos(ctx: *Context, x: i32, y: i32) void {
    ctx.setCursorPos(x, y);
}
export fn st_set_cursor_screen_pos(ctx: *Context, x: i32, y: i32) void {
    ctx.setCursorScreenPos(x, y);
}
export fn st_get_id_str(ctx: *const Context, key: [*:0]const u8) u64 {
    return ctx.getId(.{ .str = std.mem.span(key) });
}
export fn st_get_id_int(ctx: *const Context, key: u64) u64 {
    return ctx.getId(.{ .int = key });
}
export fn st_focus_next_item_when(ctx: *Context, condition: enum(c_int) { always, once, appearing, _ }) void {
    ctx.focusNextItem(switch (condition) {
        .always => .always,
        .once => .once,
        .appearing => .appearing,
        else => return,
    });
}
export fn st_focus_region(ctx: *Context, name: [*:0]const u8, area: Rect) bool {
    return ctx.focusRegion(std.mem.span(name), area.rect());
}

export fn st_last_item(ctx: *Context) tui.Item {
    return ctx.lastItem();
}
export fn st_item_shortcut(item: tui.Item, bits: u32) bool {
    return item.shortcut(tui.Key.decode(bits) orelse return false);
}
export fn st_mouse_press_for(item: tui.Item, out: *Point) bool {
    return reportPoint(item.mousePress(), out);
}
export fn st_right_click_for(item: tui.Item, out: *Point) bool {
    return reportPoint(item.rightClick(), out);
}

export fn st_context_request_for(item: tui.Item, out: *Point) bool {
    return reportPoint(item.contextRequest(), out);
}

const Interaction = extern struct {
    item: tui.Item,
    rect: Rect,
    focused: bool,
    hovered: bool,
    pressed: bool,
    held: bool,
    dragged: bool,
    released: bool,
    clicked: bool,
    activated: bool,
    mouse_x: i32,
    mouse_y: i32,
};
export fn st_reserve(ctx: *Context, width: i32, height: i32) Rect {
    return .from(ctx.reserve(.{ .width = width, .height = height }));
}
export fn st_invisible_button(ctx: *Context, name: [*:0]const u8, width: i32, height: i32, tab_stop: bool) Interaction {
    const item = ctx.invisibleButton(std.mem.span(name), .{ .width = width, .height = height, .tab_stop = tab_stop });
    return .{
        .item = item.item,
        .rect = .from(item.rect),
        .focused = item.focused,
        .hovered = item.hovered,
        .pressed = item.pressed,
        .held = item.held,
        .dragged = item.dragged,
        .released = item.released,
        .clicked = item.clicked,
        .activated = item.activated,
        .mouse_x = item.mouse_x,
        .mouse_y = item.mouse_y,
    };
}
export fn st_available_rect(ctx: *const Context) Rect {
    return .from(ctx.availableRect());
}

const Color = extern struct {
    kind: enum(c_int) { omitted, default, index, rgb, _ },
    r: u8,
    g: u8,
    b: u8,
    fn from(c: tui.Color) Color {
        return switch (c) {
            .default => .{ .kind = .default, .r = 0, .g = 0, .b = 0 },
            .index => |i| .{ .kind = .index, .r = i, .g = 0, .b = 0 },
            .rgb => |v| .{ .kind = .rgb, .r = v[0], .g = v[1], .b = v[2] },
        };
    }
    fn decode(c: Color) tui.Color {
        return switch (c.kind) {
            .index => .{ .index = c.r },
            .rgb => .{ .rgb = .{ c.r, c.g, c.b } },
            else => .default,
        };
    }
};
const CellStyle = extern struct {
    fg: Color,
    bg: Color,
    bold: bool,
    dim: bool,
    italic: bool,
    underline: bool,
    strikethrough: bool,
    reverse: bool,
    fn from(s: tui.CellStyle) CellStyle {
        return .{
            .fg = .from(s.fg),
            .bg = if (s.bg) |bg| .from(bg) else std.mem.zeroes(Color),
            .bold = s.bold,
            .dim = s.dim,
            .italic = s.italic,
            .underline = s.underline,
            .strikethrough = s.strikethrough,
            .reverse = s.reverse,
        };
    }

    fn decode(s: CellStyle) tui.CellStyle {
        return .{
            .fg = s.fg.decode(),
            .bg = if (s.bg.kind == .omitted) null else s.bg.decode(),
            .bold = s.bold,
            .dim = s.dim,
            .italic = s.italic,
            .underline = s.underline,
            .strikethrough = s.strikethrough,
            .reverse = s.reverse,
        };
    }
};
const Attribute = enum(c_int) {
    inherit,
    on,
    off,

    fn decode(value: Attribute) ?bool {
        return switch (value) {
            .inherit => null,
            .on => true,
            .off => false,
        };
    }
};

const Attributes = extern struct {
    fg: Color,
    bg: Color,
    bold: Attribute,
    dim: Attribute,
    italic: Attribute,
    underline: Attribute,
    strikethrough: Attribute,
    reverse: Attribute,

    fn decode(part: Attributes) tui.Attributes {
        return .{
            .fg = if (part.fg.kind == .omitted) null else part.fg.decode(),
            .bg = if (part.bg.kind == .omitted) null else part.bg.decode(),
            .bold = part.bold.decode(),
            .dim = part.dim.decode(),
            .italic = part.italic.decode(),
            .underline = part.underline.decode(),
            .strikethrough = part.strikethrough.decode(),
            .reverse = part.reverse.decode(),
        };
    }
};

const TextPart = extern struct {
    text: ?[*:0]const u8,
    nested: ?*const tui.Text,
    attrs: Attributes,

    fn span(part: TextPart) tui.Span {
        var result: tui.Span = .{ .text = std.mem.span(part.text.?) };
        const attrs = part.attrs.decode();
        inline for (@typeInfo(tui.Attributes).@"struct".field_names) |name| {
            @field(result, name) = @field(attrs, name);
        }
        return result;
    }
};

export fn st_text_create(input: ?[*]const TextPart, count: usize) *tui.Text {
    const parts = if (input) |ptr| ptr[0..count] else &.{};
    var capacity: usize = 0;
    for (parts) |part| capacity += if (part.nested) |nested| nested.changes.len else 1;
    var spans = std.ArrayList(tui.Span).initCapacity(gpa, capacity) catch oom();
    defer spans.deinit(gpa);
    for (parts) |part| {
        if (part.nested) |nested| {
            for (0..nested.changes.len) |i| spans.appendAssumeCapacity(nested.spanAt(i));
        } else spans.appendAssumeCapacity(part.span());
    }
    const value = gpa.create(tui.Text) catch oom();
    value.* = tui.Text.init(gpa, spans.items) catch oom();
    return value;
}
export fn st_text_from_ansi(raw: [*:0]const u8) *tui.Text {
    const value = gpa.create(tui.Text) catch oom();
    value.* = tui.Text.fromAnsi(gpa, std.mem.span(raw)) catch oom();
    return value;
}
export fn st_text_plain(value: *const tui.Text, len: *usize) [*]const u8 {
    len.* = value.bytes.len;
    return value.bytes.ptr;
}
export fn st_text_destroy(value: *tui.Text) void {
    value.deinit(gpa);
    gpa.destroy(value);
}
export fn st_styled_text(ctx: *Context, value: *const tui.Text) void {
    ctx.text(value.*);
}
export fn st_styled_text_width(ctx: *Context, value: *const tui.Text) usize {
    return ctx.textWidth(value.*);
}
export fn st_styled_button(ctx: *Context, value: *const tui.Text, opts: ControlOptions) bool {
    return ctx.buttonEx(value.*, opts.decode());
}
export fn st_styled_checkbox(ctx: *Context, label: *const tui.Text, value: *bool, opts: ControlOptions) bool {
    return ctx.checkboxEx(label.*, value, opts.decode());
}

const Cell = extern struct {
    text: [*]const u8,
    len: usize,
    width: u8,
    style: CellStyle,
};
export fn st_framebuffer_cell(fb: *const Framebuffer, x: i32, y: i32, out: *Cell) bool {
    const c = fb.cell(x, y) orelse return false;
    const s = c.style;
    out.* = .{
        .text = if (c.char.grapheme.len == 0) "" else c.char.grapheme.ptr,
        .len = c.char.grapheme.len,
        .width = c.char.width,
        .style = .{
            .fg = .from(s.fg),
            .bg = .from(s.bg),
            .bold = s.bold,
            .dim = s.dim,
            .italic = s.italic,
            .underline = s.ul_style != .off,
            .strikethrough = s.strikethrough,
            .reverse = s.reverse,
        },
    };
    return true;
}
export fn st_stats(ctx: *const Context, out: *Context.Stats) bool {
    out.* = ctx.stats() orelse return false;
    return true;
}
export fn st_click_widget(ctx: *const Context, id: u64, out: *[2]Event) ?[*:0]const u8 {
    const events = ctx.clickWidget(id) catch |err| return switch (err) {
        error.NoCompletedFrame => "click_widget requires a completed frame",
        error.DuplicateId => "duplicate widget ID",
        error.MissingTarget => "unknown widget ID",
        error.InaccessibleTarget => "widget is disabled, clipped or covered",
    };
    for (events, out) |event, *e| {
        const p = switch (event) {
            .mouse_down, .mouse_up => |point| point,
            else => unreachable,
        };
        e.* = .{ .kind = if (event == .mouse_down) .mouse_down else .mouse_up, .x = p.x, .y = p.y, .text = null, .lines = 0, .key = 0 };
    }
    return null;
}

const Box = enum(c_int) {
    single,
    double,
    rounded,
    heavy,
    ascii,
    _,
    fn from(box: tui.BoxStyle) Box {
        return switch (box) {
            .single, .chars => .single,
            .double => .double,
            .rounded => .rounded,
            .heavy => .heavy,
            .ascii => .ascii,
        };
    }

    fn decode(box: Box) tui.BoxStyle {
        return switch (box) {
            .double => .double,
            .rounded => .rounded,
            .heavy => .heavy,
            .ascii => .ascii,
            else => .single,
        };
    }
};
const Style = extern struct {
    list_header: CellStyle,
    list_focused: CellStyle,
    list_selected: CellStyle,
    window_border: CellStyle,
    window_background: CellStyle,
    window_title: CellStyle,
    scrollbar_track: CellStyle,
    scrollbar_thumb: CellStyle,
    divider: CellStyle,
    button: CellStyle,
    button_focused: CellStyle,
    button_active: CellStyle,
    button_disabled: CellStyle,
    checkbox: CellStyle,
    checkbox_focused: CellStyle,
    checkbox_active: CellStyle,
    checkbox_disabled: CellStyle,
    input: CellStyle,
    input_focused: CellStyle,
    input_caret: CellStyle,
    input_selection: CellStyle,
    input_disabled: CellStyle,
    text: CellStyle,
    window_box: Box,
    divider_box: Box,
    list_selected_overrides: u8,
};

const attributes = .{ "fg", "bg", "bold", "dim", "italic", "underline", "strikethrough", "reverse" };

fn encodeStyle(style: *const tui.Style, out: *Style) void {
    inline for (@typeInfo(tui.Style).@"struct".field_names) |name| {
        if (@TypeOf(@field(style, name)) == tui.CellStyle)
            @field(out, name) = CellStyle.from(@field(style, name));
    }
    out.window_box = .from(style.window_box);
    out.divider_box = .from(style.divider_box);
    out.list_selected_overrides = 0;
    inline for (attributes, 0..) |name, bit| {
        if (@field(style.list_selected_overrides, name)) out.list_selected_overrides |= 1 << bit;
    }
}

export fn st_default_style(out: *Style) void {
    encodeStyle(&.{}, out);
}

export fn st_set_style(ctx: *Context, theme: *const Style) void {
    inline for (@typeInfo(tui.Style).@"struct".field_names) |name| {
        if (@TypeOf(@field(ctx.style, name)) == tui.CellStyle)
            @field(ctx.style, name) = @field(theme, name).decode();
    }
    ctx.style.window_box = theme.window_box.decode();
    ctx.style.divider_box = theme.divider_box.decode();
    inline for (attributes, 0..) |name, bit| {
        @field(ctx.style.list_selected_overrides, name) = theme.list_selected_overrides & (1 << bit) != 0;
    }
}

export fn st_draw_list(ctx: *Context) *tui.DrawList {
    return ctx.drawList();
}
const ClipMode = enum(c_int) {
    intersect,
    replace,
    full,
    _,
    fn decode(mode: ClipMode, area: Rect) tui.Clip {
        return switch (mode) {
            .replace => .{ .replace = area.rect() },
            .full => .full,
            else => .{ .intersect = area.rect() },
        };
    }
};
export fn st_push_clip_rect(ctx: *Context, area: Rect, mode: ClipMode) void {
    ctx.pushClipRectEx(mode.decode(area));
}
export fn st_pop_clip_rect(ctx: *Context) void {
    ctx.popClipRect();
}
export fn st_draw_push_clip_rect(list: *tui.DrawList, area: Rect, mode: ClipMode) void {
    list.pushClipRectEx(mode.decode(area));
}
export fn st_draw_pop_clip_rect(list: *tui.DrawList) void {
    list.popClipRect();
}
export fn st_draw_text(list: *tui.DrawList, x: i32, y: i32, bytes: [*:0]const u8, style: CellStyle) void {
    list.text(x, y, std.mem.span(bytes), style.decode());
}
export fn st_draw_line(list: *tui.DrawList, area: Rect, row: usize, bytes: [*:0]const u8, style: CellStyle, right: bool) void {
    const text = std.mem.span(bytes);
    if (right) {
        list.lineRight(area.rect(), row, text, style.decode());
    } else {
        list.line(area.rect(), row, text, style.decode());
    }
}
export fn st_draw_styled_text(list: *tui.DrawList, x: i32, y: i32, text: *const tui.Text, style: CellStyle) void {
    list.text(x, y, text.*, style.decode());
}
export fn st_draw_styled_line(list: *tui.DrawList, area: Rect, row: usize, text: *const tui.Text, style: CellStyle, right: bool) void {
    if (right) list.lineRight(area.rect(), row, text.*, style.decode()) else list.line(area.rect(), row, text.*, style.decode());
}
export fn st_draw_line_from_column(list: *tui.DrawList, area: Rect, row: usize, text: [*:0]const u8, style: CellStyle, column: usize) bool {
    return list.lineFromColumn(area.rect(), row, std.mem.span(text), style.decode(), column);
}
export fn st_draw_styled_line_from_column(list: *tui.DrawList, area: Rect, row: usize, text: *const tui.Text, style: CellStyle, column: usize) bool {
    return list.lineFromColumn(area.rect(), row, text.*, style.decode(), column);
}
export fn st_draw_apply_style(list: *tui.DrawList, area: Rect, attrs: Attributes) void {
    list.applyStyle(area.rect(), attrs.decode());
}
export fn st_draw_clear_rect(list: *tui.DrawList, area: Rect, bg: Color) void {
    list.clearRect(area.rect(), bg.decode());
}
export fn st_draw_fill_rect(list: *tui.DrawList, area: Rect, glyph: [*:0]const u8, style: CellStyle) void {
    list.fillRect(area.rect(), std.mem.span(glyph), style.decode());
}
export fn st_draw_rect(list: *tui.DrawList, area: Rect, box: Box, style: CellStyle) void {
    list.rect(area.rect(), box.decode(), style.decode());
}
export fn st_draw_hline(list: *tui.DrawList, x: i32, y: i32, length: i32, box: Box, style: CellStyle) void {
    list.hline(x, y, length, box.decode(), style.decode());
}
export fn st_draw_vline(list: *tui.DrawList, x: i32, y: i32, length: i32, box: Box, style: CellStyle) void {
    list.vline(x, y, length, box.decode(), style.decode());
}
const Split = extern struct { first: Rect, second: Rect };
const Axis = enum(c_int) { x, y, _ };
export fn st_split_ex(ctx: *Context, name: [*:0]const u8, axis: Axis, area: ?*const Rect, height: i32, initial: ?*const i32, first: i32, second: i32, resize: enum(c_int) { equal, keep_first, keep_second, _ }) Split {
    const s = ctx.split(std.mem.span(name), .{
        .axis = if (axis == .y) .y else .x,
        .area = if (area) |r| r.rect() else null,
        .height = height,
        .initial_cells = if (initial) |n| n.* else null,
        .min_first = first,
        .min_second = second,
        .resize = switch (resize) {
            .keep_first => .keep_first,
            .keep_second => .keep_second,
            else => .equal,
        },
    });
    return .{ .first = .from(s.first), .second = .from(s.second) };
}
export fn st_move_divider(ctx: *Context, axis: Axis, delta: i32) void {
    ctx.moveDivider(switch (axis) {
        .x => .x,
        .y => .y,
        else => return,
    }, delta);
}
const Viewport = extern struct { top: usize, max_top: usize };
const Range = extern struct { start: usize, end: usize, area: Rect };
export fn st_viewport_discard(state: *Viewport, count: usize) void {
    var scroll: tui.Viewport = .{ .top = state.top, .max_top = state.max_top };
    scroll.discard(count);
    state.top = scroll.top;
    state.max_top = scroll.max_top;
}
export fn st_wheel(ctx: *Context, area: Rect) i32 {
    return ctx.wheel(area.rect());
}
export fn st_scroll_wheel(ctx: *Context, area: Rect, top: usize, max_top: usize) usize {
    return ctx.scrollWheel(area.rect(), top, max_top);
}
const ViewportOptions = extern struct {
    wheel_area: ?*const Rect,
    scrollbar: Bar,
    keyboard: bool,
    follow: bool,
    to_end: bool,
};
export fn st_viewport_ex(ctx: *Context, area: Rect, state: *Viewport, count: usize, opts: ViewportOptions) Range {
    var scroll: tui.Viewport = .{ .top = state.top, .max_top = state.max_top };
    const visible = ctx.viewport(area.rect(), &scroll, count, .{
        .wheel_area = if (opts.wheel_area) |r| r.rect() else null,
        .scrollbar = opts.scrollbar.mode(),
        .keyboard = opts.keyboard,
        .follow = opts.follow,
        .to_end = opts.to_end,
    });
    state.* = .{ .top = scroll.top, .max_top = scroll.max_top };
    return .{ .start = visible.start, .end = visible.end, .area = .from(visible.area) };
}
const Row = extern struct { str_id: ?[*:0]const u8, int_id: u64, text: ?[*:0]const u8, styled: ?*const tui.Text, style: ?*const CellStyle };
const Result = extern struct {
    selected: usize,
    top: usize,
    has_selected: bool,
    submitted: bool,
    has_context_request: bool,
    context_index: usize,
    context_pos: Point,
};
const ListOptions = extern struct {
    header: ?[*:0]const u8,
    empty: ?[*:0]const u8,
    reveal: bool,
    navigate_from: ?*const u64,
};

export fn st_text_wrapped(ctx: *Context, text: [*:0]const u8) void {
    ctx.textWrapped(std.mem.span(text));
}
export fn st_styled_text_wrapped(ctx: *Context, text: *const tui.Text) void {
    ctx.textWrapped(text.*);
}

export fn st_begin_selectable_group(ctx: *Context, str_id: ?[*:0]const u8, int_id: u64, selected: bool, reveal: bool) bool {
    const key: tui.IdKey = if (str_id) |id| .{ .str = std.mem.span(id) } else .{ .int = int_id };
    return ctx.beginSelectableGroup(key, .{ .selected = selected, .reveal = reveal });
}
const SelectableResult = extern struct { rect: Rect, clicked: bool, activated: bool };
export fn st_end_selectable_group(ctx: *Context) SelectableResult {
    const result = ctx.endSelectableGroup();
    return .{ .rect = .from(result.rect), .clicked = result.clicked, .activated = result.activated };
}

export fn st_list(ctx: *Context, name: [*:0]const u8, area: Rect, input: ?[*]const Row, count: usize, selected: ?*const usize, opts: ListOptions) Result {
    const rows = ctx.scratch.allocator().alloc(tui.ListRow, count) catch oom();
    for (rows, 0..) |*row, i| {
        const r = input.?[i];
        const key: tui.IdKey = if (r.str_id) |id| .{ .str = std.mem.span(id) } else .{ .int = r.int_id };
        const style = if (r.style) |s| s.decode() else null;
        row.* = if (r.styled) |text|
            tui.ListRow.init(key, text.*, style)
        else
            tui.ListRow.init(key, std.mem.span(r.text.?), style);
    }
    const result = ctx.list(std.mem.span(name), area.rect(), rows, if (selected) |i| i.* else null, .{
        .header = if (opts.header) |h| std.mem.span(h) else null,
        .empty = if (opts.empty) |empty| std.mem.span(empty) else "",
        .reveal = opts.reveal,
        .navigate_from = if (opts.navigate_from) |id| id.* else null,
    });
    const request = result.context_request;
    return .{
        .selected = result.selected orelse 0,
        .top = result.top,
        .has_selected = result.selected != null,
        .submitted = result.submitted,
        .has_context_request = request != null,
        .context_index = if (request) |r| r.index else 0,
        .context_pos = if (request) |r| .{ .x = r.pos.x, .y = r.pos.y } else .{ .x = 0, .y = 0 },
    };
}

const Session = tui.HostedTerminal;
export fn st_session_create(alternate_screen: bool) ?*Session {
    const session = gpa.create(Session) catch oom();
    session.initWithOptions(gpa, .{ .alternate_screen = alternate_screen }) catch {
        gpa.destroy(session);
        return null;
    };
    return session;
}
export fn st_session_destroy(session: *Session) void {
    session.deinit();
    gpa.destroy(session);
}
export fn st_session_begin(session: *Session, ctx: *Context, w: i32, h: i32, now: u64, bytes: [*]const u8, len: usize) ?[*:0]const u8 {
    session.begin(ctx, w, h, now, bytes[0..len]) catch |err| return @errorName(err);
    return null;
}
export fn st_session_end(session: *Session, ctx: *Context) ?[*:0]const u8 {
    return st_end_frame(ctx, &session.target);
}
export fn st_session_output(session: *Session, reset: bool, len: *usize) ?[*]const u8 {
    const bytes = session.outputBytes(reset) catch return null;
    len.* = bytes.len;
    return bytes.ptr;
}

export fn st_input_text_multiline(ctx: *Context, name: [*:0]const u8, value: [*:0]const u8, area: Rect) InputTextResult {
    const result = ctx.inputTextMultiline(std.mem.span(name), std.mem.span(value), area.rect());
    return .from(result);
}
const Line = extern struct { data: [*]const u8, len: usize };
export fn st_wrap_text(ctx: *Context, text: [*:0]const u8, width: i32, count: *usize) [*]const Line {
    const rows = ctx.wrapText(std.mem.span(text), width);
    const lines = ctx.scratch.allocator().alloc(Line, rows.len) catch oom();
    for (lines, rows) |*line, row| line.* = .{ .data = if (row.len == 0) "" else row.ptr, .len = row.len };
    count.* = lines.len;
    return lines.ptr;
}
