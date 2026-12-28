//! Local, stdio MCP tools for the logged-in desktop. The tools never use RustDesk's
//! ordinary remote mouse and keyboard path.

mod bridge;
#[cfg(any(target_os = "linux", target_os = "windows"))]
mod cursor;
#[cfg(any(target_os = "linux", target_os = "windows"))]
mod desktop_process;
#[cfg(windows)]
mod windows_directory;

use serde_json::{json, Map, Value};
use std::{
    io::{self, BufRead, Read, Write},
    time::Instant,
};

const REQUEST_LIMIT: u64 = 128 * 1024;
const TEXT_LIMIT: usize = 8 * 1024;
const SNAPSHOT_TTL: std::time::Duration = std::time::Duration::from_secs(120);
pub(super) const RESPONSE_LIMIT: u64 = 16 * 1024 * 1024;

type Object = Map<String, Value>;
type Result<T> = std::result::Result<T, String>;

struct Snapshot {
    id: Value,
    observed_at: Instant,
    app: String,
    state: Value,
    image_size: Option<(u32, u32)>,
}

#[derive(Default)]
struct Session {
    remote: bool,
    sequence: u64,
    snapshot: Option<Snapshot>,
    backend: bridge::Backend,
}

pub(crate) struct RemoteSession(Session);

impl Default for RemoteSession {
    fn default() -> Self {
        Self(Session {
            remote: true,
            backend: bridge::Backend::remote(),
            ..Session::default()
        })
    }
}

impl RemoteSession {
    pub(crate) fn end(&mut self) -> Result<()> {
        self.0.snapshot = None;
        self.0.backend.end_session()
    }
}

pub(crate) fn handle_remote_request(session: &mut RemoteSession, request: Value) -> Option<Value> {
    session.0.handle_value(request)
}

pub(super) fn run_cli_if_requested() {
    if std::env::args_os().nth(1).as_deref() != Some(std::ffi::OsStr::new("--computer-use")) {
        return;
    }
    let status = match run() {
        Ok(()) => 0,
        Err(error) => {
            let _ = writeln!(io::stderr().lock(), "Computer Use: {error}");
            1
        }
    };
    std::process::exit(status);
}

fn run() -> io::Result<()> {
    if let Some(option) = std::env::args_os().nth(2) {
        if option != "--license" {
            return Err(io::Error::new(
                io::ErrorKind::InvalidInput,
                "Usage: --computer-use [--license]",
            ));
        }
        #[cfg(windows)]
        {
            use std::os::windows::io::AsRawHandle;
            use winapi::um::wincon::{AttachConsole, ATTACH_PARENT_PROCESS};
            let handle = io::stdout().as_raw_handle();
            if (handle.is_null() || handle as isize == -1)
                && unsafe { AttachConsole(ATTACH_PARENT_PROCESS) } == 0
            {
                return Err(io::Error::last_os_error());
            }
        }
        let mut output = io::stdout().lock();
        output.write_all(include_bytes!("OpenComputerUse-LICENSE.txt"))?;
        return output.flush();
    }
    #[cfg(windows)]
    if crate::platform::windows::is_elevated(None).map_err(io::Error::other)? {
        return Err(io::Error::new(
            io::ErrorKind::PermissionDenied,
            "Run Computer Use with the signed-in user's standard permissions.",
        ));
    }
    serve_stdio(io::stdin().lock(), io::stdout().lock())
}

fn serve_stdio(mut input: impl BufRead, mut output: impl Write) -> io::Result<()> {
    let mut session = Session::default();
    let mut line = Vec::new();
    loop {
        line.clear();
        if (&mut input)
            .take(REQUEST_LIMIT + 1)
            .read_until(b'\n', &mut line)?
            == 0
        {
            break;
        }
        if line.len() as u64 > REQUEST_LIMIT {
            // A partial frame cannot provide a reliable JSON-RPC request ID.
            return Err(io::Error::new(
                io::ErrorKind::InvalidData,
                "Computer Use request is too large",
            ));
        }
        if !line.ends_with(b"\n") {
            return Err(io::Error::new(
                io::ErrorKind::UnexpectedEof,
                "Incomplete Computer Use request",
            ));
        }
        if let Some(response) = session.handle(&line) {
            serde_json::to_writer(&mut output, &response)?;
            output.write_all(b"\n")?;
            output.flush()?;
        }
    }
    Ok(())
}

impl Session {
    fn next_snapshot_id(&mut self) -> Value {
        if self.remote {
            json!(uuid::Uuid::new_v4().to_string())
        } else {
            self.sequence += 1;
            json!(self.sequence)
        }
    }

    fn handle(&mut self, line: &[u8]) -> Option<Value> {
        let request: Value = match serde_json::from_slice(line) {
            Ok(value) => value,
            Err(_) => return Some(rpc_error(Value::Null, -32700, "Parse error")),
        };
        self.handle_value(request)
    }

