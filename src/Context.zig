const std = @import("std");
const field = @import("text_input.zig");
const splits_api = @import("split.zig");
const child = @import("child.zig");
const scrollbar = @import("scrollbar.zig");
pub const ChildOptions = child.Options;
const panes = @import("panes.zig");
const rich_text = @import("rich_text.zig");
const grid = @import("grid.zig");
const oom = grid.oom;
const Allocator = std.mem.Allocator;
const Context = @This();
pub const DrawList = @import("DrawList.zig");
const FocusPaint = DrawList.FocusPaint;

pub const Id = u64;
pub const IdKey = union(enum) { int: u64, str: []const u8 };
const Window = @import("window.zig").Window;
pub const PopupOptions = @import("window.zig").Options;

pub const Key = @import("key.zig").Key;
pub const context_menu_key: Key = .shift(.f10);
pub const Cond = enum { always, once, appearing };
pub const Options = struct {
    id: ?IdKey = null,
    shortcut: ?Key = null,
    /// Set to false to keep clicks and `shortcut` without taking keyboard focus.
    tab_stop: bool = true,
};
pub const InputOptions = struct { id: ?IdKey = null, area: ?grid.Rect = null, width: i32 = 16, max_bytes: ?usize = null, select_all_on_focus: bool = true, select_all: bool = false };
pub const InputTextResult = field.Result;
pub const FixedInputOptions = struct { id: ?IdKey = null, area: ?grid.Rect = null, width: i32 = 16, select_all_on_focus: bool = true, select_all: bool = false };
pub const EditResult = struct { changed: bool, submitted: bool, clipboard_error: ?anyerror = null };
const TextBufferView = @import("text_buffer.zig").TextBufferView;
pub const Event = union(enum) {
    key: Key,
    text: []const u8,
    paste: []const u8,
    mouse_down: grid.Point,
    mouse_up: grid.Point,
    mouse_drag: grid.Point,
    right_down: grid.Point,
    right_up: grid.Point,
    wheel: struct { pos: grid.Point, lines: i32 },

    pub fn press(stroke: Key) Event {
        return .{ .key = stroke };
    }

    pub fn is(self: Event, stroke: Key) bool {
        return self == .key and self.key == stroke;
    }

    /// Internal only. Terminals can report a printable key as a single Unicode scalar.
    pub fn shortcutKey(self: Event) ?Key {
        const bytes = switch (self) {
            .key => |key| return key,
            .text => |bytes| bytes,
            else => return null,
        };
        if (bytes.len == 0 or bytes.len > 4 or !std.unicode.utf8ValidateSlice(bytes)) return null;
        if ((std.unicode.utf8ByteSequenceLength(bytes[0]) catch return null) != bytes.len) return null;
        return .char(std.unicode.utf8Decode(bytes) catch return null);
    }
};

/// The terminal runners supply this automatically. Custom hosts pass
/// `.clipboard = Clipboard.init(&host)` to `beginFrame` and keep `host`
/// alive until `endFrame` or `abortFrame`.
pub const Clipboard = struct {
    host: *anyopaque,
    write: *const fn (*anyopaque, []const u8) anyerror!void,
    request_paste: ?*const fn (*anyopaque) anyerror!void = null,

    /// Implement `pub fn copyToClipboard(self: *Host, bytes: []const u8) !void`.
    /// Consume or copy `bytes` before returning. Cut removes the selection
    /// only if this call succeeds.
    ///
    /// Optionally implement `pub fn requestPaste(self: *Host) !void` to handle
    /// Ctrl+V. Start the read and return. Pass `.{ .paste = text }` in a later
    /// frame's `events` when the text arrives. `beginFrame` copies the text.
    pub fn init(host: anytype) Clipboard {
        const Adapter = struct {
            fn write(ptr: *anyopaque, bytes: []const u8) !void {
                const sink: @TypeOf(host) = @ptrCast(@alignCast(ptr));
                try sink.copyToClipboard(bytes);
            }

            fn requestPaste(ptr: *anyopaque) !void {
                const source: @TypeOf(host) = @ptrCast(@alignCast(ptr));
                try source.requestPaste();
            }
        };
        return .{
            .host = host,
            .write = Adapter.write,
            .request_paste = if (@hasDecl(@TypeOf(host.*), "requestPaste")) Adapter.requestPaste else null,
        };
    }
};

pub const FrameInput = struct {
    clipboard: ?Clipboard = null,
    size: grid.Size,
    width_method: grid.WidthMethod = .unicode,
    events: []const Event = &.{},
    now: u64 = 0, // Host-supplied monotonic nanoseconds.
};

pub const Style = struct {
    const default_focus: grid.CellStyle = .{ .fg = .{ .index = 15 }, .bg = .{ .index = 4 }, .bold = true };
    const default_active: grid.CellStyle = .{ .fg = .{ .index = 15 }, .bg = .{ .index = 4 }, .bold = true, .underline = true };

    list_header: grid.CellStyle = .{ .bold = true, .fg = .{ .index = 6 } },
    list_focused: grid.CellStyle = .{ .bold = true, .fg = .{ .index = 0 }, .bg = .{ .index = 6 } },
    list_selected: grid.CellStyle = .{ .bold = true, .fg = .{ .index = 15 }, .bg = .{ .index = 4 } },
    list_selected_overrides: panes.Overrides = .{ .fg = true, .bg = true },
    window_box: grid.BoxStyle = .single,
    window_border: grid.CellStyle = .{ .fg = .{ .index = 117 } },
    window_background: grid.CellStyle = .{ .bg = .{ .index = 236 } },
    window_title: grid.CellStyle = .{ .bold = true, .fg = .{ .index = 15 }, .bg = .{ .index = 25 } },
    scrollbar_track: grid.CellStyle = .{ .fg = .{ .index = 238 } },
    scrollbar_thumb: grid.CellStyle = .{ .fg = .{ .index = 6 } },
    divider_box: grid.BoxStyle = .single,
    divider: grid.CellStyle = .{ .fg = .{ .index = 6 } },
    button: grid.CellStyle = .{},
    button_focused: grid.CellStyle = default_focus,
    button_active: grid.CellStyle = default_active,
    button_disabled: grid.CellStyle = .{ .dim = true },
    checkbox: grid.CellStyle = .{},
    checkbox_focused: grid.CellStyle = default_focus,
    checkbox_active: grid.CellStyle = default_active,
    checkbox_disabled: grid.CellStyle = .{ .dim = true },
    input: grid.CellStyle = .{ .fg = .{ .index = 252 }, .bg = .{ .index = 235 } },
    input_focused: grid.CellStyle = .{ .fg = .{ .index = 255 }, .bg = .{ .index = 238 }, .bold = false },
    input_caret: grid.CellStyle = .{ .fg = .{ .index = 234 }, .bg = .{ .index = 117 } },
    /// Style for selected text in single-line and multiline fields.
    input_selection: grid.CellStyle = .{ .fg = .{ .index = 255 }, .bg = .{ .index = 25 } },
    input_disabled: grid.CellStyle = .{ .fg = .{ .index = 252 }, .bg = .{ .index = 235 }, .dim = true },
    text: grid.CellStyle = .{},
};

pub const Conflict = struct { id: Id, first: grid.Rect, duplicate: grid.Rect };
pub const Scope = enum { id, disabled, popup, child, selectable, clip, draw_clip };
pub const ScopeError = struct { open: ?Scope, closing: ?Scope };

const Parent = struct { scope: Scope, seed: Id, disabled: bool, clip: ?SavedClip = null };

pub const Clip = union(enum) {
    intersect: grid.Rect,
    replace: grid.Rect,
    full,

    fn resolve(self: Clip, previous: grid.Rect, screen: grid.Rect) grid.Rect {
        return switch (self) {
            .intersect => |r| previous.intersect(r),
            .replace => |r| screen.intersect(r),
            .full => screen,
        };
    }
};

const SavedClip = struct {
    list: *DrawList,
    draw: grid.Rect,
    mode: Clip,
    hit: grid.Rect,
};
const FieldKind = enum { none, single, multiline };
const Binding = struct {
    key: Key,
    owner: Id,
    kind: enum { item, pane },
};

const Target = struct {
    // Pointer targets keep their own IDs. The row owns the fallback menu
    // and the child surface owns keyboard navigation for all its rows.
    const Group = struct {
        surface: Id,
        row: Id,
        selected: bool = false,
        clicked: bool = false,

        fn forControl(pane: ?*child.Frame, kind: FieldKind) ?Group {
            // Editable fields must remain independently focusable.
            if (kind != .none) return null;
            const frame = pane orelse return null;
            const group = frame.group orelse return null;
            return .{ .surface = frame.surface.?, .row = group.id };
        }
    };
    group: ?Group = null,
    pointer_only: bool,
    depth: usize,
    region: bool,
    owner: ?Id,
    layout: grid.Rect,
    id: Id,
    bounds: grid.Rect,
    field_kind: FieldKind,
    list: ?struct { top: usize, height: usize, navigate_from: ?Id, selected_id: ?Id } = null,

    fn isTabStop(self: *const Target) bool {
        return !self.pointer_only and self.group == null;
    }
};

pub fn drawList(self: *Context) *DrawList {
    std.debug.assert(self.in_frame);
    return &self.window.list;
}

/// Restrict both rendering and widget interaction in screen coordinates.
pub fn pushClipRect(self: *Context, area: grid.Rect) void {
    self.pushClipRectEx(.{ .intersect = area });
}

pub fn pushClipRectEx(self: *Context, mode: Clip) void {
    self.pushClip(self.drawList(), .clip, mode);
}

pub fn popClipRect(self: *Context) void {
    self.popClip(self.drawList(), .clip);
}

/// Internal only. Widget and draw-only clips share the context scope stack.
pub fn pushClip(self: *Context, draw: *DrawList, scope: Scope, mode: Clip) void {
    const win = self.window;
    const screen: grid.Rect = .{ .x = 0, .y = 0, .width = self.size.width, .height = self.size.height };
    self.push(scope).clip = .{ .list = draw, .draw = draw.clip, .mode = mode, .hit = win.hit_clip };
    draw.clip = mode.resolve(draw.clip, screen);
    if (scope == .clip) {
        win.hit_clip = mode.resolve(win.hit_clip, screen);
        // Events outside a popup belong to its dismissal policy, even when
        // a full or replacement clip lets the application paint there.
        if (win.depth > 0) win.hit_clip = win.hit_clip.intersect(self.popups.items[win.depth - 1].bounds);
    }
}

/// Internal only. Restore the clip on the list that pushed it.
pub fn popClip(self: *Context, draw: *DrawList, scope: Scope) void {
    const parent = self.pop(scope) orelse return;
    const saved = parent.clip orelse unreachable;
    if (saved.list != draw) {
        self.scope_error = .{ .open = scope, .closing = scope };
        return;
    }
    draw.clip = saved.draw;
    if (scope == .clip) self.window.hit_clip = saved.hit;
}

// Navigation may reach beyond a scrolling viewport, and a divider may join
// its enclosing border. Both still respect clips pushed inside this pane.
// A replacement or full clip supersedes all earlier restrictions.
fn paneClip(self: *const Context, comptime purpose: enum { navigation, junction }, area: grid.Rect) grid.Rect {
    var result = area;
    var i = self.scopes.items.len;
    while (i > 0) {
        i -= 1;
        const parent = self.scopes.items[i];
        if (parent.scope == .child or parent.scope == .popup) break;
        if (purpose == .navigation and parent.scope == .draw_clip) continue;
        const saved = parent.clip orelse continue;
        if (saved.list != &self.window.list) continue;
        switch (saved.mode) {
            .intersect => |r| result = result.intersect(r),
            .replace => |r| return result.intersect(r),
            .full => return result,
        }
    }
    if (purpose == .navigation) return result;
    return result.intersect(if (self.window.pane) |pane| pane.parent_clip else self.window.outer);
}

