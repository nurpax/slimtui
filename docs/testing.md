# Testing a UI without a terminal

For Python, see the [headless testing guide](../python/slimtui/docs/testing.md)
or run `python -m slimtui docs testing`.

## Zig replay

Pass the application and its draw function to `ctx.replay`. For example,
the [counter tests](../examples/counter_tests.zig) enable stepping by ten,
move focus to Increment and press Enter twice.

```zig
try ctx.replay(&fb, &app, Counter.draw, .{
    .events = &.{ .press(.space), .press(.tab), .press(.enter), .press(.enter) },
});
try std.testing.expectEqual(20, app.value);
```

The callback receives `(app, ctx)` and returns `void` or `!void`. Set `.now`
in nanoseconds to control time and `.clipboard` to supply a clipboard host.
Use `beginFrame` and `endFrame` to inspect [individual frames](architecture.md#one-frame).
