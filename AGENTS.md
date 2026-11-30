# AGENTS.md — briefing for coding agents

ESP8266 firmware that shows live solar power from Home Assistant on a 0.96" OLED.
Windows + PowerShell 5.1. Read this before touching anything.

## Environment

- **ESP8266 ESP-12F** (HW-364A board), 1 MB flash, 64 KB SPIFFS, 2.4 GHz Wi-Fi, no
  Bluetooth. It is **not an ESP32**; no ESP32 APIs, no `esp32-hal`, no BT.
- Portable `arduino-cli` in `tools\arduino-cli.exe`, core `esp8266:esp8266@3.1.2` and all
  libraries in `.arduino\`. Both are git-ignored. **Do not install another toolchain**, do
  not fall back to the GUI Arduino IDE or its `%USERPROFILE%\Documents\Arduino` libraries.
- Libraries present: `Adafruit_BusIO`, `Adafruit_GFX_Library`, `Adafruit_SSD1306`. Do not
  add libraries without asking; flash and IRAM are already tight.
- Adafruit_SSD1306 and Adafruit_GFX APIs only — do not rewrite the display code for
  u8g2 or TFT_eSPI.
- OLED: SSD1306 128x64, I2C `0x3C`, `SDA = GPIO14`, `SCL = GPIO12`, 3.3 V. Always the GPIO
  numbers; "D5/D6" style labels are wrong on this board. `Wire.begin(14, 12)`.
- Serial 115200. The OLED is the only display on the device, so init failures must also
  print a clear line on serial.

## Build / flash / monitor

Run from the repo root. `arduino.ps1` sets data, downloads, user and builds dirs to
`.arduino\` and passes its own arguments straight through:

```powershell
.\arduino.ps1 board list
.\arduino.ps1 compile --fqbn esp8266:esp8266:generic:eesz=1M64 .\firmware\<Sketch>
.\arduino.ps1 compile --upload -p COM3 --fqbn esp8266:esp8266:generic:eesz=1M64 .\firmware\<Sketch>
.\arduino.ps1 monitor -p COM3 -c baudrate=115200
```

FQBN `esp8266:esp8266:generic:eesz=1M64` = 1 MB flash / 64 KB SPIFFS. Keep it.

**Gotcha that already cost time:** `arduino.ps1` must forward args with `@args` and have
**no `param()` block**. An advanced-function param binding swallows short flags, so
`-p COM3` silently disappears and the upload goes to the wrong port. Leave the script's
shape alone.

## Secrets — hard rule

`.secrets\ha.env` (Wi-Fi + HA URL/token) and `firmware/HW364A_Solar/config.h` (generated
from it) are git-ignored and hold live credentials.

- Never read, print, log, `cat`, `grep`, or paste their contents, and never pass values
  through a command line. If you need to check them, use lengths, `Test-Path`, or
  `git check-ignore -v`, and let the scripts read the file themselves.
- Never `git add -f` either path, and never commit a token "temporarily".
- `tools\make-config.ps1` regenerates `config.h`; run it instead of editing the header.

## Layout and conventions

- One sketch per folder, folder name == `.ino` name.
- `firmware/HW364A_Hello/` — minimal OLED hello world; useful to prove wiring/toolchain.
- `firmware/HW364A_Solar/` — the real sketch, five screens flipping every 8 s.
  - live: 3 REST `GET /api/states/<entity>` per 60 s, Bearer token, one
    `"state":"<number>"` field extracted by substring (deliberately no JSON library) and parsed
    with `parseQuoted`: the value must end at the closing quote and stay within +/-1e6, so
    `"1,5"`, `null` or junk cannot pass as a number.
    One screen per live value: `SOLAR kW`, `CONSUMO kW`, and the meter named
    `IMPORT kW` / `EXPORT kW` / `CERO kW`. Caption in the yellow band, number at 24 pt.
    The caption replaces itself with `OBSOLETO` after 3 minutes without a good read or
    `SIN DATOS` if nothing arrived. A read is good only when HA's `last_updated` is younger
    than 180 s: a dead Envoy keeps answering 200 with the frozen value. The last good value
    stays on screen and ages per sensor; Wi-Fi reconnect each loop.
  - production and consumption graphs (`SOLAR HOY`, `CONSUM HOY`): today's total plus up
    to 25 hourly bars per series from `recorder/statistics_during_period`, every 15 minutes
    over a hand-rolled `ws://` client on 8123 (deliberately no WebSocket library). One
    socket, four queries; the command `id` must increase per connection or HA answers
    `id_reuse`.
  - five screens, 8 s each (40 s cycle).
  - on-screen text is Spanish (`CONSUMO`, `IMPORT`, `EXPORT`, `CERO`, `OBSOLETO`,
    `SIN DATOS`, `NUEVO DIA`); serial diagnostics stay English.
  - text uses FreeSansBold 9 pt (captions) and 24 pt (live numbers), 12 pt for graph
    totals. They are proportional: right-align with `getTextBounds()`, never `strlen*6`.
    Measured ink widths: `CONSUM HOY` ~125, `SOLAR kW` 94, `CONSUMO kW` 127, `IMPORT kW` 104,
    `+0.67` 113, `18.95 kWh` 114 at 12 pt. Nothing may grow without re-measuring. Live
    numbers sit at baseline 52 (24 pt ink is 33 above / 1 below: rows 19-53); the graph total sits at baseline 34 (12 pt ink 17 above: rows 17-34) so nothing crosses row 16. Text wrapping is disabled (`setTextWrap(false)`) because GFX wraps on glyph advances, not
    ink width: that split captions and could split numbers. Keep captions at or under 127 px
    ink; `band()` warns once on serial above that. Live values fall back 24 -> 18 -> 12 pt,
    graph totals 12 -> 9 pt, when their measured width exceeds 126.
  - statistics values are parsed strictly (`parseNumber`): a null, `NaN` or junk `change` fails the
    series instead of becoming 0, and each bar is positioned from its bucket `start`, not its
    array index, so a missing hour cannot shift later bars.
  - a failed statistics fetch keeps the last good series on screen; each series carries its own
    refresh timestamp and shows `OBSOLETO` after 45 min (three missed polls), `NUEVO DIA` when
    the day bucket has closed and `SIN DATOS` if it never arrived.
  - serial self-checks: `house == production + net`, and each series' hourly bars summing
    to its day total. Failures print their reason and keep the last values on screen.
  - `INVERT_DISPLAY` at the top of the sketch switches the panel to inverted video (off by
    default; the user prefers the plain look). The glass is dual-colour: rows 0-15 yellow,
    16-63 blue. The band is a caption line only — never draw across that seam.
