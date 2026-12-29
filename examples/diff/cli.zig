const std = @import("std");
const model = @import("model.zig");
const Allocator = std.mem.Allocator;

pub const usage =
    \\diff-viewer [--repo DIR] [--working-tree] Show unstaged and untracked files (default)
    \\diff-viewer [--repo DIR] REV              Browse a commit, e.g. HEAD
    \\diff-viewer [--repo DIR] --staged         Compare the index with HEAD
    \\diff-viewer --patch FILE                  Read a unified patch
    \\git show | diff-viewer -                  Resolve a local commit or read a patch
    \\
    \\-C DIR is shorthand for --repo DIR.
    \\
;

// A request describes what the user typed. Only after reading stdin do
// we know whether a pipe contains a locally available commit or a patch.
const Request = union(enum) {
    commit: []const u8,
    patch: []const u8,
    working_tree,
    staged,
};

pub const Options = struct {
    repo: []const u8,
    request: Request,

    pub fn resolve(self: Options, arena: Allocator, io: std.Io) !model.ReviewSource {
        const review = switch (self.request) {
            .commit => |rev| try model.Review.resolve(arena, io, self.repo, rev),
            .working_tree => try model.Review.local(arena, io, self.repo, .working_tree),
            .staged => try model.Review.local(arena, io, self.repo, .staged),
            .patch => |path| {
                const limit = std.Io.Limit.limited(32 * 1024 * 1024);
                if (std.mem.eql(u8, path, "-")) {
                    var buf: [8192]u8 = undefined;
                    var reader = std.Io.File.stdin().readerStreaming(io, &buf);
                    return fromPipe(arena, io, self.repo, try reader.interface.allocRemaining(arena, limit));
                }
                const bytes = try std.Io.Dir.cwd().readFileAlloc(io, path, arena, limit);
                return .{ .patch = .{ .title = path, .bytes = bytes } };
            },
        };
        return .{ .git = review };
    }
};

/// Takes arguments after the executable name. Null requests usage help.
pub fn parse(args: []const [:0]const u8) !?Options {
    var repo: []const u8 = ".";
    var request: ?Request = null;
    var i: usize = 0;
    while (i < args.len) : (i += 1) {
        const arg = args[i];
        if (std.mem.eql(u8, arg, "--help")) return null;
        if (std.mem.eql(u8, arg, "--repo") or std.mem.eql(u8, arg, "-C")) {
            i += 1;
            if (i == args.len) return error.MissingArgument;
            repo = args[i];
            continue;
        }
        if (request != null) return error.InvalidArguments;
        if (std.mem.eql(u8, arg, "--patch")) {
            i += 1;
            if (i == args.len) return error.MissingArgument;
            request = .{ .patch = args[i] };
        } else if (std.mem.eql(u8, arg, "-")) {
            request = .{ .patch = "-" };
        } else if (std.mem.eql(u8, arg, "--working-tree")) {
            request = .working_tree;
        } else if (std.mem.eql(u8, arg, "--staged")) {
            request = .staged;
        } else {
            request = .{ .commit = arg };
        }
    }
    return .{ .repo = repo, .request = request orelse .working_tree };
}

fn fromPipe(arena: Allocator, io: std.Io, repo: []const u8, bytes: []const u8) model.ReviewSource {
    const patch: model.ReviewSource = .{ .patch = .{ .title = "-", .bytes = bytes } };
    if (!std.mem.startsWith(u8, bytes, "commit ")) return patch;
    var words = std.mem.tokenizeAny(u8, bytes[7..], " \n\r");
    const sha = words.next() orelse return patch;
    if (sha.len != 40 and sha.len != 64) return patch;
    if (std.mem.findNone(u8, sha, "0123456789abcdefABCDEF") != null) return patch;
    return .{ .git = model.Review.resolve(arena, io, repo, sha) catch return patch };
}

test "one review request, with repo independent of argument order" {
    const t = std.testing;
    try t.expect((try parse(&.{})).?.request == .working_tree);
    try t.expect((try parse(&.{ "--repo", ".." })).?.request == .working_tree);
    const other = (try parse(&.{ "-C", "../other", "HEAD" })).?;
    try t.expectEqualStrings("../other", other.repo);
    try t.expectEqualStrings("HEAD", other.request.commit);
    try t.expectEqualStrings("HEAD", (try parse(&.{"HEAD"})).?.request.commit);
    try t.expectEqualStrings("HEAD~1", (try parse(&.{ "--repo", "..", "HEAD~1" })).?.request.commit);
    const local = (try parse(&.{ "--working-tree", "--repo", ".." })).?;
    try t.expectEqualStrings("..", local.repo);
    try t.expect(local.request == .working_tree);
    try t.expect((try parse(&.{"--staged"})).?.request == .staged);
    try t.expectEqualStrings("x", (try parse(&.{ "--patch", "x" })).?.request.patch);
    try t.expectEqualStrings("-", (try parse(&.{"-"})).?.request.patch);
    try t.expect(try parse(&.{"--help"}) == null);
    try t.expectError(error.MissingArgument, parse(&.{"--repo"}));
    try t.expectError(error.MissingArgument, parse(&.{"-C"}));
    try t.expectError(error.MissingArgument, parse(&.{"--patch"}));
    try t.expectError(error.InvalidArguments, parse(&.{ "--working-tree", "--staged" }));
    try t.expectError(error.InvalidArguments, parse(&.{ "--patch", "a", "--patch", "b" }));
    try t.expectError(error.InvalidArguments, parse(&.{ "HEAD", "-" }));
    try t.expectError(error.InvalidArguments, parse(&.{ "-", "--staged" }));
}

test "piped patches keep their bytes when a commit cannot be resolved" {
    const t = std.testing;
    var arena_instance: std.heap.ArenaAllocator = .init(t.allocator);
    defer arena_instance.deinit();
    const patch = "--- a/x\n+++ b/x\n@@ -1 +1 @@\n-a\n+b\n";
    for ([_][]const u8{ patch, "commit abc\n" ++ patch, "commit 0123456789abcdef0123456789abcdef01234567\n" ++ patch }) |bytes| {
        const review_source = fromPipe(arena_instance.allocator(), t.io, "missing-repo", bytes);
        try t.expectEqualStrings(bytes, review_source.patch.bytes);
    }
}
