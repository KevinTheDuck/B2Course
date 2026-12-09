<script setup lang="ts">
import { computed, onMounted, onUnmounted, ref, watch } from "vue";
import type { DiagramBlock as DiagramBlockData } from "@b2course/api-client";

let mermaidPromise: Promise<typeof import("mermaid")["default"]> | null = null;
function loadMermaid() {
  if (!mermaidPromise) {
    mermaidPromise = import("mermaid").then((m) => m.default);
  }
  return mermaidPromise;
}
import { useSettingsStore } from "@/features/settings/store";
import type { ThemePackMeta } from "@/features/settings/themePacks";
import AppIcon from "@/shared/components/AppIcon.vue";

const props = defineProps<{
  diagram: DiagramBlockData;
  idHint: string;
}>();

const settings = useSettingsStore();
const whyOpen = ref(false);
const expanded = ref(false);
const zoom = ref(1);
const modalZoom = ref(1.25);
const rawSvg = ref("");
const renderError = ref("");

function prepareSvgMarkup(svgHtml: string, scale: number, fitContainer: boolean): string {
  if (!svgHtml || typeof DOMParser === "undefined") return svgHtml;
  try {
    const doc = new DOMParser().parseFromString(svgHtml, "image/svg+xml");
    const svg = doc.querySelector("svg");
    if (!svg) return svgHtml;

    let vbW = 0;
    let vbH = 0;
    const vb = svg.getAttribute("viewBox");
    if (vb) {
      const parts = vb.trim().split(/[\s,]+/).map(Number);
      if (parts.length === 4 && Number.isFinite(parts[2]) && Number.isFinite(parts[3])) {
        vbW = parts[2];
        vbH = parts[3];
      }
    }
    if (!vbW) {
      const wAttr = parseFloat(svg.getAttribute("width") || "");
      const hAttr = parseFloat(svg.getAttribute("height") || "");
      if (Number.isFinite(wAttr) && wAttr > 0) vbW = wAttr;
      if (Number.isFinite(hAttr) && hAttr > 0) vbH = hAttr;
    }

    // Remove Mermaid's restrictive inline max-width so diagrams stay readable and zoomable
    svg.removeAttribute("style");
    svg.setAttribute("preserveAspectRatio", "xMidYMid meet");

    if (vbW > 0 && vbH > 0) {
      const minReadable = Math.max(vbW, 420);
      const targetW = Math.round((fitContainer ? Math.max(minReadable, 680) : minReadable) * scale);
      const targetH = Math.round(targetW * (vbH / vbW));
      svg.setAttribute("width", `${targetW}px`);
      svg.setAttribute("height", `${targetH}px`);
      svg.style.width = `${targetW}px`;
      svg.style.height = `${targetH}px`;
      svg.style.maxWidth = "none";
      svg.style.display = "block";
    } else {
      svg.style.width = `${Math.round(scale * 100)}%`;
      svg.style.maxWidth = "none";
      svg.style.height = "auto";
      svg.style.display = "block";
    }
    return svg.outerHTML;
  } catch {
    return svgHtml;
  }
}

const inlineSvgHtml = computed(() => {
  const src = props.diagram.diagram_type === "svg" ? props.diagram.content : rawSvg.value;
  return prepareSvgMarkup(src, zoom.value, false);
});

const modalSvgHtml = computed(() => {
  const src = props.diagram.diagram_type === "svg" ? props.diagram.content : rawSvg.value;
  return prepareSvgMarkup(src, modalZoom.value, true);
});

