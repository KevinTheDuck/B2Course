<script setup lang="ts">
import { computed } from "vue";

/**
 * A panel that slides in from a side of its row (or the bottom of its column), moving like the
 * sidebar: the shell animates the space it takes from the layout, so neighbors glide aside, while
 * the panel keeps its size and springs in, or slides and fades out.
 *
 * `size` is the panel's width (height for "bottom") in px, `gap` the space kept beside it. On the
 * left and the bottom the gap sits between the panel and its neighbor; on the right it sits
 * between the panel and the outer edge.
 */
const props = withDefaults(
  defineProps<{
    open: boolean;
    side: "left" | "right" | "bottom";
    size: number;
    gap?: number;
    /** Take all remaining space instead of `size` (a maximized pane). */
    fill?: boolean;
    /** Skip the size animation, e.g. while the user drags a divider. */
    instant?: boolean;
    /** A panel inside another panel: it slides within its own space and never past it. */
    contained?: boolean;
  }>(),
  { gap: 0, fill: false, instant: false, contained: false }
);

const vertical = computed(() => props.side === "bottom");
const shellStyle = computed(() => {
  if (props.fill) return undefined;
  const v = props.open ? `${props.size + props.gap}px` : "0px";
  return vertical.value ? { height: v } : { width: v };
});
const innerStyle = computed(() => {
  if (props.fill) return undefined;
  const size = `${props.size}px`;
  if (props.side === "bottom") return { height: size };
  if (props.side === "right") return { width: size, right: `${props.gap}px` };
  return { width: size };
});
</script>

<template>
  <div
    class="slide-shell"
    :class="{ fill, instant, contained }"
    :data-side="side"
    :data-open="open ? 'true' : 'false'"
    :style="shellStyle"
  >
    <Transition :name="`slide-${side}`">
      <div v-if="open" class="slide-inner" :style="innerStyle">
        <slot />
      </div>
    </Transition>
  </div>
</template>

<style scoped>
.slide-shell {
  position: relative;
  flex: none;
  min-width: 0;
  min-height: 0;
  transition: width 0.46s var(--ease), height 0.46s var(--ease);
}
.slide-shell[data-side='left'],
.slide-shell[data-side='right'] { height: 100%; }
.slide-shell[data-side='bottom'] { width: 100%; }
.slide-shell.fill { flex: 1 1 auto; }
.slide-shell.instant { transition: none; }

.slide-inner {
  position: absolute;
  display: flex;
  flex-direction: column;
  min-width: 0;
  min-height: 0;
  contain: layout style;
}
.slide-inner > :deep(*) { flex: 1 1 auto; min-height: 0; }
[data-side='left'] > .slide-inner { top: 0; bottom: 0; left: 0; }
[data-side='right'] > .slide-inner { top: 0; bottom: 0; }
[data-side='bottom'] > .slide-inner { left: 0; right: 0; bottom: 0; }
.fill > .slide-inner { inset: 0; }

/* A spring in, with a light overshoot that stays a few px whatever the panel's size; a quicker
   ease out. */
.slide-left-enter-active,
.slide-right-enter-active,
.slide-bottom-enter-active { transition: transform 0.5s cubic-bezier(0.3, 1.25, 0.5, 1), opacity 0.24s var(--ease); }
.slide-left-leave-active,
.slide-right-leave-active,
.slide-bottom-leave-active { transition: transform 0.36s var(--ease), opacity 0.22s var(--ease) 0.06s; }
.slide-left-enter-from,
.slide-left-leave-to { transform: translateX(calc(-100% - 14px)) scale(0.98); opacity: 0; }
.slide-right-enter-from,
.slide-right-leave-to { transform: translateX(calc(100% + 14px)) scale(0.98); opacity: 0; }
.slide-bottom-enter-from,
.slide-bottom-leave-to { transform: translateY(calc(100% + 14px)) scale(0.98); opacity: 0; }

/* Contained: clipped to its own space, which grows as it slides, with no overshoot. */
.contained { overflow: hidden; }
.contained > .slide-inner { transition-timing-function: var(--ease) !important; }
.contained > .slide-left-enter-from,
.contained > .slide-left-leave-to { transform: translateX(-100%); }
.contained > .slide-bottom-enter-from,
.contained > .slide-bottom-leave-to { transform: translateY(100%); }
</style>
