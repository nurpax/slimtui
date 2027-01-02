const std = @import("std");
const tui = @import("slimtui");
const Io = std.Io;
const Dir = Io.Dir;
const Allocator = std.mem.Allocator;
const muted: tui.CellStyle = .{ .dim = true };
const accent: tui.CellStyle = .{ .fg = .{ .index = 6 }, .bold = true };

pub const std_options: std.Options = .{ .log_level = .warn };

const Entry = struct {
    name: []const u8,
    kind: Io.File.Kind,
    label: []const u8,
    style: ?tui.CellStyle,
    spans: [3]tui.Span = undefined,
    is_parent: bool = false,

    fn before(_: void, lhs: Entry, rhs: Entry) bool {
        if ((lhs.kind == .directory) != (rhs.kind == .directory)) return lhs.kind == .directory;
        const order = std.ascii.orderIgnoreCase(lhs.name, rhs.name);
        return if (order == .eq) std.mem.lessThan(u8, lhs.name, rhs.name) else order == .lt;
    }
};

// The directory owns names and filtered indices until a successful rescan.
const Directory = struct {
    dir: Dir,
    arena: std.heap.ArenaAllocator,
    path: []const u8,
    entries: []Entry,
    matches: []usize,
    rows: []tui.ListRow,
    count: usize = 0,
    selected: ?usize = null,

    fn load(gpa: Allocator, io: Io, parent: Dir, path: []const u8) !Directory {
        const dir = try parent.openDir(io, path, .{ .iterate = true, .follow_symlinks = false });
        errdefer dir.close(io);
        var arena_instance: std.heap.ArenaAllocator = .init(gpa);
        errdefer arena_instance.deinit();
        const arena = arena_instance.allocator();
        var buf: [Dir.max_path_bytes]u8 = undefined;
        const len = try dir.realPath(io, &buf);
        const absolute = try arena.dupe(u8, buf[0..len]);
        var entries: std.ArrayList(Entry) = .empty;
        if (Dir.path.dirname(absolute) != null) {
            try entries.append(arena, .{
                .name = "..",
                .kind = .directory,
                .is_parent = true,
                .label = "..",
                .style = accent,
            });
        }
        const first_file = entries.items.len;
        var it = dir.iterate();
        while (try it.next(io)) |item| {
            const name = try arena.dupe(u8, item.name);
            const kind = if (item.kind == .unknown)
                if (dir.statFile(io, name, .{ .follow_symlinks = false })) |st| st.kind else |_| .unknown
            else
                item.kind;
            const suffix: []const u8 = switch (kind) {
                .directory => "/",
                .sym_link => "@",
                else => "",
            };
            try entries.append(arena, .{
                .name = name,
                .kind = kind,
                .label = if (suffix.len == 0) name else try std.mem.concat(arena, u8, &.{ name, suffix }),
                .style = switch (kind) {
                    .directory => accent,
                    .file => null,
                    else => muted,
                },
            });
        }
        std.mem.sort(Entry, entries.items[first_file..], {}, Entry.before);
        const matches = try arena.alloc(usize, entries.items.len);
        const rows = try arena.alloc(tui.ListRow, entries.items.len);
        return .{ .dir = dir, .arena = arena_instance, .path = absolute, .entries = entries.items, .matches = matches, .rows = rows };
    }

    fn deinit(self: *Directory, io: Io) void {
        self.dir.close(io);
        self.arena.deinit();
    }

    fn fileCount(self: *const Directory) usize {
        if (self.entries.len != 0 and self.entries[0].is_parent) return self.entries.len - 1;
        return self.entries.len;
    }

    fn current(self: *const Directory) ?*const Entry {
        return &self.entries[self.matches[self.selected orelse return null]];
    }

    fn filter(self: *Directory, query: []const u8, preferred: ?[]const u8) void {
        self.count = 0;
        self.selected = null;
        for (self.entries, 0..) |*entry, i| {
            const id: tui.IdKey = .{ .str = entry.name };
            if (query.len == 0) {
                self.rows[self.count] = tui.ListRow.init(id, entry.label, entry.style);
            } else {
                if (entry.is_parent) continue;
                const start = std.ascii.findIgnoreCase(entry.name, query) orelse continue;
                const end = start + query.len;
                // ListRow stores a pointer to the spans. Keep them on the entry
                // so ctx.list() can read them after filter() returns.
                entry.spans = .{
                    .{ .text = entry.label[0..start] },
                    .{ .text = entry.label[start..end], .fg = .{ .index = 221 }, .underline = true },
                    .{ .text = entry.label[end..] },
                };
                self.rows[self.count] = tui.ListRow.init(id, tui.rich(&entry.spans), entry.style);
            }
            // Keep the first real entry selected on arrival, even with .. above it.
            if (self.selected == null and !entry.is_parent) self.selected = self.count;
            if (preferred) |name| {
                if (std.mem.eql(u8, name, entry.name)) self.selected = self.count;
            }
            self.matches[self.count] = i;
            self.count += 1;
        }
    }
};

