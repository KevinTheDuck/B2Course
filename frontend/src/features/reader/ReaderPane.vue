<script setup lang="ts">
import { computed, ref, watch } from "vue";
import type { ExerciseManifest, LessonStep } from "@b2course/api-client";
import AppIcon from "@/shared/components/AppIcon.vue";
import SegmentedControl from "@/shared/components/SegmentedControl.vue";
import { renderMarkdown } from "@/shared/markdown";
import { useToastStore } from "@/shared/toast";
import { useSettingsStore } from "@/features/settings/store";
import PluginBlockHost from "@/features/plugins/PluginBlockHost.vue";
import CheckBlock from "./CheckBlock.vue";
import DiagramBlock from "./DiagramBlock.vue";
import NotesDrawer from "./NotesDrawer.vue";

const props = defineProps<{
  courseId: string;
  chapterId: string;
  steps: LessonStep[];
  exercises: ExerciseManifest[];
  currentIdx: number;
  completedIds: Set<string>;
  passedExerciseIds: Set<string>;
  mode: "focus" | "full";
  outlineOpen: boolean;
  wsOpen: boolean;
  activeExerciseId: string;
  focused: boolean;
  hasNextChapter: boolean;
}>();

const emit = defineEmits<{
  (e: "focus"): void;
  (e: "toggle-outline"): void;
  (e: "update:mode", v: "focus" | "full"): void;
  (e: "select-step", idx: number): void;
  (e: "toggle-complete", stepId: string): void;
  (e: "open-exercise", exerciseId: string): void;
  (e: "open-step-workspace"): void;
  (e: "try-snippet", code: string, language: string): void;
  (e: "next-chapter"): void;
}>();

const settings = useSettingsStore();
const toast = useToastStore();

const notesOpen = ref(false);
const scrollEl = ref<HTMLElement | null>(null);

const currentStep = computed(() => props.steps[props.currentIdx] ?? null);
const viewSteps = computed(() => {
  if (props.mode === "full") return props.steps;
  return currentStep.value ? [currentStep.value] : [];
});

const stepIndexMap = computed(() => {
  const m = new Map<string, number>();
  props.steps.forEach((s, i) => m.set(s.id, i));
  return m;
});

function exerciseMeta(id: string): ExerciseManifest | undefined {
  return props.exercises.find((e) => e.id === id);
}

const currentStepExercise = computed(() => {
  const st = currentStep.value;
  if (!st) return null;
  return st.blocks.find((b) => b.kind === "exercise")?.exercise_ref ?? null;
});

function stepJumpTargets(step: LessonStep) {
  const targets: { anchor: string; label: string }[] = [];
  if (step.blocks.some((b) => b.kind === "diagram")) {
    targets.push({ anchor: "diagram", label: "Diagram" });
  }
  if (step.blocks.some((b) => b.kind === "check")) {
    targets.push({ anchor: "check", label: "Quick Check" });
  }
  if (step.blocks.some((b) => b.kind === "plugin")) {
    targets.push({ anchor: "drill", label: "Interview Drill" });
  }
  if (step.blocks.some((b) => b.kind === "exercise")) {
    targets.push({ anchor: "exercise", label: "Coding Lab" });
  }
  return targets;
}

function jumpToBlock(anchor: string) {
  const root = scrollEl.value;
  if (!root) return;
  const el = root.querySelector(`[data-block-anchor="${anchor}"]`) as HTMLElement | null;
  el?.scrollIntoView({ behavior: "smooth", block: "center" });
}

watch(
  () => props.currentIdx,
  () => {
    if (props.mode === "focus" && scrollEl.value) {
      scrollEl.value.scrollTop = 0;
    }
  }
);

