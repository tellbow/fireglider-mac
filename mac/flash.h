// flash: decode and encode the mouse's button program. C twin of FlashProgram.swift (the app); see PROTOCOL.md.
#pragma once
#include "fg.h"

// Physical buttons by slot in the mode tables. Slot 0 (left) is never changed.
enum { FG_SLOT_RIGHT = 1, FG_SLOT_MIDDLE, FG_SLOT_FORWARD, FG_SLOT_BACK, FG_SLOT_DPI, FG_SLOT_SPECIAL, FG_SLOTS };

typedef enum { FG_RAW, FG_BUTTON, FG_DOUBLE, FG_TRIPLE, FG_DPI_CYCLE, FG_KEY, FG_MEDIA } fg_kind;

typedef struct {
    fg_kind kind;
    unsigned short a, b;  // BUTTON: a = mask; KEY: a = HID usage, b = modifier bits (1 ctrl, 2 shift, 4 alt, 8 gui);
                          // MEDIA: a = consumer usage; RAW: a, b = press and release words, kept as they are
} fg_action;

typedef struct {
    unsigned short image[FG_SCRIPT_WORDS];  // as read from the mouse
    fg_action act[FG_SLOTS];                // slots 1-6
    int dpi[6];                             // nominal DPI per level
} fg_program;

void fg_program_decode(fg_program *p, const unsigned short *img);
// Builds the image to write. Returns 1, or 0 with a reason in err.
int fg_program_encode(const fg_program *p, unsigned short *out, char *err, int errlen);

// Text forms, shared by the CLI: slot names ("right", "back", ...), actions ("back", "key:ctrl+c", "media:mute", ...).
const char *fg_slot_name(int slot);
int fg_slot_parse(const char *s);  // -1 if unknown
void fg_action_format(fg_action a, char *buf, int len);
int fg_action_parse(const char *s, fg_action *out);  // 1 on success
