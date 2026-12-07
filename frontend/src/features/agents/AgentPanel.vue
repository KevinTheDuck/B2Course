<script setup lang="ts">
import { computed, nextTick, onMounted, onUnmounted, ref, watch } from "vue";
import type { AgentEvent, AgentProviderId } from "@b2course/api-client";
import AppIcon from "@/shared/components/AppIcon.vue";
import SlidePanel from "@/shared/components/SlidePanel.vue";
import SegmentedControl from "@/shared/components/SegmentedControl.vue";
import AppSelect from "@/shared/components/AppSelect.vue";
import { renderMarkdown } from "@/shared/markdown";
import { useCoursesStore } from "@/features/courses/store";
import { useToastStore } from "@/shared/toast";
import { useAgentStore } from "./store";
import AgentReview from "./AgentReview.vue";
import AgentSetup from "./AgentSetup.vue";

const agent = useAgentStore();
const courses = useCoursesStore();
const toast = useToastStore();

const scrollEl = ref<HTMLElement | null>(null);
const inputEl = ref<HTMLTextAreaElement | null>(null);

const TUTOR_STARTERS = ["Explain simply", "Give an example", "Quiz me", "Hint for the lab"];
const AUTHOR_STARTERS = ["Fix validation issues", "Make it clearer", "Add a quick check", "Add a diagram"];

const PLUGIN_STARTERS = ["Runner for a new language", "Course kind for my subject", "A new lesson block", "A writing style"];
const starters = computed(() =>
  agent.mode === "tutor" ? TUTOR_STARTERS : agent.mode === "plugin" ? PLUGIN_STARTERS : AUTHOR_STARTERS
);
const currentStep = computed(() => courses.steps[courses.currentStepIdx] ?? null);
const contextLabel = computed(() => {
  if (agent.mode === "plugin") return "";
  if (!courses.currentChapter) return courses.currentCourse?.title ?? "";
  const ch = `Ch ${courses.currentChapter.number}`;
  return currentStep.value ? `${ch} · Step ${courses.currentStepIdx + 1}` : ch;
});

/** Groups the event stream into chat bubbles + collapsible "work" runs. */
type Item =
  | { type: "user"; key: number; text: string }
  | { type: "assistant"; key: number; html: string }
  | { type: "work"; key: number; lines: string[]; live: boolean }
  | { type: "error"; key: number; text: string };

function friendlyTool(e: AgentEvent): string {
  const t = (e.tool || "").replace(/^mcp__b2course__/, "");
  const d = e.detail ? ` ${shortPath(e.detail)}` : "";
  if (/^(Read|read_file|Shell)$/i.test(t)) return `Reading${d}`;
  if (/^(Grep|Glob|search|grep_search|glob)$/i.test(t)) return `Searching${d}`;
  if (/^(Edit|Write|MultiEdit|replace|write_file)$/i.test(t)) return `Editing${d}`;
  if (/validate_and_test_unit/.test(t)) return "Checking the chapter and running lab tests";
  if (/get_ledger/.test(t)) return "Checking what the course has covered so far";
  if (/list_plugins/.test(t)) return "Looking at installed plugins";
  if (/get_next_slice|list_slices/.test(t)) return "Reading the source book";
  return `Using ${t || "a tool"}`;
}

function shortPath(p: string): string {
  const parts = p.split("/").filter(Boolean);
  return parts.length > 3 ? `…/${parts.slice(-2).join("/")}` : p;
}

const items = computed<Item[]>(() => {
  const out: Item[] = [];
  let work: Extract<Item, { type: "work" }> | null = null;
  const evs = agent.sessionEvents;
  for (const e of evs) {
    if (e.kind === "tool" || e.kind === "status") {
      if (!work) {
        work = { type: "work", key: e.seq, lines: [], live: false };
        out.push(work);
      }
      if (e.kind === "tool") work.lines.push(friendlyTool(e));
      continue;
    }
    if (e.kind === "done") {
      work = null;
      continue;
    }
    work = null;
    if (e.kind === "user") out.push({ type: "user", key: e.seq, text: e.text ?? "" });
    else if (e.kind === "text") out.push({ type: "assistant", key: e.seq, html: renderMarkdown(e.text ?? "") });
    else if (e.kind === "error") out.push({ type: "error", key: e.seq, text: e.text ?? "Something went wrong" });
  }
  // Hide work groups that only contained status pings (no actual tool use).
  for (let i = out.length - 1; i >= 0; i--) {
    const it = out[i];
    if (it.type === "work" && !it.lines.length) out.splice(i, 1);
  }
  if (agent.running) {
    const last = out[out.length - 1];
    if (last?.type === "work") last.live = true;
    else out.push({ type: "work", key: -1, lines: [], live: true });
  }
  return out;
});

const usageLabel = computed(() => {
  const u = agent.session?.usage;
  if (!u) return "";
  const total = u.input_tokens + u.output_tokens + u.cached_tokens;
  if (!total) return "";
  const k = (n: number) => (n >= 1000 ? `${(n / 1000).toFixed(n >= 10000 ? 0 : 1)}k` : String(n));
  return `${k(u.input_tokens + u.cached_tokens)} in · ${k(u.output_tokens)} out`;
});

