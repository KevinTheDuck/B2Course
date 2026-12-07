<script setup lang="ts">
import { computed, onMounted, onUnmounted, ref, watch } from "vue";
import { useRoute, useRouter } from "vue-router";
import AppIcon from "@/shared/components/AppIcon.vue";
import ConfirmModal from "@/shared/components/ConfirmModal.vue";
import SegmentedControl from "@/shared/components/SegmentedControl.vue";
import AppSelect from "@/shared/components/AppSelect.vue";
import { useCoursesStore } from "@/features/courses/store";
import { useSettingsStore } from "@/features/settings/store";
import { useVimStore } from "@/features/vim/store";
import { useWorkspaceStore } from "@/features/workspace/store";
import OutlineRail from "@/features/reader/OutlineRail.vue";
import ReaderPane from "@/features/reader/ReaderPane.vue";
import FileTree from "@/features/workspace/FileTree.vue";
import CodeEditor from "@/features/workspace/CodeEditor.vue";
import OutputPanel from "@/features/workspace/OutputPanel.vue";
import SlidePanel from "@/shared/components/SlidePanel.vue";

const route = useRoute();
const router = useRouter();
const courses = useCoursesStore();
const settings = useSettingsStore();
const vim = useVimStore();
const ws = useWorkspaceStore();

const readerMode = ref<"focus" | "full">(settings.state.readerDefault);
const outlineOpen = ref(true);
const outlineCursor = ref(0);
const wsOpen = ref(false);
const treeOpen = ref(true);
const outOpen = ref(true);
const wsMax = ref(false);
const wsWidthPct = ref(50);
const outHeightPx = ref(230);
const confirmReset = ref(false);

const studioEl = ref<HTMLElement | null>(null);
const readerRef = ref<InstanceType<typeof ReaderPane> | null>(null);
const treeRef = ref<InstanceType<typeof FileTree> | null>(null);
const outputRef = ref<InstanceType<typeof OutputPanel> | null>(null);

const dragging = ref<null | "v" | "h">(null);
/** The studio's inner width, so the workspace panel can be given a size in px to slide with. */
const studioWidth = ref(1200);
let studioObs: ResizeObserver | null = null;
const wsPanelPx = computed(() => Math.round((Math.max(0, studioWidth.value - 24) * wsWidthPct.value) / 100) + 12);
let dragStartX = 0;
let dragStartY = 0;
let dragStartW = 50;
let dragStartH = 230;

const courseId = computed(() => String(route.params.courseId || courses.currentCourseId));
const chapterId = computed(() => String(route.params.chapterId || courses.currentChapterId));

const nextChapterId = computed(() => {
  const idx = courses.chapters.findIndex((c) => c.id === chapterId.value);
  if (idx >= 0 && idx + 1 < courses.chapters.length) {
    return courses.chapters[idx + 1].id;
  }
  return null;
});

function findDefaultExerciseId(): string | null {
  const curStep = courses.steps[courses.currentStepIdx];
  const stepEx = curStep?.blocks.find((b) => b.kind === "exercise")?.exercise_ref?.id;
  if (stepEx) return stepEx;
  return courses.exercises[0]?.id ?? null;
}

const currentStepExerciseId = computed(() => {
  const curStep = courses.steps[courses.currentStepIdx];
  return curStep?.blocks.find((b) => b.kind === "exercise")?.exercise_ref?.id ?? null;
});

const profileOptions = computed(() => {
  const fromExercise = courses.exercises.find((e) => e.id === ws.exerciseId)?.profiles ?? [];
  const ids = fromExercise.length ? fromExercise : courses.currentCourse?.runner_profiles ?? [];
  return ids.map((id) => ({ value: id, label: id }));
});

const workspaceChoices = computed(() => {
  const items: { id: string; label: string }[] = [
    { id: "sandbox", label: "Playground" },
  ];
  for (const ex of courses.exercises) {
    const stepIdx = courses.steps.findIndex((s) =>
      s.blocks.some((b) => b.kind === "exercise" && b.exercise_ref?.id === ex.id)
    );
    const stepPrefix = stepIdx >= 0 ? `Step ${stepIdx + 1} · ` : "";
    const passedMark = courses.passedExerciseIds.has(ex.id) ? " ✓" : "";
    items.push({
      id: ex.id,
      label: `${stepPrefix}${ex.id} [${ex.difficulty}]${passedMark}`,
    });
  }
  return items;
});

