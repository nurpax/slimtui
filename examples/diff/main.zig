const Theme = @import("Theme.zig");
const std = @import("std");
const tui = @import("slimtui");
const syntax = @import("syntax");
const model = @import("model.zig");
const cli = @import("cli.zig");
const Document = @import("Document.zig");

pub const std_options: std.Options = .{ .log_level = .warn };

const Help = @import("Help.zig");

const Allocator = std.mem.Allocator;

/// Tree and Document store allocators that point to this snapshot's arena.
/// Refresh builds a second snapshot while the first is still in use. Each
/// stays at its original address, even when App switches between them.
const Snapshot = struct {
    arena: std.heap.ArenaAllocator,
    style_arena: std.heap.ArenaAllocator,
    search: @import("Search.zig") = .{},
    tree: model.Tree,
    documents: Document.Cache = .{},
    context_menu: @import("ContextMenu.zig") = .{},
    doc: ?*Document = null,
    selected: ?usize = null,
    last_change: ?*model.Node = null,

    fn create(gpa: Allocator) !*Snapshot {
        const self = try gpa.create(Snapshot);
        self.* = .{ .arena = .init(gpa), .style_arena = .init(gpa), .tree = undefined };
        self.tree = .{ .arena = self.arena.allocator() };
        return self;
    }

    fn destroy(self: *Snapshot, gpa: Allocator) void {
        self.search.deinit(gpa);
        self.style_arena.deinit();
        self.arena.deinit();
        gpa.destroy(self);
    }

    fn current(self: *const Snapshot) ?*model.Node {
        return self.tree.nodes.items[self.selected orelse return null];
    }

    fn select(self: *Snapshot, target: ?*model.Node, show_all: bool, theme: *const Theme) void {
        var parent = if (target) |node| node.parent else null;
        while (parent) |p| : (parent = p.parent) if (!p.expanded) {
            p.toggle();
        };
        self.selected = self.tree.rebuild(show_all, target, theme);
    }

    fn firstChange(self: *const Snapshot) ?*model.Node {
        const files = self.tree.changed_files;
        return if (files.len == 0) null else files[0];
    }

    fn open(self: *Snapshot, app: *const App, file: *model.Node, source: bool) !*Document {
        const doc = try self.documents.open(app.gpa, self.arena.allocator(), app.io, app.treesitter_cache, app.review_source, file, source);
        if (!source and app.review_source == .git and doc.message.len == 0) {
            doc.setFull(app.show_full_diff) catch |err| {
                doc.message = @errorName(err);
            };
        }
        if (file.changed()) self.last_change = file;
        self.doc = doc;
        return doc;
    }
};

