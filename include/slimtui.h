#ifndef ST_SLIMTUI_H
#define ST_SLIMTUI_H
#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

/* Binding interface. Context and framebuffer are independently owned. */
typedef struct StContext StContext;
typedef struct StFramebuffer StFramebuffer;
/* One stroke = a Unicode scalar or named key ORed with modifier flags.
   Example: ST_MOD_CTRL | ST_MOD_SHIFT | 's'. */
typedef uint32_t StKey;
enum {
    ST_MOD_SHIFT = 1u << 24, ST_MOD_ALT = 1u << 25, ST_MOD_CTRL = 1u << 26,
    ST_MOD_SUPER = 1u << 27, ST_MOD_HYPER = 1u << 28, ST_MOD_META = 1u << 29,
    ST_SPACE = ' ', ST_ENTER = 0x110000, ST_ESCAPE, ST_TAB, ST_BACKSPACE,
    ST_DELETE, ST_INSERT, ST_PAGE_UP, ST_PAGE_DOWN, ST_UP, ST_DOWN,
    ST_HOME, ST_END, ST_LEFT, ST_RIGHT,
    ST_F1, ST_F2, ST_F3, ST_F4, ST_F5, ST_F6, ST_F7, ST_F8,
    ST_F9, ST_F10, ST_F11, ST_F12
};
typedef enum {
    ST_KEY, ST_TEXT, ST_PASTE, ST_MOUSE_DOWN, ST_MOUSE_UP, ST_MOUSE_DRAG, ST_WHEEL, ST_RIGHT_DOWN, ST_RIGHT_UP
} StEventKind;
typedef struct {
    StEventKind kind;
    int32_t x, y;
    const char *text;
    int32_t lines;
    StKey key;
} StEvent;
typedef struct { int32_t x, y, width, height; } StRect;
typedef struct { uint64_t id; StRect first, duplicate; } StConflict;

StContext *st_create(void);
void st_destroy(StContext *);
/* Returns NULL if either physical dimension is outside 0..65535. */
StFramebuffer *st_framebuffer_create(int32_t width, int32_t height);
void st_framebuffer_destroy(StFramebuffer *);
/* Returns an owned UTF-8 row, or NULL for an invalid index. */
char *st_row_text(const StFramebuffer *, int32_t row, size_t *len);
void st_free_text(char *bytes, size_t len);

/* Host-managed terminal. The host owns the fd, raw mode and event loop.
   Each session owns its parser, framebuffer and libvaxis render history. */
typedef struct StSession StSession;
StSession *st_session_create(void);
void st_session_destroy(StSession *);
const char *st_session_begin(StSession *, StContext *, int32_t width, int32_t height,
                              uint64_t now_ns, const char *input, size_t len);
const char *st_session_end(StSession *, StContext *);
/* Copy before the next session operation. Pass reset=true before teardown. */
const char *st_session_output(StSession *, bool reset, size_t *len);

/* Submit events once. The context copies them and borrows no framebuffer. */
bool st_begin_frame(StContext *, const StFramebuffer *, const StEvent *, size_t count, uint64_t now_ns);
bool st_in_frame(const StContext *);
void st_abort_frame(StContext *);
/* NULL on success, otherwise a static error message. */
const char *st_end_frame(StContext *, StFramebuffer *);
bool st_had_input(const StContext *);
bool st_has_pending_input(const StContext *);
bool st_frame_pending(const StContext *);
/* Monotonic nanoseconds, using the clock supplied to begin_frame. */
uint64_t st_now_ns(const StContext *);
bool st_next_wake(const StContext *, uint64_t *deadline_ns);
void st_wake_at(StContext *, uint64_t deadline_ns);
void st_wake_after(StContext *, uint64_t delay_ns);
/* Hosted frames only. Returns NULL on success or a static error message. */
const char *st_copy_to_clipboard(StContext *, const char *text);
void st_request_quit(StContext *);
bool st_quit_requested(const StContext *);
/* False if the current frame has no last item with an ID. Leaves *id unchanged. */
bool st_get_item_id(const StContext *, uint64_t *id);
bool st_focused_id(const StContext *, uint64_t *id);
bool st_conflict(const StContext *, size_t index, StConflict *out);

/* Call between begin and end. All strings are borrowed for one call. */
void st_text(StContext *, const char *text);
void st_same_line(StContext *);
bool st_button(StContext *, const char *label);
bool st_checkbox(StContext *, const char *label, bool *value);
/* Set at most one ID. An explicit ID makes the entire label literal.
   Zero-initialize for label-derived identity and no shortcut. */
