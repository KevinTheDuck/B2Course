<script setup lang="ts">
import { computed, nextTick, onMounted, onUnmounted, ref, watch } from "vue";
import { useSettingsStore } from "@/features/settings/store";
import { THEME_PACKS, type ThemePackId, type ThemePackMeta } from "@/features/settings/themePacks";
import ThemePackCaption from "@/features/settings/ThemePackCaption.vue";

/**
 * Theme packs as miniature windows: each tile is drawn in the pack's own colors for the current
 * mode, with its canvas texture. A ring slides to the active pack; the caption names the pack
 * under the pointer, or the active one.
 */
const props = withDefaults(defineProps<{ columns?: number; caption?: boolean }>(), {
  columns: 0,
  caption: true,
});
const emit = defineEmits<{
  (e: "picked", id: ThemePackId): void;
  /** The pack under the pointer or focus, else the active one: for a caption shown elsewhere. */
  (e: "shown", pack: ThemePackMeta): void;
}>();

const settings = useSettingsStore();
const hovered = ref<ThemePackId | null>(null);
const gridEl = ref<HTMLElement | null>(null);
const tileEls = ref<HTMLElement[]>([]);
const ring = ref({ x: 0, y: 0, ready: false });

interface Preview {
  bg: string;
  surface: string;
  panel: string;
  text: string;
  muted: string;
  accent: string;
  border: string;
}

/** Studio Mono has no variant in themePacks.ts: it is the base palette in tokens.css. */
const BASE: Record<"dark" | "light", Preview> = {
  dark: {
    bg: "#0d0d0d",
    surface: "#1b1b1b",
    panel: "#151515",
    text: "#f2f2f2",
    muted: "#8e8e8e",
    accent: "#ffffff",
    border: "rgba(255, 255, 255, 0.13)",
  },
  light: {
    bg: "#f2f2f0",
    surface: "#ffffff",
    panel: "#e6e6e3",
    text: "#0d0d0d",
    muted: "#696969",
    accent: "#0d0d0d",
    border: "rgba(0, 0, 0, 0.15)",
  },
};

function preview(pack: ThemePackMeta): Preview {
  const mode = settings.resolvedTheme;
  const t = pack[mode]?.pluginTokens;
  if (!t) return BASE[mode];
  return { bg: t.bg, surface: t.surface, panel: t.panel, text: t.text, muted: t.muted, accent: t.accent, border: t.border };
}

const tiles = computed(() => THEME_PACKS.map((pack) => ({ pack, c: preview(pack) })));
const activeIdx = computed(() => Math.max(0, THEME_PACKS.findIndex((p) => p.id === settings.state.themePack)));
const shown = computed(() => THEME_PACKS.find((p) => p.id === (hovered.value ?? settings.state.themePack)) ?? THEME_PACKS[0]);

function placeRing() {
  const el = tileEls.value[activeIdx.value];
  if (!el) return;
  ring.value = { x: el.offsetLeft, y: el.offsetTop, ready: true };
}

let ro: ResizeObserver | null = null;
onMounted(() => {
  nextTick(placeRing);
  if (gridEl.value && "ResizeObserver" in window) {
    ro = new ResizeObserver(placeRing);
    ro.observe(gridEl.value);
  }
});
onUnmounted(() => ro?.disconnect());
watch(activeIdx, () => nextTick(placeRing));
watch(shown, (p) => emit("shown", p), { immediate: true });

function pick(id: ThemePackId, ev?: MouseEvent) {
  if (id !== settings.state.themePack) settings.setThemePackWithTransition(id, ev);
  emit("picked", id);
}

function onKey(ev: KeyboardEvent, idx: number) {
  const n = THEME_PACKS.length;
  const cols = props.columns || n;
  const step: Record<string, number> = { ArrowRight: 1, ArrowLeft: -1, ArrowDown: cols, ArrowUp: -cols };
  let next = idx;
  if (ev.key in step) next = (idx + step[ev.key] + n) % n;
  else if (ev.key === "Home") next = 0;
  else if (ev.key === "End") next = n - 1;
  else return;
  ev.preventDefault();
  pick(THEME_PACKS[next].id);
  nextTick(() => tileEls.value[next]?.focus());
}