/// Ownership and lifetimes
///
/// main
/// ├── Process arena — review metadata, title and standalone patch bytes
/// ├── Terminal and UI context
/// └── App
///     ├── Tree-sitter query cache, help and display preferences
///     └── *Snapshot — replaced as a unit on refresh
///         ├── arena — storage for the tree and document cache
///         ├── style_arena — cached tui.Text values until the next theme change
///         ├── Tree — file and folder nodes, visible rows
///         ├── Search — owns match counts and borrows document rows
///         ├── Copy menu — borrows a path and source line from this snapshot
///         ├── Document.Cache
///         │   └── Documents — source bytes, syntax tokens, rows,
///         │                   scroll positions and horizontal pan
///         └── View state — selected row index, last change and open document
///
/// App borrows its title and review strings from the process arena. A patch
/// tree also borrows the patch bytes. Within a snapshot, last_change points
/// into its tree and doc points into its cache. Neither pointer survives refresh.
const App = struct {
    gpa: Allocator,
    io: std.Io,
    treesitter_cache: *syntax.QueryCache,
    snapshot: *Snapshot,
    review_source: model.ReviewSource,
    help: Help = .{},
    theme: *const Theme = &Theme.catppuccin,
    show_all: bool,
    show_full_diff: bool,
    reveal_selection: bool = true,
    refresh_error: ?anyerror = null,

    fn init(gpa: Allocator, io: std.Io, review_source: model.ReviewSource) !App {
        var app = try initEmpty(gpa, io, review_source);
        errdefer app.deinit();
        try review_source.populate(io, &app.snapshot.tree);
        try app.start();
        return app;
    }

    fn initEmpty(gpa: Allocator, io: std.Io, review_source: model.ReviewSource) !App {
        const queries = try syntax.QueryCache.create(io, gpa, .{});
        errdefer queries.deinit();
        return .{
            .gpa = gpa,
            .io = io,
            .treesitter_cache = queries,
            .snapshot = try Snapshot.create(gpa),
            .review_source = review_source,
            .show_all = review_source == .git,
            .show_full_diff = review_source == .git,
        };
    }

    fn deinit(self: *App) void {
        self.snapshot.destroy(self.gpa);
        self.treesitter_cache.deinit();
    }

    fn start(self: *App) !void {
        try self.snapshot.tree.prepare(self.theme);
        self.select(self.snapshot.firstChange());
    }

    fn refresh(self: *App) !void {
        // Keep the current review usable until the new tree and preview are
        // ready. On failure, errdefer discards the new snapshot.
        const next = try Snapshot.create(self.gpa);
        errdefer next.destroy(self.gpa);
        try self.review_source.populate(self.io, &next.tree);
        try next.tree.prepare(self.theme);

        // A changes-only list would be empty after staging the last edit.
        const show_all = self.show_all or next.tree.changes == 0;
        try self.restoreView(next, show_all);

        // Install the new snapshot and discard the previous one.
        const previous = self.snapshot;
        self.snapshot = next;
        self.show_all = show_all;
        self.reveal_selection = true;
        previous.destroy(self.gpa);
    }

    /// Keep the reader's place across a reload by restoring the selected path,
    /// vertical scroll position and horizontal offset.
    fn restoreView(self: *const App, next: *Snapshot, show_all: bool) !void {
        // The selected row may have moved. Look up the same repository-relative
        // path in the new tree while the old path string is still valid.
        const selected = self.snapshot.current() orelse return next.select(next.firstChange(), show_all, self.theme);
        const paths = if (selected.folder) &next.tree.folders else &next.tree.files;

        // Fall back to the first change if the path disappeared or is now hidden.
        const node = paths.get(selected.path) orelse return next.select(next.firstChange(), show_all, self.theme);
        if (!show_all and !node.changed()) return next.select(next.firstChange(), show_all, self.theme);
        next.select(node, show_all, self.theme);

        // Selecting a folder can leave a different file in the preview.
        // Only carry the reading position over to the same selected file.
        const preview = self.snapshot.doc orelse return;
        if (preview.file != selected) return;
        const reopened = try next.open(self, node, preview.source_mode or !node.changed());
        reopened.scroll().top = preview.scroll().top;
        reopened.column = preview.column;
    }

    fn select(self: *App, target: ?*model.Node) void {
        self.snapshot.select(target, self.show_all, self.theme);
        self.reveal_selection = true;
    }

    fn toggleAll(self: *App) void {
        const snap = self.snapshot;
        if (self.review_source == .patch or snap.tree.changes == 0) return;
        self.show_all = !self.show_all;
        const node = snap.current() orelse return;

        if (!self.show_all) {
            // A selected folder may still have an unchanged file in the preview.
            if (snap.doc) |doc| {
                if (!doc.file.changed()) return self.select(snap.last_change);
            }
            if (!node.changed()) return self.select(snap.last_change);
        }
        self.select(node);
    }

    fn canToggleFull(self: *const App, doc: *const Document) bool {
        return self.review_source == .git and doc.file.changed() and !doc.source_mode and doc.message.len == 0;
    }

    fn fullHint(self: *const App) []const u8 {
        const doc = self.snapshot.doc orelse return "";
        if (!self.canToggleFull(doc)) return "";
        return if (doc.isFull()) " f hunks " else " f full ";
    }

    fn setFull(self: *App, full: bool) void {
        const doc = self.snapshot.doc orelse return;
        if (!self.canToggleFull(doc)) return;
        doc.setFull(full) catch |err| {
            doc.message = @errorName(err);
            return;
        };
        self.show_full_diff = full;
    }

    fn toggleSource(self: *App) !void {
        const doc = self.snapshot.doc orelse return;
        const file = doc.file;
        if (self.review_source == .patch or !file.changed()) return;
        const next = try self.snapshot.open(self, file, !doc.source_mode);
        if (doc.source_mode) return;

        // Start clean source near the visible hunk. The diff keeps its offset.
        const rows = doc.visibleRows();
        for (rows[@min(rows.len, doc.scroll().top)..]) |row| {
            const line = if (file.status == 'D') row.old else row.new;
            if (line == 0) continue;
            next.scroll().top = line -| 4;
            break;
        }
    }

    fn inPreview(ctx: *const tui.Context) bool {
        return ctx.isChildFocused("preview");
    }

    fn stepFile(self: *App, forward: bool) void {
        const files = self.snapshot.tree.changed_files;
        if (files.len == 0) return;
        const i = std.mem.findScalar(*model.Node, files, self.snapshot.last_change orelse files[0]) orelse 0;
        self.select(files[if (forward) @min(i + 1, files.len - 1) else i -| 1]);
    }

    fn expandTree(self: *App, expanded: bool) void {
        var target = self.snapshot.current() orelse return;
        if (!expanded) {
            while (target.parent) |parent| target = parent;
        }
        var it = self.snapshot.tree.folders.valueIterator();
        while (it.next()) |folder| {
            if ((self.show_all or folder.*.changed()) and folder.*.expanded != expanded) folder.*.toggle();
        }
        self.select(target);
    }

    fn treeArrow(self: *App, right: bool) bool {
        const selected = self.snapshot.selected orelse return false;
        const node = self.snapshot.tree.nodes.items[selected];
        if (right and !node.folder) return true;
        if (node.folder and node.expanded != right) {
            node.toggle();
            self.select(node);
        } else if (right) {
            self.snapshot.selected = selected + 1;
            self.reveal_selection = true;
        } else if (node.parent) |parent| self.select(parent);
        return false;
    }

    fn footer(self: *App, ctx: *tui.Context, size: tui.Size, preview: bool) void {
        if (size.height == 0) return;
        const doc = self.snapshot.doc;
        const path = if (doc) |d| d.file.path else "";
        const full_hint = self.fullHint();
        const clipped = if (doc) |d| d.clipped else false;
        const column = if (doc) |d| d.column else 0;
        const hunks = if (doc) |d| d.hunks else 0;
        const files = self.review_source == .git and self.snapshot.tree.changes != 0;
        var segment = ctx.contentRect().lastRow();
        const style = self.theme.footer;
        const reserve = @min(segment.columns() / 2, @min(ctx.textWidth(path) +| 2, @max(14, segment.columns() * 2 / 5)));
        var pan_buf: [48]u8 = undefined;
        const pan = if (column > 0)
            std.fmt.bufPrint(&pan_buf, " +{d}  0 reset ", .{column}) catch unreachable
        else
            "";
        const hints = [_][]const u8{
            if (preview) pan else "",
            if (preview) " Tab tree " else " Tab read ",
            " / find ",
            " ? help ",
            " q quit ",
            full_hint,
            if (!preview and files) (if (self.show_all) " a changed " else " a all ") else "",
            if (preview and hunks > 1) " n/p hunk " else "",
            if (preview and self.snapshot.tree.changes > 1) " [/] file " else "",
            if (preview and clipped and column == 0) " ←→ pan " else "",
            if (preview) " Up/Dn scroll " else " +/- folders ",
            if (!preview and hunks > 1) " n/p hunk " else "",
            " F2 theme ",
            if (preview) " PgUp/Dn scroll " else " PgUp/Dn select ",
        };
        for (hints) |hint| {
            const cells = ctx.textWidth(hint);
            if (cells == 0 or cells > segment.columns() - reserve) continue;
            const left, segment = segment.splitAtColumn(cells);
            ctx.line(left, 0, hint, style);
        }
        ctx.lineRight(segment, 0, pathSuffix(ctx, path, segment.columns() -| 1), style);
    }

    fn setTheme(self: *App, theme: *const Theme) void {
        self.theme = theme;
        const snap = self.snapshot;
        snap.selected = snap.tree.rebuild(self.show_all, snap.current(), theme);
        // Drop cached text pointers before reusing the style arena.
        snap.documents.invalidateStyles();
        _ = snap.style_arena.reset(.retain_capacity);
    }

    fn draw(self: *App, ctx: *tui.Context, size: tui.Size) !void {
        if (ctx.shortcutEx(.ctrl('q'), .global)) ctx.requestQuit();
        if (ctx.shortcut(.f2)) self.setTheme(self.theme.next());
        ctx.style = self.theme.style;
        self.help.draw(ctx, self.review_source == .git, self.theme);
        if (self.review_source.canRefresh() and ctx.shortcut(.char('r'))) {
            self.refresh_error = null;
            self.refresh() catch |err| {
                self.refresh_error = err;
            };
        }
        const snap = self.snapshot;
        if (ctx.shortcut(.char('q'))) ctx.requestQuit();
        if (ctx.shortcut(.escape) and !snap.search.dismiss(ctx, snap.doc)) ctx.requestQuit();
        if (ctx.shortcut(.char('a'))) self.toggleAll();
        if (ctx.shortcut(.char('s'))) try self.toggleSource();
        if (ctx.shortcut(.char('f'))) self.setFull(!self.show_full_diff);
        if (snap.doc) |doc| {
            if (ctx.shortcut(.char('n'))) doc.jump(true);
            if (ctx.shortcut(.char('p'))) doc.jump(false);
        }

        if (self.refresh_error) |err| {
            var buf: [128]u8 = undefined;
            ctx.text(std.fmt.bufPrint(&buf, "Refresh failed ({s})  ·  r Retry", .{@errorName(err)}) catch "Refresh failed");
        } else ctx.text(self.review_source.title(snap.tree.changes));
        const panes = ctx.split("project", .{ .height = -1, .resize = .keep_first, .initial_cells = 30, .min_first = 12, .min_second = 20 });
        const preview_visible = panes.second.width > 0 and panes.second.height > 0;
        if (!preview_visible and inPreview(ctx)) _ = ctx.focusWindow("files");
        if (inPreview(ctx)) {
            if (ctx.shortcut(.char('0'))) {
                if (snap.doc) |doc| doc.column = 0;
            }
            if (ctx.shortcut(.char('['))) self.stepFile(false);
            if (ctx.shortcut(.char(']'))) self.stepFile(true);
        }

        const read = try self.drawTree(ctx, panes.first);
        const searching = try snap.search.bar(ctx, self.gpa, snap.doc, self.theme);
        if (read and preview_visible) ctx.focusNextItem(.always);
        if (ctx.beginChild("preview", .{ .area = panes.second, .focusable = true })) {
            defer ctx.endChild();
            ctx.drawList().clearRect(ctx.contentRect(), self.theme.context);
            if (snap.doc) |doc| {
                try doc.draw(ctx, &snap.context_menu, &snap.search, self.theme, snap.style_arena.allocator());
            }
        }
        if (!searching) self.footer(ctx, size, inPreview(ctx));
    }

    fn drawTree(self: *App, ctx: *tui.Context, area: tui.Rect) !bool {
        // A resize can hide the focused pane and clear focus.
        // Give the file tree focus when the main window is active again.
        const take_focus = ctx.isWindowFocused() and ctx.focusedId() == null;
        if (!ctx.beginChild("files", .{ .area = area })) return false;
        defer ctx.endChild();
        // The list receives the focus request when submitted, after we choose its style.
        const files_focused = ctx.isWindowFocused() or take_focus;
        if (take_focus) ctx.focusNextItem(.always);

        const snap = self.snapshot;
        var read = false;
        if (files_focused) {
            if (ctx.shortcut(.char('+'))) self.expandTree(true);
            if (ctx.shortcut(.char('-'))) self.expandTree(false);
            if (ctx.shortcut(.left)) _ = self.treeArrow(false);
            if (ctx.shortcut(.right)) read = self.treeArrow(true);
        }
        const selected_style = ctx.style.list_selected;
        defer ctx.style.list_selected = selected_style;
        if (!files_focused) ctx.style.list_selected = self.theme.inactive;
        const result = ctx.list("entries", ctx.contentRect(), snap.tree.rows.items, snap.selected, .{
            .header = if (self.show_all) " All files" else " Changed files",
            .empty = "No files",
            .reveal = self.reveal_selection,
        });

        if (result.context_request) |request| {
            const node = snap.tree.nodes.items[request.index];
            snap.context_menu.open(ctx, request.pos, request.index, node.path, null);
        }
        try snap.context_menu.draw(ctx, area.insetRows(1, 0).insetColumns(1, 0), result.top);
        self.reveal_selection = false;
        snap.selected = result.selected;
        if (snap.current()) |node| {
            if (node.folder) {
                if (result.submitted or (files_focused and ctx.shortcut(.space))) {
                    node.toggle();
                    self.select(node);
                }
            } else {
                const open_file = if (snap.doc) |doc| doc.file else null;
                if (node != open_file) _ = try snap.open(self, node, !node.changed());
                read = read or result.submitted;
            }
        }
        return read;
    }
};

