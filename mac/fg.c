// Every exchange is a standard GET_DESCRIPTOR control request (0x80/0x06); the firmware
// treats the high byte of wValue as a command. Windows sends it through hub IOCTL 0x220410.
#include "fg.h"
#include <libusb.h>
#include <stdio.h>
#include <string.h>
#include <unistd.h>

#define VID_A4TECH 0x09da

static char err[200];
const char *fg_last_error(void) { return err; }

// Product ID -> protocol type, as MouseEditor.exe chooses it (0x486686, 0x4869c7, 0x486b21, 0x49b450).
static int type_for_pid(int pid) {
    switch (pid) {
    case 0x054f:
    case 0x9090: case 0x9030: case 0x90b0: case 0x9033: case 0x9066: case 0x9062: case 0x9077:
        return 3;
    case 0x90a0: return 4;
    case 0x8090: return 5;
    default: return 0;
    }
}

int fg_list(fg_device *out, int max) {
    libusb_context *ctx;
    if (libusb_init(&ctx) < 0) { snprintf(err, sizeof err, "libusb init failed"); return 0; }
    libusb_device **list;
    ssize_t n = libusb_get_device_list(ctx, &list);
    int found = 0;
    for (ssize_t i = 0; i < n && found < max; i++) {
        struct libusb_device_descriptor d;
        if (libusb_get_device_descriptor(list[i], &d) || d.idVendor != VID_A4TECH) continue;
        out[found++] = (fg_device){d.idProduct, type_for_pid(d.idProduct),
                                   libusb_get_bus_number(list[i]), libusb_get_device_address(list[i])};
    }
    if (!found) snprintf(err, sizeof err, "no A4Tech-family device (VID 09da) found");
    libusb_free_device_list(list, 1);
    libusb_exit(ctx);
    return found;
}

// Opens the first A4Tech-family device; caller closes the handle and exits ctx.
static libusb_device_handle *open_first(libusb_context **ctx) {
    if (libusb_init(ctx) < 0) { snprintf(err, sizeof err, "libusb init failed"); return NULL; }
    libusb_device **list;
    ssize_t n = libusb_get_device_list(*ctx, &list);
    libusb_device_handle *h = NULL;
    int r = LIBUSB_ERROR_NO_DEVICE;
    for (ssize_t i = 0; i < n; i++) {
        struct libusb_device_descriptor d;
        if (libusb_get_device_descriptor(list[i], &d) || d.idVendor != VID_A4TECH) continue;
        r = libusb_open(list[i], &h);
        break;
    }
    libusb_free_device_list(list, 1);
    if (!h) {
        snprintf(err, sizeof err, "open failed: %s", libusb_error_name(r));
        libusb_exit(*ctx);
    }
    return h;
}

static int xfer(libusb_device_handle *h, int wValue, int wIndex, unsigned char *buf, int len) {
    int r = libusb_control_transfer(h, 0x80, 0x06, wValue, wIndex, buf, len, 1000);
    if (r == len) return 1;
    snprintf(err, sizeof err, "request %04x/%04x failed: %s", wValue, wIndex,
             r < 0 ? libusb_error_name(r) : "short reply");
    return 0;
}

static int read_status(libusb_device_handle *h, int type, fg_status *s) {
    memset(s, 0, sizeof *s);
    s->dpi_level = -1;
    if (type == 5) {  // register 0x3d: report-rate interval in the high nibble (0x4a7144)
        if (!xfer(h, 0x4300, 0x3d, s->raw, 2)) return 0;
        s->nblocks = 1;
        int iv = s->raw[0] >> 4;
        s->rate_hz = iv ? 1000 / iv : 0;
        return 1;
    }
    static const int blocks[3] = {1, 2, 7};
    for (int i = 0; i < 3; i++)
        if (!xfer(h, 0xb600, blocks[i], s->raw + 8 * i, 8)) return 0;
    s->nblocks = 3;
    int iv = s->raw[7] & 0x0f;  // block 1 byte 7 (0x4a5938)
    s->rate_hz = iv ? 1000 / iv : 0;
    s->dpi_level = s->raw[8 + 5];  // block 2 byte 5 (0x4a58f0); confirmed by pressing the DPI button
    return 1;
}

int fg_read_status(int type, fg_status *out) {
    if (type < 3 || type > 5) { snprintf(err, sizeof err, "unknown protocol type %d", type); return 0; }
    libusb_context *ctx;
    libusb_device_handle *h = open_first(&ctx);
    if (!h) return 0;
    int ok = read_status(h, type, out);
    libusb_close(h);
    libusb_exit(ctx);
    return ok;
}

int fg_set_rate(int type, int hz) {
    // The app stores the polling interval in ms (0x4861a8): 125->8, 250->4, 500->2, 1000->1.
    int iv = hz == 125 ? 8 : hz == 250 ? 4 : hz == 500 ? 2 : hz == 1000 ? 1 : 0;
    if (!iv) { snprintf(err, sizeof err, "rate must be 125, 250, 500 or 1000"); return 0; }
    if (type < 3 || type > 5) { snprintf(err, sizeof err, "unknown protocol type %d", type); return 0; }
    libusb_context *ctx;
    libusb_device_handle *h = open_first(&ctx);
    if (!h) return 0;
    unsigned char b[2];
    int ok = type == 5 ? xfer(h, 0x4200, (iv << 4) << 8 | 0x3d, b, 2)  // reg 0x3d = iv<<4 (0x4a7124)
                       : xfer(h, 0xb60f, iv, b, 1);                    // 0x4a5918
    usleep(100 * 1000);  // the Windows app sleeps 100 ms after each write (0x45c2c1); reads time out sooner
    libusb_close(h);
    libusb_exit(ctx);
    return ok;
}