const Route = struct {
    focused: ?Id = null,
    caret: field.Caret = .{},
    resume_index: ?usize = null,
    pointer: ?grid.Point = null,
    held: ?Id = null,
    held_row: ?Id = null,
    right_press: ?struct { id: Id, pos: grid.Point, row: ?Id = null } = null,
    last_click: ?struct { row: Id, time: u64, pos: grid.Point } = null,
    dragging: ?Id = null,
    scroll_drag: ?scrollbar.Drag = null,
    activate: ?Id = null,
    release: ?grid.Point = null,
};

// Only the deepest popup owns input. Its parent route is suspended until
// dismissal. The frame copy is published together with the hit targets.
const Popup = struct {
    id: Id,
    parent_route: Route,
    anchor: ?grid.Point = null,
    bounds: grid.Rect = .{ .x = 0, .y = 0, .width = 0, .height = 0 },
    outside_press: bool = false,
    right_outside: bool = false,
    dismiss_key: ?Key = null,
    close_outside: bool = false,
    close_unhandled: bool = false,
    closing: bool = false,
    submitted: bool = false,
    appearing: bool = true,
};

retained: std.ArrayList(Popup) = .empty,
popups: std.ArrayList(Popup) = .empty,
keyboard_targets: []const Target = &.{},
has_pointer_only_targets: bool = false,

gpa: Allocator,
scratch: std.heap.ArenaAllocator,
style: Style = .{},
now: u64 = 0,
width_method: grid.WidthMethod = .unicode,
size: grid.Size = .{ .width = 0, .height = 0 },
/// Terminal runners quit on Ctrl+C by default. Set to false to route it as a shortcut.
quit_on_ctrl_c: bool = true,
/// Changes take effect at the next beginFrame.
edit_bindings: field.EditBindings = .{},
frame_edit_bindings: field.EditBindings = .{},
quit: bool = false,
in_frame: bool = false,
started: bool = false,
completed_frame: bool = false,
had_input: bool = false,
follow_up: bool = false,
deadline: ?u64 = null,
frame_deadline: ?u64 = null,
clipboard: ?Clipboard = null,

// Only a successfully rendered frame publishes hit regions and input state.
previous: std.ArrayList(Target) = .empty,
current: std.ArrayList(Target) = .empty,
route: Route = .{},
before: Route = .{},
queue: std.ArrayList(Event) = .empty,
head: usize = 0,
edit_target: ?Id = null,
edits: []const Event = &.{},
unclaimed: ?Key = null,
routed: ?Binding = null,
bindings: std.ArrayList(Binding) = .empty,
next_bindings: std.ArrayList(Binding) = .empty,
generation: u64 = 0,
transition: ?Event = null,
navigation: ?struct { target: Id, key: Key } = null,
focus_next: ?Cond = null,
// Keep at most two possible focus highlights until all shortcuts have run.
arrow_target: ?Id = null,
arrow_paint: ?FocusPaint = null,
focused_once: std.AutoHashMapUnmanaged(Id, void) = .empty,
splits: std.AutoHashMapUnmanaged(Id, splits_api.State) = .empty,

frame_number: u64 = 0,
children: std.AutoHashMapUnmanaged(Id, child.State) = .empty,
child_frames: std.ArrayList(*child.Frame) = .empty,
window: *Window = undefined,
scopes: std.ArrayList(Parent) = .empty,
scope_error: ?ScopeError = null,
seed: Id = 0,
disabled: bool = false,
seen: std.AutoHashMapUnmanaged(Id, grid.Rect) = .empty,
conflicts: std.ArrayList(Conflict) = .empty,

pub fn init(gpa: Allocator) Context {
    return .{ .gpa = gpa, .scratch = std.heap.ArenaAllocator.init(gpa) };
}

pub fn deinit(self: *Context) void {
    self.retained.deinit(self.gpa);
    self.children.deinit(self.gpa);
    self.splits.deinit(self.gpa);
    self.focused_once.deinit(self.gpa);
    self.previous.deinit(self.gpa);
    self.current.deinit(self.gpa);
    self.bindings.deinit(self.gpa);
    self.next_bindings.deinit(self.gpa);
    for (self.queue.items) |event| self.freeEvent(event);
    self.queue.deinit(self.gpa);
    self.scratch.deinit();
}

pub fn requestQuit(self: *Context) void {
    self.quit = true;
}

pub fn quitRequested(self: *const Context) bool {
    return self.quit;
}

/// Default arrow movement commits at endFrame, after the last shortcut can claim it.
pub fn focusedId(self: *const Context) ?Id {
    return self.route.focused;
}

pub fn idConflicts(self: *const Context) []const Conflict {
    return self.conflicts.items;
}

pub const Stats = extern struct {
    frame_number: u64,
    interactive_items: usize,
    draw_commands: usize,
    id_conflicts: usize,
    frame_arena_capacity: usize,
    child_states: usize,
    split_states: usize,
    focus_once_ids: usize,
    queued_events: usize,
};

/// Available after successful endFrame until the next beginFrame. Arena capacity
/// counts reserved scratch bytes, excluding framebuffer and persistent storage.
pub fn stats(self: *const Context) ?Stats {
    if (!self.completed_frame) return null;
    var commands: usize = 0;
    var layer: ?*Window = self.window;
    while (layer) |win| : (layer = win.child) commands += win.list.commands.items.len;
    return .{
        .frame_number = self.frame_number,
        .interactive_items = self.previous.items.len,
        .draw_commands = commands,
        .id_conflicts = self.conflicts.items.len,
        .frame_arena_capacity = self.scratch.queryCapacity(),
        .child_states = self.children.count(),
        .split_states = self.splits.count(),
        .focus_once_ids = self.focused_once.count(),
        .queued_events = self.queue.items.len - self.head,
    };
}

/// Resolve a scoped ID against the completed frame. Feed these events through
/// ordinary input routing so the application observes both press and release.
pub fn clickWidget(self: *const Context, id: Id) error{ NoCompletedFrame, DuplicateId, MissingTarget, InaccessibleTarget }![2]Event {
    if (!self.completed_frame) return error.NoCompletedFrame;
    for (self.conflicts.items) |conflict| {
        if (conflict.id == id) return error.DuplicateId;
    }
    const depth = self.retained.items.len;
    for (self.previous.items) |target| {
        if (target.id != id) continue;
        const r = target.bounds;
        if (target.depth != depth or r.width <= 0 or r.height <= 0) return error.InaccessibleTarget;
        const p: grid.Point = .{ .x = r.x + @divTrunc(r.width, 2), .y = r.y + @divTrunc(r.height, 2) };
        const hit_target = hitAt(self.previous.items, depth, p) orelse return error.InaccessibleTarget;
        if (hit_target.id != id) return error.InaccessibleTarget;
        return .{ .{ .mouse_down = p }, .{ .mouse_up = p } };
    }
    if (self.seen.contains(id)) return error.InaccessibleTarget;
    return error.MissingTarget;
}

/// True during a draw that processes queued input, including editor batches
/// and events consumed by popups. Independent of routing and widget order.
pub fn hadInput(self: *const Context) bool {
    return self.in_frame and self.had_input;
}

pub fn hasPendingInput(self: *const Context) bool {
    return self.head < self.queue.items.len;
}

/// Immediate work excludes future deadlines. Manual callers still draw one frame at a time.
pub fn framePending(self: *const Context) bool {
    return !self.quit and (!self.started or self.follow_up or self.hasPendingInput());
}

pub const ReplayOptions = struct {
    events: []const Event = &.{},
    now: u64 = 0,
    clipboard: ?Clipboard = null,
};

/// Draw at a fixed time until immediate work is drained or the app quits.
/// Calls `draw(app, ctx)` once per frame. It may return `void` or `!void`.
/// The events are submitted once. The clipboard host must outlive the call.
pub fn replay(self: *Context, fb: *grid.Framebuffer, app: anytype, comptime draw: anytype, opts: ReplayOptions) !void {
    var events = opts.events;
    while (!self.quitRequested()) {
        self.beginFrame(.{
            .size = fb.size(),
            .width_method = fb.screen.width_method,
            .events = events,
            .now = opts.now,
            .clipboard = opts.clipboard,
        });
        {
            errdefer self.abortFrame();
            const result = draw(app, self);
            if (@TypeOf(result) != void) try result;
        }
        try self.endFrame(fb);
        if (!self.framePending()) break;
        events = &.{};
    }
}

/// Earliest requested time in nanoseconds on the same clock as FrameInput.now.
pub fn nextWake(self: *const Context) ?u64 {
    return self.deadline;
}

/// Write immediately. Aborting the frame cannot undo a clipboard write.
pub fn copyToClipboard(self: *Context, bytes: []const u8) !void {
    std.debug.assert(self.in_frame);
    const sink = self.clipboard orelse return error.ClipboardUnavailable;
    try sink.write(sink.host, bytes);
}

pub fn copyToClipboardFmt(self: *Context, comptime fmt: []const u8, args: anytype) !void {
    try self.copyToClipboard(std.fmt.allocPrint(self.scratch.allocator(), fmt, args) catch oom());
}

pub fn wakeAt(self: *Context, deadline_ns: u64) void {
    std.debug.assert(self.in_frame);
    self.frame_deadline = @min(self.frame_deadline orelse deadline_ns, deadline_ns);
}

pub fn wakeAfter(self: *Context, delay_ns: u64) void {
    self.wakeAt(self.now +| delay_ns);
}

fn freeEvent(self: *Context, event: Event) void {
    switch (event) {
        .text, .paste => |s| self.gpa.free(s),
        else => {},
    }
}

