#!/usr/bin/env python3
# Adapted from Open Computer Use (d6958b09). See OpenComputerUse-LICENSE.txt.

import hashlib
import json
import math
import os
import re
import sys
import time
import traceback
import warnings
from decimal import Decimal, InvalidOperation

warnings.filterwarnings("ignore", category=DeprecationWarning)

try:
    import gi

    gi.require_version("Atspi", "2.0")
    from gi.repository import Atspi, Gio, GLib
except (ImportError, ValueError) as exc:
    raise RuntimeError(
        "Install Python 3 PyGObject and the AT-SPI 2.0 typelib "
        "(python3-gi and gir1.2-atspi-2.0 on Debian and Ubuntu)."
    ) from exc


MAX_ELEMENTS = 1200
MAX_DEPTH = 64
DEFAULT_TEXT_LIMIT = 500


def observation_line(text):
    return text.replace("\r", "\\r").replace("\n", "\\n")


def frame(x, y, width, height):
    if width is None or height is None or width < 0 or height < 0:
        return None
    return {
        "x": float(x),
        "y": float(y),
        "width": float(width),
        "height": float(height),
    }


def safe(call, default=None):
    try:
        value = call()
        if value is None:
            return default
        return value
    except Exception:
        return default


def supports_interface(node, interface_name):
    interfaces = safe(lambda: node.get_interfaces(), [])
    expected = str(interface_name).casefold()
    return any(str(interface).casefold() == expected for interface in interfaces)


def require_desktop_session():
    missing = []
    if not os.environ.get("XDG_RUNTIME_DIR"):
        missing.append("XDG_RUNTIME_DIR")
    if not os.environ.get("DBUS_SESSION_BUS_ADDRESS"):
        missing.append("DBUS_SESSION_BUS_ADDRESS")
    if missing:
        raise RuntimeError(
            "Linux runtime requires an active desktop session; missing "
            + ", ".join(missing)
        )


def desktop():
    return Atspi.get_desktop(0)


def child_count(node):
    return int(safe(node.get_child_count, 0) or 0)


def child_at(node, index):
    return safe(lambda: node.get_child_at_index(index))


def node_name(node):
    return str(safe(node.get_name, "") or "")


def limit_text(value, text_limit=DEFAULT_TEXT_LIMIT):
    text = str(value or "")
    if text_limit is None:
        return text
    if len(text) > text_limit:
        return text[:text_limit] + "..."
    return text


def node_role(node):
    return str(safe(node.get_role_name, "") or "")


def gtk_major_version(app):
    if str(safe(app.get_toolkit_name) or "").casefold() == "gtk":
        return str(safe(app.get_toolkit_version) or "").partition(".")[0]
    return ""


def is_gtk3(app):
    return gtk_major_version(app) == "3"


def node_pid(node):
    value = safe(node.get_process_id, 0)
    try:
        return int(value or 0)
    except Exception:
        return 0


def state_contains(node, state):
    state_set = safe(node.get_state_set)
    if state_set is None:
        return False
    return bool(safe(lambda: state_set.contains(state), False))


def extents(node):
    component = safe(node.get_component_iface)
    if component is None:
        return None
    rect = safe(lambda: Atspi.Component.get_extents(component, Atspi.CoordType.SCREEN))
    if (
        rect is None
        or rect.width <= 0
        or rect.height <= 0
        or rect.width > 100000
        or rect.height > 100000
    ):
        return None
    return frame(rect.x, rect.y, rect.width, rect.height)


def relative_frame(node, window_bounds):
    bounds = extents(node)
    if bounds is None:
        return None
    if window_bounds is None:
        return bounds
    return frame(
        bounds["x"] - window_bounds["x"],
        bounds["y"] - window_bounds["y"],
        bounds["width"],
        bounds["height"],
    )


def iter_apps():
    root = desktop()
    apps = []
    for index in range(child_count(root)):
        app = child_at(root, index)
        if app is not None and node_name(app):
            apps.append(app)
    return apps


def focused_control(pid=None):
    for app in iter_apps():
        if pid is not None and node_pid(app) != pid:
            continue
        for _, window in app_windows(app):
            if state_contains(window, Atspi.StateType.ACTIVE):
                nodes, _ = prioritized_tree_nodes(window, [], MAX_ELEMENTS, MAX_DEPTH, None,
                                                  time.monotonic() + 0.5)
                target = next((n for _, n, _ in nodes if state_contains(n, Atspi.StateType.FOCUSED)), None)
                return app, window, target
    return None, None, None