    fn handle_value(&mut self, request: Value) -> Option<Value> {
        let id = request.get("id").cloned();
        let method = request["method"].as_str();
        if request["jsonrpc"] != "2.0"
            || method.is_none()
            || id.as_ref().is_some_and(|id| {
                !id.is_string() && !id.as_f64().is_some_and(|id| id.fract() == 0.0)
            })
        {
            return Some(rpc_error(Value::Null, -32600, "Invalid request"));
        }
        let Some(id) = id else {
            if method == Some("notifications/turn-ended") {
                self.snapshot = None;
                if let Err(error) = self.backend.end_session() {
                    let _ = writeln!(io::stderr().lock(), "Computer Use: {error}");
                }
            }
            return None;
        };
        let result = match method.unwrap_or_default() {
            "initialize" => {
                let params = &request["params"];
                let Some(requested_version) = params["protocolVersion"]
                    .as_str()
                    .filter(|version| !version.trim().is_empty())
                else {
                    return Some(rpc_error(id, -32602, "Expected a protocolVersion string"));
                };
                if !params["capabilities"].is_object()
                    || !params["clientInfo"]["name"].is_string()
                    || !params["clientInfo"]["version"].is_string()
                {
                    return Some(rpc_error(
                        id,
                        -32602,
                        "Expected capabilities and clientInfo",
                    ));
                }
                let version = match requested_version {
                    "2024-11-05" | "2025-03-26" | "2025-06-18" | "2025-11-25" => requested_version,
                    _ => "2025-11-25",
                };
                json!({"protocolVersion": version, "capabilities": {"tools": {}},
                    "serverInfo": {"name": "rustdesk-computer-use", "version": "0.1.0"}})
            }
            "ping" => json!({}),
            "tools/list" => json!({"tools": tool_definitions(self.remote)}),
            "tools/call" => {
                let params = &request["params"];
                let Some(name) = params["name"].as_str() else {
                    return Some(rpc_error(id, -32602, "Expected a tool name"));
                };
                let definitions = tool_definitions(self.remote);
                let Some(tool) = definitions.iter().find(|tool| tool["name"] == name) else {
                    return Some(rpc_error(id, -32602, &format!("Unknown tool: {name}")));
                };
                let empty = Object::new();
                let args = match params.get("arguments") {
                    Some(Value::Object(args)) => args,
                    None => &empty,
                    _ => return Some(rpc_error(id, -32602, "Expected an arguments object")),
                };
                let schema = &tool["inputSchema"];
                if let Some(key) = args
                    .keys()
                    .find(|key| schema["properties"].get(key.as_str()).is_none())
                {
                    tool_error(&format!("Unknown argument: {key}"))
                } else if let Some(key) = schema["required"]
                    .as_array()
                    .into_iter()
                    .flatten()
                    .filter_map(Value::as_str)
                    .find(|key| !args.contains_key(*key))
                {
                    tool_error(&format!("Missing argument: {key}"))
                } else {
                    self.call(name, args)
                }
            }
            _ => return Some(rpc_error(id, -32601, "Method not found")),
        };
        Some(json!({"jsonrpc": "2.0", "id": id, "result": result}))
    }

    fn call(&mut self, name: &str, args: &Object) -> Value {
        match self.perform(name, args) {
            Ok((text, image)) => {
                let mut content = vec![json!({"type": "text", "text": text})];
                if let Some(data) = image {
                    content.push(json!({"type": "image", "data": data, "mimeType": "image/png"}));
                }
                json!({"content": content, "isError": false})
            }
            Err(message) => tool_error(&message),
        }
    }

    fn perform(&mut self, name: &str, args: &Object) -> Result<(String, Option<String>)> {
        if name == "end_session" {
            self.snapshot = None;
            self.backend.end_session()?;
            return Ok(("Computer Use session cleared.".into(), None));
        }
        if name == "list_apps" {
            self.snapshot = None;
            let response = self.backend.perform(json!({"tool": name}))?;
            let text = response["text"].as_str().unwrap_or_default();
            return Ok((escape_observation_separators(text), None));
        }
        if matches!(name, "get_app_state" | "get_desktop_state") {
            let desktop = name == "get_desktop_state";
            let app = if desktop {
                ""
            } else {
                string(args, "app", false)?
            };
            let include_ax = !desktop && boolean(args, "include_ax")?;
            let include_screenshot = desktop || boolean(args, "include_screenshot")?;
            if !include_ax && !include_screenshot {
                return Err("At least one observation type is required.".into());
            }
            self.snapshot = None;
            let request = if desktop {
                let mut request = json!({"tool": name});
                if let Some(id) = args.get("display_id") {
                    let id = unsigned_integer(id)
                        .filter(|id| (1..=u64::from(u32::MAX)).contains(id))
                        .ok_or("Invalid display_id.")?;
                    request["display_id"] = json!(id);
                }
                request
            } else {
                json!({"tool": name, "app": app,
                    "include_ax": include_ax, "include_screenshot": include_screenshot})
            };
            let response = self.backend.perform(request)?;
            let mut state = response["snapshot"]
                .as_object()
                .cloned()
                .ok_or("Missing observation state")?;
            let image = state.remove("screenshotPngBase64");
            let image = image
                .as_ref()
                .and_then(Value::as_str)
                .filter(|_| include_screenshot);
            let image_size = image.and_then(png_dimensions);
            if desktop
                && (image_size.is_none()
                    || state.get("displayID").and_then(Value::as_u64).is_none())
            {
                return Err(
                    "No usable desktop screenshot. Check screen recording permission.".into(),
                );
            }
            validate_observation(&state, include_ax, image_size.is_some())?;
            if let Some((width, height)) = image_size {
                state.insert("screenshotWidth".into(), json!(width));
                state.insert("screenshotHeight".into(), json!(height));
            } else if include_screenshot
                && state
                    .get("screenshotUnavailable")
                    .and_then(Value::as_str)
                    .is_none()
            {
                state.insert(
                    "screenshotUnavailable".into(),
                    json!("No usable window screenshot."),
                );
            }
            let id = self.next_snapshot_id();
            state.insert("snapshot_id".into(), id.clone());
            let state = Value::Object(state);
            let text = render_snapshot(&state);
            self.snapshot = Some(Snapshot {
                id,
                observed_at: Instant::now(),
                app: app.into(),
                state,
                image_size,
            });
            return Ok((
                text,
                image.filter(|_| image_size.is_some()).map(str::to_owned),
            ));
        }
        let snapshot = self
            .snapshot
            .as_ref()
            .filter(|snapshot| {
                snapshot.observed_at.elapsed() < SNAPSHOT_TTL
                    && args.get("snapshot_id").is_some_and(|id| {
                        if self.remote {
                            id == &snapshot.id
                        } else {
                            unsigned_integer(id) == snapshot.id.as_u64()
                        }
                    })
            })
            .ok_or("background_unavailable: Observe again with get_app_state or get_desktop_state and use its current snapshot_id.")?;
        let request = snapshot.action(name, args)?;
        // Consume the observation before dispatch. A timeout can occur after input was sent.
        self.snapshot = None;
        let response = self.backend.perform(request)?;
        let message = response["text"]
            .as_str()
            .unwrap_or("Action delivered. Observe the window before retrying.");
        Ok((message.to_owned(), None))
    }
}

