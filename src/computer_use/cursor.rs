use super::{bridge, desktop_process, Result};
use serde_json::Value;
use std::{
    fs,
    io::{self, Write},
    process::Stdio,
};

#[derive(Default)]
pub(super) struct Cursor {
    overlay: Option<(desktop_process::DesktopProcess, bridge::PrivateDir)>,
    previous: Option<((u64, i64), (i32, i32))>,
}

impl Cursor {
    pub(super) fn show_action(&mut self, request: &Value, response: &Value) {
        let Some(pid) = request["expected_pid"].as_u64() else {
            return;
        };
        let name = request["tool"].as_str().unwrap_or_default();
        #[cfg(target_os = "windows")]
        let window = request["windowHandle"].as_i64().unwrap_or_default();
        #[cfg(target_os = "linux")]
        let window = response["cursorWindow"].as_i64().unwrap_or_default();
        let target = (pid, request["windowPath"][0].as_i64().unwrap_or(window));
        let position = &response["cursorPosition"];
        let (Some(x), Some(y)) = (position["x"].as_f64(), position["y"].as_f64()) else {
            self.clear();
            return;
        };
        let position = (x.round() as i32, y.round() as i32);
        let from = self
            .previous
            .filter(|(previous, _)| *previous == target)
            .map(|(_, position)| position)
            .unwrap_or(position);
        self.close_overlay();
        self.previous = Some((target, position));
        match spawn(from, position, name == "click", window) {
            Ok(overlay) => self.overlay = Some(overlay),
            Err(error) => {
                let _ = writeln!(
                    io::stderr().lock(),
                    "Computer Use cursor could not start: {error}"
                );
            }
        }
    }

    pub(super) fn clear(&mut self) {
        self.close_overlay();
        self.previous = None;
    }

    fn close_overlay(&mut self) {
        if let Some((mut runtime, _directory)) = self.overlay.take() {
            match runtime.child.try_wait() {
                Ok(Some(status)) => {
                    if !status.success() {
                        let _ = writeln!(
                            io::stderr().lock(),
                            "Computer Use cursor failed ({status})."
                        );
                    }
                }
                _ => {
                    let _ = runtime.child.kill();
                    let _ = runtime.child.wait();
                }
            }
        }
    }
}

impl Drop for Cursor {
    fn drop(&mut self) {
        self.close_overlay();
    }
}

fn spawn(
    from: (i32, i32),
    (x, y): (i32, i32),
    clicked: bool,
    window: i64,
) -> Result<(desktop_process::DesktopProcess, bridge::PrivateDir)> {
    #[cfg(target_os = "linux")]
    if std::env::var_os("DISPLAY").is_none() || std::env::var_os("WAYLAND_DISPLAY").is_some() {
        return Err("The software cursor requires an X11 desktop session.".into());
    }
    #[cfg(target_os = "windows")]
    let (name, source) = ("cursor.ps1", include_str!("cursor.ps1"));
    #[cfg(target_os = "linux")]
    let (name, source) = (
        "cursor.py",
        concat!(
            include_str!("x11_capture.py"),
            "\n",
            include_str!("cursor.py")
        ),
    );

    let directory = bridge::private_tempdir("rustdesk-computer-use-cursor-")?;
    let script = directory.path().join(name);
    fs::write(&script, source).map_err(|error| error.to_string())?;
    let mut command = bridge::interpreter(&script)?;
    #[cfg(target_os = "windows")]
    {
        let path = directory.path().join("position.json");
        let position = serde_json::json!({
            "x": x, "y": y, "fromX": from.0, "fromY": from.1,
            "clicked": clicked, "target": window,
        });
        fs::write(&path, position.to_string()).map_err(|error| error.to_string())?;
        command.arg(path);
    }
    #[cfg(target_os = "linux")]
    command.args([
        x.to_string(),
        y.to_string(),
        from.0.to_string(),
        from.1.to_string(),
        u8::from(clicked).to_string(),
        window.to_string(),
    ]);
    command
        .stdin(Stdio::null())
        .stdout(Stdio::null())
        .stderr(Stdio::inherit());
    let process = desktop_process::spawn(command)?;
    Ok((process, directory))
}
