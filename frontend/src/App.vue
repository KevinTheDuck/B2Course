<script setup lang="ts">
import { computed, onMounted, onUnmounted, ref, watch } from "vue";
import { useRoute, useRouter } from "vue-router";
import AppIcon from "@/shared/components/AppIcon.vue";
import ToastBanner from "@/shared/components/ToastBanner.vue";
import { createApiClient } from "@/shared/api";
import { useSettingsStore } from "@/features/settings/store";
import SettingsModal from "@/features/settings/SettingsModal.vue";
import ThemePackMenu from "@/features/settings/ThemePackMenu.vue";
import { useVimStore } from "@/features/vim/store";
import { handleVimKeyEvent, type AppPageId } from "@/features/vim/engine";
import WhichKeyHud from "@/features/vim/WhichKeyHud.vue";
import ExCommandBar from "@/features/vim/ExCommandBar.vue";
import JumpPalette from "@/features/vim/JumpPalette.vue";
import { useCoursesStore } from "@/features/courses/store";
import { useWorkspaceStore } from "@/features/workspace/store";
import AgentPanel from "@/features/agents/AgentPanel.vue";
import { useAgentStore } from "@/features/agents/store";
import { useStudyClock } from "@/features/courses/studyClock";
import SideRail, { type RailItem } from "@/features/shell/SideRail.vue";
import WindowControls from "@/features/shell/WindowControls.vue";
import { openLimitations, refreshOpenLimitations } from "@/features/plugins/limitationsCount";
import AppUpdateModal from "@/features/updates/AppUpdateModal.vue";
import { useUpdatesStore } from "@/features/updates/store";

const route = useRoute();
const router = useRouter();
useStudyClock(route);
const settings = useSettingsStore();
const vim = useVimStore();
const courses = useCoursesStore();
const ws = useWorkspaceStore();
const updates = useUpdatesStore();

const backendOnline = ref(true);

const currentPage = computed<AppPageId>(() => {
  switch (route.name) {
    case "course":
      return "course";
    case "studio":
      return "studio";
    case "plugins":
      return "plugins";
    case "pipeline":
      return "pipeline";
    default:
      return "library";
  }
});

const agent = useAgentStore();

// "Ask about this": select text in a lesson to ask the assistant about it.
const askFloat = ref<{ x: number; y: number; text: string } | null>(null);
function onSelectionEnd() {
  window.setTimeout(() => {
    const sel = window.getSelection();
    const text = sel?.toString().trim() ?? "";
    if (!sel || sel.rangeCount === 0 || text.length < 3) {
      askFloat.value = null;
      return;
    }
    const node = sel.anchorNode instanceof Element ? sel.anchorNode : sel.anchorNode?.parentElement;
    if (!node?.closest(".reader, .md")) {
      askFloat.value = null;
      return;
    }
    if (node.closest(".agent-panel")) return;
    const rect = sel.getRangeAt(0).getBoundingClientRect();
    askFloat.value = {
      x: Math.min(window.innerWidth - 170, Math.max(8, rect.left + rect.width / 2 - 80)),
      y: Math.max(8, rect.top - 40),
      text: text.slice(0, 4000),
    };
  }, 0);
}
function noteOnSelection() {
  if (!askFloat.value) return;
  agent.openPanel("author", { selection: askFloat.value.text });
  askFloat.value = null;
  window.getSelection()?.removeAllRanges();
}
function askAboutSelection() {
  if (!askFloat.value) return;
  agent.openPanel("tutor", { selection: askFloat.value.text });
  askFloat.value = null;
  window.getSelection()?.removeAllRanges();
}
onMounted(() => {
  document.addEventListener("mouseup", onSelectionEnd);
  document.addEventListener("keyup", onSelectionEnd);
});
onUnmounted(() => {
  document.removeEventListener("mouseup", onSelectionEnd);
  document.removeEventListener("keyup", onSelectionEnd);
});

const activeCourseId = computed(() => courses.currentCourseId || courses.courses[0]?.id || "");
const activeChapterId = computed(() => courses.currentChapterId);