pub fn main(process: std.process.Init) !void {
    const process_arena = process.arena.allocator();
    const args = try process.minimal.args.toSlice(process_arena);
    const options = try cli.parse(args[1..]) orelse return std.debug.print("{s}", .{cli.usage});
    const review_source = try options.resolve(process_arena, process.io);
    var app: App = try .init(process.gpa, process.io, review_source);
    defer app.deinit();
    const terminal = try tui.Terminal.init(process);
    defer terminal.deinit();
    var ctx: tui.Context = .init(process.gpa);
    defer ctx.deinit();
    while (try terminal.nextFrame(&ctx)) {
        const fb = terminal.framebuffer();
        try app.draw(&ctx, fb.size());
        try ctx.endFrame(fb);
        try terminal.present();
    }
}

test {
    _ = cli;
    _ = model;
    _ = Document;
    _ = @import("highlight.zig");
}

// Keep whole trailing components. lineRight clips an oversized filename.
fn pathSuffix(ctx: *tui.Context, path: []const u8, available: usize) []const u8 {
    var parts = std.mem.splitBackwardsScalar(u8, path, '/');
    const filename = parts.first();
    var start = path.len - filename.len;
    var remaining = available -| ctx.textWidth(filename);
    while (parts.next()) |dir| {
        const cells = ctx.textWidth(dir);
        if (cells >= remaining) break;
        remaining -= cells + 1;
        start -= dir.len + 1;
    }
    return path[start..];
}

test "footer fits path components by terminal cells" {
    var ctx: tui.Context = .init(std.testing.allocator);
    defer ctx.deinit();
    var fb: tui.Framebuffer = try .init(std.testing.allocator, 20, 1);
    defer fb.deinit();
    ctx.beginFrame(.{ .size = fb.size() });
    try std.testing.expectEqualStrings("src/猫", pathSuffix(&ctx, "lib/src/猫", 6));
    try std.testing.expectEqualStrings("猫", pathSuffix(&ctx, "lib/src/猫", 5));
    try std.testing.expectEqualStrings("猫", pathSuffix(&ctx, "src/猫", 1));
    try ctx.endFrame(&fb);
}

