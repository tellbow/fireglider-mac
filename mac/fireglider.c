// fireglider: command-line front end for the fg driver. See PROTOCOL.md.
#include "fg.h"
#include "flash.h"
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

static int load_script(int *base, unsigned short *img) {
    if (!fg_script_base(base) || !fg_read_words(*base, FG_SCRIPT_WORDS, img)) {
        fprintf(stderr, "%s\n", fg_last_error());
        return 0;
    }
    return 1;
}

static int save_file(const char *path, const unsigned short *img) {
    FILE *f = fopen(path, "wb");
    int ok = f && fwrite(img, 2, FG_SCRIPT_WORDS, f) == FG_SCRIPT_WORDS;  // little-endian host (x86, ARM)
    if (f) fclose(f);
    if (!ok) fprintf(stderr, "could not write %s\n", path);
    return ok;
}

static void print_buttons(const fg_program *p) {
    char buf[64];
    printf("left     left (fixed)\n");
    for (int i = 1; i < FG_SLOTS; i++) {
        fg_action_format(p->act[i], buf, sizeof buf);
        printf("%-8s %s\n", fg_slot_name(i), buf);
    }
    printf("dpi levels");
    for (int i = 0; i < 6; i++) printf(" %d", p->dpi[i]);
    printf("\n");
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

static int encode_and_write(int base, const unsigned short *cur, const fg_program *p, int really) {
    unsigned short img[FG_SCRIPT_WORDS];
    char err[128];
    if (!fg_program_encode(p, img, err, sizeof err)) { fprintf(stderr, "%s\n", err); return 1; }
    return write_script(base, cur, img, really);
}

static int script_cmd(const char *cmd, int argc, char **argv, int a) {
    int base;
    unsigned short cur[FG_SCRIPT_WORDS], img[FG_SCRIPT_WORDS];
    int really = !strcmp(argv[argc - 1], "--write");
    if (!load_script(&base, cur)) return 1;
    fg_program p;
    fg_program_decode(&p, cur);
    if (!strcmp(cmd, "buttons")) {
        print_buttons(&p);
        return 0;
    }
    if (!strcmp(cmd, "button") && a + 2 < argc) {
        int slot = fg_slot_parse(argv[a + 1]);
        if (slot < 0) { fprintf(stderr, "unknown button %s (right, middle, back, forward, dpi, special)\n", argv[a + 1]); return 1; }
        if (!fg_action_parse(argv[a + 2], &p.act[slot])) { fprintf(stderr, "unknown action %s\n", argv[a + 2]); return 1; }
        return encode_and_write(base, cur, &p, really);
    }
    if (!strcmp(cmd, "dpi-values") && a + 1 < argc) {
        char *s = argv[a + 1];
        for (int i = 0; i < 6; i++) {
            char *end;
            long v = strtol(s, &end, 10);
            if (end == s || v < 100 || v > 3600 || (i < 5 && *end != ',') || (i == 5 && *end)) {
                fprintf(stderr, "give 6 comma-separated values from 100 to 3600, e.g. 600,800,1200,1600,2000,3600\n");
                return 1;
            }
            p.dpi[i] = (int)v;
            s = end + 1;
        }
        return encode_and_write(base, cur, &p, really);
    }
    if (!strcmp(cmd, "script-save") && a + 1 < argc) return !save_file(argv[a + 1], cur);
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
    if (!strcmp(cmd, "buttons") || !strcmp(cmd, "button") || !strcmp(cmd, "dpi-values") || !strcmp(cmd, "script-save") ||
        !strcmp(cmd, "script-restore")) {
        if (type != 3 && type != 4) { fprintf(stderr, "button programs are only known for types 3 and 4\n"); return 1; }
        int rc = script_cmd(cmd, argc, argv, a);
        if (rc != 2) return rc;
    }
usage:
    fprintf(stderr,
            "usage: fireglider [--type 3|4|5] <command>\n"
            "  list | info | rate <125|250|500|1000> | dpi <0-5>\n"
            "  buttons                               show what each button does\n"
            "  button <which> <action> [--write]     which: right middle back forward dpi special\n"
            "      action: left right middle back forward button6 button7 button8 double-click triple-click\n"
            "              dpi-cycle media:<play-pause|next|previous|mute|volume-up|volume-down>\n"
            "              key:<combo>, e.g. key:f13 key:ctrl+c key:cmd+shift+4 key:alt+up\n"
            "  dpi-values <6 values> [--write]       e.g. 600,800,1200,1600,2000,3600\n"
            "  script-save <file> | script-restore <file> [--write]\n"
            "Without --write, flash commands only show what would change.\n");
    return 2;
}
