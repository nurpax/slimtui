const Theme = @import("Theme.zig");
const std = @import("std");
const tui = @import("slimtui");
const Io = std.Io;
const Allocator = std.mem.Allocator;

pub const Node = struct {
    path: []const u8,
    parent: ?*Node,
    children: std.ArrayList(*Node) = .empty,
    folder: bool,
    expanded: bool = false,
    status: u8 = ' ',
    patch: ?[]const u8 = null,
    row: tui.ListRow = undefined,
    arrow: ?[]u8 = null,

    pub fn changed(self: *const Node) bool {
        return self.status != ' ';
    }

    fn before(_: void, a: *Node, b: *Node) bool {
        if (a.folder != b.folder) return a.folder;
        return std.mem.lessThan(u8, a.path, b.path);
    }

    fn prepare(self: *Node, arena: Allocator, depth: usize) !void {
        std.mem.sort(*Node, self.children.items, {}, before);
        for (self.children.items) |child| {
            const label = Io.Dir.path.basename(child.path);
            const prefix = if (child.folder) (if (child.expanded) "▾ " else "▸ ") else "  ";
            const indent = try arena.alloc(u8, depth * 2);
            @memset(indent, ' ');
            const status: u8 = if (child.folder) ' ' else child.status;
            const text = try std.fmt.allocPrint(arena, "{s}{s}{c} {s}", .{ indent, prefix, status, label });
            if (child.folder) child.arrow = text[indent.len..][0.."▾".len];

            const path = if (child.folder) try std.mem.concat(arena, u8, &.{ child.path, "/" }) else child.path;
            const id: tui.IdKey = .{ .str = path };
            child.row = tui.ListRow.init(id, text, null);
            if (child.folder) try child.prepare(arena, depth + 1);
        }
    }

    pub fn toggle(self: *Node) void {
        self.expanded = !self.expanded;
        const arrow = if (self.expanded) "▾" else "▸";
        @memcpy(self.arrow.?, arrow);
    }
};

pub const Tree = struct {
    arena: Allocator,
    root: Node = .{ .path = "", .folder = true, .parent = null },
    folders: std.StringHashMapUnmanaged(*Node) = .empty,
    files: std.StringHashMapUnmanaged(*Node) = .empty,
    nodes: std.ArrayList(*Node) = .empty,
    rows: std.ArrayList(tui.ListRow) = .empty,
    changes: usize = 0,
    changed_files: []const *Node = &.{},

    fn insert(self: *Tree, path: []const u8, folder: bool) !*Node {
        const map = if (folder) &self.folders else &self.files;
        if (map.get(path)) |node| return node;
        const parent = if (std.mem.findLast(u8, path, "/")) |i| try self.insert(path[0..i], true) else &self.root;
        const node = try self.arena.create(Node);
        node.* = .{ .path = path, .parent = if (parent == &self.root) null else parent, .folder = folder };
        try map.put(self.arena, path, node);
        try parent.children.append(self.arena, node);
        return node;
    }

    pub fn add(self: *Tree, path: []const u8, status: u8, patch: ?[]const u8) !void {
        if (path.len == 0 or std.mem.countScalar(u8, path, '/') > 128) return error.InvalidPath;
        const file = try self.insert(path, false);
        if (status == ' ') return;
        if (!file.changed()) self.changes += 1;
        file.status = status;
        file.patch = patch;
        var parent = file.parent;
        while (parent) |node| : (parent = node.parent) {
            node.status = '*';
            node.expanded = true;
        }
    }

    pub fn prepare(self: *Tree, theme: *const Theme) !void {
        try self.root.prepare(self.arena, 0);
        const count = self.files.count() + self.folders.count();
        try self.nodes.ensureTotalCapacity(self.arena, count);
        try self.rows.ensureTotalCapacity(self.arena, count);
        // All changed paths are expanded initially. Keep that order even as folders close.
        _ = self.rebuild(false, null, theme);
        const files = try self.arena.alloc(*Node, self.changes);
        var n: usize = 0;
        for (self.nodes.items) |node| {
            if (node.folder) continue;
            files[n] = node;
            n += 1;
        }
        self.changed_files = files;
    }

    fn visit(self: *Tree, parent: *Node, all: bool, theme: *const Theme) void {
        for (parent.children.items) |node| {
            if (!all and !node.changed()) continue;
            self.nodes.appendAssumeCapacity(node);
            var row = node.row;
            row.style = theme.fileStyle(node.folder, node.status);
            self.rows.appendAssumeCapacity(row);
            if (node.expanded) self.visit(node, all, theme);
        }
    }

    pub fn rebuild(self: *Tree, all: bool, target: ?*Node, theme: *const Theme) ?usize {
        self.nodes.clearRetainingCapacity();
        self.rows.clearRetainingCapacity();
        self.visit(&self.root, all, theme);
        var first: ?usize = null;
        for (self.nodes.items, 0..) |node, i| {
            if (node == target) return i;
            if (first == null and !node.folder) first = i;
        }
        return first orelse if (self.nodes.items.len != 0) @as(usize, 0) else null;
    }
};

