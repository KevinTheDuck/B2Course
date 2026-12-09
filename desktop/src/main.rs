// B2Course desktop shell.
//
// A thin native window around the normal app: it starts the bundled `b2course` backend on a
// localhost port, waits until it answers, then points the window at it. The Vue frontend and
// the Zig backend are the same ones the browser version uses. The backend is stopped when the
// app exits.
#![cfg_attr(not(debug_assertions), windows_subsystem = "windows")]

use std::{
    fs,
    io::{self, Read, Write},
    net::{Ipv4Addr, SocketAddr, TcpListener, TcpStream},
    path::{Path, PathBuf},
    process::{Child, Command, Stdio},
    sync::{
        atomic::{AtomicBool, Ordering},
        Mutex,
    },
    thread,
    time::{Duration, Instant},
};

use tauri::{
    webview::{DownloadEvent, NewWindowResponse, PageLoadEvent},
    AppHandle, Manager, RunEvent, Url, WebviewUrl, WebviewWindow, WebviewWindowBuilder,
};
use tauri_plugin_opener::OpenerExt;

/// The app is served from http://127.0.0.1:<port>. The page keeps its settings in localStorage,
/// which belongs to that exact origin, so the shell sticks to one port and only moves on when
/// something else holds it. Dev builds use a separate port so `tauri dev` never shares localStorage
/// with an installed release app.
const PREFERRED_PORT: u16 = if cfg!(debug_assertions) { 47421 } else { 47420 };
const PORT_ATTEMPTS: u16 = 20;
const READY_TIMEOUT: Duration = Duration::from_secs(30);

#[derive(Default)]
struct Backend {
    child: Mutex<Option<Child>>,
}

/// Messages for the bundled loading page, held until it has loaded.
#[derive(Default)]
struct Splash {
    state: Mutex<(bool, Vec<String>)>,
}

impl Splash {
    fn run(&self, window: &WebviewWindow, js: String) {
        let mut st = self.state.lock().unwrap();
        if st.0 {
            let _ = window.eval(&js);
        } else {
            st.1.push(js);
        }
    }

    fn loaded(&self, window: &WebviewWindow) {
        let mut st = self.state.lock().unwrap();
        st.0 = true;
        for js in st.1.drain(..) {
            let _ = window.eval(&js);
        }
    }
}

struct Paths {
    sidecar: PathBuf,
    data: PathBuf,
    frontend: PathBuf,
    bundled_plugins: PathBuf,
    log: PathBuf,
}

static INJECTED_NV_WEBKIT_ENV: AtomicBool = AtomicBool::new(false);

fn main() {
    configure_linux_webkit_env();
    tauri::Builder::default()
        // Must be first: a second launch focuses the running window instead of starting a
        // second backend on the same data folder.
        .plugin(tauri_plugin_single_instance::init(|app, _args, _cwd| {
            if let Some(w) = app.get_webview_window("main") {
                let _ = w.unminimize();
                let _ = w.show();
                let _ = w.set_focus();
            }
        }))
        .plugin(tauri_plugin_opener::init())
        .manage(Backend::default())
        .manage(Splash::default())
        .setup(|app| {
            let handle = app.handle().clone();
            let port = pick_port();
            let window = build_window(&handle, port)?;
            match prepare_and_spawn(&handle, port) {
                Ok((child, log)) => {
                    *handle.state::<Backend>().child.lock().unwrap() = Some(child);
                    thread::spawn(move || match wait_until_ready(&handle, port) {
                        Ok(()) => {
                            let url = Url::parse(&format!("http://127.0.0.1:{port}/")).unwrap();
                            let _ = window.navigate(url);
                        }
                        Err(reason) => show_failure(&handle, &window, &reason, &log),
                    });
                }
                Err(reason) => show_failure(&handle, &window, &reason, Path::new("")),
            }
            Ok(())
        })
        .build(tauri::generate_context!())
        .expect("failed to build the B2Course window")
        .run(|app, event| {
            if let RunEvent::Exit = event {
                stop_backend(app);
            }
        });
}

