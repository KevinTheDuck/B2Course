<script setup lang="ts">
import { computed } from "vue";

export interface SegOption<T extends string = string> {
  value: T;
  label: string;
}

const props = defineProps<{
  options: readonly SegOption[];
  modelValue: string;
  ariaLabel?: string;
}>();

const emit = defineEmits<{
  (e: "update:modelValue", value: string): void;
}>();

const activeIndex = computed(() => {
  const idx = props.options.findIndex((o) => o.value === props.modelValue);
  return Math.max(0, idx);
});
</script>

<template>
  <div class="seg" role="group" :aria-label="ariaLabel">
    <span
      class="seg-thumb"
      :style="{
        width: `calc((100% - 6px) / ${Math.max(1, options.length)})`,
        transform: `translateX(${activeIndex * 100}%)`,
      }"
    />
    <button
      v-for="opt in options"
      :key="opt.value"
      type="button"
      :aria-pressed="opt.value === modelValue ? 'true' : 'false'"
      @click="emit('update:modelValue', opt.value)"
    >
      {{ opt.label }}
    </button>
  </div>
</template>
