#!/usr/bin/env python3
# GoveeWoWSync - drives a Govee H2800 Monitor Light Bar from WoW game state.
# Copyright (C) 2025 BenAur
#
# This program is free software: you can redistribute it and/or modify
# it under the terms of the GNU General Public License as published by
# the Free Software Foundation, either version 3 of the License, or
# (at your option) any later version.
#
# This program is distributed in the hope that it will be useful,
# but WITHOUT ANY WARRANTY; without even the implied warranty of
# MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
# GNU General Public License for more details.
#
# You should have received a copy of the GNU General Public License
# along with this program.  If not, see <https://www.gnu.org/licenses/>.
"""
GoveeWoWSync - drives a Govee H2800 Monitor Light Bar from BiomeCastSync's screen dots.

Pipeline: WoW addon paints two tiny color dots (biome + cast) ->
           this service samples those exact pixels with mss ->
           smooths, blends, and sends Govee LAN UDP commands to the light.

Setup (calibration is automatic):
  1. In WoW: /bcs micro
  2. In WoW: /bcs calib        (dots turn magenta/cyan)
  3. python govee_sync.py --calibrate   (finds the dots, writes config.json)
  4. In WoW: /bcs calib        (back to live colors)
  5. python govee_sync.py

H2800 protocol notes:
  The H2800 does NOT accept the classic {"hex": "RRGGBB"} ptReal payload.
  It uses Govee's binary frame protocol: 20-byte frames (19 bytes zero-padded
  + XOR checksum), base64-encoded, sent as:
    {"msg":{"cmd":"ptReal","data":{"command":["<base64>"]}}}
  Segment color frame (hardware-verified on Govee RGBIC models):
    33 05 15 01 RR GG BB 00 00 00 00 00 MM0 MM1 MM2
  Segment masks for the H2800 (little-endian 17-bit):
    wall-washing (rear): 00 ff 00   <- 8 segments, bits 8-15
    ambient (front):     ff 00 00   <- 8 segments, bits 0-7
    desk light:          00 00 01
    everything:          ff ff 01
  Two-color updates (biome on most segments, cast on the center pair)
  send both frames, each as its own ptReal datagram (the H2800 only honors
  the first frame per datagram). Default masks (segments numbered 1-8,
  mirrored on the front ambient and rear wall-wash lights):
    biome_mask e7 e7 00 -> segments 1,2,3,6,7,8, front AND rear
    cast_mask  18 18 00 -> segments 4,5 (center pair), front AND rear
  PACING: each ptReal packet keeps the light busy for a moment, and a packet
  arriving while it is busy is silently dropped (community-tested on the
  same segment-command family: 50ms spacing loses packets, 100ms loses
  ~1 in 9, 150ms loses none). So updates are paced (send_ms) and the two
  frames of a cycle are separated by frame_gap_ms. Flooding the light makes
  it slower, not faster.
  Overall power/brightness also accept the plain JSON "turn"/"brightness" commands.
"""

import argparse
import base64
import colorsys
import json
import socket
import sys
import time
from pathlib import Path

try:
    import mss
except ImportError:
    mss = None

CONFIG_PATH = Path(__file__).with_name("config.json")

DEFAULT_CONFIG = {
    "device_ip": "192.168.0.122",
    "device_port": 4003,
    "biome_dot": [1836, 32],     # replaced by --calibrate
    "cast_dot": [1836, 26],      # replaced by --calibrate
    "dot_size": 4,               # px, matches /bcs micro
    "poll_ms": 25,
    "send_ms": 100,              # pace LAN commands: the H2800 silently drops
    "frame_gap_ms": 50,          # packets that arrive while it is busy
    "brightness": 60,            # 0-100 sent to the light
    "ema": 0.85,                 # smoothing for the cast channel (higher = snappier, 1.0 = instant)
    "biome_ema": 0.35,           # slower smoothing for the biome/ambiance channel (lower = dreamier drifts)
    "cast_blend": 0.75,          # how much the cast color overrides biome
    "idle_threshold": 24,       # avg channel value below this = not casting
    "monitor": 1,                # 1-based monitor index (1 = primary)
    # Segment bits 0-7 = front ambient, bits 8-15 = rear wall-wash (1-8 each).
    "biome_mask": [0xE7, 0xE7, 0x00],  # segments 1,2,3,6,7,8 front + rear
    "cast_mask": [0x18, 0x18, 0x00],   # segments 4,5 (center pair) front + rear
    "combined_frames": False,          # True = both frames in one datagram (H2800: keep False)
    # DreamView "razer" streaming: one packet per update with ALL segment
    # colors, no per-command busy/drop. Much faster than ptReal.
    "protocol": "razer",               # "razer" (fast) or "ptreal" (fallback)
    "razer_segments": 16,              # front 8 + rear 8
    "razer_cast_segments": [2, 3, 4, 5, 11, 12],  # front: 4 middle; rear: center pair
    "cast_dim_rear": 0.45,              # rear cast color brightness (front stays full)
}


