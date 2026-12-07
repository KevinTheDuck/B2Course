<script setup lang="ts">
import { computed, nextTick, ref, watch } from "vue";
import { useRouter } from "vue-router";
import { useSettingsStore } from "@/features/settings/store";
import { useCoursesStore } from "@/features/courses/store";
import { useToastStore } from "@/shared/toast";
import { useVimStore } from "./store";

interface ExSuggestion {
  cmd: string;
  desc: string;
}

const ALL_COMMANDS: ExSuggestion[] = [
  { cmd: "w", desc: "Save current file buffer" },
  { cmd: "run", desc: "Compile and run workspace" },
  { cmd: "test", desc: "Run exercise tests" },
  { cmd: "hint", desc: "Unlock next hint" },
  { cmd: "next", desc: "Go to next lesson step" },
  { cmd: "prev", desc: "Go to previous lesson step" },
  { cmd: "view focus", desc: "Switch reader to Focus mode" },
  { cmd: "view full", desc: "Switch reader to Full chapter view" },
  { cmd: "profile <id>", desc: "Switch runner profile (as offered by the course runner)" },
  { cmd: "theme dark", desc: "Dark theme" },
  { cmd: "theme light", desc: "Light theme" },
  { cmd: "theme system", desc: "System theme" },
  { cmd: "zen", desc: "Enter focus mode" },
  { cmd: "header", desc: "Exit focus mode" },
  { cmd: "sidebar", desc: "Show or hide the sidebar (Ctrl+\\)" },
  { cmd: "set novim", desc: "Disable Vim motions" },
  { cmd: "set vim", desc: "Enable Vim motions" },
  { cmd: "set rel", desc: "Enable relative line numbers" },
  { cmd: "set norel", desc: "Disable relative line numbers" },
  { cmd: "set wrap", desc: "Enable soft line wrap" },
  { cmd: "set nowrap", desc: "Disable soft line wrap" },
  { cmd: "lib", desc: "Go to Library" },
  { cmd: "course", desc: "Go to Course Overview" },
  { cmd: "studio", desc: "Go to Studio" },
  { cmd: "plugins", desc: "Go to Plugins" },
  { cmd: "pipeline", desc: "Go to Pipeline" },
  { cmd: "settings", desc: "Open Settings" },
  { cmd: "reset", desc: "Reset workspace to starter files" },
  { cmd: "q", desc: "Close workspace or overlay" },
];

const vim = useVimStore();
const courses = useCoursesStore();
const settings = useSettingsStore();
const toast = useToastStore();
const router = useRouter();

const inputEl = ref<HTMLInputElement | null>(null);
const sugListEl = ref<HTMLElement | null>(null);
const exText = ref("");
const sugIdx = ref(0);

const suggestions = computed(() => {
  const q = exText.value.trim().toLowerCase();
  // Theme packs, including custom ones, are listed after the fixed commands.
  const all = [
    ...ALL_COMMANDS,
    ...settings.allPacks.map((p) => ({ cmd: `theme ${p.id}`, desc: `${p.name} theme pack (${p.effect})` })),
  ];
  if (!q) return all.slice(0, 7);
  return all.filter(
    (s) => s.cmd.toLowerCase().includes(q) || s.desc.toLowerCase().includes(q)
  );
});

watch(
  () => vim.exOpen,
  async (open) => {
    if (open) {
      exText.value = "";
      sugIdx.value = 0;
      await nextTick();
      inputEl.value?.focus();
    }
  }
);

watch(sugIdx, async (idx) => {
  await nextTick();
  const row = sugListEl.value?.querySelector(`[data-ex-idx="${idx}"]`) as HTMLElement | null;
  row?.scrollIntoView({ block: "nearest" });
});

