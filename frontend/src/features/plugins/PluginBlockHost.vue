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

/** What the plugin is called, for messages (its id when it isn't installed). */
const pluginName = computed(() => plugins.plugins.find((p) => p.id === props.block.plugin_id)?.name || props.block.plugin_id);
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
      loadError.value = "This version of the plugin can't show it. Try updating the course.";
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
    loadError.value = "Try reloading the page.";
    console.error(`plugin ${props.block.plugin_id}:${props.block.block_type}`, err);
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
      <span>{{ pluginName }}</span>
      <span class="chip">Off</span>
    </div>
    <div class="empty">"{{ pluginName }}" is turned off. Turn it on in Plugins to use this part of the lesson.</div>
  </div>
  <div v-else-if="loadError" class="block">
    <div class="block-head">
      <span>{{ pluginName }}</span>
    </div>
    <div class="result err">
      <div><strong>This part of the lesson couldn't load</strong>{{ loadError }}</div>
    </div>
  </div>
  <div v-else ref="containerEl" />
</template>
