// Self-check for flash.c against the saved factory image; same cases as flash_test.swift. Run by build.sh and make.
#include "flash.h"
#include <assert.h>
#include <stdio.h>
#include <string.h>

static fg_action act(const char *s) {
    fg_action a;
    int ok = fg_action_parse(s, &a);
    assert(ok);
    return a;
}

int main(int argc, char **argv) {
    unsigned short original[FG_SCRIPT_WORDS], img[FG_SCRIPT_WORDS];
    FILE *f = fopen(argc > 1 ? argv[1] : "backup/script-1d00-original.bin", "rb");
    assert(f && fread(original, 2, FG_SCRIPT_WORDS, f) == FG_SCRIPT_WORDS);
    fclose(f);
    char err[128];
    fg_program p;
    fg_program_decode(&p, original);

    assert(p.act[FG_SLOT_RIGHT].kind == FG_BUTTON && p.act[FG_SLOT_RIGHT].a == 0x02);
    assert(p.act[FG_SLOT_FORWARD].a == 0x10 && p.act[FG_SLOT_BACK].a == 0x08);
    assert(p.act[FG_SLOT_DPI].kind == FG_DPI_CYCLE);
    assert(p.act[FG_SLOT_SPECIAL].kind == FG_RAW && p.act[FG_SLOT_SPECIAL].a == 0x2302);  // factory mode 0
    int dpi[6] = {600, 800, 1200, 1600, 2000, 3600};
    assert(!memcmp(p.dpi, dpi, sizeof dpi));
    assert(fg_program_encode(&p, img, err, sizeof err) && !memcmp(img, original, sizeof img));  // byte for byte

    // Any button change lays the macros out again and writes all 5 mode tables.
    fg_program q = p;
    q.act[FG_SLOT_SPECIAL] = act("triple-click");
    assert(fg_program_encode(&q, img, err, sizeof err));
    unsigned short triple[] = {0x2501, 0x2840, 0x2401, 0x2840, 0x2501, 0x2840, 0x2401, 0x2840, 0x2501, 0x2840, 0x2401, 0x280A, 0x2BFD};
    assert(!memcmp(img + 0xF0, triple, sizeof triple));
    for (int t = 0x50; t <= 0xD0; t += 0x20) assert(img[t + 12] == 0xE0F0 && img[t + 2] == 0x2502);

    // ⌘C on the special button, Volume up on the DPI button, F13 (holdable) on Forward, level 1 at 400 DPI.
    fg_program s = p;
    s.act[FG_SLOT_SPECIAL] = act("key:cmd+c");
    s.act[FG_SLOT_DPI] = act("media:volume-up");
    s.act[FG_SLOT_FORWARD] = act("key:f13");
    s.dpi[0] = 400;
    assert(fg_program_encode(&s, img, err, sizeof err));
    unsigned short cmdc[] = {0x21E3, 0x2106, 0x2840, 0x2006, 0x20E3, 0x280A, 0x2BFD};
    assert(img[0x5C] == 0xE0F0 && img[0x5D] == 0x2BFE && img[0x7C] == 0xE0F0);
    assert(!memcmp(img + 0xF0, cmdc, sizeof cmdc));
    assert(img[0x5A] == 0x34E9 && img[0x5B] == 0x30E9 && img[0x56] == 0x2168 && img[0x57] == 0x2068);
    assert(img[0x41] == 0x0404);
    fg_program back;
    fg_program_decode(&back, img);
    for (int i = 1; i < FG_SLOTS; i++) assert(!memcmp(&back.act[i], &s.act[i], sizeof back.act[i]));
    assert(back.dpi[0] == 400);

    // Text forms round-trip.
    const char *forms[] = {"back", "button6", "double-click", "dpi-cycle", "media:mute", "key:ctrl+shift+esc", "key:alt+up", "key:f24", "key:0"};
    for (unsigned i = 0; i < sizeof forms / sizeof *forms; i++) {
        char buf[64];
        fg_action_format(act(forms[i]), buf, sizeof buf);
        fg_action a = act(buf), b = act(forms[i]);
        assert(a.kind == b.kind && a.a == b.a && a.b == b.b);
    }
    fg_action x;
    assert(!fg_action_parse("key:cmd", &x) && !fg_action_parse("key:a+b", &x) && !fg_action_parse("media:loud", &x));
    assert(fg_slot_parse("special") == FG_SLOT_SPECIAL && fg_slot_parse("left") == -1);
    printf("flash.c self-check passed\n");
    return 0;
}