def load_config():
    if not CONFIG_PATH.exists():
        CONFIG_PATH.write_text(json.dumps(DEFAULT_CONFIG, indent=2))
        print(f"Created {CONFIG_PATH.name} with defaults - edit it, then rerun.")
    cfg = dict(DEFAULT_CONFIG)
    cfg.update(json.loads(CONFIG_PATH.read_text()))
    return cfg


def save_config(cfg):
    CONFIG_PATH.write_text(json.dumps(cfg, indent=2))


# ---------------------------------------------------------------- Govee LAN
def build_frame(data: bytes) -> str:
    """Pad a frame to 19 bytes, append XOR checksum, base64-encode."""
    frame = bytearray(data)
    if len(frame) > 19:
        raise ValueError("frame too long: %d bytes" % len(frame))
    frame += b"\x00" * (19 - len(frame))
    checksum = 0
    for b in frame:
        checksum ^= b
    frame.append(checksum)
    return base64.b64encode(bytes(frame)).decode()


def hex_to_bytes(s: str) -> bytes:
    return bytes.fromhex(s.replace(" ", "").replace(":", ""))


class GoveeLan:
    def __init__(self, ip, port=4003):
        self.ip = ip
        self.port = port
        self.sock = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)

    def send(self, payload):
        self.sock.sendto(json.dumps(payload).encode(), (self.ip, self.port))

    def send_frame(self, data: bytes):
        """Send one binary frame wrapped in ptReal (the H2800's command path)."""
        self.send({"msg": {"cmd": "ptReal",
                           "data": {"command": [build_frame(data)]}}})

    def send_frames(self, datas):
        """Send several binary frames in ONE ptReal datagram."""
        self.send({"msg": {"cmd": "ptReal",
                           "data": {"command": [build_frame(d) for d in datas]}}})

    @staticmethod
    def segment_color_frame(r, g, b, mask=(0x00, 0xFF, 0x00)):
        """Segment color frame: 33 05 15 01 R G B 00*5 <mask LE>."""
        return bytes([0x33, 0x05, 0x15, 0x01, r, g, b,
                      0x00, 0x00, 0x00, 0x00, 0x00,
                      mask[0], mask[1], mask[2]])

    def set_segment_color(self, r, g, b, mask=(0x00, 0xFF, 0x00)):
        self.send_frame(self.segment_color_frame(r, g, b, mask))

    def set_two_colors(self, r1, g1, b1, mask1, r2, g2, b2, mask2, combined=False, gap=0.0):
        """Two segment groups, two colors. The H2800 only honors the first
        frame per ptReal datagram, so each frame goes out as its own datagram,
        separated by `gap` seconds: each ptReal packet keeps the light busy
        for a moment, and a packet arriving while it is busy is silently
        dropped (community-tested: 50ms spacing loses packets, 150ms none)."""
        f1 = self.segment_color_frame(r1, g1, b1, mask1)
        f2 = self.segment_color_frame(r2, g2, b2, mask2)
        if combined:
            self.send_frames([f1, f2])
        else:
            self.send_frame(f1)
            if gap:
                time.sleep(gap)
            self.send_frame(f2)

    def set_brightness(self, value):
        self.send({"msg": {"cmd": "brightness", "data": {"value": int(value)}}})

    # ---------------- DreamView "razer" stream protocol ----------------
    # What Govee Desktop's DreamView uses: one packet carries ALL segment
    # colors, applied as a continuous stream (no per-command busy/drop).
    @staticmethod
    def _razer_frame(data) -> bytes:
        payload = bytearray(data)
        checksum = 0
        for b in payload:
            checksum ^= b
        payload.append(checksum)
        return bytes(payload)

    def send_razer(self, data: bytes):
        self.send({"msg": {"cmd": "razer",
                           "data": {"pt": base64.b64encode(data).decode()}}})

    def razer_activate(self):
        """Enter stream mode: BB 00 01 B1 01 <xor>."""
        self.send_razer(self._razer_frame([0xBB, 0x00, 0x01, 0xB1, 0x01]))

    def razer_deactivate(self):
        """Leave stream mode: BB 00 01 B1 00 <xor>."""
        self.send_razer(self._razer_frame([0xBB, 0x00, 0x01, 0xB1, 0x00]))

    def razer_colors(self, rgb, segments, stretch=False):
        """Stream colors: BB 00 <len> B0 <stretch> <N> <RGB>*N <xor>."""
        payload = [0xBB, 0x00, 2 + 3 * segments, 0xB0,
                   0x01 if stretch else 0x00, segments]
        self.send_razer(self._razer_frame(payload + list(rgb)))

    def turn(self, on=True):
        self.send({"msg": {"cmd": "turn", "data": {"value": 1 if on else 0}}})

    def scan(self, timeout=2.0):
        """Broadcast discovery: returns the first device that answers."""
        s = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
        s.setsockopt(socket.SOL_SOCKET, socket.SO_BROADCAST, 1)
        s.bind(("", 4002))
        s.settimeout(timeout)
        s.sendto(b'{"msg":{"cmd":"scan","data":{}}}', ("255.255.255.255", 4001))
        try:
            data, addr = s.recvfrom(2048)
            return addr[0], json.loads(data)
        except socket.timeout:
            return None, None
        finally:
            s.close()


