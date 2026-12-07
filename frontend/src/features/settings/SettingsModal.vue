<script setup lang="ts">
import { computed, ref } from "vue";
import AppIcon from "@/shared/components/AppIcon.vue";
import SegmentedControl from "@/shared/components/SegmentedControl.vue";
import AppSelect from "@/shared/components/AppSelect.vue";
import { useToastStore } from "@/shared/toast";
import {
  useSettingsStore,
  type AccentName,
  type CodeFont,
  type UiFont,
} from "@/features/settings/store";
import { THEME_PACKS } from "@/features/settings/themePacks";
import { usePluginsStore } from "@/features/plugins/store";

const props = defineProps<{ open: boolean }>();
const emit = defineEmits<{ (e: "close"): void }>();

const settings = useSettingsStore();
const toast = useToastStore();
const pluginsStore = usePluginsStore();

/** Every profile any installed runner plugin offers (profiles are plugin-defined, not built in). */
const knownProfiles = computed(() => {
  const set = new Set<string>();
  for (const p of pluginsStore.plugins) for (const prof of p.runner?.profiles ?? []) set.add(prof);
  if (settings.state.defaultProfile) set.add(settings.state.defaultProfile);
  return [...set];
});

type CategoryId = "appearance" | "editor" | "vim" | "reader" | "runner";
const activeCat = ref<CategoryId>("appearance");
const viewMode = ref<"ui" | "json">("ui");
const query = ref("");

const categories: Array<{ id: CategoryId; label: string; keys: string }> = [
  {
    id: "appearance",
    label: "Appearance",
    keys: "theme pack palette moon haze moss light cedar smoke snow country fuji morning lantern dusk shrine gate red horizon accent font size density corner radius dot grid motion",
  },
  { id: "editor", label: "Editor", keys: "font size tab cursor relative line numbers soft wrap" },
  { id: "vim", label: "Vim", keys: "vim motion modal leader keymap navigation" },
  { id: "reader", label: "Reader", keys: "focus full view estimated minutes auto workspace diagram why" },
  { id: "runner", label: "Runner", keys: "default preferred profile test on save api base url" },
];

const accents: Array<{ id: AccentName; label: string; color: string }> = [
  { id: "mono", label: "Mono", color: "#8E8E8E" },
  { id: "sky", label: "Sky", color: "#6DB5FF" },
  { id: "lemon", label: "Lemon", color: "#FEFA3D" },
  { id: "rose", label: "Rose", color: "#FF5DE7" },
  { id: "mint", label: "Mint", color: "#5BE38A" },
];

const uiFonts: Array<{ id: UiFont; label: string; ff: string }> = [
  { id: "outfit", label: "Outfit", ff: "'Outfit', sans-serif" },
  { id: "inter", label: "Inter", ff: "'Inter', sans-serif" },
  { id: "grotesk", label: "Space Grotesk", ff: "'Space Grotesk', sans-serif" },
  { id: "system", label: "System", ff: "system-ui, sans-serif" },
];

const codeFonts: Array<{ id: CodeFont; label: string; ff: string }> = [
  { id: "jetbrains", label: "JetBrains Mono", ff: "'JetBrains Mono', monospace" },
  { id: "plex", label: "IBM Plex Mono", ff: "'IBM Plex Mono', monospace" },
  { id: "fira", label: "Fira Code", ff: "'Fira Code', monospace" },
];

