#include "slimtui.h"
#include <nanobind/nanobind.h>
#include <nanobind/stl/optional.h>
#include <nanobind/stl/tuple.h>
#include <nanobind/stl/vector.h>
#include <nanobind/stl/variant.h>
#include <exception>
#include <memory>
#include <utility>
#include <stdexcept>
#include <string_view>
#include <string>

namespace nb = nanobind;
using namespace nb::literals;

namespace {
StScrollbar scrollbar(nb::str value) {
    std::string_view mode = value.c_str();
    if (mode == "auto") return ST_SCROLLBAR_AUTO;
    if (mode == "always") return ST_SCROLLBAR_ALWAYS;
    if (mode == "never") return ST_SCROLLBAR_NEVER;
    throw nb::value_error("scrollbar must be 'auto', 'always' or 'never'");
}

struct ScopeError : std::runtime_error {
    using std::runtime_error::runtime_error;
};

const char *utf8(nb::str text) {
    Py_ssize_t size;
    const char *bytes = PyUnicode_AsUTF8AndSize(text.ptr(), &size);
    if (!bytes) throw nb::python_error();
    if (std::string_view(bytes, size).find('\0') != std::string_view::npos)
        throw nb::value_error("embedded NUL in text or label");
    return bytes;
}

StAxis split_axis(nb::str axis) {
    std::string_view a = utf8(axis);
    if (a == "x") return ST_AXIS_X;
    if (a == "y") return ST_AXIS_Y;
    throw nb::value_error("axis must be 'x' or 'y'");
}

struct Framebuffer {
    StFramebuffer *fb;

    Framebuffer(int32_t width, int32_t height) {
        if (width <= 0 || height <= 0) throw nb::value_error("empty framebuffer");
        fb = st_framebuffer_create(width, height);
        if (!fb) throw nb::value_error("framebuffer dimensions exceed terminal limits");
    }
    Framebuffer(const Framebuffer &) = delete;
    ~Framebuffer() { st_framebuffer_destroy(fb); }

    nb::str row_text(int32_t row) const {
        size_t length;
        char *data = st_row_text(fb, row, &length);
        if (!data) throw nb::index_error("framebuffer row out of range");
        struct Row {
            char *data;
            size_t length;
            ~Row() { st_free_text(data, length); }
        } row_owner{data, length};
        return nb::str(data, length);
    }
};

struct Event {
    StEventKind kind;
    int32_t x = 0, y = 0;
    std::string bytes;
    int32_t lines = 0;
    StKey key = 0;
};

// Shortcut keys are also valid injected events. Tab and arbitrary events
// are deliberately excluded from button and shortcut signatures.
struct Shortcut : Event {
    explicit Shortcut(StKey stroke) : Event{ST_KEY, 0, 0, {}, 0, stroke} {}
};

using ControlId = std::optional<std::variant<nb::str, uint64_t>>;

// Both ID pointers borrow from the binding argument for the duration of the call.
StControlId control_id(const ControlId &id) {
    if (!id) return {};
    if (auto key = std::get_if<nb::str>(&*id)) return {utf8(*key), nullptr};
    return {nullptr, &std::get<uint64_t>(*id)};
}

StControlOptions control_options(const ControlId &id, const Shortcut *shortcut, bool tab_stop) {
    return {control_id(id), shortcut ? shortcut->key : 0, tab_stop};
}

StKey modifiers(bool shift, bool alt, bool ctrl, bool super, bool hyper, bool meta) {
    return (shift ? ST_MOD_SHIFT : 0) | (alt ? ST_MOD_ALT : 0) |
           (ctrl ? ST_MOD_CTRL : 0) | (super ? ST_MOD_SUPER : 0) |
           (hyper ? ST_MOD_HYPER : 0) | (meta ? ST_MOD_META : 0);
}

enum class Color { terminal_default };
using RGB = std::tuple<uint8_t, uint8_t, uint8_t>;
using ColorArg = std::variant<uint8_t, RGB, Color>;

StColor color(const std::optional<ColorArg> &value) {
    if (!value) return {};
    if (auto index = std::get_if<uint8_t>(&*value)) return {ST_COLOR_INDEX, *index};
    if (auto rgb = std::get_if<RGB>(&*value)) {
        auto [r, g, b] = *rgb;
        return {ST_COLOR_RGB, r, g, b};
    }
    return {ST_COLOR_DEFAULT};
}

ColorArg resolved_color(StColor value) {
    if (value.kind == ST_COLOR_RGB) return RGB{value.r, value.g, value.b};
    if (value.kind == ST_COLOR_INDEX) return value.r;
    return Color::terminal_default;
}

// Copy the grapheme while the framebuffer still owns its bytes.
struct Cell {
    nb::str text;
    uint8_t width;
    StCellStyle style;
};

// A context and any saved style entries share the values, never the Zig
// context itself. Replacing a theme copies into this stable allocation.
struct StyleData {
    StStyle value{};
    uint64_t revision = 0;

    StyleData() { st_default_style(&value); }
    StStyle &edit() {
        ++revision;
        return value;
    }
};

struct Style {
    std::shared_ptr<StyleData> data = std::make_shared<StyleData>();
};

// Standalone styles store their own value. A theme entry resolves the same
// member on every access, including after whole-theme assignment.
struct CellStyle {
    StCellStyle local{};
    std::shared_ptr<StyleData> owner;
    StCellStyle StStyle::*slot = nullptr;

    const StCellStyle &read() const { return owner ? owner->value.*slot : local; }
    StCellStyle &edit() { return owner ? owner->edit().*slot : local; }
};

void bind_entry(nb::class_<Style> &cls, const char *name, StCellStyle StStyle::*slot) {
    cls.def_prop_rw(name,
        [slot](const Style &s) { return CellStyle{{}, s.data, slot}; },
        [slot](Style &s, const CellStyle &cell) { s.data->edit().*slot = cell.read(); });
}

void bind_flag(nb::class_<CellStyle> &cls, const char *name, bool StCellStyle::*flag) {
    cls.def_prop_rw(name,
        [flag](const CellStyle &s) { return s.read().*flag; },
        [flag](CellStyle &s, bool value) { s.edit().*flag = value; });
}

StCellStyle style_or_default(const CellStyle *style) {
    return style ? style->read() : StCellStyle{};
}

StAttribute attribute(std::optional<bool> value) {
    return !value ? ST_INHERIT : *value ? ST_ON : ST_OFF;
}

// Keep the string behind part.text alive. Composing spans only compiles
// one native text object, without allocating a separate one for every span.
struct Span {
    nb::str text;
    StTextPart part;
    // Only needed when this span is drawn or measured on its own.
    std::shared_ptr<StText> compiled;
};

struct Text {
    std::shared_ptr<StText> value;

