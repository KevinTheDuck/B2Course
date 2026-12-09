import { defineStore } from "pinia";
import { computed, reactive, ref, watch } from "vue";
import { useToastStore } from "@/shared/toast";
import { isBuiltinPack, THEME_PACKS, type ThemePackId, type ThemePackMeta } from "./themePacks";
import { customPackCss, customToMeta, isCustomPack, MAX_CUSTOM_PACKS, type CustomPack } from "./customTheme";

export type ThemeMode = "dark" | "light" | "system";
export type AccentName = "mono" | "sky" | "lemon" | "rose" | "mint";
export type UiFont = "outfit" | "inter" | "grotesk" | "system";
export type CodeFont = "jetbrains" | "plex" | "fira";
export type DensityMode = "compact" | "comfortable" | "spacious";
export type RadiusMode = "sharp" | "soft" | "round";
export type MotionMode = "full" | "reduced";
export type CursorShape = "block" | "bar";
export type ReaderMode = "focus" | "full";
/** Runner profile ids are defined by each course's runner plugin (e.g. "modules", "headers", "local"). */
export type RunnerProfile = string;

export interface B2CourseSettings {
  theme: ThemeMode;
  themePack: ThemePackId;
  /** Theme packs made in the theme editor. */
  customPacks: CustomPack[];
  accent: AccentName;
  hideHeaders: boolean;
  /** The navigation rail on the left. */
  sidebar: boolean;
  uiFont: UiFont;
  uiSize: number;
  density: DensityMode;
  radius: RadiusMode;
  grid: boolean;
  motion: MotionMode;
  codeFont: CodeFont;
  codeSize: number;
  tabSize: 2 | 4;
  cursorShape: CursorShape;
  relNums: boolean;
  wrap: boolean;
  vim: boolean;
  leaderKey: " " | ",";
  readerDefault: ReaderMode;
  showMinutes: boolean;
  autoOpenWs: boolean;
  diagramReasons: boolean;
  defaultProfile: RunnerProfile;
  testOnSave: boolean;
  /** Look for app and course updates when B2Course opens, and every 6 hours. */
  checkUpdates: boolean;
  apiBase: string;
}

export const SETTINGS_STORAGE_KEY = "b2course.settings.v1";

export const DEFAULT_SETTINGS: B2CourseSettings = {
  theme: "dark",
  themePack: "default",
  customPacks: [],
  accent: "mono",
  hideHeaders: false,
  sidebar: true,
  uiFont: "outfit",
  uiSize: 14,
  density: "comfortable",
  radius: "soft",
  grid: true,
  motion: "full",
  codeFont: "jetbrains",
  codeSize: 13,
  tabSize: 2,
  cursorShape: "block",
  relNums: false,
  wrap: false,
  vim: true,
  leaderKey: " ",
  readerDefault: "focus",
  showMinutes: true,
  autoOpenWs: false,
  diagramReasons: true,
  defaultProfile: "",
  testOnSave: false,
  checkUpdates: true,
  apiBase: "",
};

function loadSavedSettings(): B2CourseSettings {
  try {
    const raw = localStorage.getItem(SETTINGS_STORAGE_KEY);
    if (!raw) return { ...DEFAULT_SETTINGS };
    const parsed = JSON.parse(raw) as Partial<B2CourseSettings>;
    const merged = { ...DEFAULT_SETTINGS, ...parsed };
    merged.customPacks = Array.isArray(merged.customPacks)
      ? merged.customPacks.filter(isCustomPack).slice(0, MAX_CUSTOM_PACKS)
      : [];
    const known = isBuiltinPack(merged.themePack) || merged.customPacks.some((p) => p.id === merged.themePack);
    if (!known) merged.themePack = "default";
    return merged;
  } catch {
    return { ...DEFAULT_SETTINGS };
  }
}

/**
 * WebKitGTK on Linux (inside Tauri) allocates a full-screen accelerated compositing snapshot for
 * `document.startViewTransition()`, which stutters badly on theme changes and triggers a SIGSEGV in
 * WebKitGTK 2.48-2.52 if DMABUF is disabled. Skip view transitions there while keeping them in
 * browsers and macOS/Windows desktop builds.
 */
export function shouldUseViewTransition(isTauri: boolean, userAgent: string): boolean {
  return !(isTauri && /Linux/i.test(userAgent));
}

