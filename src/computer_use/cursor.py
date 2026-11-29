"""X11 software cursor for RustDesk Computer Use, adapted from the OCU glyph."""

import atexit
import sys
import time

import cairo
import gi

gi.require_version("Gtk", "3.0")
gi.require_version("GdkX11", "3.0")
gi.require_foreign("cairo")
from gi.repository import GdkX11, GLib, Gtk

x, y, from_x, from_y, clicked, target = map(int, sys.argv[1:])
screen = Gtk.Window(type=Gtk.WindowType.POPUP)
screen.set_accept_focus(False)
screen.set_focus_on_map(False)
screen.set_keep_above(True)
screen.set_app_paintable(True)
visual = screen.get_screen().get_rgba_visual()
if visual is None or not screen.get_screen().is_composited():
    sys.exit(0)
screen.set_visual(visual)
screen.set_default_size(68, 68)
screen.realize()
overlay = screen.get_window()
overlay.input_shape_combine_region(cairo.Region(), 0, 0)
scale = overlay.get_scale_factor()
x, y, from_x, from_y = (position / scale for position in (x, y, from_x, from_y))
x11 = X11WindowCapture(capture=False)
display = x11.open(None)
if not display:
    sys.exit(0)
atexit.register(x11.close, display)


def target_visible_at(px, py):
    gdk_screen = screen.get_screen()
    desktop = GdkX11.X11Screen.get_current_desktop(gdk_screen)
    for window in reversed(gdk_screen.get_window_stack() or []):
        if not window.is_visible():
            continue
        bounds = window.get_frame_extents()
        if bounds.x <= px < bounds.x + bounds.width and bounds.y <= py < bounds.y + bounds.height:
            xid = GdkX11.X11Window.get_xid(window)
            # EWMH uses the all-bits-set workspace for windows on every desktop.
            if GdkX11.X11Window.get_desktop(window) not in (desktop, 0xffffffff):
                continue
            if not x11.minimized_or_gone(display, xid):
                return xid == target
    return False


if not target or not target_visible_at(x, y):
    sys.exit(0)
if not target_visible_at(from_x, from_y):
    from_x, from_y = x, y
screen.move(round(from_x) - 24, round(from_y) - 24)

started = time.monotonic()


def draw(_widget, context):
    context.set_operator(cairo.OPERATOR_SOURCE)
    context.set_source_rgba(0, 0, 0, 0)
    context.paint()
    context.set_operator(cairo.OPERATOR_OVER)
    progress = max(0.0, min(1.0, (time.monotonic() - started - 0.22) / 0.55))
    if clicked and progress < 1:
        context.set_source_rgba(0.16, 0.56, 0.50, 0.42 * (1 - progress))
        context.arc(24, 24, 5 + progress * 18, 0, 6.283)
        context.set_line_width(2)
        context.stroke()
    context.move_to(24, 24)
    context.line_to(30, 46)
    context.curve_to(31, 49, 33, 47, 35, 44)
    context.line_to(38, 38)
    context.line_to(45, 34)
    context.curve_to(47, 33, 46, 31, 43, 30)
    context.close_path()
    context.set_source_rgb(0.92, 0.99, 0.96)
    context.fill_preserve()
    context.set_source_rgb(0.17, 0.48, 0.43)
    context.set_line_width(1.6)
    context.set_line_join(cairo.LINE_JOIN_ROUND)
    context.stroke()
    return False


def animate():
    elapsed = time.monotonic() - started
    if elapsed >= 1.8:
        Gtk.main_quit()
        return False
    progress = min(1.0, elapsed / 0.22)
    eased = 1 - (1 - progress) ** 3
    next_x, next_y = from_x + (x - from_x) * eased, from_y + (y - from_y) * eased
    if not target_visible_at(next_x, next_y):
        Gtk.main_quit()
        return False
    screen.move(round(next_x) - 24, round(next_y) - 24)
    screen.queue_draw()
    return True


screen.connect("draw", draw)
screen.show()
GLib.timeout_add(16, animate)
Gtk.main()
