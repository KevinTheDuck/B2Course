/** The part of Tauri's window API the app uses. The desktop shell injects it as
 *  window.__TAURI__ (app.withGlobalTauri in desktop/tauri.conf.json); browsers have none. */
export interface DesktopWindow {
  minimize(): Promise<void>;
  toggleMaximize(): Promise<void>;
  close(): Promise<void>;
  isMaximized(): Promise<boolean>;
  isDecorated(): Promise<boolean>;
  onResized(handler: () => void): Promise<() => void>;
}

declare global {
  interface Window {
    __TAURI__?: { window: { getCurrentWindow(): DesktopWindow } };
  }
}

/** The app's own window when it runs in the desktop app, otherwise null. */
export const desktopWindow: DesktopWindow | null = window.__TAURI__?.window.getCurrentWindow() ?? null;