    explicit Text(StText *owned) : value(owned, st_text_destroy) {}
    Text(const StTextPart *parts, size_t count) : Text(st_text_create(parts, count)) {}
};

using TextLike = std::variant<nb::str, Span *, Text>;

StTextPart text_part(nb::handle part) {
    if (nb::isinstance<Span>(part)) return nb::cast<const Span &>(part).part;
    StTextPart result{};
    if (nb::isinstance<nb::str>(part)) result.text = utf8(nb::borrow<nb::str>(part));
    else if (nb::isinstance<Text>(part)) result.nested = nb::cast<const Text &>(part).value.get();
    else throw nb::type_error("expected str, Span or Text");
    return result;
}

// List rows retain either the Python string or the compiled text across frames.
struct Label {
    nb::str plain;
    std::shared_ptr<StText> styled;

    explicit Label(const TextLike &label) {
        if (auto str = std::get_if<nb::str>(&label)) {
            plain = *str;
            utf8(plain);
        } else if (auto ptr = std::get_if<Span *>(&label)) {
            if (!*ptr) throw nb::type_error("expected str, Span or Text");
            Span &span = **ptr;
            if (!span.compiled) span.compiled = Text(&span.part, 1).value;
            styled = span.compiled;
        } else {
            styled = std::get<Text>(label).value;
        }
    }

    const char *bytes() const { return plain.is_valid() ? plain.c_str() : nullptr; }
};

struct ListRow {
    nb::str key;
    uint64_t number = 0;
    Label text;
    std::optional<StCellStyle> style;

    ListRow(nb::str id, const TextLike &label, const CellStyle *s)
        : key(id), text(label), style(s ? std::optional{s->read()} : std::nullopt) { utf8(key); }
    ListRow(uint64_t id, const TextLike &label, const CellStyle *s)
        : number(id), text(label), style(s ? std::optional{s->read()} : std::nullopt) {}
};

void line(StDrawList *draw, StRect area, size_t row, const TextLike &text,
          const CellStyle *style, bool right) {
    Label label(text);
    if (label.styled) st_draw_styled_line(draw, area, row, label.styled.get(), style_or_default(style), right);
    else st_draw_line(draw, area, row, label.bytes(), style_or_default(style), right);
}

bool line_from_column(StDrawList *draw, StRect area, size_t row, const TextLike &text,
               const CellStyle *style, size_t column) {
    Label label(text);
    if (label.styled) return st_draw_styled_line_from_column(draw, area, row, label.styled.get(), style_or_default(style), column);
    return st_draw_line_from_column(draw, area, row, label.bytes(), style_or_default(style), column);
}

// A handle must not keep the context alive or reuse an arena address from
// another frame. Both hosted and headless begins advance this generation.
struct Frame {
    StContext *ctx = st_create();
    uint64_t generation = 0;
    ~Frame() { st_destroy(ctx); }
};

struct DrawList {
    std::weak_ptr<Frame> owner;
    uint64_t generation;
    StDrawList *list;

    StContext *active_context() const {
        auto frame = owner.lock();
        if (!frame || frame->generation != generation || !st_in_frame(frame->ctx))
            throw std::runtime_error("draw list belongs to an expired frame");
        return frame->ctx;
    }

    StDrawList *active() const {
        active_context();
        return list;
    }
};

// A Python scope can be saved before __enter__. Check the frame on both calls.
struct ClipScope {
    DrawList target;
    StRect area;
    StClipMode mode;

    void enter() {
        auto ctx = target.active_context();
        if (target.list) st_draw_push_clip_rect(target.list, area, mode);
        else st_push_clip_rect(ctx, area, mode);
    }

    void exit(nb::handle, nb::handle, nb::handle) {
        auto ctx = target.active_context();
        if (target.list) st_draw_pop_clip_rect(target.list);
        else st_pop_clip_rect(ctx);
    }
};

using Point = std::tuple<int32_t, int32_t>;

struct Item {
    std::weak_ptr<Frame> owner;
    uint64_t generation;
    StItem handle;

    StItem active() const {
        auto frame = owner.lock();
        if (!frame || frame->generation != generation || !st_in_frame(frame->ctx))
            throw std::runtime_error("item belongs to an expired frame");
        return handle;
    }
};

struct Interaction : Item {
    StInteraction value;
};

struct Context {
    // The Zig clipboard borrows the session through end_frame or abort_frame.
    std::shared_ptr<StSession> host;
    std::shared_ptr<Frame> frame = std::make_shared<Frame>();
    StContext *ctx = frame->ctx;
    std::shared_ptr<StyleData> style;
    uint64_t applied_revision = 0;
    nb::object clipboard;
    std::exception_ptr clipboard_error;
    bool writing_clipboard = false;

    explicit Context(const Style &theme) : style(theme.data) {}
    Context(const Context &) = delete;

    StContext *active() {
        if (writing_clipboard) throw std::runtime_error("cannot reenter a frame from its clipboard callback");
        if (!st_in_frame(ctx)) throw std::runtime_error("no active frame");
        // Apply pending style edits together before the next context operation.
        if (applied_revision != style->revision) {
            st_set_style(ctx, &style->value);
            applied_revision = style->revision;
        }
        return ctx;
    }

    // Keep Python exceptions on this side of the C ABI.
    static bool write_clipboard(void *host, const char *bytes, size_t len) noexcept {
        auto &c = *static_cast<Context *>(host);
        if (c.clipboard_error) return false;
        c.writing_clipboard = true;
        try {
            c.clipboard(nb::str(bytes, len));
        } catch (...) {
            c.clipboard_error = std::current_exception();
        }
        c.writing_clipboard = false;
        return !c.clipboard_error;
    }

    void check_clipboard(const char *error) {
        if (clipboard_error) std::rethrow_exception(std::exchange(clipboard_error, nullptr));
        if (error) throw std::runtime_error(error);
    }

    auto input_result(const StInputTextResult &r) {
        check_clipboard(r.clipboard_error);
        return std::tuple{nb::str(r.value, r.value_len), r.changed, r.submitted};
    }

    void begin_frame(const Framebuffer &fb, const std::vector<Event> &input, uint64_t now, nb::object capture) {
        std::vector<StEvent> events;
        events.reserve(input.size());
        for (const Event &e : input)
            events.push_back({e.kind, e.x, e.y, e.bytes.c_str(), e.lines, e.key});
        if (!st_begin_frame(ctx, fb.fb, events.data(), events.size(), now, this,
                            capture.is_none() ? nullptr : write_clipboard))
            throw std::runtime_error("frame already active or invalid event");
        clipboard = std::move(capture);
        ++frame->generation;
    }

    void end_frame(Framebuffer &fb) {
        if (host) throw std::runtime_error("use the active terminal session to end this frame");
        const char *message = st_end_frame(active(), fb.fb);
        clipboard.reset();
        if (message) throw ScopeError(message);
    }

    auto list(nb::str name, StRect area, const std::vector<ListRow> &rows,
              std::optional<size_t> selected, std::optional<nb::str> header, nb::str empty,
              bool reveal, std::optional<uint64_t> navigate_from) {
        std::vector<StListRow> items;
        items.reserve(rows.size());
        for (const auto &row : rows)
            items.push_back({row.key.is_valid() ? utf8(row.key) : nullptr, row.number,
                             row.text.bytes(), row.text.styled.get(), row.style ? &*row.style : nullptr});
        StListOptions opts{
            header ? utf8(*header) : nullptr, utf8(empty), reveal,
            navigate_from ? &*navigate_from : nullptr,
        };
        auto r = st_list(active(), utf8(name), area, items.data(), items.size(),
                          selected ? &*selected : nullptr, opts);
        std::optional<std::tuple<size_t, Point>> request;
        if (r.has_context_request)
            request.emplace(r.context_index, Point{r.context_pos.x, r.context_pos.y});
        return std::tuple{r.has_selected ? std::optional<size_t>(r.selected) : std::nullopt,
                          r.submitted, r.top, request};
    }

