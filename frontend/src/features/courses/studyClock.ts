import { onMounted, onUnmounted, watch } from "vue";
import type { RouteLocationNormalizedLoaded } from "vue-router";
import { createApiClient } from "@/shared/api";
import { useSettingsStore } from "@/features/settings/store";

const TICK_MS = 15_000;
const FLUSH_SECONDS = 60;
/** Without keyboard, mouse, scroll or touch input for this long, time stops counting. */
const IDLE_MS = 3 * 60_000;

/**
 * Counts active study time while a course page is open and visible, and sends it to the server in
 * small batches. Idle or hidden time is not counted.
 */
export function useStudyClock(route: RouteLocationNormalizedLoaded) {
  const settings = useSettingsStore();
  let lastInput = Date.now();
  let pending = 0;
  let pendingCourse = "";
  let timer: ReturnType<typeof setInterval> | null = null;

  const courseId = () => {
    const id = route.params.courseId;
    return typeof id === "string" ? id : "";
  };

  function flush() {
    if (!pendingCourse || pending <= 0) return;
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
    const id = courseId();
    if (id !== pendingCourse) {
      flush();
      pendingCourse = id;
    }
    if (!id || document.visibilityState !== "visible" || Date.now() - lastInput > IDLE_MS) return;
    pending += TICK_MS / 1000;
    if (pending >= FLUSH_SECONDS) flush();
  }

  const onInput = () => {
    lastInput = Date.now();
  };
  const onVisibility = () => {
    if (document.visibilityState === "hidden") flush();
    else lastInput = Date.now();
  };
  const events = ["keydown", "pointerdown", "pointermove", "wheel", "touchstart"] as const;

  onMounted(() => {
    pendingCourse = courseId();
    for (const e of events) window.addEventListener(e, onInput, { passive: true });
    document.addEventListener("visibilitychange", onVisibility);
    window.addEventListener("pagehide", flush);
    timer = setInterval(tick, TICK_MS);
  });
  onUnmounted(() => {
    flush();
    for (const e of events) window.removeEventListener(e, onInput);
    document.removeEventListener("visibilitychange", onVisibility);
    window.removeEventListener("pagehide", flush);
    if (timer) clearInterval(timer);
  });
  watch(courseId, () => tick());
}
