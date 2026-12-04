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

const route = useRoute();
const router = useRouter();
useStudyClock(route);
const settings = useSettingsStore();
const vim = useVimStore();
const courses = useCoursesStore();
const ws = useWorkspaceStore();

const backendOnline = ref(true);
const backendHost = ref("127.0.0.1:7420");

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

const navItems = computed(() => [
  { id: "library" as const, label: "Library", to: "/" },
  {
    id: "course" as const,
    label: "Course",
    to: activeCourseId.value ? `/courses/${encodeURIComponent(activeCourseId.value)}` : "/",
  },
  {
    id: "studio" as const,
    label: "Studio",
    to:
      activeCourseId.value && activeChapterId.value
        ? `/courses/${encodeURIComponent(activeCourseId.value)}/chapters/${encodeURIComponent(activeChapterId.value)}`
        : activeCourseId.value
          ? `/courses/${encodeURIComponent(activeCourseId.value)}`
          : "/",
  },
  { id: "plugins" as const, label: "Plugins", to: "/plugins" },
  { id: "pipeline" as const, label: "Author", to: "/pipeline" },
]);

function navigateToPage(page: AppPageId) {
  const item = navItems.value.find((n) => n.id === page);
  if (item) void router.push(item.to);
}

const routePathDisplay = computed(() => route.fullPath || "/");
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
    vim.paletteOpen || vim.exOpen || vim.settingsOpen || Boolean(document.querySelector('[role="alertdialog"]'));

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
      closeOverlays: () => vim.closeAllOverlays(),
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
    const cfg = await client.getConfig();
    backendHost.value = `${cfg.host}:${cfg.port}`;
  } catch {
    backendOnline.value = false;
  }
}

onMounted(() => {
  window.addEventListener("keydown", onGlobalKeyDown, true);
  void checkHealth();
  if (courses.courses.length === 0) {
    void courses.fetchCourses();
  }
});

onUnmounted(() => {
  window.removeEventListener("keydown", onGlobalKeyDown, true);
});
</script>

<template>
  <div
    class="app"
    :data-theme="settings.resolvedTheme"
    :data-theme-pack="settings.state.themePack"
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

    <!-- TOP BAR -->
    <div class="topbar-shell">
      <div class="topbar-inner">
        <header class="topbar">
      <div class="tb-left">
        <button type="button" class="logo" aria-label="Library" @click="router.push('/')">
          <AppIcon name="logo" :size="28" />
        </button>
        <nav class="nav" aria-label="Primary">
          <button
            v-for="item in navItems"
            :key="item.id"
            type="button"
            class="nav-pill"
            :class="{ on: currentPage === item.id }"
            :aria-current="currentPage === item.id ? 'page' : 'false'"
            @click="router.push(item.to)"
          >
            {{ item.label }}
          </button>
        </nav>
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
        <span v-else class="tb-title">{{ courses.currentCourse?.title || "B2Course" }}</span>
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
        <button type="button" class="btn" aria-label="Jump to" @click="vim.paletteOpen = true">
          <AppIcon name="search" :size="15" />
          <span class="tb-label muted">Jump to</span>
          <span v-if="settings.state.vim" class="keys">
            <span class="kbd">{{ settings.leaderLabel }}</span>
            <span class="kbd">F</span>
          </span>
          <span v-else class="keys"><span class="kbd">Ctrl+K</span></span>
        </button>

        <button
          type="button"
          class="btn icon-btn tb-zen"
          :aria-label="settings.state.hideHeaders ? 'Show headers' : 'Hide headers'"
          title="Hide headers (Ctrl+Shift+H)"
          @click="settings.state.hideHeaders = !settings.state.hideHeaders"
        >
          <AppIcon name="eyeOff" :size="15" />
        </button>

        <ThemePackMenu />

        <button
          type="button"
          class="btn icon-btn theme-btn"
          aria-label="Toggle theme"
          @click="(e) => settings.toggleThemeWithTransition(e)"
        >
          <span class="ti ti-sun"><AppIcon name="sun" :size="16" /></span>
          <span class="ti ti-moon"><AppIcon name="moon" :size="16" /></span>
        </button>

        <button
          type="button"
          class="btn icon-btn gear"
          aria-label="Settings"
          @click="vim.settingsOpen = true"
        >
          <AppIcon name="gear" :size="16" />
        </button>
      </div>
    </header>
      </div>
    </div>

    <button
      type="button"
      class="zen-handle"
      :aria-hidden="!settings.state.hideHeaders"
      :tabindex="settings.state.hideHeaders ? 0 : -1"
      title="Show header bar (Ctrl+Shift+H)"
      @click="settings.state.hideHeaders = false"
    >
      <span class="zen-grip" aria-hidden="true" />
      <span class="zen-label">Show header</span>
      <span class="kbd zen-kbd">Ctrl+Shift+H</span>
    </button>

    <!-- CONTENT -->
    <div class="content">
      <RouterView />
    </div>

    <!-- STATUS BAR -->
    <footer class="statusbar">
      <div class="sb-left">
        <span v-if="settings.state.vim" :class="modeBadge.cls">{{ modeBadge.label }}</span>
        <span v-if="currentPage === 'studio'" class="chip mono" style="padding: 1px 8px">
          pane:{{ vim.focusPane }}
        </span>
        <span class="mono sb-item" style="overflow: hidden; text-overflow: ellipsis">
          {{ routePathDisplay }}
        </span>
      </div>
      <div class="sb-right">
        <span class="sb-item">
          <span
            class="dot"
            :class="{ live: backendOnline }"
            :style="{ background: backendOnline ? 'var(--ok)' : 'var(--err)' }"
          />
          <span class="mono">{{ backendHost }}</span>
        </span>
        <span v-if="ws.workspaceId" class="sb-item mono">{{ ws.profile }}</span>
        <span v-if="ws.lastResult" class="sb-item mono">{{ ws.lastResult.duration_ms }} ms</span>
        <button
          v-if="settings.state.hideHeaders"
          type="button"
          class="sb-btn"
          title="Show headers (Ctrl+Shift+H)"
          @click="settings.state.hideHeaders = false"
        >
          Show header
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
    <AgentPanel />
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
    <ToastBanner />
  </div>
</template>
