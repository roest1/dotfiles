#!/usr/bin/env python3
"""Focus the one big window on $DISPLAY and print its size as WxH, both even
(H.264 needs that). ctypes over libX11, so recording needs no X11 tools."""

import ctypes as c

x = c.CDLL("libX11.so.6")
Window = c.c_ulong
x.XOpenDisplay.restype = c.c_void_p
x.XDefaultRootWindow.argtypes = [c.c_void_p]
x.XDefaultRootWindow.restype = Window
x.XQueryTree.argtypes = [c.c_void_p, Window] + [c.c_void_p] * 4
x.XGetGeometry.argtypes = [c.c_void_p, Window] + [c.c_void_p] * 7
x.XSetInputFocus.argtypes = [c.c_void_p, Window, c.c_int, c.c_ulong]
x.XSync.argtypes = [c.c_void_p, c.c_int]

d = x.XOpenDisplay(None)
if not d:
    raise SystemExit("focus.py: cannot open the display")

root, parent, n = Window(), Window(), c.c_uint()
kids = c.POINTER(Window)()
x.XQueryTree(d, x.XDefaultRootWindow(d), c.byref(root), c.byref(parent), c.byref(kids), c.byref(n))

best = (0, 0, 0, 0)
for i in range(n.value):
    r, px, py = Window(), c.c_int(), c.c_int()
    w, h, border, depth = (c.c_uint() for _ in range(4))
    x.XGetGeometry(d, kids[i], *map(c.byref, (r, px, py, w, h, border, depth)))
    best = max(best, (w.value * h.value, w.value, h.value, kids[i]))

_, w, h, win = best
if w < 200:
    raise SystemExit("focus.py: no terminal window on the display")
x.XSetInputFocus(d, win, 1, 0)  # RevertToPointerRoot, CurrentTime
x.XSync(d, 0)
print(f"{w // 2 * 2}x{h // 2 * 2}")
