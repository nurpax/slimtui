const grid = @import("grid.zig");
pub const WrappedText = @import("text_input.zig").WrappedText;
pub const Text = @import("rich_text.zig").Text;
pub const TextBuilder = @import("rich_text.zig").TextBuilder;
pub const TextView = @import("rich_text.zig").TextView;
pub const Span = @import("rich_text.zig").Span;
pub const rich = @import("rich_text.zig").rich;
pub const Color = grid.Color;
pub const BoxStyle = grid.BoxStyle;
pub const Attributes = grid.Attributes;
pub const CellStyle = grid.CellStyle;
pub const Framebuffer = grid.Framebuffer;
pub const Size = grid.Size;
pub const Point = grid.Point;
pub const Rect = grid.Rect;

pub const Context = @import("Context.zig");
pub const Style = Context.Style;
pub const Event = Context.Event;
pub const Key = Context.Key;
pub const Item = Context.Item;
pub const Modifiers = @import("key.zig").Modifiers;
pub const InputTextResult = Context.InputTextResult;
pub const EditBindings = @import("text_input.zig").EditBindings;
pub const EditResult = Context.EditResult;
pub const TextBufferView = @import("text_buffer.zig").TextBufferView;
pub const FixedTextBuffer = @import("text_buffer.zig").FixedTextBuffer;
pub const Id = Context.Id;
pub const IdKey = Context.IdKey;
pub const Clip = Context.Clip;
pub const Clipboard = Context.Clipboard;
pub const DrawList = @import("DrawList.zig");

test {
    _ = @import("tests.zig");
    _ = Terminal;
}
pub const Terminal = @import("Terminal.zig");
pub const Viewport = @import("panes.zig").Viewport;
pub const ListRow = @import("panes.zig").Row;
pub const ContextRequest = @import("panes.zig").ContextRequest;
pub const ListResult = @import("panes.zig").Result;
pub const scrollOffset = @import("panes.zig").scroll;
pub const HostedTerminal = @import("HostedTerminal.zig");
pub const Scrollbar = @import("scrollbar.zig").Mode;
