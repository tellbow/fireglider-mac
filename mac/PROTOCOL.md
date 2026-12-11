# Sharkoon FireGlider / A4Tech X7-family protocol

Recovered statically from `MouseEditor.exe` (sha256 `2a424ef6…3cc1c`) and
`DLL_MouseDeviceManager.dll` (sha256 `a48d804c…e103b`), editor v12.08V16.
Not yet checked against a real mouse.

## Transport

The app looks for USB VID `0x09DA` (A4Tech). Every exchange is a standard
control request, sent on Windows through the hub IOCTL `0x220410`:

| field | value |
|---|---|
| bmRequestType | `0x80` |
| bRequest | `0x06` (GET_DESCRIPTOR) |
| wValue | command (high byte selects the operation) |
| wIndex | address, register or value |
| wLength | 1, 2 or 8 |

"Writes" are the same IN request; the data the mouse returns is ignored.

## Product ID → protocol type (0x486686, 0x4869c7, 0x486b21, 0x49b450)

| PID | type |
|---|---|
| `0x054F` | 3 |
| `0x9090` (FireGlider), `0x9030`, `0x90B0`, `0x9033`, `0x9066`, `0x9062`, `0x9077` | 3 |
| `0x90A0` | 4 |
| `0x8090` | 5 |

## Types 3 and 4

| wValue | wIndex | len | meaning |
|---|---|---|---|
| `0xB000 \| byte` | address | 1 | write one byte (profile/script memory) |
| `0xB100` | address | ≤8 | read up to 8 bytes |
| `0xB200 \| byte`, `0xB300 \| byte` | address | 1 | write byte, other banks |
| `0xB600` | block n | 8 | read status block n (1, 2 and 7 are used) |
| `0xB60E` | level 0–5 | 1 | select DPI level (`0xB614` on 5-level models); verified on 0x9090 |
| `0xB60F` | interval ms | 1 | report rate: 8/4/2/1 = 125/250/500/1000 Hz |
| `0xB602`, `0xB606`, `0xB610`–`0xB61D` | various | 1 | other settings, not yet mapped |

Status block 1: byte 7 low nibble = report-rate interval (verified on 0x9090).
Status block 2: byte 5 = current DPI level, 0-based (verified on 0x9090 with the DPI button).
Block 1 byte 5 high nibble is the DPI level on other models (0x4a59a0); it stays 0 on the FireGlider.

## Type 5 (register protocol, 0x4a6da0 / 0x4a6e0c)

- Read register: `wValue=0x4300`, `wIndex=reg`, len 2 → byte 0.
- Write register: `wValue=0x4200`, `wIndex=(value<<8)|reg`, len 2.
- Report rate: register `0x3D`, interval in the high nibble.

## Flash (types 3/4, verified read-only on 0x9090)

16-bit words, word addresses. `0xB501` addr, len = 2 × words reads.

| range | contents |
|---|---|
| `0x0000`–`0x13DF` | mouse firmware: never write |
| `0x1480`–`0x1A7F` | data, unknown |
| `0x1B80`–`0x1BF7` | settings log, 8-word records `a4a4 <dpi> 0000 10<interval> …`, appended by the firmware on `0xB60E`/`0xB60F` |
| `0x1C00`–`0x1CFF` | older button program, header zeroed |
| `0x1D00`–`0x1E7F` | active button program; base reported in status block 3, bytes 3 (high) and 4 (low) |
| `0x2700`–`0x27FF` | wireless pairing table (unused on the wired FireGlider) |

Write sequence (MouseEditor.exe `0x45c047`–`0x45c3b1`): `0xBF01`=1; for each 128-word block: `0xB502` addr (erase),
then 4 pages of 32 words, each loaded with `0xB504` ((byte<<8) | byte offset, low byte then high byte) and programmed
with `0xB500` addr|0x8000; word 3 is written as `ffff` and committed last with `0xB500` (addr+3) (single word);
100 ms pause; `0xBF01`=2. Some models also get `0xBE0A`=0x80 before and =0 after (model number unknown).

Button program layout (relative to base): word 3 = `a4a4` (valid marker), DPI table at `0x41` (one byte per axis,
units of 90 CPI: `0707 0909 0d0d 1212 1616 2828` = 630–3600), 5 mode tables of 16 (press, release) word pairs at
`0x50 + 0x20 × mode`, macros from `0xF0`.

| word | meaning |
|---|---|
| `25xx` / `24xx` | press / release mouse buttons, bitmask xx (01 left, 02 right, 04 middle, 08 back, 10 forward, 20–80 buttons 6–8; the HID descriptor declares 16 buttons) |
| `28xx` | delay, xx × 0.25 ms (inferred from the Treble-Click macro: 16 ms = `2840`) |
| `21xx` / `20xx` | press / release keyboard key, HID usage xx (modifiers `e0`–`e7`) |
| `34xx`–`37xx` / `30xx`–`33xx` | press / release consumer key, usage = opcode − `0x3400` (release − `0x3000`), e.g. `34e9` volume up |
| `39xx` / `38xx` | press / release system control (`81` power down, `82` sleep) |
| `exxx` | run macro at base + (opcode & `0x1fff`) (top 3 bits = 111, MouseEditor `0x40b5c8`) |
| `2bfe` | no action |
| `2bfd` / `2bff` | end of macro |
| `2bf6` | DPI cycle (slot 5), inferred |
| `23xx` / `22xx` | button-mask events used by MouseEditor event codes 265–271, meaning unknown |

Slot 6 is the extra button between the left and middle buttons (Trigger007 "Treble-Click" in `Default setting.ASC`).

The mouse has a second HID interface with a keyboard (report 1), system control (report 2), consumer control (report 3)
and a vendor report (4), so keys and media keys work straight from flash. Mode tables: slots 0 left, 1 right,
2 middle, 3 forward, 4 back, 5 DPI button, 6 special button (FireGlider, mode 0). Mode 0 is the one in use (HID log on
0x9090; changes work immediately, no replug). The app writes the same actions to all 5 modes.
