// flash: decode and encode the mouse's button program. Mirrors FlashProgram.swift; both are checked against the same
// factory image (flash_test.c, flash_test.swift).
// shortcut: the encoder exists twice (C and Swift); switch the app to this file if the two ever need to diverge.
#include "flash.h"
#include <stdio.h>
#include <string.h>
#include <strings.h>

#define MACRO_START 0xF0
#define DPI_TABLE 0x41
// Mode 0 is the one in use; edits go to all 5 so a mode switch changes nothing.
static const int mode_tables[5] = {0x50, 0x70, 0x90, 0xB0, 0xD0};

static const unsigned short triple_macro[] = {0x2501, 0x2840, 0x2401, 0x2840, 0x2501, 0x2840, 0x2401, 0x2840,
                                              0x2501, 0x2840, 0x2401, 0x280A, 0x2BFD};
static const unsigned short double_macro[] = {0x2501, 0x2840, 0x2401, 0x2840, 0x2501, 0x2840, 0x2401, 0x280A, 0x2BFD};
#define LEN(a) ((int)(sizeof a / sizeof *a))

// Length of the macro at addr (ending in 2bfd or 2bff), or 0.
static int macro_len(const unsigned short *img, int addr) {
    if (addr < MACRO_START) return 0;
    for (int i = addr; i < FG_SCRIPT_WORDS && i < addr + 40; i++)
        if (img[i] == 0x2BFD || img[i] == 0x2BFF) return i - addr + 1;
    return 0;
}

// Shortcut macro: press modifiers, press key, 16 ms, release key, release modifiers, end.
static int key_macro(int usage, int mods, unsigned short *out) {
    int n = 0;
    for (int i = 0; i < 8; i++) if (mods & 1 << i) out[n++] = 0x2100 | (0xE0 + i);
    out[n++] = 0x2100 | usage, out[n++] = 0x2840, out[n++] = 0x2000 | usage;
    for (int i = 7; i >= 0; i--) if (mods & 1 << i) out[n++] = 0x2000 | (0xE0 + i);
    out[n++] = 0x280A, out[n++] = 0x2BFD;
    return n;
}

static int same(const unsigned short *a, int na, const unsigned short *b, int nb) {
    return na == nb && !memcmp(a, b, na * sizeof *a);
}

static fg_action decode(unsigned short p, unsigned short r, const unsigned short *img) {
    if (p >> 8 == 0x25 && r == (0x2400 | (p & 0xFF))) return (fg_action){FG_BUTTON, p & 0xFF, 0};
    if (p == 0x2BF6) return (fg_action){FG_DPI_CYCLE, 0, 0};
    if (p >> 8 == 0x21 && r == (0x2000 | (p & 0xFF))) return (fg_action){FG_KEY, p & 0xFF, 0};
    if (p >= 0x3400 && p <= 0x37FF && r == p - 0x400) return (fg_action){FG_MEDIA, p - 0x3400, 0};
    int n;
    if ((p & 0xE000) == 0xE000 && p != 0xFFFF && (n = macro_len(img, p & 0x1FFF))) {
        const unsigned short *m = img + (p & 0x1FFF);
        if (same(m, n, triple_macro, LEN(triple_macro))) return (fg_action){FG_TRIPLE, 0, 0};
        if (same(m, n, double_macro, LEN(double_macro))) return (fg_action){FG_DOUBLE, 0, 0};
        int usage = -1, mods = 0;
        for (int i = 0; i < n; i++) {
            if (m[i] >> 8 != 0x21) continue;
            if ((m[i] & 0xFF) >= 0xE0) mods |= 1 << (m[i] & 7);
            else if (usage < 0) usage = m[i] & 0xFF;
        }
        unsigned short k[24];
        if (usage >= 0 && same(m, n, k, key_macro(usage, mods, k))) return (fg_action){FG_KEY, usage, mods};
    }
    return (fg_action){FG_RAW, p, r};
}

void fg_program_decode(fg_program *p, const unsigned short *img) {
    memcpy(p->image, img, sizeof p->image);
    for (int s = 1; s < FG_SLOTS; s++) p->act[s] = decode(img[mode_tables[0] + 2 * s], img[mode_tables[0] + 2 * s + 1], img);
    for (int i = 0; i < 6; i++) p->dpi[i] = ((img[DPI_TABLE + i] & 0xFF) * 90 + 50) / 100 * 100;  // 18 x 90 = 1620 -> 1600
}

static int eq(fg_action x, fg_action y) { return x.kind == y.kind && x.a == y.a && x.b == y.b; }

