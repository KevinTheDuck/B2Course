<script setup lang="ts">
import { computed } from "vue";
import AppIcon from "./AppIcon.vue";

const props = defineProps<{ page: number; pages: number }>();
const emit = defineEmits<{ (e: "update:page", v: number): void }>();

/** Page numbers with gaps (null) once there are more than 7 pages. */
const items = computed<(number | null)[]>(() => {
  const n = props.pages;
  const p = props.page;
  if (n <= 7) return Array.from({ length: n }, (_, i) => i + 1);
  const set = new Set([1, n, p - 1, p, p + 1].filter((x) => x >= 1 && x <= n));
  const sorted = [...set].sort((a, b) => a - b);
  const out: (number | null)[] = [];
  for (const x of sorted) {
    const prev = out[out.length - 1];
    if (typeof prev === "number" && x - prev > 1) out.push(null);
    out.push(x);
  }
  return out;
});

function go(p: number) {
  emit("update:page", Math.max(1, Math.min(props.pages, p)));
}
</script>

<template>
  <nav v-if="pages > 1" class="pager" aria-label="Pages">
    <button type="button" class="icon-sm" :disabled="page <= 1" aria-label="Previous page" @click="go(page - 1)">
      <AppIcon name="prev" :size="14" />
    </button>
    <template v-for="(it, i) in items" :key="i">
      <span v-if="it === null" class="pager-gap">…</span>
      <button
        v-else
        type="button"
        class="pager-num mono"
        :class="{ on: it === page }"
        :aria-current="it === page ? 'page' : undefined"
        @click="go(it)"
      >
        {{ it }}
      </button>
    </template>
    <button type="button" class="icon-sm" :disabled="page >= pages" aria-label="Next page" @click="go(page + 1)">
      <AppIcon name="next" :size="14" />
    </button>
  </nav>
</template>
