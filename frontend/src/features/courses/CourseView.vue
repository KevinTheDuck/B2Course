<script setup lang="ts">
import { computed, onMounted, onUnmounted, ref, watch } from "vue";
import { useRoute, useRouter } from "vue-router";
import type { CourseEnvironmentStatus } from "@b2course/api-client";
import AppIcon from "@/shared/components/AppIcon.vue";
import ConfirmModal from "@/shared/components/ConfirmModal.vue";
import SegmentedControl from "@/shared/components/SegmentedControl.vue";
import { useToastStore } from "@/shared/toast";
import { useVimStore } from "@/features/vim/store";
import CourseEnvModal from "./CourseEnvModal.vue";
import { useCoursesStore } from "./store";

const route = useRoute();
const router = useRouter();
const courses = useCoursesStore();
const vim = useVimStore();
const toast = useToastStore();

const courseId = computed(() => String(route.params.courseId || courses.currentCourseId));
const tab = ref<"chapters" | "ledger">(
  route.query.tab === "ledger" ? "ledger" : "chapters"
);
const conceptQuery = ref(String(route.query.q || ""));
const cursor = ref(0);
const listEl = ref<HTMLElement | null>(null);
const filterInputEl = ref<HTMLInputElement | null>(null);
const envStatus = ref<CourseEnvironmentStatus | null>(null);
const envModalOpen = ref(false);
const confirmDeleteOpen = ref(false);

function formatBytes(bytes: number): string {
  if (!bytes || bytes <= 0) return "0 B";
  if (bytes < 1024) return `${bytes} B`;
  if (bytes < 1024 * 1024) return `${(bytes / 1024).toFixed(1)} KB`;
  return `${(bytes / (1024 * 1024)).toFixed(1)} MB`;
}

async function refreshEnvStatus(id: string) {
  try {
    envStatus.value = await courses.getEnvironment(id);
  } catch {
    envStatus.value = null;
  }
}

async function handleDeleteCurrentCourse() {
  confirmDeleteOpen.value = false;
  try {
    await courses.deleteCourse(courseId.value);
    void router.push("/");
  } catch (err) {
    toast.show(`Delete failed: ${(err as Error).message}`, "err");
  }
}

watch(
  () => route.params.courseId,
  async (id) => {
    if (id) {
      await Promise.all([
        courses.fetchCourseDetail(String(id)),
        courses.fetchLedger(String(id)),
        refreshEnvStatus(String(id)),
      ]);
      cursor.value = 0;
    }
  }
);

watch(
  () => route.query,
  (q) => {
    if (q.tab === "ledger") tab.value = "ledger";
    if (typeof q.q === "string") conceptQuery.value = q.q;
  }
);

const totalMinutes = computed(() =>
  courses.chapters.reduce((sum, ch) => sum + (ch.estimated_minutes || 0), 0)
);

const filteredConcepts = computed(() => {
  const concepts = courses.ledger?.concepts_introduced ?? [];
  const q = conceptQuery.value.trim().toLowerCase();
  if (!q) return concepts;
  return concepts.filter((c) => c.toLowerCase().includes(q));
});

function openChapter(chapterId: string) {
  router.push(
    `/courses/${encodeURIComponent(courseId.value)}/chapters/${encodeURIComponent(chapterId)}`
  );
}

function chapterRingDash(chId: string, stepCount: number): string {
  // Exact progress for active/stored progress when chapter matches
  const completedSteps = courses.completedStepIds;
  let pct = 0;
  if (chId === courses.currentChapterId && courses.steps.length > 0) {
    const done = courses.steps.filter((s) => completedSteps.has(s.id)).length;
    pct = done / courses.steps.length;
  } else if (stepCount > 0) {
    pct = 0;
  }
  return (106.8 * (1 - pct)).toFixed(2);
}

