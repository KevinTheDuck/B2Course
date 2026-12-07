<script setup lang="ts">
import { computed, nextTick, ref, watch } from "vue";
import AppIcon from "@/shared/components/AppIcon.vue";
import { highlightCodeBlockHtml } from "@/shared/markdown";
import { useWorkspaceStore, type OutputTab } from "./store";

const props = defineProps<{
  focused: boolean;
  height: number;
}>();

const emit = defineEmits<{
  (e: "focus"): void;
  (e: "jump-diag", file: string, line: number, col: number): void;
}>();

const ws = useWorkspaceStore();
const listEl = ref<HTMLElement | null>(null);

const TABS: OutputTab[] = ["tests", "diag", "console", "hints"];

const tests = computed(() => ws.lastResult?.test_cases ?? []);
const diags = computed(() => ws.lastResult?.compile_diagnostics ?? []);
const passedCount = computed(() => tests.value.filter((t) => t.passed).length);
const consoleText = computed(() => {
  const res = ws.lastResult;
  if (!res) return "";
  const chunks: string[] = [];
  chunks.push(`[profile=${res.profile}] status=${res.status} (${res.duration_ms} ms)`);
  if (res.stdout) chunks.push(`--- stdout ---\n${res.stdout}`);
  if (res.stderr) chunks.push(`--- stderr ---\n${res.stderr}`);
  return chunks.join("\n\n");
});

const itemCount = computed(() => {
  if (ws.outTab === "tests") return tests.value.length;
  if (ws.outTab === "diag") return diags.value.length;
  return 0;
});

watch(
  () => ws.outCursor,
  async (idx) => {
    await nextTick();
    const el = listEl.value?.querySelector(`[data-out-idx="${idx}"]`) as HTMLElement | null;
    el?.scrollIntoView({ block: "nearest" });
  }
);

function cycleTab(delta: number) {
  const idx = TABS.indexOf(ws.outTab);
  ws.outTab = TABS[(idx + delta + TABS.length) % TABS.length];
  ws.outCursor = 0;
}

function moveCursor(delta: number) {
  const n = itemCount.value;
  if (n === 0) return;
  if (delta <= -9999) ws.outCursor = 0;
  else if (delta >= 9999) ws.outCursor = n - 1;
  else ws.outCursor = Math.max(0, Math.min(n - 1, ws.outCursor + delta));
}

function activateSelected() {
  if (ws.outTab === "diag") {
    const d = diags.value[ws.outCursor];
    if (d) emit("jump-diag", d.file, d.line, d.column);
  }
}

defineExpose({
  cycleTab,
  moveCursor,
  activateSelected,
});
</script>

