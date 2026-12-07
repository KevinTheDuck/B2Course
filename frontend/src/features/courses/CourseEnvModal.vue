<script setup lang="ts">
import { computed, onMounted, onUnmounted, ref, watch } from "vue";
import type { CourseEnvironmentStatus } from "@b2course/api-client";
import AppIcon from "@/shared/components/AppIcon.vue";
import DependencyList from "./DependencyList.vue";
import { useToastStore } from "@/shared/toast";
import { useCoursesStore } from "./store";

const props = defineProps<{
  open: boolean;
  courseId: string;
  courseTitle?: string;
  fromImport?: boolean;
  /** Plugins the imported course carried and that were installed with it. */
  installedPlugins?: string[];
}>();

const emit = defineEmits<{
  (e: "close"): void;
  (e: "open-course", courseId: string): void;
  (e: "updated", status: CourseEnvironmentStatus): void;
}>();

const courses = useCoursesStore();
const toast = useToastStore();

const loading = ref(false);
const busyAction = ref<null | "setup" | "clean">(null);
const status = ref<CourseEnvironmentStatus | null>(null);
const setupLogs = ref<string[]>([]);
const alsoCleanWorkspaces = ref(false);
const errorMsg = ref("");
const depList = ref<InstanceType<typeof DependencyList> | null>(null);
/** False while a required dependency is missing or too old. */
const depsReady = ref(true);
const allReady = computed(() => !!status.value?.ready && depsReady.value);

function formatBytes(bytes: number): string {
  if (!bytes || bytes <= 0) return "0 B";
  if (bytes < 1024) return `${bytes} B`;
  if (bytes < 1024 * 1024) return `${(bytes / 1024).toFixed(1)} KB`;
  return `${(bytes / (1024 * 1024)).toFixed(1)} MB`;
}

function sandboxLabel(mode: string): string {
  switch (mode) {
    case "bwrap":
      return "bwrap sandbox";
    case "rlimit":
      return "rlimit sandbox";
    case "windows-job":
      return "job sandbox";
    default:
      return mode;
  }
}

async function recheckAll() {
  await Promise.all([refresh(), depList.value?.refresh()]);
}

async function refresh() {
  if (!props.courseId) return;
  loading.value = true;
  errorMsg.value = "";
  try {
    const res = await courses.getEnvironment(props.courseId);
    status.value = res;
    emit("updated", res);
  } catch (err) {
    errorMsg.value = (err as Error).message;
  } finally {
    loading.value = false;
  }
}

async function handleSetup() {
  if (!props.courseId) return;
  busyAction.value = "setup";
  errorMsg.value = "";
  try {
    const res = await courses.setupEnvironment(props.courseId);
    status.value = res;
    setupLogs.value = res.logs ?? [];
    emit("updated", res);
    toast.show(res.ready ? "Environment ready" : "Setup finished with warnings", res.ready ? "ok" : "warn");
  } catch (err) {
    errorMsg.value = (err as Error).message;
    toast.show(`Setup failed: ${errorMsg.value}`, "err");
  } finally {
    busyAction.value = null;
  }
}

async function handleClean() {
  if (!props.courseId) return;
  busyAction.value = "clean";
  errorMsg.value = "";
  try {
    const res = await courses.cleanupEnvironment(props.courseId, alsoCleanWorkspaces.value);
    setupLogs.value = [`Cleaned (${formatBytes(res.freed_bytes)} freed).`];
    alsoCleanWorkspaces.value = false;
    toast.show(`Freed ${formatBytes(res.freed_bytes)}`, "ok");
    await refresh();
  } catch (err) {
    errorMsg.value = (err as Error).message;
    toast.show(`Cleanup failed: ${errorMsg.value}`, "err");
  } finally {
    busyAction.value = null;
  }
}

function onKeydown(ev: KeyboardEvent) {
  if (props.open && ev.key === "Escape") {
    ev.preventDefault();
    ev.stopImmediatePropagation();
    emit("close");
  }
}

watch(
  () => [props.open, props.courseId] as const,
  ([isOpen]) => {
    if (isOpen) {
      setupLogs.value = [];
      void refresh();
    }
  },
  { immediate: true }
);

onMounted(() => {
  window.addEventListener("keydown", onKeydown, true);
});
onUnmounted(() => {
  window.removeEventListener("keydown", onKeydown, true);
});
</script>