const Preview = struct {
    const limit = 256 * 1024;
    arena: std.heap.ArenaAllocator,
    entry: ?usize = null,
    lines: std.ArrayList([]const u8) = .empty,
    info: []const u8 = "",
    size: []const u8 = "",
    scroll: tui.Viewport = .{},
    readable: bool = false,

    fn init(gpa: Allocator) Preview {
        return .{ .arena = .init(gpa) };
    }

    fn deinit(self: *Preview) void {
        self.arena.deinit();
    }

    fn reset(self: *Preview) void {
        _ = self.arena.reset(.free_all);
        self.* = .{ .arena = self.arena };
    }

    fn update(self: *Preview, io: Io, dir: *const Directory) void {
        const index = if (dir.selected) |i| dir.matches[i] else null;
        if (self.entry == index) return;
        self.reset();
        self.entry = index;
        const entry = dir.current() orelse return;
        if (entry.is_parent) {
            self.info = "Parent directory";
            return;
        }
        self.read(io, dir.dir, entry) catch |err| {
            self.info = @errorName(err);
            self.lines.clearRetainingCapacity();
        };
    }

    fn read(self: *Preview, io: Io, dir: Dir, entry: *const Entry) !void {
        const arena = self.arena.allocator();
        switch (entry.kind) {
            .directory => {
                const child = try dir.openDir(io, entry.name, .{ .iterate = true, .follow_symlinks = false });
                defer child.close(io);
                // Summarize a bounded sample without creating a second file list.
                var folders: usize = 0;
                var files: usize = 0;
                var it = child.iterate();
                while (folders + files < 128) {
                    const item = try it.next(io) orelse break;
                    if (item.kind == .directory) folders += 1 else files += 1;
                }
                const more = folders + files == 128 and try it.next(io) != null;
                self.info = if (folders + files == 0) "Empty directory" else try std.fmt.allocPrint(arena, "{s}{d} {s} · {d} {s}", .{
                    if (more) "First 128 entries · " else "",
                    folders,
                    if (folders == 1) "directory" else "directories",
                    files,
                    if (files == 1) "file" else "files",
                });
                return;
            },
            .sym_link => {
                self.info = "Symbolic link · not followed";
                return;
            },
            .file => {},
            else => {
                self.info = "Special file · preview disabled";
                return;
            },
        }
        const st = try dir.statFile(io, entry.name, .{ .follow_symlinks = false });
        if (st.kind != .file) return error.EntryChanged;
        const file = try dir.openFile(io, entry.name, .{ .follow_symlinks = false, .allow_directory = false });
        defer file.close(io);
        const actual = try file.stat(io);
        if (actual.kind != .file) return error.EntryChanged;
        const bytes = try arena.alloc(u8, @intCast(@min(limit, actual.size)));
        const data = bytes[0..try file.readPositionalAll(io, bytes, 0)];
        if (std.mem.findScalar(u8, data, 0) != null) {
            self.info = "Binary file";
            self.size = try std.fmt.allocPrint(arena, "{d} bytes", .{actual.size});
            return;
        }
        self.size = try std.fmt.allocPrint(arena, "{d} bytes{s}", .{ actual.size, if (actual.size > limit) " · first 256 KiB" else @as([]const u8, "") });
        var lines = std.mem.splitScalar(u8, data, '\n');
        while (lines.next()) |line| {
            if (line.len == 0 and lines.peek() == null) break;
            try self.lines.append(arena, std.mem.trimEnd(u8, line, "\r"));
        }
        self.readable = true;
    }

    fn draw(self: *Preview, ctx: *tui.Context, area: tui.Rect, entry: ?*const Entry, focused: bool) void {
        const item = entry orelse return;
        if (item.kind == .directory) {
            ctx.line(area, 0, item.name, accent);
            ctx.line(area, 1, self.info, muted);
            ctx.line(area, 3, if (item.is_parent) "→ Go up" else "→ Enter directory", .{});
            return;
        }
        if (!self.readable or self.lines.items.len == 0) {
            ctx.line(area, 0, if (self.readable) "Empty file" else self.info, muted);
            return;
        }
        const visible = ctx.viewport(area, &self.scroll, self.lines.items.len, .{ .keyboard = focused, .scrollbar = .auto });
        for (self.lines.items[visible.start..visible.end], 0..) |line, i| ctx.line(visible.area, i, line, .{});
    }
};

const Action = enum { none, open, parent, refresh };

