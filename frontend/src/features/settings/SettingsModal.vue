<script setup lang="ts">
import { computed, ref, watch } from "vue";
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
import ThemeStrips from "@/features/settings/ThemeStrips.vue";
import ThemeEditor from "@/features/settings/ThemeEditor.vue";
import ThemePackCaption from "@/features/settings/ThemePackCaption.vue";
import type { ThemePackMeta } from "@/features/settings/themePacks";
import { usePluginsStore } from "@/features/plugins/store";
import { useUpdatesStore } from "@/features/updates/store";
import { useCoursesStore } from "@/features/courses/store";
import type { CourseUpdateStatus } from "@b2course/api-client";

const props = defineProps<{ open: boolean }>();
const emit = defineEmits<{ (e: "close"): void }>();

const settings = useSettingsStore();
const toast = useToastStore();
const pluginsStore = usePluginsStore();
const updates = useUpdatesStore();
const coursesStore = useCoursesStore();

const appLine = computed(() => {
  const a = updates.app;
  if (!a) return updates.checkingApp ? "Checking…" : "Not checked yet";
  if (a.installed) return "Restart B2Course to finish updating.";
  if (a.available) return `Version ${a.latest} is available.`;
  if (a.error) return a.error;
  return "You're up to date.";
});

/** Courses that can be updated online (the ones that can't aren't listed). */
const gitCourses = computed(() => Object.values(updates.courseStatus).filter((s) => s.state !== "no_upstream"));
function courseTitle(id: string): string {
  return coursesStore.courses.find((c) => c.id === id)?.title ?? id;
}
function courseStateText(s: CourseUpdateStatus): string {
  switch (s.state) {
    case "up_to_date":
      return "Up to date";
    case "available":
      return "Update available";
    case "local_changes":
    case "ahead":
    case "diverged":
      return "Changed on this computer";
    case "needs_token":
      return "Private";
    default:
      return "Couldn't check";
  }
}

/** Which private course has its access-token field open, and what's typed in it. */
const tokenFor = ref("");
const tokenValue = ref("");
function openToken(id: string) {
  tokenFor.value = tokenFor.value === id ? "" : id;
  tokenValue.value = "";
}
async function updateWithToken(id: string) {
  const token = tokenValue.value.trim();
  if (!token) return;
  const res = await updates.updateCourse(id, token);
  if (res) {
    tokenFor.value = "";
    tokenValue.value = "";
  }
}

/** Every profile any installed runner plugin offers (profiles are plugin-defined, not built in). */
const knownProfiles = computed(() => {
  const set = new Set<string>();
  for (const p of pluginsStore.plugins) for (const prof of p.runner?.profiles ?? []) set.add(prof);
  if (settings.state.defaultProfile) set.add(settings.state.defaultProfile);
  return [...set];
});

type CategoryId = "appearance" | "editor" | "vim" | "reader" | "runner" | "updates";
const activeCat = ref<CategoryId>("appearance");
const viewMode = ref<"ui" | "json">("ui");
const query = ref("");
/** Theme pack named under "Theme pack": the one under the pointer, else the active one. */
const shownPack = ref<ThemePackMeta | null>(null);
/** The theme editor: closed, "new", or the id of the custom pack being edited. */
const editing = ref<string | null>(null);
function openEditor(what: string) {
  editing.value = null;
  // A fresh editor for each request, so switching packs starts from that pack.
  requestAnimationFrame(() => (editing.value = what));
}
// The top bar menu asks for the editor through the store.
watch(
  () => settings.editorRequest,
  (req) => {
    if (!req) return;
    activeCat.value = "appearance";
    query.value = "";
    openEditor(req);
    settings.editorRequest = null;
  },
  { immediate: true }
);
watch(
  () => props.open,
  (open) => {
    if (!open) editing.value = null;
    else if (!updates.app && !updates.checkingApp) void updates.checkAll(false);
  }
);