fn build_window(app: &AppHandle, port: u16) -> tauri::Result<WebviewWindow> {
    let nav_app = app.clone();
    let popup_app = app.clone();
    let load_app = app.clone();
    // `tauri dev` serves the loading page from its own dev server instead of the bundle.
    let dev_url = if cfg!(debug_assertions) { app.config().build.dev_url.clone() } else { None };
    WebviewWindowBuilder::new(app, "main", WebviewUrl::App("index.html".into()))
        .title("B2Course")
        .inner_size(1320.0, 860.0)
        .min_inner_size(720.0, 520.0)
        // Windows and non-tiling Linux keep custom client-side controls; macOS and tiling WMs
        // (Hyprland, Sway, i3, ...) use native window management without redundant Min/Max/Close.
        .decorations(use_native_decorations())
        .center()
        .on_navigation(move |url| {
            if is_internal(url, port) || dev_url.as_ref().is_some_and(|d| d.origin() == url.origin()) {
                return true;
            }
            open_external(&nav_app, url);
            false
        })
        .on_new_window(move |url, _features| {
            // target="_blank" links (install guides, docs): hand them to the system browser.
            open_external(&popup_app, &url);
            NewWindowResponse::Deny
        })
        .on_download(|webview, event| {
            match event {
                DownloadEvent::Requested { url, destination } => {
                    let name = destination
                        .file_name()
                        .map(|n| n.to_string_lossy().into_owned())
                        .filter(|n| !n.is_empty())
                        .or_else(|| url.path_segments().and_then(|s| s.last().map(str::to_owned)))
                        .unwrap_or_else(|| "download".to_owned());
                    let dir = webview
                        .app_handle()
                        .path()
                        .download_dir()
                        .or_else(|_| webview.app_handle().path().home_dir())
                        .unwrap_or_else(|_| std::env::temp_dir());
                    *destination = unique_path(&dir, &name);
                }
                DownloadEvent::Finished { path, success, .. } => {
                    if success {
                        if let Some(p) = path {
                            reveal_in_file_manager(webview.app_handle(), &p);
                        }
                    }
                }
                _ => {}
            }
            true
        })
        .on_page_load(move |window, payload| {
            if payload.event() == PageLoadEvent::Finished && !is_backend_url(payload.url(), port) {
                load_app.state::<Splash>().loaded(&window);
            }
        })
        .build()
}

/// The bundled loading page and the backend's own origin stay in the window; everything else
/// goes to the system browser.
fn is_internal(url: &Url, port: u16) -> bool {
    match url.scheme() {
        "tauri" | "about" | "data" | "blob" => true,
        "http" | "https" => url.host_str() == Some("tauri.localhost") || is_backend_url(url, port),
        _ => false,
    }
}

fn is_backend_url(url: &Url, port: u16) -> bool {
    url.scheme() == "http"
        && matches!(url.host_str(), Some("127.0.0.1") | Some("localhost"))
        && url.port() == Some(port)
}

fn reveal_in_file_manager(app: &AppHandle, path: &Path) {
    #[cfg(target_os = "linux")]
    if is_appimage() {
        let dir = path.parent().unwrap_or(path);
        if spawn_sanitized("xdg-open", dir.as_os_str()) {
            return;
        }
    }
    let _ = app.opener().reveal_item_in_dir(path);
}

#[cfg(target_os = "linux")]
fn is_appimage() -> bool {
    std::env::var_os("APPDIR").is_some_and(|v| !v.is_empty())
}

#[cfg(target_os = "linux")]
fn spawn_sanitized(prog: &str, arg: &std::ffi::OsStr) -> bool {
    let mut cmd = Command::new(prog);
    cmd.arg(arg)
        .stdin(Stdio::null())
        .stdout(Stdio::null())
        .stderr(Stdio::null())
        .env_clear()
        .envs(sanitized_env());
    cmd.spawn().is_ok()
}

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

fn is_in_appdir(entry: &str, appdir: &str) -> bool {
    entry == appdir
        || (entry.len() > appdir.len()
            && entry.starts_with(appdir)
            && entry.as_bytes()[appdir.len()] == b'/')
}

fn sanitize_appimage_env_iter<I>(vars: I) -> Vec<(String, String)>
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

fn sanitized_env() -> Vec<(String, String)> {
    let mut env = sanitize_appimage_env_iter(std::env::vars());
    if INJECTED_NV_WEBKIT_ENV.load(Ordering::Relaxed) {
        env.retain(|(k, _)| {
            k != "WEBKIT_FORCE_DMABUF_RENDERER" && k != "__NV_DISABLE_EXPLICIT_SYNC"
        });
    }
    env
}

