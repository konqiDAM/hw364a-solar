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
- `firmware/HW364A_Solar/` — the real sketch: 3 REST `GET /api/states/<entity>` calls per
  60 s, Bearer token, one `"state":"<number>"` field extracted by substring (deliberately
  no JSON library), `STALE` after 3 minutes without a good read, Wi-Fi reconnect each
  loop, serial self-check `house == production + net`.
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
  (2026-11-29): flash 262396 B (25%), IRAM 60931 B (92%), RAM 36%. IRAM is the binding
  constraint and does not change when Wi-Fi connects.
- `*_energy_*_today` sensors are lifetime counters, **not** today's energy. Today's totals
  and hourly bars require statistics deltas over WebSocket and currently exist only in
  `ha-probe.ps1 -Stats`. Do not "just display the today sensor" — that number is wrong.
- HA timezone is Europe/Madrid; hourly statistics buckets are local hours, day graph =
  24 points. The probe maps that to Windows zone id `Romance Standard Time`.
- No config portal, OTA, NTP or history buffering. Don't add them unsolicited.
- No HTTPS in the firmware: no TLS/bearer over TLS on this board. Plain LAN HTTP is a
  known and accepted risk, documented in `README.md`.

## Working rules

- Verify with a real `.\arduino.ps1 compile` before claiming success; a flash/IRAM
  overflow only shows up there.
- Docs only in `README.md`; keep it in sync when behaviour changes.
- Don't touch other repos or unrelated files. No dependency or toolchain changes without
  asking.
