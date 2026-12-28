"""X11 window capture and explicit desktop observation and input."""

import base64
import ctypes as c
import os
import struct
import time
import zlib


class XImage(c.Structure):
    _fields_ = [("width", c.c_int), ("height", c.c_int), ("xoffset", c.c_int), ("format", c.c_int),
                ("data", c.c_void_p), ("byte_order", c.c_int), ("bitmap_unit", c.c_int),
                ("bitmap_bit_order", c.c_int), ("bitmap_pad", c.c_int), ("depth", c.c_int),
                ("bytes_per_line", c.c_int), ("bits_per_pixel", c.c_int)]


class XResClientIdSpec(c.Structure):
    _fields_ = [("client", c.c_ulong), ("mask", c.c_uint)]


class XResClientIdValue(c.Structure):
    _fields_ = [("spec", XResClientIdSpec), ("length", c.c_long), ("value", c.c_void_p)]


def x11_function(library, name, result, *arguments):
    function = getattr(library, name)
    function.argtypes = arguments
    function.restype = result
    return function


def is_x11_session():
    return bool(os.environ.get("DISPLAY")) and not (
        os.environ.get("WAYLAND_DISPLAY")
        or os.environ.get("WAYLAND_SOCKET")
        or os.environ.get("XDG_SESSION_TYPE", "").casefold() == "wayland"
    )


def linux_text_keysym(ch):
    import gi
    gi.require_version("Gdk", "3.0")
    from gi.repository import Gdk
    if ch in ("\r", "\n"):
        return Gdk.KEY_Return
    if ch == "\t":
        return Gdk.KEY_Tab
    if not ch or ord(ch) < 32 or ord(ch) == 127:
        raise RuntimeError("Unsupported control character.")
    return Gdk.unicode_to_keyval(ord(ch))


def linux_keysyms(chord):
    import gi
    gi.require_version("Gdk", "3.0")
    from gi.repository import Gdk
    modifiers = {"ctrl": "Control_L", "control": "Control_L", "shift": "Shift_L",
                 "alt": "Alt_L", "option": "Alt_L", "super": "Super_L", "cmd": "Super_L",
                 "command": "Super_L", "win": "Super_L", "meta": "Super_L"}
    names = {"enter": "Return", "esc": "Escape", "backspace": "BackSpace", "space": "space",
             "pageup": "Page_Up", "pagedown": "Page_Down", "del": "Delete", "ins": "Insert",
             "arrowup": "Up", "arrowdown": "Down", "arrowleft": "Left", "arrowright": "Right",
             "printscreen": "Print", "plus": "plus", "minus": "minus"}
    parts = [part.strip().lower() for part in chord.split("+")]
    if not parts[-1] or any(part not in modifiers for part in parts[:-1]):
        raise RuntimeError("background_unavailable: Invalid key combination.")
    key = parts[-1]
    symbols = [Gdk.keyval_from_name(modifiers[part]) for part in parts[:-1]]
    symbols.append(linux_text_keysym(key) if len(key) == 1 else Gdk.keyval_from_name(
        modifiers.get(key) or names.get(key) or key.capitalize()))
    if len(set(symbols)) != len(symbols) or any(sym in (0, Gdk.KEY_VoidSymbol) for sym in symbols):
        raise RuntimeError("background_unavailable: Unknown or duplicate key in combination.")
    return symbols


def capture_x11_window(pid, expected, title, *, allow_scaling=False, identify_only=False):
    if not is_x11_session() or not expected:
        return None
    try:
        return X11WindowCapture(capture=not identify_only).capture(pid, expected, title, allow_scaling, identify_only)
    except (OSError, ValueError, OverflowError):
        return None


def active_x11_window():
    if not is_x11_session():
        return None
    try:
        return X11WindowCapture(capture=False).active_window()
    except OSError:
        return None