fn should_enable_nvidia_wayland_dmabuf(
    has_user_override: bool,
    in_appimage: bool,
    has_wayland: bool,
    has_nvidia: bool,
) -> bool {
    !has_user_override && in_appimage && has_wayland && has_nvidia
}

fn configure_linux_webkit_env() {
    #[cfg(target_os = "linux")]
    {
        let has_override = [
            "WEBKIT_FORCE_DMABUF_RENDERER",
            "WEBKIT_DISABLE_DMABUF_RENDERER",
            "WEBKIT_DMABUF_RENDERER_FORCE_SHM",
            "__NV_DISABLE_EXPLICIT_SYNC",
        ]
        .iter()
        .any(|k| std::env::var_os(k).is_some());
        let in_appimage = std::env::var_os("APPIMAGE").is_some_and(|v| !v.is_empty())
            || std::env::var_os("APPDIR").is_some_and(|v| !v.is_empty());
        let has_wayland = std::env::var_os("WAYLAND_DISPLAY").is_some_and(|v| !v.is_empty());
        let has_nvidia = Path::new("/sys/module/nvidia").exists()
            || matches!(std::env::var("__GLX_VENDOR_LIBRARY_NAME").ok().as_deref(), Some("nvidia"))
            || matches!(std::env::var("LIBVA_DRIVER_NAME").ok().as_deref(), Some("nvidia"));
        if should_enable_nvidia_wayland_dmabuf(has_override, in_appimage, has_wayland, has_nvidia) {
            // Ubuntu 22.04's bundled WebKitGTK 2.50 + GTK 3.24.33 auto-disables hardware
            // acceleration (Policy: never, ~19 FPS CPU rendering + SIGSEGV on startViewTransition)
            // on NVIDIA Wayland because GTK 3.24.33 hits Wayland protocol error 71 with NVIDIA
            // explicit sync. Disabling explicit sync for this process and forcing DMABUF restores
            // zero-copy GPU compositing (~57-60 FPS) without protocol errors.
            std::env::set_var("__NV_DISABLE_EXPLICIT_SYNC", "1");
            std::env::set_var("WEBKIT_FORCE_DMABUF_RENDERER", "1");
            INJECTED_NV_WEBKIT_ENV.store(true, Ordering::Relaxed);
        }
    }
}

const TILING_WMS: &[&str] = &[
    "hyprland", "sway", "i3", "niri", "river", "bspwm", "dwm", "awesome", "qtile", "xmonad",
];

fn contains_tiling_wm(val: Option<&str>) -> bool {
    let Some(s) = val else { return false };
    s.split(':').any(|part| {
        let lower = part.trim().to_ascii_lowercase();
        TILING_WMS.iter().any(|wm| lower == *wm)
    })
}

fn use_native_decorations_from(
    os_is_macos: bool,
    os_is_linux: bool,
    override_val: Option<&str>,
    desktop_env: Option<&str>,
    session_desktop: Option<&str>,
    has_tiling_sock: bool,
) -> bool {
    if let Some(ov) = override_val {
        let low = ov.trim().to_ascii_lowercase();
        if matches!(low.as_str(), "1" | "true" | "yes") {
            return true;
        }
        if matches!(low.as_str(), "0" | "false" | "no") {
            return false;
        }
    }
    if os_is_macos {
        return true;
    }
    if os_is_linux {
        return has_tiling_sock
            || contains_tiling_wm(desktop_env)
            || contains_tiling_wm(session_desktop);
    }
    false
}

fn use_native_decorations() -> bool {
    let override_val = std::env::var("B2COURSE_NATIVE_DECORATIONS").ok();
    let desktop_env = std::env::var("XDG_CURRENT_DESKTOP").ok();
    let session_desktop = std::env::var("XDG_SESSION_DESKTOP").ok();
    let has_tiling_sock = ["HYPRLAND_INSTANCE_SIGNATURE", "SWAYSOCK", "I3SOCK"]
        .iter()
        .any(|k| std::env::var_os(k).is_some_and(|v| !v.is_empty()));
    use_native_decorations_from(
        cfg!(target_os = "macos"),
        cfg!(target_os = "linux"),
        override_val.as_deref(),
        desktop_env.as_deref(),
        session_desktop.as_deref(),
        has_tiling_sock,
    )
}

