<script setup lang="ts">
import { computed, onUnmounted, reactive, ref, watch } from "vue";
import type {
  CourseDependenciesResponse,
  DependencyItem,
  DependencyJob,
  DependencyOption,
} from "@b2course/api-client";
import AppIcon from "@/shared/components/AppIcon.vue";
import { useToastStore } from "@/shared/toast";
import { useCoursesStore } from "./store";

const props = defineProps<{ courseId: string; active: boolean }>();
const emit = defineEmits<{
  (e: "changed"): void;
  (e: "loaded", deps: CourseDependenciesResponse): void;
}>();

const courses = useCoursesStore();
const toast = useToastStore();

const deps = ref<CourseDependenciesResponse | null>(null);
const loading = ref(false);
const errorMsg = ref("");
const jobs = reactive<Record<string, DependencyJob>>({});
const busy = reactive<Record<string, boolean>>({});
let alive = true;
onUnmounted(() => {
  alive = false;
});

type ArchiveOption = Extract<DependencyOption, { type: "archive" }>;
type PackageOption = Extract<DependencyOption, { type: "package" }>;
type PluginOption = Extract<DependencyOption, { type: "plugin" }>;
type ManualOption = Extract<DependencyOption, { type: "manual" }>;

const archiveOf = (it: DependencyItem) => it.options.find((o): o is ArchiveOption => o.type === "archive");
const packageOf = (it: DependencyItem) => it.options.find((o): o is PackageOption => o.type === "package");
const pluginOf = (it: DependencyItem) => it.options.find((o): o is PluginOption => o.type === "plugin");
const manualOf = (it: DependencyItem) => it.options.find((o): o is ManualOption => o.type === "manual");

const needsWork = (it: DependencyItem) => it.status === "missing" || it.status === "too_old";

const installable = computed(() =>
  (deps.value?.items ?? []).filter((it) => needsWork(it) && !it.optional && archiveOf(it))
);
const installAllBytes = computed(() =>
  installable.value.reduce((sum, it) => sum + (archiveOf(it)?.size ?? 0), 0)
);
const anyRunning = computed(() => Object.values(jobs).some((j) => j.state === "running"));

function formatSize(bytes: number): string {
  if (!bytes) return "";
  if (bytes < 1024 * 1024) return `${Math.max(1, Math.round(bytes / 1024))} KB`;
  return `${Math.round(bytes / (1024 * 1024))} MB`;
}

function statusText(it: DependencyItem): string {
  switch (it.status) {
    case "ready":
      return it.version ? `Ready · ${it.version}` : "Ready";
    case "too_old":
      return `Too old · ${it.version}`;
    case "unknown":
      return "Not checked";
    case "unavailable":
      return "Not available for this computer";
    default:
      return it.optional ? "Optional" : "Missing";
  }
}

function neededBy(it: DependencyItem): string {
  return it.needed_by.map((n) => (n === "course" ? "this course" : n)).join(", ");
}

function phaseText(j: DependencyJob): string {
  switch (j.phase) {
    case "download":
      return j.total
        ? `Downloading ${formatSize(j.received)} of ${formatSize(j.total)}`
        : `Downloading ${formatSize(j.received)}`;
    case "verify":
      return "Verifying checksum…";
    case "extract":
      return "Unpacking…";
    default:
      return "Starting…";
  }
}

function percent(j: DependencyJob): number {
  if (j.phase === "verify" || j.phase === "extract") return 100;
  return j.total ? Math.min(100, Math.round((j.received / j.total) * 100)) : 0;
}

async function refresh() {
  if (!props.courseId) return;
  loading.value = true;
  errorMsg.value = "";
  try {
    deps.value = await courses.getDependencies(props.courseId);
    emit("loaded", deps.value);
  } catch (err) {
    errorMsg.value = (err as Error).message;
  } finally {
    loading.value = false;
  }
}

const sleep = (ms: number) => new Promise((r) => setTimeout(r, ms));

/** Starts a download install and waits for it. Returns true on success. */
async function installArchive(it: DependencyItem): Promise<boolean> {
  busy[it.id] = true;
  try {
    const res = await courses.installDependency(props.courseId, it.id, "archive");
    if (res.job_id == null) throw new Error(res.message || "Install did not start");
    for (;;) {
      if (!alive) return false;
      const j = await courses.getDependencyJob(res.job_id);
      jobs[it.id] = j;
      if (j.state !== "running") {
        if (j.state === "failed") {
          toast.show(`${it.label}: ${j.message}`, "err");
          return false;
        }
        toast.show(`${it.label} installed`, "ok");
        return true;
      }
      await sleep(600);
    }
  } catch (err) {
    toast.show(`${it.label}: ${(err as Error).message}`, "err");
    return false;
  } finally {
    busy[it.id] = false;
  }
}

async function installOne(it: DependencyItem) {
  const ok = await installArchive(it);
  await refresh();
  if (ok) {
    delete jobs[it.id];
    emit("changed");
  }
}

async function installAll() {
  let any = false;
  for (const it of [...installable.value]) {
    if (await installArchive(it)) {
      delete jobs[it.id];
      any = true;
    }
  }
  await refresh();
  if (any) emit("changed");
}

async function installWithPlugin(it: DependencyItem) {
  busy[it.id] = true;
  try {
    const res = await courses.installDependency(props.courseId, it.id, "plugin");
    toast.show(res.message || (res.ok ? "Installed" : "Install failed"), res.ok ? "ok" : "err");
  } catch (err) {
    toast.show(`${it.label}: ${(err as Error).message}`, "err");
  } finally {
    busy[it.id] = false;
  }
  await refresh();
  emit("changed");
}