/** Pattern ids must be unique per tile and per mode, as every tile carries its own <defs>. */
const pid = (id: string) => `tpp-${id}-${settings.resolvedTheme}`;
</script>

<template>
  <div class="tpp" :class="{ 'tpp-cols': columns > 0 }">
    <ThemePackCaption v-if="caption" class="tpp-caption" :pack="shown" />

    <div
      ref="gridEl"
      class="tpp-grid"
      role="radiogroup"
      aria-label="Theme pack"
      :style="columns > 0 ? { gridTemplateColumns: `repeat(${columns}, auto)` } : undefined"
      @pointerleave="hovered = null"
    >
      <span
        class="tpp-ring"
        :class="{ ready: ring.ready }"
        :style="{ transform: `translate(${ring.x}px, ${ring.y}px)` }"
        aria-hidden="true"
      />
      <button
        v-for="({ pack, c }, i) in tiles"
        :key="pack.id"
        :ref="(el) => { if (el) tileEls[i] = el as HTMLElement; }"
        type="button"
        role="radio"
        class="tpp-tile"
        :class="{ on: i === activeIdx }"
        :style="{ '--i': i }"
        :aria-checked="i === activeIdx ? 'true' : 'false'"
        :aria-label="`${pack.name}, ${pack.effect}`"
        :tabindex="i === activeIdx ? 0 : -1"
        @pointerenter="hovered = pack.id"
        @focus="hovered = pack.id"
        @blur="hovered = null"
        @click="(ev) => pick(pack.id, ev)"
        @keydown="(ev) => onKey(ev, i)"
      >
        <svg viewBox="0 0 48 32" aria-hidden="true" :style="{ color: c.text }">
          <defs>
            <pattern :id="pid(pack.id)" patternUnits="userSpaceOnUse" width="6" height="6">
              <template v-if="pack.effect === 'dot grid'">
                <circle cx="3" cy="3" r="0.55" fill="currentColor" />
              </template>
              <template v-else-if="pack.effect === 'film grain'">
                <circle cx="1" cy="2" r="0.35" fill="currentColor" />
                <circle cx="4.2" cy="0.8" r="0.3" fill="currentColor" />
                <circle cx="3" cy="4.6" r="0.4" fill="currentColor" />
                <circle cx="5.4" cy="3.4" r="0.25" fill="currentColor" />
              </template>
              <template v-else-if="pack.effect === 'engraving'">
                <path d="M-1 1 L1 -1 M0 6 L6 0 M5 7 L7 5" stroke="currentColor" stroke-width="0.45" />
              </template>
              <template v-else-if="pack.effect === 'flow lines'">
                <path d="M0 3 Q1.5 1.6 3 3 T6 3" fill="none" stroke="currentColor" stroke-width="0.45" />
              </template>
              <template v-else-if="pack.effect === 'ascii'">
                <path d="M1.5 0.6 V2.4 M0.6 1.5 H2.4 M4.5 3.6 V5.4 M3.6 4.5 H5.4" stroke="currentColor" stroke-width="0.4" />
              </template>
              <template v-else-if="pack.effect === 'contour bands'">
                <path d="M0 2 Q3 0.5 6 2 M0 5 Q3 3.5 6 5" fill="none" stroke="currentColor" stroke-width="0.4" />
              </template>
              <template v-else-if="pack.effect === 'braille'">
                <circle cx="1.5" cy="1" r="0.45" fill="currentColor" />
                <circle cx="1.5" cy="3" r="0.45" fill="currentColor" />
                <circle cx="3.2" cy="3" r="0.45" fill="currentColor" />
                <circle cx="3.2" cy="5" r="0.45" fill="currentColor" />
              </template>
              <template v-else-if="pack.effect === 'CRT scanlines'">
                <path d="M0 1 H6 M0 3 H6 M0 5 H6" stroke="currentColor" stroke-width="0.4" />
              </template>
              <template v-else>
                <circle cx="1.5" cy="1.5" r="0.9" fill="currentColor" />
                <circle cx="4.5" cy="4.5" r="0.55" fill="currentColor" />
              </template>
            </pattern>
          </defs>
          <rect class="tpp-bg" width="48" height="32" :style="{ fill: c.bg }" />
          <rect class="tpp-tex" width="48" height="32" :fill="`url(#${pid(pack.id)})`" />
          <rect class="tpp-side" x="3" y="3" width="7" height="26" rx="1.5" :style="{ fill: c.panel }" />
          <g class="tpp-card">
            <rect
              x="13"
              y="6"
              width="31"
              height="21"
              rx="2"
              :style="{ fill: c.surface, stroke: c.border }"
              stroke-width="0.6"
            />
            <rect x="16" y="9.5" width="15" height="2" rx="1" :style="{ fill: c.text }" />
            <rect x="16" y="14" width="24" height="1.4" rx="0.7" :style="{ fill: c.muted }" />
            <rect x="16" y="17.4" width="18" height="1.4" rx="0.7" :style="{ fill: c.muted }" />
            <rect class="tpp-accent" x="16" y="21.5" width="9" height="3" rx="1.5" :style="{ fill: c.accent }" />
          </g>
        </svg>
      </button>
    </div>
  </div>
