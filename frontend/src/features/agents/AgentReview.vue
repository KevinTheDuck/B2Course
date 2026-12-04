<script setup lang="ts">
import { computed, ref, watch } from "vue";
import type { AgentChange } from "@b2course/api-client";
import AppIcon from "@/shared/components/AppIcon.vue";
import { createApiClient } from "@/shared/api";
import { renderMarkdown } from "@/shared/markdown";
import { useSettingsStore } from "@/features/settings/store";
import { useAgentStore } from "./store";
import { diffLessonSteps, diffLines, stepPreviewMarkdown, withContext, type StepChange } from "./diff";

const emit = defineEmits<{ (e: "back"): void }>();
const agent = useAgentStore();
const settings = useSettingsStore();
const client = () => createApiClient(settings.state.apiBase);

interface Loaded {
  change: AgentChange;
  before: string;
  after: string;
  steps: StepChange[] | null;
}

const loaded = ref<Record<string, Loaded>>({});
const expanded = ref<string | null>(null);
const showRaw = ref<Record<string, boolean>>({});
const busy = ref(false);

const lessonChanges = computed(() => agent.changes.filter((c) => c.path.endsWith("lesson.md")));
const otherChanges = computed(() => agent.changes.filter((c) => !c.path.endsWith("lesson.md")));

function chapterOf(path: string) {
  const m = /^chapters\/([^/]+)\//.exec(path);
  return m ? m[1] : "";
}

const hasPluginFiles = computed(() => agent.changes.some((c) => c.path.startsWith("plugins/")));

function friendlyPath(c: AgentChange) {
  if (agent.mode === "plugin" || c.path.startsWith("plugins/")) return c.path;
  const ch = chapterOf(c.path);
  if (c.path.endsWith("lesson.md") && ch) return `Lesson · ${ch}`;
  const ex = /exercises\/([^/]+)\/(.+)$/.exec(c.path);
  if (ex) return `Lab ${ex[1]} · ${ex[2]}`;
  return c.path;
}

async function load(c: AgentChange) {
  if (loaded.value[c.path]) return;
  const s = agent.session;
  if (!s) return;
  const d = await client().getAgentDiff(s.id, c.path);
  const before = d.before ?? "";
  const after = d.after ?? "";
  loaded.value = {
    ...loaded.value,
    [c.path]: { change: c, before, after, steps: c.path.endsWith("lesson.md") ? diffLessonSteps(before, after) : null },
  };
}

async function toggle(c: AgentChange) {
  expanded.value = expanded.value === c.path ? null : c.path;
  if (expanded.value) await load(c);
}

watch(
  () => agent.changes,
  (list) => {
    loaded.value = {};
    if (list.length === 1) void toggle(list[0]);
  },
  { immediate: true }
);

function rawDiff(before: string, after: string) {
  return withContext(diffLines(before, after), 2);
}

async function act(fn: () => Promise<void>) {
  busy.value = true;
  try {
    await fn();
  } finally {
    busy.value = false;
  }
  if (!agent.changes.length) emit("back");
}

function askForChanges() {
  agent.draftText = "";
  emit("back");
}
</script>

<template>
  <div class="ag-review">
    <div class="ag-review-head">
      <button type="button" class="btn xs btn-ghost" @click="emit('back')">
        <AppIcon name="prev" :size="13" /> Chat
      </button>
      <strong>Review</strong>
      <span v-if="agent.mode === 'plugin' || hasPluginFiles" class="chip warn" title="Plugins run code on your computer. Read the files before accepting.">Runs code</span>
    </div>

    <div class="ag-review-body">
      <p v-if="!agent.changes.length" class="muted">Nothing pending.</p>

      <div v-for="c in [...lessonChanges, ...otherChanges]" :key="c.path" class="ag-file">
        <button type="button" class="ag-file-row" @click="toggle(c)">
          <span class="chip" :class="c.status === 'deleted' ? 'err' : c.status === 'added' ? 'ok' : 'info'">{{ c.status }}</span>
          <span class="ag-file-name" :title="c.path">{{ friendlyPath(c) }}</span>
          <AppIcon :name="expanded === c.path ? 'prev' : 'next'" :size="13" />
        </button>

        <div v-if="expanded === c.path" class="ag-file-body">
          <div v-if="!loaded[c.path]" class="muted"><span class="spinner" /> Loading…</div>
          <template v-else>
            <!-- Lessons: per-step rendered preview -->
            <template v-if="loaded[c.path].steps && !showRaw[c.path]">
              <div v-for="st in loaded[c.path].steps" :key="st.id" class="ag-step-change">
                <div class="ag-step-title">
                  <span class="chip" :class="st.status === 'deleted' ? 'err' : st.status === 'added' ? 'ok' : 'info'">{{ st.status }}</span>
                  {{ st.title }}
                </div>
                <div v-if="st.status !== 'deleted'" class="md ag-preview" v-html="renderMarkdown(stepPreviewMarkdown(st.after))" />
                <details v-if="st.status === 'modified'" class="ag-lines">
                  <summary>Diff</summary>
                  <pre><template v-for="(l, i) in rawDiff(st.before, st.after)" :key="i"><span v-if="l.kind === 'gap'" class="d-gap">  ⋯ {{ l.count }} unchanged line{{ l.count === 1 ? '' : 's' }}
</span><span v-else :class="`d-${l.kind}`">{{ l.kind === 'add' ? '+ ' : l.kind === 'del' ? '− ' : '  ' }}{{ l.text }}
</span></template></pre>
                </details>
              </div>
            </template>
            <pre v-else class="ag-lines-pre"><template v-for="(l, i) in rawDiff(loaded[c.path].before, loaded[c.path].after)" :key="i"><span v-if="l.kind === 'gap'" class="d-gap">  ⋯ {{ l.count }} unchanged line{{ l.count === 1 ? '' : 's' }}
</span><span v-else :class="`d-${l.kind}`">{{ l.kind === 'add' ? '+ ' : l.kind === 'del' ? '− ' : '  ' }}{{ l.text }}
</span></template></pre>
            <div class="ag-file-actions">
              <button v-if="loaded[c.path].steps" type="button" class="btn xs btn-ghost" @click="showRaw[c.path] = !showRaw[c.path]">
                {{ showRaw[c.path] ? "Preview" : "Raw" }}
              </button>
              <button type="button" class="btn xs" :disabled="busy" @click="act(() => agent.accept([c.path]))">
                <AppIcon name="check" :size="12" /> Accept
              </button>
            </div>
          </template>
        </div>
      </div>
    </div>

    <footer class="ag-review-foot">
      <button type="button" class="btn sm btn-primary" :disabled="busy || !agent.changes.length" @click="act(() => agent.accept())">
        <AppIcon name="check" :size="13" /> Accept all
      </button>
      <button type="button" class="btn sm" :disabled="busy" @click="askForChanges">Revise</button>
      <button type="button" class="btn sm btn-ghost" :disabled="busy || !agent.changes.length" @click="act(() => agent.discard())">
        Discard
      </button>
      <button type="button" class="btn sm btn-ghost ag-undo" :disabled="busy" title="Undo last accept" aria-label="Undo last accept" @click="agent.undoLast()">
        <AppIcon name="refresh" :size="13" /> Undo
      </button>
    </footer>
  </div>
</template>
