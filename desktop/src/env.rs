#[cfg(target_os = "linux")]
use std::{
    ffi::OsStr,
    process::{Command, Stdio},
};
use std::sync::atomic::{AtomicBool, Ordering};

const COLON_LIST_ENV_VARS: &[&str] = &[
    "LD_LIBRARY_PATH",
    "PATH",
    "XDG_DATA_DIRS",
    "PYTHONPATH",
    "GI_TYPELIB_PATH",
    "QT_PLUGIN_PATH",
    "GTK_PATH",
];

const SINGLE_PATH_ENV_VARS: &[&str] = &[
    "PYTHONHOME",
    "GTK_DATA_PREFIX",
    "GTK_EXE_PREFIX",
    "GTK_IM_MODULE_FILE",
    "GDK_PIXBUF_MODULE_FILE",
    "GIO_MODULE_DIR",
    "GSETTINGS_SCHEMA_DIR",
    "PERLLIB",
    "GCONV_PATH",
    "TCL_LIBRARY",
    "TK_LIBRARY",
];

const APPIMAGE_ONLY_ENV_VARS: &[&str] = &[
    "APPDIR",
    "APPIMAGE",
    "ARGV0",
    "OWD",
    "APPIMAGE_EXTRACT_AND_RUN",
];

static INJECTED_NV_WEBKIT_ENV: AtomicBool = AtomicBool::new(false);

pub fn mark_injected_nv_webkit_env() {
    INJECTED_NV_WEBKIT_ENV.store(true, Ordering::Relaxed);
}

#[cfg(target_os = "linux")]
pub fn is_appimage() -> bool {
    std::env::var_os("APPDIR").is_some_and(|v| !v.is_empty())
        || std::env::var_os("APPIMAGE").is_some_and(|v| !v.is_empty())
}

#[cfg(target_os = "linux")]
pub fn spawn_sanitized(prog: &str, args: &[&OsStr]) -> bool {
    let mut cmd = Command::new(prog);
    cmd.args(args)
        .stdin(Stdio::null())
        .stdout(Stdio::null())
        .stderr(Stdio::null())
        .env_clear()
        .envs(sanitized_env());
    cmd.spawn().is_ok()
}

fn is_in_appdir(entry: &str, appdir: &str) -> bool {
    entry == appdir
        || (entry.len() > appdir.len()
            && entry.starts_with(appdir)
            && entry.as_bytes()[appdir.len()] == b'/')
}

pub fn sanitize_appimage_env_iter<I>(vars: I) -> Vec<(String, String)>
where
    I: IntoIterator<Item = (String, String)>,
{
    let raw: Vec<(String, String)> = vars.into_iter().collect();
    let Some(appdir_raw) = raw
        .iter()
        .find(|(k, _)| k == "APPDIR")
        .map(|(_, v)| v.as_str())
        .filter(|v| !v.is_empty())
    else {
        return raw;
    };
    let appdir = appdir_raw.trim_end_matches('/').to_owned();
    if appdir.is_empty() {
        return raw;
    }

    let appimage_val = raw
        .iter()
        .find(|(k, _)| k == "APPIMAGE")
        .map(|(_, v)| v.clone())
        .filter(|v| !v.is_empty());

    let mut out = Vec::with_capacity(raw.len() + 1);
    let mut saw_b2c_appimage = false;

    for (k, v) in raw {
        if APPIMAGE_ONLY_ENV_VARS.contains(&k.as_str()) {
            continue;
        }
        if k == "B2COURSE_APPIMAGE" {
            saw_b2c_appimage = true;
            out.push((k, v));
            continue;
        }
        if COLON_LIST_ENV_VARS.contains(&k.as_str()) {
            let mut had_appdir = false;
            let kept: Vec<&str> = v
                .split(':')
                .filter(|seg| {
                    if is_in_appdir(seg, &appdir) {
                        had_appdir = true;
                        false
                    } else {
                        !seg.is_empty()
                    }
                })
                .collect();
            if had_appdir || v.is_empty() {
                if !kept.is_empty() {
                    out.push((k, kept.join(":")));
                }
            } else {
                out.push((k, v));
            }
            continue;
        }
        if k == "LD_PRELOAD" {
            let mut had_appdir = false;
            let kept: Vec<&str> = v
                .split(|c: char| c.is_ascii_whitespace() || c == ':')
                .filter(|seg| {
                    if is_in_appdir(seg, &appdir) {
                        had_appdir = true;
                        false
                    } else {
                        !seg.is_empty()
                    }
                })
                .collect();
            if had_appdir {
                if !kept.is_empty() {
                    out.push((k, kept.join(" ")));
                }
            } else {
                out.push((k, v));
            }
            continue;
        }
        if SINGLE_PATH_ENV_VARS.contains(&k.as_str()) && is_in_appdir(&v, &appdir) {
            continue;
        }
        out.push((k, v));
    }

    if !saw_b2c_appimage {
        if let Some(appimage) = appimage_val {
            out.push(("B2COURSE_APPIMAGE".to_owned(), appimage));
        }
    }

    out
}