/// Queue incoming events. The initial draw and the draw after each input
/// transition consume no events. Use `framePending()` to drain pending work.
pub fn beginFrame(self: *Context, input: FrameInput) void {
    std.debug.assert(!self.in_frame);
    self.in_frame = true;
    self.generation +%= 1;
    self.next_bindings.clearRetainingCapacity();
    self.routed = null;
    self.completed_frame = false;
    self.clipboard = input.clipboard;
    self.size = input.size;
    self.width_method = input.width_method;
    self.now = input.now;
    self.frame_deadline = null;
    _ = self.scratch.reset(.retain_capacity);
    self.window = Window.root(self, input.size, input.width_method);
    self.conflicts = .empty;
    self.seen = .empty;
    self.child_frames = .empty;
    self.scopes = .empty;
    self.scope_error = null;
    const arena = self.scratch.allocator();
    self.popups = .empty;
    self.popups.appendSlice(arena, self.retained.items) catch oom();
    for (self.popups.items) |*popup| {
        popup.submitted = false;
        popup.appearing = false;
    }
    self.keyboard_targets = self.previous.items;
    if (self.popups.items.len != 0 or self.has_pointer_only_targets) {
        var eligible_targets: std.ArrayList(Target) = .empty;
        for (self.previous.items) |target| {
            if (target.isTabStop() and target.depth == self.popups.items.len) eligible_targets.append(arena, target) catch oom();
        }
        self.keyboard_targets = eligible_targets.items;
    }
    self.current.clearRetainingCapacity();

    // Release consumed payloads only after the previous draw has finished.
    self.edit_target = null;
    self.edits = &.{};
    self.frame_edit_bindings = self.edit_bindings;
    self.unclaimed = null;
    self.navigation = null;
    self.arrow_target = null;
    self.arrow_paint = null;
    self.focus_next = null;
    self.transition = null;
    if (self.head > 0 and self.head >= self.queue.items.len / 2) {
        for (self.queue.items[0..self.head]) |event| self.freeEvent(event);
        const tail = self.queue.items[self.head..];
        std.mem.copyForwards(Event, self.queue.items[0..tail.len], tail);
        self.queue.items.len = tail.len;
        self.head = 0;
    }
    for (input.events) |event| self.queue.append(self.gpa, switch (event) {
        .text => |s| .{ .text = self.gpa.dupe(u8, s) catch oom() },
        .paste => |s| .{ .paste = self.gpa.dupe(u8, s) catch oom() },
        else => event,
    }) catch oom();
    self.before = self.route;
    // Let the application submit the resulting controls and shortcuts before
    // routing the next transition. Layout redraws alone must not block input.
    self.had_input = self.started and !self.had_input and self.hasPendingInput();
    self.follow_up = self.had_input;
    if (self.had_input) {
        const first = self.queue.items[self.head];
        if (first != .mouse_down and first != .mouse_up) self.route.last_click = null;
        // Resolve ownership before any shortcut can run, even if drawn first.
        if (self.frame_edit_bindings.handles(first, true)) {
            for (self.keyboard_targets) |target| {
                if (target.id != self.route.focused or target.field_kind == .none or !self.frame_edit_bindings.handles(first, target.field_kind == .multiline)) continue;
                self.edit_target = target.id;
                const start = self.head;
                while (self.hasPendingInput()) {
                    const e = self.queue.items[self.head];
                    if (!self.frame_edit_bindings.handles(e, target.field_kind == .multiline)) break;
                    self.head += 1;
                    if (e.is(.enter)) break;
                }
                self.edits = self.queue.items[start..self.head];
                return;
            }
        }
        if (self.consumeOutside(first)) {
            self.head += 1;
            return;
        }
        self.transition = first;
        self.dispatch(first);
        if (self.unclaimed) |key| {
            if (self.resolveShortcut(key)) |binding| {
                // A missing recipient drops its key, including arrow navigation.
                self.routed = binding;
                self.unclaimed = null;
                self.arrow_target = null;
            }
        }
        if (self.route.focused != self.before.focused) self.route.caret = .{ .select_on_focus = first == .key };
        self.head += 1;
    }
}

fn hit(self: *const Context, p: grid.Point) ?*const Target {
    if (p.x < 0 or p.y < 0 or p.x >= self.size.width or p.y >= self.size.height) return null;
    return hitAt(self.previous.items, self.popups.items.len, p);
}

fn hitAt(targets: []const Target, depth: usize, p: grid.Point) ?*const Target {
    var surface: ?*const Target = null;
    for (targets) |*item| {
        if (item.depth != depth) continue;
        if (!item.bounds.contains(p)) continue;
        if (item.region) surface = item else return item;
    }
    return surface;
}

// Single-line controls. Prefer the nearest row, then the closest horizontal center.
fn arrowTarget(self: *const Context, direction: Key) ?Id {
    var best: ?Id = null;
    const targets = self.keyboard_targets;
    const origin = for (targets) |target| {
        if (target.id == self.route.focused) break target.layout;
    } else return null;
    var best_row: u32 = std.math.maxInt(u32);
    var best_x: u64 = std.math.maxInt(u64);
    for (targets) |target| {
        const r = target.layout;
        const dy = r.y -| origin.y;
        const dx = 2 * (@as(i64, r.x) - origin.x) + r.width - origin.width;
        const matches = switch (direction) {
            .up => dy < 0,
            .down => dy > 0,
            .left => dy == 0 and dx < 0,
            .right => dy == 0 and dx > 0,
            else => unreachable,
        };
        if (!matches or @abs(dy) > best_row or (@abs(dy) == best_row and @abs(dx) >= best_x)) continue;
        best_row = @abs(dy);
        best_x = @abs(dx);
        best = target.id;
    }
    return best;
}

fn dispatchKey(self: *Context, key: Key) void {
    const targets = self.keyboard_targets;
    switch (key) {
        .tab, Key.shift(.tab) => {
            if (targets.len == 0) return;
            const forward = key == .tab;
            // A disabled item leaves a gap at the old tab position.
            var index = @min(self.route.resume_index orelse 0, targets.len);
            for (targets, 0..) |item, i| {
                if (item.id == self.route.focused) {
                    index = if (forward) i + 1 else i;
                    break;
                }
            }
            if (!forward) index = if (index == 0) targets.len - 1 else index - 1;
            if (index == targets.len) index = 0;
            self.route.focused = targets[index].id;
        },
        .up, .down, .page_up, .page_down, .home, .end => {
            for (targets) |target| {
                const state = target.list orelse continue;
                if (target.id == self.route.focused or
                    (state.navigate_from != null and state.navigate_from == self.route.focused))
                {
                    self.navigation = .{ .target = target.id, .key = key };
                    return;
                }
            }
            self.unclaimed = key;
            if (key == .up or key == .down) self.arrow_target = self.arrowTarget(key);
        },
        .left, .right => {
            self.unclaimed = key;
            self.arrow_target = self.arrowTarget(key);
        },
        .enter, .space => {
            for (targets) |target| {
                if (target.id != self.route.focused) continue;
                if (target.region or (key == .space and target.list != null)) break;
                self.route.activate = target.id;
                return;
            }
            self.unclaimed = key;
        },
        else => self.unclaimed = key.canonical(),
    }
}

fn dispatch(self: *Context, event: Event) void {
    switch (event) {
        .key => |key| self.dispatchKey(key),
        .text => self.unclaimed = event.shortcutKey(),
        .paste => {},
        .right_down => |p| {
            self.route.pointer = p;
            self.route.right_press = if (self.hit(p)) |target| .{ .id = target.id, .pos = p } else null;
        },
        .right_up => |p| {
            self.route.pointer = p;
            self.route.right_press = null;
        },
        .mouse_drag => |p| self.route.pointer = p,
        .wheel => |step| self.route.pointer = step.pos,
        .mouse_down => |p| {
            self.route.pointer = p;
            if (self.route.last_click) |last| {
                if (!std.meta.eql(last.pos, p)) self.route.last_click = null;
            }
            self.route.scroll_drag = null;
            self.route.dragging = null;
            self.route.held_row = null;
            const target = self.hit(p);
            self.route.held = if (target) |item| item.id else null;
            if (target) |item| {
                if (!item.pointer_only) self.route.focused = if (item.group) |group| group.surface else item.id;
            }
        },
        .mouse_up => |p| {
            self.route.pointer = p;
            const target = self.hit(p);
            if (target != null and self.route.held == target.?.id) {
                self.route.activate = self.route.held;
                self.route.release = p;
            }
            self.route.held = null;
        },
    }
}

fn finishFrame(self: *Context) void {
    self.clipboard = null;
    self.in_frame = false;
    self.seed = 0;
    self.disabled = false;
    self.scopes.clearRetainingCapacity();
}

/// Discard an interrupted draw without publishing its cells or hit targets.
pub fn abortFrame(self: *Context) void {
    std.debug.assert(self.in_frame);
    self.route = self.before;
    self.finishFrame();
}

pub fn endFrame(self: *Context, fb: *grid.Framebuffer) error{ UnbalancedScope, SizeMismatch }!void {
    std.debug.assert(self.in_frame);
    defer self.finishFrame();
    errdefer self.route = self.before;
    if (self.scope_error == null and self.scopes.items.len > 0)
        self.scope_error = .{ .open = self.scopes.items[self.scopes.items.len - 1].scope, .closing = null };
    if (self.scope_error != null) return error.UnbalancedScope;
    if (!std.meta.eql(self.size, fb.size())) return error.SizeMismatch;

    // A popup omitted by the application must not block input indefinitely.
    while (self.popups.getLastOrNull()) |popup| {
        if (popup.submitted) break;
        self.dropPopup();
    }

    // A late shortcut can still claim the arrow. Commit only a submitted destination.
    if (self.unclaimed != null and self.hasTabStop(self.arrow_target)) {
        self.route.focused = self.arrow_target;
        self.route.caret = .{ .select_on_focus = true };
        if (self.arrow_paint) |paint| paint.list.focus_paint = paint;
    }
    if (self.route.focused != self.before.focused) self.revealFocus();

    fb.screen.width_method = self.width_method;
    fb.clear();
    var layer: ?*Window = self.window;
    while (layer) |win| : (layer = win.child) {
        if (win.child == null) {
            if (win.splits.movement != null) {
                for (self.current.items) |target| {
                    if (target.depth != win.depth or target.id != self.route.focused) continue;
                    if (win.splits.applyMove(target.bounds, &self.splits)) self.follow_up = true;
                    break;
                }
            }
        }
        win.list.render(fb, win.child == null);
    }
    self.retained.clearRetainingCapacity();
    self.retained.appendSlice(self.gpa, self.popups.items) catch oom();
    self.frame_number +%= 1;
    for (self.child_frames.items) |frame| {
        frame.state.frame = self.frame_number;
        for (self.current.items[frame.target_start..frame.target_end.?]) |target| {
            if (target.depth == frame.depth and target.id == self.route.focused) {
                frame.state.last_focus = target.id;
                frame.state.caret = self.route.caret;
                break;
            }
        }
        self.children.put(self.gpa, frame.id, frame.state) catch oom();
    }
    // Discard all hit targets belonging to closed layers.
    self.has_pointer_only_targets = false;
    var n: usize = 0;
    for (self.current.items) |target| {
        if (target.depth > self.popups.items.len) continue;
        if (!target.isTabStop()) self.has_pointer_only_targets = true;
        self.current.items[n] = target;
        n += 1;
    }
    self.current.shrinkRetainingCapacity(n);
    if (self.transition != null and self.transition.? == .mouse_up) {
        self.route.dragging = null;
        self.route.scroll_drag = null;
        self.route.held_row = null;
    }
    self.route.activate = null;
    self.route.release = null;
    if (!self.hasTabStop(self.route.focused)) {
        self.route.focused = null;
    } else self.route.resume_index = null;
    if (self.currentTarget(self.route.held) == null) self.route.held = null;
    // Give even a late shortcut a chance to bind Shift+Space. Reuse its
    // queue slot so the edit precedes any text already waiting behind it.
    if (self.unclaimed == Key.shift(.space) and self.route.focused == self.before.focused and
        isTextField(self.keyboard_targets, self.route.focused) and isTextField(self.current.items, self.route.focused))
    {
        self.head -= 1;
        self.queue.items[self.head] = .press(.space);
    }
    std.mem.swap(std.ArrayList(Binding), &self.bindings, &self.next_bindings);
    std.mem.swap(std.ArrayList(Target), &self.current, &self.previous);
    self.deadline = self.frame_deadline;
    self.started = true;
    self.completed_frame = true;
}

fn isTextField(targets: []const Target, id: ?Id) bool {
    for (targets) |target| if (target.id == id) return target.field_kind != .none;
    return false;
}

fn currentTarget(self: *const Context, id: ?Id) ?*const Target {
    if (id == null) return null;
    for (self.current.items) |*item| if (item.depth == self.popups.items.len and item.id == id) return item;
    return null;
}

fn hasTabStop(self: *const Context, id: ?Id) bool {
    const target = self.currentTarget(id) orelse return false;
    return target.isTabStop();
}

/// The last submitted widget's scoped ID, including clipped and disabled items.
/// Plain text has no ID. Drawing commands and ID scopes leave the result alone.
pub fn getItemId(self: *const Context) ?Id {
    return if (self.in_frame) self.window.last_item_id else null;
}

