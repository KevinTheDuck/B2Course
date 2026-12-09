<script setup lang="ts">
import { computed, onMounted, ref, watch } from "vue";
import { useRouter } from "vue-router";
import type {
  BoardChapter,
  CourseBoardResponse,
  ValidateChapterResponse,
  WritingStyleOption,
} from "@b2course/api-client";
import AppIcon from "@/shared/components/AppIcon.vue";
import SegmentedControl from "@/shared/components/SegmentedControl.vue";
import AppSelect from "@/shared/components/AppSelect.vue";
import AppPager from "@/shared/components/AppPager.vue";
import { createApiClient } from "@/shared/api";
import { useCoursesStore } from "@/features/courses/store";
import { useSettingsStore } from "@/features/settings/store";
import { useAgentStore } from "@/features/agents/store";
import { useToastStore } from "@/shared/toast";
import { usePipelineStore } from "./store";

const router = useRouter();
const courses = useCoursesStore();
const pipeline = usePipelineStore();
const agent = useAgentStore();
const toast = useToastStore();
const settings = useSettingsStore();
const client = () => createApiClient(settings.state.apiBase);

type Tab = "courses" | "new" | "mcp";
const tab = ref<Tab>("courses");

// ---------------------------------------------------------------- Courses (board)
const courseId = ref("");
const board = ref<CourseBoardResponse | null>(null);
const styles = ref<WritingStyleOption[]>([]);
const query = ref("");
const busyStyle = ref(false);


const chapters = computed(() => {
  const q = query.value.trim().toLowerCase();
  const list = board.value?.chapters ?? [];
  return q ? list.filter((c) => c.title.toLowerCase().includes(q) || c.id.includes(q)) : list;
});

const CH_PAGE = 12;
const chPage = ref(1);
const chPages = computed(() => Math.max(1, Math.ceil(chapters.value.length / CH_PAGE)));
const pagedChapters = computed(() => chapters.value.slice((chPage.value - 1) * CH_PAGE, chPage.value * CH_PAGE));
watch([courseId, query], () => {
  chPage.value = 1;
});
watch(chPages, (n) => {
  if (chPage.value > n) chPage.value = n;
});

const progress = computed(() => {
  const list = board.value?.chapters ?? [];
  const drafted = list.filter((c) => c.status !== "not_started").length;
  return `${drafted}/${list.length} drafted`;
});

async function loadBoard() {
  if (!courseId.value) return;
  try {
    board.value = await client().getCourseBoard(courseId.value);
  } catch (err) {
    toast.show((err as Error).message, "err");
  }
}

async function setStyle(id: string) {
  busyStyle.value = true;
  try {
    await client().setCourseStyle(courseId.value, id);
    await loadBoard();
    toast.show("Style updated", "ok", 1200);
  } catch (err) {
    toast.show((err as Error).message, "err");
  } finally {
    busyStyle.value = false;
  }
}

async function focusCourse() {
  if (courses.currentCourseId !== courseId.value) await courses.fetchCourseDetail(courseId.value);
}

async function convert(ch: BoardChapter) {
  await focusCourse();
  const book = board.value?.book_id;
  const src = book ? ` from book "${book}" (get_source_chapter)` : "";
  agent.openPanel("author", {
    prefill: `Convert chapter ${ch.id}${src}. Follow the course writing style exactly, add checks and labs, validate, then commit_unit.`,
  });
}

async function revise(ch: BoardChapter) {
  await focusCourse();
  agent.openPanel("author", { prefill: `In chapter ${ch.id}: ` });
}

/** Last test result per chapter: lesson format checks + every lab's tests. Kept per course. */
interface TestResult {
  ok: boolean;
  issues: string[];
  at: number;
}
const tests = ref<Record<string, TestResult>>({});
const openIssues = ref<string | null>(null);
const testsKey = () => `b2course.boardTests.${courseId.value}`;

function loadTests() {
  try {
    tests.value = JSON.parse(localStorage.getItem(testsKey()) || "{}");
  } catch {
    tests.value = {};
  }
}

function toResult(res: ValidateChapterResponse): TestResult {
  const issues = res.issues?.length
    ? res.issues.map((i) => i.message)
    : [...res.errors, ...res.warnings];
  if (!res.ok && !issues.length) {
    for (const c of res.exercise_checks) if (!c.ok) issues.push(`Lab ${c.exercise_id} [${c.profile}] failed its tests`);
  }
  return { ok: res.ok && issues.length === 0, issues, at: Date.now() };
}

