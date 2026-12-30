const tui = @import("slimtui");
const ContextMenu = @This();

/// Borrow the original bytes from the snapshot, including offscreen columns.
pub const Line = struct {
    number: usize,
    deleted: bool,
    text: []const u8,
};

index: usize = 0,
path: []const u8 = "",
line: ?Line = null,

pub fn open(self: *ContextMenu, ctx: *tui.Context, pos: tui.Point, index: usize, path: []const u8, line: ?Line) void {
    self.index = index;
    self.path = path;
    self.line = line;
    ctx.openPopupAt("copy", pos);
}

pub fn draw(self: *const ContextMenu, ctx: *tui.Context, area: tui.Rect, top: usize) !void {
    if (!ctx.isPopupOpen("copy")) return;
    if (area.width > 0 and self.index >= top and self.index - top < area.rows()) {
        const row: i32 = @intCast(self.index - top);
        ctx.drawList().text(area.x, area.y + row, "•", ctx.style.list_focused);
    }
    const label = if (self.line != null) "Copy line.." else "Copy path..";
    if (!ctx.beginPopup("copy", .{
        .title_bar = false,
        .width = @intCast(ctx.textWidth(label) + 4),
        .height = 3,
    })) return;
    defer ctx.endPopup();
    if (!ctx.menuItem(label)) return;
    const line = self.line orelse return ctx.copyToClipboard(self.path);
    try ctx.copyToClipboardFmt("{s}:{d}: {s}{s}", .{
        self.path, line.number, if (line.deleted) "[deleted] " else "", line.text,
    });
}
