<script setup lang="ts">
import { onMounted, onUnmounted, ref, watch } from "vue";
import { useSettingsStore } from "@/features/settings/store";
import ThemeStrips from "@/features/settings/ThemeStrips.vue";
import { useVimStore } from "@/features/vim/store";

const settings = useSettingsStore();
const open = ref(false);
const pickClosing = ref(false);
const rootEl = ref<HTMLElement | null>(null);
const vim = useVimStore();

watch(open, (isOpen) => {
  if (isOpen) pickClosing.value = false;
});

function closeFromPick() {
  pickClosing.value = true;
  open.value = false;
}

/** The editor lives in Settings; the menu opens it there. */
function openEditor(what: string) {
  open.value = false;
  settings.editorRequest = what;
  vim.settingsOpen = true;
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

    <Transition name="tp-pop" :css="!pickClosing">
      <div v-if="open" class="tp-menu" role="dialog" aria-label="Theme packs">
        <div class="tp-menu-head">
          <span>Theme pack</span>
          <span class="mono tp-count">{{ settings.allPacks.length }}</span>
        </div>
        <ThemeStrips
          :height="172"
          @picked="closeFromPick"
          @create="openEditor('new')"
          @edit="(id) => openEditor(id)"
        />
      </div>
    </Transition>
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
  width: min(460px, calc(100vw - 24px));
  position: absolute;
  top: calc(100% + 8px);
  right: 0;
  background: var(--panel);
  border: 1px solid var(--line-2);
  border-radius: var(--r);
  box-shadow: var(--shadow);
  padding: 10px 12px 12px;
  z-index: 60;
  transform-origin: top right;
}

.tp-menu-head {
  display: flex;
  align-items: center;
  justify-content: space-between;
  padding-bottom: 8px;
  margin-bottom: 8px;
  font-size: 0.84em;
  font-weight: 500;
  color: var(--fg-2);
  border-bottom: 1px solid var(--line);
}

.tp-count {
  color: var(--fg-3);
  font-size: 0.9em;
}

.tp-pop-enter-active { transition: transform 0.32s var(--spring), opacity 0.18s var(--ease); }
.tp-pop-leave-active { transition: transform 0.16s var(--ease), opacity 0.14s var(--ease); }
.tp-pop-enter-from,
.tp-pop-leave-to { transform: translateY(-4px) scale(0.94); opacity: 0; }
</style>
