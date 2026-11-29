"""Capture an identified X11 client window without reading desktop pixels."""

import base64
import ctypes as c
import os
import struct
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
        or os.environ.get("XDG_SESSION_TYPE", "").casefold() == "wayland"
    )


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
        if not capture:
            return
        self.composite = c.CDLL("libXcomposite.so.1")
        self.free_pixmap = x11_function(self.x11, "XFreePixmap", integer, pointer, window)
        self.image = x11_function(self.x11, "XGetImage", c.POINTER(XImage), pointer, window, integer,
            integer, c.c_uint, c.c_uint, window, integer)
        self.destroy_image = x11_function(self.x11, "XDestroyImage", integer, c.POINTER(XImage))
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