const Browser = struct {
    gpa: Allocator,
    io: Io,
    directory: Directory,
    preview: Preview,
    query: tui.FixedTextBuffer(256) = .{},
    // Each directory has a distinct list ID. Focus the new list on its first frame.
    entering_directory: bool = true,
    reveal: bool = true,
    message: []const u8 = "",

    fn init(gpa: Allocator, io: Io, parent: Dir, path: []const u8) !Browser {
        var dir = try Directory.load(gpa, io, parent, path);
        dir.filter("", null);
        return .{ .gpa = gpa, .io = io, .directory = dir, .preview = Preview.init(gpa) };
    }

    fn deinit(self: *Browser) void {
        self.preview.deinit();
        self.directory.deinit(self.io);
    }

    fn refilter(self: *Browser) void {
        const dir = &self.directory;
        dir.filter(self.query.slice(), if (dir.current()) |e| e.name else null);
        self.message = "";
        self.reveal = true;
    }

    // Swap only after a complete scan. Keep the old pane usable on failure.
    fn apply(self: *Browser, action: Action) !void {
        const dir = &self.directory;
        self.message = "";
        const path = switch (action) {
            .open => if (dir.current()) |entry| entry.name else return,
            .parent => "..",
            .refresh => ".",
            .none => return,
        };
        var replacement = try Directory.load(self.gpa, self.io, dir.dir, path);
        const preferred = switch (action) {
            .parent => Dir.path.basename(dir.path),
            .refresh => if (dir.current()) |e| e.name else null,
            else => null,
        };
        if (action != .refresh) self.query.clear();
        replacement.filter(self.query.slice(), preferred);
        self.preview.reset();
        dir.deinit(self.io);
        dir.* = replacement;
        self.reveal = true;
        if (action != .refresh) self.entering_directory = true;
    }

    fn footer(self: *Browser, ctx: *tui.Context, size: tui.Size, hints: []const u8) void {
        if (size.height == 0) return;
        const style: tui.CellStyle = .{ .fg = .{ .index = 252 }, .bg = .{ .index = 236 } };
        const bar = ctx.contentRect().lastRow();
        if (self.message.len != 0) return ctx.line(bar, 0, self.message, style);
        var buf: [Dir.max_path_bytes + 96]u8 = undefined;
        const label = if (self.directory.current()) |e|
            if (self.preview.size.len > 0 and size.width >= 48) std.fmt.bufPrint(&buf, "{s}  {s}", .{ e.name, self.preview.size }) catch e.name else e.name
        else
            "";
        const reserve = @min(bar.columns() / 2, ctx.textWidth(label) +| 2);
        const left, const right = bar.splitAtColumn(@min(ctx.textWidth(hints), bar.columns() - reserve));
        ctx.line(left, 0, hints, style);
        ctx.lineRight(right, 0, label, style);
    }

    // The filter replaces the list heading, so the first row stays put.
    fn drawFiles(self: *Browser, ctx: *tui.Context, files: tui.Rect, editing: bool) bool {
        const dir = &self.directory;
        var filter_id: ?tui.Id = null;
        var submitted = false;
        var area = files;
        var buf: [300]u8 = undefined;
        var header: ?[]const u8 = "Files";
        if (editing and area.height != 0) {
            const filter = ctx.inputTextInto("/", self.query.view(), .{ .area = area.takeRows(1) });
            filter_id = ctx.getItemId();
            if (filter.changed) self.refilter();
            submitted = filter.submitted;
            header = null;
            area = area.insetRows(1, 0);
        } else if (self.query.len != 0) {
            header = std.fmt.bufPrint(&buf, "Files / {s}", .{self.query.slice()}) catch unreachable;
        } else if (dir.fileCount() == 0) header = "Empty directory";

        if (!ctx.beginChild("files", .{ .area = area })) return false;
        defer ctx.endChild();
        const list = ctx.list(dir.path, ctx.contentRect(), dir.rows[0..dir.count], dir.selected, .{
            .header = header,
            .empty = if (dir.fileCount() == 0) "" else "No matches",
            .reveal = self.reveal,
            .navigate_from = filter_id,
        });
        self.reveal = files.height < 2 or files.width < 4;
        if (dir.selected != list.selected) self.message = "";
        dir.selected = list.selected;
        return submitted or list.submitted;
    }

    fn draw(self: *Browser, ctx: *tui.Context, size: tui.Size) Action {
        if (ctx.globalShortcut(.ctrl('q'))) ctx.requestQuit();
        if (!ctx.isPopupOpen("preview-full")) {
            const action = self.drawSplit(ctx, size);
            if (action != .none) return action;
        }
        if (ctx.beginPopupModal("preview-full", .{ .title_bar = false, .border = false })) {
            defer ctx.endPopup();
            if (ctx.shortcut(.alt(.up))) {
                ctx.closeCurrentPopup();
                return .parent;
            }
            if (ctx.shortcut(.left) or ctx.shortcut(.escape) or ctx.shortcut(.backspace)) {
                ctx.closeCurrentPopup();
            } else {
                self.preview.draw(ctx, ctx.contentRect().insetRows(0, 1), self.directory.current(), true);
                self.footer(ctx, size, " ←/Esc Back  ↑↓ Scroll  Ctrl+Q Quit ");
                return .none;
            }
        } else return .none;

        // Submit the restored control before the next key arrives.
        self.reveal = true;
        return self.drawSplit(ctx, size);
    }

    fn drawSplit(self: *Browser, ctx: *tui.Context, size: tui.Size) Action {
        const dir = &self.directory;
        if (ctx.shortcut(.alt(.up))) return .parent;

        const can_show_files = size.height >= 4 and size.width >= 4;
        const original = ctx.style.text;
        ctx.style.text = accent;
        if (!can_show_files) ctx.text("Resize to show files (4 rows minimum)") else ctx.text(dir.path);
        ctx.style.text = original;
        const split = ctx.split("browser", .{ .height = -1, .resize = .keep_first, .initial_cells = 34, .min_first = 16, .min_second = 18 });
        const has_preview = split.second.width > 0;

        var editing = ctx.focusedId() == ctx.getId(.{ .str = "/" }) and !self.entering_directory;
        // A resize can hide the focused pane and clear focus.
        // Return focus to Files, just as when entering a directory.
        if (self.entering_directory or ctx.focusedId() == null) {
            ctx.focusNextItem(.always);
            self.entering_directory = false;
        }
        if (ctx.shortcut(.ctrl('f')) or ctx.shortcut(.char('/'))) {
            editing = true;
            ctx.focusNextItem(.always);
        } else if (ctx.isChildFocused("preview")) {
            if (!has_preview or ctx.shortcut(.left) or ctx.shortcut(.backspace) or ctx.shortcut(.escape))
                ctx.focusNextItem(.always);
        } else if ((editing or self.query.len != 0) and ctx.shortcut(.escape)) {
            self.query.clear();
            self.refilter();
            editing = false;
            ctx.focusNextItem(.always);
        } else if (ctx.isChildFocused("files") and (ctx.shortcut(.left) or ctx.shortcut(.backspace))) {
            return .parent;
        }

        const submitted = self.drawFiles(ctx, split.first, editing);
        self.preview.update(self.io, dir);
        if (can_show_files) if (dir.current()) |entry| {
            const right = ctx.isChildFocused("files") and ctx.shortcut(.right);
            const expand = ctx.isChildFocused("preview") and (ctx.shortcut(.enter) or ctx.shortcut(.right));
            if (right and has_preview and entry.kind != .directory) {
                ctx.focusNextItem(.always);
            } else if (submitted or right or expand) {
                if (entry.is_parent) return .parent;
                if (entry.kind == .directory) return .open;
                if (self.preview.readable) {
                    ctx.openPopup("preview-full");
                    return .none;
                }
            }
        };
        if (ctx.beginChild("preview", .{ .area = split.second, .focusable = true })) {
            defer ctx.endChild();
            self.preview.draw(ctx, ctx.contentRect(), dir.current(), ctx.isWindowFocused());
        }
        if (ctx.shortcut(.f5)) return .refresh;
        if (editing) {
            self.footer(ctx, size, " ↑↓ Select  Enter Open  Esc Clear  Ctrl+Q Quit ");
        } else if (ctx.isChildFocused("preview")) {
            self.footer(ctx, size, if (self.preview.readable) " ← Files  ↑↓ Scroll  → Expand  Ctrl+Q Quit " else " ← Files  Ctrl+Q Quit ");
        } else {
            self.footer(ctx, size, if (size.width >= 76) " ← Parent  → Open  / or Ctrl+F Filter  Ctrl+Q Quit " else " ← Parent  → Open  / Filter  Ctrl+Q Quit ");
        }
        return .none;
    }
};

