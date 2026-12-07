<script setup lang="ts">
import { computed } from "vue";
import type { ThemePackMeta } from "@/features/settings/themePacks";

/** A tiny app window drawn in a pack's colors for one mode: sidebar, card, text and accent. */
const props = defineProps<{ pack: ThemePackMeta; mode: "dark" | "light" }>();

/** Studio Mono has no variant in themePacks.ts: it is the base palette in tokens.css. */
const BASE = {
  dark: { bg: "#0d0d0d", surface: "#1b1b1b", panel: "#151515", text: "#f2f2f2", muted: "#8e8e8e", accent: "#ffffff", border: "rgba(255, 255, 255, 0.13)" },
  light: { bg: "#f2f2f0", surface: "#ffffff", panel: "#e6e6e3", text: "#0d0d0d", muted: "#696969", accent: "#0d0d0d", border: "rgba(0, 0, 0, 0.15)" },
};

const c = computed(() => props.pack[props.mode]?.pluginTokens ?? BASE[props.mode]);
</script>

<template>
  <svg class="tmw" viewBox="0 0 96 60" role="img" :aria-label="`${pack.name}, ${mode} mode`">
    <rect width="96" height="60" :style="{ fill: c.bg }" />
    <rect x="5" y="5" width="13" height="50" rx="3" :style="{ fill: c.panel }" />
    <circle cx="11.5" cy="12" r="2.4" :style="{ fill: c.accent }" />
    <rect x="9" y="20" width="5" height="1.6" rx="0.8" :style="{ fill: c.muted }" />
    <rect x="9" y="25" width="5" height="1.6" rx="0.8" :style="{ fill: c.muted }" />
    <g class="tmw-card">
      <rect x="24" y="9" width="66" height="42" rx="4" :style="{ fill: c.surface, stroke: c.border }" stroke-width="0.8" />
      <rect x="30" y="16" width="30" height="3.4" rx="1.7" :style="{ fill: c.text }" />
      <rect x="30" y="24" width="52" height="2.2" rx="1.1" :style="{ fill: c.muted }" />
      <rect x="30" y="29.5" width="44" height="2.2" rx="1.1" :style="{ fill: c.muted }" />
      <rect x="30" y="35" width="36" height="2.2" rx="1.1" :style="{ fill: c.muted }" />
      <rect x="30" y="41" width="18" height="5" rx="2.5" :style="{ fill: c.accent }" />
    </g>
  </svg>
</template>

<style scoped>
.tmw { display: block; width: 100%; height: auto; border-radius: var(--r-sm); box-shadow: 0 0 0 1px var(--line-2); }
.tmw rect,
.tmw circle { transition: fill 0.35s var(--ease), stroke 0.35s var(--ease); }
</style>
