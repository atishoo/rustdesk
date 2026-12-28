"""One user-approved RemoteDesktop session for the lifetime of the MCP client."""

PORTAL = "org.freedesktop.portal.Desktop"
PATH = "/org/freedesktop/portal/desktop"
REMOTE = "org.freedesktop.portal.RemoteDesktop"
CAST = "org.freedesktop.portal.ScreenCast"
SESSION = "org.freedesktop.portal.Session"
REQUEST = "org.freedesktop.portal.Request"


class WaylandDesktop:
    def __init__(self):
        self.bus = Gio.bus_get_sync(Gio.BusType.SESSION, None)
        self.input = select.poll()
        self.input.register(sys.stdin, select.POLLHUP | select.POLLRDHUP)
        self.session = None
        self.closed = False
        self.observation = None
        self.sent = False

    def call(self, interface, method, params=None, path=PATH):
        return self.bus.call_sync(PORTAL, path, interface, method, params, None,
                                  Gio.DBusCallFlags.NONE, 2000, None).unpack()

    def check(self):
        context = GLib.MainContext.default()
        while context.iteration(False):
            pass
        if self.input.poll(0):
            raise EOFError("The Wayland client disconnected.")
        if self.closed or self.bus.is_closed():
            self.closed = True
            raise RuntimeError("Wayland desktop sharing was stopped.")

    def request(self, interface, method, signature, args, options):
        token = os.urandom(16).hex()
        options["handle_token"] = GLib.Variant("s", token)
        sender = self.bus.get_unique_name()[1:].replace(".", "_")
        path = f"{PATH}/request/{sender}/{token}"
        reply = []
        subscription = self.bus.signal_subscribe(
            PORTAL, REQUEST, "Response", path, None, Gio.DBusSignalFlags.NONE,
            lambda bus, sender, path, interface, signal, data: reply.append(data.unpack()))
        try:
            params = GLib.Variant(f"({signature}a{{sv}})", (*args, options))
            if self.call(interface, method, params) != (path,):
                raise RuntimeError("Unexpected Wayland portal request handle.")
            while not reply:
                self.check()
                if time.monotonic() >= self.deadline:
                    self.call(REQUEST, "Close", path=path)
                    raise RuntimeError("Timed out waiting for Wayland screen sharing approval.")
                time.sleep(0.01)
        finally:
            self.bus.signal_unsubscribe(subscription)
        status, result = reply[0]
        if status:
            raise RuntimeError(f"Wayland portal {method} was cancelled or denied.")
        return result

    def start(self):
        self.deadline = time.monotonic() + 15
        result = self.request(REMOTE, "CreateSession", "", (), {
            "session_handle_token": GLib.Variant("s", os.urandom(16).hex())})
        self.session = result["session_handle"]
        self.bus.signal_subscribe(PORTAL, SESSION, "Closed", self.session, None,
                                  Gio.DBusSignalFlags.NONE, lambda *_: setattr(self, "closed", True))
        self.request(REMOTE, "SelectDevices", "o", (self.session,), {"types": GLib.Variant("u", 3)})
        self.request(CAST, "SelectSources", "o", (self.session,), {
            "types": GLib.Variant("u", 1), "multiple": GLib.Variant("b", True)})
        result = self.request(REMOTE, "Start", "os", (self.session, ""), {})
        if result.get("devices", 0) & 3 != 3 or not result.get("streams"):
            raise RuntimeError("Allow screen sharing, keyboard and pointer control in the Wayland portal.")
        self.displays = dict(enumerate(result["streams"], 1))
        Atspi.set_timeout(350, -1)
        self.accessible = Atspi.init() == 0

    def check_grant(self):
        # AT-SPI does not itself verify the user's portal grant.
        self.call("org.freedesktop.DBus.Properties", "GetAll", GLib.Variant("(s)", (SESSION,)), self.session)
        self.check()
        self.sent = True

    def capture(self, display):
        if display not in self.displays:
            raise RuntimeError(f"Choose an approved display from {list(self.displays)}.")
        node, info = self.displays[display]
        width, height = info.get("size", (0, 0))
        if info.get("source_type", 1) != 1 or min(width, height) <= 0:
            raise RuntimeError("The Wayland portal did not provide a monitor with logical dimensions.")
        x, y = info.get("position", (0, 0))
        bounds = {"x": x, "y": y, "width": width, "height": height}
        scale = min(1, 1400 / max(width, height))
        w, h = max(1, round(width * scale)), max(1, round(height * scale))
        pipeline = Gst.parse_launch(
            "pipewiresrc name=source ! videoconvert ! videoscale add-borders=false ! "
            f"video/x-raw,format=RGB,width={w},height={h},pixel-aspect-ratio=1/1 ! "
            "pngenc snapshot=true ! appsink name=sink max-buffers=1 sync=false")
        source = pipeline.get_by_name("source")
        if "pipewire-serial" in info:
            source.set_property("target-object", str(info["pipewire-serial"]))
        else:
            source.set_property("path", str(node))
        self.observed_focus = focused_control() if self.accessible else (None, None, None)
        # A fresh connection gives each observation a new frame even on a static desktop.
        result, fds = self.bus.call_with_unix_fd_list_sync(
            PORTAL, PATH, CAST, "OpenPipeWireRemote", GLib.Variant("(oa{sv})", (self.session, {})),
            None, Gio.DBusCallFlags.NONE, 2000, None, None)
        fd = fds.get(result.unpack()[0])
        try:
            source.set_property("fd", fd)
            pipeline.set_state(Gst.State.PLAYING)
            sample = pipeline.get_by_name("sink").emit("try-pull-sample", 5 * Gst.SECOND)
            if sample is None:
                raise RuntimeError("PipeWire did not deliver a desktop frame.")
            buffer = sample.get_buffer()
            png = buffer.extract_dup(0, buffer.get_size())
        finally:
            pipeline.set_state(Gst.State.NULL)
            os.close(fd)
        check_focus(self.observed_focus)
        identity = {"frame": os.urandom(16).hex()}
        app = self.observed_focus[0]
        self.check()
        pid = node_pid(app) if app else 0
        self.observation = (display, bounds, identity, pid)
        return {"ok": True, "snapshot": {
            "displayID": display, "displayIDs": list(self.displays),
            "app": {"name": node_name(app) if app else "Wayland desktop", "pid": pid},
            "windowBounds": bounds, "desktopIdentity": identity,
            "screenshotPngBase64": base64.b64encode(png).decode("ascii")}}

    def notify(self, event, signature, *args):
        self.check()
        params = GLib.Variant(f"(oa{{sv}}{signature})", (self.session, {}, *args))
        self.sent = True
        self.call(REMOTE, "Notify" + event, params)

    def hold(self, stack, event, code):
        release = GLib.Variant("(oa{sv}iu)", (self.session, {}, code, 0))
        stack.callback(self.call, REMOTE, "Notify" + event, release)
        self.notify(event, "iu", code, 1)

    def perform(self, op):
        self.sent = False
        previous, self.observation = self.observation, None
        self.check()
        tool = op["tool"]
        if tool == "get_desktop_state":
            return self.capture(op.get("display_id", 1))
        if previous != (op["display_id"], op["windowBounds"], op["desktopIdentity"], op["expected_pid"]):
            raise RuntimeError("Wayland observation changed. Call get_desktop_state again.")
        keyboard = tool in ("type_text", "press_key")
        if keyboard and self.accessible and self.observed_focus[2] is None:
            if focused_control()[2] is not None:
                raise RuntimeError("Wayland focus changed before input. Observe again.")
        check_focus(self.observed_focus, keyboard=keyboard)
        node = self.displays[op["display_id"]][0]
        if tool in ("move", "click", "scroll"):
            self.notify("PointerMotionAbsolute", "udd", node, op["x"], op["y"])
        if tool == "click":
            button = {"left": 272, "right": 273, "middle": 274}[op["mouse_button"]]
            for _ in range(op["click_count"]):
                with ExitStack() as stack:
                    self.hold(stack, "PointerButton", button)
                time.sleep(0.05)
        elif tool == "drag":
            x, y = op["from_x"], op["from_y"]
            self.notify("PointerMotionAbsolute", "udd", node, x, y)
            with ExitStack() as stack:
                self.hold(stack, "PointerButton", 272)
                for step in range(1, 21):
                    time.sleep(0.012)
                    self.notify("PointerMotionAbsolute", "udd", node,
                                x + (op["to_x"] - x) * step / 20, y + (op["to_y"] - y) * step / 20)
        elif tool == "scroll":
            direction = op["direction"]
            steps = max(1, round(op["pages"] * 6))
            self.notify("PointerAxisDiscrete", "ui", int(direction in ("left", "right")),
                        -steps if direction in ("up", "left") else steps)
        elif tool == "press_key":
            with ExitStack() as stack:
                for symbol in linux_keysyms(op["key"]):
                    self.hold(stack, "KeyboardKeysym", symbol)
        elif tool == "type_text":
            # Portal keysyms outside the compositor keymap can be silently dropped.
            if type_focused_text(self.observed_focus, op["text"], self.check_grant):
                self.check()
                return {"ok": True, "text": "Text entered and verified. Observe again."}
            if not op["text"].isascii():
                raise RuntimeError("Unicode entry requires a focused editable GTK 3 or Qt control.")
            deadline = time.monotonic() + 15
            for symbol in list(map(linux_text_keysym, op["text"])):
                if time.monotonic() > deadline:
                    raise RuntimeError("Text input timed out. Observe before retrying.")
                check_focus(self.observed_focus)
                with ExitStack() as stack:
                    self.hold(stack, "KeyboardKeysym", symbol)
        elif tool != "move":
            raise RuntimeError("Unsupported Wayland desktop operation.")
        self.check()
        return {"ok": True, "text": "Input sent to the Wayland desktop. Observe again to verify its effect."}


if __name__ == "__main__" and "--portal" in sys.argv:
    import select
    from contextlib import ExitStack

    worker = None
    try:
        gi.require_version("Gst", "1.0")
        from gi.repository import Gst
        Gst.init(None)
        for line in sys.stdin:
            op = json.loads(line)
            if worker is None:
                if op["tool"] != "get_desktop_state":
                    raise RuntimeError("Call get_desktop_state first.")
                worker = WaylandDesktop()
                worker.start()
            try:
                reply = worker.perform(op)
            except RuntimeError as error:
                if worker.closed or worker.sent:
                    raise
                reply = {"ok": False, "error": f"background_unavailable: {error}"}
            print(json.dumps(reply), flush=True)
    except (EOFError, BrokenPipeError):
        pass
    except Exception as error:
        prefix = "action_unverified" if worker and worker.sent else "background_unavailable"
        print(json.dumps({"ok": False, "error": f"{prefix}: {error}", "sessionClosed": True}), flush=True)
    finally:
        if worker and worker.session and not worker.closed:
            worker.call(SESSION, "Close", path=worker.session)
