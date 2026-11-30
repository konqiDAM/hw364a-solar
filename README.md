# HW-364A solar monitor

Live solar power and today's hourly production on a 0.96" OLED, read from a Home Assistant
instance on the same LAN.

The board is a cheap **ESP8266 ESP-12F** (sold as HW-364A) with an SSD1306 128x64 OLED
soldered on. Firmware polls three Home Assistant sensors once a minute for live production,
house consumption and grid import/export, and every 15 minutes pulls today's energy
statistics over a WebSocket. Five screens rotate every 8 s, one fact per screen.

The glass is dual-colour: rows 0-15 are **yellow**, 16-63 blue. The band is a plain caption
line (no inverted bar, no `kW` marker of its own), and nothing is drawn across the seam. The
UI is Spanish (`CONSUMO` consumption, `IMPORT` / `EXPORT` grid direction).

Captions, values and totals use Adafruit's built-in **FreeSansBold** fonts rather than the
5x7 bitmap; only the graph hour ticks and the boot message stay on 5x7. Sizes: 9 pt for the
captions (13 px tall) and 24 pt for the live numbers. They are proportional, so alignment is
measured with `getTextBounds()` with text wrapping disabled. Numbers fall back 24 -> 18 -> 12 pt
when a value is too wide, and graph totals 12 -> 9 pt.

## What the numbers mean

`kW` is a **rate** — power flowing at this instant. `kWh` is a **quantity** — energy
accumulated since local midnight.

| Screen | Meaning |
|---|---|
| `SOLAR kW` | What the panels are producing right now |
| `CONSUMO kW` | What the house is drawing right now |
| `IMPORT kW` / `EXPORT kW` | Net flow at the meter, named: importing (buying) or exporting. `CERO kW` near zero |
| `SOLAR HOY` | Energy produced since 00:00 today |
| `CONSUM HOY` | Energy consumed since 00:00 today |

So `CONSUM HOY 18.95 kWh` means the house has used 18.95 kWh today, roughly one normal day
of oven, water heater and background load. If `SOLAR HOY` is lower than `CONSUM HOY`, the
difference came from the grid.

```
SOLAR kW               CONSUMO kW              IMPORT kW
+------------------+    +------------------+    +------------------+
|SOLAR kW          |    |CONSUMO kW        |    |IMPORT kW         |
|                  |    |                  |    |                  |
|            0.00  |    |            0.69  |    |          +0.67   |
|                  |    |                  |    |                  |
+------------------+    +------------------+    +------------------+

SOLAR HOY                    CONSUM HOY
+------------------+         +------------------+
|SOLAR HOY         |         |CONSUM HOY        |
|        14.84 kWh |         |        18.95 kWh |
|       #   #      |         |   #       #      |
|__#_#_#_#_#_#_#___|         |__#_#_#_#_#_#_#___|
|00   06   12   18 |         |00   06   12   18 |
+------------------+         +------------------+
```

The caption carries the name, the unit and (for the meter) the direction — `IMPORT kW`,
`EXPORT kW`, `CERO kW` — so nothing has to sit under the number and cross into the blue
area. Live numbers are right-aligned at 24 pt; `+0.67` is 113 px wide, which still fits. The
caption turns into `OBSOLETO` after 3 minutes without a good reading and `SIN DATOS` if
nothing ever arrived. A reading counts as good only if HA's own `last_updated` is younger
than 3 minutes: a dead Envoy keeps serving its final value with HTTP 200, so the timestamp
is the only way to tell frozen data from live data. Production below 0.05 kW is shown as 0 (night inverter/CT noise).

Each graph screen shows the day's total at 12 pt in the blue area, above one bar per returned
hourly bucket scaled to the busiest hour of that series. Each bar is placed by its bucket's
elapsed hour since local midnight, not by its position in the reply, so a missing hour
leaves a gap instead of shifting later bars; ticks and `00/06/12/18` labels follow the same
scale (on a DST day that is elapsed time, which can differ from the wall clock by an hour). Bars appear as the day
passes, so mid-morning there are fewer than 24 (25 on the DST fall-back day).

## Hardware

| | |
|---|---|
| MCU | ESP8266 ESP-12F, 1 MB flash, 64 KB SPIFFS, 2.4 GHz Wi-Fi only |
| Display | SSD1306 128x64 OLED, I2C address `0x3C` |
| SDA | GPIO14 |
| SCL | GPIO12 |
| Logic / supply | 3.3 V |
| Serial | 115200 baud, USB-serial on COM3 here |