function handleReaderClick(ev: MouseEvent) {
  const target = ev.target as HTMLElement | null;
  const tryBtn = target?.closest("[data-try-code]") as HTMLElement | null;
  if (tryBtn) {
    const wrapper = tryBtn.closest("[data-code]") as HTMLElement | null;
    if (!wrapper) return;
    const code = decodeURIComponent(wrapper.dataset.code || "");
    emit("try-snippet", code, wrapper.dataset.lang || "");
    return;
  }

  const copyBtn = target?.closest("[data-copy-code]") as HTMLElement | null;
  if (!copyBtn) return;
  const wrapper = copyBtn.closest("[data-code]") as HTMLElement | null;
  if (!wrapper) return;
  const code = decodeURIComponent(wrapper.dataset.code || "");
  navigator.clipboard?.writeText(code).then(() => {
    toast.show("Code snippet copied", "ok", 1400);
  });
}

function scrollBy(deltaPx: number, edge?: "top" | "bottom") {
  const el = scrollEl.value;
  if (!el) return;
  if (edge === "top") {
    el.scrollTo({ top: 0, behavior: "smooth" });
  } else if (edge === "bottom") {
    el.scrollTo({ top: el.scrollHeight, behavior: "smooth" });
  } else {
    el.scrollBy({ top: deltaPx, behavior: "smooth" });
  }
}

defineExpose({
  scrollBy,
  toggleNotes: () => {
    notesOpen.value = !notesOpen.value;
  },
});
</script>