test "the tree and patch reader share a frame and keep the patch across folder navigation" {
    const t = std.testing;
    var app: App = try .init(t.allocator, t.io, .{ .patch = .{
        .title = "test",
        .bytes = "--- a/src/a.zig\n+++ b/src/a.zig\n@@ -3 +3 @@\n-old\n+new\n",
    } });
    defer app.deinit();
    const tree = &app.snapshot.tree;
    var ctx: tui.Context = .init(t.allocator);
    defer ctx.deinit();
    var fb: tui.Framebuffer = try .init(t.allocator, 80, 10);
    defer fb.deinit();
    for ([_]?tui.Event{ null, .press(.left), .press(.left), .press(.right), .press(.right) }, [_]usize{ 2, 2, 1, 2, 2 }) |event, count| {
        try frame(&app, &ctx, &fb, event);
        try t.expectEqual(count, tree.nodes.items.len);
        const row = try fb.rowText(t.allocator, 3);
        defer t.allocator.free(row);
        try t.expect(std.mem.find(u8, row, "+ new") != null);
    }
    try t.expectEqual(3, app.snapshot.doc.?.rows.items[1].old);
    try t.expectEqual(3, app.snapshot.doc.?.rows.items[2].new);
    try t.expectEqual(tree.files.get("src/a.zig").?, app.snapshot.current());
    try t.expect(!App.inPreview(&ctx));
    try frame(&app, &ctx, &fb, .press(.space));
    try t.expect(!App.inPreview(&ctx));
    try frame(&app, &ctx, &fb, .press(.page_up));
    try t.expect(app.snapshot.current().?.folder);
    try frame(&app, &ctx, &fb, .press(.space));
    try t.expectEqual(1, tree.nodes.items.len);
    try frame(&app, &ctx, &fb, .press(.space));
    try frame(&app, &ctx, &fb, .press(.page_down));
    try t.expectEqual(tree.files.get("src/a.zig").?, app.snapshot.current());
}

test "F2 recolors cached rows without changing the tree, focus or reading position" {
    const t = std.testing;
    var app: App = try .init(t.allocator, t.io, .{ .patch = .{
        .title = "test",
        .bytes = "--- a/src/a.zig\n+++ b/src/a.zig\n@@ -1 +1,5 @@\n-old\n+abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ\n+b\n+c\n+d\n+e\n",
    } });
    defer app.deinit();
    var ctx: tui.Context = .init(t.allocator);
    defer ctx.deinit();
    var fb: tui.Framebuffer = try .init(t.allocator, 80, 6);
    defer fb.deinit();
    try frame(&app, &ctx, &fb, null);
    try frame(&app, &ctx, &fb, .press(.tab));
    try frame(&app, &ctx, &fb, .press(.down));
    try frame(&app, &ctx, &fb, .press(.right));
    const doc = app.snapshot.doc.?;
    const column = doc.column;
    try t.expect(column > 0);
    for ([_]*const Theme{ &Theme.dark, &Theme.catppuccin, &Theme.dark }) |theme| {
        try frame(&app, &ctx, &fb, .press(.f2));
        try t.expect(App.inPreview(&ctx));
        try t.expectEqual(doc, app.snapshot.doc.?);
        try t.expectEqual(doc.file, app.snapshot.current().?);
        try t.expectEqual(column, doc.column);
        try t.expectEqual(1, doc.scroll().top);
        try t.expectEqual(theme.folder, fb.cell(4, 2).?.style.fg);
        try t.expectEqual(theme.inactive.bg.?, fb.cell(0, 3).?.style.bg);
        try t.expectEqual(theme.deletion, fb.cell(35, 1).?.style.bg);
        try t.expectEqual(theme.addition, fb.cell(45, 2).?.style.bg);
        try t.expectEqual(theme.footer.bg.?, fb.cell(0, 5).?.style.bg);
        try t.expect(doc.rows.items[2].styled != null);
    }
}

fn frame(app: *App, ctx: *tui.Context, fb: *tui.Framebuffer, event: ?tui.Event) !void {
    try frameWithClipboard(app, ctx, fb, event, null);
}

fn frameWithClipboard(app: *App, ctx: *tui.Context, fb: *tui.Framebuffer, event: ?tui.Event, clipboard: ?tui.Clipboard) !void {
    var events: []const tui.Event = if (event) |e| &.{e} else &.{};
    while (true) {
        ctx.beginFrame(.{ .size = fb.size(), .events = events, .clipboard = clipboard });
        try app.draw(ctx, fb.size());
        try ctx.endFrame(fb);
        try std.testing.expectEqual(0, ctx.idConflicts().len);
        if (!ctx.framePending()) break;
        events = &.{};
    }
}

