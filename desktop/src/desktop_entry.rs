#[cfg(any(target_os = "linux", test))]
use std::{
    fs, io,
    path::{Path, PathBuf},
};

#[cfg(any(target_os = "linux", test))]
const ICON_32: &[u8] = include_bytes!("../icons/32x32.png");
#[cfg(any(target_os = "linux", test))]
const ICON_128: &[u8] = include_bytes!("../icons/128x128.png");
#[cfg(any(target_os = "linux", test))]
const ICON_256: &[u8] = include_bytes!("../icons/128x128@2x.png");
#[cfg(any(target_os = "linux", test))]
const ICON_SVG: &[u8] = include_bytes!("../icons/icon.svg");

#[cfg(any(target_os = "linux", test))]
const MANAGED_MARKER: &str = "# X-B2Course-Managed=true";

#[cfg(any(target_os = "linux", test))]
fn write_if_changed(path: &Path, bytes: &[u8]) -> io::Result<bool> {
    if let Ok(existing) = fs::read(path) {
        if existing == bytes {
            return Ok(false);
        }
    }
    if let Some(parent) = path.parent() {
        fs::create_dir_all(parent)?;
    }
    fs::write(path, bytes)?;
    Ok(true)
}

/// Escape an argument for a `.desktop` `Exec=` key per the Desktop Entry Specification.
#[cfg(any(target_os = "linux", test))]
fn escape_desktop_exec_arg(path: &Path) -> String {
    let raw = path.to_string_lossy();
    let needs_quote = raw.is_empty()
        || raw.chars().any(|c| {
            c.is_whitespace()
                || matches!(
                    c,
                    '"' | '\'' | '\\' | '>' | '<' | '~' | '|' | '&' | ';' | '$' | '*' | '?' | '#'
                        | '(' | ')' | '`'
                )
        });
    if !needs_quote {
        return raw.into_owned();
    }
    let mut quoted = String::with_capacity(raw.len() + 2);
    quoted.push('"');
    for ch in raw.chars() {
        if matches!(ch, '"' | '`' | '$' | '\\') {
            quoted.push('\\');
        }
        quoted.push(ch);
    }
    quoted.push('"');
    quoted
}

#[cfg(any(target_os = "linux", test))]
fn render_desktop_entry(appimage_path: &Path) -> String {
    let exec = escape_desktop_exec_arg(appimage_path);
    format!(
        "[Desktop Entry]\n\
Type=Application\n\
Name=B2Course\n\
Comment=Turn technical books into interactive courses and learn them locally.\n\
Exec={exec} %U\n\
Icon=b2course-desktop\n\
StartupWMClass=b2course-desktop\n\
Categories=Education;\n\
Terminal=false\n\
{MANAGED_MARKER}\n"
    )
}

#[cfg(any(target_os = "linux", test))]
pub fn sync_linux_desktop_integration_in(
    data_home: &Path,
    appimage_path: Option<&Path>,
    system_icons_present: bool,
) -> io::Result<bool> {
    let mut changed = false;

    if appimage_path.is_some() || !system_icons_present {
        let hicolor = data_home.join("icons").join("hicolor");
        let targets: [(PathBuf, &[u8]); 4] = [
            (hicolor.join("32x32/apps/b2course-desktop.png"), ICON_32),
            (hicolor.join("128x128/apps/b2course-desktop.png"), ICON_128),
            (hicolor.join("256x256/apps/b2course-desktop.png"), ICON_256),
            (hicolor.join("scalable/apps/b2course-desktop.svg"), ICON_SVG),
        ];
        for (dest, bytes) in targets {
            if write_if_changed(&dest, bytes)? {
                changed = true;
            }
        }
    }

    if let Some(appimage) = appimage_path.filter(|p| !p.as_os_str().is_empty()) {
        let desktop_path = data_home.join("applications").join("b2course-desktop.desktop");
        let allow_overwrite = match fs::read_to_string(&desktop_path) {
            Ok(existing) => existing.lines().any(|line| line.trim() == MANAGED_MARKER),
            Err(err) if err.kind() == io::ErrorKind::NotFound => true,
            Err(err) => return Err(err),
        };
        if allow_overwrite {
            let content = render_desktop_entry(appimage);
            if write_if_changed(&desktop_path, content.as_bytes())? {
                changed = true;
            }
        }
    }

    Ok(changed)
}

