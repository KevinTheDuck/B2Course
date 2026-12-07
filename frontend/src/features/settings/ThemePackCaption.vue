<script setup lang="ts">
import type { ThemePackMeta } from "@/features/settings/themePacks";

/** Name and texture of a theme pack; slides to the next one when it changes. */
defineProps<{ pack: ThemePackMeta }>();
</script>

<template>
  <span class="tpc" aria-live="polite">
    <Transition name="tpc-swap" mode="out-in">
      <span :key="pack.id" class="tpc-in">
        <span class="tpc-name">{{ pack.name }}</span>
        <span class="tpc-effect mono">{{ pack.effect }}</span>
      </span>
    </Transition>
  </span>
</template>

<style scoped>
.tpc {
  display: block;
  height: 1.35em;
  overflow: hidden;
}
.tpc-in {
  display: inline-flex;
  align-items: baseline;
  gap: 8px;
  white-space: nowrap;
}
.tpc-name { color: var(--fg); font-weight: 500; }
.tpc-effect { color: var(--fg-3); font-size: 0.9em; }
.tpc-swap-enter-active,
.tpc-swap-leave-active { transition: transform 0.18s var(--ease), opacity 0.16s var(--ease); }
.tpc-swap-enter-from { transform: translateY(70%); opacity: 0; }
.tpc-swap-leave-to { transform: translateY(-70%); opacity: 0; }
</style>
