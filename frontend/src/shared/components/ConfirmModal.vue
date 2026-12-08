<script setup lang="ts">
defineProps<{
  open: boolean;
  title: string;
  message: string;
  confirmLabel?: string;
}>();

const emit = defineEmits<{
  (e: "cancel"): void;
  (e: "confirm"): void;
}>();
</script>

<template>
  <Transition leave-active-class="leave-modal">
  <div v-if="open" class="scrim" @mousedown.self="emit('cancel')">
    <div class="sheet" style="max-width: 400px; padding: 20px" role="alertdialog" :aria-label="title">
      <div style="font-size: 1.05em; font-weight: 500; margin-bottom: 6px">{{ title }}</div>
      <p class="muted" style="margin: 0 0 18px; font-size: 0.93em; line-height: 1.5">{{ message }}</p>
      <div v-if="$slots.default" style="margin: -6px 0 18px">
        <slot />
      </div>
      <div style="display: flex; justify-content: flex-end; gap: 8px">
        <button type="button" class="btn" @click="emit('cancel')">Cancel</button>
        <button type="button" class="btn btn-primary" @click="emit('confirm')">
          {{ confirmLabel || "Confirm" }}
        </button>
      </div>
    </div>
  </div>
  </Transition>
</template>