async function runTest(ch: BoardChapter) {
  const res = await pipeline.validateChapter(courseId.value, ch.id);
  if (!res) return;
  const r = toResult(res);
  tests.value = { ...tests.value, [ch.id]: r };
  openIssues.value = r.ok ? null : ch.id;
  try {
    localStorage.setItem(testsKey(), JSON.stringify(tests.value));
  } catch {
    /* storage full or unavailable */
  }
}

function testedAgo(at: number) {
  const m = Math.round((Date.now() - at) / 60000);
  return m < 1 ? "just now" : m < 60 ? `${m} min ago` : m < 1440 ? `${Math.round(m / 60)} h ago` : `${Math.round(m / 1440)} d ago`;
}

async function fixIssues(ch: BoardChapter) {
  const r = tests.value[ch.id];
  if (!r) return;
  await focusCourse();
  const lines = r.issues.slice(0, 12).map((e) => `- ${e}`);
  agent.openPanel("author", { prefill: `Fix these issues in chapter ${ch.id}:\n${lines.join("\n")}` });
}

function open(ch: BoardChapter) {
  void router.push(`/courses/${encodeURIComponent(courseId.value)}/chapters/${encodeURIComponent(ch.id)}`);
}

watch(courseId, () => {
  loadTests();
  openIssues.value = null;
  void loadBoard();
});
// Refresh the board after the assistant finishes a turn (chapters may have been converted).
watch(
  () => agent.running,
  (r, was) => {
    if (was && !r) void loadBoard();
  }
);

// ---------------------------------------------------------------- New course
const courseOptions = computed(() => courses.courses.map((c) => ({ value: c.id, label: c.title })));
const styleOptions = computed(() => styles.value.map((st) => ({ value: st.id, label: st.name })));
const newBook = ref("");
const bookChoices = computed(() => [
  { id: "", title: "Blank course", meta: "" },
  ...pipeline.books.map((b) => ({
    id: b.book_id,
    title: b.title.replace(/\.(pdf|md|markdown)$/i, ""),
    meta: `${b.chapters.length} ch${b.total_pages ? ` · ${b.total_pages} p` : ""}`,
  })),
]);
const ingestPath = ref("");
const newTitle = ref("");
const newId = ref("");
const creating = ref(false);

function slug(s: string) {
  return s.toLowerCase().replace(/[^a-z0-9]+/g, "-").replace(/^-+|-+$/g, "").slice(0, 60);
}
watch(newTitle, (t) => {
  newId.value = slug(t);
});
watch(newBook, (b) => {
  const book = pipeline.books.find((x) => x.book_id === b);
  if (book && !newTitle.value) newTitle.value = book.title.replace(/\.(pdf|md)$/i, "");
});

async function ingest() {
  const p = ingestPath.value.trim();
  if (!p) return;
  const res = await pipeline.ingestBook(p);
  newBook.value = res.book_id;
  ingestPath.value = "";
}

async function create() {
  if (!newId.value) return;
  creating.value = true;
  try {
    // No kind or style to pick: the assistant decides the kind (reusing or building a plugin),
    // and an enabled writing-style plugin applies automatically.
    await client().createCourse({
      course_id: newId.value,
      title: newTitle.value || newId.value,
      kit_id: "",
      book_id: newBook.value || undefined,
    });
    await courses.fetchCourses();
    courseId.value = newId.value;
    tab.value = "courses";
    await courses.fetchCourseDetail(newId.value);
    agent.openPanel("author");
    await agent.newConversation();
    await agent.send(
      newBook.value
        ? "Set up this course: decide its kind (reuse an installed one, or build a plugin only if none fits), then convert the first chapter of the book."
        : "Set up this course: decide its kind (reuse an installed one, or build a plugin only if none fits)."
    );
  } catch (err) {
    toast.show((err as Error).message, "err");
  } finally {
    creating.value = false;
  }
}

async function reloadStyles() {
  styles.value = (await client().listWritingStyles()).options;
}
// Accepted plugin changes may add or remove writing styles.
watch(() => agent.pluginsChanged, () => void reloadStyles());