    nb::typed<nb::list, StConflict> conflicts() const {
        nb::list result;
        StConflict c;
        for (size_t i = 0; st_conflict(ctx, i, &c); ++i)
            result.append(nb::cast(c, nb::rv_policy::copy));
        return result;
    }
};

struct Session {
    std::shared_ptr<StSession> session;

    explicit Session(bool alternate_screen)
        : session(st_session_create(alternate_screen), st_session_destroy) {
        if (!session) throw std::runtime_error("cannot initialize terminal session");
    }
    Session(const Session &) = delete;

    void begin(Context &c, int32_t width, int32_t height, uint64_t now, nb::bytes input) {
        if (auto error = st_session_begin(session.get(), c.ctx, width, height, now, input.c_str(), input.size()))
            throw std::runtime_error(error);
        c.host = session;
        ++c.frame->generation;
    }

    void end(Context &c) {
        if (c.host != session) throw std::runtime_error("frame belongs to a different session");
        auto error = st_session_end(session.get(), c.active());
        c.host.reset();
        if (error) throw ScopeError(error);
    }

    nb::bytes output(bool reset) {
        size_t len;
        const char *data = st_session_output(session.get(), reset, &len);
        if (!data) throw std::runtime_error("terminal rendering failed");
        return nb::bytes(data, len);
    }
};
} // namespace

