// B2Course desktop shell.
//
// A thin native window around the normal app: it starts the bundled `b2course` backend on a
// localhost port, waits until it answers, then points the window at it. The Vue frontend and
// the Zig backend are the same ones the browser version uses. The backend is stopped when the
// app exits.
#![cfg_attr(not(debug_assertions), windows_subsystem = "windows")]

mod backend;
mod desktop_entry;
mod env;
mod platform;

use std::{
    fs,
    path::{Path, PathBuf},
    sync::Mutex,
    thread,
};

use tauri::{
    webview::{DownloadEvent, NewWindowResponse, PageLoadEvent},
    AppHandle, Manager, RunEvent, Url, WebviewUrl, WebviewWindow, WebviewWindowBuilder,
};
use tauri_plugin_opener::OpenerExt;

use backend::{pick_port, prepare_and_spawn, stop_backend, wait_until_ready, Backend};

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

fn main() {
    platform::configure_linux_webkit_env();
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
            desktop_entry::sync_desktop_integration();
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
    let dev_url = if cfg!(debug_assertions) {
        app.config().build.dev_url.clone()
    } else {
        None
    };
    let init_script = platform::build_desktop_init_script(
        std::env::consts::OS,
        platform::is_software_webkit_env(),
    );
    let mut builder = WebviewWindowBuilder::new(app, "main", WebviewUrl::App("index.html".into()))
        .title("B2Course")
        .inner_size(1320.0, 860.0)
        .min_inner_size(720.0, 520.0)
        // Windows and non-tiling Linux keep custom client-side controls; macOS and tiling WMs
        // (Hyprland, Sway, i3, ...) use native window management without redundant Min/Max/Close.
        .decorations(platform::use_native_decorations())
        .center()
        .initialization_script(&init_script)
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
        });
    if let Some(icon) = app.default_window_icon().cloned() {
        builder = builder.icon(icon)?;
    }
    let window = builder.build()?;
    platform::configure_webview_performance(&window);
    Ok(window)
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
    if env::is_appimage() {
        let dir = path.parent().unwrap_or(path);
        if env::spawn_sanitized("xdg-open", &[dir.as_os_str()]) {
            return;
        }
    }
    let _ = app.opener().reveal_item_in_dir(path);
}

fn open_external(app: &AppHandle, url: &Url) {
    if matches!(url.scheme(), "http" | "https" | "mailto") {
        #[cfg(target_os = "linux")]
        if env::is_appimage()
            && env::spawn_sanitized("xdg-open", &[std::ffi::OsStr::new(url.as_str())])
        {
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