pub fn getId(self: *const Context, key: IdKey) Id {
    return switch (key) {
        .int => |n| std.hash.Wyhash.hash(self.seed ^ 1, std.mem.asBytes(&n)),
        .str => |s| std.hash.Wyhash.hash(self.seed, s),
    };
}

fn push(self: *Context, scope: Scope) *Parent {
    std.debug.assert(self.in_frame);
    const parent = self.scopes.addOne(self.scratch.allocator()) catch oom();
    parent.* = .{ .scope = scope, .seed = self.seed, .disabled = self.disabled };
    return parent;
}

fn pop(self: *Context, scope: Scope) ?Parent {
    std.debug.assert(self.in_frame);
    if (self.scope_error != null) return null;
    const top = self.scopes.getLastOrNull();
    if (top == null or top.?.scope != scope) {
        self.scope_error = .{
            .open = if (top) |parent| parent.scope else null,
            .closing = scope,
        };
        return null;
    }
    const parent = self.scopes.pop().?;
    self.seed = parent.seed;
    self.disabled = parent.disabled;
    return parent;
}

pub fn pushId(self: *Context, key: IdKey) void {
    _ = self.push(.id);
    self.seed = self.getId(key);
}

pub fn popId(self: *Context) void {
    _ = self.pop(.id);
}

pub fn beginDisabled(self: *Context, condition: bool) void {
    _ = self.push(.disabled);
    self.disabled = self.disabled or condition;
}

pub fn endDisabled(self: *Context) void {
    _ = self.pop(.disabled);
}

fn windowRoute(self: *const Context) Route {
    return if (self.active()) self.route else self.popups.items[self.window.depth].parent_route;
}

fn active(self: *const Context) bool {
    return self.window.depth == self.popups.items.len;
}

fn appearing(self: *const Context) bool {
    if (self.window.pane) |pane| return pane.appearing;
    return self.layerAppearing();
}

fn layerAppearing(self: *const Context) bool {
    return if (self.popups.getLastOrNull()) |popup| popup.appearing else !self.started;
}

fn consumeOutside(self: *Context, e: Event) bool {
    if (self.popups.items.len == 0) return false;
    const top = &self.popups.items[self.popups.items.len - 1];
    switch (e) {
        .right_down => |p| {
            top.right_outside = !top.bounds.contains(p);
            if (top.right_outside) self.route.right_press = null;
            return top.right_outside;
        },
        .right_up => |p| {
            if (!top.right_outside) return false;
            top.right_outside = false;
            top.closing = top.close_outside and !top.bounds.contains(p);
            return true;
        },
        .mouse_down => |p| {
            top.outside_press = !top.bounds.contains(p);
            if (top.outside_press) {
                self.route.held = null;
                self.route.scroll_drag = null;
                self.route.dragging = null;
            }
            return top.outside_press;
        },
        .mouse_drag => return top.outside_press,
        .mouse_up => |p| {
            if (!top.outside_press) return false;
            top.outside_press = false;
            top.closing = top.close_outside and !top.bounds.contains(p);
            return true;
        },
        .wheel => |step| return !top.bounds.contains(step.pos),
        else => return false,
    }
}

// Input never crosses a popup boundary, even when both scopes are submitted
// in the opposite order to the event that opens or closes the popup.
fn clearInput(self: *Context) void {
    self.routed = null;
    self.transition = null;
    self.unclaimed = null;
    self.navigation = null;
    self.edit_target = null;
    self.arrow_target = null;
    self.arrow_paint = null;
    self.focus_next = null;
}

pub fn openPopup(self: *Context, name: []const u8) void {
    self.openPopupAt(name, null);
}

/// Retain the anchor in screen cells across redraws and fit the popup on resize.
pub fn openPopupAt(self: *Context, name: []const u8, anchor: ?grid.Point) void {
    self.openOverlay(self.getId(.{ .str = name }), anchor);
}

fn openOverlay(self: *Context, id: Id, anchor: ?grid.Point) void {
    std.debug.assert(self.in_frame);
    if (!self.active() or self.disabled or self.scope_error != null) return;
    self.popups.append(self.scratch.allocator(), .{
        .id = id,
        .anchor = anchor,
        .parent_route = .{ .focused = self.route.focused, .caret = self.route.caret },
    }) catch oom();
    self.route = .{};
    self.clearInput();
}

fn dropPopup(self: *Context) void {
    const popup = self.popups.pop().?;
    self.route = popup.parent_route;
    self.clearInput();
}

pub fn isPopupOpen(self: *const Context, name: []const u8) bool {
    if (!self.in_frame) return self.retained.items.len != 0 and self.retained.items[0].id == self.getId(.{ .str = name });
    const d = self.window.depth;
    return d < self.popups.items.len and self.popups.items[d].id == self.getId(.{ .str = name });
}

pub fn beginPopupModal(self: *Context, name: []const u8, opts: PopupOptions) bool {
    return self.beginOverlay(name, opts, true);
}

pub fn beginPopup(self: *Context, name: []const u8, opts: PopupOptions) bool {
    return self.beginOverlay(name, opts, false);
}

fn beginOverlay(self: *Context, name: []const u8, opts: PopupOptions, modal: bool) bool {
    return self.beginOverlayId(self.getId(.{ .str = name }), name, opts, modal);
}

fn beginOverlayId(self: *Context, id: Id, name: []const u8, opts: PopupOptions, modal: bool) bool {
    std.debug.assert(self.in_frame);
    if (self.window.depth >= self.popups.items.len) return false;
    const popup = &self.popups.items[self.window.depth];
    if (popup.id != id) return false;
    if (popup.submitted) return false;
    if (popup.closing) {
        self.dropPopup();
        return false;
    }
    popup.submitted = true;
    popup.close_outside = !modal or opts.close_on_click_outside;
    popup.close_unhandled = opts.close_on_unhandled_key;
    self.focus_next = null;
    _ = self.push(.popup);
    self.seed = popup.id;
    var placed = opts;
    if (popup.anchor) |p| {
        placed.pos = .{
            .x = menuOrigin(p.x, opts.width, self.size.width),
            .y = menuOrigin(p.y, opts.height, self.size.height),
        };
    }
    self.window = self.window.overlay(self.size, name, placed, &self.style);
    popup.bounds = self.window.outer;
    popup.dismiss_key = if (modal) null else opts.dismiss_key;
    return true;
}

fn menuOrigin(anchor: i32, extent: i32, limit: i32) i32 {
    if (extent <= 0 or extent >= limit) return 0;
    // The clicked cell is the near border, or the far border if we flip.
    if (anchor <= limit - extent) return @max(0, anchor);
    return std.math.clamp(anchor -| (extent - 1), 0, limit - extent);
}

fn lastVisibleTarget(self: *const Context) ?Target {
    const id = self.getItemId() orelse return null;
    if (!self.window.last_item_visible or self.disabled or self.scope_error != null) return null;
    const target = self.current.getLastOrNull() orelse return null;
    return if (target.id == id and target.depth == self.window.depth) target else null;
}

/// A handle to a submitted target. Expires at endFrame or abortFrame.
/// The context must outlive the handle.
pub const Item = extern struct {
    ctx: *Context,
    generation: u64,
    index: usize,

    fn target(self: Item) ?Target {
        const ctx = self.ctx;
        if (!ctx.in_frame or ctx.generation != self.generation or ctx.scope_error != null) return null;
        if (self.index >= ctx.current.items.len) return null;
        const submitted = ctx.current.items[self.index];
        return if (submitted.depth == ctx.window.depth) submitted else null;
    }

    /// Register on every draw. Only the focused item can receive the key.
    pub fn shortcut(self: Item, key: Key) bool {
        const submitted = self.target() orelse return false;
        if (submitted.pointer_only) return false;
        return self.ctx.bindShortcut(.{ .owner = submitted.id, .kind = .item, .key = key.canonical() });
    }

    /// Screen position of a primary press routed to this target.
    pub fn mousePress(self: Item) ?grid.Point {
        return self.ctx.mousePressFor(self.target() orelse return null);
    }

    /// Screen position of a right click released on this target.
    pub fn rightClick(self: Item) ?grid.Point {
        return self.ctx.rightClickFor(self.target() orelse return null);
    }

    /// Right-click position or the first visible cell for Shift+F10.
    pub fn contextRequest(self: Item) ?grid.Point {
        const submitted = self.target() orelse return null;
        if (submitted.pointer_only) return self.ctx.rightClickFor(submitted);
        const group = submitted.group;
        const owner = if (group != null and group.?.selected) group.?.surface else submitted.id;
        if (self.ctx.bindShortcut(.{ .owner = owner, .kind = .item, .key = context_menu_key }))
            return .{ .x = submitted.bounds.x, .y = submitted.bounds.y };
        return self.ctx.rightClickFor(submitted);
    }
};

/// Capture the last visible target before submitting other widgets.
/// An unavailable target yields an inert handle.
pub fn lastItem(self: *Context) Item {
    return .{
        .ctx = self,
        .generation = self.generation,
        .index = if (self.lastVisibleTarget() != null) self.current.items.len - 1 else std.math.maxInt(usize),
    };
}

/// Return the screen cell of a primary press routed to the last item.
/// Reading the position leaves the item's drag and release handling intact.
pub fn itemMousePress(self: *const Context) ?grid.Point {
    return self.mousePressFor(self.lastVisibleTarget() orelse return null);
}

fn mousePressFor(self: *const Context, target: Target) ?grid.Point {
    const event = self.transition orelse return null;
    if (event != .mouse_down or !self.active()) return null;
    if (self.route.held != target.id or !target.bounds.contains(event.mouse_down)) return null;
    return event.mouse_down;
}

/// Return the release position only for a right click on the last item.
/// The primary action and keyboard focus are unaffected.
pub fn itemRightClick(self: *const Context) ?grid.Point {
    return self.rightClickFor(self.lastVisibleTarget() orelse return null);
}

fn rightClickFor(self: *const Context, target: Target) ?grid.Point {
    const e = self.transition orelse return null;
    if (e != .right_up or !self.active()) return null;
    const press = self.before.right_press orelse return null;
    if (!target.bounds.contains(press.pos) or !target.bounds.contains(e.right_up)) return null;
    const released = self.hit(e.right_up) orelse return null;
    if (released.id != press.id) return null;
    // A child's own popup gets first refusal. Otherwise the enclosing
    // group can offer its row menu over the checkbox too.
    if (press.id != target.id) {
        const group = released.group orelse return null;
        if (group.row != target.id) return null;
    }
    return e.right_up;
}

/// Shift+F10 anchors the menu at the focused item's first visible cell.
pub fn itemContextRequest(self: *Context) ?grid.Point {
    // A selected row can still own the keyboard after wheel scrolling.
    // Anchor its menu at the nearest visible edge, as for ctx.list.
    if (self.current.getLastOrNull()) |last| {
        if (last.group) |group| {
            const clip = self.window.hit_clip;
            if (!self.window.last_item_visible and group.selected and last.id == self.getItemId() and
                clip.height > 0 and clip.width > 0 and
                self.bindShortcut(.{ .owner = group.surface, .kind = .item, .key = context_menu_key }))
                return .{ .x = clip.x, .y = std.math.clamp(last.layout.y, clip.y, clip.y +| (clip.height - 1)) };
        }
    }
    return self.lastItem().contextRequest();
}

