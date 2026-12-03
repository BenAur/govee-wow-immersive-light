# GoveeWoWSync

Drives your Govee H2800 Monitor Light Bar from **WoW game state** (biome + current spell), with no DreamView app and nothing visible on screen.

```
WoW addon (BiomeCastSync)          govee_sync.py                H2800
reads casts + zone via API  ->  paints 4x4 px color dots  ->  samples those pixels  ->  smooths  ->  Govee LAN UDP
```

## Why this design

**WoW cannot share data outside the game**: the addon sandbox has no network
access and no file output, so the addon cannot send anything to the light or
to any other program directly. Instead it encodes game state as two tiny color
dots on the screen. A 4x4 px dot in a screen corner is invisible during play,
and because this service (not DreamView) does the sampling, it can read exact
pixels instead of big averaged regions.

By default the service talks to the light with the **DreamView `razer`
streaming protocol** (`"protocol": "razer"` in `config.json`) — one UDP packet
carries all segment colors at once, so updates are fast and nothing is dropped.
Despite the name there is no Razer involved: `razer` is just the LAN command
word that Govee Desktop's DreamView uses. The older ptReal frame protocol is
still available as a fallback (`"protocol": "ptreal"`), see [Protocol](#protocol).

- **Biome dot** (top): the sky color of your current zone with a smooth
  day/night gradient, a warm glow at dawn (5-7) and dusk (17-19), a weather
  tint in rainy/foggy/plagued/snowy zones, and a warm dim cast when you are
  indoors (Elwynn day blue, Elwynn night dark blue, Tanaris haze, Duskwood
  gloom, ...). Dungeons and raids are a neutral gray.
- **Cast dot** (bottom): spell color while casting (Frostbolt blue, Pyroblast
  orange, ...). Instant spells have no cast bar, so their color lingers for
  the GCD after the cast succeeds (`/bcs flash <sec>`, default 1.5s).

## Segments (ptReal fallback)

In `ptreal` mode the H2800's wall-wash light has 8 segments (numbered 1-8). By default:

- Segments **1, 2, 3, 6, 7, 8** show the biome color (`biome_mask`).
- Segments **4, 5** (the center pair) show the biome color when idle and the
  spell color while casting or during the instant-flash window (`cast_mask`).

Both frames go out as **two separate UDP datagrams**: the H2800 only honors the
first frame per ptReal datagram, so packing both into one command array made the
cast color silently disappear. The center pair is chosen by bits, so it stays
the center even if the light's segment order is mirrored.

## Install

1. **Addon**: copy `BiomeCastSync/` into `World of Warcraft\_wow_forever_\Interface\AddOns\`
   (or `_retail_` on the retail client).
2. **Service**: install Python 3.10+ from python.org (check "Add to PATH"), then:
   ```
   pip install -r requirements.txt
   ```
3. **Find the light**: `python govee_sync.py --scan` (should print the H2800's IP;
   set `device_ip` in `govee_sync/config.json` accordingly — the file is created
   with defaults the first time you run the script).
4. **Close the Govee Desktop app** while running this, so two controllers don't
   fight over the light.

## CLI flags

```
python govee_sync.py                # run the main loop (play!)
python govee_sync.py --scan         # discover Govee devices on the LAN
python govee_sync.py --calibrate    # auto-locate the dots (experimental)
python govee_sync.py --sample       # print the current dot colors once
python govee_sync.py --test RRGGBB  # send one solid color and exit
python govee_sync.py --off          # turn the light off (stops any scene)
python govee_sync.py --frame "33 05 15 01 ff 00 00 00 00 00 00 00 00 ff 00"
                                    # send any raw ptReal frame
python govee_sync.py --dump FILE.png
                                    # save a full monitor capture to PNG
python govee_sync.py --razer [N]    # probe DreamView stream mode with N segments
python govee_sync.py --razer-map    # paint a rainbow across the segments
```

## Calibrate (one time) — ⚠ experimental

Automatic calibration (`--calibrate`) is **experimental** — it did not work
reliably on every setup. If it fails, set `biome_dot` / `cast_dot` manually
from the coordinates printed by `/bcs pos` in WoW (remember the config uses
WoW's bottom-left origin, `dot_size` in px).

1. In WoW: `/bcs micro` (dots shrink to 4 px).
2. Move them somewhere quiet: `/bcs move`, drag, `/bcs lock` — or set an exact spot with `/bcs at <x> <y>` (WoW screen coords, bottom-left origin) or `/bcs corner topright|topleft|bottomleft|bottomright`. `/bcs reset` restores the default.
3. In WoW: `/bcs calib` — the dots turn **magenta/cyan**.
4. Run:
   ```
   python govee_sync.py --calibrate
   ```
   It scans your screen, finds the dots, and writes the correct coordinates into
   `config.json` itself. No manual coordinate math, immune to Windows display
   scaling.
5. In WoW: `/bcs calib` again — back to live colors.
6. Verify: `python govee_sync.py --sample` while idle should show the cast dot
   at roughly `(8,8,8)`.

## Run

```
python govee_sync.py
```

Play. The wall wash follows your zone; casting a spell tints it with the spell's
school color; stopping returns it to the biome color.

## Protocol

Two LAN protocols are supported; **`razer` (DreamView streaming) is the
default** because it is fast and lossless on the H2800. Set
`"protocol": "ptreal"` in `config.json` to use the frame-based fallback.

### 1. DreamView `razer` streaming (default)

This is the stream mode Govee Desktop's DreamView uses — `razer` is just the
command word, nothing to do with Razer hardware. Wrapped in base64:

    {"msg":{"cmd":"razer","data":{"pt":"<base64>"}}}

- **Activate stream mode**: `BB 00 01 B1 01 <xor>` (deactivate: `... B1 00 <xor>`)
- **Paint all segments at once**: `BB 00 <len> B0 <stretch> <N> <RGB>×N <xor>`

One packet carries every segment color, applied as a continuous stream, so
there is no per-command busy/drop — much faster than ptReal. By default
`razer_segments` = 16 (8 front ambient + 8 rear wall-wash) and the cast color
goes to the center pair of each block, `razer_cast_segments` = `[3, 4, 11, 12]`.
Power and brightness still use the plain JSON `turn` / `brightness` commands.

### 2. ptReal binary frames (fallback)

The H2800 does NOT accept the classic ptReal `{"hex": "RRGGBB"}` payload.
It uses Govee's binary frame protocol: 20-byte frames (19 bytes zero-padded
plus an XOR checksum), base64-encoded, wrapped in ptReal:

    {"msg":{"cmd":"ptReal","data":{"command":["<base64 frame>"]}}}

The segment color frame is `33 05 15 01 RR GG BB 00 00 00 00 00 MM0 MM1 MM2`
with a 3-byte little-endian 17-bit segment mask. H2800 masks:

| Target            | Mask       | config value |
|-------------------|------------|--------------|
| Wall-wash (rear)  | `00 ff 00` | `[0, 255, 0]` |
| Ambient (front)   | `ff 00 00` | `[255, 0, 0]` |
| Desk light        | `00 00 01` | `[0, 0, 1]` |
| Everything        | `ff ff 01` | `[255, 255, 1]` |

The 8 wall segments are bits 8-15 of the mask (segment 1 = bit 8 ... segment 8 =
bit 15). The defaults split them:

| Group | Segments | Mask | config value |
|---|---|---|---|
| `biome_mask` | 1,2,3,6,7,8 | `00 e7 00` | `[0, 231, 0]` |
| `cast_mask` | 4,5 (center) | `00 18 00` | `[0, 24, 0]` |

Both frames go out as **two separate UDP datagrams** (`combined_frames: false`):
the H2800 only honors the first frame per ptReal datagram, so packing both into
one command array made the cast color silently disappear. Packets also need
pacing (`send_ms` / `frame_gap_ms`) — a packet arriving while the light is busy
is silently dropped.

## Tuning (config.json)

| Key | Meaning |
|---|---|
| `protocol` | `"razer"` = DreamView streaming (**default**), `"ptreal"` = binary frames |
| `razer_segments` | segment count for the razer stream (16 = front 8 + rear 8) |
| `razer_cast_segments` | razer segments that show the cast color (default `[2,3,4,5,11,12]` = 4 middle front + center pair rear) |
| `cast_dim_rear` | rear-segment cast brightness multiplier; 0.45 = dim wall-wash, front stays full |
| `biome_mask` | segments that always show the biome color (ptreal mode) |
| `cast_mask` | segments that switch to the spell color while casting (ptreal mode) |
| `brightness` | 0-100 sent to the light |
| `ema` | smoothing for the cast channel; 0.35 = gentle fades, 0.65 = snappy (new default) |
| `biome_ema` | slower smoothing for the biome/ambiance channel; 0.35 = dreamy drifts (default) |
| `cast_blend` | 0.75 = cast color dominates while casting |
| `idle_threshold` | how bright the cast dot must be to count as "casting" |
| `poll_ms` / `send_ms` | sampling rate and LAN command rate limit (40/80 new defaults) |
| `combined_frames` | `false` = one datagram per frame (H2800), `true` = both in one |
| `monitor` | 1-based monitor index (1 = primary) |

**Upgrading from v1.2?** Your `config.json` keeps its old values. For the new
segment split you need nothing (missing keys are filled automatically), but
edit `"ema": 0.65` for the faster color changes, and remove the old
`segment_mask` key if present (unused now).

## Troubleshooting

- **Light ignores commands**: re-check the IP (router client list), re-run
  `--scan`, make sure "LAN Control" is enabled in the Govee Home app, and close
  the Govee Desktop app.
- **Colors stuck/wrong**: run `--sample` while casting; if the cast dot reads
  ~(8,8,8) when idle and a bright color when casting, the aim is right.
- **Calibration not finding dots**: make sure `/bcs calib` is active right now
  (dots magenta/cyan), the game window is visible on the sampled monitor, and
  nothing covers the dots.
- Everything here is ToS-safe: the addon only reads game APIs and draws pixels;
  the service only reads your own screen and talks to your own light.

## License

GPL-3.0-or-later — see [LICENSE](LICENSE). `config.json` (your local device IP
and calibrated dot coordinates) is generated locally and never committed.