int fg_script_base(int *base) {
    libusb_context *ctx;
    libusb_device_handle *h = open_first(&ctx);
    if (!h) return 0;
    unsigned char b[8];
    int ok = xfer(h, 0xb600, 3, b, 8);
    *base = b[3] ? b[3] << 8 | b[4] : 0x2000;  // block 3 bytes 3 (high) and 4 (low); 0x2000 if unset (0x4675de)
    libusb_close(h);
    libusb_exit(ctx);
    return ok;
}

static int read_words(libusb_device_handle *h, int addr, int n, unsigned short *out) {
    for (int i = 0; i < n; i += 4) {  // 0xB501: wIndex = word address, wLength = 2 * words (0x4a54f4)
        int k = n - i < 4 ? n - i : 4;
        unsigned char b[8];
        if (!xfer(h, 0xb501, addr + i, b, 2 * k)) return 0;
        for (int j = 0; j < k; j++) out[i + j] = b[2 * j] | b[2 * j + 1] << 8;
    }
    return 1;
}

int fg_read_words(int addr, int n, unsigned short *out) {
    libusb_context *ctx;
    libusb_device_handle *h = open_first(&ctx);
    if (!h) return 0;
    int ok = read_words(h, addr, n, out);
    libusb_close(h);
    libusb_exit(ctx);
    return ok;
}

// Load word w into page-buffer slot i: two byte writes, wIndex = byte << 8 | byte offset (0x4a553c).
static int load_word(libusb_device_handle *h, int i, unsigned short w) {
    unsigned char b[1];
    return xfer(h, 0xb504, (w & 0xff) << 8 | 2 * i, b, 1) && xfer(h, 0xb504, (w & 0xff00) | (2 * i + 1), b, 1);
}

static int verify(libusb_device_handle *h, int addr, int n, const unsigned short *want) {
    unsigned short got[32];
    if (!read_words(h, addr, n, got)) return 0;
    for (int i = 0; i < n; i++)
        if (got[i] != want[i]) {
            snprintf(err, sizeof err, "verify failed at %04x: wrote %04x, read %04x", addr + i, want[i], got[i]);
            return 0;
        }
    return 1;
}

int fg_write_script(int base, const unsigned short *img) {
    int reported;
    if (!fg_script_base(&reported)) return 0;
    // shortcut: only 0x1D00 has been seen (PID 0x9090); widen the range only after checking another model's flash map.
    if (base != reported || base < 0x1d00 || base + FG_SCRIPT_WORDS > 0x1f00 || base % 128) {
        snprintf(err, sizeof err, "refusing to write at %04x (mouse reports %04x; allowed 1d00-1eff)", base, reported);
        return 0;
    }
    unsigned short page[FG_SCRIPT_WORDS];
    memcpy(page, img, sizeof page);
    page[3] = 0xffff;  // the app writes word 3 (the a4a4 marker) last, so a partial write stays invalid (0x45c1be)

    libusb_context *ctx;
    libusb_device_handle *h = open_first(&ctx);
    if (!h) return 0;
    unsigned char b[1];
    // The app brackets every script write with 0xBF01 = 1 / 0xBF01 = 2 (0x45c047, 0x45c3b1).
    // shortcut: it also sends 0xBE0A = 0x80 / 0 for some model numbers we can't identify yet; add it if writes fail verify.
    int ok = xfer(h, 0xbf01, 1, b, 1);
    for (int blk = 0; ok && blk < FG_SCRIPT_WORDS; blk += 128) {
        ok = xfer(h, 0xb502, base + blk, b, 1);  // erase 128 words (0x4a551c)
        for (int p = blk; ok && p < blk + 128; p += 32) {
            for (int i = 0; ok && i < 32; i++) ok = load_word(h, i, page[p + i]);
            ok = ok && xfer(h, 0xb500, (base + p) | 0x8000, b, 1)  // program the 32-word page (0x4a54d0)
                    && verify(h, base + p, 32, page + p);
        }
    }
    // Commit: program word 3 alone (0x4a5598: buffer slot 0, then 0xB500 without the page flag).
    ok = ok && load_word(h, 0, img[3]) && xfer(h, 0xb500, (base + 3) & 0x7fff, b, 1) && verify(h, base + 3, 1, img + 3);
    usleep(100 * 1000);
    char keep[sizeof err];
    memcpy(keep, err, sizeof err);
    if (!xfer(h, 0xbf01, 2, b, 1) && ok) ok = 0;  // always resume, even after a failed write
    else if (!ok) memcpy(err, keep, sizeof err);  // report the original failure, not the resume
    libusb_close(h);
    libusb_exit(ctx);
    return ok;
}

int fg_set_dpi_level(int type, int level) {
    if (type != 3 && type != 4) { snprintf(err, sizeof err, "DPI level select is only known for types 3 and 4"); return 0; }
    if (level < 0 || level > 5) { snprintf(err, sizeof err, "DPI level must be 0-5"); return 0; }
    libusb_context *ctx;
    libusb_device_handle *h = open_first(&ctx);
    if (!h) return 0;
    unsigned char b[1];
    int ok = xfer(h, 0xb60e, level, b, 1);  // 0x4a58d0; shortcut: 5-level models use 0xB614 instead, add if one shows up
    usleep(100 * 1000);
    libusb_close(h);
    libusb_exit(ctx);
    return ok;
}