fn git(arena: Allocator, io: Io, cwd: []const u8, args: []const []const u8) ![]const u8 {
    const argv = try std.mem.concat(arena, []const u8, &.{ &.{ "git", "--no-pager", "--no-optional-locks", "--no-lazy-fetch", "--literal-pathspecs" }, args });
    const output = try std.process.run(arena, io, .{
        .argv = argv,
        .cwd = .{ .path = cwd },
        .stdout_limit = .limited(32 * 1024 * 1024),
        .stderr_limit = .limited(65536),
    });
    if (!output.term.success()) return error.GitFailed;
    return output.stdout;
}

pub const ReviewSource = union(enum) {
    git: Review,
    patch: struct { title: []const u8, bytes: []const u8 },

    pub fn populate(self: ReviewSource, io: Io, tree: *Tree) !void {
        switch (self) {
            .git => |review| try review.populate(io, tree),
            .patch => |patch| try parsePatch(tree, patch.bytes),
        }
    }

    pub fn canRefresh(self: ReviewSource) bool {
        return self == .git and self.git.mode != .commit;
    }

    pub fn title(self: ReviewSource, changes: usize) []const u8 {
        return switch (self) {
            .patch => |patch| patch.title,
            .git => |review| if (changes != 0) review.title else switch (review.mode) {
                .working_tree => "No unstaged changes  ·  r Refresh",
                .staged => "No staged changes  ·  r Refresh",
                .commit => review.title,
            },
        };
    }
};