onMounted(async () => {
  await Promise.all([
    courses.fetchCourseDetail(courseId.value),
    courses.fetchLedger(courseId.value),
    refreshEnvStatus(courseId.value),
  ]);
  vim.registerPageListActions({
    moveCursor(delta) {
      const n = courses.chapters.length;
      if (!n || tab.value !== "chapters") return;
      cursor.value = Math.max(0, Math.min(n - 1, cursor.value + delta));
      const el = listEl.value?.querySelector(`[data-ch-idx="${cursor.value}"]`) as HTMLElement | null;
      el?.scrollIntoView({ block: "nearest" });
    },
    jumpCursor(edge) {
      const n = courses.chapters.length;
      if (!n || tab.value !== "chapters") return;
      cursor.value = edge === "top" ? 0 : n - 1;
      const el = listEl.value?.querySelector(`[data-ch-idx="${cursor.value}"]`) as HTMLElement | null;
      el?.scrollIntoView({ block: "nearest" });
    },
    activateSelected() {
      if (tab.value !== "chapters") return;
      const ch = courses.chapters[cursor.value];
      if (ch) openChapter(ch.id);
    },
    focusSearch() {
      if (tab.value === "ledger") {
        filterInputEl.value?.focus();
      } else {
        vim.paletteOpen = true;
      }
    },
  });
});

onUnmounted(() => {
  vim.registerPageListActions(null);
});
</script>

