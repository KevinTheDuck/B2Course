<script setup lang="ts">
import { computed, onMounted, onUnmounted, ref, watch } from "vue";
import type { CourseSetupJob, CourseSetupPlan, SetupStep } from "@b2course/api-client";
import AppIcon from "@/shared/components/AppIcon.vue";
import ConfirmModal from "@/shared/components/ConfirmModal.vue";
import { useToastStore } from "@/shared/toast";
import { useCoursesStore } from "./store";
import { usePluginsStore } from "@/features/plugins/store";

/**
 * Everything a course needs, as one list with one button: the tools B2Course downloads, Apple's
 * Command Line Tools when needed, software the learner installs, the course's setup commands and
 * the runner's preparation. Setting up runs them all in one job with one progress bar.
 */
const props = defineProps<{
  open: boolean;
  courseId: string;
  courseTitle?: string;
  /** Show "Open" once ready (library and import). */
  showOpen?: boolean;
  /** Plugins an imported course carried and that were installed with it. */
  installedPlugins?: string[];
}>();

const emit = defineEmits<{
  (e: "close"): void;
  (e: "open-course", courseId: string): void;
  (e: "updated", ready: boolean): void;
}>();

const courses = useCoursesStore();
const toast = useToastStore();
const pluginsStore = usePluginsStore();

/** The plugins that came with the course, by their names. */
const addedNames = computed(() =>
  (props.installedPlugins ?? []).map((id) => pluginsStore.plugins.find((p) => p.id === id)?.name || id).join(", ")
);

const plan = ref<CourseSetupPlan | null>(null);
const job = ref<CourseSetupJob | null>(null);
const loading = ref(false);
const errorMsg = ref("");
const moreOpen = ref(false);
const freeOpen = ref(false);
const freeWorkspaces = ref(false);
const freeing = ref(false);
let pollTimer: ReturnType<typeof setTimeout> | null = null;

const running = computed(() => job.value?.state === "running");
const steps = computed<SetupStep[]>(() => job.value?.steps ?? plan.value?.steps ?? []);
const ready = computed(() => (job.value && !running.value ? job.value.ready : !!plan.value?.ready));
const failed = computed(() => job.value?.state === "failed");
const downloadBytes = computed(() => plan.value?.total ?? 0);

function formatSize(bytes: number): string {
  if (!bytes) return "";
  if (bytes < 1024 * 1024) return `${Math.max(1, Math.round(bytes / 1024))} KB`;
  if (bytes < 1024 * 1024 * 1024) return `${Math.round(bytes / (1024 * 1024))} MB`;
  return `${(bytes / (1024 * 1024 * 1024)).toFixed(1)} GB`;
}

/** What this row will do, is doing, or did. */
function rowText(s: SetupStep): string {
  if (s.state === "failed") return s.message || "Failed";
  if (s.state === "skipped") return s.message || "Skipped";
  if (s.state === "waiting") return s.message;
  switch (s.kind) {
    case "tool":
      if (s.state === "done") return "Installed";
      if (s.state === "running") {
        if (s.phase === "verify") return "Checking";
        if (s.phase === "extract") return "Installing";
        if (s.phase === "download" && s.total) return `Downloading ${Math.floor((100 * s.received) / s.total)}%`;
        return "Starting";
      }
      return s.total ? `Download ${formatSize(s.total)}` : "Download";
    case "os_component":
      return s.state === "done" ? "Installed" : "Opens Apple's installer";
    case "manual":
      return s.state === "done" ? "Found" : "Install it yourself";
    case "command":
      if (s.state === "done") return "Done";
      return s.state === "running" ? "Running" : "Runs";
    case "prepare":
      if (s.state === "done") return "Ready";
      return s.state === "running" ? "Getting ready" : "Gets the course ready";
  }
  return "";
}

function rowClass(s: SetupStep): string {
  if (s.state === "done") return "ok";
  if (s.state === "failed") return "err";
  if (s.state === "waiting" || s.state === "skipped") return "warn";
  return "";
}

const progress = computed(() => {
  const j = job.value;
  if (!j) return { pct: 0, text: "" };
  const done = j.steps.filter((s) => s.state === "done" || s.state === "failed" || s.state === "skipped").length;
  if (j.total > 0 && j.received < j.total) {
    return {
      pct: (100 * j.received) / j.total,
      text: `Downloading ${formatSize(j.received) || "0 MB"} of ${formatSize(j.total)}`,
    };
  }
  const n = Math.max(1, j.steps.length);
  return { pct: (100 * done) / n, text: `Step ${Math.min(done + 1, n)} of ${n}` };
});