def app_windows(app):
    windows = []
    for index in range(child_count(app)):
        child = child_at(app, index)
        if child is None:
            continue
        role = node_role(child).lower()
        bounds = extents(child)
        if role in {"frame", "window", "dialog", "alert"} or bounds is not None:
            windows.append((index, child))
    return windows


def main_window(app):
    windows = app_windows(app)
    if not windows:
        raise RuntimeError(
            "No top-level AT-SPI window is available for " + node_name(app)
        )
    for index, window in windows:
        if state_contains(window, Atspi.StateType.ACTIVE):
            return index, window
    for index, window in windows:
        if state_contains(window, Atspi.StateType.SHOWING):
            return index, window
    return windows[0]


def resolve_window(query):
    selector = query.strip()
    normalized = selector.casefold()
    apps = iter_apps()
    if selector.startswith("window:"):
        for app in apps:
            for index, window in app_windows(app):
                if window_selector(window) == selector:
                    return app, index, window
    elif normalized.isdigit():
        matches = [app for app in apps if node_pid(app) == int(normalized)]
        if len(matches) == 1:
            app = matches[0]
            return app, *main_window(app)
    elif normalized:
        titles = [(node_name(window).casefold(), app, index, window)
                  for app in apps for index, window in app_windows(app)]
        exact_titles = [entry for entry in titles if entry[0] == normalized]
        if len(exact_titles) == 1:
            _, app, index, window = exact_titles[0]
            return app, index, window
        if not exact_titles:
            exact_apps = [app for app in apps if node_name(app).casefold() == normalized]
            if len(exact_apps) == 1 and any(entry[1] is exact_apps[0] for entry in titles):
                app = exact_apps[0]
                return app, *main_window(app)
            # Only visible, installed launchers can be selected by their exact application name.
            if len(exact_apps) <= 1 and not any(ch in selector for ch in "/\\:\n\r"):
                installed = [app for app in Gio.AppInfo.get_all()
                             if app.get_id() and app.should_show()
                             and normalized in (app.get_name().casefold(), app.get_display_name().casefold())]
                if len(installed) == 1:
                    return installed[0], None, None
                if len(installed) > 1:
                    raise RuntimeError("Multiple installed apps match this name. Choose a unique name.")
            partial_titles = [entry for entry in titles if normalized in entry[0]]
            if len(partial_titles) == 1:
                _, app, index, window = partial_titles[0]
                return app, index, window
            if not partial_titles:
                partial_apps = [app for app in apps if normalized in node_name(app).casefold()]
                if len(partial_apps) == 1:
                    app = partial_apps[0]
                    return app, *main_window(app)
    raise RuntimeError('No unique window for "{}". Use a window selector from list_apps.'.format(query))


def action_names(node, deadline):
    names = []
    count = int(safe(node.get_n_actions, 0) or 0)
    for index in range(count):
        if time.monotonic() >= deadline:
            break
        name = str(safe(lambda i=index: node.get_action_name(i), "") or "")
        description = str(
            safe(lambda i=index: node.get_action_description(i), "") or ""
        )
        label = name or description
        if label and label not in names:
            names.append(label)
    return names


def accessible_id(node):
    return str(safe(node.get_accessible_id, "") or "")


def object_identity(node):
    bus = safe(lambda: node.app.bus_name)
    path = safe(lambda: node.path)
    if bus and path and path != "/org/a11y/atspi/null":
        return [bus, path]
    return None


def window_selector(window):
    identity = object_identity(window)
    if identity is None:
        return None
    bus, path = identity
    return f"window:{bus}{path}"


def name_digest(node):
    return hashlib.sha256(node_name(node).encode("utf-8", errors="replace")).hexdigest()


def is_password(node):
    # GTK 4's password entries answer GetText with the plaintext, so their text is never read.
    return node_role(node).lower() == "password text"


def text_value(node, text_limit=DEFAULT_TEXT_LIMIT):
    if is_password(node) or not supports_interface(node, "Text"):
        return ""
    text_iface = safe(node.get_text_iface)
    if text_iface is None:
        return ""
    count = int(safe(lambda: Atspi.Text.get_character_count(text_iface), 0) or 0)
    if count <= 0:
        return ""
    end_offset = count if text_limit is None else min(count, text_limit + 1)
    value = str(safe(lambda: Atspi.Text.get_text(text_iface, 0, end_offset), "") or "")
    return limit_text(value, text_limit=text_limit)


