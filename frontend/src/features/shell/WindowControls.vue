<script setup lang="ts">
import { onMounted, onUnmounted, ref } from "vue";
import AppIcon from "@/shared/components/AppIcon.vue";
import { desktopWindow as win } from "@/features/shell/desktop";

/** Only in the desktop app, and only where the shell turned off the native title bar
 *  (Windows and Linux; macOS keeps its traffic lights). */
const show = ref(false);
const maximized = ref(false);
let unlisten: (() => void) | null = null;
let gone = false;

onMounted(async () => {
  const w = win;
  if (!w || (await w.isDecorated())) return;
  show.value = true;
  maximized.value = await w.isMaximized();
  const off = await w.onResized(async () => {
    maximized.value = await w.isMaximized();
  });
  if (gone) off();
  else unlisten = off;
});
onUnmounted(() => {
  gone = true;
  unlisten?.();
});
</script>

<template>
  <Transition name="fade">
    <div v-if="win && show" class="win-ctrls">
      <button type="button" class="win-btn" aria-label="Minimize" title="Minimize" @click="win.minimize()">
        <AppIcon name="winMin" :size="16" />
      </button>
      <button
        type="button"
        class="win-btn"
        :aria-label="maximized ? 'Restore' : 'Maximize'"
        :title="maximized ? 'Restore' : 'Maximize'"
        @click="win.toggleMaximize()"
      >
        <AppIcon :name="maximized ? 'winRestore' : 'winMax'" :size="16" />
      </button>
      <button type="button" class="win-btn close" aria-label="Close" title="Close" @click="win.close()">
        <AppIcon name="close" :size="16" />
      </button>
    </div>
  </Transition>
</template>