/// Call after the item every frame. Pair a successful begin with endPopup.
pub fn beginPopupContextItem(self: *Context, opts: PopupOptions) bool {
    const id = self.getItemId() orelse return false;
    if (self.itemContextRequest()) |p| self.openOverlay(id, p);
    var menu = opts;
    menu.title_bar = false;
    return self.beginOverlayId(id, "", menu, false);
}

/// Full-width action. Selecting it closes the enclosing popup.
pub fn menuItem(self: *Context, label: []const u8) bool {
    const item = self.invisibleButton(label, .{});
    var style = self.style.window_background;
    style.dim = self.disabled;
    if (self.lastVisibleTarget()) |target| _ = self.focusPaint(target.id, self.style.list_selected);
    const caption = std.fmt.allocPrint(self.scratch.allocator(), " {s}", .{label}) catch oom();
    self.line(item.rect, 0, caption, style);
    if (!item.clicked and !item.activated) return false;
    self.closeCurrentPopup();
    return true;
}

pub fn separator(self: *Context) void {
    const r = self.availableRect().takeRows(1);
    self.drawList().hline(r.x, r.y, r.width, self.style.window_box, self.style.window_border);
    self.advance(r);
    self.window.last_item_id = null;
}

pub fn closeCurrentPopup(self: *Context) void {
    if (self.window.depth == 0) {
        self.scope_error = .{ .open = null, .closing = .popup };
        return;
    }
    if (self.active()) {
        self.popups.items[self.window.depth - 1].closing = true;
        self.clearInput();
    }
}

pub fn endPopup(self: *Context) void {
    _ = self.pop(.popup) orelse return;
    const popup = self.popups.items[self.window.depth - 1];
    const close = self.active() and (popup.closing or (popup.dismiss_key != null and self.unclaimed == popup.dismiss_key.?.canonical()) or
        (popup.close_unhandled and self.unclaimed != null and self.arrow_target == null));
    self.window = self.window.parent.?;
    self.focus_next = null;
    if (close) {
        self.window.child = null;
        self.dropPopup();
    }
}

pub fn windowRect(self: *const Context) grid.Rect {
    return self.window.outer;
}
pub fn contentRect(self: *const Context) grid.Rect {
    return self.window.content;
}
pub fn availableRect(self: *const Context) grid.Rect {
    const p = self.window.cursor;
    var r = self.contentRect();
    const origin = self.flowOrigin();
    r.x = origin.x;
    r.y = origin.y;
    return r.intersect(.{ .x = p.x, .y = p.y, .width = r.width, .height = r.height });
}

/// Child names resolve relative to the surrounding ID scope, just like widget names.
pub fn isChildFocused(self: *const Context, name: []const u8) bool {
    return self.childContainsFocus(self.getId(.{ .str = name }));
}

fn childContainsFocus(self: *const Context, id: Id) bool {
    if (self.in_frame and !self.active()) return false;
    const focused = self.route.focused orelse return false;
    if (!self.in_frame) return self.ownsTarget(id, focused, self.previous.items);
    for (self.child_frames.items) |frame| {
        if (frame.id != id) continue;
        for (self.current.items[frame.target_start .. frame.target_end orelse self.current.items.len]) |target| {
            if (target.depth == self.window.depth and target.id == focused) return true;
        }
        break;
    }
    return self.ownsTarget(id, focused, self.keyboard_targets);
}

fn ownsTarget(self: *const Context, id: Id, focused: Id, targets: []const Target) bool {
    for (targets) |target| {
        if (target.id != focused) continue;
        return self.containsOwner(id, target.owner);
    }
    return false;
}

fn containsOwner(self: *const Context, id: Id, owner: ?Id) bool {
    var ancestor = owner;
    while (ancestor) |key| {
        if (key == id) return true;
        const state = self.children.get(key) orelse return false;
        ancestor = state.parent;
    }
    return false;
}

/// Restore a child’s previous target, falling back to its first Tab stop.
/// The child must have been present in the last completed frame.
pub fn focusWindow(self: *Context, name: []const u8) bool {
    if (!self.active() or self.disabled) return false;
    const id = self.getId(.{ .str = name });
    const state = self.children.get(id) orelse return false;
    const target = target: {
        if (state.last_focus) |last| {
            if (self.ownsTarget(id, last, self.keyboard_targets)) break :target last;
        }
        for (self.keyboard_targets) |item| {
            if (self.containsOwner(id, item.owner)) break :target item.id;
        }
        return false;
    };
    self.arrow_target = null;
    self.arrow_paint = null;
    if (self.route.focused != target) {
        self.window.list.focus_paint = null;
        self.route.focused = target;
        self.route.caret = if (target == state.last_focus) state.caret else .{};
        self.route.caret.select_on_focus = true;
        self.follow_up = true;
    }
    return true;
}

/// True for the active layer and each child containing the keyboard target.
pub fn isWindowFocused(self: *const Context) bool {
    if (self.window.pane) |pane| return self.childContainsFocus(pane.id);
    return self.active();
}

/// Begin a child pane with its own layout and clip. Call endChild only
/// when this returns true.
pub fn beginChild(self: *Context, name: []const u8, opts: ChildOptions) bool {
    const win = self.window;
    const id = self.getId(.{ .str = name });
    const avail = self.availableRect();
    const outer = opts.area orelse grid.Rect{
        .x = win.cursor.x,
        .y = win.cursor.y,
        .width = grid.resolveSize(avail.width, opts.width),
        .height = grid.resolveSize(avail.height, opts.height),
    };
    if (opts.area == null) self.advance(outer);
    const edge: i32 = @intFromBool(opts.border);
    var inside = outer.insetRows(edge, edge);
    inside.x +|= edge;
    inside.width = @max(0, inside.width - 2 * edge);
    const clipped = inside.intersect(win.hit_clip);
    if (clipped.width == 0 or clipped.height == 0 or self.scope_error != null or !self.claimId(id, outer)) {
        self.focus_next = null;
        return false;
    }
    const arena = self.scratch.allocator();
    const frame = arena.create(child.Frame) catch oom();
    const state = self.children.get(id) orelse child.State{};
    frame.enter(self, id, opts, outer, inside, state, self.active() and !self.disabled);
    self.child_frames.append(arena, frame) catch oom();
    _ = self.push(.child);
    self.seed = id;
    if (opts.focusable) {
        _ = self.focusRegion("##surface", win.content);
        frame.surface = self.getItemId();
    }
    return true;
}

pub const SelectableOptions = struct { selected: bool = false, reveal: bool = false };
pub const SelectableResult = struct {
    rect: grid.Rect = .{ .x = 0, .y = 0, .width = 0, .height = 0 },
    clicked: bool = false,
    activated: bool = false,
};

/// Inside a focusable child, measure one row as its contents are submitted.
/// Controls are registered before the row so their hit rectangles win.
pub fn beginSelectableGroup(self: *Context, key: IdKey, opts: SelectableOptions) bool {
    const pane = self.window.pane orelse return false;
    if (pane.surface == null or pane.group != null or self.scope_error != null) return false;
    const id = self.getId(key);
    _ = self.push(.selectable);
    self.seed = id;
    pane.group = .{
        .id = id,
        .start = self.window.cursor,
        .bottom = self.window.cursor.y,
        .first_command = self.window.list.commands.items.len,
        .options = opts,
    };
    // Reserve the background before the contents. Its height is known at
    // endSelectableGroup, and later focus paint indices must stay stable.
    if (opts.selected) self.window.list.record(self.window.cursor, "", .{});
    return true;
}

// The app can only select a clicked row after submitting it. A queued
// Enter may arrive before the first frame showing that selection.
fn wasSelectedOrClicked(self: *const Context, id: Id) bool {
    for (self.previous.items) |target| {
        if (target.id != id or target.depth != self.window.depth) continue;
        const group = target.group orelse return false;
        return group.selected or group.clicked;
    }
    return false;
}

pub fn endSelectableGroup(self: *Context) SelectableResult {
    _ = self.pop(.selectable) orelse return .{};
    const win = self.window;
    const pane = win.pane.?;
    const group = pane.group.?;
    defer pane.group = null;
    const rect: grid.Rect = .{
        .x = group.start.x,
        .y = group.start.y,
        .width = @max(0, pane.origin.x +| pane.body.width -| group.start.x),
        .height = @max(1, group.bottom -| group.start.y),
    };
    self.advance(rect);
    var result: SelectableResult = .{ .rect = rect };
    if (self.register(group.id, rect, .{}) != .visible) return result;
    const target = &self.current.items[self.current.items.len - 1].group.?;
    if (self.active() and self.route.activate == group.id) {
        if (self.route.release) |p| result.clicked = rect.intersect(win.hit_clip).contains(p);
    }
    target.clicked = result.clicked;
    target.selected = group.options.selected;
    if (group.options.reveal) pane.reveal = rect;
    if (target.selected) {
        if (self.route.focused == target.surface and self.wasSelectedOrClicked(group.id))
            result.activated = self.shortcut(.enter);

        const draw = &win.list;
        const first = group.first_command;
        const style = self.style.list_selected;
        for (draw.commands.items[first + 1 ..]) |*cmd| {
            if (cmd.* == .paint) self.style.list_selected_overrides.apply(&cmd.paint.style, style);
        }
        if (style.bg) |bg| {
            if (draw.fillCommand(rect, " ", .{ .bg = bg })) |fill| draw.commands.items[first] = fill;
        }
    }
    return result;
}

pub fn endChild(self: *Context) void {
    _ = self.pop(.child) orelse return;
    const win = self.window;
    const frame = win.pane orelse unreachable;
    frame.target_end = self.current.items.len;
    frame.finish(self);
    frame.restore(win);
}

// Child layouts are finalized before late arrow navigation commits. Reveal
// from the innermost child out, using the destination after each scroll.
fn revealFocus(self: *Context) void {
    const target = self.currentTarget(self.route.focused) orelse return;
    const owner = target.owner orelse return;
    var rect = target.layout;
    var current: ?*child.Frame = for (self.child_frames.items) |frame| {
        if (frame.id == owner) break frame;
    } else null;
    while (current) |frame| : (current = frame.parent) {
        const body = frame.body;
        const state = &frame.state;
        const opts = frame.options;
        const y = if (opts.scroll_y) revealAxis(state.y, state.extent.height -| body.rows(), body.y, body.rows(), rect.y, rect.rows()) else state.y;
        const x = if (opts.scroll_x) revealAxis(state.x, state.extent.width -| body.columns(), body.x, body.columns(), rect.x, rect.columns()) else state.x;
        if (state.y != y or state.x != x) self.follow_up = true;
        rect.x +|= contentShift(state.x, x);
        rect.y +|= contentShift(state.y, y);
        rect = rect.intersect(body);
        state.y = y;
        state.x = x;
    }
}

fn contentShift(previous: usize, current: usize) i32 {
    const before: i32 = @intCast(previous);
    const after: i32 = @intCast(current);
    return before - after;
}

/// Internal only.
pub fn revealAxis(offset: usize, maximum: usize, start: i32, span: usize, item: i32, size: usize) usize {
    const delta = item -| start;
    if (delta < 0) return @min(maximum, offset -| @abs(delta));
    const item_start: usize = @intCast(delta);
    const item_end = item_start + @min(span, size);
    return @min(maximum, offset +| (item_end -| span));
}

pub fn cursorScreenPos(self: *const Context) grid.Point {
    return self.window.cursor;
}

pub fn cursorPos(self: *const Context) grid.Point {
    const origin = self.localOrigin();
    return .{ .x = self.window.cursor.x -| origin.x, .y = self.window.cursor.y -| origin.y };
}

fn localOrigin(self: *const Context) grid.Point {
    const win = self.window;
    return .{ .x = win.outer.x -| (win.content.x -| self.flowOrigin().x), .y = win.outer.y -| (win.content.y -| self.flowOrigin().y) };
}

