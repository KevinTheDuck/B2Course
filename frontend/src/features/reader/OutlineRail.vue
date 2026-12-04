<script setup lang="ts">
import { nextTick, ref, watch } from "vue";
import type { LessonStep } from "@b2course/api-client";
import AppIcon from "@/shared/components/AppIcon.vue";
import { useSettingsStore } from "@/features/settings/store";

const props = defineProps<{
  steps: LessonStep[];
  currentIdx: number;
  kbdCursorIdx: number;
  completedIds: Set<string>;
  passedExerciseIds?: Set<string>;
  completionPct: number;
  focused: boolean;
}>();

const emit = defineEmits<{
  (e: "focus"): void;
  (e: "hide"): void;
  (e: "select", idx: number): void;
}>();

const settings = useSettingsStore();
const listEl = ref<HTMLElement | null>(null);

interface StepTag {
  text: string;
  cls: string;
}

function stepTags(st: LessonStep): StepTag[] {
  const tags: StepTag[] = [];
  let diagrams = 0;
  let checks = 0;
  const exIds: string[] = [];

  for (const b of st.blocks) {
    if (b.kind === "diagram") diagrams++;
    else if (b.kind === "check" || b.kind === "plugin") checks++;
    else if (b.kind === "exercise" && b.exercise_ref) exIds.push(b.exercise_ref.id);
  }

  if (exIds.length > 0) {
    const allPassed = exIds.every((id) => props.passedExerciseIds?.has(id));
    tags.push({
      text: allPassed ? "Lab ✓" : "Lab",
      cls: allPassed ? "o-tag lab done" : "o-tag lab",
    });
  }
  if (checks > 0) {
    tags.push({ text: checks > 1 ? `${checks} Checks` : "Check", cls: "o-tag" });
  }
  if (diagrams > 0) {
    tags.push({ text: diagrams > 1 ? `${diagrams} Diagrams` : "Diagram", cls: "o-tag" });
  }
  return tags;
}

watch(
  () => [props.kbdCursorIdx, props.focused] as const,
  async ([idx, isFocused]) => {
    if (!isFocused) return;
    await nextTick();
    const el = listEl.value?.querySelector(`[data-st-idx="${idx}"]`) as HTMLElement | null;
    el?.scrollIntoView({ block: "nearest" });
  }
);
</script>

<template>
  <aside
    class="panel pane outline anim-l"
    data-pane="outline"
    :data-focused="focused ? 'true' : 'false'"
    aria-label="Steps"
    @mousedown="emit('focus')"
  >
    <div class="pane-head">
      <span class="pane-title">Steps</span>
      <button type="button" class="icon-sm" aria-label="Hide steps" title="Hide steps" @click="emit('hide')">
        <AppIcon name="sidebar" :size="15" />
      </button>
    </div>

    <div ref="listEl" class="scroll" style="padding: 8px">
      <button
        v-for="(st, idx) in steps"
        :key="st.id"
        :data-st-idx="idx"
        type="button"
        class="outline-item"
        :class="{
          cur: idx === currentIdx,
          'kbd-sel': focused && idx === kbdCursorIdx,
        }"
        :aria-current="idx === currentIdx ? 'step' : 'false'"
        @click="emit('select', idx)"
      >
        <span class="o-badge" :class="{ done: completedIds.has(st.id) }">
          <AppIcon v-if="completedIds.has(st.id)" name="check" :size="12" class="tick" />
          <template v-else>{{ idx + 1 }}</template>
        </span>
        <span style="display: flex; flex-direction: column; gap: 2px; min-width: 0">
          <span>{{ st.title }}</span>
          <span v-if="settings.state.showMinutes" class="label">{{ st.minutes }} min</span>
          <span v-if="stepTags(st).length" class="o-tags">
            <span v-for="t in stepTags(st)" :key="t.text" :class="t.cls">{{ t.text }}</span>
          </span>
        </span>
      </button>
    </div>

    <div style="padding: 12px; border-top: 1px solid var(--line)">
      <div style="display: flex; justify-content: space-between; font-size: 0.8em; margin-bottom: 6px">
        <span class="label">Progress</span>
        <span class="mono">{{ completionPct }}%</span>
      </div>
      <div class="bar"><span :style="{ width: `${completionPct}%` }" /></div>
    </div>
  </aside>
</template>