The stock Arduino examples for this board assume `SDA = GPIO4 / SCL = GPIO5` (D2/D1).
On this board the OLED is on **GPIO14 / GPIO12** instead, which is why every sketch calls
`Wire.begin(14, 12)`.

## How the data path works

1. Home Assistant at `http://<ha-host>:8123` (plain HTTP and plain `ws://` on the LAN)
   exposes the Envoy sensors as `sensor.placassolares_envoy_<serial>_*`.
2. **Live kW, REST.** The firmware does three `GET /api/states/<entity>` calls per minute
   with an `Authorization: Bearer <token>` header. No JSON library: each reply carries one
   `"state":"<number>"` field, which is extracted with a substring search and parsed strictly
   (`strtod` + terminator check), so `null`, `NaN` or junk is an error rather than a zero.
3. **Today, WebSocket statistics.** Every 15 minutes it opens
   `ws://<ha-host>:8123/api/websocket`, authenticates with the same token and sends
   `recorder/statistics_during_period` four times, a day and an hour query for
   `sensor.placassolares_envoy_<serial>_energy_production_today` and the same pair for
   `..._energy_consumption_today`:

   - `period:"day"` over the last 3 days. The last bucket is today; its `start` epoch is
     **local midnight** in HA's timezone. For up to two hours after midnight HA may still
     return yesterday's ended bucket: its `end` is then used as today's midnight and the
     hourly changes are summed, and if there are no hourly buckets the series fails rather
     than showing a zero. Older ended buckets are rejected as `day bucket stale`.
   - `period:"hour"` with that epoch as `start_time`. The reply is therefore exactly
     today's local hours, one `change` value each.

   That day-bucket epoch is the whole timezone trick: the board never needs a timezone
   database, it only reuses the epoch HA already computed. The one absolute time it needs
   is now, taken from the UTC `Date:` header of an HTTP reply, which also decides "3 days
   ago", the bucket-age checks and `NUEVO DIA`.

4. No WebSocket or JSON library. The client is a handshake, masked text frames, 16-bit
   payload lengths and fragmented messages; replies are scanned for `"start":` and
   `"change":` substrings. A general-purpose WebSocket + JSON library does not fit the
   remaining IRAM, and the replies are small and fixed-shape.

5. It cycles five screens (three live values, two graphs) every 8 s, and prints self-checks
   on serial: `house == production + net` within CT noise, and each series' hourly bars
   summing to its day total.

```
prod 0.000  house 0.783  net +0.780 kW  drift 0.003 OK
prod day 14.84 kWh  23 bars  sum 14.84  OK
cons day 18.95 kWh  23 bars  sum 18.95  OK
```

Grid is `+` when importing, `-` when exporting. Failed readings and statistics attempts are
logged on serial (`power[1] failed: sensor stale`, `stats note: ...`). On the glass the last
good series stays for up to 45 minutes, then `OBSOLETO` (or `NUEVO DIA` at rollover); a
series that never loaded shows `SIN DATOS`.

## Repo layout

```
arduino.ps1                       portable arduino-cli wrapper (all state in .arduino\)
firmware/HW364A_Hello/            minimal sketch: init the OLED, print "Hello HW-364A"
firmware/HW364A_Solar/            the real sketch: five screens, REST + minimal WS client
tools/ha-probe.ps1                PC-side probe: live kW, -Stats for today's kWh + hourly bars
tools/make-config.ps1             generates firmware/HW364A_Solar/config.h from .secrets\ha.env
.secrets/ha.env                   local only, git-ignored (HA URL, token, Wi-Fi)
```

