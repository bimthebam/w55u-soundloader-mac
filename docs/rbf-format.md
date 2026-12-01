# Flash image and `.rbf` audio format

## Flash image

The flash holds one image starting at address 0. All multi-byte values are little-endian.

```
offset 0       16-byte header
offset 16      n × 9-byte sound descriptors
               n × 4-byte sound lengths (bytes)
               sound blobs (.rbf contents) back to back
```

**Header:** `count (u16), FF FF, ledOn, 00, ledOff, 00, FF FF 08 FF 08 FF 10 FF`

`ledOn` and `ledOff` are in units of 5.3 ms. 0/0 means "LED follows the audio level".

**Sound descriptor:** `(TMC << 6) + 8, TMV, addr[0], addr[1], addr[2], 0x88, 0x01, (addr >> 24) & 3, 0xFF`

- `addr` is the *logical* address of the blob. Take the physical address + 4 MiB and convert it with `FlashImage.logicalAddress`. This maps each 64 KiB block onto two 32 KiB pages.
- TMC and TMV set the playback timer for a 6.144 MHz system clock. TMC is the prescaler (0: ÷2, 1: ÷4, 2: ÷8). TMV is `round(clock / (div × rate)) − 1`. Example: 8 kHz gives TMC 1, TMV 191.

## `.rbf` (Winbond "WMdM", WN-MDPCM)

```
"WMdM"  u16 sample rate  frames…  0xFF  0x00
```

A 4-bit sign/magnitude ADPCM in a 12-bit sample domain, at about 5.2 bits per sample.

**Frame:** a 2-byte header followed by groups of 5 bytes, each group holding 8 codes.

```
b0: bit 7     = bit 3 of the first sample s0
    bits 6..3 = step index idx (step = 8·(idx+1))
    bits 2..0 = frame type: 0 = long (65 samples, 8 groups), 2 = short (17 samples, 2 groups)
b1: bits 11..4 of s0 (12-bit unsigned, 0x800 = silence)
group: byte 0 = sign bits (bit k set means code k is negative),
       bytes 1..4 = magnitudes, two 4-bit codes per byte (low nibble first)
```

**Decoding:** `s = s0`. For each code, `s = clamp(s + code·step, 0, 4095)`. Then `pcm16 = (s − 2048) · 16`.

**Encoding** (`MDPCMEncoder.swift`):

1. Resample every channel to the target rate. This uses a Kaiser low-pass when downsampling and a 101-tap sinc interpolator. The original always runs the resampler, even when the rate does not change.
2. Convert 16 to 12 bit by truncating toward zero, then mix down to mono by integer averaging.
3. Split into long frames of 65 samples and short frames of 17 samples.
4. Per frame, run an analysis-by-synthesis search. It uses a 10th-order LPC with a perceptual weighting filter (0.9ᵏ / 0.5ᵏ) and tries every code from −15 to 15 for each sample.

The arithmetic follows the original's x87 behaviour: double precision, with values rounded to single precision wherever the original stores a float. That keeps the output byte-identical. The test fixtures in `Tests/SoundLoaderCoreTests/Fixtures` are reference outputs of the original converter for synthetic signals.
