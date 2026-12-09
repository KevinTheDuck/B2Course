export interface DesktopRuntimeInfo {
  platform?: string;
  softwareWebKit?: boolean;
}

export interface ViewTransitionLike {
  ready: Promise<unknown>;
  finished?: Promise<unknown>;
  skipTransition?: () => void;
}

export type StartViewTransitionFn = (cb: () => void | Promise<void>) => ViewTransitionLike;

export interface CircleTransitionOptions {
  ev?: Pick<MouseEvent, "clientX" | "clientY">;
  reducedMotion?: boolean;
  onBeforeCommit?: () => void;
  afterUpdate?: () => Promise<void>;
  doc?: Document;
  desktop?: DesktopRuntimeInfo | null;
}

let activeTransition: ViewTransitionLike | null = null;
let activeFallbackOverlay: HTMLElement | null = null;

export function getDesktopRuntimeInfo(): DesktopRuntimeInfo | null {
  if (typeof window === "undefined") return null;
  const info = (window as Window & { __B2COURSE_DESKTOP__?: DesktopRuntimeInfo }).__B2COURSE_DESKTOP__;
  return info ?? null;
}

export function canUseNativeViewTransition(
  doc?: Pick<Document, "startViewTransition"> | null,
  desktop: DesktopRuntimeInfo | null = null
): boolean {
  return Boolean(doc && typeof doc.startViewTransition === "function" && !desktop?.softwareWebKit);
}

export function computeRevealRadius(x: number, y: number, viewportW: number, viewportH: number): number {
  return Math.hypot(Math.max(x, viewportW - x), Math.max(y, viewportH - y));
}

function clearFallbackOverlay() {
  if (activeFallbackOverlay) {
    activeFallbackOverlay.remove();
    activeFallbackOverlay = null;
  }
}

function runFallbackRipple(x: number, y: number, viewportW: number, viewportH: number, doc: Document) {
  clearFallbackOverlay();
  const body = doc.body;
  if (!body || typeof doc.createElement !== "function") return;
  const radius = computeRevealRadius(x, y, viewportW, viewportH);
  const diameter = Math.max(200, Math.ceil(radius * 2));
  const overlay = doc.createElement("div");
  overlay.setAttribute("aria-hidden", "true");
  overlay.style.cssText = [
    "position:fixed",
    `left:${Math.round(x - diameter / 2)}px`,
    `top:${Math.round(y - diameter / 2)}px`,
    `width:${diameter}px`,
    `height:${diameter}px`,
    "border-radius:50%",
    "pointer-events:none",
    "z-index:9999",
    "background:radial-gradient(circle, color-mix(in srgb, var(--accent, currentColor) 22%, transparent) 0%, color-mix(in srgb, var(--bg, transparent) 24%, transparent) 55%, transparent 72%)",
    "will-change:transform,opacity",
    "transform:translate3d(0,0,0) scale(0.04)",
    "opacity:0.85",
  ].join(";");
  body.appendChild(overlay);
  activeFallbackOverlay = overlay;

  const done = () => {
    if (activeFallbackOverlay === overlay) clearFallbackOverlay();
    else overlay.remove();
  };

  if (typeof overlay.animate === "function") {
    const anim = overlay.animate(
      [
        { transform: "translate3d(0,0,0) scale(0.04)", opacity: 0.85 },
        { transform: "translate3d(0,0,0) scale(1)", opacity: 0 },
      ],
      { duration: 380, easing: "cubic-bezier(.22,1,.36,1)", fill: "forwards" }
    );
    anim.finished?.then(done, done);
  } else {
    done();
  }
}

export function resetActiveThemeTransitionForTest() {
  activeTransition = null;
  clearFallbackOverlay();
}

/**
 * Runs a theme/pack change with an expanding-circle reveal centered on the click point. Uses the
 * native View Transitions API wherever hardware compositing is active (browsers, macOS, Windows,
 * and GPU-accelerated Linux WebKitGTK), and falls back to a lightweight GPU-composited ripple if
 * native snapshots are unavailable or WebKitGTK is running in software mode.
 */
export function runCircleThemeTransition(applyChange: () => void, options: CircleTransitionOptions = {}): void {
  const doc = options.doc ?? (typeof document !== "undefined" ? document : undefined);
  const desktop = options.desktop === undefined ? getDesktopRuntimeInfo() : options.desktop;
  const commit = () => {
    options.onBeforeCommit?.();
    applyChange();
  };

  if (!options.ev || options.reducedMotion || !doc) {
    commit();
    return;
  }

  const viewportW = typeof window !== "undefined" ? window.innerWidth : 1280;
  const viewportH = typeof window !== "undefined" ? window.innerHeight : 800;
  const x = options.ev.clientX || viewportW / 2;
  const y = options.ev.clientY || viewportH / 2;
  const startVt = (doc as Document & { startViewTransition?: StartViewTransitionFn }).startViewTransition;

  if (!canUseNativeViewTransition(doc, desktop) || !startVt) {
    commit();
    runFallbackRipple(x, y, viewportW, viewportH, doc);
    return;
  }

  clearFallbackOverlay();
  if (activeTransition?.skipTransition) {
    try {
      activeTransition.skipTransition();
    } catch {
      // ignore skipped state errors
    }
  }

  const r = computeRevealRadius(x, y, viewportW, viewportH);
  const transition = startVt.call(doc, async () => {
    commit();
    if (options.afterUpdate) await options.afterUpdate();
  });
  activeTransition = transition;

  transition.ready
    .then(() => {
      if (activeTransition !== null && activeTransition !== transition) return;
      doc.documentElement.animate(
        { clipPath: [`circle(0px at ${x}px ${y}px)`, `circle(${r}px at ${x}px ${y}px)`] },
        {
          duration: 500,
          easing: "cubic-bezier(.22,1,.36,1)",
          pseudoElement: "::view-transition-new(root)",
        }
      );
    })
    .catch(() => {});

  transition.finished?.then(
    () => {
      if (activeTransition === transition) activeTransition = null;
    },
    () => {
      if (activeTransition === transition) activeTransition = null;
    }
  );
}
