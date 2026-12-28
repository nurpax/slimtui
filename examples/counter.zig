const std = @import("std");
const tui = @import("slimtui");

pub const std_options: std.Options = .{ .log_level = .warn };

pub const Counter = struct {
    value: i64 = 0,
    step_by_ten: bool = false,

    pub fn draw(self: *Counter, ctx: *tui.Context) void {
        ctx.text("Counter");
        _ = ctx.checkbox("Step by ten", &self.step_by_ten);
        const step: i64 = if (self.step_by_ten) 10 else 1;
        if (ctx.button("Increment")) self.value += step;
        ctx.sameLine();
        if (ctx.button("Decrement")) self.value -= step;
        ctx.textFmt("Value: {d}", .{self.value});
        if (ctx.buttonEx("Quit", .{ .shortcut = .char('q') })) ctx.requestQuit();
    }
};

pub fn main(process: std.process.Init) !void {
    const terminal = try tui.Terminal.init(process);
    defer terminal.deinit();
    var ctx: tui.Context = .init(process.gpa);
    defer ctx.deinit();
    var app: Counter = .{};

    while (try terminal.nextFrame(&ctx)) {
        app.draw(&ctx);
        try ctx.endFrame(terminal.framebuffer());
        try terminal.present();
    }
}
