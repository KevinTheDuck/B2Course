<script setup lang="ts">
import { computed, onMounted, onUnmounted, ref, watch } from "vue";
import { useRouter } from "vue-router";
import type { ActivityResponse, CourseActivity } from "@b2course/api-client";
import AppIcon from "@/shared/components/AppIcon.vue";
import AppPager from "@/shared/components/AppPager.vue";
import AppSelect from "@/shared/components/AppSelect.vue";
import { createApiClient } from "@/shared/api";
import { useSettingsStore } from "@/features/settings/store";
import ActivityHeatmap from "./ActivityHeatmap.vue";
import { formatHours, formatMinutes, relativeDay, summarize } from "./activity";
import ConfirmModal from "@/shared/components/ConfirmModal.vue";
import { useToastStore } from "@/shared/toast";
import { useVimStore } from "@/features/vim/store";
import CourseSetupModal from "./CourseSetupModal.vue";
import { useCoursesStore } from "./store";
import { useUpdatesStore } from "@/features/updates/store";

const courses = useCoursesStore();
const vim = useVimStore();
const toast = useToastStore();
const router = useRouter();
const settings = useSettingsStore();
const updates = useUpdatesStore();

/** The newer version of a course, if its source has one. */
function courseUpdate(id: string) {
  const s = updates.courseStatus[id];
  return s?.state === "available" ? s : null;
}

function updateTitle(id: string): string {
  const s = courseUpdate(id);
  if (!s) return "";
  return s.latest_subject ? `What's new: ${s.latest_subject}` : "A new version of this course is available";
}

async function handleCourseUpdate(id: string) {
  const res = await updates.updateCourse(id);
  if (!res) return;
  void loadActivity();
  // A newer course can need more tools: offer Set up when it isn't ready any more.
  try {
    const plan = await createApiClient(settings.state.apiBase).getCourseSetup(id);
    if (!plan.ready) envModalTarget.value = { id, title: res.title, installed: res.installed_plugins };
  } catch {
    /* the card's Set up button still works */
  }
}

const gitUrl = ref("");
const gitToken = ref("");
const cloneOpen = ref(false);
const importing = ref(false);
const fileInput = ref<HTMLInputElement | null>(null);
const cursor = ref(0);
const listEl = ref<HTMLElement | null>(null);

const envModalTarget = ref<{ id: string; title: string; installed?: string[] } | null>(null);
const deleteTarget = ref<{ id: string; title: string } | null>(null);

const PAGE_SIZE = 5;

const activity = ref<ActivityResponse | null>(null);
const stats = computed(() => (activity.value ? summarize(activity.value) : null));
const byCourse = computed(() => new Map((activity.value?.courses ?? []).map((c) => [c.course_id, c])));
const hours = computed(() => formatHours(stats.value?.seconds ?? 0));

async function loadActivity() {
  try {
    activity.value = await createApiClient(settings.state.apiBase).getActivity();
  } catch {
    activity.value = null;
  }
}

function pct(a: CourseActivity | undefined): number {
  if (!a || a.steps_total <= 0) return 0;
  return Math.min(100, Math.round((a.steps_done / a.steps_total) * 100));
}

function progressMeta(id: string): string {
  const a = byCourse.value.get(id);
  if (!a) return "";
  const parts: string[] = [];
  if (a.steps_total) parts.push(`${a.steps_done}/${a.steps_total} steps`);
  if (a.seconds) parts.push(formatMinutes(a.seconds));
  if (a.last_active) parts.push(relativeDay(a.last_active, activity.value?.today ?? ""));
  return parts.join(" · ");
}

const query = ref("");
const sortBy = ref<"recent" | "progress" | "title">("recent");
const sortOptions = [
  { value: "recent", label: "Recent" },
  { value: "progress", label: "Progress" },
  { value: "title", label: "Title" },
] as const;

