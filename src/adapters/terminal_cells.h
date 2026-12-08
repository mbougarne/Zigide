#ifndef ZIGIDE_TERMINAL_CELLS_H
#define ZIGIDE_TERMINAL_CELLS_H

#include <vterm.h>

typedef struct {
    uint32_t chars[VTERM_MAX_CHARS_PER_CELL];
    uint32_t foreground, background;
    uint8_t width, rendition;
} ZigideTerminalCell;

size_t zigide_vterm_cell_size(void);
int zigide_vterm_property_number(VTermProp property, const VTermValue *value);
void zigide_vterm_cell(VTermScreen *screen, const void *history, int row, int col, ZigideTerminalCell *out);
void zigide_vterm_restore_line(void *destination, int cols, const void *source, int source_cols);

#endif