NB_MODULE(_native, m) {
    m.doc() = "Native slimtui API. See __init__.py alongside this module for the public "
              "Context subclass, named results, key constants and scoped helpers.";
    nb::exception<ScopeError>(m, "ScopeError", PyExc_RuntimeError);
    nb::class_<StRect>(m, "Rect")
        .def("__init__", [](StRect *r, int32_t x, int32_t y, int32_t w, int32_t h) {
            if (w < 0 || h < 0) throw nb::value_error("negative rectangle size");
            new (r) StRect{x, y, w, h};
        }, "x"_a, "y"_a, "width"_a, "height"_a)
        .def_ro("x", &StRect::x).def_ro("y", &StRect::y)
        .def_ro("width", &StRect::width).def_ro("height", &StRect::height)
        .def("inset_rows", &st_rect_inset_rows, "top"_a = 0, "bottom"_a = 0)
        .def("inset_columns", &st_rect_inset_columns, "left"_a = 0, "right"_a = 0)
        .def("sub_rect", &st_rect_sub_rect, "x"_a, "y"_a, "width"_a, "height"_a,
             "Clamp negative offsets to zero, then fit the requested size inside this rectangle.")
        .def("take_rows", &st_rect_take_rows, "count"_a,
             "Return up to count rows from the top, or from the bottom for negative counts.")
        .def("take_columns", &st_rect_take_columns, "count"_a,
             "Return up to count columns from the left, or from the right for negative counts.")
        .def("last_row", &st_rect_last_row)
        .def("split_at_column", [](StRect area, size_t offset) {
            auto s = st_rect_split_at_column(area, offset);
            return std::tuple{s.first, s.second};
        }, "offset"_a, "Split at a cell offset from the left edge, clamped to the rectangle.")
        .def("intersect", &st_rect_intersect, "other"_a)
        .def("contains", &st_rect_contains, "x"_a, "y"_a);
    nb::class_<StConflict>(m, "IdConflict")
        .def_ro("id", &StConflict::id)
        .def_ro("first", &StConflict::first)
        .def_ro("duplicate", &StConflict::duplicate);

    nb::enum_<Color>(m, "Color").value("default", Color::terminal_default);
    nb::enum_<StBoxStyle>(m, "BoxStyle")
        .value("single", ST_SINGLE)
        .value("double", ST_DOUBLE)
        .value("rounded", ST_ROUNDED)
        .value("heavy", ST_HEAVY)
        .value("ascii", ST_ASCII);
    auto cell_style = nb::class_<CellStyle>(m, "CellStyle");
    cell_style
        .def("__init__", [](CellStyle *s, std::optional<ColorArg> fg, std::optional<ColorArg> bg,
                            bool bold, bool dim, bool italic, bool underline, bool strikethrough, bool reverse) {
            new (s) CellStyle{{color(fg), color(bg), bold, dim, italic, underline, strikethrough, reverse}};
        }, nb::kw_only(), "fg"_a = nb::none(), "bg"_a = nb::none(), "bold"_a = false, "dim"_a = false,
           "italic"_a = false, "underline"_a = false, "strikethrough"_a = false, "reverse"_a = false)
        .def_prop_rw("fg", [](const CellStyle &s) { return resolved_color(s.read().fg); },
                     [](CellStyle &s, ColorArg value) { s.edit().fg = color(value); })
        .def_prop_rw("bg", [](const CellStyle &s) -> std::optional<ColorArg> {
            if (s.read().bg.kind == ST_COLOR_OMITTED) return std::nullopt;
            return resolved_color(s.read().bg);
        }, [](CellStyle &s, std::optional<ColorArg> value) { s.edit().bg = color(value); })
        .def("copy", [](const CellStyle &s) { return CellStyle{s.read()}; })
        .def("override", [](nb::object self, nb::kwargs fields) {
            return nb::module_::import_("slimtui._style").attr("_override")(self, fields);
        }, "Restore just the specified fields on exit, including on exceptions.");
    bind_flag(cell_style, "bold", &StCellStyle::bold);
    bind_flag(cell_style, "dim", &StCellStyle::dim);
    bind_flag(cell_style, "italic", &StCellStyle::italic);
    bind_flag(cell_style, "underline", &StCellStyle::underline);
    bind_flag(cell_style, "strikethrough", &StCellStyle::strikethrough);
    bind_flag(cell_style, "reverse", &StCellStyle::reverse);

    auto style = nb::class_<Style>(m, "_Style");
    style.def(nb::init<>())
        .def("_assign", [](Style &s, const Style &other) { s.data->edit() = other.data->value; }, "other"_a)
        .def_prop_rw("window_box", [](const Style &s) { return s.data->value.window_box; },
                     [](Style &s, StBoxStyle v) { s.data->edit().window_box = v; })
        .def_prop_rw("divider_box", [](const Style &s) { return s.data->value.divider_box; },
                     [](Style &s, StBoxStyle v) { s.data->edit().divider_box = v; })
        .def_prop_rw("_mask", [](const Style &s) { return s.data->value.list_selected_overrides; },
                     [](Style &s, uint8_t v) { s.data->edit().list_selected_overrides = v; });
    bind_entry(style, "list_header", &StStyle::list_header);
    bind_entry(style, "list_focused", &StStyle::list_focused);
    bind_entry(style, "list_selected", &StStyle::list_selected);
    bind_entry(style, "window_border", &StStyle::window_border);
    bind_entry(style, "window_background", &StStyle::window_background);
    bind_entry(style, "window_title", &StStyle::window_title);
    bind_entry(style, "scrollbar_track", &StStyle::scrollbar_track);
    bind_entry(style, "scrollbar_thumb", &StStyle::scrollbar_thumb);
    bind_entry(style, "divider", &StStyle::divider);
    bind_entry(style, "button", &StStyle::button);
    bind_entry(style, "button_focused", &StStyle::button_focused);
    bind_entry(style, "button_active", &StStyle::button_active);
    bind_entry(style, "button_disabled", &StStyle::button_disabled);
    bind_entry(style, "checkbox", &StStyle::checkbox);
    bind_entry(style, "checkbox_focused", &StStyle::checkbox_focused);
    bind_entry(style, "checkbox_active", &StStyle::checkbox_active);
    bind_entry(style, "checkbox_disabled", &StStyle::checkbox_disabled);
    bind_entry(style, "input", &StStyle::input);
    bind_entry(style, "input_focused", &StStyle::input_focused);
    bind_entry(style, "input_caret", &StStyle::input_caret);
    bind_entry(style, "input_selection", &StStyle::input_selection);
    bind_entry(style, "input_disabled", &StStyle::input_disabled);
    bind_entry(style, "text", &StStyle::text);
    nb::class_<Span>(m, "Span")
        .def("__init__", [](Span *self, nb::str text, std::optional<ColorArg> fg, std::optional<ColorArg> bg,
                            std::optional<bool> bold, std::optional<bool> dim, std::optional<bool> italic,
                            std::optional<bool> underline, std::optional<bool> strikethrough, std::optional<bool> reverse) {
            new (self) Span{text, {utf8(text), nullptr, {color(fg), color(bg), attribute(bold), attribute(dim),
                                  attribute(italic), attribute(underline), attribute(strikethrough), attribute(reverse)}}, {}};
        }, "text"_a, nb::kw_only(), "fg"_a = nb::none(), "bg"_a = nb::none(),
           "bold"_a = nb::none(), "dim"_a = nb::none(), "italic"_a = nb::none(),
           "underline"_a = nb::none(), "strikethrough"_a = nb::none(), "reverse"_a = nb::none());
    nb::class_<Text>(m, "Text")
        .def("__init__", [](Text *self, nb::args parts) {
            std::vector<StTextPart> input;
            input.reserve(parts.size());
            for (auto part : parts) input.push_back(text_part(part));
            new (self) Text(input.data(), input.size());
        })
        .def_static("from_ansi", [](nb::str raw) {
            return Text(st_text_from_ansi(utf8(raw)));
        }, "raw"_a, "Import one row of SGR text. Resets inherit the drawing style.")
        .def_prop_ro("plain", [](const Text &text) {
            size_t length;
            const char *data = st_text_plain(text.value.get(), &length);
            return nb::str(data, length);
        }, "The displayed text without styling.");
    nb::class_<ClipScope>(m, "_ClipScope")
        .def("__enter__", &ClipScope::enter)
        .def("__exit__", &ClipScope::exit, nb::arg().none(), nb::arg().none(), nb::arg().none());
    nb::class_<DrawList>(m, "DrawList")
        .def("clip_rect", [](DrawList &d, StRect area, bool replace) {
            return ClipScope{d, area, replace ? ST_CLIP_REPLACE : ST_CLIP_INTERSECT};
        }, "area"_a, nb::kw_only(), "replace"_a = false, "Limit drawing only, leaving input unchanged.")
        .def("full_clip", [](DrawList &d) { return ClipScope{d, {}, ST_CLIP_FULL}; })
        .def("text", [](DrawList &d, int32_t x, int32_t y, const TextLike &text, const CellStyle *style) {
            Label label(text);
            if (label.styled) st_draw_styled_text(d.active(), x, y, label.styled.get(), style_or_default(style));
            else st_draw_text(d.active(), x, y, label.bytes(), style_or_default(style));
        }, "x"_a, "y"_a, "text"_a, "style"_a = nb::none())
        .def("line", [](DrawList &d, StRect area, size_t row, const TextLike &text,
                        const CellStyle *style, bool right) {
            line(d.active(), area, row, text, style, right);
        }, "area"_a, "row"_a, "text"_a, "style"_a = nb::none(), nb::kw_only(), "right"_a = false)
        .def("line_from_column", [](DrawList &d, StRect area, size_t row, const TextLike &text,
                             const CellStyle *style, size_t column) {
            return line_from_column(d.active(), area, row, text, style, column);
        }, "area"_a, "row"_a, "text"_a, "style"_a = nb::none(), nb::kw_only(), "column"_a,
           "Start at the given display column (zero-based). Return true if more text remains to the right.")
        .def("apply_style", [](DrawList &d, StRect area, std::optional<ColorArg> fg, std::optional<ColorArg> bg,
                                std::optional<bool> bold, std::optional<bool> dim, std::optional<bool> italic,
                                std::optional<bool> underline, std::optional<bool> strikethrough, std::optional<bool> reverse) {
            st_draw_apply_style(d.active(), area, {color(fg), color(bg), attribute(bold), attribute(dim),
                                                   attribute(italic), attribute(underline), attribute(strikethrough), attribute(reverse)});
        }, "area"_a, nb::kw_only(), "fg"_a = nb::none(), "bg"_a = nb::none(),
           "bold"_a = nb::none(), "dim"_a = nb::none(), "italic"_a = nb::none(),
           "underline"_a = nb::none(), "strikethrough"_a = nb::none(), "reverse"_a = nb::none(),
           "Edit previously drawn cells. Omitted attributes are preserved. Partial wide glyphs are skipped.")
        .def("clear_rect", [](DrawList &d, StRect area, ColorArg bg) {
            st_draw_clear_rect(d.active(), area, color(bg));
        }, "area"_a, "bg"_a)
        .def("fill_rect", [](DrawList &d, StRect area, nb::str glyph, const CellStyle *style) {
            st_draw_fill_rect(d.active(), area, utf8(glyph), style_or_default(style));
        }, "area"_a, "glyph"_a, "style"_a = nb::none())
        .def("rect", [](DrawList &d, StRect area, StBoxStyle box, const CellStyle *style) {
            st_draw_rect(d.active(), area, box, style_or_default(style));
        }, "area"_a, "box"_a = ST_SINGLE, "style"_a = nb::none())
        .def("hline", [](DrawList &d, int32_t x, int32_t y, int32_t length,
                         StBoxStyle box, const CellStyle *style) {
            st_draw_hline(d.active(), x, y, length, box, style_or_default(style));
        }, "x"_a, "y"_a, "length"_a, "box"_a = ST_SINGLE, "style"_a = nb::none())
        .def("vline", [](DrawList &d, int32_t x, int32_t y, int32_t length,
                         StBoxStyle box, const CellStyle *style) {
            st_draw_vline(d.active(), x, y, length, box, style_or_default(style));
        }, "x"_a, "y"_a, "length"_a, "box"_a = ST_SINGLE, "style"_a = nb::none());
    nb::class_<ListRow>(m, "ListRow")
        .def(nb::init<nb::str, const TextLike &, const CellStyle *>(), "id"_a, "text"_a, "style"_a = nb::none())
        .def(nb::init<uint64_t, const TextLike &, const CellStyle *>(), "id"_a, "text"_a, "style"_a = nb::none());
    nb::class_<StViewport>(m, "Viewport")
        .def("__init__", [](StViewport *v) { new (v) StViewport{}; })
        .def_prop_ro("at_end", [](const StViewport &v) { return v.top == v.max_top; })
        .def("discard", &st_viewport_discard, "count"_a, "Adjust scroll position after removing leading rows.")
        .def_rw("top", &StViewport::top)
        .def_ro("max_top", &StViewport::max_top);

    auto event = nb::class_<Event>(m, "Event");
    event.def_static("text", [](nb::str text) { return Event{ST_TEXT, 0, 0, utf8(text)}; }, "text"_a)
         .def_static("paste", [](nb::str text) { return Event{ST_PASTE, 0, 0, utf8(text)}; }, "text"_a)
         .def_static("mouse_down", [](int32_t x, int32_t y) { return Event{ST_MOUSE_DOWN, x, y}; }, "x"_a, "y"_a)
         .def_static("right_down", [](int32_t x, int32_t y) { return Event{ST_RIGHT_DOWN, x, y}; }, "x"_a, "y"_a)
         .def_static("right_up", [](int32_t x, int32_t y) { return Event{ST_RIGHT_UP, x, y}; }, "x"_a, "y"_a)
         .def_static("mouse_drag", [](int32_t x, int32_t y) { return Event{ST_MOUSE_DRAG, x, y}; }, "x"_a, "y"_a)
         .def_static("wheel", [](int32_t x, int32_t y, int32_t lines) {
             return Event{ST_WHEEL, x, y, {}, lines};
         }, "x"_a, "y"_a, "lines"_a)
         .def_static("mouse_up", [](int32_t x, int32_t y) { return Event{ST_MOUSE_UP, x, y}; }, "x"_a, "y"_a);
    nb::enum_<StCond>(m, "Cond")
        .value("always", ST_ALWAYS)
        .value("once", ST_ONCE)
        .value("appearing", ST_APPEARING);
    nb::class_<Shortcut, Event>(m, "Shortcut")
        .def("__eq__", [](const Shortcut &a, const Shortcut &b) { return a.key == b.key; },
             nb::is_operator(), nb::sig("def __eq__(self, other: object, /) -> bool"))
        .def("__hash__", [](const Shortcut &key) { return key.key; })
        .def("with_mods", [](const Shortcut &key, bool shift, bool alt, bool ctrl,
                             bool super, bool hyper, bool meta) {
            return Shortcut{key.key | modifiers(shift, alt, ctrl, super, hyper, meta)};
        }, nb::kw_only(), "shift"_a = false, "alt"_a = false, "ctrl"_a = false,
           "super"_a = false, "hyper"_a = false, "meta"_a = false);
    m.def("char", [](nb::str text, bool shift, bool alt, bool ctrl, bool super, bool hyper, bool meta) {
        if (PyUnicode_GetLength(text.ptr()) != 1)
            throw nb::value_error("expected a single character");
        auto scalar = PyUnicode_ReadChar(text.ptr(), 0);
        if (scalar < 32 || (scalar >= 127 && scalar < 160) || (scalar >= 0xd800 && scalar <= 0xdfff))
            throw nb::value_error("expected a printable character");
        return Shortcut{scalar | modifiers(shift, alt, ctrl, super, hyper, meta)};
    }, "text"_a, nb::kw_only(), "shift"_a = false, "alt"_a = false, "ctrl"_a = false,
       "super"_a = false, "hyper"_a = false, "meta"_a = false);
    m.attr("tab") = Event{ST_KEY, 0, 0, {}, 0, ST_TAB};
    m.attr("shift_tab") = Event{ST_KEY, 0, 0, {}, 0, ST_TAB | ST_MOD_SHIFT};
    m.attr("page_up") = Shortcut{ST_PAGE_UP};
    m.attr("page_down") = Shortcut{ST_PAGE_DOWN};
    m.attr("home") = Shortcut{ST_HOME};
    m.attr("end") = Shortcut{ST_END};
    m.attr("backspace") = Shortcut{ST_BACKSPACE};
    m.attr("delete") = Shortcut{ST_DELETE};
    m.attr("insert") = Shortcut{ST_INSERT};
    m.attr("escape") = Shortcut{ST_ESCAPE};
    m.attr("up") = Shortcut{ST_UP};
    m.attr("down") = Shortcut{ST_DOWN};
    m.attr("left") = Shortcut{ST_LEFT};
    m.attr("right") = Shortcut{ST_RIGHT};
    m.attr("enter") = Shortcut{ST_ENTER};
    m.attr("space") = Shortcut{ST_SPACE};
    m.attr("f1") = Shortcut{ST_F1};
    m.attr("f2") = Shortcut{ST_F2};
    m.attr("f3") = Shortcut{ST_F3};
    m.attr("f4") = Shortcut{ST_F4};
    m.attr("f5") = Shortcut{ST_F5};
    m.attr("f6") = Shortcut{ST_F6};
    m.attr("f7") = Shortcut{ST_F7};
    m.attr("f8") = Shortcut{ST_F8};
    m.attr("f9") = Shortcut{ST_F9};
    m.attr("f10") = Shortcut{ST_F10};
    m.attr("f11") = Shortcut{ST_F11};
    m.attr("f12") = Shortcut{ST_F12};

    nb::class_<Cell>(m, "Cell")
        .def_ro("text", &Cell::text)
        .def_ro("width", &Cell::width)
        .def_prop_ro("fg", [](const Cell &c) { return resolved_color(c.style.fg); })
        .def_prop_ro("bg", [](const Cell &c) { return resolved_color(c.style.bg); })
        .def_prop_ro("bold", [](const Cell &c) { return c.style.bold; })
        .def_prop_ro("dim", [](const Cell &c) { return c.style.dim; })
        .def_prop_ro("italic", [](const Cell &c) { return c.style.italic; })
        .def_prop_ro("underline", [](const Cell &c) { return c.style.underline; })
        .def_prop_ro("strikethrough", [](const Cell &c) { return c.style.strikethrough; })
        .def_prop_ro("reverse", [](const Cell &c) { return c.style.reverse; });

    nb::class_<StStats>(m, "Stats")
        .def_ro("frame_number", &StStats::frame_number)
        .def_ro("interactive_items", &StStats::interactive_items)
        .def_ro("draw_commands", &StStats::draw_commands)
        .def_ro("id_conflicts", &StStats::id_conflicts)
        .def_ro("frame_arena_capacity", &StStats::frame_arena_capacity)
        .def_ro("child_states", &StStats::child_states)
        .def_ro("split_states", &StStats::split_states)
        .def_ro("focus_once_ids", &StStats::focus_once_ids)
        .def_ro("queued_events", &StStats::queued_events);

    nb::class_<Framebuffer>(m, "Framebuffer")
        .def(nb::init<int32_t, int32_t>(), "width"_a, "height"_a)
        .def("cell", [](const Framebuffer &fb, int64_t x, int64_t y) {
            StCell cell;
            if (x < 0 || y < 0 || x > INT32_MAX || y > INT32_MAX ||
                !st_framebuffer_cell(fb.fb, x, y, &cell))
                throw nb::index_error("framebuffer cell out of range");
            return Cell{nb::str(cell.text, cell.len), cell.width, cell.style};
        }, "x"_a, "y"_a, "Copy a rendered cell. Wide glyph continuations have empty text and width zero.")
        .def("row_text", &Framebuffer::row_text, "row"_a);

    nb::class_<Item>(m, "Item")
        .def("shortcut", [](const Item &i, const Shortcut &key) {
            return st_item_shortcut(i.active(), key.key);
        }, "key"_a, "Register on every draw. Only the focused item can receive the shortcut.")
        .def("mouse_press", [](const Item &i) -> std::optional<Point> {
            StPoint p;
            if (st_mouse_press_for(i.active(), &p)) return Point{p.x, p.y};
            return std::nullopt;
        })
        .def("right_click", [](const Item &i) -> std::optional<Point> {
            StPoint p;
            if (st_right_click_for(i.active(), &p)) return Point{p.x, p.y};
            return std::nullopt;
        })
        .def("context_request", [](const Item &i) -> std::optional<Point> {
            StPoint p;
            if (st_context_request_for(i.active(), &p)) return Point{p.x, p.y};
            return std::nullopt;
        });
    nb::class_<Interaction, Item>(m, "Interaction")
        .def_prop_ro("rect", [](const Interaction &i) { return i.value.rect; })
        .def_prop_ro("focused", [](const Interaction &i) { return i.value.focused; })
        .def_prop_ro("hovered", [](const Interaction &i) { return i.value.hovered; })
        .def_prop_ro("pressed", [](const Interaction &i) { return i.value.pressed; })
        .def_prop_ro("held", [](const Interaction &i) { return i.value.held; })
        .def_prop_ro("dragged", [](const Interaction &i) { return i.value.dragged; })
        .def_prop_ro("released", [](const Interaction &i) { return i.value.released; })
        .def_prop_ro("clicked", [](const Interaction &i) { return i.value.clicked; })
        .def_prop_ro("activated", [](const Interaction &i) { return i.value.activated; })
        .def_prop_ro("mouse_x", [](const Interaction &i) { return i.value.mouse_x; })
        .def_prop_ro("mouse_y", [](const Interaction &i) { return i.value.mouse_y; });

    nb::class_<Context>(m, "Context")
        .def(nb::init<const Style &>(), "style"_a)
        .def("begin_frame", &Context::begin_frame, "fb"_a, "events"_a = nb::tuple(), "now_ns"_a = 0, "clipboard"_a = nb::none())
        .def("end_frame", &Context::end_frame, "fb"_a)
        .def("abort_frame", [](Context &c) { st_abort_frame(c.active()); c.host.reset(); c.clipboard.reset(); })
        .def("had_input", [](Context &c) { return st_had_input(c.ctx); })
        .def("has_pending_input", [](Context &c) { return st_has_pending_input(c.ctx); })
        .def("frame_pending", [](Context &c) { return st_frame_pending(c.ctx); })
        .def_prop_ro("now_ns", [](Context &c) { return st_now_ns(c.active()); })
        .def("next_wake_ns", [](Context &c) -> std::optional<uint64_t> {
            uint64_t deadline;
            if (st_next_wake(c.ctx, &deadline)) return deadline;
            return std::nullopt;
        })
        .def("_wake_at_ns", [](Context &c, uint64_t deadline) { st_wake_at(c.active(), deadline); })
        .def("_wake_after_ns", [](Context &c, uint64_t delay) { st_wake_after(c.active(), delay); })
        .def_prop_rw("quit_on_ctrl_c",
            [](const Context &c) { return st_quit_on_ctrl_c(c.ctx); },
            [](Context &c, bool enabled) { st_set_quit_on_ctrl_c(c.ctx, enabled); },
            "Quit on Ctrl+C by default. Set to False to route it as a shortcut.")
        .def("request_quit", [](Context &c) { st_request_quit(c.ctx); })
        .def("quit_requested", [](Context &c) { return st_quit_requested(c.ctx); })
        .def("stats", [](const Context &c) {
            StStats stats;
            if (!st_stats(c.ctx, &stats)) throw std::runtime_error("stats requires a completed frame");
            return stats;
        }, "Read completed frame counters. Frame arena capacity is in bytes.")
        .def("click_widget", [](const Context &c, uint64_t id) {
            StEvent events[2];
            if (auto message = st_click_widget(c.ctx, id, events)) throw nb::value_error(message);
            auto mouse = [](StEvent e) { return Event{e.kind, e.x, e.y}; };
            return std::tuple{mouse(events[0]), mouse(events[1])};
        }, "item_id"_a, "Return mouse down and up events at the visible center of a scoped widget ID.")
        .def("id_conflicts", &Context::conflicts)
        .def("get_item_id", [](Context &c) -> std::optional<uint64_t> {
            uint64_t id;
            if (st_get_item_id(c.ctx, &id)) return id;
            return std::nullopt;
        })
        .def("focused_id", [](Context &c) -> std::optional<uint64_t> {
            uint64_t id;
            if (st_focused_id(c.ctx, &id)) return id;
            return std::nullopt;
        })
        .def("text_width", [](Context &c, const TextLike &text) {
            Label label(text);
            if (label.styled) return st_styled_text_width(c.active(), label.styled.get());
            return st_text_width(c.active(), label.bytes());
        }, "text"_a, "Measure single-line text in terminal cells using the current frame's width method.")
        .def("available_rect", [](Context &c) { return st_available_rect(c.active()); })
        .def("clip_rect", [](Context &c, StRect area, bool replace) {
            c.active();
            return ClipScope{{c.frame, c.frame->generation, nullptr}, area,
                             replace ? ST_CLIP_REPLACE : ST_CLIP_INTERSECT};
        }, "area"_a, nb::kw_only(), "replace"_a = false, "Limit drawing and widget interaction.")
        .def("full_clip", [](Context &c) {
            c.active();
            return ClipScope{{c.frame, c.frame->generation, nullptr}, {}, ST_CLIP_FULL};
        })
        .def("draw_list", [](Context &c) {
            return DrawList{c.frame, c.frame->generation, st_draw_list(c.active())};
        }, "Borrow the current window's draw list for this frame.")
        .def("reserve", [](Context &c, int32_t width, int32_t height) {
            return st_reserve(c.active(), width, height);
        }, nb::kw_only(), "width"_a = 0, "height"_a = 1,
           "Advance layout without drawing or taking input. Defaults to one full-width row.")
        .def("last_item", [](Context &c) {
            return Item{c.frame, c.frame->generation, st_last_item(c.active())};
        }, "Capture the last target for this draw. Inactive targets yield an inert handle.")
        .def("invisible_button", [](Context &c, nb::str name, int32_t width, int32_t height, bool tab_stop) {
            auto value = st_invisible_button(c.active(), utf8(name), width, height, tab_stop);
            return Interaction{{c.frame, c.frame->generation, value.item}, value};
        }, "name"_a, nb::kw_only(), "width"_a = 0, "height"_a = 1, "tab_stop"_a = true,
           "Set tab_stop=False for a pointer target that leaves keyboard focus alone. "
           "clicked reports a pointer click and activated reports Enter or Space.")
        .def("content_rect", [](Context &c) { return st_content_rect(c.active()); })
        .def("window_rect", [](Context &c) { return st_window_rect(c.active()); })
        .def("cursor_screen_pos", [](Context &c) {
            auto p = st_cursor_screen_pos(c.active());
            return std::tuple{p.x, p.y};
        })
        .def("cursor_pos", [](Context &c) {
            auto p = st_cursor_pos(c.active());
            return std::tuple{p.x, p.y};
        })
        .def("set_cursor_pos", [](Context &c, int32_t x, int32_t y) {
            st_set_cursor_pos(c.active(), x, y);
        }, "x"_a, "y"_a)
        .def("copy_to_clipboard", [](Context &c, nb::str text) {
            c.check_clipboard(st_copy_to_clipboard(c.active(), utf8(text)));
        }, "text"_a, "Write immediately. Headless frames need a clipboard callable.")
        .def("_set_edit_binding", [](Context &c, nb::str action, const Shortcut *key) {
            if (!st_set_edit_binding(c.ctx, utf8(action), key ? key->key : 0))
                throw nb::value_error("unknown edit action");
        }, "action"_a, "key"_a.none())
        .def("open_popup_at", [](Context &c, nb::str name, Point pos) {
            st_open_popup_at(c.active(), utf8(name), {std::get<0>(pos), std::get<1>(pos)});
        }, "name"_a, "pos"_a)
        .def("item_mouse_press", [](Context &c) -> std::optional<Point> {
            StPoint p;
            if (st_item_mouse_press(c.active(), &p)) return Point{p.x, p.y};
            return std::nullopt;
        })
        .def("item_right_click", [](Context &c) -> std::optional<Point> {
            StPoint p;
            if (st_item_right_click(c.active(), &p)) return Point{p.x, p.y};
            return std::nullopt;
        })
        .def("item_context_request", [](Context &c) -> std::optional<Point> {
            StPoint p;
            if (st_item_context_request(c.active(), &p)) return Point{p.x, p.y};
            return std::nullopt;
        })
        .def("menu_item", [](Context &c, nb::str label) {
            return st_menu_item(c.active(), utf8(label));
        }, "label"_a)
        .def("separator", [](Context &c) { st_separator(c.active()); })
        .def("open_popup", [](Context &c, nb::str name) { st_open_popup(c.active(), utf8(name)); }, "name"_a)
        .def("is_popup_open", [](Context &c, nb::str name) {
            return st_is_popup_open(c.ctx, utf8(name));
        }, "name"_a)
        .def("_begin_popup_context_item", [](Context &c, int32_t width, int32_t height, bool border) {
            return st_begin_popup_context_item(c.active(), {nullptr, width, height, true, !border});
        }, "width"_a, "height"_a, "border"_a)
        .def("_begin_popup", [](Context &c, nb::str name, int32_t width, int32_t height,
                                bool title_bar, bool border) {
            return st_begin_popup(c.active(), utf8(name), {nullptr, width, height, !title_bar, !border});
        }, "name"_a, "width"_a, "height"_a, "title_bar"_a, "border"_a)
        .def("_begin_popup_modal", [](Context &c, nb::str name, const StRect *area, int32_t width,
                                      int32_t height, bool title_bar, bool border) {
            if (area && (height || width)) throw nb::value_error("size only applies without an explicit area");
            return st_begin_popup_modal(c.active(), utf8(name), {area, width, height, !title_bar, !border});
        }, "name"_a, "area"_a.none(), "width"_a, "height"_a, "title_bar"_a, "border"_a)
        .def("close_current_popup", [](Context &c) { st_close_current_popup(c.active()); })
        .def("_end_popup", [](Context &c) { st_end_popup(c.active()); })
        .def("_begin_child", [](Context &c, nb::str name, const StRect *area, int32_t width,
                                int32_t height, bool border, bool focusable, bool scroll_x,
                                bool scroll_y, nb::str bar_x, nb::str bar_y) {
            if (area && (height || width)) throw nb::value_error("size only applies without an explicit area");
            return st_begin_child(c.active(), utf8(name), {area, width, height, border, focusable,
                scroll_x, !scroll_y, scrollbar(bar_x), scrollbar(bar_y)});
        }, "name"_a, "area"_a.none(), "width"_a, "height"_a, "border"_a, "focusable"_a,
           "scroll_x"_a, "scroll_y"_a, "scrollbar_x"_a, "scrollbar_y"_a)
        .def("_end_child", [](Context &c) { st_end_child(c.active()); })
        .def("is_window_focused", [](Context &c) { return st_is_window_focused(c.active()); })
        .def("is_child_focused", [](Context &c, nb::str name) {
            return st_is_child_focused(c.active(), utf8(name));
        }, "name"_a)
        .def("focus_window", [](Context &c, nb::str name) {
            return st_focus_window(c.active(), utf8(name));
        }, "name"_a)
        .def("set_cursor_screen_pos", [](Context &c, int32_t x, int32_t y) {
            st_set_cursor_screen_pos(c.active(), x, y);
        }, "x"_a, "y"_a)
        .def("get_id", [](Context &c, nb::str key) { return st_get_id_str(c.ctx, utf8(key)); }, "key"_a)
        .def("get_id", [](Context &c, uint64_t key) { return st_get_id_int(c.ctx, key); }, "key"_a)
        .def("focus_next_item", [](Context &c, StCond when) {
            st_focus_next_item_when(c.active(), when);
        }, "when"_a = ST_ALWAYS)
        .def("focus_region", [](Context &c, nb::str name, StRect area) {
            return st_focus_region(c.active(), utf8(name), area);
        }, "name"_a, "area"_a)
        .def("line", [](Context &c, StRect area, size_t row, const TextLike &text,
                        const CellStyle *style, bool right) {
            line(st_draw_list(c.active()), area, row, text, style, right);
        }, "area"_a, "row"_a, "text"_a, "style"_a = nb::none(), nb::kw_only(), "right"_a = false)
        .def("line_from_column", [](Context &c, StRect area, size_t row, const TextLike &text,
                             const CellStyle *style, size_t column) {
            return line_from_column(st_draw_list(c.active()), area, row, text, style, column);
        }, "area"_a, "row"_a, "text"_a, "style"_a = nb::none(), nb::kw_only(), "column"_a,
           "Start at the given display column (zero-based). Return true if more text remains to the right.")
        .def("split", [](Context &c, nb::str name, nb::str axis, const StRect *area,
                         int32_t height, std::optional<int32_t> initial, int32_t first,
                         int32_t second, nb::str resize) {
            std::string_view r = utf8(resize);
            if (area && height) throw nb::value_error("height only applies without an explicit area");
            StSplitResize policy;
            if (r == "equal") policy = ST_EQUAL;
            else if (r == "keep_first") policy = ST_KEEP_FIRST;
            else if (r == "keep_second") policy = ST_KEEP_SECOND;
            else throw nb::value_error("resize must be 'equal', 'keep_first' or 'keep_second'");
            auto s = st_split_ex(c.active(), utf8(name), split_axis(axis),
                                  area, height, initial ? &*initial : nullptr, first, second, policy);
            return std::tuple{s.first, s.second};
        }, "name"_a, nb::kw_only(), "axis"_a = "x", "area"_a = nb::none(), "height"_a = 0,
           "initial_cells"_a = nb::none(), "min_first"_a = 1, "min_second"_a = 1, "resize"_a = "equal")
        .def("move_divider", [](Context &c, nb::str axis, int32_t delta) {
            st_move_divider(c.active(), split_axis(axis), delta);
        }, "axis"_a, "delta"_a)
        .def("wheel", [](Context &c, StRect area) {
            return st_wheel(c.active(), area);
        }, "area"_a, "Consume a wheel step inside area. Positive lines scroll down. Return zero otherwise.")
        .def("scroll_wheel", [](Context &c, StRect area, size_t top, size_t max_top) {
            return st_scroll_wheel(c.active(), area, top, max_top);
        }, "area"_a, "top"_a, "max_top"_a,
           "Return the new top row. Leave the wheel step for a parent if the row did not change.")
        .def("_viewport", [](Context &c, StRect area, StViewport &state, size_t count, bool keyboard,
                             bool follow, nb::str mode, const StRect *wheel_area, bool to_end) {
            auto r = st_viewport_ex(c.active(), area, &state, count,
                                    {wheel_area, scrollbar(mode), keyboard, follow, to_end});
            return std::tuple{r.start, r.end, r.area};
        }, "area"_a, "state"_a, "count"_a, "keyboard"_a, "follow"_a, "scrollbar"_a,
           "wheel_area"_a.none(), "to_end"_a)
        .def("_list", &Context::list, "name"_a, "area"_a, "rows"_a, "selected"_a,
             "header"_a, "empty"_a, "reveal"_a, "navigate_from"_a)
        .def("text", [](Context &c, const TextLike &text) {
            Label label(text);
            if (label.styled) st_styled_text(c.active(), label.styled.get());
            else st_text(c.active(), label.bytes());
        }, "text"_a)
        .def("text_wrapped", [](Context &c, const TextLike &text) {
            Label label(text);
            if (label.styled) st_styled_text_wrapped(c.active(), label.styled.get());
            else st_text_wrapped(c.active(), label.bytes());
        }, "text"_a)
        .def("_begin_selectable_group", [](Context &c, const std::variant<nb::str, uint64_t> &id,
                                           bool selected, bool reveal) {
            auto key = std::get_if<nb::str>(&id);
            if (!st_begin_selectable_group(c.active(), key ? utf8(*key) : nullptr,
                                            key ? 0 : std::get<uint64_t>(id), selected, reveal))
                throw nb::value_error("selectable_group needs a focusable child and cannot be nested");
        }, "id"_a, "selected"_a, "reveal"_a)
        .def("_end_selectable_group", [](Context &c) {
            auto r = st_end_selectable_group(c.active());
            return std::make_tuple(r.rect, r.clicked, r.activated);
        })
        .def("same_line", [](Context &c) { st_same_line(c.active()); })
        .def("button", [](Context &c, const TextLike &text, const ControlId &id, const Shortcut *shortcut, bool tab_stop) {
            Label label(text);
            auto opts = control_options(id, shortcut, tab_stop);
            if (label.styled) return st_styled_button(c.active(), label.styled.get(), opts);
            return st_button_ex(c.active(), label.bytes(), opts);
        }, "label"_a, nb::kw_only(), "id"_a = nb::none(), "shortcut"_a = nb::none(), "tab_stop"_a = true,
           "Set tab_stop=False to keep clicks and the shortcut without taking keyboard focus.")
        .def("shortcut", [](Context &c, const Shortcut &key) {
            return st_shortcut(c.active(), key.key);
        }, "key"_a, "Bind in the current child or at the root of the active layer.")
        .def("global_shortcut", [](Context &c, const Shortcut &key) {
            return st_global_shortcut(c.active(), key.key);
        }, "key"_a, "Claim an unhandled key across child and popup boundaries.")
        .def("wrap_text", [](Context &c, nb::str text, int32_t width) {
            size_t count;
            auto rows = st_wrap_text(c.active(), utf8(text), width, &count);
            std::vector<nb::str> result;
            result.reserve(count);
            for (size_t i = 0; i < count; ++i)
                result.emplace_back(rows[i].data, rows[i].len);
            return result;
        }, "text"_a, "width"_a)
        .def("_input_text_multiline", [](Context &c, nb::str name, nb::str value, StRect area) {
            auto r = st_input_text_multiline(c.active(), utf8(name), utf8(value), area);
            return c.input_result(r);
        }, "name"_a, "value"_a, "area"_a)
        .def("_input_text", [](Context &c, nb::str label, nb::str value, int32_t width,
                               std::optional<size_t> limit, const StRect *area,
                               bool select_all_on_focus, bool select_all, const ControlId &id) {
            StInputOptions opts{control_id(id), area, limit ? &*limit : nullptr, width,
                                select_all_on_focus, select_all};
            auto result = st_input_text_ex(c.active(), utf8(label), utf8(value), opts);
            return c.input_result(result);
        }, "label"_a, "value"_a, "width"_a, "max_bytes"_a, "area"_a.none(),
           "select_all_on_focus"_a, "select_all"_a, "id"_a.none())
        .def("_checkbox", [](Context &c, const TextLike &text, bool value, const ControlId &id, const Shortcut *shortcut, bool tab_stop) {
            Label label(text);
            auto opts = control_options(id, shortcut, tab_stop);
            bool changed = label.styled ? st_styled_checkbox(c.active(), label.styled.get(), &value, opts)
                                        : st_checkbox_ex(c.active(), label.bytes(), &value, opts);
            return std::tuple{changed, value};
        }, "label"_a, "value"_a, "id"_a.none(), "shortcut"_a.none(), "tab_stop"_a)
        .def("push_id", [](Context &c, nb::str key) { st_push_id_str(c.active(), utf8(key)); }, "key"_a)
        .def("push_id", [](Context &c, uint64_t key) { st_push_id_int(c.active(), key); }, "key"_a)
        .def("pop_id", [](Context &c) { st_pop_id(c.active()); })
        .def("begin_disabled", [](Context &c, bool condition) { st_begin_disabled(c.active(), condition); }, "condition"_a = true)
        .def("end_disabled", [](Context &c) { st_end_disabled(c.active()); });

    nb::class_<Session>(m, "_Session")
        .def(nb::init<bool>(), "alternate_screen"_a = true)
        .def("begin", &Session::begin, "ctx"_a, "width"_a, "height"_a, "now_ns"_a, "input"_a)
        .def("end", &Session::end, "ctx"_a)
        .def("output", &Session::output, "reset"_a = false);
}