test "preview click, keyboard navigation, wheel, divider drag and Tab share focus" {
    const t = std.testing;
    const patch = "@@ -1 +1,9 @@\n-old\n+0123456789abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ\n+two\n+three\n+four\n+five\n+six\n+seven\n+eight\n+nine\n";
    var app: App = try .init(t.allocator, t.io, .{ .patch = .{
        .title = "test",
        .bytes = "--- a/src/猫.zig\n+++ b/src/猫.zig\n" ++ patch ++
            "--- /dev/null\n+++ b/tests/deep/path/next.zig\n" ++ patch,
    } });
    defer app.deinit();
    const tree = &app.snapshot.tree;
    var ctx: tui.Context = .init(t.allocator);
    defer ctx.deinit();
    var fb: tui.Framebuffer = try .init(t.allocator, 80, 8);
    defer fb.deinit();
    try frame(&app, &ctx, &fb, null);
    try t.expectEqual(ctx.style.list_selected.bg.?, fb.cell(0, 3).?.style.bg);
    const first = try fb.rowText(t.allocator, 1);
    defer t.allocator.free(first);
    try t.expect(std.mem.find(u8, first, "│@@ -1") != null);
    const bar = try fb.rowText(t.allocator, 7);
    defer t.allocator.free(bar);
    try t.expect(std.mem.startsWith(u8, bar, " Tab read "));
    try t.expect(std.mem.endsWith(u8, bar, "src/猫.zig"));
    const point: tui.Point = .{ .x = 40, .y = 1 };
    try frame(&app, &ctx, &fb, .{ .wheel = .{ .pos = point, .lines = 1 } });
    try t.expect(!App.inPreview(&ctx));
    try t.expectEqual(1, app.snapshot.doc.?.scroll().top);
    try frame(&app, &ctx, &fb, .{ .mouse_down = point });
    try frame(&app, &ctx, &fb, .{ .mouse_up = point });
    try t.expect(App.inPreview(&ctx));
    try t.expectEqual(Theme.catppuccin.inactive.bg.?, fb.cell(0, 3).?.style.bg);
    const preview_bar = try fb.rowText(t.allocator, 7);
    defer t.allocator.free(preview_bar);
    try t.expect(std.mem.startsWith(u8, preview_bar, " Tab tree "));
    try t.expect(std.mem.endsWith(u8, preview_bar, "src/猫.zig"));
    try t.expect(std.mem.find(u8, preview_bar, "←→ pan") != null);
    try t.expect(std.mem.find(u8, preview_bar, "folders") == null);
    try frame(&app, &ctx, &fb, .press(.right));
    const panned = try fb.rowText(t.allocator, 2);
    defer t.allocator.free(panned);
    try t.expect(std.mem.find(u8, panned, "1 + 89abc") != null);
    try frame(&app, &ctx, &fb, .press(.left));
    try t.expectEqual(0, app.snapshot.doc.?.column);
    try frame(&app, &ctx, &fb, .press(.right));
    try frame(&app, &ctx, &fb, .{ .text = "0" });
    try t.expectEqual(0, app.snapshot.doc.?.column);
    try frame(&app, &ctx, &fb, .press(.down));
    try t.expectEqual(2, app.snapshot.doc.?.scroll().top);
    try frame(&app, &ctx, &fb, .press(.up));
    try t.expectEqual(1, app.snapshot.doc.?.scroll().top);
    try t.expectEqual(1, app.snapshot.selected.?);
    try frame(&app, &ctx, &fb, .press(.right));
    for ([_]tui.Event{ .press(.page_down), .press(.page_up), .press(.end) }) |event| {
        try frame(&app, &ctx, &fb, event);
        try t.expectEqual(8, app.snapshot.doc.?.column);
    }
    try t.expectEqual(5, app.snapshot.doc.?.scroll().top);
    try frame(&app, &ctx, &fb, .press(.home));
    try t.expectEqual(0, app.snapshot.doc.?.scroll().top);
    try t.expectEqual(0, app.snapshot.doc.?.column);
    try frame(&app, &ctx, &fb, .press(.down));
    try frame(&app, &ctx, &fb, .{ .mouse_down = .{ .x = 30, .y = 4 } });
    try frame(&app, &ctx, &fb, .{ .mouse_drag = .{ .x = 25, .y = 4 } });
    try frame(&app, &ctx, &fb, .{ .mouse_up = .{ .x = 25, .y = 4 } });
    try t.expect(App.inPreview(&ctx));
    try frame(&app, &ctx, &fb, .press(.shift(.tab)));
    try t.expect(!App.inPreview(&ctx));
    try frame(&app, &ctx, &fb, .{ .text = "-" });
    try t.expectEqual(2, tree.nodes.items.len);
    try frame(&app, &ctx, &fb, .press(.tab));
    const original = app.snapshot.doc.?;
    const styled = original.rows.items[1].styled.?;
    try t.expectEqual(1, app.snapshot.documents.files.count());
    try frame(&app, &ctx, &fb, .{ .text = "]" });
    try t.expectEqual(2, app.snapshot.documents.files.count());
    try t.expectEqualStrings("tests/deep/path/next.zig", app.snapshot.doc.?.file.path);
    try t.expect(App.inPreview(&ctx));
    try frame(&app, &ctx, &fb, .press(.end));
    try t.expectEqual(5, app.snapshot.doc.?.scroll().top);
    try frame(&app, &ctx, &fb, .{ .text = "[" });
    try t.expectEqual(original, app.snapshot.doc.?);
    try t.expectEqual(styled, app.snapshot.doc.?.rows.items[1].styled.?);
    try t.expectEqual(1, app.snapshot.doc.?.scroll().top);
    try frame(&app, &ctx, &fb, .{ .mouse_down = .{ .x = 4, .y = 3 } });
    try frame(&app, &ctx, &fb, .{ .mouse_up = .{ .x = 4, .y = 3 } });
    try t.expect(!App.inPreview(&ctx));
    try frame(&app, &ctx, &fb, .press(.up));
    try t.expectEqual(0, app.snapshot.selected.?);
    try frame(&app, &ctx, &fb, .press(.down));
    try frame(&app, &ctx, &fb, .press(.enter));
    try t.expect(App.inPreview(&ctx));
    for ([_]i32{ 44, 26, 13, 6, 1, 80 }) |width| {
        try fb.resize(width, 8);
        try frame(&app, &ctx, &fb, null);
        const row = try fb.rowText(t.allocator, 7);
        defer t.allocator.free(row);
        if (width >= 26) try t.expect(std.mem.endsWith(u8, row, "猫.zig"));
        if (width <= 13) try t.expect(!App.inPreview(&ctx));
    }
    try t.expect(ctx.isChildFocused("files"));
}

test "review defaults keep the first change selected and help isolates the preview" {
    const t = std.testing;
    var app = try App.initEmpty(t.allocator, t.io, .{ .git = .{ .cwd = ".", .mode = .{ .commit = .{ .sha = "test", .parent = null } }, .title = "test" } });
    defer app.deinit();
    const tree = &app.snapshot.tree;
    try tree.add("a.txt", ' ', null);
    const patch = "@@ -1 +1 @@\n-old\n+new\n";
    try tree.add("b.txt", 'M', patch);
    try app.start();
    try t.expect(app.show_all and app.show_full_diff);
    try t.expectEqual(2, tree.nodes.items.len);
    try t.expectEqualStrings("b.txt", app.snapshot.current().?.path);
    // Seed the document from a fixture so the frame needs no Git subprocess.
    const fixture: model.ReviewSource = .{ .patch = .{ .title = "test", .bytes = patch } };
    const file = app.snapshot.current().?;
    _ = try app.snapshot.documents.open(app.gpa, tree.arena, t.io, app.treesitter_cache, fixture, file, false);
    _ = try app.snapshot.open(&app, file, false);
    var ctx: tui.Context = .init(t.allocator);
    defer ctx.deinit();
    var fb: tui.Framebuffer = try .init(t.allocator, 112, 8);
    defer fb.deinit();
    try frame(&app, &ctx, &fb, null);
    try t.expect(app.snapshot.doc.?.isFull());
    const footer = try fb.rowText(t.allocator, 7);
    defer t.allocator.free(footer);
    try t.expect(std.mem.find(u8, footer, "? help") != null);
    try t.expect(std.mem.find(u8, footer, "f hunks") != null);
    try t.expect(std.mem.find(u8, footer, "s source") == null);
    try frame(&app, &ctx, &fb, .press(.tab));
    try frame(&app, &ctx, &fb, .{ .text = "?" });
    try frame(&app, &ctx, &fb, .press(.tab));

    try frame(&app, &ctx, &fb, .press(.end));
    try t.expect(app.show_all and app.snapshot.doc.?.isFull() and !app.snapshot.doc.?.source_mode);
    try frame(&app, &ctx, &fb, .press(.down));
    const inside: tui.Point = .{ .x = 50, .y = 3 };
    try frame(&app, &ctx, &fb, .{ .mouse_down = inside });
    try frame(&app, &ctx, &fb, .{ .mouse_up = inside });
    try t.expect(ctx.isPopupOpen("Keyboard shortcuts"));
    const help = try fb.rowText(t.allocator, 5);
    defer t.allocator.free(help);
    try t.expect(std.mem.find(u8, help, "Clean source / diff") != null);
    for ([_][]const u8{ "?", "a", "q" }) |key| {
        try frame(&app, &ctx, &fb, .{ .text = key });
        try t.expect(ctx.isPopupOpen("Keyboard shortcuts") and !ctx.quitRequested());
        try t.expect(app.show_all);
    }
    const click: tui.Point = .{ .x = 3, .y = 2 };
    try frame(&app, &ctx, &fb, .{ .mouse_down = click });
    try frame(&app, &ctx, &fb, .{ .mouse_up = click });
    try t.expect(ctx.isPopupOpen("Keyboard shortcuts"));
    try t.expectEqualStrings("b.txt", app.snapshot.current().?.path);
    try frame(&app, &ctx, &fb, .press(.escape));
    try t.expect(!ctx.isPopupOpen("Keyboard shortcuts") and App.inPreview(&ctx));
    try t.expect(!ctx.quitRequested());
    for ([_]tui.Event{ .press(.space), .press(.enter) }) |event| {
        try frame(&app, &ctx, &fb, event);
        try t.expect(App.inPreview(&ctx));
    }
    const top = try fb.rowText(t.allocator, 0);
    defer t.allocator.free(top);
    try t.expect(std.mem.find(u8, top, "Keyboard shortcuts") == null);
    try frame(&app, &ctx, &fb, .{ .text = "?" });
    try t.expect(ctx.isPopupOpen("Keyboard shortcuts"));
    try frame(&app, &ctx, &fb, .press(.ctrl('q')));
    try t.expect(ctx.quitRequested());
}

