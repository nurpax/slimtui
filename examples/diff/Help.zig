const Theme = @import("Theme.zig");
const tui = @import("slimtui");
const Help = @This();

scroll: tui.Viewport = .{},

const general = [_][]const u8{
    " General",
    " Tab / Shift+Tab    Switch panes",
    " Click              Focus a pane",
    " Right-click        Copy path or source line",
    " Shift+F10          Selected file / top code line",
    " n / p              Next / previous hunk",
    " Ctrl+F or /         Find in current preview",
    " F3 / Shift+F3      Next / previous match",
    " Enter              Keep matches and focus preview",
    " Esc                Cancel find / clear highlights",
    " F2                 Switch theme",
    " Ctrl+Q             Quit from anywhere",
    " q / Esc            Quit in the main view",
    " Files",
    " Up / Down          Select a row",
    " Left / Right       Collapse / expand or open",
    " Enter              Toggle folder or read file",
    " Space              Toggle folder",
    " + / -              Expand / collapse all",
    " Preview",
    " PgUp / PgDn        Scroll the preview",
    " Up / Down          Scroll one line",
    " Left / Right       Pan horizontally",
    " 0                  Reset pan",
    " Home / End         Top left / bottom",
    " [ / ]              Previous / next changed file",
};
const lines = general ++ [_][]const u8{
    " Git review",
    " a                  All files / changed files",
    " f                  Full diff / hunks",
    " s                  Clean source / diff",
};

pub fn draw(self: *Help, ctx: *tui.Context, review: bool, theme: *const Theme) void {
    const name = "Keyboard shortcuts";
    if (ctx.shortcut(.char('?'))) {
        self.scroll = .{};
        ctx.openPopup(name);
    }
    const count = if (review) lines.len else general.len;
    if (ctx.beginPopupModal(name, .{
        .width = 53,
        .height = @intCast(count + 3),
    })) {
        defer ctx.endPopup();
        if (ctx.shortcut(.escape)) {
            ctx.closeCurrentPopup();
            return;
        }
        const content = ctx.contentRect();
        const body = content.insetRows(0, 1);
        const range = ctx.viewport(body, &self.scroll, count, .{
            .keyboard = true,
            .scrollbar = .auto,
            .wheel_area = ctx.windowRect(),
        });
        for (lines[range.start..range.end], 0..) |line, i| {
            const heading = line.len < 20;
            ctx.line(range.area, i, line, .{ .fg = if (heading) theme.hunk.fg else theme.code, .bold = heading });
        }
        if (content.height > 0) ctx.line(content, content.rows() - 1, if (body.height < count) " Esc close    Ctrl+Q quit    Up/Down scroll " else " Esc close    Ctrl+Q quit ", ctx.style.window_title);
    }
}
