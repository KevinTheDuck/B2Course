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

use tauri::{AppHandle, Manager};

use crate::env;

/// The app is served from http://127.0.0.1:<port>. The page keeps its settings in localStorage,
/// which belongs to that exact origin, so the shell sticks to one port and only moves on when
/// something else holds it. Dev builds use a separate port so `tauri dev` never shares localStorage
/// with an installed release app.
pub const PREFERRED_PORT: u16 = if cfg!(debug_assertions) { 47421 } else { 47420 };
const PORT_ATTEMPTS: u16 = 20;
const READY_TIMEOUT: Duration = Duration::from_secs(30);

#[derive(Default)]
pub struct Backend {
    pub child: Mutex<Option<Child>>,
}

pub struct Paths {
    pub sidecar: PathBuf,
    pub data: PathBuf,
    pub frontend: PathBuf,
    pub bundled_plugins: PathBuf,
    pub log: PathBuf,
}

pub fn pick_port() -> u16 {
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

pub fn resolve_paths(app: &AppHandle) -> Result<Paths, String> {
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

pub fn prepare_and_spawn(app: &AppHandle, port: u16) -> Result<(Child, PathBuf), String> {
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
    let stamp = if cfg!(debug_assertions) {
        format!("{app_version}-dev")
    } else {
        app_version.to_owned()
    };
    let refresh = cfg!(debug_assertions)
        || fs::read_to_string(&marker).ok().as_deref() != Some(stamp.as_str());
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
            v.split(['-', '+'])
                .next()
                .unwrap_or("")
                .split('.')
                .map(|n| n.parse().unwrap_or(0))
                .collect()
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
        .envs(env::sanitized_env());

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

pub fn wait_until_ready(app: &AppHandle, port: u16) -> Result<(), String> {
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
            return Err(format!(
                "The backend did not answer on port {port} within {} seconds.",
                READY_TIMEOUT.as_secs()
            ));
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
    let req = format!(
        "GET /api/v1/health HTTP/1.1\r\nHost: 127.0.0.1:{port}\r\nConnection: close\r\n\r\n"
    );
    if s.write_all(req.as_bytes()).is_err() {
        return false;
    }
    let mut buf = Vec::new();
    let _ = s.take(4096).read_to_end(&mut buf);
    let text = String::from_utf8_lossy(&buf);
    text.starts_with("HTTP/1.1 200") && text.contains("\"status\":\"ok\"")
}

pub fn stop_backend(app: &AppHandle) {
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