Not in the repo on purpose: `.arduino\` (ESP8266 core + toolchain, ~600 MB) and
`tools\arduino-cli.exe`. Restore them as below.

## Setup

Windows with PowerShell 5.1.

### 1. Toolchain

Download `arduino-cli.exe` (1.x) into `tools\`, then do the one-time init:

```powershell
.\tools\arduino-cli.exe config init --dest-dir .\.arduino
.\arduino.ps1 config add board_manager.additional_urls https://arduino.esp8266.com/stable/package_esp8266com_index.json
.\arduino.ps1 core update-index
.\arduino.ps1 core install esp8266:esp8266@3.1.2
.\arduino.ps1 lib install "Adafruit SSD1306" "Adafruit GFX Library" "Adafruit BusIO"
```

`arduino.ps1` points data, downloads, user dir and build dir at `.arduino\`, so nothing
leaks into `%LOCALAPPDATA%`. Verified with core 3.1.2 and Adafruit SSD1306 2.5.17,
GFX 1.13.0, BusIO 1.17.4.

### 2. Secrets

Create `.secrets\ha.env` (git-ignored, never commit it):

```ini
HA_URL=http://homeassistant.local:8123
HA_TOKEN=PASTE_TOKEN_HERE
WIFI_SSID=your-2.4ghz-ssid
WIFI_PASS=your-password
```

The token comes from your HA profile: *Security -> Long-lived access tokens*. A
non-admin token is enough for everything used here.

### 3. Generate the firmware header

```powershell
.\tools\make-config.ps1
```

Writes `firmware\HW364A_Solar\config.h` (`WIFI_SSID`, `WIFI_PASS`, `HA_HOST`, `HA_PORT`,
`HA_TOKEN`) and prints the host plus the token length, never the token. The header is
git-ignored and regenerated by this script; do not edit it by hand.

### 4. Build and flash

```powershell
.\arduino.ps1 board list
.\arduino.ps1 compile --fqbn esp8266:esp8266:generic:eesz=1M64 .\firmware\HW364A_Solar
.\arduino.ps1 compile --upload -p COM3 --fqbn esp8266:esp8266:generic:eesz=1M64 .\firmware\HW364A_Solar
.\arduino.ps1 monitor -p COM3 -c baudrate=115200
```

`eesz=1M64` is 1 MB flash / 64 KB SPIFFS. Measured for the solar sketch: 293688 B flash
(28% of 1 MB), 60999 B IRAM (93% of 65536, 28231 B of it code), 37816 B static RAM of 80 KB.
IRAM is the tight one — it does not change when Wi-Fi connects, so it is effectively a
fixed budget held mostly by the ESP8266 core and SDK; sketch code lives in flash but some
routines are IRAM-resident, and static buffers live in DRAM. Adding a *library* is what can
push IRAM past the link limit.

## PC-side probe

Reads `.secrets\ha.env` itself and never prints the token. Non-zero exit on failure, so it
can gate firmware work.

```powershell
.\tools\ha-probe.ps1           # live power, REST
.\tools\ha-probe.ps1 -Stats    # + today's kWh totals and hourly bars, WebSocket
```

Sample from this lab just after midnight (one bucket so far, so its bar is full width; this
machine is es-ES, hence the decimal commas and `net` without a sign):

```
prod     0,022 kW   (36 s old)
house    0,867 kW   (36 s old)
net      0,823 kW   (36 s old)
OK     house = production + net (drift 0,022 kW)
NOTE   production 0,022 kW reads as zero below 0.05 (inverter/CT night noise)

solar produced today (1 hourly buckets, from 00:00 Madrid): 0,03 kWh
00  ########################################    0,03

house consumed today (1 hourly buckets, from 00:00 Madrid): 0,84 kWh
00  ########################################    0,84
```

`-Stats` reports `STALE` for sensors older than 3 minutes and `WARN` when the three live
values disagree by more than 0.05 kW.

## Security notes

- `.secrets/`, `firmware/*/config.h`, `.arduino/` and `tools/arduino-cli.exe` are
  git-ignored. Nothing in this repo contains a token or a password.
- The firmware talks to HA over **plain HTTP** and **plain `ws://` on port 8123**, all
  inside the LAN. The token crosses the network unencrypted both as a Bearer header and in
  the WebSocket auth message, and HA must be reachable by IP/hostname (no cloud). That is an
  accepted risk for a home LAN only. HTTPS/WSS would need a TLS stack plus a CA bundle on
  the ESP8266, which does not fit next to the rest of the sketch.
- A non-admin long-lived token is sufficient: read state via REST, read statistics via
  WebSocket. No service calls, no admin endpoints.
- Anyone holding the token can read every entity HA knows. Rotate it in HA if a device
  with `config.h` on it goes missing.

## Not implemented yet

- **Grid graph.** Production and consumption are charted; grid import/export is a live
  number only.
- **History buffering.** The board shows today's statistics as HA has them and stores
  nothing itself; after a reboot it re-reads HA, and there are no past days.
- **Grid totals.** Neither the firmware nor the probe reports today's grid import/export
  energy; `ha-probe.ps1 -Stats` charts production and consumption only.
- No config portal, no NTP clock, no OTA. The only clock is the `Date:` header of an HTTP
  reply: it supplies "3 days ago", the ended/future bucket checks and the `NUEVO DIA`
  rollover, and nothing else.

## License

GPL-3.0-or-later. The full text is in [LICENSE](LICENSE).

© 2026 konqiDAM. This program is distributed in the hope that it will be useful, but
WITHOUT ANY WARRANTY; without even the implied warranty of MERCHANTABILITY or FITNESS FOR A
PARTICULAR PURPOSE. See the license for details.