class X11WindowCapture:
    def __init__(self, capture=True):
        self.x11 = c.CDLL("libX11.so.6")
        pointer = c.c_void_p
        window = c.c_ulong
        integer = c.c_int
        integer_ref = c.POINTER(integer)
        window_ref = c.POINTER(window)
        self.open = x11_function(self.x11, "XOpenDisplay", pointer, c.c_char_p)
        self.close = x11_function(self.x11, "XCloseDisplay", integer, pointer)
        self.root = x11_function(self.x11, "XDefaultRootWindow", window, pointer)
        self.atom = x11_function(self.x11, "XInternAtom", window, pointer, c.c_char_p, integer)
        self.property = x11_function(self.x11, "XGetWindowProperty", integer, pointer, window, window,
            c.c_long, c.c_long, integer, window, window_ref, integer_ref, window_ref, window_ref, c.POINTER(pointer))
        self.sync = x11_function(self.x11, "XSync", integer, pointer, integer)
        self.free = x11_function(self.x11, "XFree", integer, pointer)
        self.error_handler = x11_function(self.x11, "XSetErrorHandler", pointer, pointer)
        self.geometry = x11_function(self.x11, "XGetGeometry", integer, pointer, window, window_ref,
            integer_ref, integer_ref, c.POINTER(c.c_uint), c.POINTER(c.c_uint), c.POINTER(c.c_uint), c.POINTER(c.c_uint))
        self.translate = x11_function(self.x11, "XTranslateCoordinates", integer, pointer, window, window,
            integer, integer, integer_ref, integer_ref, window_ref)
        try:
            self.xres = c.CDLL("libXRes.so.1")
            client_ids = c.POINTER(XResClientIdValue)
            self.query_client_ids = x11_function(self.xres, "XResQueryClientIds", integer, pointer,
                c.c_long, c.POINTER(XResClientIdSpec), c.POINTER(c.c_long), c.POINTER(client_ids))
            self.get_client_pid = x11_function(self.xres, "XResGetClientPid", integer, client_ids)
            self.free_client_ids = x11_function(self.xres, "XResClientIdsDestroy", None, c.c_long, client_ids)
        except (OSError, AttributeError):
            self.query_client_ids = None
        self.image = x11_function(self.x11, "XGetImage", c.POINTER(XImage), pointer, window, integer,
            integer, c.c_uint, c.c_uint, window, integer)
        self.destroy_image = x11_function(self.x11, "XDestroyImage", integer, c.POINTER(XImage))
        if not capture:
            return
        self.composite = c.CDLL("libXcomposite.so.1")
        self.free_pixmap = x11_function(self.x11, "XFreePixmap", integer, pointer, window)
        self.extension = x11_function(self.composite, "XCompositeQueryExtension", integer, pointer, integer_ref, integer_ref)
        self.pixmap = x11_function(self.composite, "XCompositeNameWindowPixmap", window, pointer, window)

    def active_window(self):
        display = self.open(None)
        if not display:
            return None
        callback_type = c.CFUNCTYPE(c.c_int, c.c_void_p, c.c_void_p)
        ignore_disappeared_window = callback_type(lambda _display, _event: 0)
        previous = self.error_handler(c.cast(ignore_disappeared_window, c.c_void_p))
        try:
            root = self.root(display)
            active = self.property_values(display, root, b"_NET_ACTIVE_WINDOW", 1)
            if active and active[0]:
                pid = self.client_pid(display, active[0])
                if pid is not None and pid > 0:
                    return pid, active[0]
            return None
        finally:
            self.close(display)
            self.error_handler(previous)

    def property_values(self, display, target, name, count, bits=32):
        atom = self.atom(display, name, 1)
        if atom == 0:
            return []
        kind, size, length, remaining, data = c.c_ulong(), c.c_int(), c.c_ulong(), c.c_ulong(), c.c_void_p()
        status = self.property(display, target, atom, 0, count, 0, 0,
            c.byref(kind), c.byref(size), c.byref(length), c.byref(remaining), c.byref(data))
        try:
            if status != 0 or not data or size.value != bits or remaining.value != 0:
                return []
            if bits == 8:
                return c.string_at(data, length.value)
            if length.value > count:
                return []
            return list(c.cast(data, c.POINTER(c.c_ulong))[:length.value])
        finally:
            if data:
                self.free(data)

    def minimized_or_gone(self, display, xid):
        hidden = self.atom(display, b"_NET_WM_STATE_HIDDEN", 1)
        if not hidden:
            return False
        errors = []
        callback_type = c.CFUNCTYPE(c.c_int, c.c_void_p, c.c_void_p)

        @callback_type
        def handle_error(_display, _event):
            errors.append(True)
            return 0

        previous = self.error_handler(c.cast(handle_error, c.c_void_p))
        try:
            states = self.property_values(display, xid, b"_NET_WM_STATE", 64)
            return bool(errors) or hidden in states
        finally:
            self.error_handler(previous)

    def size(self, display, target):
        root, x, y, width, height, border, depth = c.c_ulong(), c.c_int(), c.c_int(), c.c_uint(), c.c_uint(), c.c_uint(), c.c_uint()
        if not self.geometry(display, target, c.byref(root), c.byref(x), c.byref(y), c.byref(width),
                             c.byref(height), c.byref(border), c.byref(depth)):
            return None
        return width.value, height.value, depth.value

    def client_pid(self, display, xid):
        if self.query_client_ids is None:
            return None
        spec = XResClientIdSpec(xid, 2)  # XRES_CLIENT_ID_PID_MASK
        count = c.c_long()
        ids = c.POINTER(XResClientIdValue)()
        try:
            status = self.query_client_ids(display, 1, c.byref(spec), c.byref(count), c.byref(ids))
            if status == 0 and count.value == 1 and ids:
                return self.get_client_pid(ids)
            return None
        finally:
            if ids:
                self.free_client_ids(count.value, ids)

    def matching_scale(self, display, root, xid, pid, expected, allow_scaling):
        if self.client_pid(display, xid) != pid:
            return None
        size = self.size(display, xid)
        x, y, child = c.c_int(), c.c_int(), c.c_ulong()
        if size is None or not self.translate(display, xid, root, 0, 0, c.byref(x), c.byref(y), c.byref(child)):
            return None
        width, height, _ = size
        candidates = [(x.value, y.value, width, height)]
        frame = self.property_values(display, xid, b"_NET_FRAME_EXTENTS", 4)
        if len(frame) == 4:
            left, right, top, bottom = frame
            candidates.append((x.value - left, y.value - top, width + left + right, height + top + bottom))
        fields = ("x", "y", "width", "height")
        for candidate in candidates:
            if all(abs(pixels - expected[key]) <= 2 for pixels, key in zip(candidate, fields)):
                return 1
            # GTK 3 reports logical coordinates, while X11 supplies pixels.
            if allow_scaling and expected["width"] > 0:
                scale = round(candidate[2] / expected["width"])
                if scale > 1 and all(abs(pixels / scale - expected[key]) <= 2 for pixels, key in zip(candidate, fields)):
                    return scale
        return None

    def capture(self, pid, expected, title, allow_scaling, identify_only):
        display = self.open(None)
        if not display:
            return None
        callback_type = c.CFUNCTYPE(c.c_int, c.c_void_p, c.c_void_p)
        errors = []

        @callback_type
        def handle_error(_display, _event):
            errors.append(True)
            return 0

        previous_handler = self.error_handler(c.cast(handle_error, c.c_void_p))
        pixmap = 0
        image = None
        try:
            root = self.root(display)
            matches = [(xid, scale) for xid in self.property_values(display, root, b"_NET_CLIENT_LIST", 512)
                       if (scale := self.matching_scale(display, root, xid, pid, expected, bool(title) and allow_scaling)) is not None]
            if title:
                title_bytes = title.encode("utf-8")
                matches = [(xid, scale) for xid, scale in matches
                           if self.property_values(display, xid, b"_NET_WM_NAME", 1024, bits=8) == title_bytes]
            if len(matches) != 1:
                return None
            xid, scale = matches[0]
            if identify_only:
                return xid, scale
            event, error = c.c_int(), c.c_int()
            if not self.extension(display, c.byref(event), c.byref(error)):
                return None
            errors.clear()
            # Read only an existing backing pixmap. New redirection can initialize it
            # from the parent's pixels before the target has drawn its own content.
            pixmap = self.pixmap(display, xid)
            self.sync(display, 0)
            if errors or not pixmap:
                return None
            size = self.size(display, pixmap)
            if not size:
                return None
            width, height, depth = size
            if not (64 <= width <= 4096 and 64 <= height <= 4096 and depth in (24, 32)):
                return None
            image = self.image(display, pixmap, 0, 0, width, height, c.c_ulong(-1).value, 2)  # ZPixmap
            if errors or not image:
                return None
            return encode_x11_png(image.contents)
        finally:
            if image:
                self.destroy_image(image)
            if pixmap:
                self.free_pixmap(display, pixmap)
            self.close(display)
            self.error_handler(previous_handler)