<template>
  <section
    class="panel pane output"
    data-pane="output"
    :data-focused="focused ? 'true' : 'false'"
    :style="{ flex: `0 0 ${height}px` }"
    aria-label="Output"
    @mousedown="emit('focus')"
  >
    <div v-if="ws.runningKind" class="loadbar" />

    <div class="out-tabs" role="tablist">
      <button
        type="button"
        class="tab"
        :class="{ on: ws.outTab === 'tests' }"
        role="tab"
        :aria-selected="ws.outTab === 'tests' ? 'true' : 'false'"
        @click="ws.outTab = 'tests'"
      >
        Tests
        <span
          v-if="tests.length > 0"
          class="count"
          :class="ws.lastResult?.passed ? 'ok' : 'err'"
        >
          {{ passedCount }}/{{ tests.length }}
        </span>
      </button>

      <button
        type="button"
        class="tab"
        :class="{ on: ws.outTab === 'diag' }"
        role="tab"
        :aria-selected="ws.outTab === 'diag' ? 'true' : 'false'"
        @click="ws.outTab = 'diag'"
      >
        Problems
        <span v-if="diags.length > 0" class="count err">{{ diags.length }}</span>
      </button>

      <button
        type="button"
        class="tab"
        :class="{ on: ws.outTab === 'console' }"
        role="tab"
        :aria-selected="ws.outTab === 'console' ? 'true' : 'false'"
        @click="ws.outTab = 'console'"
      >
        Console
      </button>

      <button
        type="button"
        class="tab"
        :class="{ on: ws.outTab === 'hints' }"
        role="tab"
        :aria-selected="ws.outTab === 'hints' ? 'true' : 'false'"
        @click="ws.outTab = 'hints'"
      >
        Hints
        <span v-if="ws.hintLevel > 0" class="count warn">{{ ws.hintLevel }}</span>
      </button>

      <span style="flex: 1" />
      <span
        v-if="ws.lastResult?.sandbox_mode"
        class="chip mono"
        style="margin-bottom: 4px"
        title="Active runtime execution isolation"
      >
        {{ ws.lastResult.sandbox_mode }}
      </span>
      <span class="label mono" style="padding: 0 8px 6px">
        {{ ws.runningKind ? "running…" : ws.lastResult ? `${ws.lastResult.duration_ms} ms` : "" }}
      </span>
    </div>

    <div ref="listEl" class="scroll out-body">
      <!-- TESTS -->
      <template v-if="ws.outTab === 'tests'">
        <div v-if="ws.runningKind === 'test'" style="padding: 4px 0">
          <div style="height: 28px; border-radius: var(--r-sm); margin-bottom: 6px; background: var(--panel-2)" />
          <div style="height: 28px; border-radius: var(--r-sm); margin-bottom: 6px; background: var(--panel-2)" />
          <div style="height: 28px; border-radius: var(--r-sm); background: var(--panel-2)" />
        </div>
        <div v-else-if="tests.length === 0" class="empty">
          Click Test (or press <span class="kbd">Space</span> <span class="kbd">T</span>) to run the test suite.
        </div>
        <template v-else>
          <div
            v-for="(tc, idx) in tests"
            :key="tc.name + idx"
            :data-out-idx="idx"
            class="test-row"
            :class="{ 'kbd-sel': focused && idx === ws.outCursor }"
          >
            <span class="t-ic" :class="tc.passed ? 'ok' : 'err'">
              <AppIcon :name="tc.passed ? 'check' : 'cross'" :size="11" />
            </span>
            <div style="min-width: 0; flex: 1">
              <div class="mono" style="font-size: 0.92em">{{ tc.name }}</div>
              <div v-if="!tc.passed && tc.message" class="t-detail">{{ tc.message }}</div>
            </div>
          </div>
        </template>
      </template>

      <!-- PROBLEMS -->
      <template v-else-if="ws.outTab === 'diag'">
        <div v-if="diags.length === 0" class="empty">
          {{ ws.lastResult ? "No compile problems" : "Run or Test to check diagnostics" }}
        </div>
        <button
          v-for="(d, idx) in diags"
          :key="`${d.file}:${d.line}:${idx}`"
          :data-out-idx="idx"
          type="button"
          class="diag"
          :class="{ 'kbd-sel': focused && idx === ws.outCursor }"
          @click="emit('jump-diag', d.file, d.line, d.column)"
        >
          <span class="chip" :class="d.severity === 'warning' ? 'warn' : 'err'">
            {{ d.severity }}
          </span>
          <span class="mono label">{{ d.file }}:{{ d.line }}:{{ d.column }}</span>
          <span style="flex: 1">{{ d.message }}</span>
        </button>
      </template>

      <!-- CONSOLE -->
      <template v-else-if="ws.outTab === 'console'">
        <div v-if="!consoleText" class="empty">No output yet</div>
        <pre v-else class="con">{{ consoleText }}</pre>
      </template>

      <!-- HINTS -->
      <template v-else>
        <div v-if="ws.unlockedHints.length === 0" class="empty">
          Stuck? Unlock progressive hints before revealing the solution.
        </div>
        <div v-for="(h, i) in ws.unlockedHints" :key="i" class="hint pop">
          <div class="label mono" style="margin-bottom: 4px">Hint {{ i + 1 }}</div>
          <div>{{ h }}</div>
        </div>

        <div v-if="ws.solutionFiles.length > 0" style="margin-top: 10px">
          <div style="display: flex; align-items: center; justify-content: space-between; margin-bottom: 8px; gap: 8px">
            <span class="label mono">Solution unlocked ({{ ws.solutionFiles.length }} files)</span>
            <button type="button" class="btn sm btn-primary" @click="ws.applySolutionToWorkspace()">
              Apply solution to workspace
            </button>
          </div>
          <div v-for="sf in ws.solutionFiles" :key="sf.path" class="codeblock" style="margin-bottom: 10px">
            <div style="padding: 6px 12px; border-bottom: 1px solid var(--line); font-size: 0.82em" class="mono muted">
              {{ sf.path }}
            </div>
            <pre><code v-html="highlightCodeBlockHtml(sf.content, 'cpp')" /></pre>
          </div>
        </div>

        <div style="display: flex; gap: 8px; margin-top: 8px">
          <button type="button" class="btn sm" @click="ws.unlockNextHint()">
            <AppIcon name="hint" :size="14" />
            {{ ws.unlockedHints.length === 0 ? "Unlock hint 1" : ws.solutionFiles.length === 0 ? "Unlock next hint / solution" : "All hints unlocked" }}
          </button>
        </div>
      </template>
    </div>
  </section>
</template>
