use super::{Result, RESPONSE_LIMIT};
use serde_json::Value;
use std::{io::Read, time::Duration};

#[cfg(target_os = "macos")]
const MACOS_FRAME_LIMIT: usize = 256 * 1024;

#[cfg(target_os = "macos")]
use std::os::unix::fs::{FileTypeExt, MetadataExt};
#[cfg(unix)]
use std::{
    io::{BufRead, BufReader, Write},
    net::Shutdown,
    os::unix::net::UnixStream,
};

#[cfg(any(target_os = "linux", target_os = "windows"))]
use std::{
    fs::{self, File},
    io::Seek,
    path::Path,
    process::Command,
    time::Instant,
};

#[derive(Default)]
pub(super) struct Backend {
    #[cfg(target_os = "macos")]
    connection: Option<UnixStream>,
    #[cfg(target_os = "macos")]
    remote: bool,
    #[cfg(target_os = "linux")]
    portal: Option<Portal>,
    #[cfg(any(target_os = "linux", target_os = "windows"))]
    cursor: super::cursor::Cursor,
}

impl Backend {
    pub(super) fn remote() -> Self {
        Self {
            #[cfg(target_os = "macos")]
            remote: true,
            ..Self::default()
        }
    }

    pub(super) fn perform(&mut self, request: Value) -> Result<Value> {
        #[cfg(target_os = "macos")]
        let outcome = self.call_macos(&request);
        #[cfg(any(target_os = "linux", target_os = "windows"))]
        if request["tool"] == "get_desktop_state" {
            self.cursor.clear();
        }
        #[cfg(windows)]
        let outcome = call_script(&request);
        #[cfg(target_os = "linux")]
        let outcome = if (request["tool"] == "get_desktop_state"
            || request.get("display_id").is_some())
            && (["WAYLAND_DISPLAY", "WAYLAND_SOCKET"]
                .iter()
                .any(|key| std::env::var_os(key).is_some_and(|s| !s.is_empty()))
                || std::env::var("XDG_SESSION_TYPE")
                    .is_ok_and(|s| s.eq_ignore_ascii_case("wayland")))
        {
            self.call_portal(&request)
        } else {
            call_script(&request)
        };
        let response = match outcome {
            Ok(value) => value,
            Err(error) => {
                #[cfg(any(target_os = "linux", target_os = "windows"))]
                self.cursor.clear();
                return Err(error);
            }
        };

        if response["ok"] != true {
            #[cfg(any(target_os = "linux", target_os = "windows"))]
            self.cursor.clear();
            return Err(response["error"]
                .as_str()
                .unwrap_or("Computer Use failed.")
                .to_owned());
        }

        #[cfg(any(target_os = "linux", target_os = "windows"))]
        self.cursor.show_action(&request, &response);
        Ok(response)
    }

    pub(super) fn end_session(&mut self) -> Result<()> {
        #[cfg(target_os = "linux")]
        {
            self.portal = None;
        }
        #[cfg(target_os = "macos")]
        if let Some(stream) = self.connection.take() {
            finish_macos_session(stream).map_err(|error| {
                format!("Could not confirm the Computer Use session ended: {error}")
            })?;
        }
        #[cfg(any(target_os = "linux", target_os = "windows"))]
        self.cursor.clear();
        Ok(())
    }

    #[cfg(target_os = "linux")]
    fn call_portal(&mut self, request: &Value) -> Result<Value> {
        let observing = request["tool"] == "get_desktop_state";
        let mut portal = match self.portal.take() {
            Some(portal) => portal,
            None if observing => Portal::start()?,
            None => return Err("The desktop session ended. Call get_desktop_state again.".into()),
        };
        let frame = serde_json::to_vec(request).map_err(|e| e.to_string())?;
        let response = send_request(&mut portal.stream, &frame).map_err(|error| {
            if observing {
                format!("Wayland desktop capture failed: {error}")
            } else {
                format!("action_unverified: Wayland input may have been sent: {error}")
            }
        })?;
        if response["sessionClosed"] != true {
            self.portal = Some(portal);
        }
        Ok(response)
    }