function buildMermaidConfig(isDark: boolean, pack: ThemePackMeta) {
  const m = (isDark ? pack.dark : pack.light)?.mermaid;
  const baseDark = {
    darkMode: true,
    background: "transparent",
    fontFamily: "'Outfit', system-ui, -apple-system, sans-serif",
    fontSize: "15px",
    primaryColor: m?.primaryColor ?? "#1d2838",
    primaryTextColor: m?.primaryTextColor ?? "#f3f6fb",
    primaryBorderColor: m?.primaryBorderColor ?? "#6db5ff",
    lineColor: m?.lineColor ?? "#93a8c4",
    secondaryColor: m?.secondaryColor ?? "#18202c",
    tertiaryColor: m?.tertiaryColor ?? "#121822",
    mainBkg: m?.primaryColor ?? "#1d2838",
    secondBkg: m?.secondaryColor ?? "#18202c",
    nodeBorder: m?.primaryBorderColor ?? "#6db5ff",
    nodeTextColor: m?.primaryTextColor ?? "#f3f6fb",
    textColor: m?.primaryTextColor ?? "#f3f6fb",
    titleColor: m?.primaryTextColor ?? "#f3f6fb",
    edgeLabelBackground: m?.edgeLabelBackground ?? "#161b22",
    clusterBkg: m?.clusterBkg ?? "#151a23",
    clusterBorder: m?.clusterBorder ?? "#475569",
    classText: m?.primaryTextColor ?? "#f3f6fb",
    actorBkg: m?.primaryColor ?? "#1d2838",
    actorBorder: m?.primaryBorderColor ?? "#6db5ff",
    actorTextColor: m?.primaryTextColor ?? "#f3f6fb",
    actorLineColor: m?.clusterBorder ?? "#64748b",
    signalColor: m?.lineColor ?? "#e2e8f0",
    signalTextColor: m?.primaryTextColor ?? "#f3f6fb",
    labelBoxBkgColor: m?.edgeLabelBackground ?? "#161b22",
    labelBoxBorderColor: m?.clusterBorder ?? "#475569",
    labelTextColor: m?.primaryTextColor ?? "#f3f6fb",
    noteBkgColor: m?.noteBkgColor ?? "#262317",
    noteBorderColor: m?.noteBorderColor ?? "#fefa3d",
    noteTextColor: m?.noteTextColor ?? "#fef9c3",
    xyChart: {
      backgroundColor: "transparent",
      titleColor: m?.primaryTextColor ?? "#f3f6fb",
      xAxisLabelColor: m?.lineColor ?? "#cbd5e1",
      yAxisLabelColor: m?.lineColor ?? "#cbd5e1",
      xAxisTitleColor: m?.primaryTextColor ?? "#f3f6fb",
      yAxisTitleColor: m?.primaryTextColor ?? "#f3f6fb",
      xAxisLineColor: m?.clusterBorder ?? "#475569",
      yAxisLineColor: m?.clusterBorder ?? "#475569",
      plotColorPalette: m?.plotColorPalette ?? "#6db5ff,#5be38a,#ff8d97",
    },
  };
  const baseLight = {
    darkMode: false,
    background: "transparent",
    fontFamily: "'Outfit', system-ui, -apple-system, sans-serif",
    fontSize: "15px",
    primaryColor: m?.primaryColor ?? "#eef4ff",
    primaryTextColor: m?.primaryTextColor ?? "#0f172a",
    primaryBorderColor: m?.primaryBorderColor ?? "#2563eb",
    lineColor: m?.lineColor ?? "#475569",
    secondaryColor: m?.secondaryColor ?? "#f8fafc",
    tertiaryColor: m?.tertiaryColor ?? "#f1f5f9",
    mainBkg: m?.primaryColor ?? "#eef4ff",
    secondBkg: m?.secondaryColor ?? "#f8fafc",
    nodeBorder: m?.primaryBorderColor ?? "#2563eb",
    nodeTextColor: m?.primaryTextColor ?? "#0f172a",
    textColor: m?.primaryTextColor ?? "#0f172a",
    titleColor: m?.primaryTextColor ?? "#0f172a",
    edgeLabelBackground: m?.edgeLabelBackground ?? "#ffffff",
    clusterBkg: m?.clusterBkg ?? "#f8fafc",
    clusterBorder: m?.clusterBorder ?? "#94a3b8",
    classText: m?.primaryTextColor ?? "#0f172a",
    actorBkg: m?.primaryColor ?? "#eef4ff",
    actorBorder: m?.primaryBorderColor ?? "#2563eb",
    actorTextColor: m?.primaryTextColor ?? "#0f172a",
    actorLineColor: m?.clusterBorder ?? "#64748b",
    signalColor: m?.lineColor ?? "#334155",
    signalTextColor: m?.primaryTextColor ?? "#0f172a",
    labelBoxBkgColor: m?.edgeLabelBackground ?? "#ffffff",
    labelBoxBorderColor: m?.clusterBorder ?? "#94a3b8",
    labelTextColor: m?.primaryTextColor ?? "#0f172a",
    noteBkgColor: m?.noteBkgColor ?? "#fef9c3",
    noteBorderColor: m?.noteBorderColor ?? "#ca8a04",
    noteTextColor: m?.noteTextColor ?? "#422006",
    xyChart: {
      backgroundColor: "transparent",
      titleColor: m?.primaryTextColor ?? "#0f172a",
      xAxisLabelColor: m?.lineColor ?? "#334155",
      yAxisLabelColor: m?.lineColor ?? "#334155",
      xAxisTitleColor: m?.primaryTextColor ?? "#0f172a",
      yAxisTitleColor: m?.primaryTextColor ?? "#0f172a",
      xAxisLineColor: m?.clusterBorder ?? "#94a3b8",
      yAxisLineColor: m?.clusterBorder ?? "#94a3b8",
      plotColorPalette: m?.plotColorPalette ?? "#2563eb,#16a34a,#dc2626",
    },
  };

  return {
    startOnLoad: false,
    securityLevel: "strict" as const,
    theme: "base" as const,
    flowchart: {
      useMaxWidth: false,
      htmlLabels: true,
      nodeSpacing: 46,
      rankSpacing: 52,
      padding: 16,
      curve: "basis" as const,
    },
    class: {
      useMaxWidth: false,
      padding: 14,
    },
    sequence: {
      useMaxWidth: false,
      diagramMarginX: 28,
      diagramMarginY: 16,
      actorMargin: 52,
      boxMargin: 10,
      messageMargin: 36,
    },
    themeVariables: isDark ? baseDark : baseLight,
  };
}