const categories: Array<{ id: CategoryId; label: string; keys: string }> = [
  {
    id: "appearance",
    label: "Appearance",
    keys: "theme pack palette moon haze moss light cedar smoke snow country fuji morning lantern dusk shrine gate red horizon accent font size density corner radius dot grid motion",
  },
  { id: "editor", label: "Editor", keys: "font size tab cursor relative line numbers soft wrap" },
  { id: "vim", label: "Vim", keys: "vim motion modal leader keymap navigation" },
  { id: "reader", label: "Reader", keys: "focus full view estimated minutes auto workspace diagram why" },
  { id: "runner", label: "Labs", keys: "lab mode default preferred profile test on save" },
  { id: "updates", label: "Updates", keys: "update version release git course check automatically" },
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
    { keys: ["g 1..5", "gt / gT"], label: "Jump between pages (gl Library, gc Course, gs Studio, gp Plugins, ga Author)" },
    { keys: ["Ctrl+w", "h / j / k / l"], label: "Move focus between Studio panels (also inside the code editor)" },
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
  <Transition leave-active-class="leave-modal">
  <div v-if="open" class="scrim" @mousedown.self="emit('close')">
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
                  <div class="set-label">Theme pack</div>
                  <ThemePackCaption v-if="shownPack" class="set-desc" :pack="shownPack" />
                </div>
                <ThemeStrips
                  :create-disabled="Boolean(editing)"
                  @shown="(p) => (shownPack = p)"
                  @create="openEditor('new')"
                  @edit="(id) => openEditor(id)"
                />
                <Transition name="te-open">
                  <div v-if="editing" class="te-wrap">
                    <ThemeEditor
                      :key="editing"
                      :editing-id="editing === 'new' ? null : editing"
                      @close="editing = null"
                    />
                  </div>
                </Transition>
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
              <h3 class="set-h">Code editor</h3>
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
                    Use Vim keys everywhere: pages, panels, files and the code editor. Turn off for standard editing.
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
                <div class="set-text"><div class="set-label">Open the lab automatically</div></div>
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
            <template v-if="showCat('runner', 'lab mode profile modules headers test save')">
              <h3 class="set-h">Labs</h3>
              <div class="set-row">
                <div class="set-text">
                  <div class="set-label">Preferred mode</div>
                  <div class="set-desc">Used when a lab offers it; otherwise the course picks.</div>
                </div>
                <div class="set-ctl">
                  <AppSelect
                    v-model="settings.state.defaultProfile"
                    :options="[{ value: '', label: 'Course default' }, ...knownProfiles.map((p) => ({ value: p, label: p }))]"
                    aria-label="Preferred mode"
                  />
                </div>
              </div>

              <div class="set-row">
                <div class="set-text"><div class="set-label">Test my code when I save (:w / Ctrl+S)</div></div>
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

              <!-- Only for development setups that point the page at another server; set it in the JSON view. -->
              <div v-if="settings.state.apiBase" class="set-row">
                <div class="set-text">
                  <div class="set-label">Server address</div>
                  <div class="set-desc">Leave blank to use this window's server.</div>
                </div>
                <div class="set-ctl">
                  <input
                    v-model="settings.state.apiBase"
                    class="input mono"
                    style="width: 240px"
                    placeholder="Default"
                    aria-label="Server address"
                  />
                </div>
              </div>
            </template>

            <!-- UPDATES -->
            <template v-if="showCat('updates', 'update version release git course check automatically')">
              <h3 class="set-h">Updates</h3>
              <div class="set-row">
                <div class="set-text">
                  <div class="set-label">B2Course {{ updates.app?.current ?? "" }}</div>
                  <div class="set-desc">{{ appLine }}</div>
                </div>
                <div class="set-ctl" style="display: flex; gap: 8px">
                  <button
                    type="button"
                    class="btn sm"
                    :disabled="updates.checkingApp || updates.checkingCourses"
                    @click="updates.checkAll(true)"
                  >
                    <span v-if="updates.checkingApp || updates.checkingCourses" class="spinner" />
                    Check now
                  </button>
                  <button v-if="updates.appAvailable" type="button" class="btn sm btn-primary" @click="updates.modalOpen = true">
                    {{ updates.app?.installed ? "Restart" : "Update" }}
                  </button>
                </div>
              </div>

              <div class="set-row">
                <div class="set-text">
                  <div class="set-label">Check for updates automatically</div>
                  <div class="set-desc">Get notified when B2Course or your courses have a new version.</div>
                </div>
                <div class="set-ctl">
                  <button
                    type="button"
                    class="sw"
                    role="switch"
                    aria-label="Check for updates automatically"
                    :aria-checked="settings.state.checkUpdates ? 'true' : 'false'"
                    @click="settings.state.checkUpdates = !settings.state.checkUpdates"
                  />
                </div>
              </div>

              <div class="set-row set-row-stack">
                <div class="set-text">
                  <div class="set-label">Courses</div>
                  <div class="set-desc">Updating a course keeps your code and progress.</div>
                </div>
                <p v-if="gitCourses.length === 0" class="muted" style="margin: 0; font-size: 0.9em">
                  {{ updates.checkingCourses ? "Checking…" : "None of your courses can be updated online." }}
                </p>
                <ul v-else class="upd-courses">
                  <li v-for="s in gitCourses" :key="s.course_id">
                    <div class="upd-row">
                      <span class="upd-name" :title="courseTitle(s.course_id)">{{ courseTitle(s.course_id) }}</span>
                      <span class="upd-state" :class="s.state" :title="s.message || undefined">{{ courseStateText(s) }}</span>
                      <button
                        v-if="s.state === 'available'"
                        type="button"
                        class="btn xs"
                        :disabled="!!updates.updatingCourse"
                        @click="updates.updateCourse(s.course_id)"
                      >
                        <span v-if="updates.updatingCourse === s.course_id" class="spinner" />
                        Update
                      </button>
                      <button
                        v-else-if="s.state === 'needs_token'"
                        type="button"
                        class="btn xs"
                        :aria-expanded="tokenFor === s.course_id ? 'true' : 'false'"
                        @click="openToken(s.course_id)"
                      >
                        {{ tokenFor === s.course_id ? "Cancel" : "Add token" }}
                      </button>
                    </div>
                    <form v-if="tokenFor === s.course_id" class="upd-token" @submit.prevent="updateWithToken(s.course_id)">
                      <input
                        v-model="tokenValue"
                        class="input"
                        type="password"
                        autocomplete="off"
                        placeholder="Access token"
                        aria-label="Access token"
                      />
                      <button type="submit" class="btn xs btn-primary" :disabled="!tokenValue.trim() || !!updates.updatingCourse">
                        <span v-if="updates.updatingCourse === s.course_id" class="spinner" />
                        Update
                      </button>
                      <p class="muted upd-hint">
                        Create one where the course is hosted (for example, a GitHub personal access token that can read
                        the course). It's used for this update only and isn't saved.
                      </p>
                    </form>
                  </li>
                </ul>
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
  </Transition>
</template>

<style scoped>
.set-row-stack { display: flex; flex-direction: column; align-items: stretch; gap: 10px; }
.set-row-stack .set-text { flex: none; }
.upd-courses { list-style: none; margin: 0; padding: 0; display: flex; flex-direction: column; gap: 6px; }
.upd-courses li { display: flex; flex-direction: column; gap: 8px; font-size: 0.92em; }
.upd-row { display: flex; align-items: center; gap: 10px; min-height: 28px; min-width: 0; }
.upd-name { flex: 1 1 auto; min-width: 0; overflow: hidden; text-overflow: ellipsis; white-space: nowrap; }
.upd-state { flex: none; color: var(--fg-3); white-space: nowrap; }
.upd-state.available { color: var(--info-ink); }
.upd-state.failed, .upd-state.local_changes, .upd-state.ahead, .upd-state.diverged, .upd-state.needs_token { color: var(--warn-ink); }
.upd-token { display: flex; flex-wrap: wrap; align-items: center; gap: 8px; margin: 0 0 4px; }
.upd-token .input { flex: 1 1 220px; min-width: 0; }
.upd-hint { flex-basis: 100%; margin: 0; font-size: 0.88em; line-height: 1.45; }
.te-wrap { contain: layout style; transform-origin: top center; }
.te-open-enter-active { transition: opacity 0.22s var(--ease), transform 0.34s var(--spring); }
.te-open-leave-active { transition: opacity 0.16s var(--ease), transform 0.2s var(--ease); }
.te-open-enter-from,
.te-open-leave-to { opacity: 0; transform: translate3d(0, -10px, 0) scale(0.985); }
</style>