fn open_external(app: &AppHandle, url: &Url) {
    if matches!(url.scheme(), "http" | "https" | "mailto") {
        #[cfg(target_os = "linux")]
        if is_appimage() && spawn_sanitized("xdg-open", std::ffi::OsStr::new(url.as_str())) {
            return;
        }
        let _ = app.opener().open_url(url.as_str(), None::<&str>);
    }
}

fn unique_path(dir: &Path, name: &str) -> PathBuf {
    let first = dir.join(name);
    if !first.exists() {
        return first;
    }
    let (stem, ext) = match name.rsplit_once('.') {
        Some((s, e)) if !s.is_empty() => (s.to_owned(), format!(".{e}")),
        _ => (name.to_owned(), String::new()),
    };
    (1..)
        .map(|i| dir.join(format!("{stem} ({i}){ext}")))
        .find(|p| !p.exists())
        .unwrap()
}

fn pick_port() -> u16 {
    (0..PORT_ATTEMPTS)
        .map(|i| PREFERRED_PORT + i)
        .find(|p| TcpListener::bind((Ipv4Addr::LOCALHOST, *p)).is_ok())
        .unwrap_or_else(|| {
            TcpListener::bind((Ipv4Addr::LOCALHOST, 0))
                .and_then(|l| l.local_addr())
                .map(|a| a.port())
                .unwrap_or(PREFERRED_PORT)
        })
}

fn resolve_paths(app: &AppHandle) -> Result<Paths, String> {
    let exe = std::env::current_exe().map_err(|e| format!("cannot locate the app binary: {e}"))?;
    let exe_dir = exe.parent().ok_or("the app binary has no parent folder")?;
    let sidecar = exe_dir.join(format!("b2course{}", std::env::consts::EXE_SUFFIX));
    if !sidecar.is_file() {
        return Err(format!("the backend binary is missing: {}", sidecar.display()));
    }

    // Windows: Tauri can hand back verbatim `\\?\C:\...` paths, where `/` is not a separator.
    // The backend joins request paths such as `assets/index.js` onto these folders with `/`, so
    // every asset would 404 and the window stay blank. Pass plain `C:\...` paths instead.
    let data = match std::env::var_os("B2COURSE_DESKTOP_DATA_DIR") {
        Some(d) if !d.is_empty() => PathBuf::from(d),
        _ => {
            let base = app
                .path()
                .app_data_dir()
                .map_err(|e| format!("cannot resolve the app data folder: {e}"))?;
            if cfg!(debug_assertions) {
                base.join("dev")
            } else {
                base
            }
        }
    };
    let data = dunce::simplified(&data).to_path_buf();
    let resources = app
        .path()
        .resource_dir()
        .map_err(|e| format!("cannot resolve the resource folder: {e}"))?;
    let resources = dunce::simplified(&resources).to_path_buf();
    let frontend = resources.join("frontend").join("dist");
    if !frontend.join("index.html").is_file() {
        return Err(format!("the app files are missing: {}", frontend.display()));
    }
    Ok(Paths {
        sidecar,
        log: data.join("logs").join("backend.log"),
        bundled_plugins: resources.join("plugins"),
        frontend,
        data,
    })
}

fn prepare_and_spawn(app: &AppHandle, port: u16) -> Result<(Child, PathBuf), String> {
    let paths = resolve_paths(app)?;
    for sub in ["courses", "plugins", "sources", "logs"] {
        fs::create_dir_all(paths.data.join(sub))
            .map_err(|e| format!("cannot create {}: {e}", paths.data.join(sub).display()))?;
    }
    let version = app.package_info().version.to_string();
    if let Err(e) = sync_bundled_plugins(&paths.bundled_plugins, &paths.data.join("plugins"), &version) {
        eprintln!("b2course-desktop: could not refresh the bundled plugins: {e}");
    }
    let child = spawn_backend(&paths, port).map_err(|e| format!("cannot start the backend: {e}"))?;
    Ok((child, paths.log))
}