def numeric_value(node):
    value_iface = safe(node.get_value_iface)
    if value_iface is None:
        return ""
    current = safe(lambda: Atspi.Value.get_current_value(value_iface))
    if current is None:
        return ""
    return str(current)


def element_value(node, text_limit=DEFAULT_TEXT_LIMIT):
    # GTK 4 can expose a masked entry as ordinary text. Do not send text
    # values from fields whose masking cannot be verified through AT-SPI.
    if (node_role(node).lower() in {"text", "entry", "password text"}
            or state_contains(node, Atspi.StateType.EDITABLE)
            or supports_interface(node, "EditableText")):
        return ""
    return text_value(node, text_limit=text_limit) or numeric_value(node)


def positive_int(value, fallback):
    if isinstance(value, bool):
        return fallback
    if isinstance(value, float) and not value.is_integer():
        return fallback
    try:
        integer = int(value)
    except (TypeError, ValueError):
        return fallback
    return integer if integer > 0 else fallback


def parse_text_limit(value, fallback=DEFAULT_TEXT_LIMIT):
    if isinstance(value, str) and value.lower() == "max":
        return None
    return positive_int(value, fallback)


def record_for(node, index, path, window_bounds, deadline, text_limit=DEFAULT_TEXT_LIMIT, lightweight_hidden=False):
    # Only an explicit non-SHOWING state qualifies. Errors/unknown state keep
    # full details; geometry alone cannot prove that a menu/control is hidden.
    showing = safe(lambda: node.get_state_set().contains(Atspi.StateType.SHOWING)) if lightweight_hidden else None
    omit_details = showing is not None and not bool(showing)
    bounds = None if omit_details else relative_frame(node, window_bounds)
    role = node_role(node)
    return {
        "index": index,
        "runtimeId": path[:],
        "objectIdentity": object_identity(node),
        "automationId": "" if omit_details else accessible_id(node),
        "name": limit_text(node_name(node), text_limit=text_limit),
        "nameDigest": name_digest(node),
        "controlType": role,
        "localizedControlType": role,
        "className": "" if omit_details else str(safe(node.get_toolkit_name, "") or ""),
        "value": "" if omit_details else element_value(node, text_limit=text_limit),
        "nativeWindowHandle": 0,
        "frame": bounds,
        "actions": [] if omit_details else action_names(node, deadline),
        **({"detailsOmitted": True} if omit_details else {}),
    }


def prioritized_tree_nodes(root, root_path, max_nodes, max_depth, window_bounds, deadline):
    """Bound discovery separately; retain ancestors and original AT-SPI paths."""
    import heapq
    pending, selected, seen = [], [], set()
    scanned, sequence, truncated = 0, 0, False
    scan_limit = max(64, min(max_nodes, 2500) * 4)
    collections = {"table", "tree", "tree table", "list", "list box", "scroll pane"}
    controls = {"push button", "check box", "radio button", "toggle button", "entry",
                "password text", "combo box", "slider", "spin button"}

    def enqueue(node, depth, path, in_collection, viewport):
        nonlocal scanned, sequence, truncated
        if depth > max_depth or scanned >= scan_limit:
            truncated = True
            return
        scanned += 1
        if node is None or node in seen:
            return
        seen.add(node)
        role = node_role(node).lower()
        collection = in_collection or role in collections
        showing = safe(lambda: node.get_state_set().contains(Atspi.StateType.SHOWING))
        geometry = safe(lambda: extents(node)) if collection else None
        hidden = showing is not None and not showing
        if geometry is not None and viewport is not None:
            hidden = hidden or (geometry["x"] + geometry["width"] <= viewport["x"] or
                geometry["y"] + geometry["height"] <= viewport["y"] or
                geometry["x"] >= viewport["x"] + viewport["width"] or
                geometry["y"] >= viewport["y"] + viewport["height"])
        if role == "scroll pane" and geometry is not None:
            if viewport is None:
                viewport = geometry
            else:
                x, y = max(viewport["x"], geometry["x"]), max(viewport["y"], geometry["y"])
                viewport = frame(x, y, max(0, min(viewport["x"]+viewport["width"], geometry["x"]+geometry["width"])-x),
                                 max(0, min(viewport["y"]+viewport["height"], geometry["y"]+geometry["height"])-y))
        control = role in controls or (role == "text" and supports_interface(node, "EditableText"))
        rank = 4 if hidden else (2 if control else 3) if collection else 0 if control else 1
        sequence += 1
        heapq.heappush(pending, (rank, sequence, node, depth, path, collection, viewport))

    enqueue(root, 0, tuple(root_path), False, window_bounds)
    while pending and len(selected) < max_nodes and time.monotonic() < deadline:
        _, _, node, depth, path, collection, viewport = heapq.heappop(pending)
        selected.append((path, node, depth))
        count = child_count(node)
        if depth >= max_depth:
            truncated = truncated or count > 0
            continue
        for index in range(count):
            if scanned >= scan_limit or time.monotonic() >= deadline:
                truncated = True
                break
            enqueue(child_at(node, index), depth + 1, path + (index,), collection, viewport)
    return sorted(selected, key=lambda item: item[0]), truncated or bool(pending)