const keymapRows = computed(() => {
  const L = settings.leaderLabel;
  return [
    { keys: ["g 1..5", "gt / gT"], label: "Jump between pages (gl Library, gc Course, gs Studio, gp Plugins, ga Pipeline)" },
    { keys: ["Ctrl+w", "h / j / k / l"], label: "Move focus between Studio panes (works inside CodeMirror too)" },
    { keys: [L, "e"], label: "Open & focus File Tree (press again when focused to close)" },
    { keys: ["j / k", "Enter"], label: "Move selection in File Tree, Steps rail, Lists, Output & scroll Reader" },
    { keys: ["a / A / r / d"], label: "New file / New folder / Rename / Delete inside focused File Tree" },
    { keys: ["H / L"], label: "Previous / next lesson step" },
    { keys: [L, "r"], label: "Run workspace" },
    { keys: [L, "t"], label: "Test workspace" },
    { keys: [L, "h"], label: "Unlock next hint" },
    { keys: [L, "m"], label: "Toggle Focus / Full reader view" },
    { keys: [L, "c"], label: "Toggle current step complete" },
    { keys: [L, "o"], label: "Toggle output panel" },
    { keys: [L, "z"], label: "Maximize / restore code workspace" },
    { keys: [L, "f / Ctrl+K"], label: "Open Jump-To search palette" },
    { keys: [":"], label: "Open Ex command bar (:w, :test, :run, :next, :lib, :q)" },
  ];
});

const qNorm = computed(() => query.value.trim().toLowerCase());
const showCat = (cat: CategoryId, ...keywords: string[]) => {
  if (qNorm.value) {
    return `${cat} ${keywords.join(" ")}`.toLowerCase().includes(qNorm.value);
  }
  return activeCat.value === cat;
};

const jsonString = computed(() => JSON.stringify(settings.toConfigJson(), null, 2));

async function copyJson() {
  try {
    await navigator.clipboard.writeText(jsonString.value);
    toast.show("Settings JSON copied", "ok");
  } catch {
    toast.show("Could not copy to clipboard", "err");
  }
}
</script>

