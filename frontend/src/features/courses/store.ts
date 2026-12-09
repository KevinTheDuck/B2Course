import { defineStore } from "pinia";
import { computed, ref, watch } from "vue";
import type {
  ChapterDetailResponse,
  ChapterSummary,
  CleanupResultResponse,
  CourseLedger,
  CourseProgressResponse,
  CourseSetupJob,
  CourseSetupPlan,
  CourseSummary,
  ExerciseManifest,
  LessonStep,
  SubmitCheckResponse,
} from "@b2course/api-client";
import { setRunnableLanguages } from "@/shared/markdown";
import { createApiClient } from "@/shared/api";
import { useSettingsStore } from "@/features/settings/store";
import { useToastStore } from "@/shared/toast";

export const useCoursesStore = defineStore("courses", () => {
  const settings = useSettingsStore();
  const toast = useToastStore();

  const courses = ref<CourseSummary[]>([]);
  const loadingList = ref(false);

  const LAST_KEY = "b2course.lastOpened";
  const last = (() => {
    try {
      return JSON.parse(localStorage.getItem(LAST_KEY) || "{}") as { course?: string; chapter?: string };
    } catch {
      return {};
    }
  })();
  const currentCourseId = ref<string>(last.course ?? "");
  const currentCourse = ref<CourseSummary | null>(null);
  const chapters = ref<ChapterSummary[]>([]);
  const ledger = ref<CourseLedger | null>(null);
  const progress = ref<CourseProgressResponse | null>(null);

  const currentChapterId = ref<string>(last.chapter ?? "");
  watch([currentCourseId, currentChapterId], ([course, chapter]) => {
    try {
      if (!course && !chapter) {
        localStorage.removeItem(LAST_KEY);
      } else {
        localStorage.setItem(LAST_KEY, JSON.stringify({ course, chapter }));
      }
    } catch {
      /* storage unavailable */
    }
  });
  const currentChapter = ref<ChapterSummary | null>(null);
  const steps = ref<LessonStep[]>([]);
  const exercises = ref<ExerciseManifest[]>([]);
  const currentStepIdx = ref(0);
  const loadingChapter = ref(false);

  const client = () => createApiClient(settings.state.apiBase);

  const completedStepIds = computed(() => {
    const set = new Set<string>();
    for (const s of progress.value?.steps ?? []) {
      if (s.completed) set.add(s.step_id);
    }
    return set;
  });

  const passedCheckIds = computed(() => {
    const map = new Map<string, boolean>();
    for (const c of progress.value?.checks ?? []) {
      map.set(c.check_id, c.passed);
    }
    return map;
  });

  const passedExerciseIds = computed(() => {
    const set = new Set<string>();
    for (const e of progress.value?.exercise_passes ?? []) {
      if (e.passed) set.add(e.exercise_id);
    }
    return set;
  });

  const noteByStep = computed(() => {
    const map = new Map<string, string>();
    for (const n of progress.value?.notes ?? []) {
      map.set(n.step_id, n.content);
    }
    return map;
  });

  const interviewByDrill = computed(() => {
    const map = new Map<string, CourseProgressResponse["interviews"][number]>();
    for (const it of progress.value?.interviews ?? []) {
      map.set(it.drill_id, it);
    }
    return map;
  });

  const chapterCompletedCount = computed(() => {
    let n = 0;
    for (const st of steps.value) {
      if (completedStepIds.value.has(st.id)) n++;
    }
    return n;
  });

  const chapterCompletionPct = computed(() => {
    if (steps.value.length === 0) return 0;
    return Math.round((chapterCompletedCount.value / steps.value.length) * 100);
  });

  function clearLoadedCourse() {
    currentCourse.value = null;
    chapters.value = [];
    progress.value = null;
    ledger.value = null;
    currentChapter.value = null;
    steps.value = [];
    exercises.value = [];
  }

  async function fetchCourses() {
    loadingList.value = true;
    try {
      const res = await client().listCourses();
      courses.value = res.courses;
      if (res.courses.length === 0) {
        currentCourseId.value = "";
        currentChapterId.value = "";
        clearLoadedCourse();
      } else if (!res.courses.some((c) => c.id === currentCourseId.value)) {
        currentCourseId.value = res.courses[0].id;
        currentChapterId.value = "";
        clearLoadedCourse();
      }
    } catch (err) {
      toast.show(`Failed to load courses: ${(err as Error).message}`, "err");
    } finally {
      loadingList.value = false;
    }
  }

  async function fetchCourseDetail(courseId: string) {
    currentCourseId.value = courseId;
    try {
      const [detail, prog] = await Promise.all([
        client().getCourse(courseId),
        client().getCourseProgress(courseId),
      ]);
      currentCourse.value = detail.course;
      setRunnableLanguages(detail.course.language ? [detail.course.language] : []);
      chapters.value = detail.chapters;
      progress.value = prog;
      // Default to a chapter that has content (planned-but-unconverted chapters have 0 steps).
      const ready = detail.chapters.filter((c) => c.step_count > 0);
      if (ready.length > 0 && !ready.some((c) => c.id === currentChapterId.value)) {
        currentChapterId.value = ready[0].id;
      } else if (!ready.length) {
        currentChapterId.value = "";
      }
    } catch (err) {
      if (currentCourseId.value === courseId && !courses.value.some((c) => c.id === courseId)) {
        currentCourseId.value = "";
        currentChapterId.value = "";
        clearLoadedCourse();
      }
      toast.show(`Failed to load course ${courseId}: ${(err as Error).message}`, "err");
    }
  }

  async function fetchLedger(courseId: string) {
    try {
      ledger.value = await client().getCourseLedger(courseId);
    } catch {
      ledger.value = null;
    }
  }

  /** Returns false when the chapter can't be loaded (e.g. it doesn't exist or isn't converted yet). */
  async function fetchChapter(courseId: string, chapterId: string): Promise<boolean> {
    loadingChapter.value = true;
    currentCourseId.value = courseId;
    currentChapterId.value = chapterId;
    try {
      const [chDetail, prog] = await Promise.all([
        client().getChapter(courseId, chapterId) as Promise<ChapterDetailResponse>,
        client().getCourseProgress(courseId),
      ]);
      currentChapter.value = chDetail.chapter;
      steps.value = chDetail.steps;
      exercises.value = chDetail.exercises;
      progress.value = prog;
      currentStepIdx.value = 0;

      // Ensure course metadata is loaded for topbar/jump-to
      if (!currentCourse.value || currentCourse.value.id !== courseId) {
        void fetchCourseDetail(courseId);
      }
      if (!ledger.value || ledger.value.course_id !== courseId) {
        void fetchLedger(courseId);
      }
      return true;
    } catch {
      return false;
    } finally {
      loadingChapter.value = false;
    }
  }

  async function refreshProgress(courseId = currentCourseId.value) {
    try {
      progress.value = await client().getCourseProgress(courseId);
    } catch {
      // ignore transient refresh failure
    }
  }

  function selectStep(idx: number) {
    if (steps.value.length === 0) return;
    currentStepIdx.value = Math.max(0, Math.min(steps.value.length - 1, idx));
  }

  async function toggleStepComplete(stepId: string, explicit?: boolean) {
    const cur = completedStepIds.value.has(stepId);
    const next = explicit !== undefined ? explicit : !cur;
    try {
      await client().updateStepProgress(currentCourseId.value, stepId, next);
      await refreshProgress();
      toast.show(next ? "Step marked complete" : "Step marked incomplete", next ? "ok" : "info");
    } catch (err) {
      toast.show(`Could not update step: ${(err as Error).message}`, "err");
    }
  }

  async function submitCheck(
    checkId: string,
    payload: { selected_index?: number; answer_text?: string }
  ): Promise<SubmitCheckResponse> {
    const res = await client().submitCheckAttempt(currentCourseId.value, checkId, {
      chapter_id: currentChapterId.value,
      ...payload,
    });
    await refreshProgress();
    return res;
  }

  async function saveNote(stepId: string, content: string) {
    await client().saveStepNote(currentCourseId.value, stepId, content);
    await refreshProgress();
  }

  async function importGit(repoUrl: string, branch?: string, accessToken?: string) {
    const summary = await client().importCourseGit({
      repo_url: repoUrl,
      branch: branch || undefined,
      access_token: accessToken || undefined,
    });
    await fetchCourses();
    toast.show(`Imported ${summary.title}`, "ok");
    return summary;
  }

  async function importBundleFile(file: File) {
    const summary = await client().importCourseBundleFile(file);
    await fetchCourses();
    toast.show(`Imported ${summary.title}`, "ok");
    return summary;
  }

  function exportCourseUrl(courseId: string) {
    return client().getCourseExportUrl(courseId);
  }

  function getSetupPlan(courseId: string): Promise<CourseSetupPlan> {
    return client().getCourseSetup(courseId);
  }

  function startSetup(courseId: string): Promise<{ job_id: number }> {
    return client().startCourseSetup(courseId);
  }

  function getSetupJob(jobId: number): Promise<CourseSetupJob> {
    return client().getSetupJob(jobId);
  }

  function cleanupEnvironment(
    courseId: string,
    includeWorkspaces = false
  ): Promise<CleanupResultResponse> {
    return client().cleanupCourseEnvironment(courseId, {
      include_workspaces: includeWorkspaces,
    });
  }

  async function deleteCourse(courseId: string): Promise<CleanupResultResponse> {
    const wasSelected = currentCourseId.value === courseId || currentCourse.value?.id === courseId;
    const res = await client().deleteCourse(courseId);
    await fetchCourses();
    if (wasSelected) {
      clearLoadedCourse();
      if (courses.value.length === 0) {
        currentCourseId.value = "";
        currentChapterId.value = "";
      }
    }
    toast.show("Course deleted", "ok");
    return res;
  }

  return {
    courses,
    loadingList,
    currentCourseId,
    currentCourse,
    chapters,
    ledger,
    progress,
    currentChapterId,
    currentChapter,
    steps,
    exercises,
    currentStepIdx,
    loadingChapter,
    completedStepIds,
    passedCheckIds,
    passedExerciseIds,
    noteByStep,
    interviewByDrill,
    chapterCompletedCount,
    chapterCompletionPct,
    fetchCourses,
    fetchCourseDetail,
    fetchLedger,
    fetchChapter,
    refreshProgress,
    selectStep,
    toggleStepComplete,
    submitCheck,
    saveNote,
    importGit,
    importBundleFile,
    exportCourseUrl,
    getSetupPlan,
    startSetup,
    getSetupJob,
    cleanupEnvironment,
    deleteCourse,
  };
});