fn validate_observation(state: &Object, include_ax: bool, has_image: bool) -> Result<()> {
    if state.get("canOpen") == Some(&Value::Bool(true)) {
        return Ok(());
    }
    if has_image
        || (include_ax
            && state
                .get("elements")
                .and_then(Value::as_array)
                .is_some_and(|elements| !elements.is_empty()))
    {
        return Ok(());
    }
    Err(state
        .get("screenshotUnavailable")
        .and_then(Value::as_str)
        .or_else(|| {
            state
                .get("accessibilityUnavailable")
                .and_then(Value::as_str)
        })
        .unwrap_or("No usable window observation was returned.")
        .to_owned())
}

impl Snapshot {
    fn element(&self, index: u64) -> Option<&Value> {
        self.state["elements"]
            .as_array()?
            .iter()
            .find(|value| value["index"].as_u64() == Some(index))
    }

    fn action(&self, name: &str, args: &Object) -> Result<Value> {
        if name == "open_app" {
            if self.state["canOpen"] != true {
                return Err("background_unavailable: Observe an installed app without a window before opening it.".into());
            }
            return Ok(json!({"tool": name, "app": self.app, "launchID": self.state["launchID"]}));
        }
        let desktop = self.state["displayID"].is_u64();
        let pid = self.state["app"]["pid"]
            .as_u64()
            .filter(|pid| desktop || *pid > 0)
            .ok_or("The observation did not identify the target process.")?;
        let mut request = if desktop {
            if args.contains_key("element_index") || name == "set_value" {
                return Err("Desktop input uses screenshot coordinates, not element_index.".into());
            }
            json!({"tool": name, "display_id": self.state["displayID"], "expected_pid": pid,
                "desktopIdentity": self.state["desktopIdentity"], "windowBounds": self.state["windowBounds"]})
        } else {
            json!({"tool": name, "app": self.app, "expected_pid": pid,
                "windowHandle": self.state["windowHandle"], "windowBounds": self.state["windowBounds"],
                "windowPath": self.state["windowPath"], "windowIdentity": self.state["windowIdentity"]})
        };
        let element = match args.get("element_index") {
            None => None,
            Some(value) => {
                let index = unsigned_integer(value).ok_or("Invalid element_index.")?;
                Some(
                    self.element(index)
                        .ok_or("The selected element is absent from the snapshot.")?,
                )
            }
        };
        if let Some(element) = element {
            request["element"] = element.clone();
        }
        #[cfg(target_os = "windows")]
        if !desktop && name == "type_text" && element.is_none() {
            if let Some(focus) = self.state["focusedElementIndex"]
                .as_u64()
                .and_then(|index| self.element(index))
            {
                request["keyboardFocusElement"] = focus.clone();
            }
        }
        let pixel_click = name == "click"
            && element.is_none()
            && args.contains_key("x")
            && args.contains_key("y");
        let desktop_only = name == "move"
            || (!cfg!(target_os = "macos")
                && (pixel_click || matches!(name, "drag" | "press_key")));
        if !desktop && desktop_only {
            return Err(
                "background_unavailable: Call get_desktop_state before using desktop input.".into(),
            );
        }
        match name {
            "click" => {
                match (
                    element.is_some(),
                    args.contains_key("x"),
                    args.contains_key("y"),
                ) {
                    (true, false, false) => {}
                    (false, true, true) => {
                        let (x, y) = self.point(args, "x", "y")?;
                        request["x"] = json!(x);
                        request["y"] = json!(y);
                    }
                    _ => return Err("Provide either element_index or both x and y.".into()),
                }
                let button = args
                    .get("mouse_button")
                    .map_or(Some("left"), Value::as_str)
                    .filter(|value| ["left", "right", "middle"].contains(value))
                    .ok_or("Invalid mouse_button.")?;
                let count = args
                    .get("click_count")
                    .map_or(Some(1), unsigned_integer)
                    .filter(|value| (1..=3).contains(value))
                    .ok_or("click_count must be between 1 and 3.")?;
                request["mouse_button"] = json!(button);
                request["click_count"] = json!(count);
            }
            "move" => {
                let (x, y) = self.point(args, "x", "y")?;
                request["x"] = json!(x);
                request["y"] = json!(y);
            }
            "scroll" => {
                if desktop {
                    let (x, y) = self.point(args, "x", "y")?;
                    request["x"] = json!(x);
                    request["y"] = json!(y);
                } else if element.is_none() || args.contains_key("x") || args.contains_key("y") {
                    return Err("element_index is required.".into());
                }
                let direction = string(args, "direction", false)?;
                if !["up", "down", "left", "right"].contains(&direction) {
                    return Err("Invalid direction.".into());
                }
                let pages = args
                    .get("pages")
                    .map_or(Some(1.0), Value::as_f64)
                    .filter(|value| (0.1..=10.0).contains(value))
                    .ok_or("pages must be between 0.1 and 10.")?;
                if !desktop && !cfg!(target_os = "linux") && pages.fract() != 0.0 {
                    return Err("pages must be a whole number on this platform.".into());
                }
                request["direction"] = json!(direction);
                request["pages"] = json!(pages);
            }
            "drag" => {
                let (from_x, from_y) = self.point(args, "from_x", "from_y")?;
                let (to_x, to_y) = self.point(args, "to_x", "to_y")?;
                request["from_x"] = json!(from_x);
                request["from_y"] = json!(from_y);
                request["to_x"] = json!(to_x);
                request["to_y"] = json!(to_y);
            }
            "press_key" => request["key"] = json!(string(args, "key", false)?),
            "type_text" | "set_value" => {
                let field = if name == "type_text" { "text" } else { "value" };
                if name == "set_value" && element.is_none() {
                    return Err("element_index is required.".into());
                }
                let value = string(args, field, true)?;
                if name == "type_text" && value.is_empty() {
                    return Err("text must not be empty.".into());
                }
                if value.contains('\0') {
                    return Err(format!("{field} must not contain NUL characters."));
                }
                if value.chars().count() > TEXT_LIMIT {
                    return Err(format!("{field} must not exceed {TEXT_LIMIT} characters."));
                }
                request[field] = json!(value);
            }
            _ => return Err("Unknown action.".into()),
        }
        Ok(request)
    }