pub const Review = struct {
    cwd: []const u8,
    title: []const u8,
    mode: Mode,

    pub const Mode = union(enum) {
        commit: struct { sha: []const u8, parent: ?[]const u8 },
        working_tree,
        staged,
    };

    fn repoRoot(arena: Allocator, io: Io, repo: []const u8) ![]const u8 {
        return std.mem.trimEnd(u8, try git(arena, io, repo, &.{ "rev-parse", "--show-toplevel" }), "\n");
    }

    pub fn local(arena: Allocator, io: Io, repo: []const u8, mode: Mode) !Review {
        const title = switch (mode) {
            .working_tree => "Working tree (unstaged)  ·  r Refresh",
            .staged => "Staged changes  ·  r Refresh",
            .commit => unreachable,
        };
        return .{ .cwd = try repoRoot(arena, io, repo), .mode = mode, .title = title };
    }

    pub fn resolve(arena: Allocator, io: Io, repo: []const u8, rev: []const u8) !Review {
        const root = try repoRoot(arena, io, repo);
        const spec = try std.mem.concat(arena, u8, &.{ rev, "^{commit}" });
        const sha = std.mem.trimEnd(u8, try git(arena, io, root, &.{ "rev-parse", "--verify", "--end-of-options", spec }), "\n");
        const info = try git(arena, io, root, &.{ "show", "-s", "--no-color", "--format=%P%n%h  %s", sha, "--" });
        var lines = std.mem.splitScalar(u8, info, '\n');
        const parents = lines.next() orelse return error.InvalidCommit;
        var ids = std.mem.tokenizeScalar(u8, parents, ' ');
        return .{ .cwd = root, .mode = .{ .commit = .{ .sha = sha, .parent = ids.next() } }, .title = lines.next() orelse sha };
    }

    fn diff(self: Review, arena: Allocator, io: Io, path: ?[]const u8) ![]const u8 {
        var argv: std.ArrayList([]const u8) = .empty;
        switch (self.mode) {
            .commit => try argv.appendSlice(arena, &.{ "diff-tree", "-r", "--no-commit-id", "--root" }),
            .staged => try argv.appendSlice(arena, &.{ "diff", "--cached" }),
            .working_tree => try argv.append(arena, "diff"),
        }
        try argv.appendSlice(arena, &.{ "--no-renames", "--no-ext-diff", "--no-textconv", "--no-color" });
        if (path != null) try argv.append(arena, "-p") else try argv.appendSlice(arena, &.{ "--name-status", "-z" });
        if (self.mode == .commit) {
            const c = self.mode.commit;
            if (c.parent) |parent| try argv.append(arena, parent);
            try argv.append(arena, c.sha);
        }
        try argv.append(arena, "--");
        if (path) |p| try argv.append(arena, p);
        return git(arena, io, self.cwd, argv.items);
    }

    pub fn populate(self: Review, io: Io, tree: *Tree) !void {
        const changes = try self.diff(tree.arena, io, null);
        var it = std.mem.tokenizeScalar(u8, changes, 0);
        while (it.next()) |status| try tree.add(it.next() orelse return error.InvalidCommit, status[0], null);
        const names = switch (self.mode) {
            .commit => |c| try git(tree.arena, io, self.cwd, &.{ "ls-tree", "--full-tree", "-r", "--name-only", "-z", c.sha }),
            .working_tree, .staged => try git(tree.arena, io, self.cwd, &.{ "ls-files", "--cached", "-z" }),
        };
        var paths = std.mem.tokenizeScalar(u8, names, 0);
        while (paths.next()) |path| try tree.add(path, ' ', null);

        if (self.mode == .working_tree) {
            const others = try git(tree.arena, io, self.cwd, &.{ "ls-files", "--others", "--exclude-standard", "-z" });
            var untracked = std.mem.tokenizeScalar(u8, others, 0);
            while (untracked.next()) |path| {
                // Git reports embedded repositories as a directory entry.
                if (path[path.len - 1] != '/') try tree.add(path, '?', null);
            }
        }
    }

    pub fn patch(self: Review, arena: Allocator, io: Io, path: []const u8) ![]const u8 {
        return self.diff(arena, io, path);
    }

    pub fn blob(self: Review, arena: Allocator, io: Io, path: []const u8, old: bool) ![]const u8 {
        const id = switch (self.mode) {
            .commit => |c| if (old) c.parent orelse return "" else c.sha,
            .staged => if (old) "HEAD" else ":0",
            .working_tree => if (old) ":0" else return self.workingFile(arena, io, path),
        };
        const spec = try std.mem.concat(arena, u8, &.{ id, ":", path });
        return git(arena, io, self.cwd, &.{ "cat-file", "blob", spec });
    }

    // Paths come from Git. A symlink represents its link text, and
    // a replaced parent directory must never redirect us outside the tree.
    fn workingFile(self: Review, arena: Allocator, io: Io, path: []const u8) ![]const u8 {
        var dir = try Io.Dir.openDirAbsolute(io, self.cwd, .{});
        defer dir.close(io);
        var parts = std.mem.splitScalar(u8, path, '/');
        var name = parts.first();
        while (parts.next()) |next| {
            const child = try dir.openDir(io, name, .{ .follow_symlinks = false });
            dir.close(io);
            dir = child;
            name = next;
        }
        const stat = try dir.statFile(io, name, .{ .follow_symlinks = false });
        if (stat.kind == .sym_link) {
            var buf: [Io.Dir.max_path_bytes]u8 = undefined;
            const len = try dir.readLink(io, name, &buf);
            return arena.dupe(u8, buf[0..len]);
        }
        if (stat.kind != .file) return error.NotText;
        const file = try dir.openFile(io, name, .{ .follow_symlinks = false });
        defer file.close(io);
        var reader = file.reader(io, &.{});
        return reader.interface.allocRemaining(arena, .limited(32 * 1024 * 1024));
    }
};

fn pathField(field: []const u8) []const u8 {
    var parts = std.mem.splitScalar(u8, field, '\t');
    const name = std.mem.trim(u8, parts.first(), "\"\r");
    return if (std.mem.startsWith(u8, name, "a/") or std.mem.startsWith(u8, name, "b/")) name[2..] else name;
}

