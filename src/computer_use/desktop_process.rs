use super::Result;
use std::process::{Child, Command};

pub(super) struct DesktopProcess {
    pub(super) child: Child,
    #[cfg(windows)]
    _job: windows::core::Owned<windows::Win32::Foundation::HANDLE>,
}

#[cfg(target_os = "linux")]
pub(super) fn spawn(mut command: Command) -> Result<DesktopProcess> {
    use hbb_common::libc;
    use std::{io, os::unix::process::CommandExt};
    let parent = unsafe { libc::getpid() };
    unsafe {
        command.pre_exec(move || {
            if libc::prctl(libc::PR_SET_PDEATHSIG, libc::SIGKILL as libc::c_ulong) != 0 {
                return Err(io::Error::last_os_error());
            }
            if libc::getppid() != parent {
                return Err(io::Error::from_raw_os_error(libc::ECHILD));
            }
            Ok(())
        });
    }
    let child = command.spawn().map_err(|error| error.to_string())?;
    Ok(DesktopProcess { child })
}

#[cfg(windows)]
pub(super) fn spawn(mut command: Command) -> Result<DesktopProcess> {
    use std::{io::Write, mem, os::windows::io::AsRawHandle, process::Stdio};
    use windows::{
        core::{Owned, PCWSTR},
        Win32::{
            Foundation::HANDLE,
            System::JobObjects::{
                AssignProcessToJobObject, CreateJobObjectW, JobObjectExtendedLimitInformation,
                SetInformationJobObject, JOBOBJECT_EXTENDED_LIMIT_INFORMATION,
                JOB_OBJECT_LIMIT_KILL_ON_JOB_CLOSE,
            },
        },
    };

    let job = unsafe { CreateJobObjectW(None, PCWSTR::null()).map(|handle| Owned::new(handle)) }
        .map_err(|error| error.to_string())?;
    let mut limits = JOBOBJECT_EXTENDED_LIMIT_INFORMATION::default();
    limits.BasicLimitInformation.LimitFlags = JOB_OBJECT_LIMIT_KILL_ON_JOB_CLOSE;
    unsafe {
        SetInformationJobObject(
            *job,
            JobObjectExtendedLimitInformation,
            (&limits as *const JOBOBJECT_EXTENDED_LIMIT_INFORMATION).cast(),
            mem::size_of_val(&limits) as u32,
        )
    }
    .map_err(|error| error.to_string())?;

    // The script waits for this pipe before acting. If the MCP process dies
    // during launch, the script sees EOF even before it joins the job.
    let mut child = command
        .stdin(Stdio::piped())
        .spawn()
        .map_err(|error| error.to_string())?;
    let started = (|| -> Result<()> {
        unsafe { AssignProcessToJobObject(*job, HANDLE(child.as_raw_handle())) }
            .map_err(|error| error.to_string())?;
        child
            .stdin
            .take()
            .ok_or("The desktop runtime start pipe is unavailable.")?
            .write_all(b"run\r\n")
            .map_err(|error| error.to_string())
    })();
    if let Err(error) = started {
        let _ = child.kill();
        let _ = child.wait();
        return Err(error);
    }
    Ok(DesktopProcess { child, _job: job })
}