<template>
  <div v-if="open" class="scrim" style="padding-top: 5vh" @mousedown.self="emit('close')">
    <div class="sheet settings" role="dialog" aria-label="Settings">
      <div
        style="
          display: flex;
          align-items: center;
          gap: 12px;
          padding: 12px 14px 12px 18px;
          border-bottom: 1px solid var(--line);
          flex-wrap: wrap;
        "
      >
        <span class="pane-title" style="font-size: 1em; font-weight: 500">Settings</span>
        <div style="flex: 1 1 220px; max-width: 340px; position: relative">
          <input
            v-model="query"
            class="input"
            placeholder="Search settings..."
            aria-label="Search settings"
            style="padding-left: 34px"
          />
          <AppIcon
            name="search"
            :size="15"
            style="position: absolute; left: 11px; top: 50%; margin-top: -7.5px; color: var(--fg-3)"
          />
        </div>
        <span style="flex: 1" />
        <SegmentedControl
          v-model="viewMode"
          :options="[
            { value: 'ui', label: 'UI' },
            { value: 'json', label: 'JSON' },
          ]"
          aria-label="Settings view"
        />
        <button type="button" class="icon-sm" aria-label="Close settings" @click="emit('close')">
          <AppIcon name="close" :size="16" />
        </button>
      </div>

      <div class="set-wrap">
        <nav class="set-nav" aria-label="Settings sections">
          <button
            v-for="cat in categories"
            :key="cat.id"
            type="button"
            :class="{ on: activeCat === cat.id && !qNorm }"
            @click="
              activeCat = cat.id;
              query = '';
            "
          >
            {{ cat.label }}
          </button>
          <span style="flex: 1" />
          <button type="button" style="color: var(--fg-3)" @click="settings.resetDefaults()">
            Reset to defaults
          </button>
        </nav>

        <div class="set-main">
          <template v-if="viewMode === 'ui'">
            <!-- APPEARANCE -->
            <template
              v-if="
                showCat(
                  'appearance',
                  'theme pack palette moon haze moss light cedar smoke snow country fuji morning lantern dusk shrine gate red horizon accent font size density radius grid motion'
                )
              "
            >
              <h3 class="set-h">Appearance</h3>
              <div class="set-row">
                <div class="set-text">
                  <div class="set-label">Mode</div>
                  <div class="set-desc">Dark, light, or OS preference</div>
                </div>
                <div class="set-ctl">
                  <SegmentedControl
                    v-model="settings.state.theme"
                    :options="[
                      { value: 'dark', label: 'Dark' },
                      { value: 'light', label: 'Light' },
                      { value: 'system', label: 'System' },
                    ]"
                    aria-label="Theme"
                  />
                </div>
              </div>

              <div class="set-row set-row-stack">
                <div class="set-text">
                  <div class="set-label">Theme Pack</div>
                  <div class="set-desc">Palette, syntax, diagrams &amp; canvas texture</div>
                </div>
                <div class="pack-grid" role="radiogroup" aria-label="Theme Packs">
                  <button
                    v-for="pack in THEME_PACKS"
                    :key="pack.id"
                    type="button"
                    role="radio"
                    class="pack-card"
                    :class="{ active: settings.state.themePack === pack.id }"
                    :aria-checked="settings.state.themePack === pack.id ? 'true' : 'false'"
                    @click="(ev) => settings.setThemePackWithTransition(pack.id, ev)"
                  >
                    <div class="pack-strip" aria-hidden="true">
                      <span
                        v-for="(hex, idx) in pack.stops"
                        :key="idx"
                        class="pack-stop"
                        :style="{ background: hex }"
                      />
                    </div>
                    <div class="pack-meta">
                      <span class="pack-title">{{ pack.name }}</span>
                      <span class="pack-sub">
                        <span class="mono">{{ pack.effect }}</span>
                      </span>
                    </div>
                  </button>
                </div>
              </div>

              <div class="set-row">
                <div class="set-text">
                  <div class="set-label">Accent</div>
                  <div class="set-desc">Highlight color for buttons, active pane borders & progress</div>
                </div>
                <div class="set-ctl">
                  <button
                    v-for="ac in accents"
                    :key="ac.id"
                    type="button"
                    class="swatch"
                    :style="{ background: ac.color }"
                    :aria-label="ac.label"
                    :aria-pressed="settings.state.accent === ac.id ? 'true' : 'false'"
                    :title="ac.label"
                    @click="settings.state.accent = ac.id"
                  />
                </div>
              </div>

              <div class="set-row">
                <div class="set-text">
                  <div class="set-label">Interface font</div>
                </div>
                <div class="set-ctl">
                  <button
                    v-for="f in uiFonts"
                    :key="f.id"
                    type="button"
                    class="font-opt"
                    :style="{ fontFamily: f.ff }"
                    :aria-pressed="settings.state.uiFont === f.id ? 'true' : 'false'"
                    @click="settings.state.uiFont = f.id"
                  >
                    {{ f.label }}
                  </button>
                </div>
              </div>

              <div class="set-row">
                <div class="set-text">
                  <div class="set-label">Interface font size</div>
                </div>
                <div class="set-ctl">
                  <div class="stepper">
                    <button
                      type="button"
                      aria-label="Decrease UI size"
                      @click="settings.state.uiSize = Math.max(12, settings.state.uiSize - 1)"
                    >
                      −
                    </button>
                    <span class="mono">{{ settings.state.uiSize }}px</span>
                    <button
                      type="button"
                      aria-label="Increase UI size"
                      @click="settings.state.uiSize = Math.min(17, settings.state.uiSize + 1)"
                    >
                      +
                    </button>
                  </div>
                </div>
              </div>

              <div class="set-row">
                <div class="set-text"><div class="set-label">Density</div></div>
                <div class="set-ctl">
                  <SegmentedControl
                    v-model="settings.state.density"
                    :options="[
                      { value: 'compact', label: 'Compact' },
                      { value: 'comfortable', label: 'Default' },
                      { value: 'spacious', label: 'Spacious' },
                    ]"
                    aria-label="Density"
                  />
                </div>
              </div>

              <div class="set-row">
                <div class="set-text"><div class="set-label">Corner radius</div></div>
                <div class="set-ctl">
                  <SegmentedControl
                    v-model="settings.state.radius"
                    :options="[
                      { value: 'sharp', label: 'Sharp' },
                      { value: 'soft', label: 'Soft' },
                      { value: 'round', label: 'Round' },
                    ]"
                    aria-label="Corner radius"
                  />
                </div>
              </div>

              <div class="set-row">
                <div class="set-text"><div class="set-label">Background dot grid</div></div>
                <div class="set-ctl">
                  <button
                    type="button"
                    class="sw"
                    role="switch"
                    aria-label="Background dot grid"
                    :aria-checked="settings.state.grid ? 'true' : 'false'"
                    @click="settings.state.grid = !settings.state.grid"
                  />
                </div>
              </div>

              <div class="set-row">
                <div class="set-text">
                  <div class="set-label">Sidebar</div>
                  <div class="set-desc">Navigation rail on the left (Ctrl+\)</div>
                </div>
                <div class="set-ctl">
                  <button
                    type="button"
                    class="sw"
                    role="switch"
                    aria-label="Show sidebar"
                    :aria-checked="settings.state.sidebar ? 'true' : 'false'"
                    @click="settings.state.sidebar = !settings.state.sidebar"
                  />
                </div>
              </div>

              <div class="set-row">
                <div class="set-text">
                  <div class="set-label">Focus mode</div>
                  <div class="set-desc">Hide the headers and sidebar (Ctrl+Shift+H)</div>
                </div>
                <div class="set-ctl">
                  <button
                    type="button"
                    class="sw"
                    role="switch"
                    aria-label="Focus mode"
                    :aria-checked="settings.state.hideHeaders ? 'true' : 'false'"
                    @click="settings.state.hideHeaders = !settings.state.hideHeaders"
                  />
                </div>
              </div>

              <div class="set-row">
                <div class="set-text"><div class="set-label">Motion</div></div>
                <div class="set-ctl">
                  <SegmentedControl
                    v-model="settings.state.motion"
                    :options="[
                      { value: 'full', label: 'Full' },
                      { value: 'reduced', label: 'Reduced' },
                    ]"
                    aria-label="Motion"
                  />
                </div>
              </div>
            </template>

            <!-- EDITOR -->
            <template v-if="showCat('editor', 'font code size tab cursor relative line numbers soft wrap')">
              <h3 class="set-h">Code Editor (CodeMirror 6)</h3>
              <div class="set-row">
                <div class="set-text"><div class="set-label">Code font</div></div>
                <div class="set-ctl">
                  <button
                    v-for="f in codeFonts"
                    :key="f.id"
                    type="button"
                    class="font-opt"
                    :style="{ fontFamily: f.ff }"
                    :aria-pressed="settings.state.codeFont === f.id ? 'true' : 'false'"
                    @click="settings.state.codeFont = f.id"
                  >
                    {{ f.label }}
                  </button>
                </div>
              </div>

              <div class="set-row">
                <div class="set-text"><div class="set-label">Code font size</div></div>
                <div class="set-ctl">
                  <div class="stepper">
                    <button
                      type="button"
                      aria-label="Decrease code size"
                      @click="settings.state.codeSize = Math.max(11, settings.state.codeSize - 1)"
                    >
                      −
                    </button>
                    <span class="mono">{{ settings.state.codeSize }}px</span>
                    <button
                      type="button"
                      aria-label="Increase code size"
                      @click="settings.state.codeSize = Math.min(16, settings.state.codeSize + 1)"
                    >
                      +
                    </button>
                  </div>
                </div>
              </div>

              <div class="set-row">
                <div class="set-text"><div class="set-label">Tab size</div></div>
                <div class="set-ctl">
                  <SegmentedControl
                    :model-value="String(settings.state.tabSize)"
                    :options="[
                      { value: '2', label: '2 spaces' },
                      { value: '4', label: '4 spaces' },
                    ]"
                    aria-label="Tab size"
                    @update:model-value="(v) => (settings.state.tabSize = v === '4' ? 4 : 2)"
                  />
                </div>
              </div>

              <div class="set-row">
                <div class="set-text"><div class="set-label">Cursor shape</div></div>
                <div class="set-ctl">
                  <SegmentedControl
                    v-model="settings.state.cursorShape"
                    :options="[
                      { value: 'block', label: 'Block' },
                      { value: 'bar', label: 'Bar' },
                    ]"
                    aria-label="Cursor shape"
                  />
                </div>
              </div>

              <div class="set-row">
                <div class="set-text">
                  <div class="set-label">Relative line numbers</div>
                  <div class="set-desc">Show relative distances from cursor line for fast j/k jumps</div>
                </div>
                <div class="set-ctl">
                  <button
                    type="button"
                    class="sw"
                    role="switch"
                    aria-label="Relative line numbers"
                    :aria-checked="settings.state.relNums ? 'true' : 'false'"
                    @click="settings.state.relNums = !settings.state.relNums"
                  />
                </div>
              </div>

              <div class="set-row">
                <div class="set-text"><div class="set-label">Soft wrap</div></div>
                <div class="set-ctl">
                  <button
                    type="button"
                    class="sw"
                    role="switch"
                    aria-label="Soft wrap"
                    :aria-checked="settings.state.wrap ? 'true' : 'false'"
                    @click="settings.state.wrap = !settings.state.wrap"
                  />
                </div>
              </div>
            </template>

            <!-- VIM -->
            <template v-if="showCat('vim', 'vim modal leader keybindings navigation editor')">
              <h3 class="set-h">Vim Motions</h3>
              <div class="set-row">
                <div class="set-text">
                  <div class="set-label">Enable Vim motions</div>
                  <div class="set-desc">
                    Enables seamless Vim across pages, panes, file tree, and CodeMirror. Turn off for standard editing.
                  </div>
                </div>
                <div class="set-ctl">
                  <button
                    type="button"
                    class="sw"
                    role="switch"
                    aria-label="Enable Vim motions"
                    :aria-checked="settings.state.vim ? 'true' : 'false'"
                    @click="settings.state.vim = !settings.state.vim"
                  />
                </div>
              </div>

              <div class="set-row">
                <div class="set-text"><div class="set-label">Leader key</div></div>
                <div class="set-ctl">
                  <SegmentedControl
                    v-model="settings.state.leaderKey"
                    :options="[
                      { value: ' ', label: 'Space' },
                      { value: ',', label: 'Comma (,)' },
                    ]"
                    aria-label="Leader key"
                  />
                </div>
              </div>

              <h3 class="set-h">Keymap Reference</h3>
              <div class="km">
                <template v-for="km in keymapRows" :key="km.label">
                  <div class="k">
                    <span class="keys" style="flex-wrap: wrap">
                      <span v-for="k in km.keys" :key="k" class="kbd">{{ k }}</span>
                    </span>
                  </div>
                  <div class="muted">{{ km.label }}</div>
                </template>
              </div>
            </template>

            <!-- READER -->
            <template v-if="showCat('reader', 'focus full view minutes workspace diagram why')">
              <h3 class="set-h">Reader</h3>
              <div class="set-row">
                <div class="set-text"><div class="set-label">Default reading view</div></div>
                <div class="set-ctl">
                  <SegmentedControl
                    v-model="settings.state.readerDefault"
                    :options="[
                      { value: 'focus', label: 'Focus' },
                      { value: 'full', label: 'Full chapter' },
                    ]"
                    aria-label="Default reading view"
                  />
                </div>
              </div>

              <div class="set-row">
                <div class="set-text"><div class="set-label">Show estimated minutes</div></div>
                <div class="set-ctl">
                  <button
                    type="button"
                    class="sw"
                    role="switch"
                    aria-label="Show estimated minutes"
                    :aria-checked="settings.state.showMinutes ? 'true' : 'false'"
                    @click="settings.state.showMinutes = !settings.state.showMinutes"
                  />
                </div>
              </div>

              <div class="set-row">
                <div class="set-text"><div class="set-label">Auto-open exercise workspace</div></div>
                <div class="set-ctl">
                  <button
                    type="button"
                    class="sw"
                    role="switch"
                    aria-label="Auto-open exercise workspace"
                    :aria-checked="settings.state.autoOpenWs ? 'true' : 'false'"
                    @click="settings.state.autoOpenWs = !settings.state.autoOpenWs"
                  />
                </div>
              </div>

              <div class="set-row">
                <div class="set-text"><div class="set-label">Show diagram rationale ("Why?")</div></div>
                <div class="set-ctl">
                  <button
                    type="button"
                    class="sw"
                    role="switch"
                    aria-label="Show diagram rationale"
                    :aria-checked="settings.state.diagramReasons ? 'true' : 'false'"
                    @click="settings.state.diagramReasons = !settings.state.diagramReasons"
                  />
                </div>
              </div>
            </template>

            <!-- RUNNER -->
            <template v-if="showCat('runner', 'runner profile modules headers test save api')">
              <h3 class="set-h">Runner & Backend</h3>
              <div class="set-row">
                <div class="set-text">
                  <div class="set-label">Preferred runner profile</div>
                  <div class="set-desc">Used when an exercise supports it; otherwise the course default applies</div>
                </div>
                <div class="set-ctl">
                  <AppSelect
                    v-model="settings.state.defaultProfile"
                    :options="[{ value: '', label: 'Course default' }, ...knownProfiles.map((p) => ({ value: p, label: p }))]"
                    aria-label="Preferred runner profile"
                  />
                </div>
              </div>

              <div class="set-row">
                <div class="set-text"><div class="set-label">Run tests automatically on save (:w / Ctrl+S)</div></div>
                <div class="set-ctl">
                  <button
                    type="button"
                    class="sw"
                    role="switch"
                    aria-label="Run tests on save"
                    :aria-checked="settings.state.testOnSave ? 'true' : 'false'"
                    @click="settings.state.testOnSave = !settings.state.testOnSave"
                  />
                </div>
              </div>

              <div class="set-row">
                <div class="set-text">
                  <div class="set-label">Backend API base URL</div>
                  <div class="set-desc">Leave blank when served directly by `b2course serve`</div>
                </div>
                <div class="set-ctl">
                  <input
                    v-model="settings.state.apiBase"
                    class="input mono"
                    style="width: 240px"
                    placeholder="Same origin (default)"
                    aria-label="API base URL"
                  />
                </div>
              </div>
            </template>
          </template>

          <template v-else>
            <div style="display: flex; justify-content: flex-end; margin-top: 12px">
              <button type="button" class="btn sm" @click="copyJson">
                <AppIcon name="copy" :size="14" /> Copy JSON
              </button>
            </div>
            <pre class="json panel" style="margin-top: 10px">{{ jsonString }}</pre>
          </template>
        </div>
      </div>
    </div>
  </div>