# ---------------------------------------------------------------- Calibration
def find_dots(px, w, h):
    """Scan raw RGB bytes for the calibration pattern: a solid magenta block
    with a solid cyan block a few px below it. Measures the ACTUAL block
    geometry (any size 2-200px, any gap 1-9px) instead of assuming it.
    Returns {'biome': (x0,y0,x1,y1), 'cast': (x0,y0,x1,y1)} or None."""
    def at(x, y):
        i = (y * w + x) * 3
        return px[i], px[i + 1], px[i + 2]

    def is_mag(x, y):
        r, g, b = at(x, y)
        return r > 170 and g < 100 and b > 170

    def is_cyn(x, y):
        r, g, b = at(x, y)
        return r < 100 and g > 170 and b > 170

    for y in range(h):
        for x in range(w):
            if not is_mag(x, y):
                continue
            if y > 0 and is_mag(x, y - 1):
                continue  # not the top row of the block
            # measure the magenta block
            y0 = y1 = y
            while y1 + 1 < h and is_mag(x, y1 + 1):
                y1 += 1
            x0 = x1 = x
            while x0 - 1 >= 0 and is_mag(x0 - 1, y0):
                x0 -= 1
            while x1 + 1 < w and is_mag(x1 + 1, y0):
                x1 += 1
            bw, bh = x1 - x0 + 1, y1 - y0 + 1
            if bw < 2 or bh < 2 or bw > 200 or bh > 200 or abs(bw - bh) > 3:
                continue
            # find the cyan block below (gap of 1-9 px)
            cy0 = None
            gy = y1 + 1
            while gy < y1 + 10 and gy < h:
                if is_cyn(x0, gy) or is_cyn(x, gy) or is_cyn(x1, gy):
                    cy0 = gy
                    break
                gy += 1
            if cy0 is None:
                continue
            # measure the cyan block
            cy1 = cy0
            while cy1 + 1 < h and is_cyn(x, cy1 + 1):
                cy1 += 1
            cx0 = cx1 = x
            while cx0 - 1 >= 0 and is_cyn(cx0 - 1, cy0):
                cx0 -= 1
            while cx1 + 1 < w and is_cyn(cx1 + 1, cy0):
                cx1 += 1
            cw, ch = cx1 - cx0 + 1, cy1 - cy0 + 1
            if cw < 2 or ch < 2 or abs(cw - ch) > 3:
                continue
            return {"biome": (x0, y0, x1, y1), "cast": (cx0, cy0, cx1, cy1)}
    return None