</template>

<style scoped>
.tpp {
  --tile-w: 44px;
  --tile-h: 30px;
  display: flex;
  flex-direction: column;
  align-items: flex-end;
  gap: 8px;
  min-width: 0;
}
.tpp-cols { align-items: stretch; }

.tpp-caption { font-size: 0.84em; }

.tpp-grid {
  position: relative;
  display: flex;
  flex-wrap: wrap;
  justify-content: flex-end;
  gap: 5px;
}
.tpp-cols .tpp-grid { display: grid; justify-content: start; }

.tpp-tile {
  position: relative;
  z-index: 1;
  width: var(--tile-w);
  height: var(--tile-h);
  padding: 2px;
  border: 0;
  border-radius: var(--r-sm);
  background: transparent;
  cursor: pointer;
  /* Backwards fill only: once the entrance ends, hover transforms apply again. */
  animation: tpp-in 0.42s var(--spring) backwards;
  animation-delay: calc(var(--i) * 28ms);
  transition: transform 0.32s var(--spring);
}
.tpp-tile svg {
  display: block;
  width: 100%;
  height: 100%;
  border-radius: max(2px, calc(var(--r-sm) - 2px));
  box-shadow: 0 0 0 1px var(--line-2);
  transition: box-shadow 0.2s var(--ease);
}
.tpp-tile:hover { transform: translateY(-2px); }
.tpp-tile:active { transform: translateY(0) scale(0.95); }
.tpp-tile:hover svg { box-shadow: 0 0 0 1px var(--fg-3), 0 6px 14px rgba(0, 0, 0, 0.28); }
.tpp-tile.on svg { box-shadow: 0 0 0 1px transparent; }
.tpp-tile:focus-visible { outline: none; }
.tpp-tile:focus-visible svg { box-shadow: 0 0 0 2px var(--info); }

/* Inside the miniature: the window card rises and the accent button stretches on hover. */
.tpp-bg,
.tpp-side,
.tpp-card rect { transition: fill 0.35s var(--ease), stroke 0.35s var(--ease); }
.tpp-tex { opacity: 0.2; transition: opacity 0.25s var(--ease); }
.tpp-card { transition: transform 0.36s var(--spring); }
.tpp-accent { transition: width 0.36s var(--spring), fill 0.35s var(--ease); }
.tpp-tile:hover .tpp-tex,
.tpp-tile.on .tpp-tex { opacity: 0.34; }
.tpp-tile:hover .tpp-card { transform: translateY(-1.2px); }
.tpp-tile:hover .tpp-accent,
.tpp-tile.on .tpp-accent { width: 14px; }

/* The selection ring slides between tiles, like the sidebar highlight. */
.tpp-ring {
  position: absolute;
  top: 0;
  left: 0;
  z-index: 2;
  width: var(--tile-w);
  height: var(--tile-h);
  border-radius: var(--r-sm);
  box-shadow: inset 0 0 0 1.5px var(--accent);
  pointer-events: none;
  opacity: 0;
}
.tpp-ring.ready {
  opacity: 1;
  transition: transform 0.5s var(--spring), opacity 0.2s var(--ease);
}

@keyframes tpp-in {
  from { opacity: 0; transform: translateY(6px) scale(0.92); }
  to { opacity: 1; transform: none; }
}
</style>