/// The installed app folder is read-only, but the backend writes into its plugins folder
/// (course imports bring their own plugins). So the built-in plugins are copied into the data
/// folder: a missing one always, and after an app update every one that is not older than what
/// is installed.
fn sync_bundled_plugins(src: &Path, dest: &Path, app_version: &str) -> io::Result<()> {
    if !src.is_dir() {
        return Ok(());
    }
    let marker = dest.join(".bundled-by-desktop");
    let stamp = if cfg!(debug_assertions) { format!("{app_version}-dev") } else { app_version.to_owned() };
    let refresh = cfg!(debug_assertions) || fs::read_to_string(&marker).ok().as_deref() != Some(stamp.as_str());
    for entry in fs::read_dir(src)? {
        let entry = entry?;
        if !entry.file_type()?.is_dir() {
            continue;
        }
        let from = entry.path();
        let to = dest.join(entry.file_name());
        if !to.exists() {
            copy_dir(&from, &to)?;
        } else if refresh && plugin_version(&from) >= plugin_version(&to) {
            fs::remove_dir_all(&to)?;
            copy_dir(&from, &to)?;
        }
    }
    fs::write(marker, stamp)
}

fn plugin_version(dir: &Path) -> Vec<u64> {
    fs::read_to_string(dir.join("plugin.json"))
        .ok()
        .and_then(|s| serde_json::from_str::<serde_json::Value>(&s).ok())
        .and_then(|v| v.get("version")?.as_str().map(str::to_owned))
        .map(|v| {
            v.split(['-', '+']).next().unwrap_or("").split('.').map(|n| n.parse().unwrap_or(0)).collect()
        })
        .unwrap_or_default()
}

fn copy_dir(from: &Path, to: &Path) -> io::Result<()> {
    fs::create_dir_all(to)?;
    for entry in fs::read_dir(from)? {
        let entry = entry?;
        let target = to.join(entry.file_name());
        if entry.file_type()?.is_dir() {
            copy_dir(&entry.path(), &target)?;
        } else {
            fs::copy(entry.path(), &target)?;
        }
    }
    Ok(())
}

fn spawn_backend(p: &Paths, port: u16) -> io::Result<Child> {
    let mut cmd = Command::new(&p.sidecar);
    cmd.arg("serve")
        .args(["--host", "127.0.0.1", "--port", &port.to_string(), "--no-open"])
        .arg("--data-dir")
        .arg(&p.data)
        .arg("--courses-dir")
        .arg(p.data.join("courses"))
        .arg("--plugins-dir")
        .arg(p.data.join("plugins"))
        .arg("--sources-dir")
        .arg(p.data.join("sources"))
        .arg("--frontend-dir")
        .arg(&p.frontend)
        .current_dir(&p.data)
        .stdin(Stdio::null())
        .env_clear()
        .envs(sanitized_env());

    if cfg!(debug_assertions) {
        // `cargo tauri dev`: show the backend's output in the terminal.
        cmd.stdout(Stdio::inherit()).stderr(Stdio::inherit());
    } else {
        if p.log.exists() {
            let _ = fs::rename(&p.log, p.log.with_file_name("backend.prev.log"));
        }
        let log = fs::File::create(&p.log)?;
        cmd.stdout(log.try_clone()?).stderr(log);
    }

    #[cfg(unix)]
    {
        use std::os::unix::process::CommandExt;
        // Own process group, so stopping the backend also stops the compilers and tests it runs.
        cmd.process_group(0);
        #[cfg(target_os = "linux")]
        unsafe {
            // If the shell dies without cleaning up, the kernel stops the backend.
            cmd.pre_exec(|| {
                libc::prctl(libc::PR_SET_PDEATHSIG, libc::SIGTERM);
                Ok(())
            });
        }
    }
    #[cfg(windows)]
    {
        use std::os::windows::process::CommandExt;
        const CREATE_NO_WINDOW: u32 = 0x0800_0000;
        cmd.creation_flags(CREATE_NO_WINDOW);
    }

    cmd.spawn()
}

fn wait_until_ready(app: &AppHandle, port: u16) -> Result<(), String> {
    let started = Instant::now();
    loop {
        if let Some(child) = app.state::<Backend>().child.lock().unwrap().as_mut() {
            if let Ok(Some(status)) = child.try_wait() {
                return Err(format!("The backend stopped during startup ({status})."));
            }
        }
        if health_ok(port) {
            return Ok(());
        }
        if started.elapsed() > READY_TIMEOUT {
            return Err(format!("The backend did not answer on port {port} within {} seconds.", READY_TIMEOUT.as_secs()));
        }
        thread::sleep(Duration::from_millis(120));
    }
}

