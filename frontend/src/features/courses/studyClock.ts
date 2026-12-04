import { onMounted, onUnmounted, watch } from "vue";
import type { RouteLocationNormalizedLoaded } from "vue-router";
import { createApiClient } from "@/shared/api";
import { useSettingsStore } from "@/features/settings/store";

const TICK_MS = 15_000;
const FLUSH_SECONDS = 60;
/** A tick only counts if the learner interacted with the lesson within this window. */
const ACTIVE_WINDOW_MS = 2 * 60_000;

/**
 * Counts study time only while the learner is actually working in a lesson: the chapter page is
 * open, the window is visible and focused, and they have recently scrolled, typed, clicked or
 * touched. Just having the app open (or hovering the mouse over it) never counts.
 */
export function useStudyClock(route: RouteLocationNormalizedLoaded) {
  const settings = useSettingsStore();
  /** 0 = no interaction yet on this lesson; time starts with the first real input. */
  let lastInput = 0;
  let pending = 0;
  let pendingCourse = "";
  let timer: ReturnType<typeof setInterval> | null = null;

  /** Course id when on a lesson (chapter) page, otherwise "". */
  const lessonCourse = () => {
    if (route.name !== "studio") return "";
    const id = route.params.courseId;
    return typeof id === "string" ? id : "";
  };

  function flush() {
    if (!pendingCourse || pending <= 0) {
      pending = 0;
      return;
    }
    const course = pendingCourse;
    const secs = pending;
    pending = 0;
    void createApiClient(settings.state.apiBase)
      .sendStudyHeartbeat(course, secs)
      .catch(() => {
        /* offline or course removed: drop it */
      });
  }

  function tick() {
    const id = lessonCourse();
    if (id !== pendingCourse) {
      flush();
      pendingCourse = id;
    }
    if (!id) return;
    if (document.visibilityState !== "visible" || !document.hasFocus()) return;
    if (!lastInput || Date.now() - lastInput > ACTIVE_WINDOW_MS) return;
    pending += TICK_MS / 1000;
    if (pending >= FLUSH_SECONDS) flush();
  }

  const onInput = () => {
    if (lessonCourse()) lastInput = Date.now();
  };
  const onVisibility = () => {
    if (document.visibilityState === "hidden") flush();
  };
  // Deliberate interaction only: mouse movement alone is not studying. Scrolling by wheel, keys,
  // scrollbar or touch is covered by these; scrolls the app triggers itself are not.
  const events = ["keydown", "pointerdown", "wheel", "touchstart"] as const;

  onMounted(() => {
    pendingCourse = lessonCourse();
    for (const e of events) window.addEventListener(e, onInput, { passive: true, capture: true });
    document.addEventListener("visibilitychange", onVisibility);
    window.addEventListener("pagehide", flush);
    timer = setInterval(tick, TICK_MS);
  });
  onUnmounted(() => {
    flush();
    for (const e of events) window.removeEventListener(e, onInput, { capture: true });
    document.removeEventListener("visibilitychange", onVisibility);
    window.removeEventListener("pagehide", flush);
    if (timer) clearInterval(timer);
  });
  // Leaving a lesson (or switching course) sends what was counted and resets the activity window.
  watch(lessonCourse, () => {
    tick();
    lastInput = 0;
  });
}
