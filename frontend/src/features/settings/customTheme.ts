/**
 * Custom theme packs. A custom pack is five gradient colors and a texture; everything else (both
 * modes' palettes, syntax colors, diagram and plugin tokens, the canvas texture) is derived here,
 * in OKLCH so lightness steps look even across hues.
 */
import type { MermaidPackVariables, PluginPackTokens, ThemePackMeta, ThemePackVariant } from "./themePacks";

export type TextureId =
  | "dots"
  | "grain"
  | "hatching"
  | "flow"
  | "digits"
  | "contour"
  | "braille"
  | "scanlines"
  | "halftone"
  | "none";

export const TEXTURES: Array<{ id: TextureId; label: string }> = [
  { id: "dots", label: "dot grid" },
  { id: "grain", label: "film grain" },
  { id: "hatching", label: "hatching" },
  { id: "flow", label: "flow lines" },
  { id: "digits", label: "digits" },
  { id: "contour", label: "contour bands" },
  { id: "braille", label: "braille" },
  { id: "scanlines", label: "scanlines" },
  { id: "halftone", label: "halftone" },
  { id: "none", label: "plain" },
];

/** Built-in packs name their texture in words; this maps them onto the shared generators. */
export function textureOf(pack: ThemePackMeta): TextureId {
  if (pack.texture) return pack.texture;
  const byEffect: Record<string, TextureId> = {
    "dot grid": "dots",
    "film grain": "grain",
    engraving: "hatching",
    "flow lines": "flow",
    ascii: "digits",
    "contour bands": "contour",
    braille: "braille",
    "CRT scanlines": "scanlines",
    halftone: "halftone",
  };
  return byEffect[pack.effect] ?? "dots";
}

export interface CustomPack {
  id: `custom-${string}`;
  name: string;
  stops: [string, string, string, string, string];
  texture: TextureId;
}

export const MAX_CUSTOM_PACKS = 12;