    #[cfg(target_os = "macos")]
    fn call_macos(&mut self, request: &Value) -> Result<Value> {
        use std::io::ErrorKind;
        let frame = serde_json::to_vec(request).map_err(|error| error.to_string())?;
        if frame.len() > MACOS_FRAME_LIMIT {
            return Err("The Computer Use request exceeds the macOS bridge size limit.".into());
        }
        let read_only = matches!(
            request["tool"].as_str(),
            Some("list_apps" | "get_app_state" | "get_desktop_state")
        );
        let reused = self.connection.is_some();
        let mut stream = match self.connection.take() {
            Some(stream) => stream,
            None => connect_to_rustdesk(self.remote)?,
        };
        let response = match send_request(&mut stream, &frame) {
            Err(error)
                if reused
                    && read_only
                    && matches!(
                        error.kind(),
                        ErrorKind::BrokenPipe
                            | ErrorKind::ConnectionReset
                            | ErrorKind::ConnectionAborted
                            | ErrorKind::NotConnected
                            | ErrorKind::UnexpectedEof
                    ) =>
            {
                stream = connect_to_rustdesk(self.remote)?;
                send_request(&mut stream, &frame)
            }
            response => response,
        }
        .map_err(|error| {
            if read_only {
                error.to_string()
            } else {
                format!("action_unverified: {error}. Input may have been delivered. Observe before retrying.")
            }
        })?;
        self.connection = Some(stream);
        Ok(response)
    }
}

#[cfg(target_os = "macos")]
fn finish_macos_session(mut stream: UnixStream) -> std::io::Result<()> {
    use std::io::{Error, ErrorKind};
    stream.set_read_timeout(Some(Duration::from_secs(3)))?;
    // A peer close confirms the host has released its reservation.
    if let Err(error) = stream.shutdown(Shutdown::Write) {
        if error.kind() != ErrorKind::NotConnected {
            return Err(error);
        }
    }
    match stream.read_exact(&mut [0]) {
        Err(error) if error.kind() == ErrorKind::UnexpectedEof => Ok(()),
        Err(error) => Err(error),
        Ok(()) => Err(Error::new(
            ErrorKind::InvalidData,
            "Unexpected data while closing the session",
        )),
    }
}

#[cfg(target_os = "macos")]
fn connect_to_rustdesk(remote: bool) -> Result<UnixStream> {
    extern "C" {
        fn geteuid() -> u32;
        fn getpeereid(fd: i32, uid: *mut u32, gid: *mut u32) -> i32;
    }
    use hbb_common::libc;
    use std::{ffi::CStr, os::fd::AsRawFd, os::unix::ffi::OsStrExt, path::Path};
    let uid = unsafe { geteuid() };
    let mut base = [0; libc::PATH_MAX as usize];
    let len = unsafe {
        libc::confstr(
            libc::_CS_DARWIN_USER_TEMP_DIR,
            base.as_mut_ptr(),
            base.len(),
        )
    };
    if len <= 1 || len > base.len() {
        return Err("The macOS user temporary directory is unavailable.".into());
    }
    let base = unsafe { CStr::from_ptr(base.as_ptr()) };
    let directory =
        Path::new(std::ffi::OsStr::from_bytes(base.to_bytes())).join("rustdesk-computer-use");
    let socket = directory.join("tool.sock");
    let app_name = crate::lang::app_display_name();
    let unavailable =
        format!("请在 macOS 14 或更高版本中打开{app_name}，检查「设置 → 常规 → 设备辅助控制」。");
    let owner = std::fs::symlink_metadata(&directory).map_err(|_| unavailable.as_str())?;
    if owner.uid() != uid || !owner.file_type().is_dir() || owner.mode() & 0o077 != 0 {
        return Err("Untrusted Computer Use socket directory.".into());
    }
    let endpoint = std::fs::symlink_metadata(&socket).map_err(|_| unavailable.as_str())?;
    if endpoint.uid() != uid || !endpoint.file_type().is_socket() || endpoint.mode() & 0o077 != 0 {
        return Err("Untrusted Computer Use socket.".into());
    }
    let mut stream =
        UnixStream::connect(socket).map_err(|error| format!("{unavailable}连接失败，{error}"))?;
    let (mut peer_uid, mut peer_gid) = (0, 0);
    if unsafe { getpeereid(stream.as_raw_fd(), &mut peer_uid, &mut peer_gid) } != 0
        || peer_uid != uid
    {
        return Err("The Computer Use endpoint belongs to a different user.".into());
    }
    crate::ipc::ensure_peer_executable_matches_current_by_fd(stream.as_raw_fd(), "computer_use")
        .map_err(|error| format!("无法验证{app_name}的设备辅助控制服务，{error}"))?;
    stream
        .set_read_timeout(Some(Duration::from_secs(30)))
        .map_err(|error| error.to_string())?;
    stream
        .set_write_timeout(Some(Duration::from_secs(10)))
        .map_err(|error| error.to_string())?;
    let origin = stream.write_all(if remote { b"R" } else { b"L" });
    let approval = read_response(&mut stream)
        .map_err(|error| format!("Could not open a Computer Use session: {error}"))?;
    if approval["ok"] != true {
        return Err(approval["error"]
            .as_str()
            .unwrap_or("Computer Use session was not approved.")
            .to_owned());
    }
    origin.map_err(|error| format!("Could not identify the Computer Use session: {error}"))?;
    Ok(stream)
}