fn health_ok(port: u16) -> bool {
    let addr = SocketAddr::from((Ipv4Addr::LOCALHOST, port));
    let Ok(mut s) = TcpStream::connect_timeout(&addr, Duration::from_millis(400)) else {
        return false;
    };
    let _ = s.set_read_timeout(Some(Duration::from_secs(2)));
    let req = format!("GET /api/v1/health HTTP/1.1\r\nHost: 127.0.0.1:{port}\r\nConnection: close\r\n\r\n");
    if s.write_all(req.as_bytes()).is_err() {
        return false;
    }
    let mut buf = Vec::new();
    let _ = s.take(4096).read_to_end(&mut buf);
    let text = String::from_utf8_lossy(&buf);
    text.starts_with("HTTP/1.1 200") && text.contains("\"status\":\"ok\"")
}

fn show_failure(app: &AppHandle, window: &WebviewWindow, reason: &str, log: &Path) {
    let mut detail = reason.to_owned();
    if let Ok(text) = fs::read_to_string(log) {
        let tail: Vec<&str> = text.lines().rev().take(30).collect();
        if !tail.is_empty() {
            detail.push_str(&format!("\n\nLast lines of {}:\n", log.display()));
            detail.push_str(&tail.into_iter().rev().collect::<Vec<_>>().join("\n"));
        }
    }
    eprintln!("b2course-desktop: {detail}");
    let js = format!(
        "window.b2Fail({}, {})",
        serde_json::to_string("B2Course could not start its local server.").unwrap(),
        serde_json::to_string(&detail).unwrap()
    );
    app.state::<Splash>().run(window, js);
}

fn stop_backend(app: &AppHandle) {
    let Some(mut child) = app.state::<Backend>().child.lock().unwrap().take() else {
        return;
    };
    if let Ok(Some(_)) = child.try_wait() {
        return;
    }
    #[cfg(unix)]
    {
        let group = -(child.id() as i32);
        unsafe { libc::kill(group, libc::SIGTERM) };
        let deadline = Instant::now() + Duration::from_secs(3);
        while Instant::now() < deadline {
            if let Ok(Some(_)) = child.try_wait() {
                unsafe { libc::kill(group, libc::SIGKILL) };
                return;
            }
            thread::sleep(Duration::from_millis(50));
        }
        unsafe { libc::kill(group, libc::SIGKILL) };
    }
    #[cfg(windows)]
    {
        use std::os::windows::process::CommandExt;
        // /T also ends the processes the backend started (compilers, tests, assistant CLIs).
        let _ = Command::new("taskkill")
            .args(["/PID", &child.id().to_string(), "/T", "/F"])
            .creation_flags(0x0800_0000)
            .stdout(Stdio::null())
            .stderr(Stdio::null())
            .status();
    }
    let _ = child.kill();
    let _ = child.wait();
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
        assert_eq!(map.get("B2COURSE_APPIMAGE").map(String::as_str), Some("/home/zenith/.local/bin/b2course"));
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

    #[test]
    fn nvidia_wayland_appimage_enables_dmabuf_without_explicit_sync() {
        assert!(should_enable_nvidia_wayland_dmabuf(false, true, true, true));
        assert!(!should_enable_nvidia_wayland_dmabuf(true, true, true, true));
        assert!(!should_enable_nvidia_wayland_dmabuf(false, false, true, true));
        assert!(!should_enable_nvidia_wayland_dmabuf(false, true, false, true));
        assert!(!should_enable_nvidia_wayland_dmabuf(false, true, true, false));
    }

    #[test]
    fn tiling_wms_and_macos_use_native_decorations() {
        assert!(use_native_decorations_from(true, false, None, None, None, false));
        assert!(!use_native_decorations_from(false, false, None, Some("Hyprland"), None, true));
        assert!(use_native_decorations_from(false, true, None, Some("Hyprland"), None, false));
        assert!(use_native_decorations_from(false, true, None, Some("ubuntu:GNOME"), Some("sway"), false));
        assert!(use_native_decorations_from(false, true, None, None, None, true));
        assert!(!use_native_decorations_from(false, true, None, Some("KDE"), Some("plasma"), false));
        assert!(!use_native_decorations_from(false, true, Some("0"), Some("Hyprland"), None, true));
        assert!(use_native_decorations_from(false, true, Some("1"), Some("KDE"), None, false));
    }
}