pub fn sanitized_env() -> Vec<(String, String)> {
    let mut env = sanitize_appimage_env_iter(std::env::vars());
    if INJECTED_NV_WEBKIT_ENV.load(Ordering::Relaxed) {
        env.retain(|(k, _)| {
            k != "WEBKIT_FORCE_DMABUF_RENDERER" && k != "__NV_DISABLE_EXPLICIT_SYNC"
        });
    }
    env
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::collections::HashMap;

    #[test]
    fn sanitize_appimage_env_strips_bundled_vars_and_preserves_host() {
        let input = vec![
            ("APPDIR".into(), "/tmp/.mount_b2courXYZ/".into()),
            ("APPIMAGE".into(), "/home/zenith/.local/bin/b2course".into()),
            ("LD_LIBRARY_PATH".into(), "/tmp/.mount_b2courXYZ/usr/lib/:/opt/custom/lib:".into()),
            ("PATH".into(), "/tmp/.mount_b2courXYZ/usr/bin/:/usr/local/bin:/usr/bin".into()),
            ("PYTHONHOME".into(), "/tmp/.mount_b2courXYZ/usr/".into()),
            ("PYTHONPATH".into(), "/tmp/.mount_b2courXYZ/usr/share/pyshared/:".into()),
            ("GTK_EXE_PREFIX".into(), "/tmp/.mount_b2courXYZ/usr".into()),
            ("GIO_MODULE_DIR".into(), "/tmp/.mount_b2courXYZ/usr/lib/gio/modules".into()),
            ("LD_PRELOAD".into(), "/tmp/.mount_b2courXYZ/usr/lib/pre.so /usr/lib/host.so".into()),
            ("HOME".into(), "/home/zenith".into()),
        ];

        let map: HashMap<String, String> = sanitize_appimage_env_iter(input).into_iter().collect();
        assert!(!map.contains_key("APPDIR"));
        assert!(!map.contains_key("APPIMAGE"));
        assert_eq!(
            map.get("B2COURSE_APPIMAGE").map(String::as_str),
            Some("/home/zenith/.local/bin/b2course")
        );
        assert_eq!(map.get("LD_LIBRARY_PATH").map(String::as_str), Some("/opt/custom/lib"));
        assert_eq!(map.get("PATH").map(String::as_str), Some("/usr/local/bin:/usr/bin"));
        assert!(!map.contains_key("PYTHONHOME"));
        assert!(!map.contains_key("PYTHONPATH"));
        assert!(!map.contains_key("GTK_EXE_PREFIX"));
        assert!(!map.contains_key("GIO_MODULE_DIR"));
        assert_eq!(map.get("LD_PRELOAD").map(String::as_str), Some("/usr/lib/host.so"));
        assert_eq!(map.get("HOME").map(String::as_str), Some("/home/zenith"));
    }

    #[test]
    fn sanitize_appimage_env_drops_empty_ld_library_path() {
        let input = vec![
            ("APPDIR".into(), "/tmp/.mount_1".into()),
            ("LD_LIBRARY_PATH".into(), "/tmp/.mount_1/usr/lib/:".into()),
            ("PATH".into(), "/usr/bin".into()),
        ];
        let map: HashMap<String, String> = sanitize_appimage_env_iter(input).into_iter().collect();
        assert!(!map.contains_key("LD_LIBRARY_PATH"));
        assert_eq!(map.get("PATH").map(String::as_str), Some("/usr/bin"));
    }

    #[test]
    fn sanitize_appimage_env_is_noop_outside_appimage() {
        let input = vec![
            ("PATH".into(), "/usr/bin:/bin".into()),
            ("PYTHONHOME".into(), "/opt/py".into()),
        ];
        let map: HashMap<String, String> = sanitize_appimage_env_iter(input).into_iter().collect();
        assert_eq!(map.get("PATH").map(String::as_str), Some("/usr/bin:/bin"));
        assert_eq!(map.get("PYTHONHOME").map(String::as_str), Some("/opt/py"));
    }
}