fn section(tree: *Tree, bytes: []const u8) !void {
    var old: []const u8 = "";
    var new: []const u8 = "";
    var status: u8 = 'M';
    var lines = std.mem.splitScalar(u8, bytes, '\n');
    while (lines.next()) |line| {
        if (std.mem.startsWith(u8, line, "@@")) break;
        if (std.mem.startsWith(u8, line, "diff --git ")) {
            if (std.mem.findLast(u8, line, " b/")) |i| new = line[i + 3 ..];
        }
        if (std.mem.startsWith(u8, line, "--- ")) old = pathField(line[4..]);
        if (std.mem.startsWith(u8, line, "+++ ")) new = pathField(line[4..]);
        if (std.mem.startsWith(u8, line, "new file mode ")) status = 'A';
        if (std.mem.startsWith(u8, line, "deleted file mode ")) status = 'D';
    }
    if (std.mem.eql(u8, old, "/dev/null")) status = 'A';
    if (std.mem.eql(u8, new, "/dev/null")) {
        status = 'D';
        new = old;
    }
    if (new.len != 0) try tree.add(new, status, bytes);
}

pub const Hunk = struct {
    old: Range,
    new: Range,

    const Range = struct {
        start: usize,
        count: usize,

        fn parse(field: []const u8) !Range {
            var parts = std.mem.splitScalar(u8, field, ',');
            const start = try std.fmt.parseInt(usize, parts.first(), 10);
            const count = if (parts.next()) |n| try std.fmt.parseInt(usize, n, 10) else 1;
            return .{ .start = start, .count = count };
        }
    };

    pub fn parse(line: []const u8) !Hunk {
        var fields = std.mem.tokenizeScalar(u8, line[4..], ' ');
        const old = fields.next() orelse return error.InvalidPatch;
        const new = fields.next() orelse return error.InvalidPatch;
        if (new[0] != '+') return error.InvalidPatch;
        return .{ .old = try Range.parse(old), .new = try Range.parse(new[1..]) };
    }
};

pub fn parsePatch(tree: *Tree, bytes: []const u8) !void {
    const git_style = std.mem.startsWith(u8, bytes, "diff --git ") or std.mem.find(u8, bytes, "\ndiff --git ") != null;
    var start: ?usize = null;
    var old_left: usize = 0;
    var new_left: usize = 0;
    var lines = std.mem.splitScalar(u8, bytes, '\n');
    while (lines.next()) |line| {
        // In a plain unified patch, deletion and addition lines can look
        // exactly like a file header. Only look for headers between hunks.
        if (!git_style and start != null) {
            if (std.mem.startsWith(u8, line, "@@ -")) {
                const hunk = try Hunk.parse(line);
                old_left = hunk.old.count;
                new_left = hunk.new.count;
                continue;
            }
            if (old_left != 0 or new_left != 0) {
                if (line.len == 0) continue;
                if (line[0] == ' ' or line[0] == '-') old_left -|= 1;
                if (line[0] == ' ' or line[0] == '+') new_left -|= 1;
                continue;
            }
        }
        const boundary = if (git_style) std.mem.startsWith(u8, line, "diff --git ") else std.mem.startsWith(u8, line, "--- ") and std.mem.startsWith(u8, lines.peek() orelse "", "+++ ");
        if (!boundary) continue;
        const pos = @intFromPtr(line.ptr) - @intFromPtr(bytes.ptr);
        if (start) |i| try section(tree, bytes[i..pos]);
        start = pos;
    }
    if (start) |i| try section(tree, bytes[i..]);
    if (tree.changes == 0) return error.NoPatchFound;
}

test "changed and all share nodes, preserve selection and collapse folders" {
    const t = std.testing;
    var arena: std.heap.ArenaAllocator = .init(t.allocator);
    defer arena.deinit();
    var tree: Tree = .{ .arena = arena.allocator() };
    try tree.add("src/main.zig", 'M', null);
    try tree.add("src/test.zig", ' ', null);
    try tree.add("doc/readme", ' ', null);
    try tree.prepare(&Theme.dark);
    const file = tree.files.get("src/main.zig").?;
    const index = tree.rebuild(false, null, &Theme.dark).?;
    try t.expectEqual(file, tree.nodes.items[index]);
    try t.expectEqual(2, tree.nodes.items.len);
    const all_index = tree.rebuild(true, file, &Theme.dark).?;
    try t.expectEqual(file, tree.nodes.items[all_index]);
    try t.expectEqual(4, tree.nodes.items.len);
    file.parent.?.toggle();
    _ = tree.rebuild(true, file.parent, &Theme.dark);
    try t.expectEqual(2, tree.nodes.items.len);
}