function execute(raw: string) {
  const cmd = raw.trim().replace(/^:/, "");
  vim.exOpen = false;
  if (!cmd) return;

  // :<number> line jump inside editor
  if (/^\d+$/.test(cmd)) {
    const line = Math.max(1, Number(cmd));
    vim.editorHandle?.jumpToLine(line, 1);
    vim.setFocusPane("editor");
    return;
  }

  const parts = cmd.split(/\s+/);
  const head = parts[0].toLowerCase();
  const arg = (parts[1] || "").toLowerCase();

  if (head === "w" || head === "write") {
    vim.editorHandle?.save();
    return;
  }
  if (head === "wq") {
    vim.editorHandle?.save();
    vim.studioActions?.closeWorkspace();
    return;
  }
  if (head === "run" || head === "r") {
    vim.studioActions?.runCode();
    return;
  }
  if (head === "test" || head === "t") {
    vim.studioActions?.testCode();
    return;
  }
  if (head === "hint" || head === "h") {
    vim.studioActions?.nextHint();
    return;
  }
  if (head === "next" || head === "n") {
    vim.studioActions?.stepBy(1);
    return;
  }
  if (head === "prev" || head === "p") {
    vim.studioActions?.stepBy(-1);
    return;
  }
  if (head === "view") {
    if (arg === "focus" || arg === "full") {
      vim.studioActions?.setReaderMode(arg);
      return;
    }
  }
  if (head === "profile") {
    if (arg) {
      vim.studioActions?.setProfile(arg);
      return;
    }
  }
  if (head === "reset") {
    vim.studioActions?.askResetWorkspace();
    return;
  }
  if (head === "zen") {
    settings.state.hideHeaders = true;
    toast.show("Page headers hidden (Ctrl+Shift+H to restore)", "info");
    return;
  }
  if (head === "header" || head === "headers") {
    settings.state.hideHeaders = false;
    toast.show("Page headers shown", "info");
    return;
  }
  if (head === "sidebar") {
    settings.state.sidebar = !settings.state.sidebar;
    return;
  }
  if (head === "theme") {
    if (arg === "dark" || arg === "light" || arg === "system") {
      settings.state.theme = arg;
      toast.show(`Theme: ${arg}`, "info");
      return;
    }
    if (settings.isKnownPack(arg)) {
      const pack = settings.packById(arg);
      settings.setThemePackWithTransition(arg);
      toast.show(`Theme pack: ${pack.name}`, "info");
      return;
    }
  }
  if (head === "set") {
    if (arg === "vim") {
      settings.state.vim = true;
      toast.show("Vim mode enabled", "ok");
      return;
    }
    if (arg === "novim") {
      settings.state.vim = false;
      toast.show("Vim mode disabled", "info");
      return;
    }
    if (arg === "rel" || arg === "relativenumber") {
      settings.state.relNums = true;
      return;
    }
    if (arg === "norel" || arg === "norelativenumber") {
      settings.state.relNums = false;
      return;
    }
    if (arg === "wrap") {
      settings.state.wrap = true;
      return;
    }
    if (arg === "nowrap") {
      settings.state.wrap = false;
      return;
    }
  }
  if (head === "lib" || head === "library") {
    router.push("/");
    return;
  }
  if (head === "course") {
    router.push(courses.currentCourseId ? `/courses/${encodeURIComponent(courses.currentCourseId)}` : "/");
    return;
  }
  if (head === "studio") {
    router.push(
      courses.currentCourseId && courses.currentChapterId
        ? `/courses/${encodeURIComponent(courses.currentCourseId)}/chapters/${encodeURIComponent(courses.currentChapterId)}`
        : "/"
    );
    return;
  }
  if (head === "plugins") {
    router.push("/plugins");
    return;
  }
  if (head === "pipeline") {
    router.push("/pipeline");
    return;
  }
  if (head === "settings") {
    vim.settingsOpen = true;
    return;
  }
  if (head === "q" || head === "quit") {
    if (vim.studioActions?.isWorkspaceOpen()) {
      vim.studioActions.closeWorkspace();
    } else {
      router.push("/");
    }
    return;
  }

  toast.show(`Unknown command: :${cmd}`, "err");
}

function onKeyDown(e: KeyboardEvent) {
  const n = suggestions.value.length;
  if (e.key === "Escape") {
    e.preventDefault();
    vim.exOpen = false;
  } else if (e.key === "ArrowDown" || (e.ctrlKey && (e.key === "n" || e.key === "j"))) {
    e.preventDefault();
    if (n > 0) sugIdx.value = (sugIdx.value + 1) % n;
  } else if (e.key === "ArrowUp" || (e.ctrlKey && (e.key === "p" || e.key === "k"))) {
    e.preventDefault();
    if (n > 0) sugIdx.value = (sugIdx.value - 1 + n) % n;
  } else if (e.key === "Tab") {
    e.preventDefault();
    const s = suggestions.value[sugIdx.value];
    if (s) exText.value = s.cmd;
  } else if (e.key === "Enter") {
    e.preventDefault();
    execute(exText.value);
  }
}
</script>

<template>
  <Transition leave-active-class="leave-bar">
  <div v-if="vim.exOpen" class="panel exbar">
    <div ref="sugListEl" style="max-height: 180px; overflow-y: auto; margin-bottom: 4px">
      <div
        v-for="(s, idx) in suggestions"
        :key="s.cmd"
        :data-ex-idx="idx"
        class="ex-sug"
        :class="{ sel: idx === sugIdx }"
        @click="execute(s.cmd)"
      >
        <span class="mono">:{{ s.cmd }}</span>
        <span>{{ s.desc }}</span>
      </div>
    </div>
    <div class="ex-in">
      <span class="mono" style="color: var(--fg-3)">:</span>
      <input
        ref="inputEl"
        v-model="exText"
        aria-label="Command"
        placeholder="command (e.g. w, test, run, next, lib, set novim)"
        @input="sugIdx = 0"
        @keydown="onKeyDown"
      />
      <span class="kbd">↵</span>
    </div>
  </div>
  </Transition>
</template>