def render_tree(root, window_bounds, root_path, text_limit=DEFAULT_TEXT_LIMIT, max_tree_nodes=MAX_ELEMENTS, max_tree_depth=MAX_DEPTH):
    records = []
    lines = []
    lightweight_hidden = os.environ.get("OPEN_COMPUTER_USE_LINUX_LIGHTWEIGHT_HIDDEN", "").strip().lower() in {"1", "true", "yes", "on"}

    started = time.monotonic()
    # Keep a separate interval for rendering any nodes discovered before the walk stopped.
    selected, truncated = prioritized_tree_nodes(root, root_path, max_tree_nodes, max_tree_depth, window_bounds, started + 3)
    deadline = started + 7
    for path, node, depth in selected:
        if time.monotonic() >= deadline:
            truncated = True
            break
        index = len(records)
        record = record_for(node, index, list(path), window_bounds, deadline, text_limit=text_limit, lightweight_hidden=lightweight_hidden)
        records.append(record)

        role = record["localizedControlType"] or record["controlType"] or "element"
        title = record["name"] or record["automationId"] or ""
        if record.get("detailsOmitted"):
            title += " [hidden details omitted]"
        value_segment = ""
        if record["value"] and record["value"] != title:
            value_segment = " Value: " + record["value"]
        actions_segment = ""
        if record["actions"]:
            actions_segment = " Secondary Actions: " + ", ".join(record["actions"])
        frame_segment = ""
        if record["frame"] is not None:
            f = record["frame"]
            frame_segment = " Frame: {{x: {0}, y: {1}, width: {2}, height: {3}}}".format(
                round(f["x"]),
                round(f["y"]),
                round(f["width"]),
                round(f["height"]),
            )
        line = f"{index} {role} {title}{value_segment}{actions_segment}{frame_segment}"
        lines.append("\t" * (depth + 1) + observation_line(line).rstrip(" \t"))

    if truncated or time.monotonic() >= deadline:
        lines.append("[Accessibility tree truncated: prioritized visible controls; some nodes were omitted.]")
    return records, lines


def build_snapshot(query, text_limit=DEFAULT_TEXT_LIMIT, max_tree_nodes=MAX_ELEMENTS, max_tree_depth=MAX_DEPTH, include_ax=True, include_screenshot=True):
    app, window_index, window = resolve_window(query)
    if window is None:
        return {"app": {"name": app.get_name()}, "canOpen": True, "launchID": app.get_id()}
    bounds = extents(window)
    pid = node_pid(app)
    title = node_name(window)
    image = None
    if include_screenshot:
        image = capture_x11_window(pid, bounds, title, allow_scaling=is_gtk3(app))
    records, lines = [], []
    if include_ax:
        records, lines = render_tree(
            window,
            bounds,
            [window_index],
            text_limit=text_limit,
            max_tree_nodes=max_tree_nodes,
            max_tree_depth=max_tree_depth,
        )
    name = node_name(app)
    return {
        "app": {
            "name": name,
            "bundleIdentifier": name,
            "pid": pid,
        },

        "windowTitle": limit_text(title, text_limit=text_limit),
        "windowIdentity": object_identity(window),
        "windowPath": [window_index],
        "windowBounds": bounds,

        "screenshotPngBase64": image,
        "screenshotUnavailable": "No isolated window capture is available in this desktop session."
        if include_screenshot and not image else None,
        "treeLines": lines,
        "elements": records,
    }