def encode_x11_png(image):
    if image.bits_per_pixel != 32 or image.byte_order != 0 or not image.data or image.bytes_per_line < image.width * 4:
        return None
    scale = max(1, (max(image.width, image.height) + 1399) // 1400)
    width, height = image.width // scale, image.height // scale
    buffer = c.string_at(image.data, image.height * image.bytes_per_line)
    rows = bytearray()
    for y in range(height):
        start = y * scale * image.bytes_per_line
        end = start + width * scale * 4
        pixels = bytearray(width * 3)
        pixels[0::3] = buffer[start + 2:end:4 * scale]
        pixels[1::3] = buffer[start + 1:end:4 * scale]
        pixels[2::3] = buffer[start:end:4 * scale]
        rows += b"\0" + pixels

    def chunk(kind, payload):
        return struct.pack(">I", len(payload)) + kind + payload + struct.pack(">I", zlib.crc32(kind + payload))

    png = b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", struct.pack(">IIBBBBB", width, height, 8, 2, 0, 0, 0))
    png += chunk(b"IDAT", zlib.compress(rows)) + chunk(b"IEND", b"")
    return base64.b64encode(png).decode("ascii")


class XRRMonitorInfo(c.Structure):
    _fields_ = [("name", c.c_ulong), ("primary", c.c_int), ("automatic", c.c_int),
                ("noutput", c.c_int), ("x", c.c_int), ("y", c.c_int), ("width", c.c_int),
                ("height", c.c_int), ("mwidth", c.c_int), ("mheight", c.c_int),
                ("outputs", c.POINTER(c.c_ulong))]


class X11Desktop(X11WindowCapture):
    def __init__(self):
        if not is_x11_session():
            raise RuntimeError("X11 desktop control requires a native X11 session, unavailable on Wayland.")
        super().__init__(capture=False)
        p, i, w = c.c_void_p, c.c_int, c.c_ulong
        ref = c.POINTER(i)
        self.query_extension = x11_function(self.x11, "XQueryExtension", i, p, c.c_char_p, ref, ref, ref)
        self.get_focus = x11_function(self.x11, "XGetInputFocus", i, p, c.POINTER(w), ref)
        self.screen = x11_function(self.x11, "XDefaultScreen", i, p)
        self.keycode = x11_function(self.x11, "XKeysymToKeycode", c.c_ubyte, p, w)
        self.query_keys = x11_function(self.x11, "XQueryKeymap", i, p, c.c_char_p)
        self.query_pointer = x11_function(self.x11, "XQueryPointer", i, p, w, c.POINTER(w),
                                         c.POINTER(w), ref, ref, ref, ref, c.POINTER(c.c_uint))
        randr = c.CDLL("libXrandr.so.2")
        self.monitors = x11_function(randr, "XRRGetMonitors", c.POINTER(XRRMonitorInfo), p, w, i, ref)
        self.free_monitors = x11_function(randr, "XRRFreeMonitors", None, c.POINTER(XRRMonitorInfo))

    def perform(self, operation):
        self.display = self.open(None)
        if not self.display:
            raise RuntimeError("Unable to open the X11 display.")
        errors = []
        handler = c.CFUNCTYPE(c.c_int, c.c_void_p, c.c_void_p)(lambda *_: errors.append(True) or 0)
        previous = self.error_handler(c.cast(handler, c.c_void_p))
        try:
            self.root_id = self.root(self.display)
            if self.has_extension(b"XWAYLAND"):
                raise RuntimeError("XWayland cannot control the native Wayland desktop.")
            state = self.observe(operation.get("display_id"))
            if errors:
                raise RuntimeError("X11 desktop changed during observation; observe again.")
            if operation["tool"] == "get_desktop_state":
                focus = self.keyboard_focus(state)
                bounds = state["windowBounds"]
                image = self.image(self.display, self.root_id, bounds["x"], bounds["y"],
                                   bounds["width"], bounds["height"], c.c_ulong(-1).value, 2)
                if not image:
                    raise RuntimeError("Unable to capture the X11 monitor.")
                try:
                    png = encode_x11_png(image.contents)
                finally:
                    self.destroy_image(image)
                if not png or self.observe(state["displayID"]) != state or errors:
                    raise RuntimeError("X11 capture failed or desktop changed. Observe again.")
                state["desktopIdentity"]["control"] = object_identity(focus[2])
                return {"ok": True, "snapshot": dict(state, screenshotPngBase64=png)}
            # Only keyboard actions depend on the focused widget inside an X11 window.
            control = operation["desktopIdentity"].pop("control", None)
            if (state["desktopIdentity"] != operation.get("desktopIdentity")
                    or state["app"]["pid"] != operation.get("expected_pid")
                    or state["windowBounds"] != operation.get("windowBounds")):
                raise RuntimeError("foreground_changed: X11 focus or monitor changed before input; nothing was sent.")
            self.input(operation, state, control)
            self.sync(self.display, 0)
            if errors:
                raise RuntimeError("action_unverified: X11 input may have been delivered. Observe again.")
            return {"ok": True, "text": "Input sent. Observe the desktop to verify its effect."}
        finally:
            self.close(self.display)
            self.error_handler(previous)

    def has_extension(self, name):
        opcode, event, error = c.c_int(), c.c_int(), c.c_int()
        return self.query_extension(self.display, name, c.byref(opcode), c.byref(event), c.byref(error))

    def focus(self):
        focus, revert = c.c_ulong(), c.c_int()
        self.get_focus(self.display, c.byref(focus), c.byref(revert))
        return focus.value

    def observe(self, display_id):
        count = c.c_int()
        monitors = self.monitors(self.display, self.root_id, 1, c.byref(count))
        if not monitors:
            raise RuntimeError("No X11 monitor found. RandR 1.5 is required.")
        try:
            layout = [[m.name, m.x, m.y, m.width, m.height, m.primary] for m in monitors[:count.value]]
        finally:
            self.free_monitors(monitors)
        if not layout:
            raise RuntimeError("No active X11 monitor.")
        if display_id is None:
            display_id = next((m[0] for m in layout if m[5]), layout[0][0])
        chosen = next((m for m in layout if m[0] == display_id), None)
        if not chosen or min(chosen[3:5]) <= 0 or chosen[3] * chosen[4] > 64 * 1024 * 1024:
            raise RuntimeError("Invalid or unavailable X11 display_id.")
        bounds = dict(zip(("x", "y", "width", "height"), chosen[1:5]))
        focus = self.focus()
        active = self.property_values(self.display, self.root_id, b"_NET_ACTIVE_WINDOW", 1)
        xid = active[0] if active and active[0] else focus
        pid, name = 0, "Desktop"
        if xid > 1 and xid != self.root_id:
            pid = max(0, self.client_pid(self.display, xid) or 0)
            wm_class = self.property_values(self.display, xid, b"WM_CLASS", 256, bits=8)
            name = wm_class.rstrip(b"\0").split(b"\0")[-1].decode("utf-8", "replace") if wm_class else "Unknown"
        identity = {"display": os.environ["DISPLAY"], "root": self.root_id, "active": xid,
                    "focus": focus, "layout": layout, "monitor": display_id}
        return {"displayID": display_id, "displayIDs": [m[0] for m in layout],
                "windowBounds": bounds, "desktopIdentity": identity, "app": {"name": name, "pid": pid}}

    def keyboard_focus(self, state):
        pid = state["app"]["pid"]
        Atspi.set_timeout(350, -1)
        return focused_control(pid) if pid and safe(Atspi.init) == 0 else (None, None, None)

    def keycodes(self, chord, mask):
        symbols = linux_keysyms(chord)
        from gi.repository import Gdk
        keymap = Gdk.Keymap.get_for_display(Gdk.Display.get_default())
        group = (mask >> 13) & 3  # XKB group in the XQueryPointer state
        # A keycode alone loses Shift and AltGr. Verify the symbol in the active layout.
        _, entries = keymap.get_entries_for_keyval(symbols[-1])
        for entry in sorted(entries, key=lambda item: item.level):
            if entry.level > 3:
                break
            state = (0, Gdk.ModifierType.SHIFT_MASK, Gdk.ModifierType.MOD5_MASK,
                     Gdk.ModifierType.SHIFT_MASK | Gdk.ModifierType.MOD5_MASK)[entry.level]
            if keymap.translate_keyboard_state(entry.keycode, Gdk.ModifierType(state), group)[1] != symbols[-1]:
                continue
            modifiers = symbols[:-1]
            if entry.level & 1 and Gdk.KEY_Shift_L not in modifiers:
                modifiers.append(Gdk.KEY_Shift_L)
            if entry.level & 2:
                modifiers.append(Gdk.KEY_ISO_Level3_Shift)
            codes = [self.keycode(self.display, sym) for sym in modifiers] + [entry.keycode]
            if all(codes):
                return codes
        raise RuntimeError("background_unavailable: Key is not mapped by the X11 keyboard layout.")

    def input(self, op, state, control):
        if not self.has_extension(b"XTEST"):
            raise RuntimeError("X11 input requires the XTEST extension.")
        xtest = c.CDLL("libXtst.so.6")
        p, i, delay = c.c_void_p, c.c_int, c.c_ulong
        motion = x11_function(xtest, "XTestFakeMotionEvent", i, p, i, i, i, delay)
        button = x11_function(xtest, "XTestFakeButtonEvent", i, p, c.c_uint, i, delay)
        key = x11_function(xtest, "XTestFakeKeyEvent", i, p, c.c_uint, i, delay)
        tool = op["tool"]
        if tool in ("press_key", "type_text"):
            focus = self.keyboard_focus(state)
            if object_identity(focus[2]) != control:
                raise RuntimeError("foreground_changed: X11 control changed before input. Nothing was sent.")
            check_focus(focus, keyboard=True)
        keys, mask = c.create_string_buffer(32), c.c_uint()
        root, child = c.c_ulong(), c.c_ulong()
        coords = [i() for _ in range(4)]
        self.query_keys(self.display, keys)
        if (not self.query_pointer(self.display, self.root_id, c.byref(root), c.byref(child),
                                   *(c.byref(v) for v in coords), c.byref(mask))
                or mask.value & 0x1f00 or any(keys.raw)):
            raise RuntimeError("A key or button is held or the pointer is on another screen. Nothing was sent.")
        if tool == "type_text":
            self.type_text(op["text"], state, focus)
            return
        if tool == "press_key":
            codes = self.keycodes(op["key"], mask.value)
            if self.observe(state["displayID"]) != state:
                raise RuntimeError("foreground_changed: X11 focus changed before input; nothing was sent.")
            held = []
            try:
                for code in codes:
                    if not key(self.display, code, True, 0):
                        raise RuntimeError("action_unverified: X11 key press failed.")
                    held.append(code)
            finally:
                for code in reversed(held):
                    key(self.display, code, False, 0)
            return
        bounds = state["windowBounds"]

        def point(prefix):
            x, y = op[prefix + "x"], op[prefix + "y"]
            if not (0 <= x < bounds["width"] and 0 <= y < bounds["height"]):
                raise RuntimeError("Point is outside the observed monitor.")
            return int(bounds["x"] + x), int(bounds["y"] + y)

        def move(x, y):
            if not motion(self.display, self.screen(self.display), x, y, 5):
                raise RuntimeError("action_unverified: X11 pointer motion failed.")

        if tool == "drag":
            start, end = point("from_"), point("to_")
            move(*start)
            if not button(self.display, 1, True, 10):
                raise RuntimeError("action_unverified: X11 button press failed.")
            try:
                for step in range(1, 21):
                    move(*(round(a + (b - a) * step / 20) for a, b in zip(start, end)))
            finally:
                button(self.display, 1, False, 5)
            return
        if tool == "click":
            code = {"left": 1, "middle": 2, "right": 3}[op.get("mouse_button", "left")]
            count = op.get("click_count", 1)
        elif tool == "scroll":
            code = {"up": 4, "down": 5, "left": 6, "right": 7}[op["direction"]]
            count = max(1, round(op.get("pages", 1) * 6))
        elif tool == "move":
            move(*point(""))
            return
        else:
            raise RuntimeError("Unknown X11 desktop action.")
        move(*point(""))
        for _ in range(count):
            if not button(self.display, code, True, 10) or not button(self.display, code, False, 10):
                raise RuntimeError("action_unverified: X11 button input failed.")

    def type_text(self, text, state, focus):
        def check_desktop():
            if self.observe(state["displayID"]) != state:
                raise RuntimeError("foreground_changed: X11 focus changed. Observe again.")

        # A busy client can process a synthetic key after the temporary Unicode mapping changed.
        if type_focused_text(focus, text, check_desktop):
            return
        # libxdo uses XTEST and temporary keysyms for Unicode without changing the clipboard.
        from ctypes.util import find_library
        lib = c.CDLL(find_library("xdo") or "libxdo.so.3")
        create = x11_function(lib, "xdo_new_with_opened_display", c.c_void_p, c.c_void_p, c.c_char_p, c.c_int)
        free = x11_function(lib, "xdo_free", None, c.c_void_p)
        enter = x11_function(lib, "xdo_enter_text_window", c.c_int, c.c_void_p, c.c_ulong, c.c_char_p, c.c_uint)
        xdo = create(self.display, None, 0)
        if not xdo:
            raise RuntimeError("Cannot initialize X11 text input.")
        try:
            deadline = time.monotonic() + 17
            target = focus[2]
            # A per-key AT-SPI round trip also paces input. Leave time for it on long strings.
            delay = min(8000, (1_000_000 if target is not None else 6_000_000) // len(text))
            for index, ch in enumerate(text):
                if target is not None:
                    target.clear_cache()
                    if not state_contains(target, Atspi.StateType.FOCUSED):
                        raise RuntimeError("action_unverified: text entry stopped after a focus change.")
                if (time.monotonic() >= deadline or self.focus() != state["desktopIdentity"]["focus"]
                        or (index % 16 == 0 and self.observe(state["displayID"]) != state)):
                    raise RuntimeError("action_unverified: text entry timed out or focus changed. Observe again.")
                if enter(xdo, 0, ch.encode("utf-8"), delay):
                    raise RuntimeError("action_unverified: X11 text may be incomplete. Observe again.")
        finally:
            free(xdo)