<template>
  <section
    class="panel pane reader"
    data-pane="reader"
    :data-focused="focused ? 'true' : 'false'"
    aria-label="Lesson"
    @mousedown="emit('focus')"
    @click="handleReaderClick"
  >
    <div class="pane-head reader-head" style="border-bottom: 0">
      <div style="display: flex; align-items: center; gap: 8px">
        <button
          v-if="!outlineOpen"
          type="button"
          class="icon-sm"
          aria-label="Show steps"
          title="Show steps"
          @click="emit('toggle-outline')"
        >
          <AppIcon name="sidebar" :size="15" />
        </button>

        <SegmentedControl
          :model-value="mode"
          :options="[
            { value: 'focus', label: 'Focus' },
            { value: 'full', label: 'Full' },
          ]"
          aria-label="Reader mode"
          @update:model-value="(v) => emit('update:mode', v as 'focus' | 'full')"
        />
      </div>

      <div style="display: flex; align-items: center; gap: 4px">
        <button
          type="button"
          class="icon-sm"
          :class="{ on: notesOpen }"
          aria-label="Notes"
          title="Step notes"
          :aria-pressed="notesOpen ? 'true' : 'false'"
          @click="notesOpen = !notesOpen"
        >
          <AppIcon name="notes" :size="15" />
        </button>
        <button v-if="!wsOpen" type="button" class="btn sm" @click="emit('open-step-workspace')">
          <AppIcon name="code" :size="14" />
          {{ currentStepExercise ? "Open Lab" : "Playground" }}
        </button>
      </div>
    </div>

    <div class="progress" aria-label="Step progress">
      <button
        v-for="(st, idx) in steps"
        :key="st.id"
        type="button"
        class="seg-bar"
        :class="{ done: completedIds.has(st.id), cur: idx === currentIdx }"
        :aria-label="`Step ${idx + 1}: ${st.title}`"
        @click="emit('select-step', idx)"
      />
    </div>

    <div ref="scrollEl" class="scroll reader-body">
      <article v-for="vs in viewSteps" :key="vs.id" class="step enter">
        <div class="step-meta">
          <span class="label">
            Step {{ (stepIndexMap.get(vs.id) ?? 0) + 1 }} of {{ steps.length }}
          </span>
          <span v-if="settings.state.showMinutes" class="chip">{{ vs.minutes }} min</span>
          <span v-if="completedIds.has(vs.id)" class="chip ok pop">
            <AppIcon name="check" :size="12" class="tick" />
            Done
          </span>
          <span
            v-if="vs.id === currentStep?.id && stepJumpTargets(vs).length"
            class="step-jumps-inline"
          >
            <button
              v-for="jt in stepJumpTargets(vs)"
              :key="jt.anchor"
              type="button"
              class="jump-pill"
              @click="jumpToBlock(jt.anchor)"
            >
              {{ jt.label }}
            </button>
          </span>
        </div>

        <h2 class="step-title">{{ vs.title }}</h2>

        <template v-for="(blk, bIdx) in vs.blocks" :key="`${vs.id}-${bIdx}`">
          <div v-if="blk.kind === 'markdown'" class="md" v-html="renderMarkdown(blk.markdown || '')" />

          <DiagramBlock
            v-else-if="blk.kind === 'diagram' && blk.diagram"
            :diagram="blk.diagram"
            :id-hint="`${vs.id}-${bIdx}`"
          />

          <div v-else-if="blk.kind === 'check' && blk.check" data-block-anchor="check">
            <CheckBlock :check="blk.check" />
          </div>

          <div
            v-else-if="blk.kind === 'exercise' && blk.exercise_ref"
            class="block ex-card"
            data-block-anchor="exercise"
          >
            <div class="grow">
              <div class="block-head" style="margin-bottom: 6px">
                <span>Coding Lab</span>
                <span class="chip warn">{{ blk.exercise_ref.difficulty }}</span>
                <span v-if="passedExerciseIds.has(blk.exercise_ref.id)" class="chip ok pop">
                  Passed
                </span>
              </div>
              <h3 class="ex-title">
                {{ exerciseMeta(blk.exercise_ref.id)?.title || blk.exercise_ref.id }}
              </h3>
              <p class="ex-steps-mini">Edit starter · Run Test (Space t)</p>
              <p
                v-if="exerciseMeta(blk.exercise_ref.id)?.description"
                class="muted"
                style="margin: 0 0 10px; font-size: 0.9em; line-height: 1.5"
              >
                {{ exerciseMeta(blk.exercise_ref.id)?.description }}
              </p>
              <div class="chips">
                <span
                  v-for="c in exerciseMeta(blk.exercise_ref.id)?.concepts || []"
                  :key="c"
                  class="chip"
                >
                  {{ c }}
                </span>
              </div>
            </div>
            <button
              type="button"
              class="btn btn-primary"
              @click="emit('open-exercise', blk.exercise_ref.id)"
            >
              {{ activeExerciseId === blk.exercise_ref.id && wsOpen ? "Focused" : "Open Lab" }}
            </button>
          </div>

          <div v-else-if="blk.kind === 'plugin' && blk.plugin_block" data-block-anchor="drill">
            <PluginBlockHost
              :course-id="courseId"
              :chapter-id="chapterId"
              :step-id="vs.id"
              :block="blk.plugin_block"
            />
          </div>
        </template>
      </article>
    </div>

    <NotesDrawer
      v-if="currentStep"
      :open="notesOpen"
      :step-id="currentStep.id"
      @close="notesOpen = false"
    />

    <footer class="reader-foot">
      <button
        type="button"
        class="btn sm"
        :disabled="currentIdx <= 0"
        @click="emit('select-step', currentIdx - 1)"
      >
        <AppIcon name="prev" :size="14" />
        Prev step
      </button>

      <button
        v-if="currentStep"
        type="button"
        class="btn sm complete-btn"
        :class="{ on: completedIds.has(currentStep.id) }"
        @click="emit('toggle-complete', currentStep.id)"
      >
        <AppIcon name="check" :size="14" />
        {{ completedIds.has(currentStep.id) ? "Completed" : "Mark complete" }}
      </button>

      <button
        v-if="currentIdx < steps.length - 1"
        type="button"
        class="btn sm btn-primary"
        @click="emit('select-step', currentIdx + 1)"
      >
        Next step
        <AppIcon name="next" :size="14" />
      </button>
      <button
        v-else-if="hasNextChapter"
        type="button"
        class="btn sm btn-primary"
        @click="emit('next-chapter')"
      >
        Next chapter
        <AppIcon name="arrow" :size="14" />
      </button>
    </footer>
  </section>
</template>
