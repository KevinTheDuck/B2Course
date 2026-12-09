<script setup lang="ts">
import { computed, ref, watch } from "vue";
import AppIcon from "@/shared/components/AppIcon.vue";
import { useSettingsStore } from "@/features/settings/store";
import type { ThemePackId, ThemePackMeta } from "@/features/settings/themePacks";
import { stripLook, textureOf, toLch } from "@/features/settings/customTheme";

/**
 * Theme packs as textured gradient strips. The active strip (or the one under the pointer) opens
 * to show its color stops, number and texture; the others stay narrow. The last strip creates a
 * custom theme.
 */
const props = withDefaults(defineProps<{ height?: number; canCreate?: boolean; createDisabled?: boolean }>(), {
  height: 188,
  canCreate: true,
  createDisabled: false,
});
const emit = defineEmits<{
  (e: "picked", id: ThemePackId): void;
  (e: "create"): void;
  (e: "edit", id: ThemePackId): void;
  /** The pack under the pointer or focus, else the active one: for a caption shown elsewhere. */
  (e: "shown", pack: ThemePackMeta): void;
}>();

const settings = useSettingsStore();
const hovered = ref<string | null>(null);
const tileEls = ref<HTMLElement[]>([]);

const packs = computed(() => settings.allPacks);
const activeId = computed(() => settings.effectivePackId);
const openId = computed(() => hovered.value ?? activeId.value);
const shown = computed(() => packs.value.find((p) => p.id === openId.value) ?? settings.activeThemePack);
watch(shown, (p) => emit("shown", p), { immediate: true });

const isLight = (hex: string) => toLch(hex)[0] > 0.62;

function strip(pack: ThemePackMeta) {
  return stripLook(pack.stops, textureOf(pack));
}

const view = computed(() => packs.value.map((pack, i) => ({ pack, i, s: strip(pack) })));

function pick(id: ThemePackId, ev?: MouseEvent) {
  if (id !== settings.state.themePack) {
    settings.setThemePackWithTransition(id, ev, () => emit("picked", id));
  } else {
    emit("picked", id);
  }
}

function onKey(ev: KeyboardEvent, idx: number) {
  const n = packs.value.length;
  const step: Record<string, number> = { ArrowRight: 1, ArrowDown: 1, ArrowLeft: -1, ArrowUp: -1 };
  let next = idx;
  if (ev.key in step) next = (idx + step[ev.key] + n) % n;
  else if (ev.key === "Home") next = 0;
  else if (ev.key === "End") next = n - 1;
  else if (ev.key === "Enter" || ev.key === " ") {
    ev.preventDefault();
    pick(packs.value[idx].id);
    return;
  } else return;
  ev.preventDefault();
  pick(packs.value[next].id);
  tileEls.value[next]?.focus();
}

const pad = (n: number) => String(n).padStart(2, "0");
const STOP_AT = ["0%", "25%", "50%", "75%", "100%"];
</script>

