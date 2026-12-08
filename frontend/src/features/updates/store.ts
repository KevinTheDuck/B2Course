import { defineStore } from "pinia";
import { computed, ref, watch } from "vue";
import { B2CourseApiError } from "@b2course/api-client";
import type { AppUpdateJob, AppUpdateStatus, CourseUpdateStatus, UpdateCourseResponse } from "@b2course/api-client";
import { createApiClient } from "@/shared/api";
import { useSettingsStore } from "@/features/settings/store";
import { useCoursesStore } from "@/features/courses/store";
import { useToastStore } from "@/shared/toast";

/** How often an open app asks again. The backend itself contacts GitHub and the course
 *  repositories at most every 6 hours unless asked to check now. */
const POLL_MS = 60 * 60 * 1000;

/**
 * App updates (GitHub releases) and updates of courses cloned from Git. Looks when the app opens
 * and every hour while it stays open (the backend caches for 6 hours), unless turned off in
 * Settings > Updates. Nothing is installed or pulled without a click.
 */
export const useUpdatesStore = defineStore("updates", () => {
  const settings = useSettingsStore();
  const toast = useToastStore();
  const client = () => createApiClient(settings.state.apiBase);

  const app = ref<AppUpdateStatus | null>(null);
  const checkingApp = ref(false);
  const appError = ref("");
  const job = ref<AppUpdateJob | null>(null);
  const installing = computed(() => job.value?.state === "running");
  const restarting = ref(false);
  const modalOpen = ref(false);

  const courseStatus = ref<Record<string, CourseUpdateStatus>>({});
  const coursesCheckedAt = ref(0);
  const checkingCourses = ref(false);
  const updatingCourse = ref("");

  /** Courses with a newer version in their repository. */
  const availableCourses = computed(() => Object.values(courseStatus.value).filter((s) => s.state === "available"));
  const appAvailable = computed(() => !!app.value && (app.value.available || !!app.value.installed));

  async function checkApp(refresh = false) {
    checkingApp.value = true;
    try {
      app.value = await client().getAppUpdate(refresh);
      appError.value = app.value.error;
      if (app.value.job_id && !job.value) {
        const j = await client().getAppUpdateJob(app.value.job_id).catch(() => null);
        if (j) {
          job.value = j;
          if (j.state === "running") void pollJob(j.job_id);
        }
      }
    } catch (err) {
      appError.value = (err as Error).message;
    } finally {
      checkingApp.value = false;
    }
  }

  async function checkCourses(refresh = false) {
    checkingCourses.value = true;
    try {
      const res = await client().getCourseUpdates(refresh);
      courseStatus.value = Object.fromEntries(res.courses.map((c) => [c.course_id, c]));
      coursesCheckedAt.value = res.checked_at;
    } catch {
      /* offline or an older backend: nothing to show */
    } finally {
      checkingCourses.value = false;
    }
  }

  /** `refresh`: ask GitHub and the repositories now instead of reusing the last answer. */
  async function checkAll(refresh = false) {
    await Promise.all([checkApp(refresh), checkCourses(refresh)]);
  }

  let timer: ReturnType<typeof setInterval> | null = null;
  function stopAuto() {
    if (timer) clearInterval(timer);
    timer = null;
  }
  /** Called once by the app shell. Follows the Settings switch. */
  function startAuto() {
    watch(
      () => settings.state.checkUpdates,
      (on) => {
        stopAuto();
        if (!on) return;
        void checkAll(false);
        timer = setInterval(() => void checkAll(false), POLL_MS);
      },
      { immediate: true }
    );
  }

  function sleep(ms: number) {
    return new Promise((r) => setTimeout(r, ms));
  }

  async function pollJob(id: number) {
    for (;;) {
      await sleep(600);
      try {
        job.value = await client().getAppUpdateJob(id);
      } catch {
        continue;
      }
      if (job.value.state !== "running") break;
    }
    if (job.value?.state === "failed") toast.show(job.value.message || "The update failed. Try again.", "err", 6000);
    await checkApp(false);
  }

  /** Portable copies: download, verify and install the newest release. */
  async function installApp() {
    try {
      const { job_id } = await client().installAppUpdate();
      job.value = { job_id, state: "running", phase: "starting", received: 0, total: 0, message: "" };
      await pollJob(job_id);
    } catch (err) {
      toast.show((err as Error).message, "err", 6000);
    }
  }

  /** Restarts into the installed version, then reloads this page once the new one answers. */
  async function restartApp() {
    const want = app.value?.installed;
    if (!want) return;
    restarting.value = true;
    try {
      await client().restartApp();
    } catch (err) {
      restarting.value = false;
      toast.show((err as Error).message, "err", 6000);
      return;
    }
    const deadline = Date.now() + 90_000;
    while (Date.now() < deadline) {
      await sleep(800);
      try {
        const h = await client().getHealth();
        if (h.version === want) {
          window.location.reload();
          return;
        }
      } catch {
        /* restarting */
      }
    }
    restarting.value = false;
    toast.show("B2Course didn't restart. Open it again to finish updating.", "err", 8000);
  }

  /** Moves a Git course to its repository's newest version. Returns null when it failed. */
  async function updateCourse(courseId: string, accessToken = ""): Promise<UpdateCourseResponse | null> {
    const courses = useCoursesStore();
    updatingCourse.value = courseId;
    try {
      const res = await client().updateCourse(courseId, accessToken ? { access_token: accessToken } : {});
      const prev = courseStatus.value[courseId];
      if (prev) courseStatus.value[courseId] = { ...prev, state: "up_to_date", behind: 0, current: prev.latest || prev.current, message: "" };
      toast.show(res.updated ? `Updated ${res.title}` : `${res.title} is up to date`, "ok");
      await courses.fetchCourses();
      if (courses.currentCourseId === courseId) await courses.fetchCourseDetail(courseId);
      return res;
    } catch (err) {
      const prev = courseStatus.value[courseId];
      if (err instanceof B2CourseApiError && err.code === "COURSE_NEEDS_TOKEN" && prev) {
        courseStatus.value[courseId] = { ...prev, state: "needs_token", message: err.message };
      }
      toast.show((err as Error).message, "err", 7000);
      return null;
    } finally {
      updatingCourse.value = "";
    }
  }

  return {
    app,
    appAvailable,
    appError,
    checkingApp,
    job,
    installing,
    restarting,
    modalOpen,
    courseStatus,
    coursesCheckedAt,
    checkingCourses,
    updatingCourse,
    availableCourses,
    checkApp,
    checkCourses,
    checkAll,
    startAuto,
    installApp,
    restartApp,
    updateCourse,
  };
});
