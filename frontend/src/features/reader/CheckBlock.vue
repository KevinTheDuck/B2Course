<script setup lang="ts">
import { computed, ref } from "vue";
import type { CheckBlock as CheckBlockData } from "@b2course/api-client";
import AppIcon from "@/shared/components/AppIcon.vue";
import { highlightCodeBlockHtml } from "@/shared/markdown";
import { useCoursesStore } from "@/features/courses/store";
import { useToastStore } from "@/shared/toast";

const props = defineProps<{
  check: CheckBlockData;
}>();

const courses = useCoursesStore();
const toast = useToastStore();

const LETTERS = ["A", "B", "C", "D", "E", "F"];
const selectedIdx = ref<number | null>(null);
const answerText = ref("");
const submitting = ref(false);
const result = ref<{ passed: boolean; explanation: string } | null>(null);

const persistedPassed = computed(() => courses.passedCheckIds.get(props.check.id));
const isSolved = computed(() => result.value?.passed === true || persistedPassed.value === true);
const isMcq = computed(() => (props.check.options?.length ?? 0) > 0);
const highlightedCode = computed(() =>
  props.check.code ? highlightCodeBlockHtml(props.check.code, props.check.language || courses.currentCourse?.language || "text") : ""
);

async function pickOption(idx: number) {
  selectedIdx.value = idx;
  submitting.value = true;
  try {
    const res = await courses.submitCheck(props.check.id, { selected_index: idx });
    result.value = { passed: res.passed, explanation: res.explanation };
  } catch (err) {
    toast.show(`Check failed: ${(err as Error).message}`, "err");
  } finally {
    submitting.value = false;
  }
}

async function submitText() {
  if (!answerText.value.trim()) return;
  submitting.value = true;
  try {
    const res = await courses.submitCheck(props.check.id, { answer_text: answerText.value });
    result.value = { passed: res.passed, explanation: res.explanation };
  } catch (err) {
    toast.show(`Check failed: ${(err as Error).message}`, "err");
  } finally {
    submitting.value = false;
  }
}

function retry() {
  selectedIdx.value = null;
  result.value = null;
}
</script>

<template>
  <div class="block">
    <div class="block-head">
      <span>Check</span>
      <span class="chip mono">{{ check.check_kind }}</span>
      <span class="grow" />
      <span v-if="isSolved" class="chip ok pop">
        <AppIcon name="check" :size="12" class="tick" />
        Passed
      </span>
    </div>

    <p class="q">{{ check.prompt }}</p>

    <div v-if="check.code" class="codeblock">
      <pre><code v-html="highlightedCode" /></pre>
    </div>

    <!-- Option choices (concept-mcq / spot-bug) -->
    <div v-if="isMcq" class="opts">
      <button
        v-for="(opt, idx) in check.options"
        :key="idx"
        type="button"
        class="opt"
        :disabled="submitting"
        :aria-pressed="selectedIdx === idx ? 'true' : 'false'"
        :class="{
          right: result && result.passed && selectedIdx === idx,
          wrong: result && !result.passed && selectedIdx === idx,
          dim: result && selectedIdx !== idx,
        }"
        @click="pickOption(idx)"
      >
        <span class="opt-key">{{ LETTERS[idx] || idx + 1 }}</span>
        <span>{{ opt }}</span>
      </button>
    </div>

    <!-- Free-text predict-output check -->
    <div v-else style="display: flex; gap: 8px; flex-wrap: wrap">
      <input
        v-model="answerText"
        class="input mono"
        style="flex: 1 1 220px"
        placeholder="Type predicted output..."
        aria-label="Predicted output"
        @keydown.enter="submitText"
      />
      <button type="button" class="btn btn-primary" :disabled="submitting || !answerText.trim()" @click="submitText">
        <span v-if="submitting" class="spinner" />
        Check
      </button>
    </div>

    <div v-if="result" class="result" :class="result.passed ? 'ok' : 'err'">
      <div style="flex: 1">
        <strong>{{ result.passed ? "Correct" : "Not quite" }}</strong>
        <span class="muted">{{ result.explanation }}</span>
      </div>
      <button type="button" class="btn btn-ghost sm" @click="retry">Retry</button>
    </div>
  </div>
</template>