const filtered = computed(() => {
  const q = query.value.trim().toLowerCase();
  const list = courses.courses.filter(
    (c) =>
      !q ||
      c.title.toLowerCase().includes(q) ||
      (c.short_title ?? "").toLowerCase().includes(q) ||
      (c.author ?? "").toLowerCase().includes(q) ||
      (c.language ?? "").toLowerCase().includes(q)
  );
  const act = byCourse.value;
  return [...list].sort((a, b) => {
    if (sortBy.value === "title") return a.title.localeCompare(b.title);
    if (sortBy.value === "progress") return pct(act.get(b.id)) - pct(act.get(a.id)) || a.title.localeCompare(b.title);
    const la = act.get(a.id)?.last_active ?? "";
    const lb = act.get(b.id)?.last_active ?? "";
    return lb.localeCompare(la) || a.title.localeCompare(b.title);
  });
});

const page = ref(1);
const pages = computed(() => Math.max(1, Math.ceil(filtered.value.length / PAGE_SIZE)));
const courseList = computed(() => filtered.value.slice((page.value - 1) * PAGE_SIZE, page.value * PAGE_SIZE));
watch([query, sortBy], () => {
  page.value = 1;
  cursor.value = 0;
});
watch(pages, (n) => {
  if (page.value > n) page.value = n;
});
watch(page, () => {
  cursor.value = 0;
  listEl.value?.scrollIntoView({ block: "start", behavior: "smooth" });
});

const totalChaptersCount = computed(() =>
  courses.courses.reduce((acc, c) => acc + (c.chapter_count || 0), 0)
);

/** Cover accents vary per course so a long library is easy to scan. */
const COVER_SETS = [
  ["#6db5ff", "#ff5de7", "#fefa3d"],
  ["#5be38a", "#6db5ff", "#ff9f5a"],
  ["#ff5de7", "#ffb27a", "#7fe3c4"],
  ["#ff9f5a", "#fefa3d", "#ff6b78"],
  ["#7fe3c4", "#a78bfa", "#6db5ff"],
  ["#a78bfa", "#ff5de7", "#5be38a"],
];
function coverColors(id: string): string[] {
  let h = 0;
  for (const ch of id) h = (h * 31 + ch.charCodeAt(0)) >>> 0;
  return COVER_SETS[h % COVER_SETS.length];
}

async function openStudio(courseId: string) {
  // Load this course first: it picks a chapter that exists here and has content.
  await courses.fetchCourseDetail(courseId);
  const chapterId = courses.currentChapterId;
  if (!chapterId) {
    void router.push(`/courses/${encodeURIComponent(courseId)}`);
    return;
  }
  void router.push(`/courses/${encodeURIComponent(courseId)}/chapters/${encodeURIComponent(chapterId)}`);
}

function openOverview(courseId: string) {
  router.push(`/courses/${encodeURIComponent(courseId)}`);
}

async function handleClone() {
  const url = gitUrl.value.trim();
  if (!url) {
    toast.show("Paste the course's link first", "warn");
    return;
  }
  importing.value = true;
  try {
    const summary = await courses.importGit(url, undefined, gitToken.value.trim());
    gitUrl.value = "";
    gitToken.value = "";
    cloneOpen.value = false;
    envModalTarget.value = { id: summary.id, title: summary.title, installed: summary.installed_plugins };
  } catch (err) {
    toast.show((err as Error).message, "err", 7000);
  } finally {
    importing.value = false;
  }
}

async function handleBundleChange(ev: Event) {
  const input = ev.target as HTMLInputElement;
  const file = input.files?.[0];
  if (!file) return;
  importing.value = true;
  try {
    const summary = await courses.importBundleFile(file);
    envModalTarget.value = { id: summary.id, title: summary.title, installed: summary.installed_plugins };
  } catch (err) {
    toast.show((err as Error).message, "err", 7000);
  } finally {
    importing.value = false;
    input.value = "";
  }
}