/// Position the next widget relative to the window's outer corner before scrolling.
pub fn setCursorPos(self: *Context, x: i32, y: i32) void {
    const origin = self.localOrigin();
    self.setCursorScreenPos(origin.x +| x, origin.y +| y);
}

fn flowOrigin(self: *const Context) grid.Point {
    const win = self.window;
    return if (win.pane) |p| p.origin else .{ .x = win.content.x, .y = win.content.y };
}

fn advance(self: *Context, r: grid.Rect) void {
    if (self.window.pane) |p| p.measure(r);
    self.window.last = r;
    self.window.cursor = .{ .x = self.flowOrigin().x, .y = r.y +| r.height };
}

/// Position the next widget in screen cells. The window clip still applies.
pub fn setCursorScreenPos(self: *Context, x: i32, y: i32) void {
    std.debug.assert(self.in_frame);
    self.window.cursor = .{ .x = x, .y = y };
}

pub fn sameLine(self: *Context) void {
    self.window.cursor = .{ .x = self.window.last.x +| self.window.last.width +| 1, .y = self.window.last.y };
}

/// Record one line and advance layout. The sanitized bytes must live through endFrame().
fn emitFrameText(self: *Context, bytes: []const u8, style: grid.CellStyle) void {
    std.debug.assert(self.in_frame);
    self.window.list.record(self.window.cursor, bytes, style);
    self.advance(.{ .x = self.window.cursor.x, .y = self.window.cursor.y, .width = std.math.lossyCast(i32, grid.width(bytes, self.width_method)), .height = 1 });
}

/// Measure single-line text in terminal cells using this frame's width method.
pub inline fn textWidth(self: *Context, value: anytype) usize {
    return self.measureText(rich_text.input(value));
}

fn measureText(self: *Context, value: anytype) usize {
    std.debug.assert(self.in_frame);
    if (@TypeOf(value) == rich_text.Text) return grid.width(value.bytes, self.width_method);
    if (@TypeOf(value) == rich_text.Rich)
        return grid.width(value.plainText(self.scratch.allocator()), self.width_method);
    return grid.width(grid.copyText(self.scratch.allocator(), value), self.width_method);
}

pub inline fn text(self: *Context, value: anytype) void {
    return self.emitText(rich_text.input(value));
}

/// Wrap at the remaining width, with continuation lines aligned to the first.
pub inline fn textWrapped(self: *Context, value: anytype) void {
    self.emitWrapped(rich_text.input(value));
}

fn emitWrapped(self: *Context, value: anytype) void {
    const arena = self.scratch.allocator();
    const win = self.window;
    win.last_item_id = null;
    const x = win.cursor.x;
    const width = self.availableRect().columns();
    const content = if (@TypeOf(value) == []const u8)
        rich_text.Line{ .bytes = field.multilineText(arena, value), .changes = &.{} }
    else
        rich_text.prepare(arena, value, self.style.text);
    var change: usize = 0;
    for (field.wrap(arena, content.bytes, @max(1, width), self.width_method)) |bytes| {
        var part = content;
        part.bytes = bytes;
        const start = @intFromPtr(bytes.ptr) - @intFromPtr(content.bytes.ptr);
        const pos: grid.Point = .{ .x = x, .y = win.cursor.y };
        const size = win.list.drawStyledSlice(pos, part, self.style.text, null, 0, start, &change, null);
        self.advance(.{ .x = x, .y = pos.y, .width = std.math.lossyCast(i32, size.width), .height = 1 });
    }
}

/// Caller-supplied breaks. Each entry consumes exactly one row.
pub fn textLines(self: *Context, lines: []const []const u8) void {
    const x = self.window.cursor.x;
    for (lines) |part| {
        self.window.cursor.x = x;
        self.text(part);
    }
}

fn emitText(self: *Context, value: anytype) void {
    std.debug.assert(self.in_frame);
    self.window.last_item_id = null;
    if (@TypeOf(value) != []const u8) {
        const pos = self.window.cursor;
        const content = rich_text.prepare(self.scratch.allocator(), value, self.style.text);
        const extent = self.window.list.drawStyledLine(pos, content, self.style.text, null, 0);
        self.advance(.{ .x = pos.x, .y = pos.y, .width = std.math.lossyCast(i32, extent.width), .height = 1 });
        return;
    }
    self.emitFrameText(grid.copyText(self.scratch.allocator(), value), self.style.text);
}

pub fn textFmt(self: *Context, comptime fmt: []const u8, args: anytype) void {
    self.text(std.fmt.allocPrint(self.scratch.allocator(), fmt, args) catch oom());
}

pub inline fn button(self: *Context, label: anytype) bool {
    return self.buttonEx(label, .{});
}
pub inline fn buttonEx(self: *Context, label: anytype, opts: Options) bool {
    return self.control(rich_text.input(label), opts, null);
}

pub inline fn checkbox(self: *Context, label: anytype, value: *bool) bool {
    return self.checkboxEx(label, value, .{});
}

pub inline fn checkboxEx(self: *Context, label: anytype, value: *bool, opts: Options) bool {
    return self.control(rich_text.input(label), opts, value);
}

// Walk the focus path from the completed layout before running application code.
// Root and global bindings need no registration. They share the unclaimed key.
fn resolveShortcut(self: *const Context, key: Key) ?Binding {
    const focused = self.before.focused orelse return null;
    if (self.bindings.items.len == 0) return null;
    for (self.keyboard_targets) |target| {
        if (target.id != focused) continue;
        for (self.bindings.items) |binding| {
            if (binding.key == key and binding.kind == .item and binding.owner == focused) return binding;
        }
        var owner = target.owner;
        while (owner) |id| {
            for (self.bindings.items) |binding| {
                if (binding.key == key and binding.kind == .pane and binding.owner == id) return binding;
            }
            const state = self.children.get(id) orelse break;
            owner = state.parent;
        }
        break;
    }
    return null;
}

fn bindShortcut(self: *Context, binding: Binding) bool {
    if (self.disabled or self.scope_error != null) return false;
    self.next_bindings.append(self.gpa, binding) catch oom();
    if (!self.active()) return false;
    if (self.routed) |route| {
        if (!std.meta.eql(binding, route)) return false;
        self.routed = null;
        return true;
    }
    // A newly submitted binding can still take an unclaimed key.
    if (self.unclaimed != binding.key) return false;
    switch (binding.kind) {
        .item => if (self.before.focused != binding.owner) return false,
        .pane => if (!self.ownsTarget(binding.owner, self.before.focused orelse return false, self.keyboard_targets)) return false,
    }
    self.unclaimed = null;
    return true;
}

/// Bind in the current child, including its descendants, or at the layer root.
/// The last completed frame gives the focused item and then the innermost
/// focused child priority. Within a scope the first matching call wins.
pub fn shortcut(self: *Context, key: Key) bool {
    std.debug.assert(self.in_frame);
    if (self.window.pane) |pane| {
        return self.bindShortcut(.{ .key = key.canonical(), .owner = pane.id, .kind = .pane });
    }
    return self.active() and self.globalShortcut(key);
}

/// Claim an unhandled key across child and popup boundaries.
/// Focused items and children retain their keys.
pub fn globalShortcut(self: *Context, key: Key) bool {
    std.debug.assert(self.in_frame);
    if (self.disabled or self.scope_error != null) return false;
    if (self.unclaimed != key.canonical()) return false;
    self.unclaimed = null;
    return true;
}

pub fn focusNextItem(self: *Context, when: Cond) void {
    std.debug.assert(self.in_frame);
    if (self.active()) self.focus_next = when;
}

/// Internal only.
pub fn claimId(self: *Context, id: Id, bounds: grid.Rect) bool {
    std.debug.assert(self.in_frame);
    const arena = self.scratch.allocator();
    const seen = self.seen.getOrPut(arena, id) catch oom();
    if (seen.found_existing) {
        self.conflicts.append(arena, .{ .id = id, .first = seen.value_ptr.*, .duplicate = bounds }) catch oom();
        return false;
    }
    seen.value_ptr.* = bounds;
    return true;
}

const Registration = enum { inactive, clipped, visible };

fn canScrollTo(self: *const Context, bounds: grid.Rect, clipped: grid.Rect) bool {
    const pane = self.window.pane orelse return false;
    if (clipped.width == 0 and !pane.options.scroll_x) return false;
    if (clipped.height == 0 and !pane.options.scroll_y) return false;
    const nav = self.paneClip(.navigation, bounds);
    return nav.width > 0 and nav.height > 0;
}

const RegisterOptions = struct {
    field_kind: FieldKind = .none,
    tab_stop: bool = true,
};

fn register(self: *Context, id: Id, bounds: grid.Rect, opts: RegisterOptions) Registration {
    // Internal row IDs are claimed for diagnostics without becoming the last item.
    self.window.last_item_id = id;
    const unique = self.claimId(id, bounds);
    const enabled = unique and !self.disabled and self.scope_error == null;
    const clipped = bounds.intersect(self.window.hit_clip);
    const pane = self.window.pane;
    // A clipped control in scrollable flow is still a keyboard destination.
    // Keep its unclipped layout for arrows and its visible cells for clicks.
    const visible = clipped.width != 0 and clipped.height != 0;
    self.window.last_item_visible = enabled and visible;
    const eligible = enabled and (visible or (opts.tab_stop and self.canScrollTo(bounds, clipped)));
    const request = self.focus_next;
    self.focus_next = null;
    if ((self.disabled or !opts.tab_stop) and unique and self.active() and self.route.focused == id)
        self.route.resume_index = self.window.tab_stop_count;
    if (!eligible) return if (enabled) .clipped else .inactive;

    const target: Target = .{
        .id = id,
        .group = Target.Group.forControl(pane, opts.field_kind),
        .bounds = clipped,
        .layout = if (pane != null) bounds else clipped,
        .owner = if (pane) |p| p.id else null,
        .field_kind = opts.field_kind,
        .pointer_only = !opts.tab_stop,
        .depth = self.window.depth,
        .region = false,
    };
    self.current.append(self.gpa, target) catch oom();
    if (!target.isTabStop()) return .visible;

    self.window.tab_stop_count += 1;
    if (!self.active()) return .visible;
    if (request) |when| {
        const set = switch (when) {
            .always => true,
            .appearing => self.appearing(),
            .once => !(self.focused_once.getOrPut(self.gpa, id) catch oom()).found_existing,
        };
        if (set) {
            self.arrow_target = null;
            self.arrow_paint = null;
        }
        if (set and self.route.focused != id) {
            self.window.list.focus_paint = null;
            self.route.focused = id;
            self.route.caret = .{ .select_on_focus = true };
        }
    }
    if (self.layerAppearing() and self.route.focused == null) self.route.focused = id;
    return .visible;
}

fn focusPaint(self: *Context, id: Id, style: grid.CellStyle) ?*FocusPaint {
    // Keep a suspended parent's highlight ready in case its child closes later this frame.
    const route = self.windowRoute();
    const slot = if (route.focused == id)
        &self.window.list.focus_paint
    else if (self.active() and self.arrow_target == id and self.unclaimed != null)
        &self.arrow_paint
    else
        return null;
    slot.* = .{ .list = &self.window.list, .index = self.window.list.commands.items.len, .style = style };
    return &slot.*.?;
}