typedef struct {
    const char *str_id;
    const uint64_t *int_id;
    StKey shortcut;
} StControlOptions;
bool st_button_ex(StContext *, const char *label, StControlOptions options);
bool st_checkbox_ex(StContext *, const char *label, bool *value, StControlOptions options);
/* Named shortcuts accept key events except Tab and Shift+Tab. */
bool st_shortcut(StContext *, StKey key);
/* Claim an unhandled key across child and popup boundaries. */
bool st_global_shortcut(StContext *, StKey key);
/* Result bytes are borrowed until the next begin_frame or context destruction. */
typedef struct {
    const char *value;
    size_t value_len;
    bool changed, submitted;
} StInputTextResult;
StInputTextResult st_input_text_multiline(StContext *, const char *name, const char *value, StRect);
typedef struct { const char *data; size_t len; } StLine;
/* Borrowed rows, valid until the next frame. */
const StLine *st_wrap_text(StContext *, const char *text, int32_t width, size_t *count);
StInputTextResult st_input_text(StContext *, const char *label, const char *value);
/* Keyboard and explicit focus changes select all by default. Pass false for
   select_all_on_focus to opt out. select_all requests selection on this draw. */
StInputTextResult st_input_text_ex(StContext *, const char *label, const char *value,
                                     int32_t width, const size_t *max_bytes,
                                     bool select_all_on_focus, bool select_all);
/* The first row includes the label and editable cells. */
StInputTextResult st_input_text_in(StContext *, const char *label, const char *value,
                                     StRect area, const size_t *max_bytes,
                                     bool select_all_on_focus, bool select_all);

typedef struct { StRect first, second; } StSplit;
typedef struct { size_t top, max_top; } StViewport;
typedef struct { size_t start, end; StRect area; } StRange;
/* Zero-initialized colors use terminal foreground and preserve existing background.
   ST_COLOR_DEFAULT explicitly restores the terminal color, including for bg. */
typedef enum { ST_COLOR_OMITTED, ST_COLOR_DEFAULT, ST_COLOR_INDEX, ST_COLOR_RGB } StColorKind;
typedef struct { StColorKind kind; uint8_t r, g, b; } StColor; /* r holds the palette index */
typedef struct {
    StColor fg, bg;
    bool bold, dim, italic, underline, strikethrough, reverse;
} StCellStyle;

/* Text owns a copy of the parts, independent of any context. Supply either
   nested or a UTF-8 string with optional attributes. Zero means inherit. */
typedef struct StText StText;
typedef enum { ST_INHERIT, ST_ON, ST_OFF } StAttribute;
typedef struct {
    StColor fg, bg;
    StAttribute bold, dim, italic, underline, strikethrough, reverse;
} StAttributes;
typedef struct {
    const char *text;
    const StText *nested;
    StAttributes attrs;
} StTextPart;
StText *st_text_create(const StTextPart *parts, size_t count);
StText *st_text_from_ansi(const char *raw);
/* Borrowed UTF-8 bytes valid until st_text_destroy. Use len, no NUL terminator. */
const char *st_text_plain(const StText *, size_t *len);
void st_text_destroy(StText *);
void st_styled_text(StContext *, const StText *);
void st_text_wrapped(StContext *, const char *);
void st_styled_text_wrapped(StContext *, const StText *);
/* Pair a successful begin inside a focusable child with one end. */
typedef struct { StRect rect; bool clicked, activated; } StSelectableResult;
bool st_begin_selectable_group(StContext *, const char *str_id, uint64_t int_id, bool selected, bool reveal);
StSelectableResult st_end_selectable_group(StContext *);
size_t st_styled_text_width(StContext *, const StText *);
bool st_styled_button(StContext *, const StText *, StControlOptions);
bool st_styled_checkbox(StContext *, const StText *, bool *value, StControlOptions);

/* Borrowed through the current draw. The context must outlive the handle. */
typedef struct { StContext *ctx; uint64_t generation; size_t index; } StItem;
StItem st_last_item(StContext *);
bool st_item_shortcut(StItem, StKey key);
typedef struct {
    StItem item;
    StRect rect;
    bool focused, hovered, pressed, held, dragged, released, clicked, activated;
    int32_t mouse_x, mouse_y;
} StInteraction;
StRect st_reserve(StContext *, int32_t width, int32_t height);
StInteraction st_invisible_button(StContext *, const char *name, int32_t width, int32_t height);
StRect st_available_rect(const StContext *);

/* Borrowed until frame end or abort. Drawing uses the list's current clip. */
typedef struct StDrawList StDrawList;
typedef enum { ST_SINGLE, ST_DOUBLE, ST_ROUNDED, ST_HEAVY, ST_ASCII } StBoxStyle;