pub fn main(process: std.process.Init) !void {
    const args = try process.minimal.args.toSlice(process.arena.allocator());
    var app: Browser = try .init(process.gpa, process.io, Dir.cwd(), if (args.len > 1) args[1] else ".");
    defer app.deinit();
    const terminal = try tui.Terminal.init(process);
    defer terminal.deinit();
    var ctx: tui.Context = .init(process.gpa);
    defer ctx.deinit();
    while (try terminal.nextFrame(&ctx)) {
        const fb = terminal.framebuffer();
        const action = app.draw(&ctx, fb.size());
        try ctx.endFrame(fb);
        if (action == .none) {
            try terminal.present();
        } else {
            app.apply(action) catch |err| {
                app.message = @errorName(err);
            };
        }
    }
}

const t = std.testing;

fn frame(app: *Browser, ctx: *tui.Context, fb: *tui.Framebuffer, events: []const tui.Event) !Action {
    const action = try drawFrame(app, ctx, fb, events);
    if (ctx.framePending()) _ = try drawFrame(app, ctx, fb, &.{});
    return action;
}

fn drawFrame(app: *Browser, ctx: *tui.Context, fb: *tui.Framebuffer, events: []const tui.Event) !Action {
    ctx.beginFrame(.{ .size = fb.size(), .events = events });
    const action = app.draw(ctx, fb.size());
    try ctx.endFrame(fb);
    try app.apply(action);
    return action;
}

test "typing and Enter in Filter open the new match in one frame" {
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    const io = t.io;
    try tmp.dir.writeFile(io, .{ .sub_path = "apple", .data = "first" });
    try tmp.dir.writeFile(io, .{ .sub_path = "application", .data = "second" });
    var app: Browser = try .init(t.allocator, io, tmp.dir, ".");
    defer app.deinit();
    var ctx: tui.Context = .init(t.allocator);
    defer ctx.deinit();
    var fb: tui.Framebuffer = try .init(t.allocator, 72, 10);
    defer fb.deinit();
    _ = try frame(&app, &ctx, &fb, &.{});
    try t.expectEqualStrings("apple", app.directory.current().?.name);
    _ = try frame(&app, &ctx, &fb, &.{.press(.ctrl('f'))});
    try t.expectEqual(.none, try frame(&app, &ctx, &fb, &.{ .{ .text = "appli" }, .press(.enter) }));
    try t.expect(ctx.isPopupOpen("preview-full"));
    try t.expectEqualStrings("application", app.directory.current().?.name);
    try t.expectEqualStrings("second", app.preview.lines.items[0]);

    _ = try frame(&app, &ctx, &fb, &.{});
    _ = try frame(&app, &ctx, &fb, &.{ .press(.escape), .{ .text = "q" } });
    while (ctx.framePending()) _ = try frame(&app, &ctx, &fb, &.{});
    try t.expect(!ctx.quitRequested());
    try t.expectEqualStrings("appliq", app.query.slice());
}