<template>
  <Teleport to=".app">
    <Transition leave-active-class="leave-modal">
    <div
      v-if="open"
      class="scrim"
      style="align-items: center"
      @mousedown.self="emit('close')"
    >
      <div
        class="sheet env-modal"
        role="dialog"
        aria-modal="true"
        :aria-label="`Environment: ${courseTitle || courseId}`"
      >
        <div class="env-modal-head">
          <div style="min-width: 0">
            <div class="label" style="margin-bottom: 1px">
              {{ fromImport ? "Imported Setup" : "Environment" }}
            </div>
            <h2 style="margin: 0; font-size: 1.08em; font-weight: 500; overflow: hidden; text-overflow: ellipsis; white-space: nowrap">
              {{ courseTitle || courseId }}
            </h2>
          </div>
          <button type="button" class="icon-sm" aria-label="Close" @click="emit('close')">
            <AppIcon name="close" :size="15" />
          </button>
        </div>

        <div class="env-modal-body">
          <div v-if="loading && !status" class="muted" style="display: flex; align-items: center; gap: 8px; padding: 10px 0">
            <span class="spinner" /> Checking…
          </div>

          <div v-else-if="errorMsg && !status" class="result err">
            <div><strong>Check failed</strong>{{ errorMsg }}</div>
          </div>

          <template v-else-if="status">
            <div class="chips" style="margin-bottom: 8px">
              <span class="chip" :class="allReady ? 'ok' : 'warn'">
                {{ allReady ? "Ready" : "Setup Needed" }}
              </span>
              <span class="chip mono">{{ sandboxLabel(status.sandbox_mode) }}</span>
              <span v-if="status.runner_plugin" class="chip mono">{{ status.runner_plugin }}</span>
              <span class="chip mono">
                {{ formatBytes(status.env_disk_bytes) }} env · {{ formatBytes(status.workspace_disk_bytes) }} ws
              </span>
            </div>

            <p v-if="status.notes" class="muted" style="margin: 0 0 10px; font-size: 0.84em; line-height: 1.4">
              {{ status.notes }}
            </p>

            <div v-if="installedPlugins?.length" class="result ok" style="margin-bottom: 10px">
              <div>
                <strong>Installed plugins</strong>
                <span class="mono">{{ installedPlugins.join(", ") }}</span>
              </div>
            </div>

            <div v-if="status.missing_plugins.length > 0" class="result err" style="margin-bottom: 10px">
              <div>
                <strong>Missing plugins</strong>
                <span class="mono">{{ status.missing_plugins.join(", ") }}</span>
              </div>
            </div>

            <DependencyList
              ref="depList"
              :course-id="courseId"
              :active="open"
              @changed="refresh"
              @loaded="(d) => (depsReady = d.ready)"
            />

            <div v-if="status.items.length" class="label" style="margin: 14px 0 6px">Course environment</div>
            <div class="env-item-list">
              <div v-for="item in status.items" :key="item.id" class="env-item">
                <span
                  class="t-ic"
                  :class="item.status === 'ready' ? 'ok' : item.status === 'needs_setup' ? 'warn' : 'err'"
                >
                  <AppIcon :name="item.status === 'ready' ? 'check' : 'alert'" :size="11" />
                </span>
                <div style="flex: 1; min-width: 0">
                  <div style="display: flex; align-items: center; justify-content: space-between; gap: 8px">
                    <strong style="font-size: 0.88em">{{ item.label }}</strong>
                    <span class="chip" :class="item.status === 'ready' ? 'ok' : 'warn'">
                      {{ item.status === "ready" ? "Ready" : item.status === "needs_setup" ? "Needs Setup" : "Missing" }}
                    </span>
                  </div>
                  <div class="muted" style="font-size: 0.81em; margin-top: 2px; word-break: break-word">
                    {{ item.detail }}
                  </div>
                </div>
              </div>
            </div>

            <div v-if="setupLogs.length > 0" class="env-log mono">
              <div v-for="(ln, idx) in setupLogs" :key="idx">{{ ln }}</div>
            </div>

            <div style="display: flex; align-items: center; justify-content: space-between; gap: 10px; flex-wrap: wrap; margin-top: 10px">
              <label class="check-field">
                <input v-model="alsoCleanWorkspaces" type="checkbox" class="checkbox" />
                <span>Include saved workspaces</span>
              </label>
              <span class="label mono" :title="status.env_dir" style="max-width: 240px; overflow: hidden; text-overflow: ellipsis; white-space: nowrap">
                {{ status.env_dir }}
              </span>
            </div>
          </template>
        </div>

        <div class="env-modal-foot">
          <div style="display: flex; gap: 6px; flex-wrap: wrap">
            <button
              type="button"
              class="btn sm btn-primary"
              :disabled="!!busyAction || loading"
              @click="handleSetup"
            >
              <span v-if="busyAction === 'setup'" class="spinner" />
              {{ status?.ready ? "Rebuild" : "Setup" }}
            </button>
            <button
              type="button"
              class="btn sm"
              :disabled="!!busyAction || loading"
              @click="recheckAll"
            >
              <AppIcon name="refresh" :size="13" />
              Recheck
            </button>
            <button
              type="button"
              class="btn sm"
              :disabled="!!busyAction || loading"
              @click="handleClean"
            >
              <span v-if="busyAction === 'clean'" class="spinner" />
              <AppIcon name="trash" :size="13" />
              Clean Cache
            </button>
          </div>

          <div style="display: flex; gap: 6px">
            <button
              v-if="fromImport"
              type="button"
              class="btn sm"
              @click="emit('open-course', courseId)"
            >
              Open
              <AppIcon name="arrow" :size="13" />
            </button>
            <button type="button" class="btn sm btn-ghost" @click="emit('close')">
              Close
            </button>
          </div>
        </div>
      </div>
    </div>
    </Transition>
  </Teleport>
</template>