    fn point(&self, args: &Object, x: &str, y: &str) -> Result<(f64, f64)> {
        let (image_width, image_height) = self
            .image_size
            .ok_or("Coordinate actions require a window screenshot.")?;
        let bounds = &self.state["windowBounds"];
        let width = bounds["width"]
            .as_f64()
            .filter(|value| *value > 0.0)
            .ok_or("Invalid window width.")?;
        let height = bounds["height"]
            .as_f64()
            .filter(|value| *value > 0.0)
            .ok_or("Invalid window height.")?;
        let x = args
            .get(x)
            .and_then(Value::as_f64)
            .filter(|x| (0.0..f64::from(image_width)).contains(x))
            .ok_or("Screenshot x coordinate is outside the window.")?;
        let y = args
            .get(y)
            .and_then(Value::as_f64)
            .filter(|y| (0.0..f64::from(image_height)).contains(y))
            .ok_or("Screenshot y coordinate is outside the window.")?;
        Ok((
            x * width / f64::from(image_width),
            y * height / f64::from(image_height),
        ))
    }
}

fn escape_observation_separators(text: &str) -> String {
    // The platform renderers escape embedded CR and LF before joining records.
    let mut escaped = String::with_capacity(text.len());
    for character in text.chars() {
        match character {
            '\u{b}' => escaped.push_str(r"\u000b"),
            '\u{c}' => escaped.push_str(r"\u000c"),
            '\u{1c}' => escaped.push_str(r"\u001c"),
            '\u{1d}' => escaped.push_str(r"\u001d"),
            '\u{1e}' => escaped.push_str(r"\u001e"),
            '\u{85}' => escaped.push_str(r"\u0085"),
            '\u{2028}' => escaped.push_str(r"\u2028"),
            '\u{2029}' => escaped.push_str(r"\u2029"),
            _ => escaped.push(character),
        }
    }
    escaped
}

fn render_snapshot(state: &Value) -> String {
    // JSON formatting escapes embedded CR and LF in window and app names.
    if state["canOpen"] == true {
        return format!(
            "snapshot_id: {}\nApp: {}\nNo window. Use open_app to launch this installed app.",
            state["snapshot_id"], state["app"]
        );
    }
    let mut result = if state["displayID"].is_u64() {
        format!(
            "snapshot_id: {}\nDesktop display_id: {} (available: {})\nFrontmost app: {}\nUse screenshot pixels from the top left. Input affects the foreground.",
            state["snapshot_id"], state["displayID"], state["displayIDs"], state["app"]
        )
    } else {
        format!(
            "snapshot_id: {}\nApp: {}\nWindow: {}",
            state["snapshot_id"], state["app"], state["windowTitle"]
        )
    };
    if let Some(issue) = state["screenshotUnavailable"].as_str() {
        result.push_str(&format!("\nScreenshot: {issue}"));
    } else if let (Some(width), Some(height)) = (
        state["screenshotWidth"].as_u64(),
        state["screenshotHeight"].as_u64(),
    ) {
        result.push_str(&format!("\nScreenshot: {width} × {height} pixels"));
    }
    if let Some(issue) = state["accessibilityUnavailable"].as_str() {
        result.push_str(&format!("\nAccessibility: {issue}"));
    }
    if let Some(index) = state["focusedElementIndex"].as_u64() {
        result.push_str(&format!("\nFocused element_index: {index}"));
    }
    if let Some(coordinates) = state["elementCoordinates"].as_str() {
        result.push_str(&format!("\nElement frame coordinates: {coordinates}"));
    }
    if let Some(lines) = state["treeLines"].as_array() {
        for line in lines.iter().filter_map(Value::as_str) {
            result.push('\n');
            result.push_str(line);
        }
    } else if let Some(elements) = state["elements"].as_array() {
        for element in elements {
            result.push_str(&format!(
                "\n{} {} {} {}",
                element["index"],
                element["controlType"],
                element["name"],
                element
                    .get("value")
                    .map(Value::to_string)
                    .unwrap_or_default()
            ));
            if let Some(frame) = element.get("frame").filter(|frame| frame.is_object()) {
                result.push_str(&format!(" Frame: {frame}"));
            }
            if let Some(actions) = element["actions"]
                .as_array()
                .filter(|actions| !actions.is_empty())
            {
                let actions: Vec<_> = actions.iter().filter_map(Value::as_str).collect();
                let actions = actions.join(", ").replace('\r', "\\r").replace('\n', "\\n");
                result.push_str(&format!(" Actions: {actions}"));
            }
        }
    }
    if state["treeTruncated"] == true {
        result.push_str("\n[Accessibility tree truncated: some controls were omitted.]");
    }
    escape_observation_separators(&result)
}