const navItems = computed<(RailItem & { id: AppPageId })[]>(() => [
  { id: "library", label: "Library", icon: "library", to: "/" },
  {
    id: "course",
    label: "Course",
    icon: "layers",
    to: activeCourseId.value ? `/courses/${encodeURIComponent(activeCourseId.value)}` : "/",
  },
  {
    id: "studio",
    label: "Studio",
    icon: "code",
    to:
      activeCourseId.value && activeChapterId.value
        ? `/courses/${encodeURIComponent(activeCourseId.value)}/chapters/${encodeURIComponent(activeChapterId.value)}`
        : activeCourseId.value
          ? `/courses/${encodeURIComponent(activeCourseId.value)}`
          : "/",
  },
  { id: "plugins", label: "Plugins", icon: "plug", to: "/plugins", badge: openLimitations.value },
  { id: "pipeline", label: "Author", icon: "quill", to: "/pipeline" },
]);

// Sidebar: a persisted preference on wide screens; on narrow ones a drawer that starts closed.
const narrowQuery = window.matchMedia("(max-width: 900px)");
const isNarrow = ref(narrowQuery.matches);
const drawerOpen = ref(false);
function onNarrowChange(e: MediaQueryListEvent) {
  isNarrow.value = e.matches;
  drawerOpen.value = false;
}
const railOpen = computed(() =>
  isNarrow.value ? drawerOpen.value : settings.state.sidebar && !settings.state.hideHeaders
);
function toggleRail() {
  if (isNarrow.value) drawerOpen.value = !drawerOpen.value;
  else {
    if (settings.state.hideHeaders) {
      settings.state.hideHeaders = false;
      settings.state.sidebar = true;
      return;
    }
    settings.state.sidebar = !settings.state.sidebar;
  }
}
function railNavigate(to: string) {
  drawerOpen.value = false;
  void router.push(to);
}

/** Where you are, shown at the left of the top bar. */
const crumbs = computed<{ label: string; to?: string }[]>(() => {
  const course = courses.currentCourse;
  const courseTo = course ? `/courses/${encodeURIComponent(course.id)}` : undefined;
  switch (currentPage.value) {
    case "course":
      return [{ label: "Library", to: "/" }, { label: course?.title || "Course" }];
    case "studio":
      return [{ label: "Library", to: "/" }, { label: course?.title || "Course", to: courseTo }];
    case "plugins":
      return [{ label: "B2Course" }, { label: "Plugins" }];
    case "pipeline":
      return [{ label: "B2Course" }, { label: "Author" }];
    default:
      return [{ label: "B2Course" }, { label: "Library" }];
  }
});

function navigateToPage(page: AppPageId) {
  const item = navItems.value.find((n) => n.id === page);
  if (item) void router.push(item.to);
}

const chapterTitleShort = computed(() => {
  if (!courses.currentChapter) return "Lesson";
  return `Ch ${courses.currentChapter.number} · ${courses.currentChapter.title}`;
});

const tabRingDash = computed(() =>
  (34.56 * (1 - courses.chapterCompletionPct / 100)).toFixed(2)
);

const modeBadge = computed(() => {
  if (vim.exOpen) return { label: "COMMAND", cls: "mode cmd" };
  if (vim.pending === "leader") return { label: "LEADER", cls: "mode lead" };
  if (vim.pending === "win") return { label: "WINDOW", cls: "mode lead" };
  if (vim.pending === "g") return { label: "GOTO", cls: "mode lead" };
  if (vim.focusPane === "editor") {
    const em = vim.editorMode;
    if (em.startsWith("INSERT")) return { label: em, cls: "mode ins" };
    if (em.startsWith("VISUAL")) return { label: em, cls: "mode vis" };
  }
  return { label: "NORMAL", cls: "mode" };
});