const setupLabel = computed(() => {
  if (failed.value) return "Retry";
  return downloadBytes.value ? `Set up · ${formatSize(downloadBytes.value)}` : "Set up";
});

async function refresh() {
  if (!props.courseId) return;
  loading.value = true;
  errorMsg.value = "";
  try {
    plan.value = await courses.getSetupPlan(props.courseId);
    emit("updated", plan.value.ready);
    if (plan.value.job_id && !running.value) void follow(plan.value.job_id);
  } catch (err) {
    errorMsg.value = (err as Error).message;
  } finally {
    loading.value = false;
  }
}

function stopPolling() {
  if (pollTimer) clearTimeout(pollTimer);
  pollTimer = null;
}

async function follow(jobId: number) {
  stopPolling();
  try {
    job.value = await courses.getSetupJob(jobId);
  } catch (err) {
    errorMsg.value = (err as Error).message;
    return;
  }
  if (job.value.state === "running") {
    pollTimer = setTimeout(() => void follow(jobId), 700);
    return;
  }
  const ok = job.value.ready;
  toast.show(ok ? "Course is ready" : "Setup didn't finish. See what's left in the list.", ok ? "ok" : "warn");
  emit("updated", ok);
  // Keep the finished job's messages on screen; the plan refreshes the sizes.
  try {
    plan.value = await courses.getSetupPlan(props.courseId);
  } catch {
    /* the job result is still shown */
  }
}

async function setUp() {
  errorMsg.value = "";
  try {
    const { job_id } = await courses.startSetup(props.courseId);
    await follow(job_id);
  } catch (err) {
    errorMsg.value = (err as Error).message;
  }
}

async function recheck() {
  moreOpen.value = false;
  if (running.value) return;
  job.value = null;
  await refresh();
}

function askFree() {
  moreOpen.value = false;
  freeWorkspaces.value = false;
  freeOpen.value = true;
}

async function freeSpace() {
  freeOpen.value = false;
  freeing.value = true;
  try {
    const res = await courses.cleanupEnvironment(props.courseId, freeWorkspaces.value);
    toast.show(`Freed ${formatSize(res.freed_bytes) || "0 MB"}`, "ok");
    job.value = null;
    await refresh();
  } catch (err) {
    toast.show(`Couldn't free space: ${(err as Error).message}`, "err");
  } finally {
    freeing.value = false;
  }
}

function onKeydown(ev: KeyboardEvent) {
  if (!props.open || ev.key !== "Escape" || freeOpen.value) return;
  ev.preventDefault();
  ev.stopImmediatePropagation();
  if (moreOpen.value) moreOpen.value = false;
  else emit("close");
}

watch(
  () => [props.open, props.courseId] as const,
  ([isOpen]) => {
    stopPolling();
    moreOpen.value = false;
    if (isOpen) {
      job.value = null;
      plan.value = null;
      void refresh();
    }
  },
  { immediate: true }
);

onMounted(() => window.addEventListener("keydown", onKeydown, true));
onUnmounted(() => {
  window.removeEventListener("keydown", onKeydown, true);
  stopPolling();
});
</script>