const turnsLeft = computed(() =>
  agent.session ? Math.max(0, agent.session.max_turns - agent.session.turn_count) : null
);

function send(text?: string) {
  const body = (text ?? agent.draftText).trim();
  if (!body) return;
  void agent.send(body);
}

function onKeydown(e: KeyboardEvent) {
  if (e.key === "Enter" && !e.shiftKey && !e.isComposing) {
    e.preventDefault();
    send();
  } else if (e.key === "Escape") {
    agent.open = false;
  }
}

function autoGrow() {
  const el = inputEl.value;
  if (!el) return;
  el.style.height = "auto";
  el.style.height = `${Math.min(el.scrollHeight, 180)}px`;
}

watch(
  () => agent.sessionEvents.length + (agent.running ? 1 : 0),
  async () => {
    await nextTick();
    const el = scrollEl.value;
    if (el && el.scrollHeight - el.scrollTop - el.clientHeight < 160) el.scrollTop = el.scrollHeight;
  }
);

watch(
  () => agent.open,
  async (o) => {
    if (!o) return;
    await nextTick();
    if (agent.view === "chat") inputEl.value?.focus();
    const el = scrollEl.value;
    if (el) el.scrollTop = el.scrollHeight;
  }
);
watch(
  () => agent.draftText,
  async (v) => {
    await nextTick();
    autoGrow();
    // Text set from elsewhere (prefill): focus and put the cursor at the end so typing continues it.
    const el = inputEl.value;
    if (el && document.activeElement !== el && v) {
      el.focus();
      el.setSelectionRange(v.length, v.length);
    }
  }
);

const providerOptions = computed(() => agent.readyProviders);
const EFFORT_LABELS: Record<string, string> = { low: "Low", medium: "Medium", high: "High", xhigh: "Extra high", max: "Max" };
const effortLabel = (e: string) => EFFORT_LABELS[e] ?? e;

function copyMessage(html: string) {
  const tmp = document.createElement("div");
  tmp.innerHTML = html;
  void navigator.clipboard.writeText(tmp.innerText).then(
    () => toast.show("Copied", "ok", 1200),
    () => toast.show("Copy failed", "err")
  );
}

function onGlobalKey(e: KeyboardEvent) {
  if ((e.ctrlKey || e.metaKey) && !e.shiftKey && e.key.toLowerCase() === "j") {
    e.preventDefault();
    if (agent.open) agent.open = false;
    else agent.openPanel();
  }
}

onMounted(() => {
  window.addEventListener("keydown", onGlobalKey);
  if (!agent.providers.length) void agent.loadProviders();
});
onUnmounted(() => window.removeEventListener("keydown", onGlobalKey));
</script>

