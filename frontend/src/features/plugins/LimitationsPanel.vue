<script setup lang="ts">
import { computed, onMounted, ref, watch } from "vue";
import type { Limitation } from "@b2course/api-client";
import AppIcon from "@/shared/components/AppIcon.vue";
import { createApiClient } from "@/shared/api";
import { useAgentStore } from "@/features/agents/store";
import { useSettingsStore } from "@/features/settings/store";
import { useToastStore } from "@/shared/toast";
import { openLimitations } from "./limitationsCount";

const settings = useSettingsStore();
const toast = useToastStore();
const agent = useAgentStore();
const client = () => createApiClient(settings.state.apiBase);

const items = ref<Limitation[]>([]);
const showDismissed = ref(false);
const expanded = ref<string | null>(null);
const loaded = ref(false);

const openCount = computed(() => items.value.filter((i) => i.status === "open").length);

const AREA_LABEL: Record<string, string> = {
  dependencies: "Dependencies",
  plugins: "Plugins",
  runner: "Runner",
  "lesson-format": "Lesson format",
  authoring: "Authoring",
  platform: "Platform",
  app: "App",
  other: "Other",
};

function sourceLabel(src: string): string {
  if (src === "deps") return "found while checking dependencies";
  if (src.startsWith("agent:")) return `reported by the ${src.slice(6)} assistant`;
  return "reported by an assistant";
}

function when(sec: number): string {
  if (!sec) return "";
  const d = new Date(sec * 1000);
  const days = Math.floor((Date.now() - d.getTime()) / 86_400_000);
  if (days <= 0) return "today";
  if (days === 1) return "yesterday";
  if (days < 30) return `${days} days ago`;
  return d.toLocaleDateString();
}

async function load() {
  try {
    const res = await client().listLimitations(showDismissed.value);
    items.value = res.items;
    openLimitations.value = res.open;
  } catch {
    items.value = [];
  } finally {
    loaded.value = true;
  }
}

async function dismiss(it: Limitation) {
  try {
    await client().dismissLimitation(it.id);
    await load();
  } catch (err) {
    toast.show((err as Error).message, "err");
  }
}

/** Plain-text report, ready to paste into an issue. */
function asText(it: Limitation): string {
  return [
    `[${AREA_LABEL[it.area] ?? it.area}] ${it.summary}`,
    it.context && `Where: ${it.context}`,
    it.details && `Details: ${it.details}`,
    it.workaround && `Workaround used: ${it.workaround}`,
    `Seen ${it.count}× (first ${new Date(it.first_seen * 1000).toISOString()}, last ${new Date(it.last_seen * 1000).toISOString()}), ${sourceLabel(it.source)}.`,
  ]
    .filter(Boolean)
    .join("\n");
}

async function copy(it: Limitation) {
  try {
    await navigator.clipboard.writeText(asText(it));
    toast.show("Copied", "ok");
  } catch {
    toast.show("Copy failed", "warn");
  }
}

watch(showDismissed, () => void load());
// Agents report while they work: refresh when their changes land.
watch(() => agent.pluginsChanged, () => void load());
onMounted(load);
defineExpose({ load });
</script>

<template>
  <section v-if="loaded && (items.length > 0 || showDismissed)" class="panel lim">
    <header class="lim-head">
      <div>
        <div class="label">Reported limitations</div>
        <p class="muted lim-lede">
          Things B2Course met but doesn't support yet, reported by the assistants or found in course and plugin
          files. They were worked around or skipped; each one is a candidate for a future update.
        </p>
      </div>
      <label class="check-field">
        <input v-model="showDismissed" type="checkbox" class="checkbox" />
        <span>Show dismissed</span>
      </label>
    </header>

    <p v-if="items.length === 0" class="muted lim-lede">Nothing reported.</p>
    <ul class="lim-list">
      <li v-for="it in items" :key="it.id" class="lim-item" :class="{ dim: it.status === 'dismissed' }">
        <button type="button" class="lim-row" :aria-expanded="expanded === it.id" @click="expanded = expanded === it.id ? null : it.id">
          <span class="t-ic warn"><AppIcon name="alert" :size="11" /></span>
          <span class="lim-summary">{{ it.summary }}</span>
          <span class="chip">{{ AREA_LABEL[it.area] ?? it.area }}</span>
          <span v-if="it.count > 1" class="chip mono">{{ it.count }}×</span>
          <span class="muted lim-when">{{ when(it.last_seen) }}</span>
        </button>
        <div v-if="expanded === it.id" class="lim-body">
          <dl class="kv">
            <template v-if="it.context"><dt>Where</dt><dd class="mono">{{ it.context }}</dd></template>
            <template v-if="it.details"><dt>Details</dt><dd>{{ it.details }}</dd></template>
            <template v-if="it.workaround"><dt>Workaround</dt><dd>{{ it.workaround }}</dd></template>
            <dt>Source</dt><dd>{{ sourceLabel(it.source) }}</dd>
          </dl>
          <div class="lim-actions">
            <button type="button" class="btn sm" @click="copy(it)"><AppIcon name="copy" :size="13" /> Copy report</button>
            <button v-if="it.status === 'open'" type="button" class="btn sm btn-ghost" @click="dismiss(it)">Dismiss</button>
          </div>
        </div>
      </li>
    </ul>
    <p v-if="openCount > 0" class="muted lim-foot">Dismissed items come back if they're reported again.</p>
  </section>
</template>

<style scoped>
.lim { padding: 18px 20px; margin-top: 20px; }
.lim-head { display: flex; align-items: flex-start; justify-content: space-between; gap: 14px; flex-wrap: wrap; }
.lim-lede { margin: 4px 0 0; font-size: 0.86em; line-height: 1.45; max-width: 640px; }
.lim-list { list-style: none; margin: 12px 0 0; padding: 0; display: flex; flex-direction: column; gap: 6px; }
.lim-item { border: 1px solid var(--line); border-radius: calc(var(--r) - 3px); background: var(--panel-2); }
.lim-item.dim { opacity: 0.6; }
.lim-row {
  width: 100%; display: flex; align-items: center; gap: 9px; padding: 8px 10px;
  background: none; border: 0; color: inherit; font: inherit; text-align: left; cursor: pointer;
}
.lim-summary { flex: 1; min-width: 0; font-size: 0.9em; }
.lim-when { font-size: 0.78em; white-space: nowrap; }
.lim-body { padding: 0 10px 10px 36px; font-size: 0.86em; }
.lim-actions { display: flex; gap: 6px; margin-top: 8px; }
.lim-foot { margin: 10px 0 0; font-size: 0.8em; }
</style>