def list_apps_text():
    lines = []
    for app in sorted(iter_apps(), key=lambda item: (node_name(item).lower(), node_pid(item))):
        name = node_name(app)
        for _, window in app_windows(app):
            selector = window_selector(window)
            if selector is not None:
                title = node_name(window) or "untitled"
                lines.append(observation_line(f"{selector} {name} — {title}"))
    return "\n".join(lines)


def resolve_path(app, path):
    if not path:
        return None
    node = app
    for index in path:
        node = child_at(node, int(index))
        if node is None:
            return None
    return node


def same_frame(record_frame, node_frame):
    if record_frame is None or node_frame is None:
        return record_frame is node_frame
    for key in ("x", "y", "width", "height"):
        if abs(float(record_frame.get(key, 0)) - float(node_frame.get(key, 0))) > 3:
            return False
    return True


def find_element(app, window_index, bounds, record):
    if not record:
        return None
    path = record.get("runtimeId") or []
    if path[:1] != [window_index] or record.get("detailsOmitted"):
        return None
    node = resolve_path(app, path)
    identity = record.get("objectIdentity")
    if (node is not None and node_role(node) == record.get("controlType")
            and identity and identity == object_identity(node)
            and accessible_id(node) == record.get("automationId")
            and name_digest(node) == record.get("nameDigest")
            and same_frame(record.get("frame"), relative_frame(node, bounds))):
        return node
    return None


def preferred_action_index(node, app):
    for index in range(int(safe(node.get_n_actions, 0) or 0)):
        name = str(safe(lambda i=index: node.get_action_name(i), "") or "").lower()
        if name in {"click", "press"}:
            return index
        if name == "toggle" and node_role(node).lower() in {"toggle button", "check box"}:
            return index
        if (name == "activate" and node_role(node).lower() == "toggle button"
                and is_gtk3(app) and state_contains(node, Atspi.StateType.EXPANDABLE)):
            return index
    return None


def dispatch_action(call):
    try:
        confirmed = call()
    except Exception as error:
        raise RuntimeError(f"action_unverified: {error}. Input may have been delivered. Observe before retrying.") from error
    if not confirmed:
        raise RuntimeError("action_unverified: the provider did not confirm delivery. Observe before retrying.")


def do_action_by_index(node, index, before_dispatch):
    if index is None:
        return False
    before_dispatch(node)
    dispatch_action(lambda: node.do_action(int(index)))
    return True


def insert_text(node, text, toolkit, before_dispatch, require_background):
    if node is None or is_password(node):
        return False
    refuse_read_only(node)
    editable = safe(node.get_editable_text_iface)
    text_iface = safe(node.get_text_iface)
    if editable is None or text_iface is None:
        return False
    if safe(lambda: Atspi.Text.get_n_selections(text_iface)) != 0:
        raise RuntimeError("background_unavailable: cannot reliably replace an active or unknown text selection; try set_value")
    offset = int(safe(lambda: Atspi.Text.get_caret_offset(text_iface), -1))
    if offset < 0:
        raise RuntimeError("background_unavailable: the caret position is unavailable; try set_value")
    # Qt's AT-SPI adapter resizes its QString in UTF-16 units. GTK uses UTF-8 bytes.
    length = (len(text.encode("utf-16-le")) // 2 if toolkit.casefold() == "qt"
              else len(text.encode("utf-8")))
    before_dispatch(node)
    if (safe(lambda: Atspi.Text.get_n_selections(text_iface)) != 0
            or safe(lambda: Atspi.Text.get_caret_offset(text_iface)) != offset):
        raise RuntimeError("background_unavailable: the text selection or caret changed; observe again")
    require_background()
    dispatch_action(lambda: Atspi.EditableText.insert_text(editable, offset, text, length))
    return True


def verify_set_value(requested, read, numeric=False):
    def matches(actual):
        if not numeric:
            return isinstance(actual, str) and actual == requested
        try:
            observed = Decimal(str(actual))
            return observed.is_finite() and requested == observed
        except (InvalidOperation, ValueError):
            return False
    deadline = time.monotonic() + 0.6
    while True:
        if matches(safe(read)):
            return
        remaining = deadline - time.monotonic()
        if remaining <= 0:
            raise RuntimeError("set_value could not verify the requested value. Read the current value before retrying; the write may have changed the control.")
        time.sleep(min(0.05, remaining))