async function confirmDeleteCourse() {
  const tgt = deleteTarget.value;
  if (!tgt) return;
  deleteTarget.value = null;
  try {
    await courses.deleteCourse(tgt.id);
    if (cursor.value >= courseList.value.length) {
      cursor.value = Math.max(0, courseList.value.length - 1);
    }
    void loadActivity();
  } catch (err) {
    toast.show(`Couldn't delete the course: ${(err as Error).message}`, "err");
  }
}

onMounted(async () => {
  void loadActivity();
  await courses.fetchCourses();
  if (courses.currentCourseId && courses.courses.some((c) => c.id === courses.currentCourseId)) {
    void courses.fetchCourseDetail(courses.currentCourseId);
  }
  vim.registerPageListActions({
    moveCursor(delta) {
      const n = courseList.value.length;
      if (!n) return;
      cursor.value = Math.max(0, Math.min(n - 1, cursor.value + delta));
      const row = listEl.value?.querySelector(`[data-card-idx="${cursor.value}"]`) as HTMLElement | null;
      row?.scrollIntoView({ block: "nearest" });
    },
    jumpCursor(edge) {
      const n = courseList.value.length;
      if (!n) return;
      cursor.value = edge === "top" ? 0 : n - 1;
      const row = listEl.value?.querySelector(`[data-card-idx="${cursor.value}"]`) as HTMLElement | null;
      row?.scrollIntoView({ block: "nearest" });
    },
    activateSelected() {
      const item = courseList.value[cursor.value];
      if (item) openOverview(item.id);
    },
  });
});

onUnmounted(() => {
  vim.registerPageListActions(null);
});
</script>