fn control(self: *Context, label: anytype, opts: Options, check: ?*bool) bool {
    const arena = self.scratch.allocator();
    const plain = @TypeOf(label) == []const u8;
    var content = if (@TypeOf(label) == rich_text.Rich)
        rich_text.Text.init(arena, label.spans) catch oom()
    else
        rich_text.prepare(arena, label, .{});
    const id = self.getId(opts.id orelse .{ .str = content.bytes });
    if (opts.id == null) {
        if (std.mem.indexOf(u8, content.bytes, "##")) |end| content.bytes = content.bytes[0..end];
    }
    const caption = content.bytes;
    const box_only = check != null and caption.len == 0;
    const bounds: grid.Rect = .{
        .x = self.window.cursor.x,
        .y = self.window.cursor.y,
        .width = if (box_only) 3 else std.math.lossyCast(i32, grid.width(caption, self.width_method) +| 4),
        .height = 1,
    };
    const registration = self.register(id, bounds, .{ .tab_stop = opts.tab_stop });
    const eligible = registration == .visible;
    const bound = registration != .inactive and opts.shortcut != null and self.shortcut(opts.shortcut.?);
    const activated = bound or (self.active() and eligible and self.route.activate == id and
        (if (self.route.release) |p| bounds.contains(p) and self.window.hit_clip.contains(p) else opts.tab_stop));
    if (activated) {
        if (check) |v| v.* = !v.*;
    }
    const pressed = eligible and self.route.held == id;
    const style = if (self.disabled)
        (if (check != null) self.style.checkbox_disabled else self.style.button_disabled)
    else if (pressed)
        (if (check != null) self.style.checkbox_active else self.style.button_active)
    else if (check != null) self.style.checkbox else self.style.button;
    const focused = if (check != null) self.style.checkbox_focused else self.style.button_focused;
    const paint = if (eligible and opts.tab_stop and !pressed) self.focusPaint(id, focused) else null;
    const draw = &self.window.list;
    if (box_only) {
        draw.record(self.window.cursor, if (check.?.*) "[x]" else "[ ]", style);
    } else if (plain) {
        const display = if (check) |v|
            std.fmt.allocPrint(arena, "[{c}] {s}", .{ @as(u8, if (v.*) 'x' else ' '), caption })
        else
            std.fmt.allocPrint(arena, "[ {s} ]", .{caption});
        draw.record(self.window.cursor, display catch oom(), style);
    } else {
        const prefix: []const u8 = if (check) |v| (if (v.*) "[x] " else "[ ] ") else "[ ";
        var pos = self.window.cursor;
        draw.record(pos, prefix, style);
        pos.x +|= @intCast(prefix.len);
        if (paint) |highlight| highlight.label_styles.append(arena, focused) catch oom();
        const first = draw.commands.items.len;
        var change: usize = 0;
        _ = draw.drawStyledSlice(pos, content, style, null, 0, 0, &change, paint);
        if (self.disabled or pressed) {
            for (draw.commands.items[first..]) |*cmd| {
                if (self.disabled) cmd.paint.style.dim = style.dim else cmd.paint.style.underline = style.underline;
            }
        }
        if (check == null) {
            pos.x = bounds.x +| (bounds.width - 2);
            draw.record(pos, " ]", style);
            if (paint) |highlight| highlight.label_styles.append(arena, focused) catch oom();
        }
    }
    self.advance(bounds);
    return activated;
}

/// Edit application storage in place. Each insertion must fit in full.
/// Selection options work as in `inputTextEx`.
pub fn inputTextInto(self: *Context, label: []const u8, buffer: TextBufferView, opts: FixedInputOptions) EditResult {
    const result = self.inputTextEx(label, buffer.slice(), .{
        .id = opts.id,
        .width = opts.width,
        .area = opts.area,
        .max_bytes = buffer.bytes.len,
        .select_all_on_focus = opts.select_all_on_focus,
        .select_all = opts.select_all,
    });
    if (result.changed) buffer.set(result.value) catch unreachable;
    return .{ .changed = result.changed, .submitted = result.submitted, .clipboard_error = result.clipboard_error };
}

/// Copy value before the next beginFrame if it needs to persist.
pub fn inputText(self: *Context, label: []const u8, value: []const u8) InputTextResult {
    return self.inputTextEx(label, value, .{});
}

/// Keyboard navigation and explicit focus changes select the value unless
/// `select_all_on_focus` is false. A click places the caret. Set `select_all`
/// for one draw to select an already focused value before editing.
pub fn inputTextEx(self: *Context, label: []const u8, value: []const u8, opts: InputOptions) InputTextResult {
    const arena = self.scratch.allocator();
    const id = self.getId(opts.id orelse .{ .str = label });
    const caption = grid.copyText(arena, if (opts.id != null) label else label[0 .. std.mem.indexOf(u8, label, "##") orelse label.len]);
    // The label belongs to the hit target but keeps the surrounding text style.
    const prefix_width = if (caption.len == 0) 0 else std.math.lossyCast(i32, grid.width(caption, self.width_method) +| 1);
    const old_clip = self.window.list.clip;
    defer self.window.list.clip = old_clip;
    if (opts.area) |area| {
        self.setCursorScreenPos(area.x, area.y);
        self.window.list.clip = old_clip.intersect(area.takeRows(1));
    }
    const available = @max(0, (opts.area orelse self.availableRect()).width -| prefix_width);
    const bounds = if (opts.area) |area| area.takeRows(1) else grid.Rect{
        .x = self.window.cursor.x,
        .y = self.window.cursor.y,
        .width = prefix_width +| std.math.clamp(opts.width, 0, available),
        .height = 1,
    };
    const eligible = self.register(id, bounds, .{ .field_kind = .single }) == .visible;
    const focused = self.active() and eligible and self.route.focused == id;
    const route = self.windowRoute();
    var caret = if (route.focused == id) route.caret else field.Caret{};
    // Prepare the prospective arrow destination too. Its paint is applied
    // only if no shortcut claims the arrow by the end of this draw.
    const arrow = self.active() and self.arrow_target == id and self.unclaimed != null;
    if ((focused and opts.select_all) or (opts.select_all_on_focus and (caret.select_on_focus or arrow)))
        caret = .{ .anchor = 0 };
    caret.select_on_focus = false;
    const result = field.edit(self, value, &caret, if (self.active() and eligible and self.edit_target == id) self.edits else &.{}, opts.max_bytes, null);
    const edit_area = bounds.insetColumns(prefix_width, 0);
    const width = edit_area.columns();
    if (focused) {
        if (self.itemMousePress()) |point| {
            const column: usize = @intCast(@max(0, point.x -| edit_area.x));
            const shown = if (self.before.focused == id)
                field.singleLineView(result.value, caret, width, self.width_method)
            else
                field.view(result.value, null, width, self.width_method);
            caret = .{ .pos = field.rowOffset(result.value, shown.bytes) + field.byteAtColumn(shown.bytes, column, self.width_method) };
        }
        self.route.caret = caret.stored(result.value.len);
    }
    const style = if (self.disabled) self.style.input_disabled else self.style.input;
    if (caption.len != 0) {
        var label_style = self.style.text;
        if (self.disabled) label_style.dim = true;
        self.window.list.record(self.window.cursor, caption, label_style);
    }
    const paint = if (eligible) self.focusPaint(id, self.style.input_focused) else null;
    const base = field.view(result.value, null, width, self.width_method);
    const display = self.window.list.paddedLine(edit_area, base);
    self.window.list.record(.{ .x = display.x, .y = bounds.y }, display.bytes, style);
    self.advance(bounds);
    if (paint) |highlight| {
        if (width != 0) {
            const view = field.singleLineView(result.value, caret, width, self.width_method);
            if (view.bytes.ptr != base.bytes.ptr or view.bytes.len != base.bytes.len)
                highlight.text = self.window.list.paddedLine(edit_area, view);
            highlight.caret = .{
                .clip = self.window.list.clip,
                .pos = .{ .x = bounds.x +| prefix_width +| view.caret_x, .y = bounds.y },
                .text = view.caret_text,
                .style = if (caret.anchor != null) self.style.input_selection else self.style.input_caret,
            };
            // Reserve the caret's draw order so later items can cover it.
            self.window.list.record(.{ .x = bounds.x, .y = bounds.y }, "", style);
        }
    }
    return result;
}

/// The rows and their normalized text expire at the next beginFrame or context teardown.
pub fn wrapText(self: *Context, bytes: []const u8, width: i32) []const []const u8 {
    const arena = self.scratch.allocator();
    return field.wrap(arena, field.multilineText(arena, bytes), @intCast(@max(0, width)), self.width_method);
}

/// Own both the row descriptors and a normalized copy of bytes. The result
/// survives new frames and context teardown. Call deinit with the same allocator.
pub fn wrapTextAlloc(self: *const Context, allocator: Allocator, bytes: []const u8, width: i32) !field.WrappedText {
    return field.wrapAlloc(allocator, bytes, @intCast(@max(0, width)), self.width_method);
}

/// Prompt-style editor. Enter submits, Shift+Enter, Alt+Enter or Ctrl+J inserts a line.
pub fn inputTextMultiline(self: *Context, name: []const u8, value: []const u8, area: grid.Rect) InputTextResult {
    const arena = self.scratch.allocator();
    const id = self.getId(.{ .str = name });
    const eligible = self.register(id, area, .{ .field_kind = .multiline }) == .visible;
    const focused = eligible and self.active() and self.route.focused == id;
    var caret = if (focused) self.route.caret else field.Caret{};
    // Leave one cell for the insertion point at the end of a full row.
    const width: usize = @max(1, area.columns() -| 1);
    const edits = if (eligible and self.active() and self.edit_target == id) self.edits else &.{};
    const result = field.edit(self, value, &caret, edits, null, .{ .width = width, .method = self.width_method });
    defer if (focused) {
        self.route.caret = caret.stored(result.value.len);
    };
    if (area.width <= 0 or area.height <= 0) return result;
    const rows = field.wrap(arena, result.value, width, self.width_method);
    const current_row = field.rowAt(result.value, rows, caret);
    // Keep the viewport steady while the moving end of a selection is visible.
    const top = std.math.clamp(caret.top_row, (current_row + 1) -| area.rows(), @min(current_row, rows.len -| area.rows()));
    caret.top_row = top;
    const style = if (self.disabled) self.style.input_disabled else if (focused) self.style.input_focused else self.style.input;
    const old = self.window.list.clip;
    defer self.window.list.clip = old;
    const visible = old.intersect(area);
    if (visible.width == 0 or visible.height == 0) return result;
    self.window.list.clip = visible;
    const first: usize = @intCast(visible.y - area.y);
    for (first..first + visible.rows()) |i| {
        const row = if (top + i < rows.len) rows[top + i] else "";
        self.line(area, i, row, style);
        if (focused and caret.anchor != null and top + i < rows.len) {
            const start = field.rowOffset(result.value, row);
            const end = start + row.len;
            const lo = @min(caret.pos, caret.anchor.?);
            const hi = @max(caret.pos, caret.anchor.?);
            const row_offset: i32 = @intCast(i);
            const y = area.y +| row_offset;
            if (lo < end and hi > start) {
                const left = @max(start, lo);
                const x: i32 = @intCast(grid.width(result.value[start..left], self.width_method));
                self.window.list.record(.{ .x = area.x +| x, .y = y }, result.value[left..@min(end, hi)], self.style.input_selection);
            }
            // Show a selected newline or omitted wrap space in the spare cell.
            if (lo <= end and end < hi and top + i + 1 < rows.len and field.rowOffset(result.value, rows[top + i + 1]) > end) {
                const x: i32 = @intCast(grid.width(row, self.width_method));
                self.window.list.record(.{ .x = area.x +| x, .y = y }, " ", self.style.input_selection);
            }
        } else if (focused and top + i == current_row) {
            const v = field.view(row, caret.pos - field.rowOffset(result.value, row), area.columns(), self.width_method);
            const row_offset: i32 = @intCast(i);
            self.window.list.record(.{ .x = area.x +| v.caret_x, .y = area.y +| row_offset }, v.caret_text, self.style.input_caret);
        }
    }
    return result;
}