test "filter, refresh and parent navigation preserve file identity" {
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    const io = t.io;
    try tmp.dir.createDirPath(io, "sub");
    try tmp.dir.writeFile(io, .{ .sub_path = "sub/child", .data = "inside" });
    try tmp.dir.writeFile(io, .{ .sub_path = "report##猫.txt", .data = "line one\nline two\n" });
    var app: Browser = try .init(t.allocator, io, tmp.dir, ".");
    defer app.deinit();
    var ctx: tui.Context = .init(t.allocator);
    defer ctx.deinit();
    var fb: tui.Framebuffer = try .init(t.allocator, 72, 10);
    defer fb.deinit();
    _ = try frame(&app, &ctx, &fb, &.{});
    const focus = ctx.focusedId();
    _ = try frame(&app, &ctx, &fb, &.{.press(.down)});
    try t.expectEqual(focus, ctx.focusedId());
    try t.expectEqualStrings("report##猫.txt", app.directory.current().?.name);
    try t.expectEqualStrings("line one", app.preview.lines.items[0]);
    _ = try frame(&app, &ctx, &fb, &.{.{ .text = "/" }});
    _ = try frame(&app, &ctx, &fb, &.{.{ .text = "REPORT" }});
    try t.expectEqual(1, app.directory.count);
    try t.expectEqualStrings("report##猫.txt", app.directory.current().?.name);
    try t.expectEqual(.none, try frame(&app, &ctx, &fb, &.{.press(.enter)}));
    try t.expect(ctx.isPopupOpen("preview-full"));
    _ = try frame(&app, &ctx, &fb, &.{});
    _ = try frame(&app, &ctx, &fb, &.{.press(.escape)});
    _ = try frame(&app, &ctx, &fb, &.{});
    try t.expectEqual(.none, try frame(&app, &ctx, &fb, &.{.press(.escape)}));
    try t.expectEqualStrings("", app.query.slice());
    _ = try frame(&app, &ctx, &fb, &.{});
    try tmp.dir.writeFile(io, .{ .sub_path = "before.txt", .data = "new" });
    try t.expectEqual(.refresh, try frame(&app, &ctx, &fb, &.{.press(.f5)}));
    try t.expectEqual(3, app.directory.selected.?);
    try t.expectEqualStrings("report##猫.txt", app.directory.current().?.name);
    _ = try frame(&app, &ctx, &fb, &.{.{ .text = "/" }});
    _ = try frame(&app, &ctx, &fb, &.{.{ .text = "none" }});
    try t.expect(app.directory.current() == null and app.preview.entry == null);
    try t.expectEqual(.none, try frame(&app, &ctx, &fb, &.{.press(.enter)}));
    try app.query.set("sub");
    app.refilter();
    _ = try frame(&app, &ctx, &fb, &.{.press(.enter)});
    try t.expectEqualStrings("child", app.directory.current().?.name);
    try app.apply(.parent);
    try t.expectEqualStrings("sub", app.directory.current().?.name);
}

test "vanished directories, binary files and terminal control bytes are safe to browse" {
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    const io = t.io;
    try tmp.dir.createDirPath(io, "gone");
    try tmp.dir.writeFile(io, .{ .sub_path = "binary", .data = "\x00\x01" });
    try tmp.dir.writeFile(io, .{ .sub_path = "escaped", .data = "\x1b[2Jtext" });
    var app: Browser = try .init(t.allocator, io, tmp.dir, ".");
    defer app.deinit();
    try tmp.dir.deleteDir(io, "gone");
    try t.expectError(error.FileNotFound, app.apply(.open));
    try t.expectEqualStrings("gone", app.directory.current().?.name);
    try app.query.set("binary");
    app.refilter();
    app.preview.update(io, &app.directory);
    try t.expect(!app.preview.readable);
    try t.expectEqual(0, app.preview.lines.items.len);
    try app.query.set("escaped");
    app.refilter();
    var ctx: tui.Context = .init(t.allocator);
    defer ctx.deinit();
    var fb: tui.Framebuffer = try .init(t.allocator, 70, 10);
    defer fb.deinit();
    _ = try frame(&app, &ctx, &fb, &.{});
    const text = try fb.rowText(t.allocator, 1);
    defer t.allocator.free(text);
    try t.expect(std.mem.find(u8, text, "�[2Jtext") != null);
}