/// Ensures Linux desktop shells (Hyprland/Omarchy, GNOME, KDE, launchers) can resolve the
/// `b2course-desktop` window icon and `.desktop` entry when launched via AppImage or locally.
pub fn sync_desktop_integration() {
    #[cfg(target_os = "linux")]
    {
        let data_home = match std::env::var_os("XDG_DATA_HOME").filter(|v| !v.is_empty()) {
            Some(dir) => PathBuf::from(dir),
            None => match std::env::var_os("HOME").filter(|v| !v.is_empty()) {
                Some(home) => PathBuf::from(home).join(".local/share"),
                None => return,
            },
        };
        let appimage = std::env::var_os("APPIMAGE")
            .filter(|v| !v.is_empty())
            .map(PathBuf::from);
        let system_icons =
            Path::new("/usr/share/icons/hicolor/scalable/apps/b2course-desktop.svg").is_file()
                || Path::new("/usr/share/icons/hicolor/128x128/apps/b2course-desktop.png")
                    .is_file();
        match sync_linux_desktop_integration_in(&data_home, appimage.as_deref(), system_icons) {
            Ok(true) => {
                let hicolor = data_home.join("icons").join("hicolor");
                let apps = data_home.join("applications");
                std::thread::spawn(move || {
                    use std::ffi::OsStr;
                    let _ = crate::env::spawn_sanitized(
                        "gtk-update-icon-cache",
                        &[OsStr::new("-f"), OsStr::new("-t"), hicolor.as_os_str()],
                    );
                    let _ = crate::env::spawn_sanitized(
                        "update-desktop-database",
                        &[apps.as_os_str()],
                    );
                });
            }
            Ok(false) => {}
            Err(e) => eprintln!("b2course-desktop: desktop icon integration skipped: {e}"),
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::time::{SystemTime, UNIX_EPOCH};

    fn temp_dir(name: &str) -> PathBuf {
        let nanos = SystemTime::now()
            .duration_since(UNIX_EPOCH)
            .unwrap()
            .as_nanos();
        let dir = std::env::temp_dir().join(format!("b2c_{name}_{}_{}", std::process::id(), nanos));
        fs::create_dir_all(&dir).unwrap();
        dir
    }

    #[test]
    fn appimage_installs_icons_and_desktop_entry_and_is_idempotent() {
        let dir = temp_dir("desktop_entry_fresh");
        let appimage = Path::new("/home/zenith/.local/bin/b2course");

        assert!(sync_linux_desktop_integration_in(&dir, Some(appimage), false).unwrap());
        assert!(dir.join("icons/hicolor/32x32/apps/b2course-desktop.png").is_file());
        assert!(dir.join("icons/hicolor/128x128/apps/b2course-desktop.png").is_file());
        assert!(dir.join("icons/hicolor/256x256/apps/b2course-desktop.png").is_file());
        assert!(dir.join("icons/hicolor/scalable/apps/b2course-desktop.svg").is_file());

        let desktop = fs::read_to_string(dir.join("applications/b2course-desktop.desktop")).unwrap();
        assert!(desktop.contains("Exec=/home/zenith/.local/bin/b2course %U\n"));
        assert!(desktop.contains("Icon=b2course-desktop\n"));
        assert!(desktop.contains("StartupWMClass=b2course-desktop\n"));
        assert!(desktop.contains(MANAGED_MARKER));

        // Repeat launch writes nothing.
        assert!(!sync_linux_desktop_integration_in(&dir, Some(appimage), false).unwrap());

        // Moving the AppImage updates the managed Exec path.
        let moved = Path::new("/opt/My Apps/B2Course $1.AppImage");
        assert!(sync_linux_desktop_integration_in(&dir, Some(moved), false).unwrap());
        let updated = fs::read_to_string(dir.join("applications/b2course-desktop.desktop")).unwrap();
        assert!(updated.contains("Exec=\"/opt/My Apps/B2Course \\$1.AppImage\" %U\n"));

        fs::remove_dir_all(&dir).ok();
    }

    #[test]
    fn preserves_unmanaged_user_desktop_entry_and_handles_non_appimage() {
        let dir = temp_dir("desktop_entry_manual");
        let custom = "[Desktop Entry]\nName=Custom\nExec=/custom/bin\n";
        let apps = dir.join("applications");
        fs::create_dir_all(&apps).unwrap();
        fs::write(apps.join("b2course-desktop.desktop"), custom).unwrap();

        let changed =
            sync_linux_desktop_integration_in(&dir, Some(Path::new("/tmp/b2c.AppImage")), false)
                .unwrap();
        assert!(changed); // icons were still installed
        assert_eq!(fs::read_to_string(apps.join("b2course-desktop.desktop")).unwrap(), custom);

        // Non-AppImage when system icons already exist does nothing.
        let non_ai = temp_dir("desktop_entry_sys");
        assert!(!sync_linux_desktop_integration_in(&non_ai, None, true).unwrap());
        assert!(!non_ai.join("applications/b2course-desktop.desktop").exists());

        // Non-AppImage when system icons do not exist installs fallback hicolor icons only.
        assert!(sync_linux_desktop_integration_in(&non_ai, None, false).unwrap());
        assert!(non_ai.join("icons/hicolor/scalable/apps/b2course-desktop.svg").is_file());
        assert!(!non_ai.join("applications/b2course-desktop.desktop").exists());

        fs::remove_dir_all(&dir).ok();
        fs::remove_dir_all(&non_ai).ok();
    }
}
