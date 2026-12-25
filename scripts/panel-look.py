#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-or-later

"""Says whether ikernel's panel shows a picture, and roughly what, without keeping the picture itself:
the share of lit pixels, how many colours, and a coarse map of brightness (0 dark to 9 bright).
Exit status 0: a picture; 1: a black or plain one; 2: no frame at all."""
import os
import sys

sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "tools"))
import panel  # noqa: E402
import socket  # noqa: E402


def main():
    try:
        s = socket.create_connection(("127.0.0.1", panel.panel_port()), timeout=5)
        s.settimeout(15)
        while True:
            kind, f = panel.read_message(s)
            if kind == "frame":
                break
            print("panel power:", "on" if f else "off")
    except (OSError, EOFError) as e:
        print(f"picture: no frame ({type(e).__name__}: {e})")
        return 2
    w, h, _, px = f
    cols, rows, sub = 24, 40, 8
    lit = total = 0
    colours = set()
    lines = []
    for r in range(rows):
        line = ""
        for c in range(cols):
            acc = 0
            for k in range(sub * sub):
                x = (c * sub + k % sub) * w // (cols * sub)
                y = (r * sub + k // sub) * h // (rows * sub)
                p = px[(y * w + x) * 4:(y * w + x) * 4 + 3]
                v = max(p)
                acc += v
                total += 1
                lit += v > 24
                colours.add((p[0] >> 4, p[1] >> 4, p[2] >> 4))
            line += str(min(9, acc // (sub * sub) * 10 // 256))
        lines.append(line)
    share = 100 * lit // total
    print(f"picture: {w}x{h}, {share}% lit, {len(colours)} colours")
    print("\n".join(lines))
    # The Apple logo on black is a few percent lit and grey; the Home Screen is neither.
    return 0 if share >= 30 and len(colours) >= 40 else 1


sys.exit(main())