// ---------------------------------------------------------------- Own agent (MCP)
const mcpConfigJson = computed(() => {
  const cfg = pipeline.config;
  const coursesDir = cfg?.courses_dir || "/path/to/B2Course/courses";
  const root = coursesDir.endsWith("/courses") ? coursesDir.slice(0, -"/courses".length) : "";
  const command =
    cfg?.executable_path || (root ? `${root}/backend/zig-out/bin/b2course` : "b2course");
  return JSON.stringify(
    {
      mcpServers: {
        b2course: {
          command,
          args: [
            "mcp",
            "--courses-dir", coursesDir,
            "--plugins-dir", cfg?.plugins_dir || "/path/to/B2Course/plugins",
            "--sources-dir", cfg?.sources_dir || "/path/to/B2Course/sources",
            "--data-dir", cfg?.data_dir || "/path/to/data",
          ],
        },
      },
    },
    null,
    2
  );
});

async function copy(text: string) {
  try {
    await navigator.clipboard.writeText(text);
    toast.show("Copied", "ok", 1200);
  } catch {
    toast.show("Copy failed", "err");
  }
}

onMounted(async () => {
  await Promise.all([pipeline.refreshAll(), courses.fetchCourses()]);
  styles.value = (await client().listWritingStyles()).options;
  const validCurrent = courses.courses.some((c) => c.id === courses.currentCourseId)
    ? courses.currentCourseId
    : "";
  courseId.value = validCurrent || courses.courses[0]?.id || "";
  if (!courses.courses.length) tab.value = "new";
});
</script>

