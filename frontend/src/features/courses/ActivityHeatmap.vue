<script setup lang="ts">
import { computed, onMounted, onUnmounted, ref } from "vue";
import type { ActivityDay } from "@b2course/api-client";
import { activityScore, formatMinutes, parseDay, dayKey } from "./activity";

const props = defineProps<{ days: ActivityDay[]; today: string }>();

const CELL = 12;
const GAP = 3;
const LABEL_W = 26;

const root = ref<HTMLElement | null>(null);
const weeks = ref(53);
let ro: ResizeObserver | null = null;

onMounted(() => {
  if (!root.value) return;
  ro = new ResizeObserver(([entry]) => {
    const w = entry.contentRect.width - LABEL_W;
    weeks.value = Math.max(10, Math.min(53, Math.floor((w + GAP) / (CELL + GAP))));
  });
  ro.observe(root.value);
});
onUnmounted(() => ro?.disconnect());

const byDay = computed(() => new Map(props.days.map((d) => [d.day, d])));

/** Score thresholds for levels 1–4: quartiles of the busiest day in view. */
const maxScore = computed(() => Math.max(0, ...props.days.map(activityScore)));
function level(score: number): number {
  if (score <= 0) return 0;
  const m = maxScore.value || 1;
  const r = score / m;
  return r > 0.75 ? 4 : r > 0.5 ? 3 : r > 0.25 ? 2 : 1;
}

interface Cell {
  key: string;
  date: Date;
  future: boolean;
  level: number;
  day: ActivityDay | undefined;
}

const todayDate = computed(() => parseDay(props.today) ?? new Date());

const columns = computed<Cell[][]>(() => {
  const end = todayDate.value;
  // Last column holds the current week (Sunday-first rows).
  const start = new Date(end.getFullYear(), end.getMonth(), end.getDate() - end.getDay() - (weeks.value - 1) * 7);
  const cols: Cell[][] = [];
  for (let c = 0; c < weeks.value; c++) {
    const col: Cell[] = [];
    for (let r = 0; r < 7; r++) {
      const date = new Date(start.getFullYear(), start.getMonth(), start.getDate() + c * 7 + r);
      const key = dayKey(date);
      const day = byDay.value.get(key);
      col.push({ key, date, future: date > end, level: level(day ? activityScore(day) : 0), day });
    }
    cols.push(col);
  }
  return cols;
});

const monthLabels = computed(() => {
  const out: { col: number; label: string }[] = [];
  let last = -1;
  columns.value.forEach((col, i) => {
    const m = col[0].date.getMonth();
    if (m !== last) {
      if (i > 0 || col[0].date.getDate() <= 7) out.push({ col: i, label: col[0].date.toLocaleString(undefined, { month: "short" }) });
      last = m;
    }
  });
  // Drop a label that would collide with the next one.
  return out.filter((l, i) => i === out.length - 1 || out[i + 1].col - l.col >= 3);
});

const tip = ref<{ x: number; y: number; title: string; lines: string[] } | null>(null);

function show(ev: MouseEvent, cell: Cell) {
  if (cell.future || !root.value) return;
  const host = root.value.getBoundingClientRect();
  const r = (ev.currentTarget as HTMLElement).getBoundingClientRect();
  const d = cell.day;
  const lines: string[] = [];
  if (d?.seconds) lines.push(formatMinutes(d.seconds));
  if (d?.steps) lines.push(`${d.steps} ${d.steps === 1 ? "step" : "steps"}`);
  if (d?.checks) lines.push(`${d.checks} ${d.checks === 1 ? "check" : "checks"}`);
  if (d?.runs) lines.push(`${d.runs} ${d.runs === 1 ? "run" : "runs"}`);
  tip.value = {
    x: r.left - host.left + r.width / 2,
    y: r.top - host.top,
    title: cell.date.toLocaleDateString(undefined, { weekday: "short", month: "short", day: "numeric" }),
    lines: lines.length ? lines : ["No activity"],
  };
}
</script>

<template>
  <div ref="root" class="hm" :style="{ '--cell': `${CELL}px`, '--gap': `${GAP}px`, '--lw': `${LABEL_W}px` }">
    <div class="hm-months" aria-hidden="true">
      <span v-for="m in monthLabels" :key="m.col" :style="{ left: `calc(var(--lw) + ${m.col} * (var(--cell) + var(--gap)))` }">
        {{ m.label }}
      </span>
    </div>
    <div class="hm-body" @mouseleave="tip = null">
      <div class="hm-days" aria-hidden="true">
        <span />
        <span>Mon</span>
        <span />
        <span>Wed</span>
        <span />
        <span>Fri</span>
        <span />
      </div>
      <div class="hm-grid" role="img" aria-label="Daily learning activity">
        <div v-for="(col, ci) in columns" :key="ci" class="hm-col">
          <span
            v-for="cell in col"
            :key="cell.key"
            class="hm-cell"
            :class="[`l${cell.level}`, { future: cell.future, today: cell.key === today }]"
            @mouseenter="show($event, cell)"
          />
        </div>
      </div>
    </div>
    <div class="hm-legend" aria-hidden="true">
      <span>Less</span>
      <span v-for="l in 5" :key="l" class="hm-cell" :class="`l${l - 1}`" />
      <span>More</span>
    </div>
    <div v-if="tip" class="hm-tip" :style="{ left: `${tip.x}px`, top: `${tip.y}px` }" role="tooltip">
      <strong>{{ tip.title }}</strong>
      <span>{{ tip.lines.join(" · ") }}</span>
    </div>
  </div>
</template>