test "returning from the viewer reveals a selection beyond the first page" {
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    const io = t.io;
    for ([_][]const u8{ "aa", "bb", "cc", "dd", "ee" }) |name|
        try tmp.dir.writeFile(io, .{ .sub_path = name, .data = "one\ntwo\nthree\nfour\nfive\nsix\nseven\n" });
    var app: Browser = try .init(t.allocator, io, tmp.dir, ".");
    defer app.deinit();
    var ctx: tui.Context = .init(t.allocator);
    defer ctx.deinit();
    var fb: tui.Framebuffer = try .init(t.allocator, 72, 7);
    defer fb.deinit();
    _ = try frame(&app, &ctx, &fb, &.{});
    _ = try frame(&app, &ctx, &fb, &.{.press(.end)});
    try t.expectEqualStrings("ee", app.directory.current().?.name);
    _ = try frame(&app, &ctx, &fb, &.{.press(.enter)});
    _ = try frame(&app, &ctx, &fb, &.{});
    _ = try frame(&app, &ctx, &fb, &.{.press(.down)});
    try t.expectEqual(1, app.preview.scroll.top);
    _ = try frame(&app, &ctx, &fb, &.{.press(.escape)});
    _ = try frame(&app, &ctx, &fb, &.{});
    const text = try fb.rowText(t.allocator, 5);
    defer t.allocator.free(text);
    try t.expect(std.mem.startsWith(u8, text, "> ee"));
}

test "symlink previews do not read their target and large files are bounded" {
    if (@import("builtin").os.tag == .windows) return error.SkipZigTest;
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    const io = t.io;
    const bytes = try t.allocator.alloc(u8, Preview.limit + 50);
    defer t.allocator.free(bytes);
    @memset(bytes, 'x');
    try tmp.dir.writeFile(io, .{ .sub_path = "big", .data = bytes });
    try tmp.dir.symLink(io, "big", "link", .{});
    var app: Browser = try .init(t.allocator, io, tmp.dir, ".");
    defer app.deinit();
    app.preview.update(io, &app.directory);
    try t.expectEqual(Preview.limit, app.preview.lines.items[0].len);
    try app.query.set("link");
    app.refilter();
    app.preview.update(io, &app.directory);
    try t.expect(!app.preview.readable and app.preview.lines.items.len == 0);
    try t.expectEqualStrings("Symbolic link · not followed", app.preview.info);
}

test "Escape returns focus to Files and a queued Ctrl+F starts a new query" {
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    const io = t.io;
    try tmp.dir.writeFile(io, .{ .sub_path = "apple", .data = "" });
    try tmp.dir.writeFile(io, .{ .sub_path = "xray", .data = "" });
    var app: Browser = try .init(t.allocator, io, tmp.dir, ".");
    defer app.deinit();
    var ctx: tui.Context = .init(t.allocator);
    defer ctx.deinit();
    var fb: tui.Framebuffer = try .init(t.allocator, 72, 10);
    defer fb.deinit();
    _ = try frame(&app, &ctx, &fb, &.{});
    _ = try frame(&app, &ctx, &fb, &.{.{ .text = "/" }});
    _ = try frame(&app, &ctx, &fb, &.{.{ .text = "apple" }});
    _ = try frame(&app, &ctx, &fb, &.{ .press(.escape), .press(.ctrl('f')), .{ .text = "x" } });
    try t.expectEqualStrings("", app.query.slice());
    try t.expectEqual(3, app.directory.count);
    try t.expect(ctx.hasPendingInput());
    try t.expect(ctx.isChildFocused("files"));
    _ = try frame(&app, &ctx, &fb, &.{});
    _ = try frame(&app, &ctx, &fb, &.{});
    try t.expectEqualStrings("x", app.query.slice());
    try t.expectEqualStrings("xray", app.directory.current().?.name);
    try t.expect(!ctx.quitRequested());
}

test "entering include shows .. above slimtui.h and going back restores include" {
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    const io = t.io;
    try tmp.dir.createDirPath(io, "examples");
    try tmp.dir.createDirPath(io, "include");
    try tmp.dir.writeFile(io, .{ .sub_path = "include/slimtui.h", .data = "header" });
    var app: Browser = try .init(t.allocator, io, tmp.dir, ".");
    defer app.deinit();
    var ctx: tui.Context = .init(t.allocator);
    defer ctx.deinit();
    var fb: tui.Framebuffer = try .init(t.allocator, 72, 10);
    defer fb.deinit();
    _ = try frame(&app, &ctx, &fb, &.{});
    _ = try frame(&app, &ctx, &fb, &.{.press(.down)});
    try t.expectEqual(.open, try frame(&app, &ctx, &fb, &.{.press(.enter)}));
    _ = try frame(&app, &ctx, &fb, &.{});
    try t.expect(!ctx.isPopupOpen("preview-full"));
    try t.expectEqualStrings("slimtui.h", app.directory.current().?.name);
    const first = try fb.rowText(t.allocator, 2);
    defer t.allocator.free(first);
    try t.expect(std.mem.startsWith(u8, first, "  .. "));
    try t.expectEqual(1, app.directory.fileCount());
    _ = try frame(&app, &ctx, &fb, &.{.{ .text = "/" }});
    _ = try frame(&app, &ctx, &fb, &.{.{ .text = "." }});
    try t.expectEqual(1, app.directory.count);
    try t.expectEqualStrings("slimtui.h", app.directory.current().?.name);
    _ = try frame(&app, &ctx, &fb, &.{.press(.escape)});
    _ = try frame(&app, &ctx, &fb, &.{.press(.up)});
    try t.expect(app.directory.current().?.is_parent);
    try t.expectEqual(.parent, try frame(&app, &ctx, &fb, &.{.press(.enter)}));
    try t.expectEqualStrings("include", app.directory.current().?.name);
}

