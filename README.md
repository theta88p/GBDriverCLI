# GBDriverCLI

[日本語](README_jp.md)

GBDriverCLI compiles Music Macro Language (MML) into Game Boy music files, playable ROMs, or sequence data for the included sound driver.

## Compiler options

```powershell
.\bin\Win32\Release\gbdrvc.exe examples/demo.mml
.\bin\Win32\Release\gbdrvc.exe examples/demo.mml -c -m -o demo.gbc
.\bin\Win32\Release\gbdrvc.exe examples/demo.mml --start 10:2 -o preview.gbs
```

Pass one MML file in UTF-8, UTF-16 with a BOM, or CP932. By default, the compiler replaces the input extension with `.gbs` and writes the result beside the input file.

| Option | Effect |
|---|---|
| `-s`, `--gbs` | Game Boy Sound file (`.gbs`, default). |
| `-g`, `--gb` | Game Boy ROM with a channel display (`.gb`) and BGB symbols (`.sym`). |
| `-c`, `--gbc` | Color ROM (`.gbc`). The display is monochrome on the original Game Boy. |
| `-m`, `--meter` | Add a CPU meter to `-g` or `-c` output. |
| `-r`, `--raw` | Driver v1 sequence data (`.bin`). |
| `-a`, `--asm` | RGBDS assembly include (`.asm`). |
| `-o path`, `--output path` | Set the output path relative to the current directory. Without a format flag, a recognized extension selects the format (`.s` also selects assembly). |
| `--start [music:]bar` | Override `!` and start at bar 1 or later. `17` means bar 17 of the lowest-numbered song. `10:2` means bar 2 of `Music10`. |
| `-h`, `--help`, `/?` | Show help. |
| `--version` | Show the compiler version. |
| `--` | Treat subsequent arguments as filenames. |

## Writing MML

```mml
#Title "First Song"
#Timebase 96

Music0 {
    Track0,0 t120 @2 v12 o4 l8 L c d e f g4 r4
    Track1,1      @1 v8  o3 l4 L c   g   c  g
}
```

Both tracks repeat one bar at 120 BPM. `MusicN` defines a song (0–2147483647). A file can contain up to 255 songs. By default, songs appear in ascending numerical order. In `TrackN,D`, N is the track number (0–7) and D selects the sound channel.

| D | Channel | Tone `@n` | Volume `vn` |
|---|---|---|---|
| 0 | CH1 pulse with sweep | Duty 0–3 | 0–15 |
| 1 | CH2 pulse | Duty 0–3 | 0–15 |
| 2 | CH3 wave | Wave ID 0–254 | 0–3 |
| 3 | CH4 noise | 0 or 1 | 0–15 |

### Notes and playback

| Command | Effect |
|---|---|
| `#Title "…"`, `#Artist "…"`, `#Copyright "…"` | Set GBS metadata, one directive per line. |
| `#Timebase 96` | Ticks per whole note (default 96). `--start` counts one whole note as one bar. |
| `t120`, `o4`, `>`, `<` | Set tempo in BPM and octave (0–8). Raise or lower the octave with `>` or `<`. |
| `c d e f g a b`, `r` | Play a note or rest. Append `+` or `#` for a sharp and `-` for a flat. |
| `l8`, `c4`, `c4.`, `c4^8` | Default to eighth notes. Play a quarter note, a dotted quarter, or a quarter extended by an eighth. |
| `l%12`, `c%6`, `d~3` | Use ticks for the default length or one note. A grace note such as `d~3` takes 3 ticks from the next note or rest. |
| `c&d`, `r-4` | Slur two notes. `r-4` disables envelopes before a quarter rest. |
| `Q6`, `q3`, `u6` | Sound for 6/8 of the length, key off 3 frames early, or sound for at most 6 frames. `q` and `u` accept 0–63 frames (one frame ≈ 16.74 ms). A short note keeps at least its attack frame. Zero restores full length. |
| `K2`, `k-1` | Set the transposition in semitones or adjust it relative to the current setting. |
| `v12`, `v+2`, `v-1` | Set, raise, or lower volume. |
| `p3`, `@pan3`, `@mv7,7` | Pan 0 off, 1 right, 2 left, 3 both. `@mv` sets left and right master levels (0–7 each). |
| `[2 c d : e ]` | Play `c d e c d`. The last pass skips everything after `:` up to `]`. |
| `L`, `!`, `@p1` | Loop from `L` at the end of the track. Mark a playback start with `!`. Switch to `Music1` with `@p1`. |
| `$lead { c e g }`, `\0 { c g }` | Define a macro or subroutine outside a song. Use `$lead` or `\0` in a track. Subroutines start at `o4` and inherit the caller’s `l`, rounded to whole ticks (1–255). Each is stored once and shared by all its calls on every channel, so lengths derived from the inherited `l`, such as `c.` or `c^8`, follow the first call; write them out (`c8.`) or set `l` inside if calls use different `l`. Changes to `l` persist after return. Loops and calls share a three-level nesting limit. |
| `//`, `;`, `/* … */` | Line comments and block comments. |

### Waves and effects

```mml
@E0 { 15 F2 | 11 F0 | 7 F2 0 }
Music0 {
    Track0,0 t120 @2 v15 @v0 Q6 o4 l4 L c e g r
}
```

`@v0` applies envelope 0 to volume. The first section plays once, the middle section sustains the note, and the last section starts at key-off. `F2` lasts two video frames. `F0` holds the value.

| Command | Effect |
|---|---|
| `@W1 { … }` | Define a CH3 wave with exactly 32 samples (0–15). Select it with `@1`. Wave 0 defaults to a triangle. |
| `@v0`, `@f0`, `@n0`, `@t0` | Apply `@E0` to volume, period, note offset, or tone. Append a delay as in `@v0,3`. Use `*` in place of the ID to disable the effect. |
| `#OffsetV`, `#OffsetF`, `#OffsetN`, `#OffsetT` | Add the specified offset to the corresponding envelope IDs. |
| `@d-2`, `@fs1` | Detune (−128 to 127) and period envelope shift (0–7). Unavailable on noise. |
| `s0,12,2,1`, `s*` | Software period sweep on CH1–3. Specify start, end, delay and speed (±1–7). `s*` stops it. |
| `hs2,0,3`, `hs*` | CH1 hardware sweep. Set pace (0–7), direction (0 down, 1 up), and shift (0–7). `hs*` disables it. |
| `he1,0`, `he*` | Pulse and noise hardware envelope. Set pace (0–7) and direction (0 decrease, 1 increase), or disable it with `he*`. |
| `vr$A4` | On a track, cancel `@v` and write the packed volume and hardware envelope directly. Both `@v1` and `@v*` restore the previous `v` and `he` settings. Changing `v` or `he` also ends the override. Inside `@E`, track volume still scales `vr` entries. |
| `nr$35` | Set the CH4 noise register directly. |
| `pd2,6,16`, `pd*` | Pseudo-delay. Set distance, volume and length denominator, or turn it off. |
| `@M0 { c4 d4 v8 }`, `@m0`, `@m*` | Define a note map, select it, or disable it. Use one entry per line. Here C4 becomes D4 at volume 8. |
| `w address,value` | Write a byte to a memory address during playback. |

## Examples

- [Four channels and multiple songs](examples/demo.mml)
- [Switching CH3 waves](examples/wave-switch.mml)
- [Combining software and hardware envelopes](examples/hardware-envelope.mml)