<template>
  <section class="page author">
    <header class="page-header author-head stagger">
      <div>
        <div class="eyebrow">Authoring</div>
        <h1 class="h1">Author</h1>
      </div>
      <SegmentedControl
        v-model="tab"
        :options="[
          { value: 'courses', label: 'Courses' },
          { value: 'new', label: 'New' },
          { value: 'mcp', label: 'Own agent' },
        ]"
        aria-label="Authoring"
      />
    </header>

    <div class="author-body stagger">
      <!-- COURSES -->
      <div v-if="tab === 'courses'" class="panel author-board">
        <div class="ab-bar">
          <AppSelect v-model="courseId" class="ab-course" :options="courseOptions" aria-label="Course" />
          <AppSelect
            v-if="styles.length > 1"
            class="ab-style"
            :model-value="board?.style.plugin_id ?? ''"
            :options="styleOptions"
            :disabled="busyStyle || !board"
            aria-label="Writing style"
            @update:model-value="setStyle"
          />
          <input v-model="query" class="input ab-filter" placeholder="Filter" aria-label="Filter chapters" />
          <span class="muted mono ab-progress">{{ progress }}</span>
        </div>

        <ul class="ab-list">
          <li v-for="ch in pagedChapters" :key="ch.id" class="ab-row" :class="{ empty: ch.status === 'not_started' }">
            <span class="mono ab-num">{{ String(ch.number).padStart(2, "0") }}</span>
            <button type="button" class="ab-title" :disabled="ch.status === 'not_started'" @click="open(ch)">
              {{ ch.title }}
            </button>
            <span class="ab-actions">
              <span v-if="ch.open_comments" class="chip warn" :title="`${ch.open_comments} open notes`">
                <AppIcon name="notes" :size="11" /> {{ ch.open_comments }}
              </span>
              <template v-if="ch.status === 'not_started'">
                <button type="button" class="btn xs" @click="convert(ch)">
                  <AppIcon name="spark" :size="12" /> Convert
                </button>
              </template>
              <template v-else>
                <span
                  v-if="tests[ch.id] && pipeline.validatingChapterId !== ch.id"
                  class="ab-result"
                  :title="`Tested ${testedAgo(tests[ch.id].at)}`"
                >
                  <span v-if="tests[ch.id].ok" class="chip ok"><AppIcon name="check" :size="11" /> Passed</span>
                  <button
                    v-else
                    type="button"
                    class="chip err ab-issues-btn"
                    :aria-expanded="openIssues === ch.id"
                    @click="openIssues = openIssues === ch.id ? null : ch.id"
                  >
                    {{ tests[ch.id].issues.length }} issue{{ tests[ch.id].issues.length === 1 ? "" : "s" }}
                  </button>
                </span>
                <button
                  type="button"
                  class="btn xs ab-test"
                  :disabled="!!pipeline.validatingChapterId"
                  title="Check the lesson format and run every lab's tests"
                  @click="runTest(ch)"
                >
                  <template v-if="pipeline.validatingChapterId === ch.id"><span class="spinner" /> Testing…</template>
                  <template v-else>Test</template>
                </button>
                <button type="button" class="icon-sm" title="Edit with assistant" aria-label="Edit with assistant" @click="revise(ch)">
                  <AppIcon name="spark" :size="14" />
                </button>
              </template>
            </span>
            <div v-if="openIssues === ch.id && tests[ch.id] && !tests[ch.id].ok" class="ab-val">
              <ul class="ab-issue-list">
                <li v-for="(m, i) in tests[ch.id].issues.slice(0, 6)" :key="i" class="mono">{{ m }}</li>
                <li v-if="tests[ch.id].issues.length > 6" class="muted">+{{ tests[ch.id].issues.length - 6 }} more</li>
              </ul>
              <button type="button" class="btn xs" @click="fixIssues(ch)">
                <AppIcon name="spark" :size="12" /> Fix
              </button>
            </div>
          </li>
        </ul>
        <AppPager v-model:page="chPage" :pages="chPages" class="ab-pager" />
      </div>

      <!-- NEW COURSE -->
      <form v-else-if="tab === 'new'" class="author-new" @submit.prevent="create">
        <section class="panel an-books">
          <h2 class="an-h">Book</h2>
          <ul class="an-book-list" role="listbox" aria-label="Book">
            <li v-for="b in bookChoices" :key="b.id">
              <button
                type="button"
                class="an-book"
                :class="{ on: newBook === b.id }"
                role="option"
                :aria-selected="newBook === b.id"
                @click="newBook = b.id"
              >
                <AppIcon :name="b.id ? 'reader' : 'plus'" :size="16" />
                <span class="an-book-title">{{ b.title }}</span>
                <span class="mono an-book-meta">{{ b.meta }}</span>
              </button>
            </li>
          </ul>
          <div class="an-inline">
            <input v-model="ingestPath" class="input mono" placeholder="/path/to/book.pdf or .md" aria-label="Book file" />
            <button type="button" class="btn" :disabled="!ingestPath.trim() || pipeline.ingesting" @click="ingest">
              <span v-if="pipeline.ingesting" class="spinner" />
              <AppIcon v-else name="upload" :size="14" /> Import
            </button>
          </div>
        </section>

        <section class="panel an-course">
          <h2 class="an-h">Course</h2>
          <input v-model="newTitle" class="input" placeholder="Course title" aria-label="Course title" />
          <span class="mono an-id" :title="'Course id: ' + newId">{{ newId || "course-id" }}</span>
          <ol class="an-steps">
            <li><span class="an-step-n">1</span>Picks a course type</li>
            <li><span class="an-step-n">2</span>{{ newBook ? "Converts chapter 1" : "Sets up the course" }}</li>
            <li><span class="an-step-n">3</span>You review</li>
          </ol>
          <button type="submit" class="btn btn-primary an-create" :disabled="!newId || creating">
            <span v-if="creating" class="spinner" />
            <AppIcon v-else name="spark" :size="14" /> Create
          </button>
        </section>
      </form>

      <!-- OWN AGENT -->
      <div v-else class="panel author-mcp">
        <p class="muted">Add this MCP server to Claude Code, Codex, Cursor or another agent.</p>
        <p v-if="pipeline.config?.install_kind === 'appimage'" class="muted" style="font-size: 0.85em">
          Note: this AppImage unpacks to a temporary mount path while open; for persistent external MCP use, point
          <span class="mono">command</span> to a standalone <span class="mono">b2course</span> CLI binary.
        </p>
        <pre class="author-prompt-box mono">{{ mcpConfigJson }}</pre>
        <button type="button" class="btn sm" @click="copy(mcpConfigJson)">
          <AppIcon name="copy" :size="13" /> Copy
        </button>
      </div>
    </div>
  </section>
</template>

