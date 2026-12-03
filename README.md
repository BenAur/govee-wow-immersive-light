# GoveeWoWSync

Drives your Govee H2800 Monitor Light Bar from **WoW game state** (biome + current spell), with no DreamView and nothing visible on screen.

```
WoW addon (BiomeCastSync)          govee_sync.py                H2800
reads casts + zone via API  ->  paints 4x4 px color dots  ->  samples those pixels  ->  smooths  ->  Govee LAN UDP
```

## Why this design

WoW's addon sandbox has no network or file output, so the addon encodes game state as
two tiny color dots. A 4x4 px dot in a screen corner is invisible during play, and
because this service (not DreamView) does the sampling, it can read exact pixels
instead of big averaged regions.

- **Biome dot** (top): the sky color of your current zone, day or night
  (Elwynn day blue, Elwynn night dark blue, Tanaris haze, Duskwood gloom, ...).
  Dungeons and raids are a neutral gray.
- **Cast dot** (bottom): spell color while casting (Frostbolt blue, Pyroblast
  orange, ...). Instant spells have no cast bar, so their color lingers for
  the GCD after the cast succeeds (`/bcs flash <sec>`, default 1.5s).

## Segments (v1.3)

The H2800's wall-wash light has 8 segments (numbered 1-8). By default:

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

## Calibrate (one time, automatic)

1. In WoW: `/bcs micro` (dots shrink to 4 px).
2. Move them somewhere quiet: `/bcs move`, drag, `/bcs lock`.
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

## Protocol (why the first version didn't work)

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

Overall power/brightness still use the plain JSON `turn` / `brightness` commands.

## Tuning (config.json)

| Key | Meaning |
|---|---|
| `biome_mask` | segments that always show the biome color |
| `cast_mask` | segments that switch to the spell color while casting |
| `brightness` | 0-100 sent to the light |
| `ema` | smoothing; 0.35 = gentle fades, 0.65 = snappy (new default) |
| `cast_blend` | 0.75 = cast color dominates while casting |
| `idle_threshold` | how bright the cast dot must be to count as "casting" |
| `poll_ms` / `send_ms` | sampling rate and LAN command rate limit (40/80 new defaults) |
| `combined_frames` | `false` = one datagram per frame (H2800), `true` = both in one |
| `monitor` | 1-based monitor index (1 = primary) |

**Upgrading from v1.2?** Your `config.json` keeps its old values. For the new
segment split you need nothing (missing keys are filled automatically), but
edit `"ema": 0.65` for the faster color changes, and remove the old
`segment_mask` key if present (unused now).

## Debug helpers

- `--calibrate`: auto-locate dots (run `/bcs calib` in WoW first)
- `--sample`: print the current dot colors once
- `--test RRGGBB`: send one solid color
- `--frame "33 05 15 01 ff 00 00 00 00 00 00 00 00 ff 00"`: send any raw frame
- `--off`: turn the light off (also stops any running scene)
- `--scan`: discover Govee devices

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