test "refresh preserves the previous snapshot on failure and restores the reading position on retry" {
    const t = std.testing;
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    var arena_instance: std.heap.ArenaAllocator = .init(t.allocator);
    defer arena_instance.deinit();
    const arena = arena_instance.allocator();
    const root = try tmp.dir.realPathFileAlloc(t.io, ".", arena);
    const path = "demo.zig";
    try tmp.dir.writeFile(t.io, .{ .sub_path = path, .data = "const x = 1;\n" });
    for ([_][]const []const u8{ &.{ "git", "init", "-q" }, &.{ "git", "add", "--", path } }) |args| {
        const result = try std.process.run(arena, t.io, .{ .argv = args, .cwd = .{ .path = root } });
        try t.expect(result.term.success());
    }
    const before = "const x = 2;\n// a\n// b\n// c\n// d\n// e\n// f\n// g\n";
    const after = before ++ "// refreshed\n";
    try tmp.dir.writeFile(t.io, .{ .sub_path = path, .data = before });
    const review = try model.Review.local(arena, t.io, root, .working_tree);
    var app: App = try .init(t.allocator, t.io, .{ .git = review });
    defer app.deinit();
    var ctx: tui.Context = .init(t.allocator);
    defer ctx.deinit();
    var fb: tui.Framebuffer = try .init(t.allocator, 100, 6);
    defer fb.deinit();
    try frame(&app, &ctx, &fb, null);
    try frame(&app, &ctx, &fb, .press(.tab));
    try frame(&app, &ctx, &fb, .press(.down));
    const old = app.snapshot;
    const queries = app.treesitter_cache;
    try t.expectEqual(1, old.doc.?.scroll().top);
    try tmp.dir.writeFile(t.io, .{ .sub_path = path, .data = after });
    app.review_source.git.cwd = try std.mem.concat(arena, u8, &.{ root, "/missing" });
    try t.expectEqual(Theme.catppuccin.syntax.get(.keyword).?, fb.cell(45, 1).?.style.fg);
    try t.expectEqual(Theme.catppuccin.addition, fb.cell(45, 1).?.style.bg);
    try t.expectEqual(Theme.catppuccin.added, fb.cell(43, 1).?.style.fg);
    // F2 must still work when the repository is unavailable.
    try frame(&app, &ctx, &fb, .press(.f2));
    try t.expectEqual(old, app.snapshot);
    try t.expectEqualStrings(before, app.snapshot.doc.?.new.bytes);
    try t.expectEqual(Theme.dark.addition, fb.cell(35, 1).?.style.bg);
    try t.expectEqual(Theme.dark.syntax.get(.keyword).?, fb.cell(45, 1).?.style.fg);
    try frame(&app, &ctx, &fb, .{ .text = "r" });
    try t.expect(app.refresh_error != null);
    try t.expectEqual(old, app.snapshot);
    try t.expectEqualStrings(before, app.snapshot.doc.?.new.bytes);
    try frame(&app, &ctx, &fb, .press(.down));
    try t.expectEqual(2, app.snapshot.doc.?.scroll().top);

    app.review_source = .{ .git = review };
    try frame(&app, &ctx, &fb, .{ .text = "r" });
    try t.expect(app.refresh_error == null);
    try t.expectEqual(Theme.Name.dark, app.theme.name);
    try t.expectEqual(queries, app.treesitter_cache);
    try t.expectEqualStrings(path, app.snapshot.current().?.path);
    try t.expectEqualStrings(after, app.snapshot.doc.?.new.bytes);
    try t.expectEqual(2, app.snapshot.doc.?.scroll().top);
    try t.expect(App.inPreview(&ctx));
    try frame(&app, &ctx, &fb, .{ .text = "s" });
    try t.expect(app.snapshot.doc.?.source_mode);
    const source = app.snapshot.doc.?;
    const tokens = source.new.tokens;
    try frame(&app, &ctx, &fb, .{ .text = "s" });
    try t.expectEqual(2, app.snapshot.doc.?.scroll().top);

    // Reload the same named theme while its clean source view is hidden.
    var updated = app.theme.*;
    updated.syntax.set(.keyword, .{ .index = 42 });
    app.setTheme(&updated);
    try t.expect(source.rows.items[0].styled == null);
    try t.expect(source.new.styled[0] == null);
    try t.expect(app.snapshot.doc.?.visibleRows()[2].styled == null);
    try frame(&app, &ctx, &fb, .{ .text = "s" });
    try t.expectEqual(source, app.snapshot.doc.?);
    try t.expectEqual(tokens.ptr, source.new.tokens.ptr);
    try t.expectEqual(42, source.rows.items[0].styled.?.styleAt(0, .{}).fg.index);
}