fn png_dimensions(encoded: &str) -> Option<(u32, u32)> {
    // The first 32 base64 symbols decode to the 24-byte PNG signature and IHDR dimensions.
    const DIGITS: &[u8] = b"ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/";
    let mut header = [0_u8; 24];
    for (input, decoded) in encoded
        .as_bytes()
        .get(..32)?
        .chunks_exact(4)
        .zip(header.chunks_exact_mut(3))
    {
        let mut value = 0_u32;
        for digit in input {
            value = (value << 6) | DIGITS.iter().position(|candidate| candidate == digit)? as u32;
        }
        decoded.copy_from_slice(&value.to_be_bytes()[1..]);
    }
    if &header[..8] != b"\x89PNG\r\n\x1a\n" || &header[12..16] != b"IHDR" {
        return None;
    }
    let width = u32::from_be_bytes(header[16..20].try_into().ok()?);
    let height = u32::from_be_bytes(header[20..24].try_into().ok()?);
    (width > 0 && height > 0).then_some((width, height))
}

fn string<'a>(args: &'a Object, key: &str, empty: bool) -> Result<&'a str> {
    args.get(key)
        .and_then(Value::as_str)
        .filter(|value| empty || !value.trim().is_empty())
        .ok_or_else(|| format!("Expected a string argument: {key}."))
}

fn unsigned_integer(value: &Value) -> Option<u64> {
    value.as_u64().or_else(|| {
        let number = value.as_f64()?;
        // u64::MAX rounds up to 2^64 as f64, so the upper bound is exclusive.
        (number >= 0.0 && number < u64::MAX as f64 && number.fract() == 0.0)
            .then_some(number as u64)
    })
}

fn boolean(args: &Object, key: &str) -> Result<bool> {
    args.get(key)
        .map_or(Some(true), Value::as_bool)
        .ok_or_else(|| format!("{key} must be a boolean."))
}

fn rpc_error(id: Value, code: i32, message: &str) -> Value {
    json!({"jsonrpc": "2.0", "id": id, "error": {"code": code, "message": message}})
}

fn tool_error(message: &str) -> Value {
    json!({"content": [{"type": "text", "text": message}], "isError": true})
}

