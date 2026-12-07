<script setup lang="ts">
import { onMounted, onUnmounted, ref } from "vue";
import { useSettingsStore } from "@/features/settings/store";
import { THEME_PACKS, type ThemePackId } from "@/features/settings/themePacks";

const settings = useSettingsStore();
const open = ref(false);
const rootEl = ref<HTMLElement | null>(null);

function selectPack(id: ThemePackId, ev: MouseEvent) {
  open.value = false;
  settings.setThemePackWithTransition(id, ev);
}

function onDocPointerDown(ev: PointerEvent) {
  if (!open.value) return;
  const target = ev.target as Node | null;
  if (rootEl.value && target && !rootEl.value.contains(target)) {
    open.value = false;
  }
}

function onKeyDown(ev: KeyboardEvent) {
  if (open.value && ev.key === "Escape") {
    ev.preventDefault();
    ev.stopImmediatePropagation();
    open.value = false;
  }
}

onMounted(() => {
  window.addEventListener("pointerdown", onDocPointerDown, true);
  window.addEventListener("keydown", onKeyDown, true);
});

onUnmounted(() => {
  window.removeEventListener("pointerdown", onDocPointerDown, true);
  window.removeEventListener("keydown", onKeyDown, true);
});
</script>

<template>
  <div ref="rootEl" class="tp-wrap">
    <button
      type="button"
      class="btn tp-trigger"
      aria-haspopup="menu"
      :aria-expanded="open ? 'true' : 'false'"
      aria-label="Theme pack"
      title="Theme pack"
      @click="open = !open"
    >
      <span class="tp-pill" aria-hidden="true">
        <span
          v-for="(hex, idx) in settings.activeThemePack.stops.slice(0, 4)"
          :key="idx"
          :style="{ background: hex }"
        />
      </span>
      <span class="hide-sm tp-name">{{ settings.activeThemePack.name }}</span>
      <svg width="11" height="11" viewBox="0 0 12 12" fill="none" aria-hidden="true">
        <path
          d="M3 4.5L6 7.5L9 4.5"
          stroke="currentColor"
          stroke-width="1.5"
          stroke-linecap="round"
          stroke-linejoin="round"
        />
      </svg>
    </button>

    <div v-if="open" class="tp-menu" role="menu" aria-label="Theme packs">
      <div class="tp-menu-head">
        <span>Theme Pack</span>
        <span class="mono tp-count">{{ THEME_PACKS.length }}</span>
      </div>
      <div class="tp-grid">
        <button
          v-for="pack in THEME_PACKS"
          :key="pack.id"
          type="button"
          role="menuitemradio"
          class="tp-item"
          :class="{ active: settings.state.themePack === pack.id }"
          :aria-checked="settings.state.themePack === pack.id ? 'true' : 'false'"
          @click="(ev) => selectPack(pack.id, ev)"
        >
          <span class="tp-bars" aria-hidden="true">
            <span
              v-for="(hex, idx) in pack.stops"
              :key="idx"
              class="tp-bar-stop"
              :style="{ background: hex }"
            />
          </span>
          <span class="tp-info">
            <span class="tp-item-top">
              <span class="tp-item-name">{{ pack.name }}</span>
              <span v-if="settings.state.themePack === pack.id" class="tp-check">Active</span>
            </span>
            <span class="mono tp-effect">{{ pack.effect }}</span>
          </span>
        </button>
      </div>
    </div>
  </div>
</template>

<style scoped>
.tp-wrap {
  position: relative;
}

.tp-trigger {
  gap: 7px;
  max-width: 168px;
}

.tp-pill {
  display: grid;
  grid-template-columns: repeat(4, 1fr);
  width: 18px;
  height: 11px;
  border-radius: var(--r-xs);
  overflow: hidden;
  border: 0;
  box-shadow: inset 0 0 0 1px rgba(0, 0, 0, 0.25);
  flex: none;
}

.tp-pill span {
  height: 100%;
}

.tp-name {
  overflow: hidden;
  text-overflow: ellipsis;
  white-space: nowrap;
  font-size: 0.9em;
}

.tp-menu {
  position: absolute;
  top: calc(100% + 8px);
  right: 0;
  width: min(320px, calc(100vw - 24px));
  background: var(--panel);
  border: 1px solid var(--line-2);
  border-radius: var(--r);
  box-shadow: var(--shadow);
  padding: 9px;
  z-index: 60;
}

.tp-menu-head {
  display: flex;
  align-items: center;
  justify-content: space-between;
  padding: 2px 4px 7px;
  font-size: 0.84em;
  font-weight: 500;
  color: var(--fg-2);
  border-bottom: 1px solid var(--line);
  margin-bottom: 7px;
}

.tp-count {
  color: var(--fg-3);
  font-size: 0.9em;
}

.tp-grid {
  display: grid;
  grid-template-columns: 1fr;
  gap: 4px;
  max-height: min(62vh, 440px);
  overflow-y: auto;
}

.tp-item {
  display: flex;
  align-items: center;
  gap: 9px;
  width: 100%;
  padding: 6px 8px;
  border-radius: var(--r-sm);
  border: 1px solid var(--line);
  background: var(--panel-2);
  color: var(--fg);
  cursor: pointer;
  text-align: left;
  transition: border-color 0.16s, background-color 0.16s;
}

.tp-item:hover {
  background: var(--panel-3);
  border-color: var(--line-2);
}

.tp-item.active {
  border-color: var(--accent);
  background: var(--panel-3);
}

.tp-bars {
  display: grid;
  grid-template-rows: repeat(5, 1fr);
  width: 12px;
  height: 30px;
  border-radius: var(--r-xs);
  overflow: hidden;
  border: 0;
  box-shadow: inset 0 0 0 1px rgba(0, 0, 0, 0.25);
  flex: none;
}

.tp-bar-stop {
  width: 100%;
  height: 100%;
}

.tp-info {
  flex: 1;
  min-width: 0;
  display: flex;
  flex-direction: column;
  gap: 1px;
}

.tp-item-top {
  display: flex;
  align-items: center;
  justify-content: space-between;
  gap: 8px;
}

.tp-item-name {
  font-weight: 500;
  font-size: 0.92em;
  color: var(--fg);
}

.tp-effect {
  font-size: 0.76em;
  color: var(--fg-3);
}

.tp-check {
  font-size: 0.75em;
  font-weight: 600;
  color: var(--accent);
}
</style>