def refuse_read_only(node):
    # Qt 6 applies SetTextContents to a read-only line edit (it reports READ_ONLY and EDITABLE);
    # GTK 3 marks a non-editable entry only by leaving EDITABLE out.
    if state_contains(node, Atspi.StateType.READ_ONLY) or (
        node_role(node).lower() in {"text", "entry", "password text"}
        and not state_contains(node, Atspi.StateType.EDITABLE)
    ):
        raise RuntimeError("background_unavailable: the selected control is read-only; nothing was written")


def set_element_value(node, value, before_dispatch):
    value = str(value)
    if node is not None:
        refuse_read_only(node)
    if node is not None and supports_interface(node, "EditableText"):
        editable = safe(node.get_editable_text_iface)
        if editable is not None:
            before_dispatch(node)
            # A failed text write must not be retried through the numeric interface.
            dispatch_action(lambda: Atspi.EditableText.set_text_contents(editable, value))
            text = safe(node.get_text_iface) if supports_interface(node, "Text") else None
            def read():
                if text is None:
                    return None
                count = Atspi.Text.get_character_count(text)
                return Atspi.Text.get_text(text, 0, count)
            verify_set_value(value, read)
            return True
    value_iface = safe(node.get_value_iface) if node is not None else None
    if value_iface is not None:
        if not re.fullmatch(r"[+-]?(?:[0-9]+(?:\.[0-9]*)?|\.[0-9]+)(?:[eE][+-]?[0-9]+)?", value):
            raise RuntimeError("set_value requires a valid numeric value")
        try:
            requested = Decimal(value)
            number = float(requested)
        except (InvalidOperation, OverflowError, ValueError) as exc:
            raise RuntimeError("set_value requires a finite numeric value") from exc
        if not math.isfinite(number) or Decimal(str(number)) != requested:
            raise RuntimeError("set_value requires a finite numeric value representable by the control")
        before_dispatch(node)
        dispatch_action(lambda: Atspi.Value.set_current_value(value_iface, number))
        verify_set_value(requested, lambda: Atspi.Value.get_current_value(value_iface), numeric=True)
        return True
    return False


def check_focus(focus, keyboard=False):
    _, window, target = focus
    for node, state in ((window, Atspi.StateType.ACTIVE), (target, Atspi.StateType.FOCUSED)):
        if node is not None:
            node.clear_cache()
            if not state_contains(node, state):
                raise RuntimeError("foreground_changed: desktop focus changed. Observe again.")
    if keyboard and target is not None and is_password(target):
        raise RuntimeError("Cannot send keys to a password control. Nothing was sent.")


def type_focused_text(focus, text, check_desktop):
    app, _, target = focus
    if target is None or not supports_interface(target, "EditableText"):
        return False
    toolkit = str(safe(app.get_toolkit_name) or "").casefold()
    interface = safe(target.get_text_iface)
    if not interface or not (is_gtk3(app) or toolkit == "qt"):
        return False

    def focused():
        check_focus(focus)
        check_desktop()

    def all_selected():
        selection = Atspi.Text.get_selection(interface, 0)
        return selection.start_offset == 0 and selection.end_offset == Atspi.Text.get_character_count(interface)

    selections = Atspi.Text.get_n_selections(interface)
    if not selections:
        offset = Atspi.Text.get_caret_offset(interface)
        count = Atspi.Text.get_character_count(interface)
        length = len(text.encode("utf-16-le")) // 2 if toolkit == "qt" else len(text)

        def check_caret(_):
            if Atspi.Text.get_caret_offset(interface) != offset:
                raise RuntimeError("The caret moved. Observe again.")

        if not insert_text(target, text, toolkit, check_caret, focused):
            return False
        verify_set_value(text, lambda: Atspi.Text.get_text(interface, offset, offset + length)
                         if Atspi.Text.get_character_count(interface) == count + length else None)
        return True
    if selections == 1 and all_selected():
        def before_replace(_):
            focused()
            if not all_selected():
                raise RuntimeError("The selection changed. Nothing was sent.")
        if set_element_value(target, text, before_replace):
            # Replacing the entire GTK entry resets its caret to the beginning.
            focused()
            if not Atspi.Text.set_caret_offset(interface, Atspi.Text.get_character_count(interface)):
                raise RuntimeError("action_unverified: text was replaced but the caret could not be restored.")
            return True
    return False


