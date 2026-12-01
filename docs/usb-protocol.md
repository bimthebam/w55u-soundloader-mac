# W55U01 programmer – USB protocol

Observed on a real programmer board (VID `0x0416`, PID `0x9391`, "WPM USB" / WINBOND).
Everything here is what the host sends and receives over the wire; it is what `W55UDevice.swift` implements.

## Device

- USB composite device with **two HID interfaces** and no input or output reports. Only **feature reports** (report ID 0) are used.
- macOS does not bind its HID driver to these interfaces, so IOHIDManager cannot see them. The reports are sent as plain HID class control requests through `IOUSBHost`:

  | Request    | bmRequestType | bRequest | wValue   | wIndex           |
  |------------|---------------|----------|----------|------------------|
  | SET_REPORT | `0x21`        | `0x09`   | `0x0300` | interface number |
  | GET_REPORT | `0xA1`        | `0x01`   | `0x0300` | interface number |

- The **command interface** uses 5-byte reports. The **data interface** uses 2048-byte reports. You can tell them apart by the HID report descriptor (GET_DESCRIPTOR `0x81 / 0x06 / 0x2200`): the data interface declares Report Count 2048 (`96 00 08`).
- The board requests 500 mA. On a bus-powered hub such as the USB port of an Apple keyboard, macOS never activates its configuration, so plug it directly into the Mac or a powered hub.

## Commands (command interface)

Request `[OP p0 p1 p2 p3]` (SET_REPORT), then read the reply `[OP r0 r1 r2 r3]` (GET_REPORT). The reply echoes the opcode.
Reply bytes without meaning for a command are **stale leftovers** of earlier reports. Ignore them.

| Op   | Char | Purpose | Parameters | Reply |
|------|------|---------|------------|-------|
| `51` | `Q`  | Session | `01` open, `02` close | `r0 == 0` on success, wait 100 ms after opening |
| `52` | `R`  | Detect flash | `00` = auto-detect | `r0` = class (2 = SPI), `r1` = flash ID (see below) |
| `53` | `S`  | Init flash | – | poll until `r0 == 0` |
| `54` | `T`  | Erase *n* blocks at the current address | `p0` = n (≤ 32), `p1` = block size ≫ 9 (`0x80` for 64 KiB) | poll every 100 ms until `r0 == 0` |
| `55` | `U`  | Set address | `p0..p3` = address (u32 LE) | echoes the address |
| `5A` | `Z`  | Firmware version | – | `r0..r3` |
| `5C`/`5D` | `\`/`]` | Get/Set BP1 port register | 4 bytes | 4 bytes |
| `5E`/`5F` | `^`/`_` | Get/Set BP0 port register | 4 bytes | 4 bytes |

### SPI flash IDs (`R` reply byte `r1`)

| ID | Size |
|----|------|
| `10`, `50` | 128 KiB |
| `11`, `51` | 256 KiB |
| `12`, `52` | 512 KiB |
| `13`, `53` | 1 MiB (8 MBit) |
| `14`, `32`, `42` | 2 MiB |
| `15` | 4 MiB |
| `16` | 8 MiB |
| `17` | 16 MiB |
| `9D` | 256 KiB. The exact size is read via a bit-banged `0xAB` ID command over BP0. |

Erase takes about 2 s per 64 KiB block (1 s for `9D`).

### Bus hand-over

Before accessing the flash, the programmer must take the SPI bus away from the sound chip. Afterwards it gives the bus back. Both are done with BP0:

- acquire: read BP0, then `b0 &= ~0x40; b1 &= ~0x40; b2 |= 0x40; b3 = 0`, write BP0, wait about 50 ms
- release: read BP0, then `b0 |= 0x40; b1 |= 0x40; b2 |= 0x40; b3 = 0`, write BP0

BP0 bits used for bit-banging: `0x01` CLK, `0x02` MISO (input), `0x04` MOSI, `0x10` CS.

## Data transfer (data interface)

- Set the start address with `U` (2 KiB aligned). The device increments the address by 2048 after every page.
- **Write:** SET_REPORT with 2048 bytes on the data interface, then GET_REPORT on the command interface. Bytes `r0..r1` of that reply are the 16-bit byte sum of the page (LE). The flash must have been erased with `T` first.
- **Read:** GET_REPORT with 2048 bytes on the data interface, then GET_REPORT on the command interface for the checksum, as above.

## Write sequence used by the app

1. `Q 01`, then acquire the bus, then `R 00` (detect flash size).
2. Erase `ceil(image / 64 KiB)` blocks from address 0, in chunks of at most 32 blocks (`U` + `T`, then poll).
3. Program the image in 2 KiB pages starting at address 0. Pad the last page with `0xFF`.
4. Release the bus, then `Q 02`.
