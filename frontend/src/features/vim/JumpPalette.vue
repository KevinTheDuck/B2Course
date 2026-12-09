<script setup lang="ts">
import { computed, nextTick, ref, watch } from "vue";
import { useRouter } from "vue-router";
import AppIcon from "@/shared/components/AppIcon.vue";
import { useCoursesStore } from "@/features/courses/store";
import { useWorkspaceStore } from "@/features/workspace/store";
import { useVimStore } from "./store";

export interface PaletteItem {
  id: string;
  group: string;
  label: string;
  search: string;
  keys?: string[];
  action: () => void;
}

const vim = useVimStore();
const courses = useCoursesStore();
const workspace = useWorkspaceStore();
const router = useRouter();

const inputEl = ref<HTMLInputElement | null>(null);
const listEl = ref<HTMLElement | null>(null);
const query = ref("");
const activeIdx = ref(0);
// Guard against mouse hover snapping index back while keyboard auto-scrolls the list
const allowMouseHover = ref(false);

const allItems = computed<PaletteItem[]>(() => {
  const items: PaletteItem[] = [];
  const activeCourseId = courses.currentCourseId || courses.courses[0]?.id || "";
  const activeChapterId = courses.currentChapterId;

  // Pages
  items.push({
    id: "page-library",
    group: "Page",
    label: "Library",
    search: "page library home courses",
    keys: ["g", "l"],
    action: () => router.push("/"),
  });
  if (activeCourseId) {
    items.push(
      {
        id: "page-course",
        group: "Page",
        label: "Course Overview & Ledger",
        search: "page course overview chapters ledger",
        keys: ["g", "c"],
        action: () => router.push(`/courses/${encodeURIComponent(activeCourseId)}`),
      },
      {
        id: "page-studio",
        group: "Page",
        label: "Studio",
        search: "page studio reader code workspace",
        keys: ["g", "s"],
        action: () =>
          router.push(
            activeChapterId
              ? `/courses/${encodeURIComponent(activeCourseId)}/chapters/${encodeURIComponent(activeChapterId)}`
              : `/courses/${encodeURIComponent(activeCourseId)}`
          ),
      }
    );
  }
  items.push(
    {
      id: "page-plugins",
      group: "Page",
      label: "Plugins Manager",
      search: "page plugins extensions runner",
      keys: ["g", "p"],
      action: () => router.push("/plugins"),
    },
    {
      id: "page-pipeline",
      group: "Page",
      label: "Book-to-Course Pipeline",
      search: "page pipeline ingest pdf claude codex",
      keys: ["g", "a"],
      action: () => router.push("/pipeline"),
    }
  );

  // Courses & Chapters
  for (const ch of courses.chapters) {
    items.push({
      id: `ch-${ch.id}`,
      group: "Chapter",
      label: `Ch ${ch.number} · ${ch.title}`,
      search: `chapter ${ch.number} ${ch.title} ${ch.summary || ""}`,
      action: () =>
        router.push(
          `/courses/${encodeURIComponent(activeCourseId)}/chapters/${encodeURIComponent(ch.id)}`
        ),
    });
  }

  // Steps in current chapter
  courses.steps.forEach((st, idx) => {
    items.push({
      id: `step-${st.id}`,
      group: "Step",
      label: `${idx + 1}. ${st.title}`,
      search: `step ${st.id} ${st.title}`,
      action: () => {
        courses.selectStep(idx);
        router.push(
          `/courses/${encodeURIComponent(activeCourseId)}/chapters/${encodeURIComponent(activeChapterId)}`
        );
      },
    });
  });

  // Exercises in current chapter
  for (const ex of courses.exercises) {
    items.push({
      id: `ex-${ex.id}`,
      group: "Exercise",
      label: `${ex.title} (${ex.difficulty})`,
      search: `exercise ${ex.id} ${ex.title} ${(ex.concepts || []).join(" ")}`,
      action: async () => {
        await router.push(
          `/courses/${encodeURIComponent(activeCourseId)}/chapters/${encodeURIComponent(activeChapterId)}`
        );
        await workspace.openExercise(activeCourseId, activeChapterId, ex.id);
        vim.setFocusPane("editor");
      },
    });
  }

  // Open workspace files
  for (const f of workspace.files) {
    if (f.is_dir) continue;
    items.push({
      id: `file-${f.path}`,
      group: "File",
      label: f.path,
      search: `file ${f.path} ${f.name}`,
      action: async () => {
        await workspace.openFile(f.path);
        vim.setFocusPane("editor");
      },
    });
  }

  // Ledger concepts (searchable!)
  if (courses.ledger) {
    for (const concept of courses.ledger.concepts_introduced) {
      items.push({
        id: `concept-${concept}`,
        group: "Ledger",
        label: concept,
        search: `concept ledger ${concept}`,
        action: () => router.push(`/courses/${encodeURIComponent(activeCourseId)}?tab=ledger&q=${encodeURIComponent(concept)}`),
      });
    }
  }

  // Actions
  items.push(
    {
      id: "act-settings",
      group: "Action",
      label: "Open Settings",
      search: "action settings preferences theme vim",
      keys: ["Ctrl", ","],
      action: () => {
        vim.settingsOpen = true;
      },
    },
    {
      id: "act-run",
      group: "Action",
      label: "Run workspace",
      search: "action run compile execute",
      action: () => vim.studioActions?.runCode(),
    },
    {
      id: "act-test",
      group: "Action",
      label: "Test workspace",
      search: "action test grade check",
      action: () => vim.studioActions?.testCode(),
    }
  );

  return items;
});