/// Convenience wrapper for DrawList.line in the current window.
pub inline fn line(self: *Context, area: grid.Rect, row: usize, value: anytype, style: grid.CellStyle) void {
    return self.drawList().line(area, row, value, style);
}

/// Convenience wrapper for DrawList.lineFromColumn in the current window.
pub inline fn lineFromColumn(self: *Context, area: grid.Rect, row: usize, value: anytype, style: grid.CellStyle, column: usize) bool {
    return self.drawList().lineFromColumn(area, row, value, style, column);
}

/// Convenience wrapper for DrawList.lineRight in the current window.
pub inline fn lineRight(self: *Context, area: grid.Rect, row: usize, value: anytype, style: grid.CellStyle) void {
    return self.drawList().lineRight(area, row, value, style);
}

/// Consume a wheel step only inside the supplied viewport. Positive means down.
pub fn wheel(self: *Context, area: grid.Rect) i32 {
    if (!self.active()) return 0;
    const event = self.transition orelse return 0;
    if (event != .wheel or !area.contains(event.wheel.pos) or !self.window.hit_clip.contains(event.wheel.pos)) return 0;
    self.transition = null;
    return event.wheel.lines;
}

/// Offer the wheel step to the innermost viewport first. Leave it available
/// to the parent if the current viewport is already at that edge.
pub fn scrollWheel(self: *Context, area: grid.Rect, top: usize, max_top: usize) usize {
    if (!self.active()) return top;
    const event = self.transition orelse return top;
    if (event != .wheel or !area.contains(event.wheel.pos) or !self.window.hit_clip.contains(event.wheel.pos)) return top;
    const next = panes.scroll(top, event.wheel.lines, max_top);
    if (next != top) self.transition = null;
    return next;
}

/// Resolve input against the previous extent before following newly appended rows.
/// The returned half-open range is safe to slice even when the viewport is hidden.
pub fn viewport(self: *Context, area: grid.Rect, state: *panes.Viewport, count: usize, opts: panes.ViewportOptions) panes.Range {
    if (area.height <= 0 or area.width <= 0) return .{ .start = 0, .end = 0, .area = area };
    var top = if (self.disabled) state.top else self.scrollWheel(opts.wheel_area orelse area, state.top, state.max_top);
    var to_end = opts.to_end;
    if (opts.keyboard) {
        const page: i32 = area.height;
        if (self.shortcut(.up)) top -|= 1;
        if (self.shortcut(.down)) top = panes.scroll(top, 1, state.max_top);
        if (self.shortcut(.page_up)) top -|= area.rows();
        if (self.shortcut(.page_down)) top = panes.scroll(top, page, state.max_top);
        if (self.shortcut(.home)) top = 0;
        if (self.shortcut(.end)) to_end = true;
    }
    const follow = opts.follow and top == state.max_top;
    state.max_top = count -| area.rows();
    state.top = if (follow or to_end) state.max_top else @min(top, state.max_top);
    var content = area;
    if (area.width > 1 and (opts.scrollbar == .always or (opts.scrollbar == .auto and state.max_top > 0))) {
        content.width -= 1;
        const id = self.getId(.{ .int = @bitCast([2]i32{ area.x, area.y }) });
        state.top = scrollbar.draw(self, id, .y, area.takeColumns(-1), state.top, state.max_top, self.active() and !self.disabled);
    }
    return .{ .start = state.top, .end = @min(count, state.top +| area.rows()), .area = content };
}

/// Split left/right (.x) or top/bottom (.y). Pass a returned rectangle as
/// .area to nest another split without consuming more space in the flow.
pub fn split(self: *Context, name: []const u8, opts: splits_api.Options) splits_api.Pair {
    std.debug.assert(self.in_frame);
    const id = self.getId(.{ .str = name });
    var area = opts.area orelse self.availableRect();
    if (opts.area == null) {
        area.height = @min(area.height, grid.resolveSize(area.height, opts.height));
        self.advance(area);
    } else area = area.intersect(self.contentRect());
    const span = if (opts.axis == .x) area.width else area.height;
    const entry = self.splits.getOrPut(self.gpa, id) catch oom();
    const state = entry.value_ptr;
    if (!entry.found_existing or state.axis != opts.axis) state.* = splits_api.State.init(opts, span);
    var cut = state.resolve(opts, span);
    const handle = splits_api.divider(area, opts.axis, cut);
    const enabled = self.claimId(id, handle) and self.active() and !self.disabled;
    if (enabled) if (self.transition) |event| switch (event) {
        .mouse_down => |p| if (handle.contains(p) and self.window.hit_clip.contains(p)) {
            self.route.dragging = id;
        },
        .mouse_drag, .mouse_up => |p| if (self.route.dragging == id) {
            state.move(opts, span, if (opts.axis == .x) p.x -| area.x else p.y -| area.y);
            cut = state.resolve(opts, span);
        },
        else => {},
    };
    const layout = &self.window.splits;
    layout.placements.append(self.scratch.allocator(), .{
        .id = id,
        .area = area,
        .opts = opts,
        .cut = cut,
        .enabled = enabled,
    }) catch oom();
    var style = self.style.divider;
    if (self.route.dragging == id) style.bold = true;
    const screen: grid.Rect = .{ .x = 0, .y = 0, .width = self.size.width, .height = self.size.height };
    const junctions = self.paneClip(.junction, screen);
    layout.draw(&self.window.list, splits_api.divider(area, opts.axis, cut), opts.axis, self.style.divider_box, style, junctions);
    self.window.last_item_id = id;
    return splits_api.divide(area, opts.axis, cut);
}

/// Move the nearest enclosing divider on this axis from either pane.
/// Positive deltas move right or down. Resolve after focus registration.
pub fn moveDivider(self: *Context, axis: splits_api.Axis, delta: i32) void {
    std.debug.assert(self.in_frame);
    if (self.active() and !self.disabled and delta != 0)
        self.window.splits.movement = .{ .axis = axis, .delta = delta };
}

pub const ReserveOptions = struct {
    width: i32 = 0,
    height: i32 = 1,
};

/// Advance layout without drawing or taking input. Defaults to one full-width row.
/// Zero fills the remaining axis, negative sizes leave that many cells at the end.
pub fn reserve(self: *Context, opts: ReserveOptions) grid.Rect {
    const avail = self.availableRect();
    const pos = self.cursorScreenPos();
    const rect: grid.Rect = .{
        .x = pos.x,
        .y = pos.y,
        .width = grid.resolveSize(avail.width, opts.width),
        .height = grid.resolveSize(avail.height, opts.height),
    };
    self.advance(rect);
    self.window.last_item_id = null;
    self.window.last_item_visible = false;
    return rect;
}

pub const Interaction = struct {
    item: Item,
    rect: grid.Rect,
    focused: bool = false,
    hovered: bool = false,
    pressed: bool = false,
    held: bool = false,
    dragged: bool = false,
    released: bool = false,
    clicked: bool = false,
    activated: bool = false,
    mouse_x: i32 = 0,
    mouse_y: i32 = 0,

    pub fn shortcut(self: Interaction, key: Key) bool {
        return self.item.shortcut(key);
    }

    pub fn mousePress(self: Interaction) ?grid.Point {
        return self.item.mousePress();
    }

    pub fn rightClick(self: Interaction) ?grid.Point {
        return self.item.rightClick();
    }

    pub fn contextRequest(self: Interaction) ?grid.Point {
        return self.item.contextRequest();
    }
};

pub const InvisibleButtonOptions = struct {
    width: i32 = 0,
    height: i32 = 1,
    /// Set to false for a pointer target that leaves keyboard focus alone.
    tab_stop: bool = true,
};

/// Reserve an item without painting it. Mouse offsets are relative to
/// the unclipped rectangle, even on release outside it. Hover uses the last
/// reported pointer position. Enter and Space set activated.
/// Only a pointer release inside the item sets clicked.
pub fn invisibleButton(self: *Context, name: []const u8, opts: InvisibleButtonOptions) Interaction {
    const rect = self.reserve(.{ .width = opts.width, .height = opts.height });
    const id = self.getId(.{ .str = name });
    if (self.register(id, rect, .{ .tab_stop = opts.tab_stop }) != .visible or !self.active()) return .{ .item = self.lastItem(), .rect = rect };

    const held = self.route.held == id;
    const event = self.transition;
    const pointer = self.route.pointer;
    const inside = if (pointer) |p| rect.contains(p) and self.window.hit_clip.contains(p) else false;
    return .{
        .item = self.lastItem(),
        .rect = rect,
        .focused = opts.tab_stop and self.route.focused == id,
        .hovered = inside,
        .pressed = held and event != null and event.? == .mouse_down,
        .held = held,
        .dragged = held and event != null and event.? == .mouse_drag,
        .released = self.before.held == id and event != null and event.? == .mouse_up,
        .clicked = self.route.activate == id and self.route.release != null and inside,
        .activated = opts.tab_stop and self.route.activate == id and self.route.release == null,
        .mouse_x = if (pointer) |p| p.x -| rect.x else 0,
        .mouse_y = if (pointer) |p| p.y -| rect.y else 0,
    };
}

/// Register a custom pane for click and Tab focus without painting or advancing layout.
/// The caller draws its focus indicator and handles keys while focused.
pub fn focusRegion(self: *Context, name: []const u8, area: grid.Rect) bool {
    const id = self.getId(.{ .str = name });
    if (self.register(id, area, .{}) != .visible) return false;
    self.current.items[self.current.items.len - 1].region = true;
    return self.active() and self.focusedId() == id;
}

pub fn list(self: *Context, name: []const u8, area: grid.Rect, rows: []const panes.Row, selected: ?usize, opts: panes.ListOptions) panes.Result {
    const id = self.getId(.{ .str = name });
    var top: usize = 0;
    const height = area.rows() -| @as(usize, @intFromBool(opts.header != null));
    var previous_selection: ?Id = null;
    var reveal = opts.reveal;
    for (self.previous.items) |target| {
        if (target.id == id) {
            if (target.list) |state| {
                top = state.top;
                previous_selection = state.selected_id;
                if (selected) |i| {
                    if (height < state.height and i >= top and i - top < state.height)
                        reveal = true;
                }
            }
            break;
        }
    }
    const eligible = self.register(id, area, .{}) == .visible;
    const nav = if (self.navigation) |n| if (n.target == id) n.key else null else null;
    var options = opts;
    options.reveal = reveal;
    if (eligible and opts.header != null) _ = self.focusPaint(id, self.style.list_focused);
    self.pushId(.{ .int = id });
    defer self.popId();
    var result = panes.drawList(self, id, area, rows, selected, options, eligible and self.active(), top, nav);
    if (eligible) {
        // Use the final selection, including navigation and clicks, even when scrolled offscreen.
        const selected_id = if (result.selected) |i| self.getId(rows[i].id) else null;
        self.current.items[self.current.items.len - 1].list = .{
            .top = result.top,
            .height = height,
            .navigate_from = opts.navigate_from,
            .selected_id = selected_id,
        };
        if (self.transition) |event| {
            if (self.active() and event.is(.enter) and self.route.activate == id and self.route.focused == id)
                result.submitted = selected_id != null and selected_id == previous_selection;
        }
    }
    return result;
}