<template>
  <SlidePanel class="agent-shell" side="right" :open="agent.open" :size="440" :gap="12">
    <aside class="agent-panel panel" aria-label="Assistant">
      <header class="ag-head">
        <SegmentedControl
          :model-value="agent.mode"
          :options="[
            { value: 'tutor', label: 'Ask' },
            { value: 'author', label: 'Edit' },
            { value: 'plugin', label: 'Plugin' },
          ]"
          aria-label="Assistant mode"
          @update:model-value="(m) => { agent.mode = m as 'tutor' | 'author' | 'plugin'; agent.view = 'chat'; }"
        />
        <div class="ag-head-actions">
          <button
            type="button"
            class="icon-sm"
            title="New conversation"
            aria-label="New conversation"
            :disabled="agent.running"
            @click="agent.newConversation()"
          >
            <AppIcon name="plus" :size="15" />
          </button>
          <button
            type="button"
            class="icon-sm"
            :class="{ on: agent.view === 'setup' }"
            title="Agent setup"
            aria-label="Agent setup"
            @click="agent.view = agent.view === 'setup' ? 'chat' : 'setup'"
          >
            <AppIcon name="gear" :size="15" />
          </button>
          <button type="button" class="icon-sm" title="Close (Ctrl+J)" aria-label="Close" @click="agent.open = false">
            <AppIcon name="close" :size="15" />
          </button>
        </div>
      </header>

      <AgentSetup v-if="agent.view === 'setup' || (!agent.loadingProviders && agent.providers.length && !agent.provider)" />

      <AgentReview v-else-if="agent.view === 'review'" @back="agent.view = 'chat'" />

      <template v-else>
        <div class="ag-provider">
          <AppSelect
            v-if="providerOptions.length > 1"
            size="sm"
            :model-value="agent.provider?.id ?? ''"
            :options="providerOptions.map((p) => ({ value: p.id, label: p.label, hint: p.experimental ? 'beta' : undefined }))"
            aria-label="Agent"
            @update:model-value="(v) => agent.setProvider(v as AgentProviderId)"
          />
          <span v-else-if="agent.provider" class="ag-provider-name">{{ agent.provider.label }}</span>
          <AppSelect
            v-if="agent.provider"
            size="sm"
            :model-value="agent.modelFor(agent.mode)"
            :options="agent.provider.models.map((m) => ({ value: m.id, label: m.label }))"
            aria-label="Model"
            @update:model-value="(v) => agent.setModel(agent.mode, v)"
          />
          <AppSelect
            v-if="agent.provider?.efforts.length"
            size="sm"
            :model-value="agent.effortFor(agent.mode)"
            :options="[{ value: '', label: 'Effort' }, ...agent.provider.efforts.map((e) => ({ value: e, label: effortLabel(e) }))]"
            aria-label="Effort"
            @update:model-value="(v) => agent.setEffort(agent.mode, v)"
          />
          <span v-if="usageLabel" class="ag-usage mono" :title="`Tokens used in this conversation. Turns left before a fresh one: ${turnsLeft}`">{{ usageLabel }}</span>
        </div>

        <div ref="scrollEl" class="ag-scroll">
          <div v-if="!items.length" class="ag-empty">
            <div class="ag-starters">
              <button v-for="s in starters" :key="s" type="button" class="ag-starter" @click="send(s)">{{ s }}</button>
            </div>
          </div>

          <template v-for="it in items" :key="`${it.type}-${it.key}`">
            <div v-if="it.type === 'user'" class="ag-msg ag-user">{{ it.text }}</div>
            <div v-else-if="it.type === 'assistant'" class="ag-msg ag-bot">
              <div class="md" v-html="it.html" />
              <button type="button" class="icon-sm ag-copy" title="Copy" aria-label="Copy answer" @click="copyMessage(it.html)">
                <AppIcon name="copy" :size="13" />
              </button>
            </div>
            <div v-else-if="it.type === 'error'" class="ag-msg ag-err">
              <AppIcon name="alert" :size="14" />
              <span>{{ it.text }}</span>
            </div>
            <details v-else class="ag-work" :open="it.live">
              <summary>
                <span v-if="it.live" class="spinner" />
                <AppIcon v-else name="check" :size="13" />
                <span>{{ it.live ? (it.lines.at(-1) ?? "Thinking…") : `${it.lines.length} step${it.lines.length === 1 ? "" : "s"}` }}</span>
              </summary>
              <ul v-if="it.lines.length">
                <li v-for="(l, i) in it.lines" :key="i">{{ l }}</li>
              </ul>
            </details>
          </template>
        </div>

        <button
          v-if="agent.editsDraft && agent.changes.length && !agent.running"
          type="button"
          class="ag-review-bar"
          @click="agent.view = 'review'"
        >
          <span class="ag-review-dot" />
          <span>Review {{ agent.changes.length }}</span>
          <AppIcon name="next" :size="14" />
        </button>

        <details v-if="agent.mode === 'author' && agent.notes.length" class="ag-notes">
          <summary>
            <span>Notes {{ agent.notes.length }}</span>
            <button type="button" class="btn xs" :disabled="agent.running" @click.prevent="agent.sendNotes()">Send to agent</button>
          </summary>
          <ul>
            <li v-for="n in agent.notes" :key="n.id">
              <span class="ag-note-body"><span v-if="n.quote" class="muted">“{{ n.quote.slice(0, 60) }}” </span>{{ n.body }}</span>
              <button type="button" class="icon-sm" title="Resolve" aria-label="Resolve note" @click="agent.resolveNote(n.id)">
                <AppIcon name="check" :size="12" />
              </button>
            </li>
          </ul>
        </details>

        <footer class="ag-compose">
          <div class="ag-chips">
            <span v-if="contextLabel" class="chip ag-ctx" :title="currentStep?.title">{{ contextLabel }}</span>
            <span v-if="agent.attachment" class="chip ag-sel" :title="agent.attachment.selection">
              “{{ agent.attachment.selection.slice(0, 48) }}{{ agent.attachment.selection.length > 48 ? "…" : "" }}”
              <button type="button" aria-label="Remove selection" @click="agent.attachment = null">
                <AppIcon name="close" :size="11" />
              </button>
            </span>
          </div>
          <div class="ag-input-row">
            <textarea
              ref="inputEl"
              v-model="agent.draftText"
              class="ag-input"
              rows="1"
              :placeholder="agent.mode === 'tutor' ? 'Ask…' : agent.mode === 'plugin' ? 'What should the plugin do?' : 'Describe a change…'"
              @keydown="onKeydown"
              @input="autoGrow"
            />
            <button
              v-if="agent.running"
              type="button"
              class="btn sm"
              title="Stop"
              @click="agent.cancel()"
            >
              <span class="ag-stop" /> Stop
            </button>
            <button
              v-if="!agent.running && agent.mode === 'author'"
              type="button"
              class="btn sm"
              :disabled="!agent.draftText.trim()"
              title="Save as a review note (send later)"
              @click="agent.addNote(agent.draftText)"
            >
              <AppIcon name="notes" :size="13" />
            </button>
            <button
              v-if="!agent.running"
              type="button"
              class="btn sm btn-primary"
              :disabled="!agent.draftText.trim() || agent.sending"
              title="Send (Enter)"
              @click="send()"
            >
              <AppIcon name="send" :size="13" />
            </button>
          </div>
        </footer>
      </template>
    </aside>
  </SlidePanel>
</template>