test "empty directory offers parent navigation without automatically selecting it" {
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.createDirPath(t.io, "empty");
    var app: Browser = try .init(t.allocator, t.io, tmp.dir, "empty");
    defer app.deinit();
    var ctx: tui.Context = .init(t.allocator);
    defer ctx.deinit();
    var fb: tui.Framebuffer = try .init(t.allocator, 72, 10);
    defer fb.deinit();
    _ = try frame(&app, &ctx, &fb, &.{});
    try t.expectEqual(0, app.directory.fileCount());
    try t.expect(app.directory.current() == null);
    try t.expectEqual(.none, try frame(&app, &ctx, &fb, &.{.press(.enter)}));
    _ = try frame(&app, &ctx, &fb, &.{.press(.up)});
    try t.expectEqual(.parent, try frame(&app, &ctx, &fb, &.{.press(.enter)}));
    try t.expectEqualStrings("empty", app.directory.current().?.name);
}

test "filter submission waits until the list can display a filename" {
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.writeFile(t.io, .{ .sub_path = "apple", .data = "first" });
    try tmp.dir.writeFile(t.io, .{ .sub_path = "application", .data = "second" });
    var app: Browser = try .init(t.allocator, t.io, tmp.dir, ".");
    defer app.deinit();
    var ctx: tui.Context = .init(t.allocator);
    defer ctx.deinit();
    var fb: tui.Framebuffer = try .init(t.allocator, 72, 3);
    defer fb.deinit();
    _ = try frame(&app, &ctx, &fb, &.{});
    _ = try frame(&app, &ctx, &fb, &.{.press(.ctrl('f'))});
    try t.expectEqual(.none, try frame(&app, &ctx, &fb, &.{ .{ .text = "appli" }, .press(.enter) }));
    try t.expectEqualStrings("application", app.directory.current().?.name);
    const notice = try fb.rowText(t.allocator, 0);
    defer t.allocator.free(notice);
    try t.expect(std.mem.startsWith(u8, notice, "Resize"));
    try fb.resize(72, 4);
    try t.expectEqual(.none, try frame(&app, &ctx, &fb, &.{}));
    const row = try fb.rowText(t.allocator, 2);
    defer t.allocator.free(row);
    try t.expect(std.mem.find(u8, row, "application") != null);
    try t.expectEqual(.none, try frame(&app, &ctx, &fb, &.{.press(.enter)}));
}

test "Files, preview and fullscreen share the selection and scroll offset" {
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    const text = "first\nsecond\nthird\nfourth\nfifth\nsixth\nseventh\neighth\nninth\n";
    try tmp.dir.writeFile(t.io, .{ .sub_path = "notes", .data = text });
    var app: Browser = try .init(t.allocator, t.io, tmp.dir, ".");
    defer app.deinit();
    var ctx: tui.Context = .init(t.allocator);
    defer ctx.deinit();
    var fb: tui.Framebuffer = try .init(t.allocator, 80, 7);
    defer fb.deinit();

    _ = try frame(&app, &ctx, &fb, &.{});
    try t.expect(ctx.isChildFocused("files"));
    const first = try fb.rowText(t.allocator, 1);
    defer t.allocator.free(first);
    try t.expect(std.mem.find(u8, first, "│first") != null);
    const footer = try fb.rowText(t.allocator, 6);
    defer t.allocator.free(footer);
    try t.expect(std.mem.find(u8, footer, "notes  ") != null);
    try t.expect(std.mem.endsWith(u8, footer, "bytes"));
    _ = try frame(&app, &ctx, &fb, &.{.press(.right)});
    try t.expect(ctx.isChildFocused("preview"));
    _ = try frame(&app, &ctx, &fb, &.{.press(.down)});
    try t.expectEqual(1, app.preview.scroll.top);
    try t.expectEqual(.none, try frame(&app, &ctx, &fb, &.{.press(.right)}));
    _ = try frame(&app, &ctx, &fb, &.{});
    const full = try fb.rowText(t.allocator, 0);
    defer t.allocator.free(full);
    try t.expect(std.mem.startsWith(u8, full, "second"));
    _ = try frame(&app, &ctx, &fb, &.{.press(.left)});
    try t.expect(!ctx.isPopupOpen("preview-full"));
    _ = try frame(&app, &ctx, &fb, &.{});
    try t.expect(ctx.isChildFocused("preview"));
    try t.expectEqual(1, app.preview.scroll.top);
    _ = try frame(&app, &ctx, &fb, &.{.press(.left)});
    try t.expect(ctx.isChildFocused("files"));
    _ = try frame(&app, &ctx, &fb, &.{.press(.tab)});
    try t.expect(ctx.isChildFocused("preview"));
    _ = try frame(&app, &ctx, &fb, &.{.press(.escape)});
    try t.expect(ctx.isChildFocused("files"));
    const click: tui.Point = .{ .x = 45, .y = 2 };
    _ = try frame(&app, &ctx, &fb, &.{.{ .mouse_down = click }});
    _ = try frame(&app, &ctx, &fb, &.{.{ .mouse_up = click }});
    try t.expect(ctx.isChildFocused("preview"));
    try t.expectEqual(.none, try frame(&app, &ctx, &fb, &.{.press(.enter)}));
}