async function remove(it: DependencyItem) {
  busy[it.id] = true;
  try {
    await courses.removeDependency(it.id);
    toast.show(`Removed B2Course's copy of ${it.label}`, "ok");
  } catch (err) {
    toast.show((err as Error).message, "err");
  } finally {
    busy[it.id] = false;
  }
  await refresh();
  emit("changed");
}

async function copy(text: string) {
  try {
    await navigator.clipboard.writeText(text);
    toast.show("Command copied", "ok");
  } catch {
    toast.show("Copy failed; select the command instead", "warn");
  }
}

watch(
  () => [props.active, props.courseId] as const,
  ([on]) => {
    if (on) void refresh();
  },
  { immediate: true }
);

defineExpose({ refresh });
</script>

<template>
  <section class="deps">
    <div class="deps-head">
      <div class="label">Dependencies</div>
      <button
        v-if="installable.length > 1"
        type="button"
        class="btn sm btn-primary"
        :disabled="anyRunning"
        @click="installAll"
      >
        <AppIcon name="download" :size="13" />
        Install all<template v-if="installAllBytes"> · {{ formatSize(installAllBytes) }}</template>
      </button>
    </div>

    <ul v-if="deps?.warnings?.length" class="deps-warn deps-warn-top">
      <li v-for="(w, i) in deps.warnings" :key="i">
        <AppIcon name="alert" :size="11" />
        <span>{{ w.text }}<span v-if="w.by" class="muted"> ({{ w.by === "course" ? "course.json" : w.by }})</span></span>
      </li>
    </ul>
    <div v-if="loading && !deps" class="muted deps-note"><span class="spinner" /> Checking dependencies…</div>
    <div v-else-if="errorMsg && !deps" class="result err"><div><strong>Check failed</strong>{{ errorMsg }}</div></div>
    <p v-else-if="deps && deps.items.length === 0" class="muted deps-note">
      This course doesn't need anything installed.
    </p>

    <div v-else-if="deps" class="env-item-list">
      <div v-for="it in deps.items" :key="it.id" class="env-item">
        <span class="t-ic" :class="it.status === 'ready' ? 'ok' : it.status === 'unknown' || it.optional ? 'warn' : 'err'">
          <AppIcon :name="it.status === 'ready' ? 'check' : 'alert'" :size="11" />
        </span>
        <div class="deps-main">
          <div class="deps-row">
            <strong>{{ it.label }}</strong>
            <span class="chip" :class="it.status === 'ready' ? 'ok' : 'warn'">{{ statusText(it) }}</span>
          </div>
          <div class="muted deps-sub">
            <span v-if="it.min_version">Needs {{ it.min_version }}+ · </span>for {{ neededBy(it) }}
            <span v-if="it.status === 'ready' && it.where === 'managed'"> · installed by B2Course</span>
            <span v-else-if="it.status === 'ready' && it.detail" class="mono"> · {{ it.detail }}</span>
          </div>
          <p v-if="needsWork(it) && it.description" class="muted deps-desc">{{ it.description }}</p>
          <ul v-if="it.warnings?.length" class="deps-warn">
            <li v-for="(w, i) in it.warnings" :key="i">
              <AppIcon name="alert" :size="11" />
              <span>{{ w.text }}<span v-if="w.by && w.by !== 'catalog'" class="muted"> ({{ w.by === "course" ? "course.json" : w.by }})</span></span>
            </li>
          </ul>

          <template v-if="needsWork(it)">
            <div v-if="jobs[it.id] && jobs[it.id].state === 'running'" class="deps-progress">
              <div class="deps-bar"><span :style="{ width: `${percent(jobs[it.id])}%` }" /></div>
              <span class="muted">{{ phaseText(jobs[it.id]) }}</span>
            </div>
            <div v-else class="deps-actions">
              <button
                v-if="archiveOf(it)"
                type="button"
                class="btn sm"
                :disabled="busy[it.id] || anyRunning"
                :title="archiveOf(it)!.url"
                @click="installOne(it)"
              >
                <AppIcon name="download" :size="13" />
                Install {{ archiveOf(it)!.version }}
                <span v-if="archiveOf(it)!.size" class="muted">· {{ formatSize(archiveOf(it)!.size) }}</span>
              </button>
              <span v-if="archiveOf(it)" class="muted deps-host">from {{ archiveOf(it)!.host }}</span>
              <button
                v-if="pluginOf(it)"
                type="button"
                class="btn sm"
                :disabled="busy[it.id]"
                @click="installWithPlugin(it)"
              >
                <span v-if="busy[it.id]" class="spinner" />
                {{ pluginOf(it)!.label || `Install with ${pluginOf(it)!.plugin}` }}
              </button>
              <a v-if="manualOf(it)?.url" class="btn sm btn-ghost" :href="manualOf(it)!.url" target="_blank" rel="noopener">
                {{ manualOf(it)!.label || "Download page" }}
              </a>
            </div>
            <div v-if="packageOf(it)" class="deps-cmd">
              <code class="mono">{{ packageOf(it)!.command }}</code>
              <button type="button" class="icon-sm" aria-label="Copy command" @click="copy(packageOf(it)!.command)">
                <AppIcon name="copy" :size="13" />
              </button>
              <span v-if="!packageOf(it)!.available" class="muted">({{ packageOf(it)!.manager.replace("_cask", "") }} not found)</span>
            </div>
            <p v-if="packageOf(it) && !archiveOf(it)" class="muted deps-desc">
              Run this in a terminal, then press Recheck.
            </p>
          </template>

          <button
            v-if="it.installed"
            type="button"
            class="muted deps-remove"
            :disabled="busy[it.id]"
            @click="remove(it)"
          >
            Remove B2Course's copy ({{ it.installed.version }})
          </button>
        </div>
      </div>
    </div>
  </section>
</template>
