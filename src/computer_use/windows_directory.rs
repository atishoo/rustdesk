use super::Result;
use std::{
    fs,
    io::{self, Write},
    mem,
    os::windows::{ffi::OsStrExt, fs::OpenOptionsExt, io::AsRawHandle},
    path::{Path, PathBuf},
};
use windows::{
    core::PCWSTR,
    Win32::{
        Foundation::{LocalFree, HANDLE, HLOCAL},
        Security::{
            Authorization::{
                ConvertStringSecurityDescriptorToSecurityDescriptorW, SDDL_REVISION_1,
            },
            PSECURITY_DESCRIPTOR, SECURITY_ATTRIBUTES,
        },
        Storage::FileSystem::{
            CreateDirectoryW, GetVolumeInformationByHandleW, FILE_FLAG_BACKUP_SEMANTICS,
            FILE_FLAG_DELETE_ON_CLOSE, FILE_READ_ATTRIBUTES,
        },
        System::Com::CoTaskMemFree,
        UI::Shell::{FOLDERID_LocalAppData, SHGetKnownFolderPath, KF_FLAG_DEFAULT},
    },
};

pub(super) struct PrivateDir(PathBuf);

impl PrivateDir {
    pub(super) fn path(&self) -> &Path {
        &self.0
    }
}

impl Drop for PrivateDir {
    fn drop(&mut self) {
        if let Err(error) = fs::remove_dir_all(&self.0) {
            let _ = writeln!(
                io::stderr().lock(),
                "Could not remove Computer Use temporary directory {}: {error}",
                self.0.display()
            );
        }
    }
}

pub(super) fn private_tempdir(prefix: &str) -> Result<PrivateDir> {
    let folder = unsafe { SHGetKnownFolderPath(&FOLDERID_LocalAppData, KF_FLAG_DEFAULT, None) }
        .map_err(|error| error.to_string())?;
    let parent = unsafe { folder.to_string() };
    unsafe { CoTaskMemFree(Some(folder.0.cast())) };
    let parent = PathBuf::from(parent.map_err(|error| error.to_string())?);
    let handle = fs::OpenOptions::new()
        .access_mode(FILE_READ_ATTRIBUTES.0)
        .custom_flags(FILE_FLAG_BACKUP_SEMANTICS.0)
        .open(&parent)
        .map_err(|error| error.to_string())?;
    let mut flags = 0;
    unsafe {
        GetVolumeInformationByHandleW(
            HANDLE(handle.as_raw_handle()),
            None,
            None,
            None,
            Some(&mut flags),
            None,
        )
    }
    .map_err(|error| error.to_string())?;
    if flags & winapi::um::winnt::FILE_PERSISTENT_ACLS == 0 {
        return Err(
            "Computer Use requires a Windows directory with persistent access controls.".into(),
        );
    }

    let path = parent.join(format!("{prefix}{}", uuid::Uuid::new_v4().simple()));
    let wide_path: Vec<u16> = path.as_os_str().encode_wide().chain([0]).collect();
    let sid = crate::platform::windows::current_process_user_sid_string()
        .map_err(|error| error.to_string())?;
    let sddl: Vec<u16> = format!("D:P(A;OICI;FA;;;SY)(A;OICI;FA;;;{sid})")
        .encode_utf16()
        .chain([0])
        .collect();
    let mut descriptor = PSECURITY_DESCRIPTOR::default();
    unsafe {
        ConvertStringSecurityDescriptorToSecurityDescriptorW(
            PCWSTR(sddl.as_ptr()),
            SDDL_REVISION_1,
            &mut descriptor,
            None,
        )
    }
    .map_err(|error| error.to_string())?;
    let attributes = SECURITY_ATTRIBUTES {
        nLength: mem::size_of::<SECURITY_ATTRIBUTES>() as u32,
        lpSecurityDescriptor: descriptor.0,
        bInheritHandle: false.into(),
    };
    let created = unsafe { CreateDirectoryW(PCWSTR(wide_path.as_ptr()), Some(&attributes)) };
    unsafe { LocalFree(Some(HLOCAL(descriptor.0))) };
    created.map_err(|error| error.to_string())?;
    Ok(PrivateDir(path))
}

pub(super) fn private_file(directory: &Path, name: &str) -> io::Result<fs::File> {
    fs::OpenOptions::new()
        .read(true)
        .write(true)
        .create_new(true)
        .custom_flags(FILE_FLAG_DELETE_ON_CLOSE.0)
        .open(directory.join(name))
}
