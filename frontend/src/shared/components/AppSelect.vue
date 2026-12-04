<script setup lang="ts">
import { computed, nextTick, onUnmounted, ref, watch } from "vue";

export interface SelectOption {
  value: string;
  label: string;
  /** Optional muted text shown on the right (e.g. a version). */
  hint?: string;
  disabled?: boolean;
}

const props = withDefaults(
  defineProps<{
    modelValue: string;
    options: readonly SelectOption[];
    ariaLabel?: string;
    placeholder?: string;
    disabled?: boolean;
    size?: "sm" | "md";
    mono?: boolean;
  }>(),
  { size: "md", placeholder: "Select…" }
);
const emit = defineEmits<{ (e: "update:modelValue", v: string): void }>();

const open = ref(false);
const active = ref(0);
const trigger = ref<HTMLButtonElement | null>(null);
const list = ref<HTMLElement | null>(null);
const pos = ref({ left: 0, top: 0, bottom: 0, width: 0, maxHeight: 280, above: false });
const uid = `sel-${Math.random().toString(36).slice(2, 9)}`;

const current = computed(() => props.options.find((o) => o.value === props.modelValue) ?? null);

function place() {
  const el = trigger.value;
  if (!el) return;
  const r = el.getBoundingClientRect();
  const below = window.innerHeight - r.bottom - 8;
  const above = r.top - 8;
  const want = Math.min(320, props.options.length * 34 + 10);
  const showAbove = below < Math.min(want, 180) && above > below;
  pos.value = {
    left: Math.max(8, Math.min(r.left, window.innerWidth - Math.max(r.width, 180) - 8)),
    top: r.bottom + 4,
    bottom: window.innerHeight - r.top + 4,
    width: Math.max(r.width, 180),
    maxHeight: Math.max(120, Math.min(320, showAbove ? above : below)),
    above: showAbove,
  };
}

async function openMenu() {
  if (props.disabled || open.value) return;
  place();
  active.value = Math.max(0, props.options.findIndex((o) => o.value === props.modelValue));
  open.value = true;
  await nextTick();
  scrollActive();
  window.addEventListener("scroll", onReflow, true);
  window.addEventListener("resize", onReflow);
  document.addEventListener("pointerdown", onOutside, true);
}

function closeMenu(focusTrigger = true) {
  if (!open.value) return;
  open.value = false;
  window.removeEventListener("scroll", onReflow, true);
  window.removeEventListener("resize", onReflow);
  document.removeEventListener("pointerdown", onOutside, true);
  if (focusTrigger) trigger.value?.focus();
}

function onReflow(e: Event) {
  if (e.type === "scroll" && list.value && e.target instanceof Node && list.value.contains(e.target)) return;
  closeMenu(false);
}

function onOutside(e: PointerEvent) {
  const t = e.target as Node;
  if (trigger.value?.contains(t) || list.value?.contains(t)) return;
  closeMenu(false);
}

function choose(i: number) {
  const o = props.options[i];
  if (!o || o.disabled) return;
  if (o.value !== props.modelValue) emit("update:modelValue", o.value);
  closeMenu();
}

function move(delta: number) {
  const n = props.options.length;
  if (!n) return;
  let i = active.value;
  for (let k = 0; k < n; k++) {
    i = (i + delta + n) % n;
    if (!props.options[i].disabled) break;
  }
  active.value = i;
  scrollActive();
}

function scrollActive() {
  void nextTick(() => {
    list.value?.querySelector<HTMLElement>(`[data-idx="${active.value}"]`)?.scrollIntoView({ block: "nearest" });
  });
}

let typed = "";
let typedAt = 0;
function onKey(e: KeyboardEvent) {
  if (!open.value) {
    if (["ArrowDown", "ArrowUp", "Enter", " "].includes(e.key)) {
      e.preventDefault();
      void openMenu();
    }
    return;
  }
  if (e.key === "ArrowDown") move(1);
  else if (e.key === "ArrowUp") move(-1);
  else if (e.key === "Home") (active.value = 0), scrollActive();
  else if (e.key === "End") (active.value = props.options.length - 1), scrollActive();
  else if (e.key === "Enter" || e.key === " ") choose(active.value);
  else if (e.key === "Escape" || e.key === "Tab") return closeMenu(e.key === "Escape");
  else if (e.key.length === 1) {
    const now = Date.now();
    typed = now - typedAt > 700 ? e.key.toLowerCase() : typed + e.key.toLowerCase();
    typedAt = now;
    const i = props.options.findIndex((o) => o.label.toLowerCase().startsWith(typed));
    if (i >= 0) (active.value = i), scrollActive();
  } else return;
  e.preventDefault();
}

watch(() => props.disabled, (d) => d && closeMenu(false));
onUnmounted(() => closeMenu(false));
</script>

<template>
  <button
    ref="trigger"
    type="button"
    class="app-select"
    :class="[`app-select-${size}`, { open, mono }]"
    :disabled="disabled"
    :aria-label="ariaLabel"
    aria-haspopup="listbox"
    :aria-expanded="open"
    :aria-controls="uid"
    data-keys-own
    @click="open ? closeMenu() : openMenu()"
    @keydown="onKey"
  >
    <span class="app-select-value" :class="{ placeholder: !current }">{{ current?.label ?? placeholder }}</span>
    <svg class="app-select-caret" width="12" height="12" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" aria-hidden="true"><path d="M6 9l6 6 6-6" /></svg>
  </button>
  <Teleport to=".app">
    <Transition name="app-select-pop">
      <ul
        v-if="open"
        :id="uid"
        ref="list"
        class="app-select-menu"
        :class="{ above: pos.above, mono }"
        role="listbox"
        :aria-label="ariaLabel"
        :style="{
          left: `${pos.left}px`,
          top: pos.above ? 'auto' : `${pos.top}px`,
          bottom: pos.above ? `${pos.bottom}px` : 'auto',
          minWidth: `${pos.width}px`,
          maxHeight: `${pos.maxHeight}px`,
        }"
      >
        <li
          v-for="(o, i) in options"
          :key="o.value"
          :data-idx="i"
          role="option"
          :aria-selected="o.value === modelValue"
          :aria-disabled="o.disabled"
          class="app-select-opt"
          :class="{ active: i === active, selected: o.value === modelValue, disabled: o.disabled }"
          @pointerenter="active = i"
          @click="choose(i)"
        >
          <span class="app-select-label">{{ o.label }}</span>
          <span v-if="o.hint" class="app-select-hint">{{ o.hint }}</span>
          <svg v-if="o.value === modelValue" class="app-select-check" width="13" height="13" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2.2" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><path d="M5 12.5l4.5 4.5L19 7.5" /></svg>
        </li>
      </ul>
    </Transition>
  </Teleport>
</template>
