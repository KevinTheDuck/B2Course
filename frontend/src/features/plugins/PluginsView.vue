<script setup lang="ts">
import { onMounted, onUnmounted, ref, watch } from "vue";
import AppIcon from "@/shared/components/AppIcon.vue";
import { useAgentStore } from "@/features/agents/store";
import { useSettingsStore } from "@/features/settings/store";
import { useVimStore } from "@/features/vim/store";
import { usePluginsStore } from "./store";
import LimitationsPanel from "./LimitationsPanel.vue";

const plugins = usePluginsStore();
const settings = useSettingsStore();
const vim = useVimStore();
const agent = useAgentStore();
// Reload after the assistant's plugin changes are accepted.
watch(() => agent.pluginsChanged, () => void plugins.fetchPlugins());

const cursor = ref(0);
const listEl = ref<HTMLElement | null>(null);
const expandedPrompt = ref<string | null>(null);

onMounted(async () => {
  await plugins.fetchPlugins();
  vim.registerPageListActions({
    moveCursor(delta) {
      const n = plugins.plugins.length;
      if (!n) return;
      cursor.value = Math.max(0, Math.min(n - 1, cursor.value + delta));
      const el = listEl.value?.querySelector(`[data-pl-idx="${cursor.value}"]`) as HTMLElement | null;
      el?.scrollIntoView({ block: "nearest" });
    },
    jumpCursor(edge) {
      const n = plugins.plugins.length;
      if (!n) return;
      cursor.value = edge === "top" ? 0 : n - 1;
      const el = listEl.value?.querySelector(`[data-pl-idx="${cursor.value}"]`) as HTMLElement | null;
      el?.scrollIntoView({ block: "nearest" });
    },
    activateSelected() {
      const p = plugins.plugins[cursor.value];
      if (p) void plugins.togglePlugin(p.id);
    },
  });
});

onUnmounted(() => {
  vim.registerPageListActions(null);
});
</script>

<template>
  <section class="page">
    <header class="page-header stagger plugins-head">
      <div>
        <div class="eyebrow">Extensions</div>
        <h1 class="h1">Plugins</h1>
        <p class="lede">Runners, course kinds, lesson blocks and writing styles in <span class="mono">plugins/</span>.</p>
      </div>
      <button type="button" class="btn" @click="agent.openPanel('plugin')">
        <AppIcon name="spark" :size="14" /> New plugin
      </button>
    </header>

    <div v-if="plugins.loading && plugins.plugins.length === 0" class="panel" style="padding: 24px; margin-top: 20px">
      <span class="spinner" /> Loading plugins…
    </div>

    <div ref="listEl" class="grid-even stagger">
      <article
        v-for="(p, idx) in plugins.plugins"
        :key="p.id"
        :data-pl-idx="idx"
        class="panel plugin-card"
        :class="{ 'kbd-sel': idx === cursor }"
        style="padding: 20px; display: flex; flex-direction: column; gap: 14px"
      >
        <div style="display: flex; align-items: center; gap: 10px">
          <div style="min-width: 0; flex: 1">
            <div style="display: flex; align-items: center; gap: 8px; flex-wrap: wrap">
              <strong style="font-weight: 500; font-size: 1.1em">{{ p.name }}</strong>
              <span class="label mono">v{{ p.version }}</span>
              <span class="chip mono">{{ p.id }}</span>
            </div>
            <p class="muted" style="margin: 4px 0 0; font-size: 0.9em; line-height: 1.5">
              {{ p.description }}
            </p>
          </div>
          <button
            type="button"
            class="sw"
            role="switch"
            :aria-label="`Toggle ${p.name}`"
            :aria-checked="plugins.isEnabled(p.id) ? 'true' : 'false'"
            @click="plugins.togglePlugin(p.id)"
          />
        </div>

        <div class="chips">
          <span
            v-for="cap in p.capabilities"
            :key="cap"
            class="cap"
            :class="{ on: plugins.isEnabled(p.id) }"
          >
            {{ cap }}
          </span>
        </div>

        <dl class="kv">
          <template v-if="p.runner">
            <dt>Language</dt>
            <dd class="mono">{{ p.runner.language }}</dd>
            <dt>Modes</dt>
            <dd class="mono">{{ p.runner.profiles.join(", ") }} (default: {{ settings.state.defaultProfile || p.runner.default_profile || p.runner.profiles[0] || "default" }})</dd>
          </template>
          <template v-if="p.frontend">
            <dt>Page script</dt>
            <dd class="mono">{{ p.frontend.entry }}</dd>
          </template>
          <template v-if="p.blocks?.length">
            <dt>Block types</dt>
            <dd class="mono">{{ p.blocks.map((b) => `:::${p.id}:${b.type}`).join(", ") }}</dd>
          </template>
          <dt>Background helper</dt>
          <dd>{{ p.has_backend_rpc ? "Yes" : "No" }}</dd>
        </dl>

        <div v-if="p.authoring_prompt" style="margin-top: auto">
          <button
            type="button"
            class="btn sm btn-ghost"
            @click="expandedPrompt = expandedPrompt === p.id ? null : p.id"
          >
            {{ expandedPrompt === p.id ? "Hide authoring prompt" : "Show authoring prompt" }}
          </button>
          <pre
            v-if="expandedPrompt === p.id"
            class="reveal mono"
            style="font-size: 0.82em; white-space: pre-wrap; margin: 8px 0 0; padding: 10px 12px; border-radius: var(--r-md); background: var(--panel-2); border: 1px solid var(--line)"
          >{{ p.authoring_prompt }}</pre>
        </div>
      </article>
    </div>

    <LimitationsPanel />
  </section>
</template>

<style scoped>
.plugins-head { display: flex; align-items: flex-end; justify-content: space-between; gap: 14px; flex-wrap: wrap; }
</style>