int fg_program_encode(const fg_program *p, unsigned short *out, char *err, int errlen) {
    memcpy(out, p->image, sizeof p->image);
    for (int i = 0; i < 6; i++) {
        int v = (p->dpi[i] * 2 + 90) / 180;  // round(dpi / 90)
        v = v < 1 ? 1 : v > 40 ? 40 : v;
        out[DPI_TABLE + i] = v << 8 | v;
    }
    fg_program orig;
    fg_program_decode(&orig, p->image);
    int changed = 0;
    for (int s = 1; s < FG_SLOTS; s++) changed |= !eq(p->act[s], orig.act[s]);
    if (!changed) return 1;

    // Every macro reference must come from the mode tables rewritten here; otherwise clearing the macro area breaks it.
    for (int i = 0; i < MACRO_START; i++) {
        int ours = 0;
        for (int t = 0; t < 5; t++) ours |= i >= mode_tables[t] + 2 && i < mode_tables[t] + 2 * FG_SLOTS && (i - mode_tables[t]) % 2 == 0;
        if ((out[i] & 0xE000) == 0xE000 && out[i] != 0xFFFF && !ours) {
            snprintf(err, errlen, "word %02x (%04x) also uses a macro; not changing buttons", i, out[i]);
            return 0;
        }
    }
    for (int i = MACRO_START; i < FG_SCRIPT_WORDS; i++) out[i] = 0xFFFF;
    int next = MACRO_START, starts[FG_SLOTS], nplaced = 0;
    for (int s = 1; s < FG_SLOTS; s++) {
        fg_action a = p->act[s];
        unsigned short press = 0, release = 0x2BFE, buf[24];
        const unsigned short *m = NULL;
        int n = 0;
        switch (a.kind) {
        case FG_BUTTON: press = 0x2500 | a.a, release = 0x2400 | a.a; break;
        case FG_DPI_CYCLE: press = 0x2BF6; break;
        case FG_DOUBLE: m = double_macro, n = LEN(double_macro); break;
        case FG_TRIPLE: m = triple_macro, n = LEN(triple_macro); break;
        case FG_KEY:
            if (!a.b) { press = 0x2100 | a.a, release = 0x2000 | a.a; break; }  // a single key can be held
            n = key_macro(a.a, a.b, buf), m = buf;
            break;
        case FG_MEDIA: press = 0x3400 + a.a, release = 0x3000 + a.a; break;
        case FG_RAW:
            press = a.a, release = a.b;
            if ((a.a & 0xE000) == 0xE000 && a.a != 0xFFFF && (n = macro_len(p->image, a.a & 0x1FFF))) m = p->image + (a.a & 0x1FFF);
            break;
        }
        if (m) {
            int at = -1;  // reuse an identical macro already placed (whole macros only, as the app does)
            for (int i = 0; i < nplaced && at < 0; i++)
                if (same(out + starts[i], macro_len(out, starts[i]), m, n)) at = starts[i];
            if (at < 0) {
                if (next + n > FG_SCRIPT_WORDS) { snprintf(err, errlen, "macros don't fit in the button program"); return 0; }
                memcpy(out + next, m, n * sizeof *m);
                at = starts[nplaced++] = next, next += n;
            }
            press = 0xE000 | at;
        }
        for (int t = 0; t < 5; t++) out[mode_tables[t] + 2 * s] = press, out[mode_tables[t] + 2 * s + 1] = release;
    }
    return 1;
}

// --- text forms ---

static const char *slot_names[FG_SLOTS] = {"left", "right", "middle", "forward", "back", "dpi", "special"};

const char *fg_slot_name(int slot) { return slot > 0 && slot < FG_SLOTS ? slot_names[slot] : "?"; }

int fg_slot_parse(const char *s) {
    for (int i = 1; i < FG_SLOTS; i++) if (!strcasecmp(s, slot_names[i])) return i;
    return -1;
}

static const struct { const char *name; unsigned short mask; } buttons[] = {
    {"left", 0x01}, {"right", 0x02}, {"middle", 0x04}, {"back", 0x08}, {"forward", 0x10},
    {"button6", 0x20}, {"button7", 0x40}, {"button8", 0x80},
};
static const struct { const char *name; unsigned short usage; } media[] = {
    {"play-pause", 0xCD}, {"next", 0xB5}, {"previous", 0xB6}, {"mute", 0xE2}, {"volume-up", 0xE9}, {"volume-down", 0xEA},
};
// HID keyboard usages by name; letters, digits and F-keys are computed.
static const struct { const char *name; unsigned char usage; } keys[] = {
    {"enter", 0x28}, {"return", 0x28}, {"esc", 0x29}, {"escape", 0x29}, {"backspace", 0x2A}, {"tab", 0x2B},
    {"space", 0x2C}, {"minus", 0x2D}, {"equal", 0x2E}, {"leftbracket", 0x2F}, {"rightbracket", 0x30},
    {"backslash", 0x31}, {"semicolon", 0x33}, {"quote", 0x34}, {"grave", 0x35}, {"comma", 0x36}, {"period", 0x37},
    {"slash", 0x38}, {"capslock", 0x39}, {"printscreen", 0x46}, {"scrolllock", 0x47}, {"pause", 0x48},
    {"insert", 0x49}, {"home", 0x4A}, {"pageup", 0x4B}, {"delete", 0x4C}, {"end", 0x4D}, {"pagedown", 0x4E},
    {"right", 0x4F}, {"left", 0x50}, {"down", 0x51}, {"up", 0x52}, {"menu", 0x65},
};
static const struct { const char *name; int bit; } mods[] = {
    {"ctrl", 1}, {"control", 1}, {"shift", 2}, {"alt", 4}, {"opt", 4}, {"option", 4},
    {"cmd", 8}, {"command", 8}, {"super", 8}, {"win", 8}, {"meta", 8},
};

