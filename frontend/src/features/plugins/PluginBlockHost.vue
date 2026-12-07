<script setup lang="ts">
import { computed, onMounted, onUnmounted, ref, watch } from "vue";
import type { PluginBlock } from "@b2course/api-client";
import type { MountedPluginInstance } from "@b2course/plugin-sdk";
import { createApiClient } from "@/shared/api";
import { useSettingsStore } from "@/features/settings/store";
import { useCoursesStore } from "@/features/courses/store";
import { useToastStore } from "@/shared/toast";
import { usePluginsStore } from "./store";

const props = defineProps<{
  courseId: string;
  chapterId: string;
  stepId: string;
  block: PluginBlock;
}>();

const containerEl = ref<HTMLElement | null>(null);
const loadError = ref<string | null>(null);
let mountedInstance: MountedPluginInstance | null = null;

const settings = useSettingsStore();
const courses = useCoursesStore();
const plugins = usePluginsStore();
const toast = useToastStore();

const isEnabled = computed(() => plugins.isEnabled(props.block.plugin_id));

async function mountPluginBlock() {
  if (mountedInstance?.destroy) {
    mountedInstance.destroy();
    mountedInstance = null;
  }
  if (!containerEl.value) return;
  containerEl.value.innerHTML = "";
  loadError.value = null;

  if (!isEnabled.value) return;

  try {
    await plugins.ensurePluginLoaded(props.block.plugin_id);
    const renderer = plugins.getBlockRenderer(props.block.plugin_id, props.block.block_type);
    if (!renderer) {
      loadError.value = `No renderer registered for ${props.block.plugin_id}:${props.block.block_type}`;
      return;
    }

    const client = createApiClient(settings.state.apiBase);
    const savedAttempt = courses.interviewByDrill.get(props.block.id);

    const base = settings.state.apiBase ? settings.state.apiBase.replace(/\/+$/, "") : "";
    const instance = renderer.mount(containerEl.value, {
      pluginId: props.block.plugin_id,
      courseId: props.courseId,
      chapterId: props.chapterId,
      stepId: props.stepId,
      blockId: props.block.id,
      payload: {
        ...props.block.payload,
        difficulty: props.block.difficulty || props.block.payload?.difficulty,
        _savedAttempt: savedAttempt ?? null,
      },
      theme: settings.pluginThemeTokens,
      api: {
        async get(path) {
          const res = await fetch(`${base}${path}`);
          if (!res.ok) throw new Error(`HTTP ${res.status}`);
          return res.json();
        },
        async post(path, body) {
          const res = await fetch(`${base}${path}`, {
            method: "POST",
            headers: { "Content-Type": "application/json" },
            body: JSON.stringify(body ?? {}),
          });
          if (!res.ok) throw new Error(`HTTP ${res.status}`);
          return res.json();
        },
        async put(path, body) {
          const res = await fetch(`${base}${path}`, {
            method: "PUT",
            headers: { "Content-Type": "application/json" },
            body: JSON.stringify(body ?? {}),
          });
          if (!res.ok) throw new Error(`HTTP ${res.status}`);
          return res.json();
        },
        async callBackendRpc<T = unknown>(method: string, params?: Record<string, unknown>): Promise<T> {
          const r = await client.callPluginRpc(props.block.plugin_id, { method, params });
          return r.result as T;
        },
      },
      async saveState(key, value) {
        await client.putPluginState(props.block.plugin_id, key, value);
      },
      async loadState<T = unknown>(key: string): Promise<T | null> {
        const res = await client.getPluginState<T>(props.block.plugin_id, key);
        return res.value;
      },
      notify(msg, kind = "info") {
        const tone = kind === "success" ? "ok" : kind === "error" ? "err" : kind === "warning" ? "warn" : "info";
        toast.show(msg, tone);
      },
    });
    mountedInstance = instance ?? null;
  } catch (err) {
    loadError.value = (err as Error).message;
  }
}

onMounted(() => {
  void mountPluginBlock();
});

watch(
  [
    () => props.block.id,
    () => isEnabled.value,
    () => settings.resolvedTheme,
    () => settings.activeThemePack,
    () => settings.state.accent,
  ],
  () => {
    void mountPluginBlock();
  }
);

onUnmounted(() => {
  if (mountedInstance?.destroy) {
    mountedInstance.destroy();
    mountedInstance = null;
  }
});
</script>

<template>
  <div v-if="!isEnabled" class="block">
    <div class="block-head">
      <span>Plugin: {{ block.plugin_id }}</span>
      <span class="chip">disabled</span>
    </div>
    <div class="empty">
      Plugin "{{ block.plugin_id }}" is currently disabled. Enable it in Plugins to interact with this block.
    </div>
  </div>
  <div v-else-if="loadError" class="block">
    <div class="block-head">
      <span>Plugin: {{ block.plugin_id }}</span>
      <span class="chip err">Error</span>
    </div>
    <div class="result err">
      <div><strong>Plugin load failed</strong>{{ loadError }}</div>
    </div>
  </div>
  <div v-else ref="containerEl" />
</template>
