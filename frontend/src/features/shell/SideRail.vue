<script setup lang="ts">
import { computed } from "vue";
import AppIcon, { type IconName } from "@/shared/components/AppIcon.vue";
import { useSettingsStore } from "@/features/settings/store";
import { useVimStore } from "@/features/vim/store";

export interface RailItem {
  id: string;
  label: string;
  icon: IconName;
  to: string;
  badge?: number;
}

const props = defineProps<{ items: RailItem[]; current: string; open: boolean }>();
const emit = defineEmits<{ (e: "navigate", to: string): void; (e: "toggle"): void }>();

const settings = useSettingsStore();
const vim = useVimStore();

/** Button height + gap; keep in step with .rail-btn / .rail-nav in layout.css. */
const STEP = 48;
const activeIdx = computed(() => props.items.findIndex((i) => i.id === props.current));
</script>

<template>
  <div class="rail-shell" :data-open="open ? 'true' : 'false'">
    <aside class="rail" aria-label="Primary" :inert="!open">
      <button type="button" class="rail-logo rail-stag" style="--i: 0" aria-label="Library" @click="emit('navigate', '/')">
        <AppIcon name="logo" :size="26" />
      </button>
      <span class="rail-sep rail-stag" style="--i: 1" aria-hidden="true" />

      <nav class="rail-nav">
        <span
          class="rail-ind"
          :class="{ gone: activeIdx < 0 }"
          :style="{ transform: `translateY(${Math.max(0, activeIdx) * STEP}px)` }"
          aria-hidden="true"
        />
        <button
          v-for="(item, i) in items"
          :key="item.id"
          type="button"
          class="rail-btn rail-stag"
          :class="{ on: item.id === current }"
          :style="{ '--i': i + 2 }"
          :aria-label="item.label"
          :aria-current="item.id === current ? 'page' : undefined"
          @click="emit('navigate', item.to)"
        >
          <AppIcon :name="item.icon" :size="19" />
          <Transition name="badge-pop">
            <span v-if="item.badge" class="rail-badge" :aria-label="`${item.badge} open`">
              {{ item.badge > 99 ? "99+" : item.badge }}
            </span>
          </Transition>
          <span class="rail-tip" role="tooltip">{{ item.label }}</span>
        </button>
      </nav>

      <div class="rail-foot">
        <button
          type="button"
          class="rail-btn sm rail-stag"
          :style="{ '--i': items.length + 2 }"
          :aria-label="settings.state.hideHeaders ? 'Exit focus mode' : 'Focus mode'"
          @click="settings.state.hideHeaders = !settings.state.hideHeaders"
        >
          <AppIcon name="eyeOff" :size="17" />
          <span class="rail-tip" role="tooltip">
            {{ settings.state.hideHeaders ? "Exit focus mode" : "Focus mode" }} <span class="kbd">Ctrl+Shift+H</span>
          </span>
        </button>
        <button
          type="button"
          class="rail-btn sm theme-btn rail-stag"
          :style="{ '--i': items.length + 3 }"
          aria-label="Toggle theme"
          @click="(e) => settings.toggleThemeWithTransition(e)"
        >
          <span class="ti ti-sun"><AppIcon name="sun" :size="17" /></span>
          <span class="ti ti-moon"><AppIcon name="moon" :size="17" /></span>
          <span class="rail-tip" role="tooltip">{{ settings.resolvedTheme === "dark" ? "Light theme" : "Dark theme" }}</span>
        </button>
        <button
          type="button"
          class="rail-btn sm gear rail-stag"
          :style="{ '--i': items.length + 4 }"
          aria-label="Settings"
          @click="vim.settingsOpen = true"
        >
          <AppIcon name="gear" :size="17" />
          <span class="rail-tip" role="tooltip">Settings</span>
        </button>
        <span class="rail-sep rail-stag" :style="{ '--i': items.length + 5 }" aria-hidden="true" />
        <button
          type="button"
          class="rail-btn sm rail-stag"
          :style="{ '--i': items.length + 6 }"
          aria-label="Hide sidebar"
          @click="emit('toggle')"
        >
          <AppIcon name="panelClose" :size="17" />
          <span class="rail-tip" role="tooltip">Hide sidebar <span class="kbd">Ctrl+\</span></span>
        </button>
      </div>
    </aside>
  </div>
</template>