export function isCustomPack(v: unknown): v is CustomPack {
  const p = v as CustomPack;
  return (
    !!p &&
    typeof p.id === "string" &&
    p.id.startsWith("custom-") &&
    typeof p.name === "string" &&
    Array.isArray(p.stops) &&
    p.stops.length === 5 &&
    p.stops.every((s) => /^#[0-9a-f]{6}$/i.test(s)) &&
    TEXTURES.some((t) => t.id === p.texture)
  );
}

export function newCustomId(): CustomPack["id"] {
  return `custom-${Math.random().toString(36).slice(2, 8)}`;
}

/* ------------------------------------------------------------------ color math */

type Lch = [number, number, number];

function hexToRgb(hex: string): [number, number, number] {
  const n = parseInt(hex.slice(1), 16);
  return [((n >> 16) & 255) / 255, ((n >> 8) & 255) / 255, (n & 255) / 255];
}
const toLin = (c: number) => (c <= 0.04045 ? c / 12.92 : ((c + 0.055) / 1.055) ** 2.4);
const fromLin = (c: number) => (c <= 0.0031308 ? 12.92 * c : 1.055 * c ** (1 / 2.4) - 0.055);

export function toLch(hex: string): Lch {
  const [r, g, b] = hexToRgb(hex).map(toLin);
  const l = Math.cbrt(0.4122214708 * r + 0.5363325363 * g + 0.0514459929 * b);
  const m = Math.cbrt(0.2119034982 * r + 0.6806995451 * g + 0.1073969566 * b);
  const s = Math.cbrt(0.0883024619 * r + 0.2817188376 * g + 0.6299787005 * b);
  const L = 0.2104542553 * l + 0.793617785 * m - 0.0040720468 * s;
  const A = 1.9779984951 * l - 2.428592205 * m + 0.4505937099 * s;
  const B = 0.0259040371 * l + 0.7827717662 * m - 0.808675766 * s;
  const H = ((Math.atan2(B, A) * 180) / Math.PI + 360) % 360;
  return [L, Math.hypot(A, B), H];
}

function lchToRgb(L: number, C: number, H: number): [number, number, number] {
  const a = C * Math.cos((H * Math.PI) / 180);
  const b = C * Math.sin((H * Math.PI) / 180);
  const l = (L + 0.3963377774 * a + 0.2158037573 * b) ** 3;
  const m = (L - 0.1055613458 * a - 0.0638541728 * b) ** 3;
  const s = (L - 0.0894841775 * a - 1.291485548 * b) ** 3;
  return [
    4.0767416621 * l - 3.3077115913 * m + 0.2309699292 * s,
    -1.2684380046 * l + 2.6097574011 * m - 0.3413193965 * s,
    -0.0041960863 * l - 0.7034186147 * m + 1.707614701 * s,
  ];
}

/** OKLCH to hex, lowering chroma until the color fits in sRGB. */
export function lch(L: number, C: number, H: number): string {
  L = Math.min(1, Math.max(0, L));
  let c = Math.max(0, C);
  let rgb = lchToRgb(L, c, H);
  for (let i = 0; i < 24 && rgb.some((v) => v < -0.0005 || v > 1.0005); i++) {
    c *= 0.86;
    rgb = lchToRgb(L, c, H);
  }
  return (
    "#" +
    rgb
      .map((v) => Math.round(Math.min(1, Math.max(0, fromLin(Math.min(1, Math.max(0, v))))) * 255))
      .map((v) => v.toString(16).padStart(2, "0"))
      .join("")
  );
}

export function rgba(hex: string, a: number): string {
  const [r, g, b] = hexToRgb(hex).map((v) => Math.round(v * 255));
  return `rgba(${r}, ${g}, ${b}, ${a})`;
}

/* ------------------------------------------------------------------ palettes */

interface Derived {
  vars: Record<string, string>;
  variant: ThemePackVariant;
  /** Texture color for the canvas. */
  ink: string;
}

function roles(stops: string[]) {
  const l = stops.map(toLch);
  const byL = [...l].sort((a, b) => a[0] - b[0]);
  const dark = byL[0];
  const light = byL[byL.length - 1];
  const vivid = [...l].sort((a, b) => b[1] - a[1])[0];
  // A near-grey palette keeps a grey accent instead of inventing a hue.
  const accent: Lch = vivid[1] < 0.035 ? [light[0], 0, light[2]] : vivid;
  return { dark, light, accent };
}

function derive(stops: string[], mode: "dark" | "light"): Derived {
  const { dark, light, accent } = roles(stops);
  const tint = (c: Lch, max: number) => Math.min(c[1], max);
  const aH = accent[2];
  const aC = Math.min(accent[1], 0.17);

  let v: Record<string, string>;
  if (mode === "dark") {
    const bH = dark[2];
    const bC = tint(dark, 0.035);
    const fg = lch(0.94, tint(light, 0.025), light[2]);
    const bg = lch(0.18, bC, bH);
    v = {
      "--bg": bg,
      "--panel": lch(0.215, bC, bH),
      "--panel-2": lch(0.245, bC, bH),
      "--panel-3": lch(0.3, bC, bH),
      "--thumb": lch(0.35, bC, bH),
      "--code-bg": lch(0.16, bC, bH),
      "--fg": fg,
      "--fg-2": lch(0.8, tint(light, 0.02), light[2]),
      "--fg-3": lch(0.66, tint(light, 0.02), light[2]),
      "--accent": lch(Math.min(0.88, Math.max(0.74, accent[0])), aC, aH),
      "--accent-ink": lch(0.17, bC, bH),
      "--dot": rgba(fg, 0.08),
      "--hover": rgba(fg, 0.06),
      "--line": rgba(fg, 0.11),
      "--line-2": rgba(fg, 0.21),
      "--shadow": `inset 0 1px 0 ${rgba(fg, 0.05)}, 0 14px 34px ${rgba(lch(0.08, bC, bH), 0.55)}`,
      "--sheen": `linear-gradient(180deg, ${rgba(fg, 0.045)}, ${rgba(fg, 0)} 45%)`,
      "--scrim": rgba(lch(0.1, bC, bH), 0.62),
      "--c-kw": lch(0.8, 0.11, aH),
      "--c-ty": lch(0.82, 0.09, aH + 70),
      "--c-str": lch(0.84, 0.08, aH + 150),
      "--c-num": lch(0.8, 0.12, aH - 60),
      "--c-com": lch(0.6, 0.02, light[2]),
      "--c-fn": fg,
      "--c-attr": lch(0.8, 0.1, aH + 220),
      "--c-pre": lch(0.8, 0.1, aH + 220),
    };
  } else {
    const bH = light[2];
    const bC = tint(light, 0.03);
    const fg = lch(0.24, tint(dark, 0.04), dark[2]);
    const panel = lch(0.985, Math.min(bC, 0.012), bH);
    v = {
      "--bg": lch(0.94, bC, bH),
      "--panel": panel,
      "--panel-2": lch(0.96, bC, bH),
      "--panel-3": lch(0.9, bC, bH),
      "--thumb": "#ffffff",
      "--code-bg": lch(0.975, Math.min(bC, 0.015), bH),
      "--fg": fg,
      "--fg-2": lch(0.42, tint(dark, 0.035), dark[2]),
      "--fg-3": lch(0.53, tint(dark, 0.03), dark[2]),
      "--accent": lch(Math.min(0.5, Math.max(0.36, accent[0])), aC, aH),
      "--accent-ink": panel,
      "--dot": rgba(fg, 0.08),
      "--hover": rgba(fg, 0.055),
      "--line": rgba(fg, 0.11),
      "--line-2": rgba(fg, 0.2),
      "--shadow": `0 1px 2px ${rgba(fg, 0.05)}, 0 10px 26px ${rgba(fg, 0.09)}`,
      "--sheen": "linear-gradient(180deg, rgba(255, 255, 255, 0.72), rgba(255, 255, 255, 0) 45%)",
      "--scrim": rgba(fg, 0.34),
      "--c-kw": lch(0.45, 0.13, aH),
      "--c-ty": lch(0.47, 0.1, aH + 70),
      "--c-str": lch(0.47, 0.1, aH + 150),
      "--c-num": lch(0.5, 0.13, aH - 60),
      "--c-com": lch(0.58, 0.02, dark[2]),
      "--c-fn": fg,
      "--c-attr": lch(0.47, 0.12, aH + 220),
      "--c-pre": lch(0.47, 0.12, aH + 220),
    };
  }

  const pluginTokens: PluginPackTokens = {
    bg: v["--bg"],
    surface: mode === "dark" ? v["--panel-2"] : v["--panel"],
    panel: v["--panel"],
    text: v["--fg"],
    muted: v["--fg-2"],
    accent: v["--accent"],
    accentInk: v["--accent-ink"],
    success: mode === "dark" ? "#7FE3A8" : "#147A46",
    danger: mode === "dark" ? "#FF8994" : "#B92B3A",
    border: v["--line-2"],
  };
  const mermaid: MermaidPackVariables = {
    primaryColor: v["--panel-3"],
    primaryTextColor: v["--fg"],
    primaryBorderColor: v["--accent"],
    lineColor: v["--fg-3"],
    secondaryColor: v["--panel-2"],
    tertiaryColor: v["--panel"],
    edgeLabelBackground: v["--panel"],
    clusterBkg: v["--panel"],
    clusterBorder: v["--fg-3"],
    noteBkgColor: v["--panel-3"],
    noteBorderColor: v["--accent"],
    noteTextColor: v["--fg"],
    plotColorPalette: [v["--accent"], v["--c-ty"], v["--c-str"]].join(","),
  };
  return { vars: v, variant: { bodyBg: v["--bg"], pluginTokens, mermaid }, ink: v["--fg"] };
}

/** The pack as the rest of the app sees it. */
export function customToMeta(p: CustomPack): ThemePackMeta {
  return {
    id: p.id,
    name: p.name.trim() || "Untitled",
    effect: TEXTURES.find((t) => t.id === p.texture)?.label ?? "plain",
    texture: p.texture,
    custom: true,
    stops: p.stops,
    dark: derive(p.stops, "dark").variant,
    light: derive(p.stops, "light").variant,
  };
}

/* ------------------------------------------------------------------ textures */

export interface TextureLayers {
  image: string;
  size: string;
  position: string;
  /** Exact seamless vertical repeat distance (in px) for GPU-composited drift animations. */
  driftY: number;
}

const svgUrl = (svg: string) => `url("data:image/svg+xml,${encodeURIComponent(svg)}")`;

function deterministicGrainSvg(color: string, baseAlpha: number): string {
  // Deterministic PRNG over an 80x80 tile: crisp two-tone film grain without expensive <feTurbulence>.
  let seed = 0x5f3759df;
  const next = () => {
    seed = (Math.imul(seed, 1664525) + 1013904223) >>> 0;
    return seed / 4294967296;
  };
  const hi = Math.min(0.42, baseAlpha * 1.65);
  const lo = Math.min(0.24, baseAlpha * 0.85);
  const rectsLo: string[] = [];
  const rectsHi: string[] = [];
  for (let i = 0; i < 56; i++) {
    const x = Math.floor(next() * 79);
    const y = Math.floor(next() * 79);
    const sz = next() > 0.72 ? "1.4" : "1";
    const target = next() > 0.45 ? rectsHi : rectsLo;
    target.push(`<rect x='${x}' y='${y}' width='${sz}' height='${sz}'/>`);
  }
  return (
    `<svg xmlns='http://www.w3.org/2000/svg' width='80' height='80'>` +
    `<g fill='${color}' fill-opacity='${hi.toFixed(3)}'>${rectsHi.join("")}</g>` +
    `<g fill='${color}' fill-opacity='${lo.toFixed(3)}'>${rectsLo.join("")}</g>` +
    `</svg>`
  );
}

/**
 * Background layers for a texture drawn in `color` at `alpha`. `scale` shrinks or grows the
 * pattern (the gallery strips use a finer one than the canvas).
 */
export function textureLayers(id: TextureId, color: string, alpha: number, scale = 1): TextureLayers {
  const c = rgba(color, alpha);
  const round1 = (n: number) => Math.round(n * 10) / 10;
  const px = (n: number) => `${round1(n * scale)}px`;
  const driftFor = (period: number) => {
    if (period <= 0) return 0;
    const steps = Math.max(1, Math.round(120 / period));
    return round1(steps * period);
  };
  const one = (image: string, size: string, periodY: number, position = "0 0"): TextureLayers => ({
    image,
    size,
    position,
    driftY: driftFor(periodY),
  });
  switch (id) {
    case "dots": {
      const h = round1(22 * scale);
      return one(`radial-gradient(${c} 1px, transparent 1.3px)`, `${h}px ${h}px`, h);
    }
    case "grain": {
      const h = round1(80 * scale);
      return one(svgUrl(deterministicGrainSvg(color, alpha)), `${h}px ${h}px`, h);
    }
    case "hatching": {
      const pitch = round1(9 * scale);
      return one(`repeating-linear-gradient(-45deg, ${c} 0 1px, transparent 1px ${pitch}px)`, "auto", pitch * Math.SQRT2);
    }
    case "flow": {
      const h = round1(24 * scale);
      const svg = `<svg xmlns='http://www.w3.org/2000/svg' width='160' height='24' viewBox='0 0 160 24'><path d='M0 12 Q40 4 80 12 T160 12' fill='none' stroke='${color}' stroke-opacity='${alpha}' stroke-width='1'/></svg>`;
      return one(svgUrl(svg), `${px(160)} ${h}px`, h);
    }
    case "contour": {
      const h = round1(72 * scale);
      const svg = `<svg xmlns='http://www.w3.org/2000/svg' width='320' height='72' viewBox='0 0 320 72'><path d='M0 22 Q80 4 160 24 T320 20 M0 58 Q80 40 160 60 T320 56' fill='none' stroke='${color}' stroke-opacity='${alpha}' stroke-width='1'/></svg>`;
      return one(svgUrl(svg), `${px(320)} ${h}px`, h);
    }
    case "digits": {
      const h = round1(36 * scale);
      const rows = ["3 7 1 0 9 4", "8 2 6 5 1 3", "0 9 4 7 2 8"];
      const text = rows
        .map((r, i) => `<text x='2' y='${10 + i * 12}' font-family='monospace' font-size='9' fill='${color}' fill-opacity='${alpha}'>${r}</text>`)
        .join("");
      const svg = `<svg xmlns='http://www.w3.org/2000/svg' width='66' height='36'>${text}</svg>`;
      return one(svgUrl(svg), `${px(66)} ${h}px`, h);
    }
    case "braille": {
      const w = round1(14 * scale);
      const h = round1(16 * scale);
      return {
        image: `radial-gradient(${c} 1px, transparent 1.4px), radial-gradient(${rgba(color, alpha * 0.65)} 1px, transparent 1.4px)`,
        size: `${w}px ${h}px, ${w}px ${h}px`,
        position: `0 0, ${px(4)} ${px(8)}`,
        driftY: driftFor(h),
      };
    }
    case "scanlines": {
      const h = round1(4 * scale);
      return one(`repeating-linear-gradient(0deg, ${c} 0 1px, transparent 1px ${h}px)`, "auto", h);
    }
    case "halftone": {
      const h = round1(14 * scale);
      return one(`radial-gradient(${c} 1.1px, transparent 1.5px)`, `${h}px ${h}px`, h);
    }
    default:
      return one("none", "auto", 0);
  }
}

/**
 * How a pack looks as a gradient strip: the gradient (vertical, horizontal and diagonal), the
 * texture in the lightest color, masked so it sits on the darker end like ink on a print, and an
 * ink color for text on top.
 */
export function stripLook(stops: readonly string[], texture: TextureId, alpha = 0.55) {
  const s = stops;
  const at = `${s[0]} 0%, ${s[1]} 25%, ${s[2]} 50%, ${s[3]} 75%, ${s[4]} 100%`;
  const lightest = [...s].sort((a, b) => toLch(b)[0] - toLch(a)[0])[0];
  const tex = textureLayers(texture, lightest, alpha, 0.62);
  const darkFirst = toLch(s[0])[0] <= toLch(s[4])[0];
  const fadeBg = darkFirst
    ? `linear-gradient(180deg, transparent 15%, ${rgba(s[2], 0.45)} 50%, ${rgba(s[3], 0.85)} 75%, ${s[4]} 92%)`
    : `linear-gradient(0deg, transparent 15%, ${rgba(s[2], 0.45)} 50%, ${rgba(s[1], 0.85)} 75%, ${s[0]} 92%)`;
  return {
    gradient: `linear-gradient(180deg, ${at})`,
    gradientH: `linear-gradient(90deg, ${at})`,
    gradientDiag: `linear-gradient(135deg, ${at})`,
    fadeStyle: {
      background: fadeBg,
    },
    texStyle: {
      backgroundImage: tex.image,
      backgroundSize: tex.size,
      backgroundPosition: tex.position,
    },
    driftY: tex.driftY,
    ink: toLch(s[2])[0] > 0.62 ? "#141414" : "#ffffff",
  };
}

/* ------------------------------------------------------------------ CSS */

function block(selector: string, decls: Record<string, string>): string {
  return `${selector} {\n${Object.entries(decls)
    .map(([k, val]) => `  ${k}: ${val};`)
    .join("\n")}\n}`;
}

/** CSS for both modes of a custom pack, including its canvas texture and a soft accent glow. */
export function customPackCss(p: CustomPack): string {
  const out: string[] = [];
  for (const mode of ["dark", "light"] as const) {
    const d = derive(p.stops, mode);
    const sel = `.app[data-theme='${mode}'][data-theme-pack='${p.id}']`;
    out.push(block(sel, d.vars));
    const tex = textureLayers(p.texture, d.ink, mode === "dark" ? 0.07 : 0.08);
    const glow = `radial-gradient(ellipse 70% 52% at 78% 16%, ${rgba(d.vars["--accent"], mode === "dark" ? 0.07 : 0.09)}, transparent 72%)`;
    out.push(
      block(`.app[data-grid='on']${sel.slice(4)} .bg-grid`, {
        "background-image": `${glow}, ${tex.image}`,
        "background-size": `100% 100%, ${tex.size}`,
        "background-position": `0 0, ${tex.position}`,
      })
    );
  }
  return out.join("\n");
}

/* ------------------------------------------------------------------ generation */

/**
 * A random five-stop gradient in the spirit of the built-in packs: a deep base, a hue that drifts
 * as it brightens, and a light end.
 */
export function randomStops(): CustomPack["stops"] {
  const h = Math.random() * 360;
  const drift = (Math.random() < 0.5 ? -1 : 1) * (40 + Math.random() * 90);
  const c = 0.05 + Math.random() * 0.1;
  const steps = [0, 0.25, 0.5, 0.75, 1];
  const darkFirst = Math.random() < 0.7;
  const stops = steps.map((t) => {
    const L = 0.24 + t * 0.66;
    const C = c * (0.55 + Math.sin(t * Math.PI) * 0.9);
    return lch(L, C, h + drift * t);
  });
  return (darkFirst ? stops : stops.reverse()) as CustomPack["stops"];
}