async function openExercise(exId: string) {
  await ws.openExercise(courseId.value, chapterId.value, exId);
  wsOpen.value = true;
  vim.setFocusPane("editor");
}

function openStepWorkspace() {
  const stepEx = currentStepExerciseId.value;
  if (stepEx) {
    void openExercise(stepEx);
  } else {
    void ws.openSandbox(courseId.value, chapterId.value).then(() => {
      wsOpen.value = true;
      vim.setFocusPane("editor");
    });
  }
}

async function handleTrySnippet(code: string, language: string) {
  await ws.loadSnippetInSandbox(courseId.value, chapterId.value, code, language);
  wsOpen.value = true;
  vim.setFocusPane("editor");
}

function onSelectWorkspaceChoice(value: string) {
  if (value === "sandbox") {
    void ws.openSandbox(courseId.value, chapterId.value).then(() => {
      wsOpen.value = true;
      vim.setFocusPane("editor");
    });
  } else {
    void openExercise(value);
  }
}

function openFirstExercise() {
  const exId = findDefaultExerciseId();
  if (exId) void openExercise(exId);
  else void openStepWorkspace();
}

watch(
  () => [courseId.value, chapterId.value] as const,
  async ([cId, chId]) => {
    if (!cId) {
      void router.replace("/");
      return;
    }
    if (!chId || !(await courses.fetchChapter(cId, chId))) {
      // Missing or not-yet-converted chapter: go to a chapter that has content, or the course page.
      await courses.fetchCourseDetail(cId);
      const fallback = courses.currentChapterId;
      void router.replace(
        fallback && fallback !== chId
          ? `/courses/${encodeURIComponent(cId)}/chapters/${encodeURIComponent(fallback)}`
          : `/courses/${encodeURIComponent(cId)}`
      );
      return;
    }
    outlineCursor.value = courses.currentStepIdx;
    if (settings.state.autoOpenWs) {
      const exId = findDefaultExerciseId();
      if (exId) await openExercise(exId);
    } else if (ws.courseId !== cId || ws.chapterId !== chId) {
      wsOpen.value = false;
      ws.closeEvents();
    }
  },
  { immediate: true }
);

watch(
  () => courses.currentStepIdx,
  (idx) => {
    outlineCursor.value = idx;
  }
);

function startDrag(kind: "v" | "h", ev: PointerEvent) {
  dragging.value = kind;
  dragStartX = ev.clientX;
  dragStartY = ev.clientY;
  dragStartW = wsWidthPct.value;
  dragStartH = outHeightPx.value;
  (ev.currentTarget as HTMLElement)?.setPointerCapture?.(ev.pointerId);
}

function onPointerMove(ev: PointerEvent) {
  if (!dragging.value) return;
  if (dragging.value === "v" && studioEl.value) {
    const rect = studioEl.value.getBoundingClientRect();
    const avail = Math.max(400, rect.width - (outlineOpen.value ? 232 : 0));
    const deltaPct = ((dragStartX - ev.clientX) / avail) * 100;
    wsWidthPct.value = Math.max(30, Math.min(72, Math.round(dragStartW + deltaPct)));
  } else if (dragging.value === "h") {
    const deltaH = dragStartY - ev.clientY;
    outHeightPx.value = Math.max(130, Math.min(500, Math.round(dragStartH + deltaH)));
  }
}

function endDrag() {
  dragging.value = null;
}

function jumpToDiagnostic(file: string, line: number, col: number) {
  const target =
    ws.files.find((f) => f.path === file || f.path.endsWith("/" + file) || f.name === file)?.path ??
    ws.activeFile;
  if (target && target !== ws.activeFile) {
    void ws.openFile(target).then(() => {
      vim.editorHandle?.jumpToLine(line, col);
      vim.setFocusPane("editor");
    });
  } else {
    vim.editorHandle?.jumpToLine(line, col);
    vim.setFocusPane("editor");
  }
}

