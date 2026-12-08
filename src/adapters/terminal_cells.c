#include "terminal_cells.h"
#include <string.h>

/* The public libvterm cell contains C bitfields. Keep its layout in C. */
size_t zigide_vterm_cell_size(void) {
    return sizeof(VTermScreenCell);
}

int zigide_vterm_property_number(VTermProp property, const VTermValue *value) {
    return property == VTERM_PROP_CURSORVISIBLE ? value->boolean : value->number;
}

static uint32_t color(VTermScreen *screen, VTermColor value, uint8_t default_flag) {
    if (value.type & default_flag) return UINT32_MAX;
    vterm_screen_convert_color_to_rgb(screen, &value);
    return ((uint32_t)value.rgb.red << 16) | ((uint32_t)value.rgb.green << 8) | value.rgb.blue;
}

void zigide_vterm_cell(VTermScreen *screen, const void *history, int row, int col, ZigideTerminalCell *out) {
    VTermScreenCell cell = {0};
    if (history) {
        cell = ((const VTermScreenCell *)history)[col];
    } else {
        vterm_screen_get_cell(screen, (VTermPos){row, col}, &cell);
    }
    memcpy(out->chars, cell.chars, sizeof(out->chars));
    out->width = cell.width;
    out->rendition = (cell.attrs.bold ? 1 : 0) | (cell.attrs.italic ? 2 : 0) |
        (cell.attrs.underline ? 4 : 0) | (cell.attrs.strike ? 8 : 0);
    out->foreground = color(screen, cell.fg, VTERM_COLOR_DEFAULT_FG);
    out->background = color(screen, cell.bg, VTERM_COLOR_DEFAULT_BG);
    if (cell.attrs.reverse) {
        uint32_t fg = out->foreground;
        out->foreground = out->background == UINT32_MAX ? UINT32_MAX - 1 : out->background;
        out->background = fg == UINT32_MAX ? UINT32_MAX - 1 : fg;
    }
    if (cell.attrs.conceal) out->foreground = out->background == UINT32_MAX ? UINT32_MAX - 1 : out->background;
}

void zigide_vterm_restore_line(void *destination, int cols, const void *source, int source_cols) {
    VTermScreenCell *cells = destination;
    int count = cols < source_cols ? cols : source_cols;
    memcpy(cells, source, (size_t)count * sizeof(*cells));
    if (count && count < source_cols && cells[count - 1].width > 1) --count;
    for (int i = count; i < cols; ++i) {
        cells[i] = (VTermScreenCell){.width = 1};
        cells[i].fg.type = VTERM_COLOR_DEFAULT_FG;
        cells[i].bg.type = VTERM_COLOR_DEFAULT_BG;
    }
}