enum {
    ST_OVERRIDE_FG = 1, ST_OVERRIDE_BG = 2, ST_OVERRIDE_BOLD = 4,
    ST_OVERRIDE_DIM = 8, ST_OVERRIDE_ITALIC = 16, ST_OVERRIDE_UNDERLINE = 32,
    ST_OVERRIDE_STRIKETHROUGH = 64, ST_OVERRIDE_REVERSE = 128
};
typedef struct {
    StCellStyle list_header;
    StCellStyle list_focused;
    StCellStyle list_selected;
    StCellStyle window_border;
    StCellStyle window_background;
    StCellStyle window_title;
    StCellStyle scrollbar_track;
    StCellStyle scrollbar_thumb;
    StCellStyle divider;
    StCellStyle button;
    StCellStyle button_focused;
    StCellStyle button_active;
    StCellStyle button_disabled;
    StCellStyle checkbox;
    StCellStyle checkbox_focused;
    StCellStyle checkbox_active;
    StCellStyle checkbox_disabled;
    StCellStyle input;
    StCellStyle input_focused;
    StCellStyle input_caret;
    StCellStyle input_selection;
    StCellStyle input_disabled;
    StCellStyle text;
    StBoxStyle window_box, divider_box;
    uint8_t list_selected_overrides;
} StStyle;
/* Styles are copied by value. Changes affect subsequently submitted widgets. */
void st_default_style(StStyle *);
void st_get_style(const StContext *, StStyle *);
void st_set_style(StContext *, const StStyle *);

StDrawList *st_draw_list(StContext *);
/* Screen coordinates. Context clips also restrict interaction. Pop in reverse order. */
typedef enum { ST_CLIP_INTERSECT, ST_CLIP_REPLACE, ST_CLIP_FULL } StClipMode;
void st_push_clip_rect(StContext *, StRect, StClipMode);
void st_pop_clip_rect(StContext *);
void st_draw_push_clip_rect(StDrawList *, StRect, StClipMode);
void st_draw_pop_clip_rect(StDrawList *);
void st_draw_text(StDrawList *, int32_t x, int32_t y, const char *, StCellStyle);
void st_draw_line(StDrawList *, StRect, size_t row, const char *, StCellStyle, bool right);
void st_draw_styled_text(StDrawList *, int32_t x, int32_t y, const StText *, StCellStyle);
void st_draw_styled_line(StDrawList *, StRect, size_t row, const StText *, StCellStyle, bool right);
/* Skip column display cells and report whether more text remains on the right. */
bool st_draw_line_from_column(StDrawList *, StRect, size_t row, const char *, StCellStyle, size_t column);
bool st_draw_styled_line_from_column(StDrawList *, StRect, size_t row, const StText *, StCellStyle, size_t column);
/* Edit previously painted cells. Omitted colors and inherited flags stay unchanged. */
void st_draw_apply_style(StDrawList *, StRect, StAttributes);
void st_draw_clear_rect(StDrawList *, StRect, StColor bg);
void st_draw_fill_rect(StDrawList *, StRect, const char *glyph, StCellStyle);
void st_draw_rect(StDrawList *, StRect, StBoxStyle, StCellStyle);
void st_draw_hline(StDrawList *, int32_t x, int32_t y, int32_t length, StBoxStyle, StCellStyle);
void st_draw_vline(StDrawList *, int32_t x, int32_t y, int32_t length, StBoxStyle, StCellStyle);
/* The grapheme is borrowed until the next framebuffer write or destruction. */
typedef struct {
    const char *text;
    size_t len;
    uint8_t width;
    StCellStyle style;
} StCell;
bool st_framebuffer_cell(const StFramebuffer *, int32_t x, int32_t y, StCell *out);
typedef struct {
    uint64_t frame_number;
    size_t interactive_items, draw_commands, id_conflicts, frame_arena_capacity;
    size_t child_states, split_states, focus_once_ids, queued_events;
} StStats;
/* Both queries require a successful end_frame since the most recent begin_frame. */
bool st_stats(const StContext *, StStats *out);
/* Returns NULL on success or a static error message. */
const char *st_click_widget(const StContext *, uint64_t id, StEvent out[2]);

/* A non-NULL string ID takes precedence over the integer ID. */
/* When styled is non-NULL it supplies the label in place of text. */
typedef struct {
    const char *str_id;
    uint64_t int_id;
    const char *text;
    const StText *styled;
    const StCellStyle *style;  /* NULL uses the context text style. */
} StListRow;
typedef struct { int32_t x, y; } StPoint;
typedef struct {
    size_t selected, top;
    bool has_selected, submitted, has_context_request;
    size_t context_index;
    StPoint context_pos;
} StListResult;

typedef struct {
    const char *header, *empty;
    bool reveal;
    const uint64_t *navigate_from;
} StListOptions;
StRect st_rect_inset_rows(StRect, int32_t top, int32_t bottom);
StRect st_rect_inset_columns(StRect, int32_t left, int32_t right);
StRect st_rect_sub_rect(StRect, int32_t x, int32_t y, int32_t width, int32_t height);
/* Positive counts select from the top/left, negative from the bottom/right.
   Zero selects an empty slice. Results are clipped to the input rectangle. */