static int key_parse(const char *s) {
    if (strlen(s) == 1 && s[0] >= 'a' && s[0] <= 'z') return 0x04 + s[0] - 'a';
    if (strlen(s) == 1 && s[0] >= 'A' && s[0] <= 'Z') return 0x04 + s[0] - 'A';
    if (strlen(s) == 1 && s[0] >= '1' && s[0] <= '9') return 0x1E + s[0] - '1';
    if (!strcmp(s, "0")) return 0x27;
    int f;
    char tail;
    if ((s[0] == 'f' || s[0] == 'F') && sscanf(s + 1, "%d%c", &f, &tail) == 1) {
        if (f >= 1 && f <= 12) return 0x3A + f - 1;
        if (f >= 13 && f <= 24) return 0x68 + f - 13;
    }
    for (int i = 0; i < LEN(keys); i++) if (!strcasecmp(s, keys[i].name)) return keys[i].usage;
    return -1;
}

static void key_format(int usage, char *buf, int len) {
    if (usage >= 0x04 && usage <= 0x1D) snprintf(buf, len, "%c", 'a' + usage - 0x04);
    else if (usage >= 0x1E && usage <= 0x26) snprintf(buf, len, "%d", usage - 0x1D);
    else if (usage == 0x27) snprintf(buf, len, "0");
    else if (usage >= 0x3A && usage <= 0x45) snprintf(buf, len, "f%d", usage - 0x39);
    else if (usage >= 0x68 && usage <= 0x73) snprintf(buf, len, "f%d", usage - 0x68 + 13);
    else {
        snprintf(buf, len, "0x%02x", usage);
        for (int i = 0; i < LEN(keys); i++) if (keys[i].usage == usage) { snprintf(buf, len, "%s", keys[i].name); break; }
    }
}

void fg_action_format(fg_action a, char *buf, int len) {
    switch (a.kind) {
    case FG_BUTTON:
        snprintf(buf, len, "button mask 0x%02x", a.a);
        for (int i = 0; i < LEN(buttons); i++) if (buttons[i].mask == a.a) snprintf(buf, len, "%s", buttons[i].name);
        return;
    case FG_DOUBLE: snprintf(buf, len, "double-click"); return;
    case FG_TRIPLE: snprintf(buf, len, "triple-click"); return;
    case FG_DPI_CYCLE: snprintf(buf, len, "dpi-cycle"); return;
    case FG_MEDIA:
        snprintf(buf, len, "media:0x%02x", a.a);
        for (int i = 0; i < LEN(media); i++) if (media[i].usage == a.a) snprintf(buf, len, "media:%s", media[i].name);
        return;
    case FG_KEY: {
        char k[16];
        key_format(a.a, k, sizeof k);
        snprintf(buf, len, "key:%s%s%s%s%s", a.b & 1 ? "ctrl+" : "", a.b & 2 ? "shift+" : "", a.b & 4 ? "alt+" : "",
                 a.b & 8 ? "cmd+" : "", k);
        return;
    }
    case FG_RAW: snprintf(buf, len, "unknown (%04x/%04x)", a.a, a.b); return;
    }
}

int fg_action_parse(const char *s, fg_action *out) {
    for (int i = 0; i < LEN(buttons); i++)
        if (!strcasecmp(s, buttons[i].name)) { *out = (fg_action){FG_BUTTON, buttons[i].mask, 0}; return 1; }
    if (!strcasecmp(s, "double-click")) { *out = (fg_action){FG_DOUBLE, 0, 0}; return 1; }
    if (!strcasecmp(s, "triple-click")) { *out = (fg_action){FG_TRIPLE, 0, 0}; return 1; }
    if (!strcasecmp(s, "dpi-cycle")) { *out = (fg_action){FG_DPI_CYCLE, 0, 0}; return 1; }
    if (!strncasecmp(s, "media:", 6)) {
        for (int i = 0; i < LEN(media); i++)
            if (!strcasecmp(s + 6, media[i].name)) { *out = (fg_action){FG_MEDIA, media[i].usage, 0}; return 1; }
        return 0;
    }
    if (strncasecmp(s, "key:", 4)) return 0;
    char spec[64];
    snprintf(spec, sizeof spec, "%s", s + 4);
    int bits = 0, usage = -1;
    for (char *part = strtok(spec, "+"); part; part = strtok(NULL, "+")) {
        int m = 0;
        for (int i = 0; i < LEN(mods); i++) if (!strcasecmp(part, mods[i].name)) m = mods[i].bit;
        if (m) bits |= m;
        else if (usage >= 0 || (usage = key_parse(part)) < 0) return 0;  // one key, and it must be known
    }
    if (usage < 0) return 0;
    *out = (fg_action){FG_KEY, usage, bits};
    return 1;
}