#[cfg(unix)]
fn send_request(stream: &mut UnixStream, frame: &[u8]) -> std::io::Result<Value> {
    stream.write_all(frame)?;
    stream.write_all(b"\n")?;
    read_response(stream)
}

#[cfg(unix)]
fn read_response(stream: &mut UnixStream) -> std::io::Result<Value> {
    let mut response = Vec::new();
    BufReader::new(stream)
        .take(RESPONSE_LIMIT + 1)
        .read_until(b'\n', &mut response)?;
    if response.len() as u64 > RESPONSE_LIMIT {
        return Err(std::io::Error::new(
            std::io::ErrorKind::InvalidData,
            "Computer Use response is too large",
        ));
    }
    if !response.ends_with(b"\n") {
        return Err(std::io::Error::new(
            std::io::ErrorKind::UnexpectedEof,
            "Incomplete Computer Use response",
        ));
    }
    Ok(serde_json::from_slice(&response)?)
}

#[cfg(all(test, target_os = "macos"))]
#[test]
fn macos_action_without_response_is_unverified() {
    let (client, host) = UnixStream::pair().unwrap();
    let host = std::thread::spawn(move || {
        let mut request = String::new();
        BufReader::new(host).read_line(&mut request).unwrap();
        assert_eq!(
            serde_json::from_str::<Value>(&request).unwrap()["tool"],
            "click"
        );
    });
    let mut backend = Backend {
        connection: Some(client),
        ..Backend::default()
    };
    let error = backend
        .perform(serde_json::json!({"tool": "click"}))
        .unwrap_err();
    assert!(error.starts_with("action_unverified:"));
    host.join().unwrap();
}

#[cfg(target_os = "linux")]
pub(super) type PrivateDir = tempfile::TempDir;

#[cfg(target_os = "linux")]
const LINUX_RUNTIME: &str = concat!(
    include_str!("x11_capture.py"),
    "\n",
    include_str!("linux.py"),
    "\n",
    include_str!("wayland.py")
);

// Wayland portal grants are tied to the requesting D-Bus connection. Keep that
// connection in a single child for this MCP session only.
#[cfg(target_os = "linux")]
struct Portal {
    stream: UnixStream,
    runtime: super::desktop_process::DesktopProcess,
    _directory: PrivateDir,
}