<template>
  <section class="page">
    <header class="page-header stagger">
      <div class="eyebrow">
        <button type="button" class="sb-btn" style="padding: 0" @click="router.push('/')">
          Library
        </button>
        <span>/</span>
        <span>Course</span>
      </div>
      <h1 class="h1">{{ courses.currentCourse?.title || courseId }}</h1>
      <p class="lede">
        {{ courses.currentCourse?.subtitle || courses.currentCourse?.description }}
      </p>
    </header>

    <div class="panel env-bar stagger">
      <div class="env-bar-info">
        <span class="chip" :class="envStatus?.ready ? 'ok' : 'warn'">
          {{ envStatus ? (envStatus.ready ? "Env Ready" : "Setup Needed") : "Checking…" }}
        </span>
        <span v-if="envStatus?.sandbox_mode" class="chip mono">
          Sandbox: {{ envStatus.sandbox_mode }}
        </span>
        <span v-if="envStatus" class="label mono">
          Env: {{ formatBytes(envStatus.env_disk_bytes) }} · WS: {{ formatBytes(envStatus.workspace_disk_bytes) }}
        </span>
      </div>
      <div style="display: flex; gap: 8px; flex-wrap: wrap">
        <button type="button" class="btn sm" @click="envModalOpen = true">
          <AppIcon name="runner" :size="14" />
          Environment
        </button>
        <button
          type="button"
          class="btn sm btn-ghost btn-danger"
          @click="confirmDeleteOpen = true"
        >
          <AppIcon name="trash" :size="14" />
          Delete
        </button>
      </div>
    </div>

    <div
      style="
        display: flex;
        justify-content: space-between;
        align-items: center;
        gap: 12px;
        flex-wrap: wrap;
        margin: 24px 0 14px;
      "
    >
      <SegmentedControl
        v-model="tab"
        :options="[
          { value: 'chapters', label: 'Chapters' },
          { value: 'ledger', label: 'Ledger' },
        ]"
        aria-label="Course view"
      />
      <span class="label">
        {{ courses.chapters.length }} chapters · {{ totalMinutes }} min
      </span>
    </div>

    <!-- CHAPTERS TAB -->
    <div
      v-if="tab === 'chapters'"
      ref="listEl"
      class="stagger"
      style="display: flex; flex-direction: column; gap: 8px"
    >
      <article
        v-for="(ch, idx) in courses.chapters.filter((c) => c.step_count > 0)"
        :key="ch.id"
        :data-ch-idx="idx"
        class="panel ch-row"
        :class="{ 'kbd-sel': idx === cursor }"
      >
        <div class="ch-num">{{ String(ch.number).padStart(2, "0") }}</div>
        <div style="flex: 1 1 320px; min-width: 0">
          <h3 style="margin: 0 0 4px; font-weight: 500; font-size: 1.05em">
            {{ ch.title }}
          </h3>
          <p class="muted clamp" style="margin: 0; font-size: 0.88em; line-height: 1.5; font-weight: 300">
            {{ ch.summary }}
          </p>
        </div>
        <div style="display: flex; align-items: center; gap: 14px">
          <svg class="ring" viewBox="0 0 42 42" role="img" :aria-label="`Chapter ${ch.number} progress`">
            <circle cx="21" cy="21" r="17" fill="none" stroke="var(--panel-3)" stroke-width="4" />
            <circle
              cx="21"
              cy="21"
              r="17"
              fill="none"
              stroke="var(--fg)"
              stroke-width="4"
              stroke-linecap="round"
              stroke-dasharray="106.8"
              :stroke-dashoffset="chapterRingDash(ch.id, ch.step_count)"
              transform="rotate(-90 21 21)"
            />
          </svg>
          <div style="min-width: 90px">
            <div class="mono" style="font-size: 0.9em">{{ ch.estimated_minutes }} min</div>
            <div class="label">{{ ch.step_count }} steps · {{ ch.exercise_count }} labs</div>
          </div>
          <button
            type="button"
            class="btn"
            :class="{ 'btn-primary': ch.id === courses.currentChapterId }"
            @click="openChapter(ch.id)"
          >
            {{ ch.id === courses.currentChapterId ? "Continue" : "Open" }}
            <AppIcon name="arrow" :size="14" />
          </button>
        </div>
      </article>
    </div>

    <!-- LEDGER TAB -->
    <div v-else class="ledger stagger">
      <section class="panel" style="padding: 16px 18px">
        <div
          style="
            display: flex;
            justify-content: space-between;
            align-items: center;
            gap: 12px;
            margin-bottom: 14px;
            flex-wrap: wrap;
          "
        >
          <div class="pane-title" style="font-size: 0.95em">
            Concepts introduced <span class="count">{{ filteredConcepts.length }}</span>
          </div>
          <div style="width: 240px">
            <input
              ref="filterInputEl"
              v-model="conceptQuery"
              class="input"
              style="height: 32px"
              placeholder="Filter concepts..."
              aria-label="Filter concepts"
            />
          </div>
        </div>

        <div v-if="filteredConcepts.length > 0" class="lg-list">
          <span v-for="item in filteredConcepts" :key="item" :title="item">{{ item }}</span>
        </div>
        <div v-else class="empty">No matching concepts.</div>

        <div
          v-for="cs in courses.ledger?.chapter_summaries ?? []"
          :key="cs.chapter_id"
          class="lg-group"
          style="margin-top: 16px"
        >
          <div class="lg-group-h">
            <span class="mono">{{ cs.chapter_id }}</span>
          </div>
          <p class="muted" style="margin: 0; font-size: 0.88em; line-height: 1.55">
            {{ cs.summary }}
          </p>
        </div>
      </section>

      <aside style="display: flex; flex-direction: column; gap: 12px">
        <div class="panel" style="padding: 14px 16px">
          <div class="pane-title" style="font-size: 0.9em; margin-bottom: 8px">Running examples</div>
          <div class="lg-side mono">
            <div v-for="ex in courses.ledger?.running_examples ?? []" :key="ex">{{ ex }}</div>
          </div>
        </div>
        <div class="panel" style="padding: 14px 16px">
          <div class="pane-title" style="font-size: 0.9em; margin-bottom: 8px">Allowed syntax & APIs</div>
          <div class="lg-side mono">
            <div v-for="api in courses.ledger?.syntax_and_apis_allowed ?? []" :key="api">{{ api }}</div>
          </div>
        </div>
      </aside>
    </div>

    <CourseEnvModal
      :open="envModalOpen"
      :course-id="courseId"
      :course-title="courses.currentCourse?.title"
      @close="envModalOpen = false"
      @updated="(st) => { envStatus = st; }"
    />

    <ConfirmModal
      :open="confirmDeleteOpen"
      title="Delete course completely?"
      :message="`Removing '${courses.currentCourse?.title || courseId}' deletes its course files, isolated environment caches, coding workspaces, and SQLite progress. This cannot be undone.`"
      confirm-label="Delete Course"
      @cancel="confirmDeleteOpen = false"
      @confirm="handleDeleteCurrentCourse"
    />
  </section>
</template>