async function renderMermaid() {
  if (props.diagram.diagram_type !== "mermaid") return;
  try {
    renderError.value = "";
    const mermaid = await loadMermaid();
    mermaid.initialize(buildMermaidConfig(settings.resolvedTheme === "dark", settings.activeThemePack));
    const uniqueId = `b2c_mmd_${props.idHint.replace(/[^a-zA-Z0-9_-]/g, "_")}_${Math.random()
      .toString(36)
      .slice(2, 7)}`;
    const { svg } = await mermaid.render(uniqueId, props.diagram.content);
    rawSvg.value = svg;
  } catch (err) {
    renderError.value = (err as Error).message;
  }
}

function stepZoom(delta: number, isModal = false) {
  if (isModal) {
    modalZoom.value = Math.max(0.6, Math.min(2.6, Number((modalZoom.value + delta).toFixed(2))));
  } else {
    zoom.value = Math.max(0.6, Math.min(2.2, Number((zoom.value + delta).toFixed(2))));
  }
}

function onWindowKeydown(ev: KeyboardEvent) {
  if (expanded.value && ev.key === "Escape") {
    ev.preventDefault();
    ev.stopImmediatePropagation();
    expanded.value = false;
  }
}

onMounted(() => {
  void renderMermaid();
  window.addEventListener("keydown", onWindowKeydown, true);
});

onUnmounted(() => {
  window.removeEventListener("keydown", onWindowKeydown, true);
});

watch(
  [() => props.diagram.content, () => settings.resolvedTheme, () => settings.activeThemePack],
  () => {
    void renderMermaid();
  }
);
</script>

<template>
  <figure class="block diagram-block" data-block-anchor="diagram" style="margin-left: 0; margin-right: 0">
    <div class="block-head">
      <span>Diagram</span>
      <span class="chip mono">{{ diagram.diagram_type }}</span>
      <span class="grow" />
      <div class="diagram-toolbar" role="group" aria-label="Diagram zoom controls">
        <button type="button" class="btn xs" title="Zoom out" @click="stepZoom(-0.2)">−</button>
        <button type="button" class="btn xs" title="Reset zoom" @click="zoom = 1">
          {{ Math.round(zoom * 100) }}%
        </button>
        <button type="button" class="btn xs" title="Zoom in" @click="stepZoom(0.2)">+</button>
        <button
          type="button"
          class="btn xs"
          title="Open large diagram view"
          @click="
            modalZoom = Math.max(1.2, zoom);
            expanded = true;
          "
        >
          <AppIcon name="max" :size="12" />
          Expand
        </button>
      </div>
    </div>

    <div
      v-if="diagram.diagram_type === 'svg'"
      class="diagram-canvas"
      role="img"
      :aria-label="diagram.caption"
    >
      <div class="diagram-stage" v-html="inlineSvgHtml" />
    </div>
    <div v-else class="diagram-canvas" role="img" :aria-label="diagram.caption">
      <div v-if="renderError" class="result err">
        <div><strong>This diagram couldn't be drawn</strong>{{ renderError }}</div>
      </div>
      <div v-else class="diagram-stage" v-html="inlineSvgHtml" />
    </div>

    <figcaption
      style="
        margin-top: 12px;
        display: flex;
        align-items: center;
        justify-content: space-between;
        gap: 10px;
        flex-wrap: wrap;
      "
    >
      <span class="muted" style="font-size: 0.92em">{{ diagram.caption }}</span>
      <button
        v-if="settings.state.diagramReasons && diagram.reason"
        type="button"
        class="btn btn-ghost sm"
        :aria-expanded="whyOpen ? 'true' : 'false'"
        @click="whyOpen = !whyOpen"
      >
        Why?
      </button>
    </figcaption>

    <Transition leave-active-class="leave-pop">
      <div v-if="whyOpen && settings.state.diagramReasons && diagram.reason" class="why pop">
        {{ diagram.reason }}
      </div>
    </Transition>

    <Teleport to=".app">
      <Transition enter-active-class="anim-fade" leave-active-class="leave-modal">
      <div
        v-if="expanded"
        class="diagram-modal-backdrop"
        role="dialog"
        aria-modal="true"
        :aria-label="diagram.caption"
        @click.self="expanded = false"
      >
        <div class="panel diagram-modal">
          <div class="diagram-modal-head">
            <div>
              <strong>{{ diagram.caption }}</strong>
              <span v-if="diagram.reason" class="muted" style="display: block; font-size: 0.85em; margin-top: 2px">
                {{ diagram.reason }}
              </span>
            </div>
            <div class="diagram-toolbar">
              <button type="button" class="btn sm" @click="stepZoom(-0.25, true)">−</button>
              <button type="button" class="btn sm" @click="modalZoom = 1.25">
                {{ Math.round(modalZoom * 100) }}%
              </button>
              <button type="button" class="btn sm" @click="stepZoom(0.25, true)">+</button>
              <button type="button" class="icon-sm" aria-label="Close expanded diagram" @click="expanded = false">
                <AppIcon name="close" :size="16" />
              </button>
            </div>
          </div>
          <div class="diagram-modal-body">
            <div class="diagram-stage" v-html="modalSvgHtml" />
          </div>
        </div>
      </div>
      </Transition>
    </Teleport>
  </figure>
</template>