function onGlobalKeyDown(e: KeyboardEvent) {
  if ((e.ctrlKey || e.metaKey) && !e.shiftKey && !e.altKey && e.key === "\\") {
    e.preventDefault();
    e.stopPropagation();
    toggleRail();
    return;
  }
  if ((e.ctrlKey || e.metaKey) && e.shiftKey && e.key.toLowerCase() === "h") {
    e.preventDefault();
    e.stopPropagation();
    settings.state.hideHeaders = !settings.state.hideHeaders;
    return;
  }

  const active = document.activeElement as HTMLElement | null;
  const inCodeMirror = Boolean(active?.closest(".cm-editor"));
  const inTextInputOutsideEditor =
    !inCodeMirror &&
    Boolean(
      active &&
        (active.hasAttribute("data-keys-own") ||
          active.tagName === "INPUT" ||
          active.tagName === "TEXTAREA" ||
          active.tagName === "SELECT" ||
          active.isContentEditable)
    );

  const hasModalOpen =
    vim.paletteOpen ||
    vim.exOpen ||
    vim.settingsOpen ||
    updates.modalOpen ||
    Boolean(document.querySelector('[role="alertdialog"]'));

  const handled = handleVimKeyEvent(
    {
      key: e.key,
      ctrlKey: e.ctrlKey,
      metaKey: e.metaKey,
      altKey: e.altKey,
      shiftKey: e.shiftKey,
    },
    {
      vimEnabled: settings.state.vim,
      leaderKey: settings.state.leaderKey,
      currentPage: currentPage.value,
      focusPane: vim.focusPane,
      pending: vim.pending,
      hasModalOpen,
      inTextInputOutsideEditor,
      inCodeMirror,
      editorHandle: vim.editorHandle,
      studio: vim.studioActions,
      pageList: vim.pageListActions,
      setFocusPane: (p) => vim.setFocusPane(p),
      setPending: (p) => vim.setPending(p),
      openPalette: () => {
        vim.paletteOpen = true;
      },
      openEx: () => {
        vim.exOpen = true;
      },
      openSettings: () => {
        vim.settingsOpen = true;
      },
      closeOverlays: () => {
        vim.closeAllOverlays();
        if (!updates.restarting) updates.modalOpen = false;
      },
      blurActiveInput: () => active?.blur(),
      navigateTo: navigateToPage,
    }
  );

  if (handled) {
    e.preventDefault();
    e.stopPropagation();
  }
}

watch(
  () => route.name,
  () => {
    vim.setPending(null);
    void refreshOpenLimitations(settings.state.apiBase);
    if (route.name === "studio") {
      vim.focusPane = "reader";
    }
  }
);

async function checkHealth() {
  try {
    const client = createApiClient(settings.state.apiBase);
    await client.getHealth();
    backendOnline.value = true;
  } catch {
    backendOnline.value = false;
  }
}

onMounted(() => {
  window.addEventListener("keydown", onGlobalKeyDown, true);
  narrowQuery.addEventListener("change", onNarrowChange);
  void checkHealth();
  void refreshOpenLimitations(settings.state.apiBase);
  updates.startAuto();
  if (courses.courses.length === 0) {
    void courses.fetchCourses();
  }
});

onUnmounted(() => {
  window.removeEventListener("keydown", onGlobalKeyDown, true);
  narrowQuery.removeEventListener("change", onNarrowChange);
});
watch(() => agent.pluginsChanged, () => void refreshOpenLimitations(settings.state.apiBase));
</script>

