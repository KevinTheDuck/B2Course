<script setup lang="ts">
import { computed } from "vue";
import { useToastStore } from "@/shared/toast";

const toast = useToastStore();

const toneColor = computed(() => {
  switch (toast.tone) {
    case "ok":
      return "var(--ok)";
    case "err":
      return "var(--err)";
    case "warn":
      return "var(--warn)";
    default:
      return "var(--info)";
  }
});
</script>

<template>
  <Transition leave-active-class="leave-toast">
  <div v-if="toast.visible" class="toast" role="status">
    <span class="dot" :style="{ background: toneColor }" />
    <span>{{ toast.message }}</span>
  </div>
  </Transition>
</template>