test "directory summary, arrow traversal and Alt+Up" {
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.createDirPath(t.io, "sub/nested");
    try tmp.dir.writeFile(t.io, .{ .sub_path = "sub/not-a-row", .data = "" });
    var app: Browser = try .init(t.allocator, t.io, tmp.dir, ".");
    defer app.deinit();
    var ctx: tui.Context = .init(t.allocator);
    defer ctx.deinit();
    var fb: tui.Framebuffer = try .init(t.allocator, 80, 10);
    defer fb.deinit();
    _ = try frame(&app, &ctx, &fb, &.{});
    try t.expectEqualStrings("1 directory · 1 file", app.preview.info);
    try t.expectEqual(0, app.preview.lines.items.len);
    for ([_]tui.Event{ .press(.left), .press(.alt(.up)) }) |back| {
        try t.expectEqual(.open, try frame(&app, &ctx, &fb, &.{.press(.right)}));
        _ = try frame(&app, &ctx, &fb, &.{});
        try t.expectEqualStrings("nested", app.directory.current().?.name);
        try t.expectEqual(.parent, try frame(&app, &ctx, &fb, &.{back}));
        _ = try frame(&app, &ctx, &fb, &.{});
        try t.expectEqualStrings("sub", app.directory.current().?.name);
    }
}

test "filter replaces the heading, owns editing keys and navigates matching rows" {
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    for ([_][]const u8{ "qa", "qb", "ignored" }) |name|
        try tmp.dir.writeFile(t.io, .{ .sub_path = name, .data = name });
    var app: Browser = try .init(t.allocator, t.io, tmp.dir, ".");
    defer app.deinit();
    var ctx: tui.Context = .init(t.allocator);
    defer ctx.deinit();
    var fb: tui.Framebuffer = try .init(t.allocator, 72, 8);
    defer fb.deinit();
    _ = try frame(&app, &ctx, &fb, &.{});
    _ = try frame(&app, &ctx, &fb, &.{.press(.ctrl('f'))});
    _ = try frame(&app, &ctx, &fb, &.{.{ .text = "q" }});
    try t.expect(!ctx.quitRequested());
    try t.expectEqual(.none, try frame(&app, &ctx, &fb, &.{.press(.left)}));
    try t.expectEqual(.none, try frame(&app, &ctx, &fb, &.{.press(.right)}));
    _ = try frame(&app, &ctx, &fb, &.{.press(.down)});
    try t.expectEqual(ctx.getId(.{ .str = "/" }), ctx.focusedId().?);
    try t.expectEqualStrings("qb", app.directory.current().?.name);
    const heading = try fb.rowText(t.allocator, 1);
    defer t.allocator.free(heading);
    try t.expect(std.mem.startsWith(u8, heading, "/ q"));
    const row = try fb.rowText(t.allocator, 2);
    defer t.allocator.free(row);
    try t.expect(std.mem.startsWith(u8, row, "  qa"));
    try t.expectEqual(221, fb.cell(2, 2).?.style.fg.index);
    try t.expectEqual(.single, fb.cell(2, 3).?.style.ul_style);
    try t.expectEqual(.off, fb.cell(3, 3).?.style.ul_style);
    const click: tui.Point = .{ .x = 3, .y = 2 };
    _ = try frame(&app, &ctx, &fb, &.{.{ .mouse_down = click }});
    _ = try frame(&app, &ctx, &fb, &.{.{ .mouse_up = click }});
    try t.expect(ctx.isChildFocused("files"));
    try t.expectEqualStrings("qa", app.directory.current().?.name);
    _ = try frame(&app, &ctx, &fb, &.{.press(.escape)});
    try t.expectEqualStrings("", app.query.slice());
    _ = try frame(&app, &ctx, &fb, &.{.{ .text = "q" }});
    try t.expect(!ctx.quitRequested());
    _ = try frame(&app, &ctx, &fb, &.{.press(.ctrl('f'))});
    _ = try frame(&app, &ctx, &fb, &.{.press(.ctrl('q'))});
    try t.expect(ctx.quitRequested());
    try t.expectEqualStrings("", app.query.slice());
}

test "a third control receives Tab and Enter without Files reclaiming focus" {
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.writeFile(t.io, .{ .sub_path = "notes", .data = "hello" });
    var app: Browser = try .init(t.allocator, t.io, tmp.dir, ".");
    defer app.deinit();
    var ctx: tui.Context = .init(t.allocator);
    defer ctx.deinit();
    var fb: tui.Framebuffer = try .init(t.allocator, 80, 8);
    defer fb.deinit();
    var clicks: usize = 0;
    for ([_]?tui.Event{ null, .press(.tab), .press(.tab), .press(.enter) }) |event| {
        var input: []const tui.Event = if (event) |e| &.{e} else &.{};
        while (true) {
            ctx.beginFrame(.{ .size = fb.size(), .events = input });
            try t.expectEqual(.none, app.draw(&ctx, fb.size()));
            ctx.setCursorScreenPos(68, 0);
            if (ctx.button("Extra")) clicks += 1;
            try ctx.endFrame(&fb);
            if (!ctx.framePending()) break;
            input = &.{};
        }
    }
    try t.expectEqual(1, clicks);
    try t.expectEqual(ctx.getId(.{ .str = "Extra" }), ctx.focusedId().?);
}