onMounted(() => {
  window.addEventListener("pointermove", onPointerMove);
  window.addEventListener("pointerup", endDrag);
  if (studioEl.value) {
    studioWidth.value = studioEl.value.clientWidth;
    studioObs = new ResizeObserver(([e]) => (studioWidth.value = e.contentRect.width + 24));
    studioObs.observe(studioEl.value);
  }

  vim.registerStudioActions({
    isStudioActive: () => true,
    isOutlineOpen: () => outlineOpen.value && !wsMax.value,
    isWorkspaceOpen: () => wsOpen.value,
    isTreeOpen: () => treeOpen.value,
    isOutputOpen: () => outOpen.value,
    stepBy(delta) {
      courses.selectStep(courses.currentStepIdx + delta);
    },
    toggleComplete() {
      const st = courses.steps[courses.currentStepIdx];
      if (st) void courses.toggleStepComplete(st.id);
    },
    toggleReaderMode() {
      readerMode.value = readerMode.value === "focus" ? "full" : "focus";
    },
    setReaderMode(m) {
      readerMode.value = m;
    },
    toggleOutline() {
      outlineOpen.value = !outlineOpen.value;
      if (!outlineOpen.value && vim.focusPane === "outline") vim.setFocusPane("reader");
    },
    openWorkspace() {
      openFirstExercise();
    },
    closeWorkspace() {
      wsOpen.value = false;
      wsMax.value = false;
      vim.setFocusPane("reader");
    },
    toggleTree() {
      treeOpen.value = !treeOpen.value;
    },
    toggleOutput() {
      outOpen.value = !outOpen.value;
      if (outOpen.value && wsOpen.value) {
        vim.setFocusPane("output");
      } else if (!outOpen.value && vim.focusPane === "output") {
        vim.setFocusPane(wsOpen.value ? "editor" : "reader");
      }
    },
    toggleMaximize() {
      if (!wsOpen.value) openFirstExercise();
      else wsMax.value = !wsMax.value;
    },
    toggleNotes() {
      readerRef.value?.toggleNotes();
    },
    runCode() {
      if (!wsOpen.value) openFirstExercise();
      else void ws.execute("run");
    },
    testCode() {
      if (!wsOpen.value) openFirstExercise();
      else void ws.execute("test");
    },
    nextHint() {
      if (!wsOpen.value) openFirstExercise();
      void ws.unlockNextHint();
    },
    setProfile(p) {
      ws.profile = p;
    },
    askResetWorkspace() {
      confirmReset.value = true;
    },
    moveTree(delta) {
      treeRef.value?.moveSelection(delta);
    },
    openSelectedTreeItem() {
      treeRef.value?.openSelected();
    },
    collapseTreeOrMoveLeft() {
      const handled = treeRef.value?.collapseSelectedOrMoveLeft();
      if (!handled) vim.setFocusPane("reader");
    },
    promptNewFile() {
      void treeRef.value?.startNewFile();
    },
    promptNewDir() {
      void treeRef.value?.startNewDir();
    },
    promptRenameTreeEntry() {
      void treeRef.value?.startRenameSelected();
    },
    promptDeleteTreeEntry() {
      void treeRef.value?.deleteSelected();
    },
    moveOutline(delta) {
      const n = courses.steps.length;
      if (!n) return;
      if (delta <= -9999) outlineCursor.value = 0;
      else if (delta >= 9999) outlineCursor.value = n - 1;
      else outlineCursor.value = Math.max(0, Math.min(n - 1, outlineCursor.value + delta));
    },
    openSelectedOutline() {
      courses.selectStep(outlineCursor.value);
      vim.setFocusPane("reader");
    },
    toggleSelectedOutlineDone() {
      const st = courses.steps[outlineCursor.value];
      if (st) void courses.toggleStepComplete(st.id);
    },
    scrollReader(deltaPx, edge) {
      readerRef.value?.scrollBy(deltaPx, edge);
    },
    moveOutput(delta) {
      outputRef.value?.moveCursor(delta);
    },
    cycleOutputTab(delta) {
      outputRef.value?.cycleTab(delta);
    },
    activateSelectedOutput() {
      outputRef.value?.activateSelected();
    },
  });
});