#[cfg(target_os = "linux")]
impl Portal {
    fn start() -> Result<Self> {
        use std::{os::fd::OwnedFd, process::Stdio};

        let directory = private_tempdir("rustdesk-computer-use-")?;
        let script = directory.path().join("desktop.py");
        fs::write(&script, LINUX_RUNTIME).map_err(|e| e.to_string())?;
        let (stream, child) = UnixStream::pair().map_err(|e| e.to_string())?;
        let timeout = Some(Duration::from_secs(25));
        stream
            .set_read_timeout(timeout)
            .map_err(|e| e.to_string())?;
        stream
            .set_write_timeout(timeout)
            .map_err(|e| e.to_string())?;
        let input = child.try_clone().map_err(|e| e.to_string())?;
        let mut command = interpreter(&script)?;
        command
            .arg("--portal")
            .stdin(OwnedFd::from(input))
            .stdout(OwnedFd::from(child))
            .stderr(Stdio::null());
        Ok(Self {
            stream,
            runtime: super::desktop_process::spawn(command).map_err(|e| e.to_string())?,
            _directory: directory,
        })
    }
}

#[cfg(target_os = "linux")]
impl Drop for Portal {
    fn drop(&mut self) {
        let _ = self.stream.shutdown(Shutdown::Write);
        let child = &mut self.runtime.child;
        let deadline = Instant::now() + Duration::from_millis(500);
        while Instant::now() < deadline {
            if let Ok(Some(_)) = child.try_wait() {
                return;
            }
            std::thread::sleep(Duration::from_millis(15));
        }
        let _ = child.kill();
        let _ = child.wait();
    }
}

#[cfg(windows)]
pub(super) use super::windows_directory::{private_tempdir, PrivateDir};

#[cfg(windows)]
use super::windows_directory::private_file;

#[cfg(target_os = "linux")]
pub(super) fn private_tempdir(prefix: &str) -> Result<PrivateDir> {
    use std::os::unix::fs::PermissionsExt;
    tempfile::Builder::new()
        .prefix(prefix)
        .permissions(fs::Permissions::from_mode(0o700))
        .tempdir()
        .map_err(|error| error.to_string())
}

#[cfg(target_os = "linux")]
fn private_file(directory: &Path, _name: &str) -> std::io::Result<File> {
    tempfile::tempfile_in(directory)
}

#[cfg(any(target_os = "linux", target_os = "windows"))]
fn call_script(request: &Value) -> Result<Value> {
    let directory = private_tempdir("rustdesk-computer-use-")?;
    let mut input =
        private_file(directory.path(), "request.json").map_err(|error| error.to_string())?;
    serde_json::to_writer(&mut input, request).map_err(|error| error.to_string())?;
    input.rewind().map_err(|error| error.to_string())?;
    #[cfg(target_os = "windows")]
    let (runtime, source) = ("runtime.ps1", include_str!("windows.ps1"));
    #[cfg(target_os = "linux")]
    let (runtime, source) = ("runtime.py", LINUX_RUNTIME);
    let script = directory.path().join(runtime);
    fs::write(&script, source).map_err(|error| error.to_string())?;
    let mut output = private_file(directory.path(), "stdout").map_err(|error| error.to_string())?;
    let mut error_output =
        private_file(directory.path(), "stderr").map_err(|error| error.to_string())?;
    let mut command = interpreter(&script)?;
    #[cfg(target_os = "linux")]
    command.stdin(input);
    #[cfg(target_os = "windows")]
    let mut ax_output =
        private_file(directory.path(), "request.ax.json").map_err(|error| error.to_string())?;
    #[cfg(target_os = "windows")]
    command.arg(directory.path().join("request.json"));
    command
        .stdout(output.try_clone().map_err(|error| error.to_string())?)
        .stderr(
            error_output
                .try_clone()
                .map_err(|error| error.to_string())?,
        );
    let mut runtime = super::desktop_process::spawn(command)
        .map_err(|error| format!("Could not start the desktop runtime: {error}"))?;
    let deadline = Instant::now() + Duration::from_secs(20);
    let status = loop {
        let status = runtime.child.try_wait();
        #[cfg(target_os = "windows")]
        let timed_out = matches!(&status, Ok(None));
        let failure = match status {
            Ok(Some(status)) => break status,
            Ok(None) if Instant::now() < deadline => {
                std::thread::sleep(Duration::from_millis(15));
                continue;
            }
            Ok(None) => "Desktop runtime timed out. Input may have been delivered; observe the window before retrying.".into(),
            Err(error) => format!("Could not wait for the desktop runtime: {error}. Input may have been delivered; observe the window before retrying."),
        };
        let _ = runtime.child.kill();
        let _ = runtime.child.wait();
        #[cfg(target_os = "windows")]
        if timed_out && request["tool"] == "get_app_state" {
            if let Ok(mut response) = read_script_response(&mut ax_output) {
                if response["ok"] == true
                    && response["snapshot"]["elements"]
                        .as_array()
                        .is_some_and(|items| !items.is_empty())
                {
                    response["snapshot"]["screenshotUnavailable"] =
                        "Window capture timed out.".into();
                    return Ok(response);
                }
            }
        }
        return Err(failure);
    };
    if !status.success() {
        let detail = match read_bounded(&mut error_output, 8192) {
            Ok(bytes) => String::from_utf8_lossy(&bytes).trim().to_owned(),
            Err(error) => format!("Could not read stderr: {error}"),
        };
        let detail = if detail.is_empty() {
            "No stderr output."
        } else {
            &detail
        };
        return Err(format!("Desktop runtime failed ({status}): {detail}"));
    }
    read_script_response(&mut output)
}