<template>
  <div
    class="app"
    :data-theme="settings.resolvedTheme"
    :data-theme-pack="settings.effectivePackId"
    :data-accent="settings.state.accent"
    :data-uifont="settings.state.uiFont"
    :data-codefont="settings.state.codeFont"
    :data-uisize="String(settings.state.uiSize)"
    :data-codesize="String(settings.state.codeSize)"
    :data-density="settings.state.density"
    :data-radius="settings.state.radius"
    :data-motion="settings.state.motion"
    :data-grid="settings.state.grid ? 'on' : 'off'"
    :data-zen="settings.state.hideHeaders ? 'on' : 'off'"
    :data-cursor="settings.state.cursorShape"
    :data-wrap="settings.state.wrap ? 'on' : 'off'"
    :data-agent="agent.open ? 'open' : 'closed'"
  >
    <div class="bg-grid" aria-hidden="true" />

    <div class="shell" :data-rail="railOpen ? 'open' : 'closed'">
      <SideRail :items="navItems" :current="currentPage" :open="railOpen" @navigate="railNavigate" @toggle="toggleRail" />
      <Transition name="fade">
        <div v-if="isNarrow && drawerOpen" class="rail-scrim" aria-hidden="true" @click="drawerOpen = false" />
      </Transition>

      <div class="main">
        <!-- TOP BAR (in the desktop app it is also the window's title bar: drag it to move) -->
        <div class="topbar-shell">
          <div class="topbar-inner">
            <header class="topbar" data-tauri-drag-region="deep">
              <div class="tb-left">
                <button
                  type="button"
                  class="tb-rail-btn"
                  :class="{ show: !railOpen }"
                  :tabindex="railOpen ? -1 : 0"
                  :aria-hidden="railOpen"
                  aria-label="Show sidebar"
                  title="Show sidebar (Ctrl+\\)"
                  @click="toggleRail"
                >
                  <AppIcon name="panelOpen" :size="17" />
                </button>
                <Transition name="crumb" mode="out-in">
                  <nav :key="crumbs.map((c) => c.label).join('/')" class="crumbs" aria-label="Breadcrumb">
                    <template v-for="(c, i) in crumbs" :key="i">
                      <span v-if="i > 0" class="crumb-sep" aria-hidden="true">/</span>
                      <button v-if="c.to" type="button" class="crumb link" @click="router.push(c.to)">{{ c.label }}</button>
                      <span v-else class="crumb" :class="{ cur: i === crumbs.length - 1 }">{{ c.label }}</span>
                    </template>
                  </nav>
                </Transition>
              </div>

              <div class="tb-center">
                <template v-if="currentPage === 'studio'">
                  <button
                    type="button"
                    class="btn icon-btn"
                    :disabled="courses.currentStepIdx <= 0"
                    aria-label="Previous step"
                    @click="courses.selectStep(courses.currentStepIdx - 1)"
                  >
                    <AppIcon name="prev" :size="16" />
                  </button>
                  <div class="tab-pill">
                    <svg
                      width="14"
                      height="14"
                      viewBox="0 0 14 14"
                      role="img"
                      :aria-label="`${courses.chapterCompletionPct}% complete`"
                    >
                      <circle cx="7" cy="7" r="5.5" fill="none" stroke="var(--line-2)" stroke-width="2" />
                      <circle
                        cx="7"
                        cy="7"
                        r="5.5"
                        fill="none"
                        stroke="var(--fg-2)"
                        stroke-width="2"
                        stroke-linecap="round"
                        stroke-dasharray="34.56"
                        :stroke-dashoffset="tabRingDash"
                        transform="rotate(-90 7 7)"
                      />
                    </svg>
                    <span class="tab-title" style="max-width: 240px; overflow: hidden; text-overflow: ellipsis">
                      {{ chapterTitleShort }}
                    </span>
                    <span class="tab-sub mono">
                      {{ courses.steps.length ? courses.currentStepIdx + 1 : 0 }}/{{ courses.steps.length }}
                    </span>
                  </div>
                  <button
                    type="button"
                    class="btn icon-btn"
                    :disabled="courses.currentStepIdx >= courses.steps.length - 1"
                    aria-label="Next step"
                    @click="courses.selectStep(courses.currentStepIdx + 1)"
                  >
                    <AppIcon name="next" :size="16" />
                  </button>
                </template>
              </div>

              <div class="tb-right">
                <button
                  type="button"
                  class="btn ag-trigger"
                  :class="{ 'btn-primary': agent.open }"
                  aria-label="Assistant"
                  title="Ask the assistant (Ctrl+J)"
                  @click="agent.open ? (agent.open = false) : agent.openPanel()"
                >
                  <AppIcon name="spark" :size="15" />
                  <span class="tb-label">Ask</span>
                  <span v-if="agent.running" class="spinner" />
                </button>
                <button type="button" class="tb-search" aria-label="Jump to" @click="vim.paletteOpen = true">
                  <AppIcon name="search" :size="15" />
                  <span class="tb-label">Jump to…</span>
                  <span v-if="settings.state.vim" class="keys">
                    <span class="kbd">{{ settings.leaderLabel }}</span>
                    <span class="kbd">F</span>
                  </span>
                  <span v-else class="keys"><span class="kbd">Ctrl+K</span></span>
                </button>
                <ThemePackMenu />
                <WindowControls />
              </div>
            </header>
          </div>
        </div>

        <!-- CONTENT, with the assistant docked beside it -->
        <div class="main-body">
          <div class="content">
            <RouterView />
          </div>
          <AgentPanel />
        </div>
      </div>
    </div>

    <button
      type="button"
      class="zen-handle"
      :aria-hidden="!settings.state.hideHeaders"
      :tabindex="settings.state.hideHeaders ? 0 : -1"
      aria-label="Exit focus mode (Ctrl+Shift+H)"
      @click="settings.state.hideHeaders = false"
    >
      <span class="zen-grip" aria-hidden="true" />
      <span class="zen-text">
        <span class="zen-label">Exit focus mode</span>
        <span class="kbd">Ctrl+Shift+H</span>
      </span>
    </button>

    <!-- STATUS BAR -->
    <footer class="statusbar">
      <div class="sb-left">
        <span v-if="settings.state.vim" :class="modeBadge.cls">{{ modeBadge.label }}</span>
        <span v-if="settings.state.vim && currentPage === 'studio'" class="chip" style="padding: 1px 8px">
          {{ vim.focusPane === "editor" ? "Editor" : "Reader" }}
        </span>
      </div>
      <div class="sb-right">
        <span v-if="!backendOnline" class="sb-item" title="B2Course isn't responding. Try restarting it.">
          <span class="dot" style="background: var(--err)" />
          Offline
        </span>
        <button
          v-if="updates.appAvailable"
          type="button"
          class="sb-btn sb-update"
          :title="updates.app?.installed ? 'Restart to finish updating' : 'A new version of B2Course is available'"
          @click="updates.modalOpen = true"
        >
          <AppIcon name="download" :size="12" />
          {{ updates.app?.installed ? "Restart to update" : "Update available" }}
        </button>
        <button
          v-if="updates.availableCourses.length"
          type="button"
          class="sb-btn"
          title="Some of your courses have a new version"
          @click="router.push('/')"
        >
          {{ updates.availableCourses.length }} course {{ updates.availableCourses.length === 1 ? "update" : "updates" }}
        </button>
        <span v-if="ws.workspaceId" class="sb-item mono">{{ ws.profile }}</span>
        <span v-if="ws.lastResult" class="sb-item mono">{{ ws.lastResult.duration_ms }} ms</span>
        <button
          v-if="settings.state.hideHeaders"
          type="button"
          class="sb-btn"
          title="Exit focus mode (Ctrl+Shift+H)"
          @click="settings.state.hideHeaders = false"
        >
          Exit focus
        </button>
        <button
          v-if="settings.state.vim"
          type="button"
          class="sb-btn mono"
          aria-label="Ex command bar"
          @click="vim.exOpen = true"
        >
          :
        </button>
      </div>
    </footer>

    <!-- OVERLAYS -->
    <WhichKeyHud />
    <ExCommandBar />
    <JumpPalette />
    <SettingsModal :open="vim.settingsOpen" @close="vim.settingsOpen = false" />
    <AppUpdateModal />
    <Transition leave-active-class="leave-pop">
    <div
      v-if="askFloat"
      class="ask-float-group"
      :style="{ left: `${askFloat.x}px`, top: `${askFloat.y}px` }"
      @mousedown.prevent
    >
      <button type="button" class="ask-float" @click="askAboutSelection">
        <AppIcon name="spark" :size="13" /> Ask
      </button>
      <button type="button" class="ask-float" title="Add a review note" @click="noteOnSelection">
        <AppIcon name="notes" :size="13" /> Note
      </button>
    </div>
    </Transition>
    <ToastBanner />
  </div>
</template>
