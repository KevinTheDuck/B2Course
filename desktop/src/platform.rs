use std::path::Path;
use tauri::WebviewWindow;

use crate::env;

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

pub fn use_native_decorations_from(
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

pub fn use_native_decorations() -> bool {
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

pub fn should_enable_nvidia_wayland_dmabuf(
    has_user_override: bool,
    in_appimage: bool,
    has_wayland: bool,
    has_nvidia: bool,
) -> bool {
    !has_user_override && in_appimage && has_wayland && has_nvidia
}

pub fn configure_linux_webkit_env() {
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
        let in_appimage = env::is_appimage();
        let has_wayland = std::env::var_os("WAYLAND_DISPLAY").is_some_and(|v| !v.is_empty());
        let has_nvidia = Path::new("/sys/module/nvidia").exists()
            || matches!(std::env::var("__GLX_VENDOR_LIBRARY_NAME").ok().as_deref(), Some("nvidia"))
            || matches!(std::env::var("LIBVA_DRIVER_NAME").ok().as_deref(), Some("nvidia"));
        if should_enable_nvidia_wayland_dmabuf(has_override, in_appimage, has_wayland, has_nvidia) {
            // Ubuntu 22.04's bundled WebKitGTK 2.50 + GTK 3.24.33 auto-disables hardware
            // acceleration (Policy: never, ~19 FPS CPU rendering + SIGSEGV on startViewTransition)
            // on NVIDIA Wayland because GTK 3.24.33 hits Wayland protocol error 71 with NVIDIA
            // explicit sync. Disabling explicit sync for this process and forcing DMABUF restores
            // zero-copy GPU compositing without protocol errors.
            std::env::set_var("__NV_DISABLE_EXPLICIT_SYNC", "1");
            std::env::set_var("WEBKIT_FORCE_DMABUF_RENDERER", "1");
            env::mark_injected_nv_webkit_env();
        }
    }
    #[cfg(not(target_os = "linux"))]
    {
        let _ = Path::new("");
        let _ = env::mark_injected_nv_webkit_env;
    }
}

fn is_truthy_env(val: Option<&str>) -> bool {
    let Some(s) = val else { return false };
    matches!(s.trim().to_ascii_lowercase().as_str(), "1" | "true" | "yes")
}

pub fn is_software_webkit_env_from(
    os_is_linux: bool,
    disable_dmabuf: Option<&str>,
    disable_compositing: Option<&str>,
    skia_cpu: Option<&str>,
) -> bool {
    os_is_linux
        && (is_truthy_env(disable_dmabuf)
            || is_truthy_env(disable_compositing)
            || is_truthy_env(skia_cpu))
}

pub fn is_software_webkit_env() -> bool {
    let disable_dmabuf = std::env::var("WEBKIT_DISABLE_DMABUF_RENDERER").ok();
    let disable_compositing = std::env::var("WEBKIT_DISABLE_COMPOSITING_MODE").ok();
    let skia_cpu = std::env::var("WEBKIT_SKIA_ENABLE_CPU_RENDERING").ok();
    is_software_webkit_env_from(
        cfg!(target_os = "linux"),
        disable_dmabuf.as_deref(),
        disable_compositing.as_deref(),
        skia_cpu.as_deref(),
    )
}

pub fn build_desktop_init_script(os: &str, software_webkit: bool) -> String {
    let os_json = serde_json::to_string(os).unwrap_or_else(|_| "\"unknown\"".to_owned());
    format!(
        "window.__B2COURSE_DESKTOP__=Object.freeze({{platform:{os_json},softwareWebKit:{software_webkit}}});"
    )
}

#[cfg(target_os = "linux")]
pub fn configure_webview_performance(window: &WebviewWindow) {
    let software_webkit = is_software_webkit_env();
    let _ = window.with_webview(move |wv| {
        use glib::translate::ToGlibPtr;
        use webkit2gtk::{HardwareAccelerationPolicy, SettingsExt, WebViewExt};

        let webview = wv.inner();
        let Some(settings) = webview.settings() else {
            return;
        };
        if !software_webkit {
            settings.set_hardware_acceleration_policy(HardwareAccelerationPolicy::Always);
        }
        let settings_ptr: *mut webkit2gtk::ffi::WebKitSettings = settings.to_glib_none().0;
        unsafe {
            apply_webkit_feature_flags(settings_ptr.cast(), software_webkit);
        }
    });
}

#[cfg(not(target_os = "linux"))]
pub fn configure_webview_performance(_window: &WebviewWindow) {}

#[cfg(target_os = "linux")]
unsafe fn apply_webkit_feature_flags(settings: *mut libc::c_void, software_webkit: bool) {
    use std::ffi::CStr;

    type GetAllFeaturesFn = unsafe extern "C" fn() -> *mut libc::c_void;
    type FeatureListLenFn = unsafe extern "C" fn(*mut libc::c_void) -> libc::size_t;
    type FeatureListGetFn = unsafe extern "C" fn(*mut libc::c_void, libc::size_t) -> *mut libc::c_void;
    type FeatureListUnrefFn = unsafe extern "C" fn(*mut libc::c_void);
    type FeatureGetIdFn = unsafe extern "C" fn(*mut libc::c_void) -> *const libc::c_char;
    type SettingsSetFeatureFn =
        unsafe extern "C" fn(*mut libc::c_void, *mut libc::c_void, libc::c_int);

    unsafe fn sym<T: Copy>(name: &CStr) -> Option<T> {
        let ptr = libc::dlsym(libc::RTLD_DEFAULT, name.as_ptr());
        if ptr.is_null() {
            None
        } else {
            Some(std::mem::transmute_copy(&ptr))
        }
    }

    let (
        Some(get_all),
        Some(list_len),
        Some(list_get),
        Some(list_unref),
        Some(feat_id),
        Some(set_enabled),
    ) = (
        sym::<GetAllFeaturesFn>(c"webkit_settings_get_all_features"),
        sym::<FeatureListLenFn>(c"webkit_feature_list_get_length"),
        sym::<FeatureListGetFn>(c"webkit_feature_list_get"),
        sym::<FeatureListUnrefFn>(c"webkit_feature_list_unref"),
        sym::<FeatureGetIdFn>(c"webkit_feature_get_identifier"),
        sym::<SettingsSetFeatureFn>(c"webkit_settings_set_feature_enabled"),
    )
    else {
        return;
    };

    let features = get_all();
    if features.is_null() {
        return;
    }

    let len = list_len(features);
    for idx in 0..len {
        let feat = list_get(features, idx);
        if feat.is_null() {
            continue;
        }
        let id_ptr = feat_id(feat);
        if id_ptr.is_null() {
            continue;
        }
        let Ok(id) = CStr::from_ptr(id_ptr).to_str() else {
            continue;
        };
        match id {
            "PreferPageRenderingUpdatesNear60FPS" => set_enabled(settings, feat, 0),
            "UseDamagingInformationForCompositing" => set_enabled(settings, feat, 1),
            "ForceCompositingMode" if !software_webkit => set_enabled(settings, feat, 1),
            _ => {}
        }
    }

    list_unref(features);
}

#[cfg(test)]
mod tests {
    use super::*;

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
        assert!(use_native_decorations_from(
            false,
            true,
            None,
            Some("ubuntu:GNOME"),
            Some("sway"),
            false
        ));
        assert!(use_native_decorations_from(false, true, None, None, None, true));
        assert!(!use_native_decorations_from(
            false,
            true,
            None,
            Some("KDE"),
            Some("plasma"),
            false
        ));
        assert!(!use_native_decorations_from(false, true, Some("0"), Some("Hyprland"), None, true));
        assert!(use_native_decorations_from(false, true, Some("1"), Some("KDE"), None, false));
    }

    #[test]
    fn software_webkit_detection_checks_linux_and_truthy_overrides() {
        assert!(!is_software_webkit_env_from(false, Some("1"), Some("1"), Some("1")));
        assert!(!is_software_webkit_env_from(true, None, None, None));
        assert!(!is_software_webkit_env_from(true, Some("0"), Some("false"), Some("")));
        assert!(is_software_webkit_env_from(true, Some("1"), None, None));
        assert!(is_software_webkit_env_from(true, None, Some("true"), None));
        assert!(is_software_webkit_env_from(true, None, None, Some("YES")));
    }

    #[test]
    fn init_script_embeds_runtime_flags_safely() {
        assert_eq!(
            build_desktop_init_script("linux", false),
            "window.__B2COURSE_DESKTOP__=Object.freeze({platform:\"linux\",softwareWebKit:false});"
        );
        assert_eq!(
            build_desktop_init_script("linux", true),
            "window.__B2COURSE_DESKTOP__=Object.freeze({platform:\"linux\",softwareWebKit:true});"
        );
        assert_eq!(
            build_desktop_init_script("macos", false),
            "window.__B2COURSE_DESKTOP__=Object.freeze({platform:\"macos\",softwareWebKit:false});"
        );
    }
}