<template>
  <section class="page">
    <header class="page-header lib-head stagger">
      <div>
        <div class="eyebrow">Library</div>
        <div style="display: flex; align-items: baseline; gap: 12px; flex-wrap: wrap">
          <h1 class="h1">Your courses</h1>
          <span class="label mono">
            {{ courses.courses.length }} {{ courses.courses.length === 1 ? "course" : "courses" }} ·
            {{ totalChaptersCount }} chapters
          </span>
        </div>
      </div>

      <div class="lib-actions">
        <input
          ref="fileInput"
          type="file"
          accept=".b2c,.zip"
          style="display: none"
          @change="handleBundleChange"
        />
        <button type="button" class="btn sm" :disabled="importing" title="Open a course file (.b2c)" @click="fileInput?.click()">
          <AppIcon name="upload" :size="14" />
          Open file
        </button>
        <button
          type="button"
          class="btn sm"
          :class="{ 'btn-primary': cloneOpen }"
          @click="cloneOpen = !cloneOpen"
        >
          <AppIcon name="plus" :size="14" />
          Add from link
        </button>
        <button type="button" class="btn sm" @click="router.push('/pipeline')">
          Book to course
          <AppIcon name="arrow" :size="13" />
        </button>
      </div>
    </header>

    <Transition leave-active-class="leave-pop">
    <div v-if="cloneOpen" class="panel pop lib-clone-bar">
      <input
        v-model="gitUrl"
        class="input mono"
        aria-label="Course link"
        placeholder="Course link, e.g. https://github.com/user/course"
        @keydown.enter="handleClone"
      />
      <input
        v-model="gitToken"
        class="input mono lib-token"
        type="password"
        autocomplete="off"
        spellcheck="false"
        aria-label="Access token (private courses only)"
        placeholder="Access token (private only)"
        title="Only needed for private courses. It isn't saved."
        @keydown.enter="handleClone"
      />
      <button type="button" class="btn sm btn-primary" :disabled="importing" @click="handleClone">
        <span v-if="importing" class="spinner" />
        Add
      </button>
      <button type="button" class="icon-sm" aria-label="Cancel" @click="cloneOpen = false">
        <AppIcon name="close" :size="14" />
      </button>
    </div>
    </Transition>

    <section v-if="courses.courses.length > 0" class="lib-overview stagger" aria-label="Your learning">
      <div class="lib-stats">
        <div class="panel lib-stat">
          <span class="lib-stat-k">Time learned</span>
          <span class="lib-stat-v">{{ hours.value }}<small>{{ hours.unit }}</small></span>
          <span class="lib-stat-s">{{ formatMinutes(stats?.secondsWeek ?? 0) }} this week</span>
        </div>
        <div class="panel lib-stat">
          <span class="lib-stat-k">Streak</span>
          <span class="lib-stat-v">{{ stats?.streak ?? 0 }}<small>{{ stats?.streak === 1 ? "day" : "days" }}</small></span>
          <span class="lib-stat-s">Best {{ stats?.bestStreak ?? 0 }}</span>
        </div>
        <div class="panel lib-stat">
          <span class="lib-stat-k">Steps done</span>
          <span class="lib-stat-v">{{ stats?.steps ?? 0 }}</span>
          <span class="lib-stat-s">+{{ stats?.stepsWeek ?? 0 }} this week</span>
        </div>
        <div class="panel lib-stat">
          <span class="lib-stat-k">Completed</span>
          <span class="lib-stat-v">{{ stats?.completed ?? 0 }}<small>/ {{ courses.courses.length }}</small></span>
          <span class="lib-stat-s">{{ stats?.inProgress ?? 0 }} in progress</span>
        </div>
      </div>
      <div class="panel lib-activity">
        <div class="lib-activity-head">
          <span class="lib-stat-k">Activity</span>
          <span class="label mono">{{ stats?.activeDays ?? 0 }} active {{ stats?.activeDays === 1 ? "day" : "days" }}</span>
        </div>
        <ActivityHeatmap :days="activity?.days ?? []" :today="activity?.today ?? ''" />
      </div>
    </section>

    <div v-if="courses.courses.length > PAGE_SIZE" class="lib-toolbar">
      <label class="lib-search">
        <AppIcon name="search" :size="14" />
        <input v-model="query" class="input" placeholder="Search courses" aria-label="Search courses" data-keys-own />
      </label>
      <AppSelect v-model="sortBy" :options="sortOptions" size="sm" aria-label="Sort courses" />
    </div>

    <div ref="listEl" class="lib-list stagger">
      <div v-if="courses.loadingList && courseList.length === 0" class="panel" style="padding: 24px">
        <div style="display: flex; align-items: center; gap: 10px" class="muted">
          <span class="spinner" /> Loading courses…
        </div>
      </div>

      <div v-else-if="courses.courses.length > 0 && courseList.length === 0" class="panel empty" style="padding: 32px">
        No courses match “{{ query }}”.
      </div>

      <div v-else-if="!courses.loadingList && courseList.length === 0" class="panel empty" style="padding: 32px">
        No courses yet. Open a course file, add one from a link, or turn a book into a course.
      </div>

      <article
        v-for="(c, idx) in courseList"
        :key="c.id"
        :data-card-idx="idx"
        class="panel course-card"
        :class="{ 'kbd-sel': idx === cursor }"
      >
        <div class="cover" aria-hidden="true">
          <span
            class="b b1"
            :style="{ width: '210px', height: '210px', left: '-50px', top: '0px', background: `radial-gradient(circle, ${coverColors(c.id)[0]} 0%, transparent 70%)`, opacity: 0.78 }"
          />
          <span
            class="b b2"
            :style="{ width: '190px', height: '190px', right: '-60px', top: '70px', background: `radial-gradient(circle, ${coverColors(c.id)[1]} 0%, transparent 70%)`, opacity: 0.65 }"
          />
          <span
            class="b"
            :style="{ width: '130px', height: '130px', left: '40px', bottom: '-40px', background: `radial-gradient(circle, ${coverColors(c.id)[2]} 0%, transparent 70%)`, opacity: 0.5 }"
          />
          <span v-if="pct(byCourse.get(c.id)) === 100" class="cover-badge">
            <AppIcon name="check" :size="12" /> Done
          </span>
          <div class="cover-t">
            <div class="mono" style="font-size: 12px; opacity: 0.78">
              {{ c.language || "Course" }}
            </div>
            <div style="font-size: 26px; font-weight: 500; letter-spacing: -0.02em; line-height: 1.12">
              {{ c.short_title || c.title }}
            </div>
          </div>
        </div>

        <div class="course-body">
          <div>
            <h2 style="margin: 0 0 4px; font-size: 1.3em; font-weight: 500; line-height: 1.25">
              {{ c.title }}
            </h2>
            <div class="muted" style="font-size: 0.88em; font-weight: 300">
              {{ c.author || "B2Course" }} · {{ c.chapter_count }} chapters · v{{ c.version }}
            </div>
          </div>

          <div v-if="courseUpdate(c.id)" class="chips">
            <span class="chip info" :title="updateTitle(c.id)">Update available</span>
          </div>

          <p class="muted clamp" style="margin: 0; font-size: 0.88em; line-height: 1.5">
            {{ c.description }}
          </p>

          <div v-if="byCourse.get(c.id)?.steps_done || byCourse.get(c.id)?.seconds" class="course-progress">
            <div class="course-progress-meta">
              <span class="muted">{{ progressMeta(c.id) }}</span>
              <span v-if="byCourse.get(c.id)?.steps_total" class="mono">{{ pct(byCourse.get(c.id)) }}%</span>
            </div>
            <div class="bar"><span :style="{ width: `${pct(byCourse.get(c.id))}%` }" /></div>
          </div>

          <div class="course-actions">
            <div class="course-actions-main">
              <button type="button" class="btn sm btn-primary" @click="openStudio(c.id)">
                {{ byCourse.get(c.id)?.steps_done ? "Continue" : "Start" }}
                <AppIcon name="arrow" :size="13" />
              </button>
              <button type="button" class="btn sm" @click="openOverview(c.id)">Overview</button>
            </div>
            <div class="course-actions-util">
              <button
                v-if="courseUpdate(c.id)"
                type="button"
                class="btn xs btn-ghost"
                :title="updateTitle(c.id)"
                :disabled="!!updates.updatingCourse"
                @click="handleCourseUpdate(c.id)"
              >
                <span v-if="updates.updatingCourse === c.id" class="spinner" />
                <AppIcon v-else name="refresh" :size="13" />
                Update
              </button>
              <button
                type="button"
                class="btn xs btn-ghost"
                title="Set up what this course needs"
                @click="envModalTarget = { id: c.id, title: c.title }"
              >
                <AppIcon name="runner" :size="13" />
                Set up
              </button>
              <a
                class="btn xs btn-ghost"
                title="Save this course as a file you can share"
                :href="courses.exportCourseUrl(c.id)"
                :download="`${c.id}.b2c`"
              >
                <AppIcon name="download" :size="13" />
                Export
              </a>
              <button
                type="button"
                class="btn xs btn-ghost btn-danger"
                title="Delete course"
                @click="deleteTarget = { id: c.id, title: c.title }"
              >
                <AppIcon name="trash" :size="13" />
                Delete
              </button>
            </div>
          </div>
        </div>
      </article>
    </div>

    <AppPager v-model:page="page" :pages="pages" class="lib-pager" />

    <CourseSetupModal
      :open="!!envModalTarget"
      :course-id="envModalTarget?.id || ''"
      :course-title="envModalTarget?.title"
      show-open
      :installed-plugins="envModalTarget?.installed"
      @close="envModalTarget = null"
      @open-course="(id) => { envModalTarget = null; openOverview(id); }"
    />

    <ConfirmModal
      :open="!!deleteTarget"
      title="Delete course?"
      :message="`Deletes '${deleteTarget?.title || ''}' with your code and progress in it. This can't be undone.`"
      confirm-label="Delete"
      @cancel="deleteTarget = null"
      @confirm="confirmDeleteCourse"
    />
  </section>
</template>