const filteredItems = computed(() => {
  const q = query.value.trim().toLowerCase();
  if (!q) return allItems.value.slice(0, 80);
  const terms = q.split(/\s+/);
  return allItems.value
    .filter((it) => {
      const hay = `${it.group} ${it.label} ${it.search}`.toLowerCase();
      return terms.every((t) => hay.includes(t));
    })
    .slice(0, 80);
});

watch(
  () => vim.paletteOpen,
  async (open) => {
    if (open) {
      query.value = "";
      activeIdx.value = 0;
      allowMouseHover.value = false;
      await nextTick();
      inputEl.value?.focus();
    }
  }
);

watch(activeIdx, async (idx) => {
  await nextTick();
  const container = listEl.value;
  if (!container) return;
  const el = container.querySelector(`[data-pal-idx="${idx}"]`) as HTMLElement | null;
  if (el) {
    el.scrollIntoView({ block: "nearest" });
  }
});

watch(filteredItems, (list) => {
  if (activeIdx.value >= list.length) {
    activeIdx.value = Math.max(0, list.length - 1);
  }
});

function pickItem(item: PaletteItem) {
  vim.paletteOpen = false;
  item.action();
}

function moveSelection(delta: number) {
  const n = filteredItems.value.length;
  if (n === 0) return;
  allowMouseHover.value = false;
  activeIdx.value = (activeIdx.value + delta + n) % n;
}

function onKeyDown(e: KeyboardEvent) {
  const n = filteredItems.value.length;
  if (e.key === "ArrowDown" || (e.ctrlKey && (e.key === "j" || e.key === "n"))) {
    e.preventDefault();
    moveSelection(1);
  } else if (e.key === "ArrowUp" || (e.ctrlKey && (e.key === "k" || e.key === "p"))) {
    e.preventDefault();
    moveSelection(-1);
  } else if (e.key === "PageDown") {
    e.preventDefault();
    if (n > 0) {
      allowMouseHover.value = false;
      activeIdx.value = Math.min(n - 1, activeIdx.value + 6);
    }
  } else if (e.key === "PageUp") {
    e.preventDefault();
    if (n > 0) {
      allowMouseHover.value = false;
      activeIdx.value = Math.max(0, activeIdx.value - 6);
    }
  } else if (e.key === "Enter") {
    e.preventDefault();
    const item = filteredItems.value[activeIdx.value];
    if (item) pickItem(item);
  } else if (e.key === "Escape") {
    e.preventDefault();
    vim.paletteOpen = false;
  }
}
</script>

<template>
  <Transition leave-active-class="leave-modal">
  <div v-if="vim.paletteOpen" class="scrim" @mousedown.self="vim.paletteOpen = false">
    <div
      class="sheet"
      style="max-width: 620px"
      role="dialog"
      aria-label="Jump to"
      @mousemove="allowMouseHover = true"
    >
      <div
        style="
          display: flex;
          align-items: center;
          gap: 10px;
          padding: 12px 16px;
          border-bottom: 1px solid var(--line);
        "
      >
        <AppIcon name="search" :size="16" style="color: var(--fg-3)" />
        <input
          ref="inputEl"
          v-model="query"
          class="pal-input"
          aria-label="Search"
          placeholder="Search pages, chapters, steps, files, concepts..."
          style="
            flex: 1;
            height: 36px;
            border: 0;
            background: transparent;
            color: var(--fg);
            font: inherit;
            font-size: 1.05em;
            outline: none;
          "
          @input="activeIdx = 0"
          @keydown="onKeyDown"
        />
        <span class="label mono" v-if="filteredItems.length">{{ activeIdx + 1 }}/{{ filteredItems.length }}</span>
        <span class="kbd">Esc</span>
      </div>

      <div ref="listEl" class="pal-list" role="listbox">
        <button
          v-for="(item, idx) in filteredItems"
          :key="item.id"
          type="button"
          class="pal-item"
          :class="{ sel: idx === activeIdx }"
          :data-pal-idx="idx"
          role="option"
          :aria-selected="idx === activeIdx ? 'true' : 'false'"
          @mouseenter="allowMouseHover && (activeIdx = idx)"
          @click="pickItem(item)"
        >
          <span class="pal-g">{{ item.group }}</span>
          <span style="flex: 1; min-width: 0; overflow: hidden; text-overflow: ellipsis; white-space: nowrap">
            {{ item.label }}
          </span>
          <span v-if="item.keys?.length" class="keys">
            <span v-for="k in item.keys" :key="k" class="kbd">{{ k }}</span>
          </span>
        </button>

        <div v-if="filteredItems.length === 0" class="empty">No matches</div>
      </div>
    </div>
  </div>
  </Transition>
</template>
