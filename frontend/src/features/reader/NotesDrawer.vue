<script setup lang="ts">
import { ref, watch } from "vue";
import AppIcon from "@/shared/components/AppIcon.vue";
import { useCoursesStore } from "@/features/courses/store";
import { useToastStore } from "@/shared/toast";

const props = defineProps<{
  open: boolean;
  stepId: string;
}>();

const emit = defineEmits<{ (e: "close"): void }>();

const courses = useCoursesStore();
const toast = useToastStore();

const noteText = ref("");
const saveState = ref<"idle" | "saving" | "saved">("idle");
let debounceTimer: ReturnType<typeof setTimeout> | null = null;

watch(
  [() => props.stepId, () => courses.noteByStep.get(props.stepId)],
  ([sid]) => {
    noteText.value = courses.noteByStep.get(sid) ?? "";
    saveState.value = noteText.value ? "saved" : "idle";
  },
  { immediate: true }
);

function onInput() {
  saveState.value = "saving";
  if (debounceTimer) clearTimeout(debounceTimer);
  const targetStep = props.stepId;
  const val = noteText.value;
  debounceTimer = setTimeout(async () => {
    try {
      await courses.saveNote(targetStep, val);
      saveState.value = "saved";
    } catch (err) {
      saveState.value = "idle";
      toast.show(`Note save failed: ${(err as Error).message}`, "err");
    }
  }, 550);
}
</script>

<template>
  <Transition leave-active-class="leave-sheet">
  <div v-if="open" class="notes">
    <div style="display: flex; align-items: center; justify-content: space-between; margin-bottom: 8px">
      <span class="pane-title">Step notes (Markdown)</span>
      <div style="display: flex; align-items: center; gap: 10px">
        <span class="label mono">
          {{ saveState === "saving" ? "Saving…" : saveState === "saved" ? "Saved" : "" }}
        </span>
        <button type="button" class="icon-sm" aria-label="Close notes" @click="emit('close')">
          <AppIcon name="close" :size="14" />
        </button>
      </div>
    </div>
    <textarea
      v-model="noteText"
      placeholder="Write personal takeaways or questions for this step..."
      aria-label="Step notes"
      @input="onInput"
    />
  </div>
  </Transition>
</template>