StRect st_rect_take_rows(StRect, int32_t count);
StRect st_rect_take_columns(StRect, int32_t count);
StRect st_rect_last_row(StRect);
StSplit st_rect_split_at_column(StRect, size_t offset);
StRect st_rect_intersect(StRect, StRect other);
bool st_rect_contains(StRect, int32_t x, int32_t y);
/* Single-line width in terminal cells, saturated at INT32_MAX. */
size_t st_text_width(StContext *, const char *text);
StRect st_content_rect(const StContext *);
/* Zero dimensions fill the screen. Only a true result requires st_end_popup. */
typedef struct {
    int32_t width, height;
    bool no_title_bar, no_border;
} StPopupOptions;
void st_open_popup(StContext *, const char *name);
void st_open_popup_at(StContext *, const char *name, StPoint anchor);
bool st_mouse_press_for(StItem, StPoint *out);
bool st_right_click_for(StItem, StPoint *out);
bool st_context_request_for(StItem, StPoint *out);
bool st_item_mouse_press(const StContext *, StPoint *out);
bool st_item_right_click(const StContext *, StPoint *out);
bool st_item_context_request(StContext *, StPoint *out);
bool st_begin_popup(StContext *, const char *name, StPopupOptions);
bool st_begin_popup_context_item(StContext *, StPopupOptions);
bool st_menu_item(StContext *, const char *label);
void st_separator(StContext *);
bool st_is_popup_open(const StContext *, const char *name);
bool st_begin_popup_modal(StContext *, const char *name, StPopupOptions);
void st_close_current_popup(StContext *);
void st_end_popup(StContext *);

typedef enum { ST_SCROLLBAR_AUTO, ST_SCROLLBAR_ALWAYS, ST_SCROLLBAR_NEVER } StScrollbar;
typedef struct {
    const StRect *area;
    int32_t width, height;
    bool border, focusable, scroll_x, no_scroll_y;
    StScrollbar scrollbar_x, scrollbar_y;
} StChildOptions;
/* Zero-initialize for defaults. Only a true result requires st_end_child. */
bool st_begin_child(StContext *, const char *name, StChildOptions);
void st_end_child(StContext *);
bool st_is_window_focused(StContext *);
bool st_is_child_focused(StContext *, const char *name);
bool st_focus_window(StContext *, const char *name);
StRect st_window_rect(const StContext *);
StPoint st_cursor_pos(const StContext *);
StPoint st_cursor_screen_pos(const StContext *);
void st_set_cursor_pos(StContext *, int32_t x, int32_t y);
void st_set_cursor_screen_pos(StContext *, int32_t x, int32_t y);
uint64_t st_get_id_str(const StContext *, const char *key);
uint64_t st_get_id_int(const StContext *, uint64_t key);
typedef enum { ST_ALWAYS, ST_ONCE, ST_APPEARING } StCond;
void st_focus_next_item(StContext *);
void st_focus_next_item_when(StContext *, StCond);
bool st_focus_region(StContext *, const char *name, StRect);
void st_line(StContext *, StRect, size_t row, const char *text, StCellStyle, bool right);
StSplit st_split(StContext *, const char *name, int32_t height, int32_t initial_cells,
                   int32_t min_first, int32_t min_second);
typedef enum { ST_AXIS_X, ST_AXIS_Y } StAxis;
typedef enum { ST_EQUAL, ST_KEEP_FIRST, ST_KEEP_SECOND } StSplitResize;
/* NULL area reserves space in flow. NULL initial_cells centers the divider. */
StSplit st_split_ex(StContext *, const char *name, StAxis, const StRect *area,
                      int32_t height, const int32_t *initial_cells, int32_t min_first,
                      int32_t min_second, StSplitResize);
void st_move_divider(StContext *, StAxis, int32_t delta);
void st_viewport_discard(StViewport *, size_t count);
StRange st_viewport_ex(StContext *, StRect, StViewport *, size_t count, bool keyboard, bool follow, StScrollbar scrollbar);
StRange st_viewport(StContext *, StRect, StViewport *, size_t count, bool keyboard);
StListResult st_list(StContext *, const char *name, StRect, const StListRow *, size_t count,
                       const size_t *selected, StListOptions);

void st_push_id_str(StContext *, const char *key);
void st_push_id_int(StContext *, uint64_t key);
void st_pop_id(StContext *);
void st_begin_disabled(StContext *, bool condition);
void st_end_disabled(StContext *);

#ifdef __cplusplus
}
#endif
#endif