fn expectCopy(app: *App, ctx: *tui.Context, fb: *tui.Framebuffer, event: tui.Event, expected: []const u8) !void {
    const Capture = struct {
        expected: []const u8,
        writes: usize = 0,

        pub fn copyToClipboard(self: *@This(), bytes: []const u8) !void {
            try std.testing.expectEqualStrings(self.expected, bytes);
            self.writes += 1;
        }
    };
    var capture: Capture = .{ .expected = expected };
    try frameWithClipboard(app, ctx, fb, event, tui.Clipboard.init(&capture));
    try std.testing.expectEqual(1, capture.writes);
}

test "copy menu preserves selection and copies unclipped source, including deletions" {
    const t = std.testing;
    const line = "    const very_long_identifier_for_testing_horizontal_scrolling = 123456789;";
    var app: App = try .init(t.allocator, t.io, .{ .patch = .{
        .title = "test",
        .bytes = "--- a/a.zig\n+++ b/a.zig\n@@ -3 +8 @@\n-old\n+" ++ line ++ "\n--- a/b.zig\n+++ b/b.zig\n@@ -1 +1 @@\n-b\n+c\n",
    } });
    defer app.deinit();
    var ctx: tui.Context = .init(t.allocator);
    defer ctx.deinit();
    var fb: tui.Framebuffer = try .init(t.allocator, 80, 10);
    defer fb.deinit();
    try frame(&app, &ctx, &fb, null);
    const snap = app.snapshot;
    const doc = snap.doc.?;
    const focus = ctx.focusedId();
    doc.column = 8;
    const file: tui.Point = .{ .x = 4, .y = 3 };
    try frame(&app, &ctx, &fb, .{ .right_down = file });
    try frame(&app, &ctx, &fb, .{ .right_up = file });
    try t.expectEqualStrings("┌", fb.cell(file.x, file.y).?.char.grapheme);
    const file_menu = try fb.rowText(t.allocator, file.y + 1);
    defer t.allocator.free(file_menu);
    try t.expect(std.mem.startsWith(u8, file_menu, "    │ Copy path.. │"));
    const path_action: tui.Point = .{ .x = file.x + 2, .y = file.y + 1 };
    try frame(&app, &ctx, &fb, .{ .mouse_down = path_action });
    try expectCopy(&app, &ctx, &fb, .{ .mouse_up = path_action }, "b.zig");
    try t.expectEqualStrings("a.zig", snap.current().?.path);
    try t.expectEqual(doc, snap.doc.?);
    try t.expectEqual(8, doc.column);
    try t.expectEqual(focus, ctx.focusedId());
    const menu_key: tui.Event = .press(.modified(.f10, .{ .shift = true }));
    try frame(&app, &ctx, &fb, menu_key);
    try expectCopy(&app, &ctx, &fb, .press(.enter), "a.zig");
    try frame(&app, &ctx, &fb, .press(.tab));
    try frame(&app, &ctx, &fb, menu_key);
    try expectCopy(&app, &ctx, &fb, .press(.enter), "a.zig:3: [deleted] old");
    try frame(&app, &ctx, &fb, .press(.tab));

    for ([_][]const u8{ "a.zig:3: [deleted] old", "a.zig:8: " ++ line }, 2..) |expected, y| {
        const pos: tui.Point = .{ .x = 76, .y = @intCast(y) };
        try frame(&app, &ctx, &fb, .{ .right_down = pos });
        try frame(&app, &ctx, &fb, .{ .right_up = pos });
        try t.expectEqualStrings("┐", fb.cell(pos.x, pos.y).?.char.grapheme);
        const menu_row = try fb.rowText(t.allocator, pos.y + 1);
        defer t.allocator.free(menu_row);
        try t.expect(std.mem.find(u8, menu_row, "│ Copy line.. │") != null);
        const line_action: tui.Point = .{ .x = pos.x - 3, .y = pos.y + 1 };
        try frame(&app, &ctx, &fb, .{ .mouse_down = line_action });
        try expectCopy(&app, &ctx, &fb, .{ .mouse_up = line_action }, expected);
        try t.expectEqual(focus, ctx.focusedId());
    }
}

test "untracked file is an addition in both trees and shares source across views" {
    const t = std.testing;
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    var arena_instance: std.heap.ArenaAllocator = .init(t.allocator);
    defer arena_instance.deinit();
    const arena = arena_instance.allocator();
    const root = try tmp.dir.realPathFileAlloc(t.io, ".", arena);
    const init = try std.process.run(arena, t.io, .{ .argv = &.{ "git", "init", "-q" }, .cwd = .{ .path = root } });
    try t.expect(init.term.success());
    try tmp.dir.createDir(t.io, "src", .default_dir);
    const path = "src/new file.zig";
    try tmp.dir.writeFile(t.io, .{ .sub_path = path, .data = "const x = 1;\n// second" });
    const review = try model.Review.local(arena, t.io, root, .working_tree);
    var app: App = try .init(t.allocator, t.io, .{ .git = review });
    defer app.deinit();
    var ctx: tui.Context = .init(t.allocator);
    defer ctx.deinit();
    var fb: tui.Framebuffer = try .init(t.allocator, 80, 10);
    defer fb.deinit();
    try frame(&app, &ctx, &fb, null);
    const snap = app.snapshot;
    try t.expectEqualStrings(path, snap.current().?.path);
    try frame(&app, &ctx, &fb, .press(.char('a')));
    try t.expectEqualStrings(path, snap.current().?.path);
    const doc = snap.doc.?;
    try t.expectEqual(1, doc.hunks);
    try t.expectEqual(2, doc.visibleRows().len);
    try t.expectEqual('+', doc.visibleRows()[0].kind);
    try t.expectEqual(2, doc.visibleRows()[1].new);
    try t.expectEqualStrings("// second", doc.visibleRows()[1].raw);
    try frame(&app, &ctx, &fb, .press(.char('f')));
    try t.expectEqualStrings("@@ -0,0 +1,2 @@", doc.visibleRows()[0].raw);
    try frame(&app, &ctx, &fb, .press(.char('s')));
    try t.expectEqual(' ', snap.doc.?.visibleRows()[0].kind);
    try t.expectEqual(doc.new.bytes.ptr, snap.doc.?.new.bytes.ptr);
    try tmp.dir.writeFile(t.io, .{ .sub_path = path, .data = "" });
    try frame(&app, &ctx, &fb, .press(.char('r')));
    try t.expectEqualStrings("Empty file", app.snapshot.doc.?.message);
}