<style scoped>
.author-head { display: flex; align-items: flex-end; justify-content: space-between; gap: 14px; flex-wrap: wrap; }
.author-body { margin-top: 18px; }
.author-board { padding: 6px 0 4px; }
.ab-bar { display: flex; flex-wrap: wrap; align-items: center; gap: 8px; padding: 8px 14px 12px; border-bottom: 1px solid var(--line); }
.ab-course { flex: 1 1 260px; }
.ab-style { flex: 0 1 220px; }
.ab-filter { flex: 0 1 170px; height: calc(36px * var(--d)); }
.ab-progress { margin-left: auto; font-size: 0.78em; color: var(--fg-3); white-space: nowrap; }
.ab-list { list-style: none; margin: 0; padding: 4px 0; }
.ab-pager { padding: 6px 14px 8px; border-top: 1px solid var(--line); }
.ab-row {
  display: grid;
  grid-template-columns: 30px minmax(0, 1fr) auto;
  align-items: center;
  gap: 10px;
  min-height: 44px;
  padding: 4px 14px;
  font-size: 0.93em;
  transition: background-color 0.16s;
}
.ab-row:hover { background: var(--hover); }
.ab-num { font-size: 0.82em; color: var(--fg-3); }
.ab-title {
  min-width: 0;
  overflow: hidden;
  text-overflow: ellipsis;
  white-space: nowrap;
  text-align: left;
  border: 0;
  background: none;
  color: var(--fg);
  font: inherit;
  cursor: pointer;
  padding: 0;
}
.ab-row.empty .ab-title { color: var(--fg-3); cursor: default; }
.ab-actions { display: inline-flex; align-items: center; gap: 4px; }
.ab-val { grid-column: 2 / -1; display: flex; align-items: flex-start; gap: 10px; min-width: 0; padding: 2px 0 8px; }
.ab-issue-list { flex: 1; min-width: 0; margin: 0; padding: 0; list-style: none; display: grid; gap: 3px; font-size: 0.78em; color: var(--fg-2); }
.ab-issue-list li { overflow: hidden; text-overflow: ellipsis; white-space: nowrap; }
.ab-result { display: inline-flex; }
.ab-issues-btn { cursor: pointer; font: inherit; font-size: 0.8em; }
.ab-test { min-width: 52px; }

.author-new { display: grid; grid-template-columns: minmax(0, 1.5fr) minmax(280px, 1fr); gap: 14px; align-items: start; }
@media (max-width: 860px) { .author-new { grid-template-columns: 1fr; } }
.an-books, .an-course { padding: 16px; display: grid; gap: 10px; }
.an-book-list { list-style: none; margin: 0; padding: 0; display: grid; gap: 6px; max-height: 360px; overflow-y: auto; }
.an-book {
  width: 100%;
  display: grid;
  grid-template-columns: 18px minmax(0, 1fr) auto;
  align-items: center;
  gap: 10px;
  padding: 10px 12px;
  border-radius: var(--r-md);
  border: 1px solid var(--line);
  background: var(--panel-2);
  color: var(--fg-2);
  font: inherit;
  font-size: 0.9em;
  text-align: left;
  cursor: pointer;
  transition: border-color 0.18s, background-color 0.18s, color 0.18s;
}
.an-book:hover { border-color: var(--line-2); color: var(--fg); }
.an-book.on { border-color: var(--fg-2); background: var(--panel-3); color: var(--fg); }
.an-book-title { min-width: 0; overflow: hidden; text-overflow: ellipsis; white-space: nowrap; }
.an-book-meta { font-size: 0.82em; color: var(--fg-3); white-space: nowrap; }
.an-id { font-size: 0.8em; color: var(--fg-3); overflow: hidden; text-overflow: ellipsis; white-space: nowrap; margin-top: -4px; }
.an-steps { list-style: none; margin: 6px 0 2px; padding: 12px 0 0; border-top: 1px solid var(--line); display: grid; gap: 8px; font-size: 0.86em; color: var(--fg-2); }
.an-steps li { display: flex; align-items: center; gap: 10px; }
.an-step-n {
  display: inline-grid;
  place-items: center;
  width: 20px;
  height: 20px;
  border-radius: 50%;
  border: 1px solid var(--line-2);
  font-family: var(--font-code);
  font-size: 0.78em;
  color: var(--fg-3);
}
.an-create { justify-self: stretch; margin-top: 4px; }
.an-h { margin: 0 0 2px; font-size: 0.8em; font-weight: 500; color: var(--fg-3); text-transform: none; letter-spacing: 0.01em; }
.an-inline { display: flex; gap: 8px; }
.an-inline .input { flex: 1; min-width: 0; }

.author-mcp { padding: 16px; display: grid; gap: 10px; justify-items: start; }
.author-mcp p { margin: 0; }
.author-mcp pre { width: 100%; }
</style>
