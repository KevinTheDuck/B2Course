import { defineStore } from "pinia";
import { computed, ref } from "vue";
import type {
  RunnerExecutionResult,
  WorkspaceFileContent,
  WorkspaceFileNode,
} from "@b2course/api-client";
import { createApiClient } from "@/shared/api";
import { useSettingsStore } from "@/features/settings/store";
import { useCoursesStore } from "@/features/courses/store";
import { useToastStore } from "@/shared/toast";

export interface FileBuffer {
  path: string;
  content: string;
  savedContent: string;
  dirty: boolean;
}

export type OutputTab = "tests" | "diag" | "console" | "hints";

export interface FlatTreeRow {
  path: string;
  name: string;
  is_dir: boolean;
  depth: number;
  expanded: boolean;
}

export const useWorkspaceStore = defineStore("workspace", () => {
  const settings = useSettingsStore();
  const courses = useCoursesStore();
  const toast = useToastStore();

  const workspaceId = ref<string>("");
  const diskPath = ref<string>("");
  const courseId = ref<string>("");
  const chapterId = ref<string>("");
  const exerciseId = ref<string>("");

  const files = ref<WorkspaceFileNode[]>([]);
  const collapsedDirs = ref<Set<string>>(new Set());
  const selectedTreeIdx = ref(0);

  const openTabs = ref<string[]>([]);
  const activeFile = ref<string>("");
  const buffers = ref<Record<string, FileBuffer>>({});

  const profile = ref<string>(settings.state.defaultProfile);
  const runningKind = ref<"run" | "test" | null>(null);
  const lastResult = ref<RunnerExecutionResult | null>(null);
  const outTab = ref<OutputTab>("tests");
  const outCursor = ref(0);

  const hintLevel = ref(0);
  const unlockedHints = ref<string[]>([]);
  const solutionFiles = ref<WorkspaceFileContent[]>([]);

  let eventSource: EventSource | null = null;

  const client = () => createApiClient(settings.state.apiBase);

  const flatTreeRows = computed<FlatTreeRow[]>(() => {
    const byParent = new Map<string, WorkspaceFileNode[]>();
    for (const node of files.value) {
      const idx = node.path.lastIndexOf("/");
      const parent = idx === -1 ? "" : node.path.slice(0, idx);
      const list = byParent.get(parent) ?? [];
      list.push(node);
      byParent.set(parent, list);
    }
    for (const [, list] of byParent) {
      list.sort((a, b) => {
        if (a.is_dir !== b.is_dir) return a.is_dir ? -1 : 1;
        return a.name.localeCompare(b.name);
      });
    }

    const out: FlatTreeRow[] = [];
    function walk(parent: string, depth: number) {
      for (const node of byParent.get(parent) ?? []) {
        const expanded = node.is_dir ? !collapsedDirs.value.has(node.path) : false;
        out.push({
          path: node.path,
          name: node.name,
          is_dir: node.is_dir,
          depth,
          expanded,
        });
        if (node.is_dir && expanded) {
          walk(node.path, depth + 1);
        }
      }
    }
    walk("", 0);
    return out;
  });

  const activeBuffer = computed(() =>
    activeFile.value ? buffers.value[activeFile.value] ?? null : null
  );

  const isSandbox = computed(() => exerciseId.value === "sandbox");

  async function openSandbox(cId: string, chId: string) {
    if (workspaceId.value && isSandbox.value && courseId.value === cId && chapterId.value === chId) {
      return;
    }
    await openExercise(cId, chId, "sandbox");
  }

  async function loadSnippetInSandbox(cId: string, chId: string, rawCode: string, language = "") {
    await openSandbox(cId, chId);
    // The runner plugin decides how a snippet becomes runnable (wrapping in main(), adding imports, …).
    const res = await client().loadSnippet(workspaceId.value, { code: rawCode, language });
    const next = { ...buffers.value };
    for (const f of res.files) {
      next[f.path] = { path: f.path, content: f.content, savedContent: f.content, dirty: false };
    }
    buffers.value = next;
    const target = res.open || res.files[0]?.path;
    if (target) {
      if (!openTabs.value.includes(target)) openTabs.value = [target, ...openTabs.value];
      activeFile.value = target;
    }
    await refreshFiles();
    toast.show("Snippet loaded in the Playground — press Run (Space r)", "ok", 2200);
  }

  function closeEvents() {
    if (eventSource) {
      eventSource.close();
      eventSource = null;
    }
  }

  function subscribeEvents(wsId: string) {
    closeEvents();
    try {
      const es = client().subscribeWorkspaceEvents(wsId);
      es.addEventListener("changed", () => {
        void refreshFiles();
      });
      eventSource = es;
    } catch {
      // SSE optional
    }
  }

  async function refreshFiles() {
    if (!workspaceId.value) return;
    try {
      const res = await client().listWorkspaceFiles(workspaceId.value);
      files.value = res.files;
      if (selectedTreeIdx.value >= flatTreeRows.value.length) {
        selectedTreeIdx.value = Math.max(0, flatTreeRows.value.length - 1);
      }
    } catch {
      // ignore transient error
    }
  }

  async function openExercise(cId: string, chId: string, exId: string) {
    const manifest = courses.exercises.find((e) => e.id === exId);
    // Prefer the user's preferred profile when this exercise supports it, else the exercise default.
    const supported = manifest?.profiles?.length
      ? manifest.profiles
      : courses.currentCourse?.runner_profiles ?? [];
    const preferred = settings.state.defaultProfile;
    const defaultProf =
      preferred && supported.includes(preferred)
        ? preferred
        : manifest?.default_profile || supported[0] || "default";

    const ws = await client().ensureWorkspace({
      course_id: cId,
      chapter_id: chId,
      exercise_id: exId,
    });

    workspaceId.value = ws.workspace_id;
    diskPath.value = ws.disk_path;
    courseId.value = ws.course_id;
    chapterId.value = ws.chapter_id;
    exerciseId.value = ws.exercise_id;
    files.value = ws.files;
    collapsedDirs.value = new Set();
    openTabs.value = [];
    buffers.value = {};
    activeFile.value = "";
    lastResult.value = null;
    profile.value = defaultProf;

    // Restore unlocked hint level from course progress if > 0
    const hintEntry = courses.progress?.hints.find((h) => h.exercise_id === exId);
    hintLevel.value = hintEntry?.unlocked_level ?? 0;
    unlockedHints.value = [];
    solutionFiles.value = [];
    if (hintLevel.value > 0) {
      try {
        const hRes = await client().unlockExerciseHint(cId, exId, {
          chapter_id: chId,
          level: hintLevel.value,
        });
        hintLevel.value = hRes.unlocked_level;
        unlockedHints.value = hRes.hints;
        solutionFiles.value = hRes.solution_files;
      } catch {
        // ignore
      }
    }

    // Open starter file or first code file automatically
    const nonDirFiles = ws.files.filter((f) => !f.is_dir);
    const firstFile =
      nonDirFiles.find((f) => /\.(cpp|cppm|hpp|h)$/i.test(f.path)) ?? nonDirFiles[0];
    if (firstFile) {
      await openFile(firstFile.path);
      const rowIdx = flatTreeRows.value.findIndex((r) => r.path === firstFile.path);
      if (rowIdx >= 0) selectedTreeIdx.value = rowIdx;
    }

    subscribeEvents(ws.workspace_id);
  }

  async function openFile(relPath: string, forceReload = false) {
    if (!workspaceId.value) return;
    if (!buffers.value[relPath] || forceReload) {
      const content = await client().readWorkspaceFile(workspaceId.value, relPath);
      buffers.value = {
        ...buffers.value,
        [relPath]: {
          path: relPath,
          content: content.content,
          savedContent: content.content,
          dirty: false,
        },
      };
    }
    if (!openTabs.value.includes(relPath)) {
      openTabs.value = [...openTabs.value, relPath];
    }
    activeFile.value = relPath;
    const rowIdx = flatTreeRows.value.findIndex((r) => r.path === relPath);
    if (rowIdx >= 0) selectedTreeIdx.value = rowIdx;
  }

  function updateBufferContent(relPath: string, nextContent: string) {
    const existing = buffers.value[relPath];
    if (!existing) return;
    buffers.value = {
      ...buffers.value,
      [relPath]: {
        ...existing,
        content: nextContent,
        dirty: nextContent !== existing.savedContent,
      },
    };
  }

  async function saveFile(relPath = activeFile.value) {
    if (!workspaceId.value || !relPath) return;
    const buf = buffers.value[relPath];
    if (!buf) return;
    const saved = await client().writeWorkspaceFile(workspaceId.value, {
      path: relPath,
      content: buf.content,
    });
    buffers.value = {
      ...buffers.value,
      [relPath]: {
        path: relPath,
        content: saved.content,
        savedContent: saved.content,
        dirty: false,
      },
    };
    toast.show(`Saved ${relPath}`, "ok", 1400);
    if (settings.state.testOnSave) {
      await execute("test");
    }
  }

  async function saveAllDirty() {
    for (const tab of openTabs.value) {
      if (buffers.value[tab]?.dirty) {
        await saveFile(tab);
      }
    }
  }

  function closeTab(relPath: string) {
    const idx = openTabs.value.indexOf(relPath);
    if (idx === -1) return;
    openTabs.value = openTabs.value.filter((t) => t !== relPath);
    if (activeFile.value === relPath) {
      activeFile.value = openTabs.value[Math.max(0, idx - 1)] ?? "";
    }
  }

  function toggleDir(relPath: string) {
    const next = new Set(collapsedDirs.value);
    if (next.has(relPath)) next.delete(relPath);
    else next.add(relPath);
    collapsedDirs.value = next;
  }

  async function createFile(relPath: string) {
    if (!workspaceId.value || !relPath.trim()) return;
    const clean = relPath.trim().replace(/^\/+/, "");
    await client().writeWorkspaceFile(workspaceId.value, { path: clean, content: "" });
    await refreshFiles();
    await openFile(clean, true);
    toast.show(`Created ${clean}`, "ok");
  }

  async function createDir(relPath: string) {
    if (!workspaceId.value || !relPath.trim()) return;
    const clean = relPath.trim().replace(/^\/+/, "");
    await client().mkdirWorkspace(workspaceId.value, { path: clean });
    await refreshFiles();
    toast.show(`Created folder ${clean}`, "ok");
  }

  async function renameEntry(fromPath: string, toPath: string) {
    if (!workspaceId.value || !toPath.trim() || fromPath === toPath) return;
    const clean = toPath.trim().replace(/^\/+/, "");
    await client().renameWorkspaceEntry(workspaceId.value, {
      from_path: fromPath,
      to_path: clean,
    });
    if (openTabs.value.includes(fromPath)) {
      openTabs.value = openTabs.value.map((t) => (t === fromPath ? clean : t));
    }
    if (buffers.value[fromPath]) {
      const next = { ...buffers.value };
      next[clean] = { ...next[fromPath], path: clean };
      delete next[fromPath];
      buffers.value = next;
    }
    if (activeFile.value === fromPath) activeFile.value = clean;
    await refreshFiles();
    toast.show(`Renamed to ${clean}`, "ok");
  }

  async function deleteEntry(relPath: string) {
    if (!workspaceId.value) return;
    await client().deleteWorkspaceFile(workspaceId.value, relPath);
    closeTab(relPath);
    const nextBufs = { ...buffers.value };
    delete nextBufs[relPath];
    buffers.value = nextBufs;
    await refreshFiles();
    toast.show(`Deleted ${relPath}`, "info");
  }

  async function resetWorkspace() {
    if (!workspaceId.value) return;
    const ws = await client().resetWorkspace(workspaceId.value);
    files.value = ws.files;
    buffers.value = {};
    lastResult.value = null;
    const toReload = [...openTabs.value];
    openTabs.value = [];
    const first =
      toReload.find((p) => ws.files.some((f) => f.path === p)) ??
      ws.files.find((f) => !f.is_dir)?.path;
    if (first) await openFile(first, true);
    toast.show("Workspace reset to starter files", "info");
  }

  async function execute(kind: "run" | "test") {
    if (!workspaceId.value || runningKind.value) return;
    runningKind.value = kind;
    try {
      await saveAllDirty();
      const res =
        kind === "run"
          ? await client().runWorkspace(workspaceId.value, { profile: profile.value })
          : await client().testWorkspace(workspaceId.value, { profile: profile.value });
      lastResult.value = res;
      outCursor.value = 0;

      if (res.compile_exit_code !== 0 || res.compile_diagnostics.length > 0 && !res.passed && kind === "run") {
        outTab.value = res.compile_diagnostics.length > 0 ? "diag" : "console";
      } else if (kind === "test") {
        outTab.value = res.test_cases.length > 0 ? "tests" : "console";
      } else {
        outTab.value = "console";
      }

      if (kind === "test") {
        await courses.refreshProgress();
        toast.show(res.passed ? "All tests passed!" : "Some tests failed", res.passed ? "ok" : "err");
      } else {
        toast.show(
          res.compile_exit_code === 0 ? `Ran in ${res.duration_ms} ms` : "Compile error",
          res.compile_exit_code === 0 ? "ok" : "err"
        );
      }
    } catch (err) {
      toast.show(`Execution failed: ${(err as Error).message}`, "err");
    } finally {
      runningKind.value = null;
    }
  }

  async function unlockNextHint() {
    if (!courseId.value || !chapterId.value || !exerciseId.value) return;
    const nextLevel = hintLevel.value + 1;
    try {
      const res = await client().unlockExerciseHint(courseId.value, exerciseId.value, {
        chapter_id: chapterId.value,
        level: nextLevel,
      });
      hintLevel.value = res.unlocked_level;
      unlockedHints.value = res.hints;
      solutionFiles.value = res.solution_files;
      outTab.value = "hints";
      toast.show(
        res.solution_files.length > 0 ? "Solution unlocked" : `Hint ${res.unlocked_level} unlocked`,
        res.solution_files.length > 0 ? "warn" : "info"
      );
    } catch (err) {
      toast.show(`Could not unlock hint: ${(err as Error).message}`, "err");
    }
  }

  async function applySolutionToWorkspace() {
    if (!workspaceId.value || solutionFiles.value.length === 0) return;
    for (const sf of solutionFiles.value) {
      await client().writeWorkspaceFile(workspaceId.value, {
        path: sf.path,
        content: sf.content,
      });
      buffers.value = {
        ...buffers.value,
        [sf.path]: {
          path: sf.path,
          content: sf.content,
          savedContent: sf.content,
          dirty: false,
        },
      };
    }
    await refreshFiles();
    if (solutionFiles.value[0]) {
      await openFile(solutionFiles.value[0].path, true);
    }
    toast.show("Applied solution files — run Test to verify!", "ok");
  }

  return {
    workspaceId,
    diskPath,
    courseId,
    chapterId,
    exerciseId,
    files,
    flatTreeRows,
    selectedTreeIdx,
    openTabs,
    activeFile,
    buffers,
    activeBuffer,
    profile,
    runningKind,
    lastResult,
    outTab,
    outCursor,
    hintLevel,
    unlockedHints,
    solutionFiles,
    closeEvents,
    refreshFiles,
    isSandbox,
    openSandbox,
    loadSnippetInSandbox,
    openExercise,
    openFile,
    updateBufferContent,
    saveFile,
    closeTab,
    toggleDir,
    createFile,
    createDir,
    renameEntry,
    deleteEntry,
    resetWorkspace,
    execute,
    unlockNextHint,
    applySolutionToWorkspace,
  };
});