#[cfg(any(target_os = "linux", target_os = "windows"))]
fn read_script_response(file: &mut File) -> Result<Value> {
    let bytes = read_bounded(file, RESPONSE_LIMIT)?;
    let bytes = bytes.strip_prefix(b"\xef\xbb\xbf").unwrap_or(&bytes);
    serde_json::from_slice(bytes)
        .map_err(|error| format!("Invalid desktop runtime result: {error}"))
}

#[cfg(any(target_os = "linux", target_os = "windows"))]
fn read_bounded(file: &mut File, limit: u64) -> Result<Vec<u8>> {
    let mut data = Vec::new();
    file.rewind()
        .and_then(|_| file.take(limit + 1).read_to_end(&mut data))
        .map_err(|error| error.to_string())?;
    if data.len() as u64 > limit {
        return Err("Desktop runtime output is too large.".into());
    }
    Ok(data)
}

#[cfg(target_os = "windows")]
pub(super) fn interpreter(script: &Path) -> Result<Command> {
    use std::os::windows::process::CommandExt;
    let root = std::env::var_os("SystemRoot").ok_or("SystemRoot is unavailable.")?;
    let mut command =
        Command::new(Path::new(&root).join("System32/WindowsPowerShell/v1.0/powershell.exe"));
    command
        .creation_flags(winapi::um::winbase::CREATE_NO_WINDOW)
        .args([
            "-NoProfile",
            "-NonInteractive",
            "-ExecutionPolicy",
            "Bypass",
            "-File",
        ])
        .arg(script);
    Ok(command)
}

#[cfg(all(test, target_os = "linux"))]
#[test]
fn creates_a_user_only_runtime_directory() {
    use std::os::unix::fs::PermissionsExt;
    let directory = private_tempdir("rustdesk-computer-use-test-").unwrap();
    assert_eq!(
        fs::metadata(directory.path()).unwrap().permissions().mode() & 0o077,
        0
    );
}

#[cfg(all(test, any(target_os = "linux", target_os = "windows")))]
#[test]
fn reads_private_response_and_removes_payload_on_close() {
    use std::io::Write;

    let directory = private_tempdir("rustdesk-computer-use-test-").unwrap();
    let name = "stdout";
    let mut file = private_file(directory.path(), name).unwrap();
    file.try_clone()
        .unwrap()
        .write_all(br#"{"ok":true}"#)
        .unwrap();
    assert_eq!(read_script_response(&mut file).unwrap()["ok"], true);
    drop(file);
    assert_eq!(fs::read_dir(directory.path()).unwrap().count(), 0);
}

#[cfg(target_os = "linux")]
pub(super) fn interpreter(script: &Path) -> Result<Command> {
    let executable = if Path::new("/usr/bin/python3").is_file() {
        "/usr/bin/python3"
    } else {
        "python3"
    };
    let mut command = Command::new(executable);
    command.arg("-I").arg(script);
    Ok(command)
}