<template>
  <div
    class="ts"
    :style="{ height: `${props.height}px` }"
    role="radiogroup"
    aria-label="Theme pack"
    @pointerleave="hovered = null"
  >
    <div
      v-for="{ pack, i, s } in view"
      :key="pack.id"
      :ref="(el) => { if (el) tileEls[i] = el as HTMLElement; }"
      class="ts-strip"
      :class="{ open: openId === pack.id, on: activeId === pack.id }"
      :style="{ '--i': i, background: s.gradient }"
      role="radio"
      :aria-checked="activeId === pack.id ? 'true' : 'false'"
      :aria-label="`${pack.name}, ${pack.effect}`"
      :tabindex="activeId === pack.id ? 0 : -1"
      @pointerenter="hovered = pack.id"
      @focus="hovered = pack.id"
      @blur="hovered = null"
      @click="(ev) => pick(pack.id, ev)"
      @keydown="(ev) => onKey(ev, i)"
    >
      <span class="ts-tex-clip" aria-hidden="true">
        <span
          class="ts-tex"
          :class="{ drifting: s.driftY > 0 }"
          :style="[s.texStyle, s.driftY ? { '--drift-y': `${s.driftY}px`, top: `-${s.driftY}px` } : null]"
        />
        <span class="ts-tex-fade" :style="s.fadeStyle" />
      </span>

      <span class="ts-stops" aria-hidden="true">
        <span v-for="(hex, k) in pack.stops" :key="k" class="ts-stop" :style="{ background: hex, '--k': k }">
          <span class="ts-stop-label mono" :style="{ color: isLight(hex) ? '#141414' : '#ffffff' }">
            {{ STOP_AT[k] }}<br />{{ hex.slice(1).toUpperCase() }}
          </span>
        </span>
      </span>

      <span class="ts-head mono" :style="{ color: s.ink }">
        <span class="ts-num">{{ pad(i + 1) }}<span class="ts-of">/{{ pad(packs.length) }}</span></span>
        <span class="ts-tag">{{ pack.effect }}</span>
      </span>

      <span class="ts-name" :style="{ color: s.ink }">{{ pack.name }}</span>

      <button
        v-if="pack.custom"
        type="button"
        class="ts-edit"
        :style="{ color: s.ink }"
        :aria-label="`Edit ${pack.name}`"
        tabindex="-1"
        @click.stop="emit('edit', pack.id)"
      >
        <AppIcon name="edit" :size="13" />
      </button>
    </div>

    <button
      v-if="canCreate"
      type="button"
      class="ts-new"
      :style="{ '--i': view.length }"
      :disabled="createDisabled"
      aria-label="Create a theme"
      title="Create a theme"
      @click="emit('create')"
    >
      <AppIcon name="plus" :size="16" />
      <span class="ts-new-label">New theme</span>
    </button>
  </div>
</template>

<style scoped>
.ts {
  display: flex;
  gap: 6px;
  width: 100%;
  min-width: 0;
}

.ts-strip {
  position: relative;
  flex: 1 1 0;
  min-width: 24px;
  overflow: clip;
  contain: layout style paint;
  border-radius: var(--r-md);
  box-shadow: inset 0 0 0 1px rgba(255, 255, 255, 0.08), 0 0 0 1px var(--line);
  cursor: pointer;
  outline: none;
  transition: flex-grow 0.55s var(--spring), box-shadow 0.25s var(--ease), transform 0.3s var(--spring);
  animation: ts-in 0.42s var(--ease) backwards;
  animation-delay: calc(var(--i) * 32ms);
}
.ts-strip.open { flex-grow: 5.5; }
.ts-strip:active { transform: scale(0.985); }
.ts-strip.on { box-shadow: inset 0 0 0 1px rgba(255, 255, 255, 0.1), 0 0 0 2px var(--accent); }
.ts-strip:focus-visible { box-shadow: 0 0 0 2px var(--info); }

/* The texture drifts slowly while its strip is open via GPU-composited translate3d, faded into the light end by a static gradient veil. */
.ts-tex-clip {
  position: absolute;
  inset: 0;
  overflow: hidden;
  pointer-events: none;
}
.ts-tex {
  position: absolute;
  inset: 0;
  opacity: 0.5;
  transition: opacity 0.4s var(--ease);
}
.ts-tex-fade {
  position: absolute;
  inset: 0;
  pointer-events: none;
}
.ts-strip.open .ts-tex {
  opacity: 0.9;
}
.ts-strip.open .ts-tex.drifting {
  will-change: transform;
  animation: ts-drift 16s linear infinite;
}

/* Color stops: a column of solid blocks that slides in from the left when the strip opens. */
.ts-stops {
  position: absolute;
  top: 0;
  bottom: 0;
  left: 0;
  width: 54px;
  display: flex;
  flex-direction: column;
  transform: translateX(-101%);
  transition: transform 0.45s var(--spring);
}
.ts-strip.open .ts-stops { transform: none; transition-delay: 0.08s; }
.ts-stop { flex: 1; padding: 4px 5px; }
.ts-stop-label {
  display: block;
  font-size: 7.5px;
  line-height: 1.25;
  letter-spacing: 0.02em;
  opacity: 0;
  transform: translateY(3px);
  transition: opacity 0.25s var(--ease), transform 0.3s var(--ease);
}
.ts-strip.open .ts-stop-label {
  opacity: 0.85;
  transform: none;
  transition-delay: calc(0.18s + var(--k) * 40ms);
}