</template>

<style scoped>
.set-row-stack {
  display: block;
}

.set-row-stack .set-text {
  margin-bottom: 10px;
}

.pack-grid {
  display: grid;
  grid-template-columns: repeat(3, minmax(0, 1fr));
  gap: 8px;
  align-items: start;
}

@media (max-width: 640px) {
  .pack-grid {
    grid-template-columns: repeat(2, minmax(0, 1fr));
  }
}

.pack-card {
  display: flex;
  flex-direction: column;
  gap: 6px;
  padding: 8px;
  width: 100%;
  height: auto;
  border-radius: var(--r-md);
  border: 1px solid var(--line);
  background: var(--panel-2);
  color: var(--fg);
  cursor: pointer;
  text-align: left;
  transition: border-color 0.16s, background-color 0.16s, transform 0.14s;
}

.pack-card:hover {
  background: var(--panel-3);
  border-color: var(--line-2);
}

.pack-card.active {
  border-color: var(--accent);
  background: var(--panel-3);
  box-shadow: 0 0 0 1px var(--accent);
}

.pack-strip {
  display: grid;
  grid-template-columns: repeat(5, 1fr);
  height: 18px;
  border-radius: var(--r-xs);
  overflow: hidden;
  border: 1px solid var(--line-2);
}

.pack-stop {
  height: 100%;
}

.pack-meta {
  display: flex;
  flex-direction: column;
  gap: 2px;
}

.pack-title {
  font-size: 0.92em;
  font-weight: 500;
  color: var(--fg);
}

.pack-sub {
  display: flex;
  align-items: center;
  justify-content: space-between;
  font-size: 0.75em;
  color: var(--fg-3);
  text-transform: capitalize;
}
</style>
