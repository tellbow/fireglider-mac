// fg: driver for the Sharkoon FireGlider (A4Tech X7-family OEM mouse). See PROTOCOL.md.
#pragma once

typedef struct {
    int pid;
    int type;  // protocol type 3, 4 or 5; 0 if the PID is not a known model
    int bus, address;
} fg_device;

typedef struct {
    int rate_hz;        // 0 if unreadable
    int dpi_level;      // types 3/4 only; -1 otherwise
    int nblocks;        // status blocks 1, 2, 7 (types 3/4) or register 0x3d (type 5)
    unsigned char raw[24];
} fg_status;

// Lists A4Tech-family devices (VID 09da); returns how many were found (at most max).
int fg_list(fg_device *out, int max);
// Reads the first device's settings with the given protocol type. Returns 1 on success.
int fg_read_status(int type, fg_status *out);
// Sets the report rate (125, 250, 500 or 1000 Hz). Returns 1 on success.
int fg_set_rate(int type, int hz);
// Selects DPI level 0-5 (types 3/4 only). Returns 1 on success.
int fg_set_dpi_level(int type, int level);
// Button program ("script") in flash, types 3/4. Word addresses; see PROTOCOL.md.
#define FG_SCRIPT_WORDS 0x180  // 3 erase blocks of 128 words
// Reads the script base address the mouse reports (status block 3). Returns 1 on success.
int fg_script_base(int *base);
// Reads n 16-bit flash words starting at addr. Returns 1 on success.
int fg_read_words(int addr, int n, unsigned short *out);
// Erases and programs FG_SCRIPT_WORDS words at base, verifying each page, then commits word 3.
// Refuses any base other than the one the mouse reports, and anything outside 0x1D00-0x1EFF.
int fg_write_script(int base, const unsigned short *img);
// Why the last call failed.
const char *fg_last_error(void);