test "find highlights visible matches, wraps, pans and keeps typing local to the footer" {
    const t = std.testing;
    var app: App = try .init(t.allocator, t.io, .{ .patch = .{
        .title = "find",
        .bytes = "--- a/a.zig\n+++ b/a.zig\n@@ -1 +1,6 @@\n-猫\tquery query\n+one\n+two\n+three\n+four\n+five\n+0123456789012345678901234567890123456789query\n",
    } });
    defer app.deinit();
    var ctx: tui.Context = .init(t.allocator);
    defer ctx.deinit();
    var fb: tui.Framebuffer = try .init(t.allocator, 80, 7);
    defer fb.deinit();
    try frame(&app, &ctx, &fb, null);
    const doc = app.snapshot.doc.?;
    const search = &app.snapshot.search;
    try frame(&app, &ctx, &fb, .press(.ctrl('f')));
    try frame(&app, &ctx, &fb, .{ .text = "q" });
    try frame(&app, &ctx, &fb, .{ .text = "uery" });
    try t.expect(!ctx.quitRequested());
    try t.expectEqualStrings("query", search.query.slice());
    try t.expectEqual(3, search.count());
    for ([_]tui.Key{ .ctrl('f'), .char('/') }) |key| {
        try frame(&app, &ctx, &fb, .press(.enter));
        try frame(&app, &ctx, &fb, .press(key));
        try frame(&app, &ctx, &fb, null);
        try t.expectEqualStrings("query", search.query.slice());
        try t.expectEqual(3, search.count());
        try frame(&app, &ctx, &fb, .{ .text = "q" });
        try t.expectEqualStrings("q", search.query.slice());
        try frame(&app, &ctx, &fb, .{ .text = "uery" });
    }
    try t.expectEqual(app.theme.current_match.bg.?, fb.cell(51, 2).?.style.bg);
    try t.expectEqual(app.theme.match.bg.?, fb.cell(57, 2).?.style.bg);
    try t.expectEqual(app.theme.deletion, fb.cell(56, 2).?.style.bg);
    try frame(&app, &ctx, &fb, .press(.f3));
    try t.expectEqual(app.theme.current_match.bg.?, fb.cell(57, 2).?.style.bg);
    try frame(&app, &ctx, &fb, .press(.enter));
    try t.expect(App.inPreview(&ctx));
    try frame(&app, &ctx, &fb, .press(.f3));
    try t.expectEqual(2, search.current);
    try t.expect(doc.column > 0 and doc.scroll().top > 0);
    try frame(&app, &ctx, &fb, .press(.f3));
    try t.expectEqual(0, search.current);
    try t.expectEqual(0, doc.column);
    try frame(&app, &ctx, &fb, .press(.shift(.f3)));
    try t.expectEqual(2, search.current);
    const top = doc.scroll().top;
    const column = doc.column;
    try frame(&app, &ctx, &fb, .press(.escape));
    try t.expectEqual(top, doc.scroll().top);
    try t.expectEqual(column, doc.column);
    try t.expectEqual(0, search.query.len);
    try t.expect(!ctx.quitRequested());
    try t.expect(App.inPreview(&ctx));
    try frame(&app, &ctx, &fb, .{ .text = "/" });
    try frame(&app, &ctx, &fb, .{ .text = "query" });
    try frame(&app, &ctx, &fb, .press(.f3));
    try t.expect(doc.scroll().top != top and doc.column != column);
    try frame(&app, &ctx, &fb, .press(.escape));
    try t.expectEqual(top, doc.scroll().top);
    try t.expectEqual(column, doc.column);
    try frame(&app, &ctx, &fb, .{ .text = "/" });
    try frame(&app, &ctx, &fb, .{ .text = "f?a/s" });
    try t.expectEqualStrings("f?a/s", search.query.slice());
    try t.expectEqual(0, search.count());
    try t.expect(!ctx.isPopupOpen("Keyboard shortcuts"));
    const status = try fb.rowText(t.allocator, 6);
    defer t.allocator.free(status);
    try t.expect(std.mem.find(u8, status, "No matches") != null);
    try frame(&app, &ctx, &fb, .press(.escape));
    try t.expect(App.inPreview(&ctx));
    try t.expect(!ctx.quitRequested());
}

test "changing files retains highlights without selecting or revealing a match" {
    const t = std.testing;
    var app: App = try .init(t.allocator, t.io, .{ .patch = .{
        .title = "find",
        .bytes = "--- a/a.zig\n+++ b/a.zig\n@@ -1 +1 @@\n-old\n+hit\n" ++
            "--- a/b.zig\n+++ b/b.zig\n@@ -1 +1,9 @@\n-old\n+hit\n+a\n+b\n+c\n+d\n+e\n+f\n+hit\n+hit\n",
    } });
    defer app.deinit();
    var ctx: tui.Context = .init(t.allocator);
    defer ctx.deinit();
    var fb: tui.Framebuffer = try .init(t.allocator, 80, 7);
    defer fb.deinit();
    try frame(&app, &ctx, &fb, null);
    try frame(&app, &ctx, &fb, .press(.ctrl('f')));
    try frame(&app, &ctx, &fb, .{ .text = "hit" });
    try frame(&app, &ctx, &fb, .press(.enter));
    try t.expect(App.inPreview(&ctx));
    try frame(&app, &ctx, &fb, .press(.tab));
    try frame(&app, &ctx, &fb, .press(.down));
    const search = &app.snapshot.search;
    const second = app.snapshot.doc.?;
    try t.expectEqual(3, search.count());
    try t.expect(search.current == null);
    try t.expectEqual(app.theme.match.bg.?, fb.cell(45, 3).?.style.bg);
    try frame(&app, &ctx, &fb, .press(.f3));
    try t.expectEqual(0, search.current);
    try frame(&app, &ctx, &fb, .press(.f3));
    const top = second.scroll().top;
    try t.expect(top > 0);
    try frame(&app, &ctx, &fb, .press(.up));
    try t.expectEqual(1, search.count());
    try frame(&app, &ctx, &fb, .press(.down));
    try t.expectEqual(top, second.scroll().top);
    try t.expect(search.current == null);
    try frame(&app, &ctx, &fb, .press(.f3));
    try t.expectEqual(1, search.current);
    try frame(&app, &ctx, &fb, .press(.ctrl('f')));
    try t.expectEqualStrings("hit", search.query.slice());
    try t.expectEqual(3, search.count());
    try frame(&app, &ctx, &fb, .{ .text = "old" });
    try t.expectEqualStrings("old", search.query.slice());
    try t.expectEqual(1, search.count());
    try frame(&app, &ctx, &fb, .press(.escape));
    try t.expect(ctx.isChildFocused("files"));
}