def perform_operation(operation):
    tool = operation.get("tool")
    if tool == "get_desktop_state" or "display_id" in operation:
        return X11Desktop().perform(operation)
    Atspi.set_timeout(500, -1)
    if Atspi.init() != 0:
        raise RuntimeError("Could not connect to the AT-SPI accessibility bus.")
    if tool == "list_apps":
        return {"ok": True, "text": list_apps_text()}
    if tool == "open_app":
        app, _, window = resolve_window(operation.get("app", ""))
        if window is not None or app.get_id() != operation.get("launchID"):
            raise RuntimeError("The observed application changed. Nothing was sent.")
        flags = GLib.SpawnFlags.SEARCH_PATH | GLib.SpawnFlags.STDOUT_TO_DEV_NULL | GLib.SpawnFlags.STDERR_TO_DEV_NULL
        dispatch_action(lambda: app.launch_uris_as_manager([], None, flags, None, None, None, None))
        return {"ok": True, "text": "Launch requested. Use list_apps to verify the window."}
    if tool == "get_app_state":
        for key in ("include_ax", "include_screenshot"):
            if key in operation and not isinstance(operation[key], bool):
                raise RuntimeError(key + " must be a boolean")
        if not operation.get("include_ax", True) and not operation.get("include_screenshot", True):
            raise RuntimeError("At least one of include_ax or include_screenshot must be true")
        return {
            "ok": True,
            "snapshot": build_snapshot(
                operation.get("app", ""),
                text_limit=parse_text_limit(operation.get("text_limit"), DEFAULT_TEXT_LIMIT),
                max_tree_nodes=positive_int(operation.get("max_tree_nodes"), MAX_ELEMENTS),
                max_tree_depth=positive_int(operation.get("max_tree_depth"), MAX_DEPTH),
                include_ax=operation.get("include_ax", True),
                include_screenshot=operation.get("include_screenshot", True),
            ),
        }

    pid = operation.get("expected_pid")
    path = operation.get("windowPath")
    app = next((candidate for candidate in iter_apps() if node_pid(candidate) == pid), None)
    if app is None or not isinstance(path, list) or len(path) != 1:
        raise RuntimeError("background_unavailable: the target window is gone; observe again")
    index = path[0]
    window = next((candidate for slot, candidate in app_windows(app) if slot == index), None)
    if window is None:
        raise RuntimeError("background_unavailable: the target window is gone; observe again")
    bounds = extents(window)
    identity = operation.get("windowIdentity")
    if (not identity or identity != object_identity(window)
            or not same_frame(operation.get("windowBounds"), bounds)):
        raise RuntimeError("background_unavailable: the window changed; observe it again")

    element_record = operation.get("element")
    element = find_element(app, index, bounds, element_record)
    if element_record is not None and element is None:
        raise RuntimeError("background_unavailable: the target element changed")
    foreground_before = foreground_window()
    if foreground_before is None:
        raise RuntimeError("background_unavailable: cannot establish the current desktop focus")

    def target_is_active():
        states = safe(window.get_state_set)
        if states is None or safe(lambda: states.contains(Atspi.StateType.DEFUNCT)) is not False:
            return None
        return safe(lambda: states.contains(Atspi.StateType.ACTIVE))

    if foreground_before[0] == node_pid(app) or target_is_active() is not False:
        raise RuntimeError("background_unavailable: cannot confirm the target window is in the background")

    # GTK 4 reports SENSITIVE for controls that accept input.
    enabled_state = Atspi.StateType.SENSITIVE if gtk_major_version(app) == "4" else Atspi.StateType.ENABLED

    def require_background():
        active = target_is_active()
        if active is None:
            raise RuntimeError("background_unavailable: cannot confirm the target window is in the background")
        if foreground_window() != foreground_before or active:
            raise RuntimeError("foreground_changed: desktop focus changed before input; observe again")

    def before_dispatch(target):
        if not state_contains(target, enabled_state):
            raise RuntimeError("background_unavailable: the target control is disabled")
        require_background()

    target = element
    if tool == "click":
        if element is None or operation.get("mouse_button") not in (None, "left") or operation.get("click_count", 1) != 1:
            raise RuntimeError("background_unavailable: Linux background clicks require an accessible control")
        if not do_action_by_index(element, preferred_action_index(element, app), before_dispatch):
            raise RuntimeError("background_unavailable: the control has no supported click action")
    elif tool == "scroll":
        target = scroll_accessible(element, operation.get("direction", "down"), operation.get("pages", 1), before_dispatch)
    elif tool == "type_text":
        if element is None:
            raise RuntimeError("background_unavailable: Linux text input requires element_index")
        toolkit = str(safe(app.get_toolkit_name) or "").casefold()
        if toolkit != "qt" and not is_gtk3(app):
            raise RuntimeError("background_unavailable: this toolkit does not provide verified caret insertion; try set_value")
        if not insert_text(target, operation.get("text", ""), toolkit, before_dispatch, require_background):
            raise RuntimeError("background_unavailable: the selected control is not editable")
    elif tool == "set_value":
        if element is None or is_password(element) or not set_element_value(element, operation.get("value", ""), before_dispatch):
            raise RuntimeError("background_unavailable: the control value cannot be set")
    else:
        raise RuntimeError("background_unavailable: this action requires global input on Linux")
    time.sleep(0.12)
    if foreground_window() != foreground_before or target_is_active() is not False:
        raise RuntimeError("foreground_changed: action may have been delivered; observe before retrying")
    position = extents(target) if target is not None else None
    response = {"ok": True, "text": "Action delivered. Observe the window to verify its effect."}
    if position is not None:
        identified = capture_x11_window(pid, bounds, node_name(window), allow_scaling=is_gtk3(app), identify_only=True)
        if identified is not None:
            xid, scale = identified
            response["cursorWindow"] = xid
            response["cursorPosition"] = {"x": (position["x"] + position["width"] / 2) * scale,
                                          "y": (position["y"] + position["height"] / 2) * scale}
    return response