def calibrate(cfg):
    if mss is None:
        print("Missing dependency: pip install mss")
        return False
    print("Scanning for calibration dots (magenta/cyan)...")
    with mss.mss() as sct:
        mon = sct.monitors[cfg["monitor"]]
        img = sct.grab(mon)
    w, h = img.size
    found = find_dots(img.rgb, w, h)
    if not found:
        print("Calibration dots NOT found. Check:")
        print("  1. In WoW, run:  /bcs calib   (dots must be magenta/cyan right now)")
        print("  2. The WoW window is on the monitor you're sampling (config 'monitor')")
        print("  3. Nothing covers the dots, and the game is visible (not minimized)")
        return False

    bx0, by0, bx1, by1 = found["biome"]
    cx0, cy0, cx1, cy1 = found["cast"]
    size = max(bx1 - bx0 + 1, by1 - by0 + 1)
    # Convert block centers to WoW coordinates (origin bottom-left).
    biome = [(bx0 + bx1) // 2, h - (by0 + by1) // 2]
    cast = [(cx0 + cx1) // 2, h - (cy0 + cy1) // 2]
    cfg["biome_dot"] = biome
    cfg["cast_dot"] = cast
    cfg["dot_size"] = size
    save_config(cfg)
    print(f"Found the dots on a {w}x{h} monitor:")
    print(f"  biome block: screen x {bx0}..{bx1}, y {by0}..{by1} ({bx1-bx0+1}px)")
    print(f"  cast block:  screen x {cx0}..{cx1}, y {cy0}..{cy1} ({cx1-cx0+1}px)")
    print(f"Wrote config.json:")
    print(f'  "biome_dot": {biome}')
    print(f'  "cast_dot":  {cast}')
    print(f'  "dot_size":  {size}')
    print("Now run  /bcs calib  in WoW again to go back to live colors, then:")
    print("  python govee_sync.py --sample   (cast dot should read ~(8,8,8) when idle)")
    print("  python govee_sync.py            (play!)")
    return True


# ---------------------------------------------------------------- Sampler
class DotSampler:
    def __init__(self, cfg):
        self.sct = mss.mss()
        mon = self.sct.monitors[cfg["monitor"]]
        self.mon_h = mon["height"]
        size = cfg["dot_size"]
        # WoW origin is bottom-left; mss origin is top-left.
        bx, by = cfg["biome_dot"]
        cx, cy = cfg["cast_dot"]
        self.biome_box = {"left": bx - size // 2, "top": self.mon_h - by - size // 2,
                          "width": size, "height": size}
        self.cast_box = {"left": cx - size // 2, "top": self.mon_h - cy - size // 2,
                         "width": size, "height": size}

    def _avg(self, box):
        img = self.sct.grab(box)
        r = g = b = n = 0
        px = img.rgb
        for i in range(0, len(px), 3):
            r += px[i]; g += px[i + 1]; b += px[i + 2]; n += 1
        return r / n, g / n, b / n

    def sample(self):
        return self._avg(self.biome_box), self._avg(self.cast_box)


# ---------------------------------------------------------------- Main loop
def blend(a, b, t):
    return tuple(a[i] * (1 - t) + b[i] * t for i in range(3))


def run(cfg):
    light = GoveeLan(cfg["device_ip"], cfg["device_port"])
    sampler = DotSampler(cfg)
    use_razer = cfg.get("protocol", "razer") == "razer"
    biome_mask = tuple(cfg["biome_mask"])
    cast_mask = tuple(cfg["cast_mask"])
    razer_n = int(cfg["razer_segments"])
    razer_cast = set(int(i) for i in cfg["razer_cast_segments"])

    print(f"Sampling dots at biome {cfg['biome_dot']} / cast {cfg['cast_dot']} "
          f"(monitor {cfg['monitor']}, {sampler.mon_h}px high)")
    print(f"Sending to {cfg['device_ip']}:{cfg['device_port']}")
    if use_razer:
        print(f"  DreamView streaming: {razer_n} segments per packet, "
              f"cast on {sorted(razer_cast)} - Ctrl+C to stop.")
    else:
        print(f"  biome segments mask {biome_mask[0]:02x} {biome_mask[1]:02x} {biome_mask[2]:02x}"
              f" | cast segments mask {cast_mask[0]:02x} {cast_mask[1]:02x} {cast_mask[2]:02x}")
        print(f"  paced: a color-pair every {cfg['send_ms']}ms, frames {cfg['frame_gap_ms']}ms apart"
              " - Ctrl+C to stop.")
    if cfg["ema"] < 0.5:
        print('Tip: set "ema": 0.65 in config.json for snappier color changes.')

    light.set_brightness(cfg["brightness"])
    light.turn(True)
    if use_razer:
        time.sleep(0.2)
        light.razer_activate()

    smooth_biome = None
    smooth_cast = None
    last_send = 0.0
    poll = cfg["poll_ms"] / 1000.0
    rate = cfg["send_ms"] / 1000.0
    frame_gap = cfg["frame_gap_ms"] / 1000.0

    while True:
        biome, cast = sampler.sample()
        casting = sum(cast) / 3 > cfg["idle_threshold"]
        cast_target = blend(biome, cast, cfg["cast_blend"]) if casting else biome

        smooth_biome = biome if smooth_biome is None else blend(smooth_biome, biome, cfg["biome_ema"])
        smooth_cast = cast_target if smooth_cast is None else blend(smooth_cast, cast_target, cfg["ema"])

        now = time.monotonic()
        if now - last_send >= rate:
            br, bg, bb = (min(255, max(0, round(v))) for v in smooth_biome)
            cr, cg, cb = (min(255, max(0, round(v))) for v in smooth_cast)
            if use_razer:
                rgb = []
                rear_dim = cfg.get("cast_dim_rear", 1.0)
                for i in range(razer_n):
                    if i in razer_cast:
                        if i < razer_n // 2:
                            rgb.extend((cr, cg, cb))
                        else:
                            rgb.extend((round(cr * rear_dim), round(cg * rear_dim), round(cb * rear_dim)))
                    else:
                        rgb.extend((br, bg, bb))
                light.razer_colors(rgb, razer_n)
            else:
                light.set_two_colors(br, bg, bb, biome_mask, cr, cg, cb, cast_mask,
                                     combined=cfg["combined_frames"], gap=frame_gap)
            last_send = time.monotonic()

        time.sleep(poll)


def main():
    ap = argparse.ArgumentParser(description="Drive a Govee H2800 from WoW screen dots.")
    ap.add_argument("--calibrate", action="store_true",
                    help="auto-locate the dots (run /bcs calib in WoW first); writes config.json")
    ap.add_argument("--test", metavar="RRGGBB", help="send one solid color and exit")
    ap.add_argument("--off", action="store_true", help="turn the light off (also stops any running scene)")
    ap.add_argument("--frame", metavar="HEXBYTES",
                    help='send one raw frame, e.g. "33 05 15 01 ff 00 00 00 00 00 00 00 00 ff 00"')
    ap.add_argument("--scan", action="store_true", help="discover Govee devices on the LAN")
    ap.add_argument("--sample", action="store_true", help="print dot colors once and exit")
    ap.add_argument("--dump", metavar="FILE.png",
                    help="save what the sampler actually sees (full monitor capture) to a PNG")
    ap.add_argument("--razer", metavar="N", nargs="?", const=16, type=int,
                    help="probe DreamView stream mode: activate, paint N segments in test colors, deactivate")
    ap.add_argument("--razer-map", action="store_true",
                    help="paint a rainbow across the segments for 10s to reveal their order")
    args = ap.parse_args()

    cfg = load_config()
    light = GoveeLan(cfg["device_ip"], cfg["device_port"])

    if args.scan:
        ip, reply = light.scan()
        if ip:
            print(f"Found {reply.get('data', {}).get('device', '?')} at {ip}")
        else:
            print("No Govee device answered the scan broadcast.")
        return

    if args.off:
        light.turn(False)
        print(f"Turned off {cfg['device_ip']} (any running scene is stopped).")
        return

    if args.frame:
        light.send_frame(hex_to_bytes(args.frame))
        print(f"Sent raw frame: {args.frame}")
        return

    if args.razer:
        n = max(1, min(24, args.razer))
        light.turn(True)
        time.sleep(0.2)
        light.razer_activate()
        time.sleep(0.2)
        rgb = []
        palette = [(255, 0, 0), (0, 255, 0), (0, 0, 255)]
        for i in range(n):
            rgb.extend(palette[i % 3])
        light.razer_colors(rgb, n)
        print(f"Razer probe: stream mode ON, painted {n} segments red/green/blue.")
        print("Watch the light for 5 seconds...")
        time.sleep(5)
        light.razer_deactivate()
        print("Stream mode OFF.")
        print("If the bar showed the test colors, the H2800 speaks DreamView streaming;")
        print("if nothing changed, it does not support the razer command.")
        return

    if args.razer_map:
        n = int(cfg["razer_segments"])
        light.turn(True)
        time.sleep(0.2)
        light.razer_activate()
        time.sleep(0.2)
        rgb = []
        for i in range(n):
            # rainbow: segment 0 = red, last segment = back to red/violet
            h = i / n
            r, g, b = colorsys.hsv_to_rgb(h, 1.0, 1.0)
            rgb.extend((round(r * 255), round(g * 255), round(b * 255)))
        light.razer_colors(rgb, n)
        print(f"Rainbow across {n} segments for 10s. Note which segment is which")
        print("color (segment 0 = red, going through the rainbow), and tell Vibe")
        print("the order you see on the front and rear bars.")
        time.sleep(10)
        light.razer_deactivate()
        print("Stream mode OFF.")
        return

    if args.calibrate:
        calibrate(cfg)
        return

    if args.test:
        h = args.test.lstrip("#")
        r, g, b = int(h[0:2], 16), int(h[2:4], 16), int(h[4:6], 16)
        light.set_brightness(cfg["brightness"])
        light.turn(True)
        time.sleep(0.3)
        light.set_two_colors(r, g, b, tuple(cfg["biome_mask"]),
                             r, g, b, tuple(cfg["cast_mask"]),
                             combined=cfg["combined_frames"],
                             gap=cfg["frame_gap_ms"] / 1000.0)
        print(f"Sent #{h.upper()} to {cfg['device_ip']} on both masks "
              f"(biome {cfg['biome_mask'][0]:02x} {cfg['biome_mask'][1]:02x} {cfg['biome_mask'][2]:02x}"
              f" | cast {cfg['cast_mask'][0]:02x} {cfg['cast_mask'][1]:02x} {cfg['cast_mask'][2]:02x})")
        return

    if args.dump:
        if mss is None:
            print("Missing dependency: pip install mss")
            return
        with mss.mss() as sct:
            mon = sct.monitors[cfg["monitor"]]
            img = sct.grab(mon)
        mss.tools.to_png(img.rgb, img.size, output=args.dump)
        print(f"Saved capture of monitor {cfg['monitor']} ({img.size[0]}x{img.size[1]}) to {args.dump}")
        print("Open it and check: is the WoW frame there, and are the dots visible?")
        return

    if args.sample:
        if mss is None:
            print("Missing dependency: pip install mss")
            return
        sampler = DotSampler(cfg)
        biome, cast = sampler.sample()
        print(f"biome dot: ({biome[0]:.0f},{biome[1]:.0f},{biome[2]:.0f})  "
              f"cast dot: ({cast[0]:.0f},{cast[1]:.0f},{cast[2]:.0f})")
        return

    if mss is None:
        print("Missing dependency: pip install mss")
        return

    try:
        run(cfg)
    except KeyboardInterrupt:
        if cfg.get("protocol", "razer") == "razer":
            light.razer_deactivate()
        print("\nStopped.")


if __name__ == "__main__":
    main()