onUnmounted(() => {
  window.removeEventListener("pointermove", onPointerMove);
  window.removeEventListener("pointerup", endDrag);
  studioObs?.disconnect();
  vim.registerStudioActions(null);
  ws.closeEvents();
});
</script>

<template>
  <main
    ref="studioEl"
    class="studio"
    :class="{ dragging: !!dragging, rows: dragging === 'h' }"
  >
    <SlidePanel side="left" :open="outlineOpen && !wsMax" :size="220" :gap="12">
    <OutlineRail
      :steps="courses.steps"
      :current-idx="courses.currentStepIdx"
      :kbd-cursor-idx="outlineCursor"
      :completed-ids="courses.completedStepIds"
      :passed-exercise-ids="courses.passedExerciseIds"
      :completion-pct="courses.chapterCompletionPct"
      :focused="vim.focusPane === 'outline'"
      @focus="vim.setFocusPane('outline')"
      @hide="outlineOpen = false"
      @select="(i) => courses.selectStep(i)"
    />
    </SlidePanel>

    <ReaderPane
      v-if="!wsMax"
      ref="readerRef"
      :course-id="courseId"
      :chapter-id="chapterId"
      :steps="courses.steps"
      :exercises="courses.exercises"
      :current-idx="courses.currentStepIdx"
      :completed-ids="courses.completedStepIds"
      :passed-exercise-ids="courses.passedExerciseIds"
      :mode="readerMode"
      :outline-open="outlineOpen"
      :ws-open="wsOpen"
      :active-exercise-id="ws.exerciseId"
      :focused="vim.focusPane === 'reader'"
      :has-next-chapter="!!nextChapterId"
      @focus="vim.setFocusPane('reader')"
      @toggle-outline="outlineOpen = !outlineOpen"
      @update:mode="(m) => (readerMode = m)"
      @select-step="(i) => courses.selectStep(i)"
      @toggle-complete="(sid) => courses.toggleStepComplete(sid)"
      @open-exercise="openExercise"
      @open-step-workspace="openStepWorkspace"
      @try-snippet="handleTrySnippet"
      @next-chapter="
        nextChapterId &&
          router.push(`/courses/${encodeURIComponent(courseId)}/chapters/${encodeURIComponent(nextChapterId)}`)
      "
    />

    <SlidePanel
      side="right"
      :open="wsOpen"
      :size="wsPanelPx"
      :fill="wsMax"
      :instant="dragging === 'v'"
    >
    <div class="ws-slot">
    <div
      v-if="!wsMax"
      class="vdiv"
      role="separator"
      aria-orientation="vertical"
      @pointerdown="(e) => startDrag('v', e)"
      @dblclick="wsWidthPct = 50"
    />
    <section class="ws" aria-label="Workspace">
      <div class="panel pane ws-main">
        <div class="ws-toolbar">
          <div class="ws-left">
            <button
              type="button"
              class="icon-sm ws-opt"
              :class="{ on: treeOpen }"
              aria-label="Toggle files"
              title="Toggle files (Leader e)"
              @click="treeOpen = !treeOpen"
            >
              <AppIcon name="folder" :size="15" />
            </button>
            <button
              type="button"
              class="icon-sm ws-opt"
              :class="{ on: outOpen }"
              aria-label="Toggle output"
              title="Toggle output (Leader o)"
              @click="outOpen = !outOpen"
            >
              <AppIcon name="output" :size="15" />
            </button>
            <button
              type="button"
              class="icon-sm ws-opt"
              :aria-label="wsMax ? 'Restore' : 'Maximize'"
              title="Maximize code (Leader z)"
              @click="wsMax = !wsMax"
            >
              <AppIcon :name="wsMax ? 'restore' : 'max'" :size="15" />
            </button>
            <span class="vsep ws-opt" />
            <AppSelect
              class="ws-lab-select"
              size="sm"
              mono
              aria-label="Active workspace"
              :model-value="ws.exerciseId"
              :options="workspaceChoices.map((c) => ({ value: c.id, label: c.label }))"
              @update:model-value="onSelectWorkspaceChoice"
            />
          </div>

          <div class="ws-right">
            <template v-if="profileOptions.length > 1">
              <SegmentedControl
                class="ws-profile-seg"
                :model-value="ws.profile"
                :options="profileOptions"
                aria-label="Runner profile"
                @update:model-value="(p) => (ws.profile = p)"
              />
              <AppSelect
                class="ws-profile-select"
                size="sm"
                mono
                aria-label="Runner profile"
                :model-value="ws.profile"
                :options="profileOptions"
                @update:model-value="(p) => (ws.profile = p)"
              />
            </template>
            <button
              type="button"
              class="btn sm ws-btn"
              :class="{ 'btn-primary': ws.isSandbox }"
              :disabled="!!ws.runningKind"
              title="Run (Space r)"
              aria-label="Run"
              @click="ws.execute('run')"
            >
              <span v-if="ws.runningKind === 'run'" class="spinner" />
              <AppIcon v-else name="play" :size="13" />
              <span class="ws-btn-label">Run</span>
            </button>
            <button
              v-if="!ws.isSandbox"
              type="button"
              class="btn sm btn-primary ws-btn"
              :disabled="!!ws.runningKind"
              title="Run tests (Space t)"
              aria-label="Test"
              @click="ws.execute('test')"
            >
              <span v-if="ws.runningKind === 'test'" class="spinner" />
              <AppIcon v-else name="test" :size="13" />
              <span class="ws-btn-label">Test</span>
            </button>
            <button
              v-if="!ws.isSandbox"
              type="button"
              class="icon-sm"
              aria-label="Next hint"
              title="Next hint"
              @click="ws.unlockNextHint()"
            >
              <AppIcon name="hint" :size="15" />
            </button>
            <button
              type="button"
              class="icon-sm"
              aria-label="Reset workspace"
              title="Reset workspace"
              @click="confirmReset = true"
            >
              <AppIcon name="refresh" :size="15" />
            </button>
            <span class="vsep" />
            <button
              type="button"
              class="icon-sm ws-close"
              aria-label="Close workspace"
              title="Close workspace"
              @click="
                wsOpen = false;
                wsMax = false;
                vim.setFocusPane('reader');
              "
            >
              <AppIcon name="close" :size="15" />
            </button>
          </div>
        </div>

        <div
          v-if="currentStepExerciseId && currentStepExerciseId !== ws.exerciseId"
          class="lab-banner"
        >
          <span>
            Current step has graded lab <code>{{ currentStepExerciseId }}</code>
          </span>
          <button
            type="button"
            class="btn xs btn-primary"
            @click="openExercise(currentStepExerciseId)"
          >
            Switch to Lab
          </button>
        </div>

        <div class="ws-body">
          <SlidePanel side="left" :open="treeOpen" :size="215" contained>
          <FileTree
            ref="treeRef"
            :focused="vim.focusPane === 'tree'"
            @focus="vim.setFocusPane('tree')"
            @opened-file="vim.setFocusPane('editor')"
          />
          </SlidePanel>
          <CodeEditor
            :focused="vim.focusPane === 'editor'"
            @focus="vim.setFocusPane('editor')"
          />
        </div>
      </div>

      <SlidePanel side="bottom" :open="outOpen" :size="outHeightPx + 12" :instant="dragging === 'h'" contained>
      <div class="out-slot">
        <div
          class="hdiv"
          role="separator"
          aria-orientation="horizontal"
          @pointerdown="(e) => startDrag('h', e)"
          @dblclick="outHeightPx = 230"
        />
        <OutputPanel
          ref="outputRef"
          :focused="vim.focusPane === 'output'"
          :height="outHeightPx"
          @focus="vim.setFocusPane('output')"
          @jump-diag="jumpToDiagnostic"
        />
      </div>
      </SlidePanel>
    </section>
    </div>
    </SlidePanel>

    <ConfirmModal
      :open="confirmReset"
      title="Reset workspace?"
      message="Your edits in this exercise workspace will be overwritten with the starter files."
      confirm-label="Reset"
      @cancel="confirmReset = false"
      @confirm="
        confirmReset = false;
        ws.resetWorkspace();
      "
    />
  </main>
</template>
