# Sound Loader for macOS

A native macOS replacement for the Windows **"Sound Loader"** tool (LX 利新电子, around 2011). That tool flashes audio onto USB sound modules built around the **Winbond / Nuvoton W55U01** programmer with an SPI flash. You find these boards in musical greeting cards, door chimes, toys and "sound module with button / light sensor" kits.

You no longer need a Windows VM to change the sound on such a board.

![platform](https://img.shields.io/badge/platform-macOS%2014%2B-blue) ![license](https://img.shields.io/badge/license-MIT-green)

## Features

- Write one or more audio files (WAV, MP3, M4A/AAC, AIFF, CAF, FLAC; OGG/WMA when `ffmpeg` is installed) to the board.
- Choose the sample rate: 4.8 / 6 / 8 / 10 / 12 / 16 kHz or a custom value. Lower rates fit longer audio on the chip.
- Read the flash size from the device (1–128 MBit). The app also shows how many seconds fit.
- The output is **byte-identical** to the original Windows tool for WAV input, so playback sounds exactly the same.
- `sltool` command-line tool for info, reading or dumping the flash, building images and writing them.

The app is available in English and German. It follows the macOS system language, and other languages fall back to English. Translations live in `Localization/<lang>.lproj`, and pull requests for more languages are welcome.

## Supported hardware

| | |
|---|---|
| USB ID | `0416:9391` ("WPM USB", WINBOND) |
| Programmer chip | W55U01 |
| Flash | SPI, 128 KiB – 16 MiB |

Tested with an 8 MBit (1 MiB) board. If yours works too, or doesn't, please open an issue and include the output of `sltool -v info`.

> **Power:** the board requests 500 mA. Plug it **directly into the Mac** or a powered hub. On a bus-powered port, such as the one on an Apple keyboard, macOS never activates it and the app reports "no device found".

## Download

Get `SoundLoader-<version>-macOS.zip` from [Releases](https://github.com/bimthebam/w55u-soundloader-mac/releases). It is a universal app for Apple Silicon and Intel and needs macOS 14 or later. The app is not notarized, so on first launch right-click it and choose **Open**. If macOS still blocks it, allow it under System Settings → Privacy & Security.

## Build

Requires Xcode or the Command Line Tools (Swift 5.9+) and macOS 14 or later.

```sh
./build-app.sh                   # builds dist/Sound Loader.app (ad-hoc signed)
swift build -c release           # sltool: .build/release/sltool
swift test -c release -Xswiftc -enable-testing
```

The build script creates a universal, ad-hoc signed app and a zip for releases.

## Command-line tool

```sh
sltool info                              # detect programmer and flash size
sltool read 0 0x100000 backup.bin        # dump 1 MiB of flash (back up the original sound first!)
sltool image out.bin 8000 a.wav b.mp3    # build a flash image without writing
sltool write backup.bin                  # erase and write an image (e.g. restore the backup)
sltool encode in.wav out.rbf 16000       # encode a single sound to .rbf
```

Add `-v` to trace every USB command.

**Tip:** before writing for the first time, back up the board's original content with `sltool read 0 <flash size> backup.bin`. Then you can always restore it with `sltool write backup.bin`.

## How it works

- [docs/usb-protocol.md](docs/usb-protocol.md): USB protocol of the programmer, which uses HID feature reports as raw control transfers.
- [docs/rbf-format.md](docs/rbf-format.md): flash image layout and the Winbond "WMdM" WN-MDPCM audio codec.

## Background

The original tool is a .NET app with native helper DLLs and has not been maintained since around 2011. This project was built by reverse engineering it for interoperability, with the help of an AI assistant (Claude):

- The USB protocol was reconstructed by analysing the original driver DLL and then confirmed against a real board (reading, erasing, writing, read-back).
- The audio codec was reimplemented from the original converter. To prove that the output is identical, the original converter was run in an x86 emulator on synthetic test signals. Its output is the reference data in `Tests/`.
- A full dump of a factory-programmed board was reproduced byte for byte.

This repository contains no code, binaries or audio from the original software.

## Limitations

- MP3/AAC files are decoded by macOS. The result sounds the same as with the Windows tool, but it is not bit-identical: the decoders handle encoder delay and padding differently, which adds a few milliseconds of silence. WAV input is bit-identical.
- WAV cue/loop markers are ignored.
- The LED blink setting of the original tool is not exposed in the UI. The LED follows the audio level.

## Disclaimer

Not affiliated with LX, Winbond or Nuvoton. Use at your own risk: writing erases the board's current sound.

## License

MIT, see [LICENSE](LICENSE).

---

*Suchbegriffe / keywords:* Sound Loader Mac, Soundmodul bespielen, W55U01, W55U, WPM USB, Winbond sound chip programmer, Nuvoton, USB VID 0416 PID 9391, 利新电子 Sound Loader, greeting card sound module, .rbf WMdM.
