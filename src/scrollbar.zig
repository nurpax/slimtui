const std = @import("std");
const grid = @import("grid.zig");
const Context = @import("Context.zig");

pub const Mode = enum { auto, always, never };
pub const Axis = enum { x, y };
pub const Drag = struct { id: u64, axis: Axis, grab: i32, initial: i32, offset: usize };

/// Scroll offsets may cover a much larger document than the terminal.
fn scale(value: usize, span: usize, total: usize) usize {
    if (total == 0) return 0;
    return @intCast((@as(u128, value) * span + total / 2) / total);
}

/// Paint one track. The surrounding surface owns focus and the scroll offset.
/// A press outside the thumb pages once. Dragging preserves the grab point.
pub fn draw(ctx: *Context, id: u64, axis: Axis, track: grid.Rect, offset: usize, maximum: usize, enabled: bool) usize {
    const vertical = axis == .y;
    const length = if (vertical) track.rows() else track.columns();
    if (length == 0) return offset;
    const thumb = if (maximum == 0) length else std.math.clamp(scale(length, length, maximum +| length), 1, @max(1, length - 1));
    const travel = length - thumb;
    const thumb_length: i32 = @intCast(thumb);
    var top = @min(offset, maximum);
    const start = if (vertical) track.y else track.x;
    const pos: i32 = @intCast(scale(top, travel, maximum));
    if (enabled and travel > 0) {
        if (ctx.transition) |event| switch (event) {
            .mouse_down => |p| if (track.contains(p) and ctx.window.hit_clip.contains(p)) {
                const at = (if (vertical) p.y else p.x) - start;
                if (at < pos) {
                    top -|= length;
                } else if (at >= pos + thumb_length) {
                    top = @min(maximum, top +| length);
                } else {
                    ctx.route.scroll_drag = .{ .id = id, .axis = axis, .grab = at - pos, .initial = pos, .offset = top };
                }
                ctx.route.held = null;
            },
            .mouse_drag, .mouse_up => |p| if (ctx.route.scroll_drag) |drag| {
                if (drag.id == id and drag.axis == axis) {
                    const at = (if (vertical) p.y else p.x) -| start -| drag.grab;
                    // A click without movement must not quantize a large document's offset.
                    if (at == drag.initial) {
                        top = @min(maximum, drag.offset);
                    } else {
                        const distance: usize = @intCast(@max(0, at));
                        top = scale(@min(distance, travel), maximum, travel);
                    }
                }
            },
            else => {},
        };
    }
    const at: i32 = @intCast(scale(top, travel, maximum));
    var handle = track;
    if (vertical) {
        handle.y +|= at;
        handle.height = thumb_length;
    } else {
        handle.x +|= at;
        handle.width = thumb_length;
    }
    ctx.drawList().fillRect(track, "░", ctx.style.scrollbar_track);
    ctx.drawList().fillRect(handle, "█", ctx.style.scrollbar_thumb);
    return top;
}