- `tools/ha-probe.ps1` — PC-side probe, REST live kW, `-Stats` adds today's kWh and hourly
  bars via `recorder/statistics_during_period` over WebSocket. It reads the env file
  itself. Keep it token-silent and keep the non-zero exit on failure.
- `tools/make-config.ps1` — writes `config.h`; prints host and token length only. Plain
  HTTP only (`http://`), so it rejects an https `HA_URL` on purpose.
- Hard-coded entity prefix `sensor.placassolares_envoy_<serial>_` appears in both the
  sketch and the probe. If the Envoy is replaced, both need updating.
- Keep the self-check habit: new non-trivial logic (branch, loop, parser) gets one small
  serial assertion or visible on-screen test. The existing identity check is the model.

## Current state and known limits

- Both sketches compile. `HW364A_Solar` was built, flashed and verified against live HA
  (2026-11-29): flash 293432 B (~28% of 1 MB), IRAM code 28231 B, total IRAM
  60999/65536 (~93%), static RAM 37744 B of 80 KB. IRAM is the binding constraint and does
  not change when Wi-Fi connects.
- `*_energy_*_today` sensors are lifetime counters, **not** today's energy. The today screen
  uses statistics deltas over WebSocket instead. Do not "just display the today sensor" —
  that number is wrong.
- HA timezone is Europe/Madrid; hourly statistics buckets are local hours. The board has no
  clock and no timezone code: the `period:"day"` bucket for today starts at local midnight,
  and that epoch is reused as `start_time` for the `period:"hour"` query. If the newest day
  bucket has already ended (within two hours of local midnight, before HA opens today's)
  its `end` is the midnight boundary: start the hourly window there and sum the bars. Zero
  hourly buckets is a normal transient at an hour boundary and is tolerated when the day
  bucket is already known. In the fallback path (no day bucket yet) an empty series means
  there is nothing to show, so the series fails and the screen says `SIN DATOS`. The only absolute
  absolute times come from the HTTP `Date:` header: "3 days ago" for the query window, the
  ended/future bucket checks, and the `NUEVO DIA` rollover. The probe still maps to
  Windows zone id `Romance Standard Time`.
- Mid-day, statistics only hold elapsed hours: ~22 bars at 22:00 is correct, not a parse
  bug. Bars appear as the day passes; 24 is the maximum on an ordinary day and 25 on the DST
  fall-back day.
- No config portal, OTA, NTP or history buffering. Don't add them unsolicited.
- No HTTPS in the firmware: no TLS/bearer over TLS on this board. Plain LAN HTTP (and plain
  `ws://`) is a known and accepted risk, documented in `README.md`.

## Lessons this sketch already paid for

- **Fixed buffers truncate silently.** The WebSocket auth JSON was built in `auth[160]`;
  a 183-char token was cut mid-string, HA answered `auth_invalid` and all the firmware said
  was `auth failed`. It is now 384 and the reply is printed (server text only, never the
  token). `body[1400]` (one states reply) and `rx[4096]` (one statistics reply) now detect
  truncation and fail with `reply too big`, so an undersized buffer is a visible error, not
  silent corruption. Size a buffer, then check the build.
- **The WS client is deliberately shallow.** It checks for ` 101 ` but does not validate
  `Sec-WebSocket-Accept`, sends a constant `Sec-WebSocket-Key` and a fixed mask, and rejects
  64-bit frame lengths. Fine for HA on the LAN; do not reuse it over the internet.
- **Statistics need a clock only for `start_time`.** No NTP, no timezone database: the UTC
  `Date:` header of any HTTP reply gives "now", and HA's own day bucket gives local
  midnight. Anything that parses or formats local time on the board is a regression.
- **Fewer than the maximum bars is normal.** Future hours have no buckets yet, so 22 bars at 22:00 is
  the expected output and the sum still matches the day total.

## Working rules

- License is GPL-3.0-or-later (`LICENSE`). Keep it compatible: no new dependency that is not
  GPL-compatible, and do not strip the license from the sketch header.

- Verify with a real `.\arduino.ps1 compile` before claiming success; a flash/IRAM
  overflow only shows up there.
- Docs only in `README.md`; keep it in sync when behaviour changes.
- Don't touch other repos or unrelated files. No dependency or toolchain changes without
  asking.