def foreground_window():
    if is_x11_session():
        return active_x11_window()
    return next(
        ((node_pid(app), index) for app in iter_apps() for index, window in app_windows(app)
         if state_contains(window, Atspi.StateType.ACTIVE)),
        None,
    )


def scroll_accessible(scrollbar, direction, pages, before_dispatch):
    if scrollbar is None or node_role(scrollbar).lower() != "scroll bar":
        raise RuntimeError("background_unavailable: select an observed scroll bar")
    axis = Atspi.StateType.VERTICAL if direction in {"up", "down"} else Atspi.StateType.HORIZONTAL
    value = safe(scrollbar.get_value_iface) if state_contains(scrollbar, axis) else None
    if value is None:
        raise RuntimeError("background_unavailable: the selected scroll bar does not support this direction")
    app = safe(scrollbar.get_application)
    pane = safe(scrollbar.get_parent)
    viewport = None
    # GTK 3 GtkViewport uses the visible allocation in the same units as its scroll adjustments.
    if (app is not None and pane is not None and node_role(pane).lower() == "scroll pane"
            and is_gtk3(app)):
        for index in range(child_count(pane)):
            child = child_at(pane, index)
            if child is not None and node_role(child).lower() == "viewport":
                viewport = extents(child)
                break
    if viewport is None:
        raise RuntimeError("background_unavailable: the scroll bar's page size is unavailable")
    page_size = viewport["height" if direction in {"up", "down"} else "width"]
    current = Atspi.Value.get_current_value(value)
    minimum = Atspi.Value.get_minimum_value(value)
    maximum = Atspi.Value.get_maximum_value(value)
    requested = current + (-1 if direction in {"up", "left"} else 1) * page_size * float(pages)
    requested = min(max(requested, minimum), maximum)
    before_dispatch(scrollbar)
    dispatch_action(lambda: Atspi.Value.set_current_value(value, requested))
    return scrollbar


def main():
    require_desktop_session()
    operation = json.load(sys.stdin.buffer)
    try:
        response = perform_operation(operation)
    except Exception as exc:
        response = {"ok": False, "error": str(exc)}
    print(json.dumps(response, separators=(",", ":")))


if __name__ == "__main__" and "--portal" not in sys.argv:
    try:
        main()
    except Exception:
        print(json.dumps({"ok": False, "error": traceback.format_exc()}))