test "multi-file patch identifies additions and deletions" {
    const t = std.testing;
    var arena: std.heap.ArenaAllocator = .init(t.allocator);
    defer arena.deinit();
    var tree: Tree = .{ .arena = arena.allocator() };
    try parsePatch(&tree, "diff --git a/a b/a\n--- a/a\n+++ /dev/null\n@@ -1 +0,0 @@\n-x\ndiff --git a/b b/b\n--- /dev/null\n+++ b/b\n@@ -0,0 +1 @@\n+y\n");
    try t.expectEqual(2, tree.changes);
    try t.expectEqual('D', tree.files.get("a").?.status);
    try t.expectEqual('A', tree.files.get("b").?.status);
}

test "plain unified patch distinguishes header-like edits from the next file" {
    const t = std.testing;
    var arena: std.heap.ArenaAllocator = .init(t.allocator);
    defer arena.deinit();
    var tree: Tree = .{ .arena = arena.allocator() };
    const first = "--- a/a.txt\n+++ b/a.txt\n@@ -1 +1 @@\n--- old\n+++ new\n" ++
        "@@ -5,2 +5,3 @@ section\n context\n--- before\n\\ No newline at end of file\n+++ after\n+extra\n";
    const second = "--- /dev/null\n+++ b/b.txt\n@@ -0,0 +1 @@\n+text\n";
    try parsePatch(&tree, first ++ second);
    try t.expectEqual(2, tree.changes);
    try t.expectEqualStrings(first, tree.files.get("a.txt").?.patch.?);
    try t.expectEqualStrings(second, tree.files.get("b.txt").?.patch.?);
}

test "local reviews separate HEAD, index and working files even for partial staging" {
    const t = std.testing;
    const io = t.io;
    var arena_instance: std.heap.ArenaAllocator = .init(t.allocator);
    defer arena_instance.deinit();
    const arena = arena_instance.allocator();
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    const root = try tmp.dir.realPathFileAlloc(io, ".", arena);
    _ = try git(arena, io, root, &.{ "init", "-q" });
    const path = "part staged.txt";
    try tmp.dir.writeFile(io, .{ .sub_path = path, .data = "base\n" });
    try tmp.dir.writeFile(io, .{ .sub_path = "same", .data = "same\n" });
    _ = try git(arena, io, root, &.{ "add", "--", path, "same" });
    _ = try git(arena, io, root, &.{ "-c", "core.hooksPath=/dev/null", "-c", "user.name=Test", "-c", "user.email=test@example.invalid", "commit", "--no-gpg-sign", "-qm", "base" });
    try tmp.dir.writeFile(io, .{ .sub_path = path, .data = "indexed\n" });
    _ = try git(arena, io, root, &.{ "add", "--", path });
    try tmp.dir.writeFile(io, .{ .sub_path = path, .data = "local\n" });
    try tmp.dir.writeFile(io, .{ .sub_path = "untracked", .data = "new file" });
    try tmp.dir.writeFile(io, .{ .sub_path = ".git/info/exclude", .data = "ignored\n" });
    try tmp.dir.writeFile(io, .{ .sub_path = "ignored", .data = "ignore me" });
    for ([_]Review.Mode{ .staged, .working_tree }, [_][]const u8{ "base\n", "indexed\n" }, [_][]const u8{ "indexed\n", "local\n" }) |mode, before, after| {
        const review = try Review.local(arena, io, root, mode);
        var tree: Tree = .{ .arena = arena };
        try review.populate(io, &tree);
        try tree.prepare(&Theme.dark);
        try t.expect(!tree.files.contains("ignored"));
        if (mode == .working_tree) {
            try t.expectEqual(3, tree.files.count());
            try t.expectEqual(2, tree.changes);
            try t.expectEqual('?', tree.files.get("untracked").?.status);
        } else {
            try t.expectEqual(2, tree.files.count());
            try t.expectEqual(1, tree.changes);
            try t.expect(!tree.files.contains("untracked"));
        }
        try t.expectEqualStrings(path, tree.changed_files[0].path);
        try t.expectEqualStrings(before, try review.blob(arena, io, path, true));
        try t.expectEqualStrings(after, try review.blob(arena, io, path, false));
        try t.expectEqualStrings("same\n", try review.blob(arena, io, "same", false));
        const patch = try review.patch(arena, io, path);
        try t.expect(std.mem.find(u8, patch, try std.mem.concat(arena, u8, &.{ "-", before, "+", after })) != null);
    }
}
