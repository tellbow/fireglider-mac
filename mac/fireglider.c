// fireglider: command-line front end for the fg driver. See PROTOCOL.md.
#include "fg.h"
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

static int print_status(int type) {
    fg_status s;
    if (!fg_read_status(type, &s)) { fprintf(stderr, "%s\n", fg_last_error()); return 1; }
    static const char *labels[3] = {"block 1:", "block 2:", "block 7:"};
    for (int b = 0; b < s.nblocks; b++) {
        printf("%s", type == 5 ? "reg 0x3d:" : labels[b]);
        for (int i = 0; i < (type == 5 ? 2 : 8); i++) printf(" %02x", s.raw[8 * b + i]);
        printf("\n");
    }
    if (s.rate_hz) printf("report rate: %d Hz\n", s.rate_hz);
    else printf("report rate: unknown\n");
    if (s.dpi_level >= 0) printf("DPI level: %d\n", s.dpi_level);
    return 0;
}

// Script layout (relative to the base): 5 mode tables of 16 (press, release) word pairs at 0x50 + 0x20 * mode.
#define MODE_TABLE(m) (0x50 + 0x20 * (m))
#define SPECIAL_SLOT 6  // the button between left and middle: Trigger007 "Treble-Click" in Default setting.ASC

static int load_script(int *base, unsigned short *img) {
    if (!fg_script_base(base) || !fg_read_words(*base, FG_SCRIPT_WORDS, img)) {
        fprintf(stderr, "%s\n", fg_last_error());
        return 0;
    }
    return 1;
}

static int save_file(const char *path, const unsigned short *img) {
    FILE *f = fopen(path, "wb");
    int ok = f && fwrite(img, 2, FG_SCRIPT_WORDS, f) == FG_SCRIPT_WORDS;  // little-endian host, as on every Mac
    if (f) fclose(f);
    if (!ok) fprintf(stderr, "could not write %s\n", path);
    return ok;
}

static void print_buttons(const unsigned short *img) {
    for (int m = 0; m < 5; m++) {
        printf("mode %d:", m);
        for (int s = 0; s < 16; s++) printf(" %d=%04x/%04x", s, img[MODE_TABLE(m) + 2 * s], img[MODE_TABLE(m) + 2 * s + 1]);
        printf("\n");
    }
}

// Writes img after saving the current flash image; prints every changed word first.
static int write_script(int base, const unsigned short *cur, const unsigned short *img, int really) {
    int changed = 0;
    for (int i = 0; i < FG_SCRIPT_WORDS; i++)
        if (cur[i] != img[i]) printf("  %04x: %04x -> %04x\n", base + i, cur[i], img[i]), changed++;
    printf("%d word(s) differ.\n", changed);
    if (!changed) return 0;
    if (!really) { printf("Dry run: nothing written. Add --write to program the mouse.\n"); return 0; }
    char path[64];
    snprintf(path, sizeof path, "script-%04x-backup.bin", base);
    if (!save_file(path, cur)) return 1;
    printf("Saved the current image to %s\n", path);
    if (!fg_write_script(base, img)) { fprintf(stderr, "write failed: %s\n", fg_last_error()); return 1; }
    unsigned short check[FG_SCRIPT_WORDS];
    if (!fg_read_words(base, FG_SCRIPT_WORDS, check) || memcmp(check, img, sizeof check)) {
        fprintf(stderr, "read-back does not match; restore with: fireglider script-restore %s --write\n", path);
        return 1;
    }
    printf("Written and verified. The new buttons work right away.\n");
    return 0;
}

static int script_cmd(const char *cmd, int argc, char **argv, int a) {
    int base;
    unsigned short cur[FG_SCRIPT_WORDS], img[FG_SCRIPT_WORDS];
    int really = !strcmp(argv[argc - 1], "--write");
    if (!load_script(&base, cur)) return 1;
    memcpy(img, cur, sizeof img);
    if (!strcmp(cmd, "buttons")) {
        printf("script at %04x\n", base);
        print_buttons(cur);
        return 0;
    }
    if (!strcmp(cmd, "script-save") && a + 1 < argc) return !save_file(argv[a + 1], cur);
    if (!strcmp(cmd, "special-button6")) {
        for (int m = 0; m < 5; m++) {
            img[MODE_TABLE(m) + 2 * SPECIAL_SLOT] = 0x2520;      // press button 6 (mask 0x20)
            img[MODE_TABLE(m) + 2 * SPECIAL_SLOT + 1] = 0x2420;  // release button 6
        }
        return write_script(base, cur, img, really);
    }
    if (!strcmp(cmd, "script-restore") && a + 1 < argc) {
        FILE *f = fopen(argv[a + 1], "rb");
        int ok = f && fread(img, 2, FG_SCRIPT_WORDS, f) == FG_SCRIPT_WORDS;
        if (f) fclose(f);
        if (!ok) { fprintf(stderr, "could not read %d words from %s\n", FG_SCRIPT_WORDS, argv[a + 1]); return 1; }
        return write_script(base, cur, img, really);
    }
    return 2;
}

int main(int argc, char **argv) {
    int force_type = 0, a = 1;
    if (a + 1 < argc && !strcmp(argv[a], "--type")) { force_type = atoi(argv[a + 1]); a += 2; }
    if (a >= argc) goto usage;
    const char *cmd = argv[a];

    fg_device devs[8];
    int n = fg_list(devs, 8);
    if (!strcmp(cmd, "list")) {
        for (int i = 0; i < n; i++)
            printf("09da:%04x bus %d addr %d  protocol type %d\n", devs[i].pid, devs[i].bus, devs[i].address, devs[i].type);
        if (!n) printf("%s\n", fg_last_error());
        return 0;
    }
    if (!n) { fprintf(stderr, "%s\n", fg_last_error()); return 1; }
    int type = force_type ? force_type : devs[0].type;
    if (!type) {
        fprintf(stderr, "PID %04x is not a known model; nothing sent. Retry with --type 3, 4 or 5.\n", devs[0].pid);
        return 1;
    }
    if (!strcmp(cmd, "info")) return print_status(type);
    if (!strcmp(cmd, "rate") && a + 1 < argc) {
        if (!fg_set_rate(type, atoi(argv[a + 1]))) { fprintf(stderr, "%s\n", fg_last_error()); return 1; }
        return print_status(type);  // read back so the change is visible
    }
    if (!strcmp(cmd, "dpi") && a + 1 < argc) {
        if (!fg_set_dpi_level(type, atoi(argv[a + 1]))) { fprintf(stderr, "%s\n", fg_last_error()); return 1; }
        return print_status(type);
    }
    if (!strcmp(cmd, "buttons") || !strcmp(cmd, "script-save") || !strcmp(cmd, "special-button6") ||
        !strcmp(cmd, "script-restore")) {
        if (type != 3 && type != 4) { fprintf(stderr, "button programs are only known for types 3 and 4\n"); return 1; }
        int rc = script_cmd(cmd, argc, argv, a);
        if (rc != 2) return rc;
    }
usage:
    fprintf(stderr, "usage: fireglider [--type 3|4|5] list | info | rate <125|250|500|1000> | dpi <0-5>\n"
                    "       fireglider buttons | script-save <file> | special-button6 [--write] | script-restore <file> [--write]\n");
    return 2;
}