fn tool_definitions(remote: bool) -> Vec<Value> {
    fn schema(name: &str, description: &str, properties: Object, required: &[&str]) -> Value {
        json!({"name": name, "description": description, "inputSchema": {
            "type": "object", "properties": properties, "required": required, "additionalProperties": false}})
    }
    fn fields(items: &[(&str, &str)]) -> Object {
        items
            .iter()
            .map(|(key, kind)| ((*key).to_owned(), json!({"type": kind})))
            .collect()
    }
    let mut definitions = vec![
        schema("list_apps", "List applications or windows on this desktop.", Object::new(), &[]),
        schema("get_app_state", "Observe a window from list_apps, or use the exact name of an installed app to prepare open_app. Returns a single-use snapshot_id.",
            fields(&[("app", "string"), ("include_ax", "boolean"), ("include_screenshot", "boolean")]), &["app"]),
        schema("get_desktop_state", "Capture a full display, including the system UI. Returns display IDs, a screenshot and a single-use snapshot_id for foreground actions. Observe again after every action.",
            fields(&[("display_id", "integer")]), &[]),
        schema("end_session", "Clear the current observation and cursor.", Object::new(), &[]),
    ];
    let actions: &[(&str, &str, &[(&str, &str)], &[&str])] = &[
        (
            "move",
            "Move the pointer to a desktop screenshot pixel to hover or reveal a hidden panel.",
            &[("x", "number"), ("y", "number")],
            &["x", "y"],
        ),
        (
            "open_app",
            if cfg!(target_os = "macos") {
                "Launch the installed application identified by get_app_state in the background. Verify with list_apps afterwards."
            } else {
                "Launch the installed application identified by get_app_state. It may take focus. Verify with list_apps afterwards."
            },
            &[],
            &[],
        ),
        (
            "click",
            "Click a desktop screenshot pixel (left, right or middle, 1-3 clicks), or a background window control by element_index. macOS also supports verified window pixels.",
            &[
                ("element_index", "integer"),
                ("x", "number"),
                ("y", "number"),
                ("mouse_button", "string"),
                ("click_count", "integer"),
            ],
            &[],
        ),
        (
            "scroll",
            "Scroll at desktop pixel x,y (0.1 to 10 pages), or scroll a window element_index. Direction: up, down, left, right. Use whole pages for macOS and Windows background controls.",
            &[
                ("element_index", "integer"),
                ("x", "number"),
                ("y", "number"),
                ("direction", "string"),
                ("pages", "number"),
            ],
            &["direction"],
        ),
        (
            "drag",
            "Drag between two pixels of a desktop screenshot. On macOS, also accepts verified window points.",
            &[
                ("from_x", "number"),
                ("from_y", "number"),
                ("to_x", "number"),
                ("to_y", "number"),
            ],
            &["from_x", "from_y", "to_x", "to_y"],
        ),
        (
            "press_key",
            "Send a key or shortcut to the desktop (e.g. ctrl+l, win+r, super, cmd+space). macOS also supports an observed background window focus.",
            &[("key", "string")],
            &["key"],
        ),
        (
            "type_text",
            "Type Unicode text at desktop focus or into a background window control (element_index required for Linux window controls).",
            &[("text", "string"), ("element_index", "integer")],
            &["text"],
        ),
        (
            "set_value",
            "Set an editable element's value, preserving text and whitespace.",
            &[("element_index", "integer"), ("value", "string")],
            &["element_index", "value"],
        ),
    ];
    for &(name, description, parameters, mandatory) in actions {
        let mut properties = fields(parameters);
        for field in ["text", "value"] {
            if let Some(property) = properties.get_mut(field) {
                property["maxLength"] = json!(TEXT_LIMIT);
            }
        }
        let id_type = if remote { "string" } else { "integer" };
        properties.insert("snapshot_id".into(), json!({"type": id_type}));
        let required = std::iter::once("snapshot_id")
            .chain(mandatory.iter().copied())
            .collect::<Vec<_>>();
        let mut definition = schema(name, description, properties, &required);
        if matches!(name, "click" | "scroll") {
            definition["inputSchema"]["oneOf"] = json!([
                {"required": ["element_index"], "not": {"anyOf": [{"required": ["x"]}, {"required": ["y"]}]}},
                {"required": ["x", "y"], "not": {"required": ["element_index"]}}
            ]);
        }
        definitions.push(definition);
    }
    definitions
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn echoes_integer_request_ids_written_as_decimals() {
        let response = Session::default()
            .handle(br#"{"jsonrpc":"2.0","id":1.0,"method":"ping"}"#)
            .unwrap();
        assert_eq!(response["id"], json!(1.0));
        assert_eq!(response["result"], json!({}));
    }

    #[test]
    fn rejects_malformed_initialization_before_negotiating_the_version() {
        let mut session = Session::default();
        let mut request = json!({"jsonrpc": "2.0", "id": "init", "method": "initialize",
            "params": {"protocolVersion": "2030-01-01", "capabilities": {},
                "clientInfo": {"name": "Example", "version": "1"}}});
        for (field, invalid) in [
            ("protocolVersion", json!(123)),
            ("capabilities", json!(null)),
            ("clientInfo", json!({"name": "Example"})),
        ] {
            let mut invalid_request = request.clone();
            invalid_request["params"][field] = invalid;
            let response = session
                .handle(invalid_request.to_string().as_bytes())
                .unwrap();
            assert_eq!(response["id"], "init");
            assert_eq!(response["error"]["code"], -32602);
        }
        let response = session.handle(request.to_string().as_bytes()).unwrap();
        assert_eq!(response["result"]["protocolVersion"], "2025-11-25");
        request["params"]["protocolVersion"] = json!("2025-06-18");
        let response = session.handle(request.to_string().as_bytes()).unwrap();
        assert_eq!(response["result"]["protocolVersion"], "2025-06-18");
    }

    #[test]
    fn stdio_discovers_tools_before_connecting_to_desktop() {
        let mut session = Session::default();
        let result = session
            .handle(br#"{"jsonrpc":"2.0","method":"tools/list","id":4}"#)
            .unwrap();
        let tools = result["result"]["tools"].as_array().unwrap();
        assert_eq!(result["id"], 4);
        for tool in [
            "get_app_state",
            "list_apps",
            "get_desktop_state",
            "open_app",
            "move",
            "drag",
            "press_key",
            "click",
            "type_text",
            "set_value",
            "scroll",
            "end_session",
        ] {
            assert!(tools.iter().any(|item| item["name"] == tool), "{tool}");
        }
        for name in ["click", "scroll"] {
            let tool = tools.iter().find(|t| t["name"] == name).unwrap();
            let schema = &tool["inputSchema"];
            assert!(schema["properties"]["x"].is_object());
            assert!(schema["properties"]["element_index"].is_object());
            assert_eq!(schema["oneOf"].as_array().unwrap().len(), 2);
        }
    }

    #[test]
    fn desktop_input_is_bound_to_the_observed_display_and_pixels() {
        let mut snapshot = Snapshot {
            id: json!(2),
            observed_at: Instant::now(),
            app: String::new(),
            state: json!({"displayID": 42, "app": {"pid": 7}, "desktopIdentity": {"focus": 12},
                "windowBounds":{"x":-2000,"y":-20,"width":2000,"height":1000}}),
            image_size: Some((1000, 500)),
        };
        let point = json!({"x":50,"y":30,"display_id":1,"direction":"down","pages":0.5});
        for tool in ["click", "move", "scroll"] {
            let request = snapshot.action(tool, point.as_object().unwrap()).unwrap();
            assert_eq!(request["display_id"], 42);
            assert_eq!(request["expected_pid"], 7);
            assert_eq!(request["desktopIdentity"]["focus"], 12);
            assert_eq!(request["windowBounds"]["x"], -2000);
            assert_eq!(request["x"], 100.0);
            assert_eq!(request["y"], 60.0);
        }
        for args in [
            json!({"x":1000,"y":1}),
            json!({"x":1,"y":-1}),
            json!({"element_index":0}),
        ] {
            assert!(snapshot.action("click", args.as_object().unwrap()).is_err());
        }
        snapshot.state.as_object_mut().unwrap().remove("displayID");
        snapshot.image_size = None;
        assert!(snapshot.action("move", point.as_object().unwrap()).is_err());
        #[cfg(not(target_os = "macos"))]
        for (name, args) in [
            ("click", point),
            ("drag", json!({"from_x":1,"from_y":2,"to_x":3,"to_y":4})),
            ("press_key", json!({"key":"enter"})),
        ] {
            assert_eq!(
                snapshot.action(name, args.as_object().unwrap()),
                Err(
                    "background_unavailable: Call get_desktop_state before using desktop input."
                        .into()
                )
            );
        }
    }

    #[test]
    fn open_app_only_uses_the_installed_application_from_the_observation() {
        let mut snapshot = Snapshot {
            id: json!(1),
            observed_at: Instant::now(),
            app: "Example".into(),
            state: json!({"canOpen": true, "launchID": "observed"}),
            image_size: None,
        };
        let args = json!({"app":"other", "launchID":"unobserved"});
        assert_eq!(
            snapshot
                .action("open_app", args.as_object().unwrap())
                .unwrap(),
            json!({"tool":"open_app", "app":"Example", "launchID":"observed"})
        );
        snapshot.state = json!({"app": {"pid": 8}, "windowHandle": 9});
        assert!(snapshot.action("open_app", &Object::new()).is_err());
    }

    #[test]
    fn remote_session_handles_mcp_requests_without_stdio() {
        let mut session = RemoteSession::default();
        let response = handle_remote_request(
            &mut session,
            json!({"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-11-25","capabilities":{},"clientInfo":{"name":"remote","version":"1"}}}),
        ).unwrap();
        assert_eq!(response["jsonrpc"], "2.0");
        assert_eq!(response["id"], 1);
        assert_eq!(response["result"]["protocolVersion"], "2025-11-25");
        let notification = json!({"jsonrpc":"2.0","method":"notifications/initialized"});
        assert_eq!(handle_remote_request(&mut session, notification), None);
    }

    #[test]
    fn remote_action_rejects_snapshot_from_a_replaced_session() {
        let old_id = RemoteSession::default().0.next_snapshot_id();
        let mut current = RemoteSession::default();
        current.0.snapshot = Some(Snapshot {
            id: current.0.next_snapshot_id(),
            observed_at: Instant::now(),
            app: "Example".into(),
            state: json!({}),
            image_size: None,
        });
        let response = handle_remote_request(&mut current, json!({
            "jsonrpc": "2.0", "id": 1, "method": "tools/call",
            "params": {"name": "click", "arguments": {"element_index": 0, "snapshot_id": old_id}}
        })).unwrap();
        assert_eq!(response["result"]["isError"], true);
        assert_eq!(
            response["result"]["content"][0]["text"],
            "background_unavailable: Observe again with get_app_state or get_desktop_state and use its current snapshot_id."
        );
    }

    #[test]
    fn refuses_input_without_a_current_snapshot() {
        let mut session = Session::default();
        let result = session.handle(br#"{"jsonrpc":"2.0","method":"tools/call","id":7,"params":{"name":"click","arguments":{"snapshot_id":1,"element_index":0}}}"#).unwrap();
        assert_eq!(result["result"]["isError"], true);
        assert!(result["result"]["content"][0]["text"]
            .as_str()
            .unwrap()
            .contains("get_app_state"));
    }

    #[test]
    fn unknown_tool_returns_a_protocol_error() {
        let response = Session::default()
            .handle(
                br#"{"jsonrpc":"2.0","id":4,"method":"tools/call","params":{"name":"unknown"}}"#,
            )
            .unwrap();
        assert_eq!(response["error"]["code"], -32602);
        assert!(response.get("result").is_none());
    }

    #[test]
    fn rejected_requests_preserve_the_observation_until_the_turn_ends() {
        let mut session = Session {
            snapshot: Some(Snapshot {
                id: json!(1),
                observed_at: Instant::now(),
                app: "Example".into(),
                state: json!({"app": {"pid": 1}, "elements": []}),
                image_size: None,
            }),
            ..Session::default()
        };
        for id in [json!(null), json!(1.5), json!(true)] {
            let request = json!({"jsonrpc": "2.0", "id": id, "method": "tools/call",
                "params": {"name": "end_session"}});
            let response = session.handle(request.to_string().as_bytes()).unwrap();
            assert_eq!(response["error"]["code"], -32600);
            assert_eq!(response["id"], Value::Null);
        }
        let response = session
            .handle(br#"{"jsonrpc":"2.0","id":"request","method":"notifications/turn-ended"}"#)
            .unwrap();
        assert_eq!(response["id"], "request");
        assert_eq!(response["error"]["code"], -32601);
        let invalid_observation = json!({"jsonrpc": "2.0", "method": "tools/call", "id": 6,
            "params": {"name": "get_app_state", "arguments": {"app": "Example",
                "include_ax": false, "include_screenshot": false}}});
        let result = session
            .handle(invalid_observation.to_string().as_bytes())
            .unwrap();
        assert_eq!(result["result"]["isError"], true);
        assert_eq!(
            result["result"]["content"][0]["text"],
            "At least one observation type is required."
        );
        let mut click = json!({"jsonrpc": "2.0", "method": "tools/call", "id": 7,
            "params": {"name": "click", "arguments": {"snapshot_id": 1, "element_index": 0}}});
        let result = session.handle(click.to_string().as_bytes()).unwrap();
        assert_eq!(
            result["result"]["content"][0]["text"],
            "The selected element is absent from the snapshot."
        );
        assert!(session
            .handle(br#"{"jsonrpc":"2.0","method":"notifications/turn-ended"}"#)
            .is_none());
        click["id"] = json!(8);
        let result = session.handle(click.to_string().as_bytes()).unwrap();
        assert_eq!(
            result["result"]["content"][0]["text"],
            "background_unavailable: Observe again with get_app_state or get_desktop_state and use its current snapshot_id."
        );
    }

    #[test]
    fn invalid_arguments_return_tool_errors_before_dispatch() {
        let mut session = Session::default();
        for (args, message) in [
            (
                json!({"snapshot_id": 1, "text": "example", "elementIndex": 4}),
                "Unknown argument: elementIndex",
            ),
            (json!({"snapshot_id": 1}), "Missing argument: text"),
        ] {
            let request = json!({"jsonrpc": "2.0", "method": "tools/call", "id": 5,
                "params": {"name": "type_text", "arguments": args}});
            let response = session.handle(request.to_string().as_bytes()).unwrap();
            assert_eq!(response["id"], 5);
            assert_eq!(response["result"]["isError"], true);
            assert_eq!(response["result"]["content"][0]["text"], message);
        }
    }

    #[test]
    fn oversized_frame_ends_the_transport_with_an_error() {
        let mut input = vec![b'x'; REQUEST_LIMIT as usize + 20];
        input.extend_from_slice(b"\n{\"jsonrpc\":\"2.0\",\"id\":7,\"method\":\"ping\"}\n");
        let mut output = Vec::new();
        let failure = serve_stdio(input.as_slice(), &mut output).unwrap_err();
        assert_eq!(failure.kind(), io::ErrorKind::InvalidData);
        assert!(output.is_empty());
    }

    #[test]
    fn eof_without_a_line_terminator_does_not_dispatch() {
        let input =
            br#"{"jsonrpc":"2.0","id":7,"method":"tools/call","params":{"name":"end_session"}}"#;
        let mut output = Vec::new();
        let failure = serve_stdio(input.as_slice(), &mut output).unwrap_err();
        assert_eq!(failure.kind(), io::ErrorKind::UnexpectedEof);
        assert!(output.is_empty());
    }

    #[test]
    fn refuses_observations_without_an_image_or_requested_controls() {
        let state =
            json!({"elements": [], "screenshotUnavailable": "Window capture is unavailable."});
        assert_eq!(
            validate_observation(state.as_object().unwrap(), false, false),
            Err("Window capture is unavailable.".into())
        );
        assert!(validate_observation(state.as_object().unwrap(), true, false).is_err());
        let state = json!({"elements": [{"index": 0, "name": "Settings"}]});
        assert!(validate_observation(state.as_object().unwrap(), true, false).is_ok());
        assert!(validate_observation(state.as_object().unwrap(), false, false).is_err());
    }

    #[test]
    fn renders_observed_control_frames_and_actions() {
        let state = json!({"app": {"name": "Example\napp"}, "windowTitle": "Title\r\n continued",
            "elementCoordinates": "window_points", "focusedElementIndex": 1, "elements": [{"index": 1,
            "controlType": "AXButton", "name": "Apply", "frame": {"x": 4, "y": 8, "width": 80, "height": 20},
            "actions": ["AXPress", "custom\r\nlabel"]}]});
        let rendered = render_snapshot(&state);
        assert!(rendered
            .lines()
            .any(|line| line == r#"Window: "Title\r\n continued""#));
        assert!(rendered
            .lines()
            .any(|line| line == r#"App: {"name":"Example\napp"}"#));
        assert!(rendered.contains("Element frame coordinates: window_points"));
        assert!(rendered.contains("Focused element_index: 1"));
        assert!(rendered.contains("\"x\":4"));
        assert!(rendered.contains("Actions: AXPress, custom\\r\\nlabel"));
    }

    #[test]
    fn escapes_embedded_line_separators_in_observations() {
        let state = json!({
            "windowTitle": "Title\u{85}continued",
            "treeLines": ["1 Field value\u{2028}continued\u{2029}", "2 Button"]
        });
        let rendered = render_snapshot(&state);
        assert_eq!(
            rendered.lines().skip(2).collect::<Vec<_>>(),
            [
                r#"Window: "Title\u0085continued""#,
                r"1 Field value\u2028continued\u2029",
                "2 Button"
            ]
        );
    }

    #[test]
    fn scales_and_pins_actions_to_the_observed_window() {
        let snapshot = Snapshot {
            id: json!(1),
            observed_at: Instant::now(),
            app: "Example".to_owned(),
            state: json!({"app": {"pid": 5}, "windowHandle": 132, "windowBounds": {"width": 400, "height": 200},
                          "elements": [{"index": 5}], "focusedElementIndex": 5}),
            image_size: Some((800, 400)),
        };
        #[cfg(target_os = "macos")]
        {
            let args = json!({"x": 100.0, "y": 60.0});
            let request = snapshot.action("click", args.as_object().unwrap()).unwrap();
            assert_eq!(request["x"], 50.0);
            assert_eq!(request["y"], 30.0);
        }
        let click = json!({"element_index": 5.0, "click_count": 1.0, "expected_pid": 9, "click_method": "global"});
        let request = snapshot
            .action("click", click.as_object().unwrap())
            .unwrap();
        assert_eq!(request["element"]["index"], 5);
        assert_eq!(request["click_count"], 1);
        assert_eq!(request["expected_pid"], 5);
        assert_eq!(request["windowHandle"], 132);
        assert!(request.get("click_method").is_none());
        for invalid in [json!(-1.0), json!(5.5), json!(18446744073709551616.0)] {
            let click = json!({"element_index": invalid});
            assert_eq!(
                snapshot.action("click", click.as_object().unwrap()),
                Err("Invalid element_index.".into())
            );
        }
        for invalid in [
            json!({"element_index": 5, "x": 10, "y": 20}),
            json!({"x": 10}),
        ] {
            assert_eq!(
                snapshot.action("click", invalid.as_object().unwrap()),
                Err("Provide either element_index or both x and y.".into())
            );
        }
        let outside = json!({"x": 800.0, "y": 60.0});
        assert!(snapshot
            .action("click", outside.as_object().unwrap())
            .is_err());
        let whitespace = json!({"text": " \n"});
        let request = snapshot
            .action("type_text", whitespace.as_object().unwrap())
            .unwrap();
        assert_eq!(request["text"], " \n");
        #[cfg(target_os = "windows")]
        assert_eq!(request["keyboardFocusElement"], json!({"index": 5}));
        for text in ["", "a\0b"] {
            let invalid = json!({"text": text});
            assert!(snapshot
                .action("type_text", invalid.as_object().unwrap())
                .is_err());
        }
        let mut session = Session {
            snapshot: Some(snapshot),
            ..Session::default()
        };
        let scroll = json!({"snapshot_id": 1.0, "x": 100.0, "y": 60.0, "direction": "down"});
        assert_eq!(
            session.perform("scroll", scroll.as_object().unwrap()),
            Err("element_index is required.".into())
        );
        let long_text = json!({"snapshot_id": 1, "text": "字".repeat(TEXT_LIMIT + 1)});
        assert_eq!(
            session.perform("type_text", long_text.as_object().unwrap()),
            Err(format!("text must not exceed {TEXT_LIMIT} characters."))
        );
        assert_eq!(session.snapshot.unwrap().id, 1);
    }
}
