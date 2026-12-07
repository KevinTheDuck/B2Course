<script setup lang="ts">
import { computed } from "vue";
import { useSettingsStore } from "@/features/settings/store";
import { useVimStore } from "./store";

const settings = useSettingsStore();
const vim = useVimStore();

const items = computed(() => {
  if (vim.pending === "win") {
    return [
      { k: "h", label: "Focus pane left" },
      { k: "l", label: "Focus pane right" },
      { k: "j", label: "Focus pane below" },
      { k: "k", label: "Focus pane above" },
      { k: "w", label: "Cycle panes" },
    ];
  }
  if (vim.pending === "g") {
    return [
      { k: "l / 1", label: "Library" },
      { k: "c / 2", label: "Course Overview" },
      { k: "s / 3", label: "Studio" },
      { k: "p / 4", label: "Plugins" },
      { k: "a / 5", label: "Pipeline" },
      { k: "t / T", label: "Next / Prev page" },
      { k: "g", label: "Scroll to top" },
      { k: ",", label: "Settings" },
    ];
  }
  if (vim.pending === "leader") {
    return [
      { k: "e", label: "Focus / toggle files" },
      { k: "f", label: "Jump to palette" },
      { k: "r", label: "Run workspace" },
      { k: "t", label: "Test workspace" },
      { k: "h", label: "Next hint" },
      { k: "m", label: "Focus / Full view" },
      { k: "c", label: "Mark step complete" },
      { k: "o", label: "Toggle output" },
      { k: "z", label: "Maximize code" },
      { k: "b", label: "Toggle steps rail" },
      { k: "n", label: "Toggle notes" },
      { k: "w", label: "Window move…" },
    ];
  }
  return [];
});
</script>

<template>
  <Transition leave-active-class="leave-sheet">
  <div v-if="settings.state.vim && vim.pending" class="panel whichkey" role="status">
    <div
      style="
        font-size: 0.76em;
        color: var(--fg-3);
        text-transform: uppercase;
        letter-spacing: 0.06em;
        margin-bottom: 6px;
      "
    >
      {{ vim.pending === "win" ? "Window (Ctrl-w)" : vim.pending === "g" ? "Go to (g)" : `Leader (${settings.leaderLabel})` }}
    </div>
    <div v-for="item in items" :key="item.k" class="wk-row">
      <span class="kbd">{{ item.k }}</span>
      <span>{{ item.label }}</span>
    </div>
  </div>
  </Transition>
</template>