<template>
  <Teleport to=".app">
    <Transition leave-active-class="leave-modal">
      <div v-if="open" class="scrim" @mousedown.self="emit('close')">
        <div class="sheet env-modal" role="dialog" aria-modal="true" :aria-label="`Set up ${courseTitle || courseId}`">
          <div class="env-modal-head">
            <div style="min-width: 0">
              <div class="label" style="margin-bottom: 1px">Set up</div>
              <h2 class="setup-title">{{ courseTitle || courseId }}</h2>
            </div>
            <button type="button" class="icon-sm" aria-label="Close" @click="emit('close')">
              <AppIcon name="close" :size="15" />
            </button>
          </div>

          <div class="env-modal-body">
            <div v-if="loading && !plan" class="muted setup-note"><span class="spinner" /> Checking…</div>
            <div v-else-if="errorMsg && !plan" class="result err">
              <div><strong>Check failed</strong>{{ errorMsg }}</div>
            </div>

            <template v-else-if="plan">
              <div v-if="ready && !running" class="setup-ready">
                <span class="t-ic ok"><AppIcon name="check" :size="12" /></span>
                <div>
                  <strong>Ready</strong>
                  <div class="muted">Everything this course needs is set up.</div>
                </div>
              </div>

              <p v-if="installedPlugins?.length" class="muted setup-note">
                Added with this course: {{ addedNames }}
              </p>

              <p v-if="steps.length === 0" class="muted setup-note">This course doesn't need anything installed.</p>
              <ul v-else class="setup-list" :class="{ quiet: ready && !running }">
                <li v-for="s in steps" :key="`${s.kind}:${s.id}`" class="setup-row" :class="rowClass(s)">
                  <span class="setup-mark" :class="rowClass(s)">
                    <span v-if="s.state === 'running'" class="spinner" />
                    <AppIcon v-else-if="s.state === 'done'" name="check" :size="11" />
                    <AppIcon v-else-if="s.state === 'failed' || s.state === 'waiting'" name="alert" :size="11" />
                  </span>
                  <span class="setup-name">
                    {{ s.label }}<span v-if="s.optional" class="muted"> · optional</span>
                  </span>
                  <span class="setup-what">
                    {{ rowText(s) }}
                    <code v-if="s.kind === 'command' && s.state !== 'done' && s.state !== 'failed'" class="mono">{{ s.command }}</code>
                    <a v-if="s.kind === 'manual' && s.url && s.state !== 'done'" :href="s.url" target="_blank" rel="noopener">Download page</a>
                  </span>
                </li>
              </ul>

              <div v-if="running" class="setup-progress">
                <div class="setup-bar"><span :style="{ width: `${progress.pct}%` }" /></div>
                <span class="muted">{{ progress.text }}</span>
              </div>
              <div v-else-if="errorMsg" class="result err" style="margin-top: 10px">
                <div><strong>Setup failed</strong>{{ errorMsg }}</div>
              </div>

              <ul v-if="plan.warnings.length" class="setup-warn">
                <li v-for="(w, i) in plan.warnings" :key="i"><AppIcon name="alert" :size="11" /> {{ w }}</li>
              </ul>
            </template>
          </div>

          <div class="env-modal-foot">
            <div class="setup-more">
              <button
                type="button"
                class="btn sm btn-ghost"
                :aria-expanded="moreOpen"
                aria-haspopup="menu"
                :disabled="running || freeing"
                @click="moreOpen = !moreOpen"
              >
                <span v-if="freeing" class="spinner" />
                More
              </button>
              <ul v-if="moreOpen" class="app-select-menu setup-more-menu" role="menu">
                <li class="app-select-opt" role="menuitem" tabindex="0" @click="recheck" @keydown.enter="recheck">
                  <AppIcon name="refresh" :size="13" /> Check again
                </li>
                <li class="app-select-opt" role="menuitem" tabindex="0" @click="askFree" @keydown.enter="askFree">
                  <AppIcon name="trash" :size="13" /> Free space…
                </li>
              </ul>
            </div>

            <div style="display: flex; gap: 6px">
              <button type="button" class="btn sm btn-ghost" @click="emit('close')">Close</button>
              <button v-if="running" type="button" class="btn sm btn-primary" disabled>
                <span class="spinner" /> Setting up
              </button>
              <button
                v-else-if="ready && showOpen"
                type="button"
                class="btn sm btn-primary"
                @click="emit('open-course', courseId)"
              >
                Open <AppIcon name="arrow" :size="13" />
              </button>
              <button
                v-else-if="!ready && plan"
                type="button"
                class="btn sm btn-primary"
                :disabled="loading"
                @click="setUp"
              >
                <AppIcon :name="failed ? 'refresh' : 'download'" :size="13" />
                {{ setupLabel }}
              </button>
            </div>
          </div>
        </div>

        <ConfirmModal
          :open="freeOpen"
          title="Free space?"
          message="Frees the disk space this course's setup uses. You can set it up again anytime."
          confirm-label="Free space"
          @cancel="freeOpen = false"
          @confirm="freeSpace"
        >
          <label class="check-field">
            <input v-model="freeWorkspaces" type="checkbox" class="checkbox" />
            <span>Also delete my saved code for this course</span>
          </label>
        </ConfirmModal>
      </div>
    </Transition>
  </Teleport>
</template>
