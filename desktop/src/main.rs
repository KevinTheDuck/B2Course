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
    sync::Mutex,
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
/// something else holds it.
const PREFERRED_PORT: u16 = 47420;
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

fn main() {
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
        // Windows and Linux: no native title bar. The app's top bar and the loading page draw
        // their own window controls and drag region. macOS keeps its native traffic lights.
        .decorations(cfg!(target_os = "macos"))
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
                            let _ = webview.app_handle().opener().reveal_item_in_dir(p);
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

fn open_external(app: &AppHandle, url: &Url) {
    if matches!(url.scheme(), "http" | "https" | "mailto") {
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
        _ => app
            .path()
            .app_data_dir()
            .map_err(|e| format!("cannot resolve the app data folder: {e}"))?,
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
        .stdin(Stdio::null());

    if cfg!(debug_assertions) {
        // `cargo tauri dev`: show the backend's output in the terminal.
        cmd.stdout(Stdio::inherit()).stderr(Stdio::inherit());
    } else {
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