export const useSettingsStore = defineStore("settings", () => {
  const toast = useToastStore();
  const state = reactive<B2CourseSettings>(loadSavedSettings());

  const sysPrefersLight = ref(
    typeof window !== "undefined" &&
      typeof window.matchMedia === "function" &&
      window.matchMedia("(prefers-color-scheme: light)").matches
  );

  if (typeof window !== "undefined" && typeof window.matchMedia === "function") {
    const mq = window.matchMedia("(prefers-color-scheme: light)");
    mq.addEventListener("change", (ev) => {
      sysPrefersLight.value = ev.matches;
    });
  }

  /** The pack open in the theme editor. It is applied to the app while it is being edited. */
  const draftPack = ref<CustomPack | null>(null);
  /** Set to "new" or a custom pack id to ask Settings to open the theme editor. */
  const editorRequest = ref<string | null>(null);

  const allPacks = computed<ThemePackMeta[]>(() => [...THEME_PACKS, ...state.customPacks.map(customToMeta)]);
  function packById(id: string): ThemePackMeta {
    return allPacks.value.find((p) => p.id === id) ?? THEME_PACKS[0];
  }
  function isKnownPack(id: unknown): id is ThemePackId {
    return typeof id === "string" && allPacks.value.some((p) => p.id === id);
  }
  /** The pack on screen: the draft while the editor is open, else the chosen one. */
  const effectivePackId = computed<ThemePackId>(() => draftPack.value?.id ?? state.themePack);
  const activeThemePack = computed(() =>
    draftPack.value ? customToMeta(draftPack.value) : packById(state.themePack)
  );

  function saveCustomPack(pack: CustomPack) {
    const copy: CustomPack = { ...pack, name: pack.name.trim() || "Untitled", stops: [...pack.stops] as CustomPack["stops"] };
    const i = state.customPacks.findIndex((p) => p.id === pack.id);
    if (i >= 0) state.customPacks.splice(i, 1, copy);
    else if (state.customPacks.length < MAX_CUSTOM_PACKS) state.customPacks.push(copy);
    else {
      toast.show(`You can keep up to ${MAX_CUSTOM_PACKS} custom themes`, "err");
      return false;
    }
    state.themePack = copy.id;
    return true;
  }
  function deleteCustomPack(id: string) {
    state.customPacks = state.customPacks.filter((p) => p.id !== id);
    if (state.themePack === id) state.themePack = "default";
  }

  // Custom packs are plain CSS like the built-in ones, generated into one style element.
  if (typeof document !== "undefined") {
    const styleEl = document.createElement("style");
    styleEl.id = "b2course-custom-packs";
    document.head.appendChild(styleEl);
    watch(
      [() => state.customPacks, draftPack],
      () => {
        const packs = [...state.customPacks, ...(draftPack.value ? [draftPack.value] : [])];
        styleEl.textContent = packs.map(customPackCss).join("\n");
      },
      { deep: true, immediate: true }
    );
  }

  const resolvedTheme = computed<"dark" | "light">(() => {
    if (state.theme === "system") return sysPrefersLight.value ? "light" : "dark";
    return state.theme;
  });

  const leaderLabel = computed(() => (state.leaderKey === " " ? "Space" : ","));

  const pluginThemeTokens = computed(() => {
    const isLight = resolvedTheme.value === "light";
    const accentColors: Record<AccentName, { bg: string; ink: string }> = {
      mono: { bg: isLight ? "#0D0D0D" : "#FFFFFF", ink: isLight ? "#FFFFFF" : "#0D0D0D" },
      sky: { bg: "#6DB5FF", ink: "#04213D" },
      lemon: { bg: "#FEFA3D", ink: "#1A1A00" },
      rose: { bg: "#FF5DE7", ink: "#2B0025" },
      mint: { bg: "#5BE38A", ink: "#03230E" },
    };
    const packTokens = activeThemePack.value[resolvedTheme.value]?.pluginTokens;
    const ac =
      state.accent === "mono" && packTokens
        ? { bg: packTokens.accent, ink: packTokens.accentInk }
        : accentColors[state.accent] || accentColors.mono;
    const monoFont =
      state.codeFont === "plex"
        ? "'IBM Plex Mono', monospace"
        : state.codeFont === "fira"
          ? "'Fira Code', monospace"
          : "'JetBrains Mono', monospace";

    if (packTokens) {
      return {
        mode: resolvedTheme.value,
        ...packTokens,
        accent: ac.bg,
        accentInk: ac.ink,
        monoFont,
      };
    }

    return {
      mode: resolvedTheme.value,
      bg: isLight ? "#F6F6F4" : "#101010",
      surface: isLight ? "#FFFFFF" : "#1B1B1B",
      panel: isLight ? "#FFFFFF" : "#151515",
      text: isLight ? "#0D0D0D" : "#F2F2F2",
      muted: isLight ? "#474747" : "#B3B3B3",
      accent: ac.bg,
      accentInk: ac.ink,
      success: isLight ? "#11793B" : "#5BE38A",
      danger: isLight ? "#BF2536" : "#FF6B78",
      border: isLight ? "rgba(0,0,0,0.12)" : "rgba(255,255,255,0.12)",
      monoFont,
    };
  });

  watch(
    [resolvedTheme, effectivePackId, activeThemePack],
    ([t, packId, pack]) => {
      if (typeof document !== "undefined") {
        const variant = pack[t];
        document.documentElement.dataset.theme = t;
        document.documentElement.dataset.themePack = packId;
        document.body.style.background =
          variant ? variant.bodyBg : (t === "light" ? "#f2f2f0" : "#0d0d0d");
      }
    },
    { immediate: true }
  );

  watch(
    state,
    (next) => {
      try {
        localStorage.setItem(SETTINGS_STORAGE_KEY, JSON.stringify(next));
      } catch {
        // ignore storage quota failures
      }
    },
    { deep: true }
  );

  function resetDefaults() {
    // Custom themes are the user's work, not a setting: a reset keeps them.
    Object.assign(state, { ...DEFAULT_SETTINGS, customPacks: state.customPacks });
    toast.show("Settings reset to defaults", "info");
  }

  function runWithCircleTransition(applyChange: () => void, ev?: MouseEvent) {
    const doc = document as Document & {
      startViewTransition?: (cb: () => void) => { ready: Promise<void> };
    };
    const isTauri = typeof window !== "undefined" && "__TAURI_INTERNALS__" in window;
    const ua = typeof navigator !== "undefined" ? navigator.userAgent : "";
    if (!ev || !doc.startViewTransition || state.motion === "reduced" || !shouldUseViewTransition(isTauri, ua)) {
      applyChange();
      return;
    }
    const x = ev.clientX || window.innerWidth / 2;
    const y = ev.clientY || window.innerHeight / 2;
    const r = Math.hypot(
      Math.max(x, window.innerWidth - x),
      Math.max(y, window.innerHeight - y)
    );
    const transition = doc.startViewTransition(applyChange);
    transition.ready
      .then(() => {
        document.documentElement.animate(
          { clipPath: [`circle(0px at ${x}px ${y}px)`, `circle(${r}px at ${x}px ${y}px)`] },
          {
            duration: 500,
            easing: "cubic-bezier(.22,1,.36,1)",
            pseudoElement: "::view-transition-new(root)",
          }
        );
      })
      .catch(() => {});
  }

  function toggleThemeWithTransition(ev?: MouseEvent) {
    const next: ThemeMode = resolvedTheme.value === "dark" ? "light" : "dark";
    runWithCircleTransition(() => {
      state.theme = next;
    }, ev);
  }

  function setThemePackWithTransition(id: ThemePackId, ev?: MouseEvent) {
    runWithCircleTransition(() => {
      state.themePack = id;
    }, ev);
  }

  function toConfigJson() {
    const uiFontNames: Record<UiFont, string> = {
      outfit: "Outfit",
      inter: "Inter",
      grotesk: "Space Grotesk",
      system: "System",
    };
    const codeFontNames: Record<CodeFont, string> = {
      jetbrains: "JetBrains Mono",
      plex: "IBM Plex Mono",
      fira: "Fira Code",
    };
    return {
      theme: state.theme,
      theme_pack: state.themePack,
      accent: state.accent,
      hide_headers: state.hideHeaders,
      sidebar: state.sidebar,
      ui_font_family: uiFontNames[state.uiFont],
      ui_font_size: state.uiSize,
      buffer_font_family: codeFontNames[state.codeFont],
      buffer_font_size: state.codeSize,
      density: state.density,
      corner_radius: state.radius,
      canvas_dot_grid: state.grid,
      motion: state.motion,
      tab_size: state.tabSize,
      cursor_shape: state.cursorShape,
      relative_line_numbers: state.relNums,
      soft_wrap: state.wrap,
      vim_mode: state.vim,
      leader: state.leaderKey === " " ? "space" : "comma",
      reader: {
        default_mode: state.readerDefault,
        show_estimated_minutes: state.showMinutes,
        auto_open_workspace: state.autoOpenWs,
        diagram_reasons: state.diagramReasons,
      },
      runner: {
        default_profile: state.defaultProfile,
        test_on_save: state.testOnSave,
        api_base_url: state.apiBase || "(same-origin)",
      },
      check_for_updates: state.checkUpdates,
    };
  }

  return {
    state,
    activeThemePack,
    allPacks,
    packById,
    isKnownPack,
    effectivePackId,
    draftPack,
    editorRequest,
    saveCustomPack,
    deleteCustomPack,
    resolvedTheme,
    leaderLabel,
    pluginThemeTokens,
    resetDefaults,
    toggleThemeWithTransition,
    setThemePackWithTransition,
    toConfigJson,
  };
});
