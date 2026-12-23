fn main() {
    #[cfg(windows)]
    build_manifest("../..");
}

#[cfg(windows)]
pub fn build_manifest(root: &str) {
    // Use the Flutter runner's localized version resources with this crate's version.
    let rc = format!(
        r#"#define VERSION_AS_NUMBER {},{},{},0
#define VERSION_AS_STRING "{}"
1 ICON "{root}/res/icon.ico"
1 24 "{root}/res/manifest.xml"
{}
"#,
        env!("CARGO_PKG_VERSION_MAJOR"),
        env!("CARGO_PKG_VERSION_MINOR"),
        env!("CARGO_PKG_VERSION_PATCH"),
        env!("CARGO_PKG_VERSION"),
        include_str!("../../flutter/windows/runner/Runner.rc"),
    );
    let path = std::path::PathBuf::from(std::env::var_os("OUT_DIR").unwrap()).join("capylink.rc");
    std::fs::write(&path, rc).unwrap();
    winres::WindowsResource::new()
        .add_toolkit_include(true)
        .set_resource_file(path.to_str().unwrap())
        .compile()
        .unwrap();
}