.ts-head {
  position: absolute;
  top: 7px;
  left: 62px;
  right: 8px;
  display: flex;
  align-items: center;
  justify-content: space-between;
  gap: 6px;
  font-size: 9.5px;
  white-space: nowrap;
  opacity: 0;
  transform: translateY(-4px);
  transition: opacity 0.25s var(--ease), transform 0.3s var(--ease);
}
.ts-strip.open .ts-head { opacity: 1; transform: none; transition-delay: 0.16s; }
.ts-of { opacity: 0.55; }
.ts-tag {
  min-width: 0;
  padding: 1px 6px;
  border: 1px solid currentColor;
  border-radius: var(--r-pill);
  opacity: 0.8;
  overflow: hidden;
  text-overflow: ellipsis;
}

/* The name runs up the strip like a book spine, and scales smoothly with GPU transform instead of font-size reflow. */
.ts-name {
  position: absolute;
  left: 50%;
  bottom: 12px;
  writing-mode: vertical-rl;
  transform-origin: center bottom;
  transform: translate3d(-50%, 0, 0) scale(0.62) rotate(180deg);
  font-size: 21px;
  font-weight: 500;
  white-space: nowrap;
  text-shadow: 0 1px 8px rgba(0, 0, 0, 0.18);
  transition: left 0.5s var(--spring), transform 0.5s var(--spring);
}
.ts-strip.open .ts-name { left: 64px; transform: translate3d(0, 0, 0) scale(1) rotate(180deg); }

.ts-edit {
  position: absolute;
  right: 6px;
  bottom: 6px;
  display: grid;
  place-items: center;
  width: 24px;
  height: 24px;
  border: 1px solid currentColor;
  border-radius: var(--r-sm);
  background: transparent;
  cursor: pointer;
  opacity: 0;
  pointer-events: none;
  transform: scale(0.8);
  transition: opacity 0.2s var(--ease), transform 0.3s var(--spring), background-color 0.15s;
}
.ts-strip.open .ts-edit { opacity: 0.85; pointer-events: auto; transform: none; transition-delay: 0.2s; }
.ts-edit:hover { opacity: 1; background: rgba(127, 127, 127, 0.22); }

.ts-new {
  flex: 0 0 34px;
  display: flex;
  flex-direction: column;
  align-items: center;
  gap: 10px;
  padding: 10px 0;
  border: 1px dashed var(--line-2);
  border-radius: var(--r-md);
  background: transparent;
  color: var(--fg-3);
  font: inherit;
  cursor: pointer;
  transition: flex-basis 0.45s var(--spring), color 0.2s, border-color 0.2s, background-color 0.2s;
  animation: ts-in 0.42s var(--ease) backwards;
  animation-delay: calc(var(--i) * 32ms);
}
.ts-new:disabled { opacity: 0.45; cursor: default; pointer-events: none; }
.ts-new:hover,
.ts-new:focus-visible { flex-basis: 44px; color: var(--fg); border-color: var(--fg-3); background: var(--hover); outline: none; }
.ts-new svg { transition: transform 0.4s var(--spring); }
.ts-new:hover svg { transform: rotate(90deg); }
.ts-new-label {
  writing-mode: vertical-rl;
  transform: rotate(180deg);
  font-size: 0.8em;
  white-space: nowrap;
}

@keyframes ts-in {
  from { opacity: 0; transform: translate3d(0, 10px, 0) scaleY(0.92); }
  to { opacity: 1; transform: none; }
}
@keyframes ts-drift {
  from { transform: translate3d(0, 0, 0); }
  to { transform: translate3d(0, var(--drift-y, 0px), 0); }
}
</style>
