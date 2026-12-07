import type { TextureId } from "./customTheme";

export type BuiltinPackId =
  | "default"
  | "moon-haze"
  | "moss-light"
  | "cedar-smoke"
  | "snow-country"
  | "fuji-morning"
  | "lantern-dusk"
  | "shrine-gate"
  | "red-horizon";

/** Built-in packs, plus packs the user made in the theme editor. */
export type ThemePackId = BuiltinPackId | `custom-${string}`;

export interface MermaidPackVariables {
  primaryColor: string;
  primaryTextColor: string;
  primaryBorderColor: string;
  lineColor: string;
  secondaryColor: string;
  tertiaryColor: string;
  edgeLabelBackground: string;
  clusterBkg: string;
  clusterBorder: string;
  noteBkgColor: string;
  noteBorderColor: string;
  noteTextColor: string;
  plotColorPalette: string;
}

export interface PluginPackTokens {
  bg: string;
  surface: string;
  panel: string;
  text: string;
  muted: string;
  accent: string;
  accentInk: string;
  success: string;
  danger: string;
  border: string;
}

export interface ThemePackVariant {
  bodyBg: string;
  pluginTokens: PluginPackTokens;
  mermaid: MermaidPackVariables;
}

export interface ThemePackMeta {
  id: ThemePackId;
  name: string;
  effect: string;
  stops: [string, string, string, string, string];
  /** Set on custom packs; built-in packs name their texture in `effect`. */
  texture?: TextureId;
  custom?: boolean;
  dark?: ThemePackVariant;
  light?: ThemePackVariant;
}

export const THEME_PACKS: ThemePackMeta[] = [
  {
    id: "default",
    name: "Studio Mono",
    effect: "dot grid",
    stops: ["#0D0D0D", "#1B1B1B", "#2E2E2E", "#8E8E8E", "#F2F2F2"],
  },
  {
    id: "moon-haze",
    name: "Moon Haze",
    effect: "film grain",
    stops: ["#3A404E", "#A19E99", "#E2D8C7", "#747883", "#232836"],
    dark: {
      bodyBg: "#1c212d",
      pluginTokens: {
        bg: "#191e29",
        surface: "#29303f",
        panel: "#232836",
        text: "#ECE6DA",
        muted: "#B4B1AC",
        accent: "#E2D8C7",
        accentInk: "#1B1F2A",
        success: "#7FE3A8",
        danger: "#FF8994",
        border: "rgba(226, 216, 199, 0.16)",
      },
      mermaid: {
        primaryColor: "#2e3545",
        primaryTextColor: "#ece6da",
        primaryBorderColor: "#e2d8c7",
        lineColor: "#a19e99",
        secondaryColor: "#252b38",
        tertiaryColor: "#1d222e",
        edgeLabelBackground: "#212633",
        clusterBkg: "#1e232f",
        clusterBorder: "#747883",
        noteBkgColor: "#33353c",
        noteBorderColor: "#e2d8c7",
        noteTextColor: "#f2ece1",
        plotColorPalette: "#e2d8c7,#8ec5fc,#7fe3a8",
      },
    },
    light: {
      bodyBg: "#ebe6dd",
      pluginTokens: {
        bg: "#F6F3ED",
        surface: "#FFFFFF",
        panel: "#EFECE4",
        text: "#232836",
        muted: "#565C6B",
        accent: "#3A404E",
        accentInk: "#F6F3ED",
        success: "#147A46",
        danger: "#B92B3A",
        border: "rgba(35, 40, 54, 0.14)",
      },
      mermaid: {
        primaryColor: "#e9e3d7",
        primaryTextColor: "#232836",
        primaryBorderColor: "#3a404e",
        lineColor: "#747883",
        secondaryColor: "#f6f3ed",
        tertiaryColor: "#e2d8c7",
        edgeLabelBackground: "#f6f3ed",
        clusterBkg: "#eae5da",
        clusterBorder: "#a19e99",
        noteBkgColor: "#e2d8c7",
        noteBorderColor: "#3a404e",
        noteTextColor: "#232836",
        plotColorPalette: "#3a404e,#5c7aa8,#147a46",
      },
    },
  },
  {
    id: "moss-light",
    name: "Moss Light",
    effect: "engraving",
    stops: ["#DFE3D3", "#A6B79C", "#5D765D", "#223225", "#090D0A"],
    dark: {
      bodyBg: "#0c110d",
      pluginTokens: {
        bg: "#0B100C",
        surface: "#1B281E",
        panel: "#141E16",
        text: "#E6EAD9",
        muted: "#A6B79C",
        accent: "#A6B79C",
        accentInk: "#090D0A",
        success: "#86E89F",
        danger: "#F28B82",
        border: "rgba(166, 183, 156, 0.18)",
      },
      mermaid: {
        primaryColor: "#1d2c20",
        primaryTextColor: "#dfe3d3",
        primaryBorderColor: "#a6b79c",
        lineColor: "#8ea688",
        secondaryColor: "#162118",
        tertiaryColor: "#0e150f",
        edgeLabelBackground: "#141d15",
        clusterBkg: "#111912",
        clusterBorder: "#5d765d",
        noteBkgColor: "#233122",
        noteBorderColor: "#dfe3d3",
        noteTextColor: "#eff3e6",
        plotColorPalette: "#a6b79c,#dfe3d3,#86e89f",
      },
    },
    light: {
      bodyBg: "#e3e7da",
      pluginTokens: {
        bg: "#EFF2E8",
        surface: "#F9FBF5",
        panel: "#E8EDE0",
        text: "#18241A",
        muted: "#465B47",
        accent: "#223225",
        accentInk: "#EFF2E8",
        success: "#1A7742",
        danger: "#B3313B",
        border: "rgba(34, 50, 37, 0.15)",
      },
      mermaid: {
        primaryColor: "#dce3d0",
        primaryTextColor: "#18241a",
        primaryBorderColor: "#223225",
        lineColor: "#5d765d",
        secondaryColor: "#eef2e6",
        tertiaryColor: "#cbd5bf",
        edgeLabelBackground: "#f6f8f1",
        clusterBkg: "#e2e8d8",
        clusterBorder: "#5d765d",
        noteBkgColor: "#dfe3d3",
        noteBorderColor: "#223225",
        noteTextColor: "#18241a",
        plotColorPalette: "#223225,#5d765d,#1a7742",
      },
    },
  },
  {
    id: "cedar-smoke",
    name: "Cedar Smoke",
    effect: "flow lines",
    stops: ["#1E1A17", "#3A312A", "#685B50", "#A09487", "#CFC6BA"],
    dark: {
      bodyBg: "#181412",
      pluginTokens: {
        bg: "#161210",
        surface: "#302822",
        panel: "#251F1B",
        text: "#EAE3DA",
        muted: "#B5AAA0",
        accent: "#CFC6BA",
        accentInk: "#1E1A17",
        success: "#8FD694",
        danger: "#F08A7B",
        border: "rgba(207, 198, 186, 0.16)",
      },
      mermaid: {
        primaryColor: "#332b24",
        primaryTextColor: "#ece5dc",
        primaryBorderColor: "#cfc6ba",
        lineColor: "#a09487",
        secondaryColor: "#28221d",
        tertiaryColor: "#1e1a17",
        edgeLabelBackground: "#231d19",
        clusterBkg: "#201b17",
        clusterBorder: "#685b50",
        noteBkgColor: "#3a312a",
        noteBorderColor: "#d9c8b4",
        noteTextColor: "#f3ece4",
        plotColorPalette: "#cfc6ba,#d99b66,#8fd694",
      },
    },
    light: {
      bodyBg: "#ebe5de",
      pluginTokens: {
        bg: "#F5F1EC",
        surface: "#FCF9F6",
        panel: "#EFEAE3",
        text: "#221D19",
        muted: "#5C5046",
        accent: "#3A312A",
        accentInk: "#FAF7F2",
        success: "#1A7643",
        danger: "#AF3228",
        border: "rgba(58, 49, 42, 0.15)",
      },
      mermaid: {
        primaryColor: "#e6dfd6",
        primaryTextColor: "#221d19",
        primaryBorderColor: "#3a312a",
        lineColor: "#685b50",
        secondaryColor: "#f5f1ec",
        tertiaryColor: "#cfc6ba",
        edgeLabelBackground: "#fbf8f4",
        clusterBkg: "#eae3da",
        clusterBorder: "#a09487",
        noteBkgColor: "#dfd6cb",
        noteBorderColor: "#3a312a",
        noteTextColor: "#221d19",
        plotColorPalette: "#3a312a,#8c5e3c,#1a7643",
      },
    },
  },
  {
    id: "snow-country",
    name: "Snow Country",
    effect: "ascii",
    stops: ["#D6DADF", "#C7CDD4", "#9BA2AC", "#59606B", "#252A32"],
    dark: {
      bodyBg: "#1b2028",
      pluginTokens: {
        bg: "#171c23",
        surface: "#29303b",
        panel: "#222730",
        text: "#E6E9EE",
        muted: "#A6AEB8",
        accent: "#D6DADF",
        accentInk: "#1B2028",
        success: "#7BE0A3",
        danger: "#FF8491",
        border: "rgba(214, 218, 223, 0.16)",
      },
      mermaid: {
        primaryColor: "#2a303b",
        primaryTextColor: "#e6e9ee",
        primaryBorderColor: "#c7cdd4",
        lineColor: "#9ba2ac",
        secondaryColor: "#222730",
        tertiaryColor: "#1b2028",
        edgeLabelBackground: "#1f242c",
        clusterBkg: "#1e232b",
        clusterBorder: "#59606b",
        noteBkgColor: "#313844",
        noteBorderColor: "#d6dadf",
        noteTextColor: "#eef1f5",
        plotColorPalette: "#d6dadf,#7eb4e8,#7be0a3",
      },
    },
    light: {
      bodyBg: "#dfe3e8",
      pluginTokens: {
        bg: "#E6EAEE",
        surface: "#F2F4F7",
        panel: "#EAEEF2",
        text: "#1F242B",
        muted: "#59606B",
        accent: "#252A32",
        accentInk: "#F2F4F7",
        success: "#147A46",
        danger: "#C0293B",
        border: "rgba(37, 42, 50, 0.14)",
      },
      mermaid: {
        primaryColor: "#e6eaef",
        primaryTextColor: "#1f242b",
        primaryBorderColor: "#59606b",
        lineColor: "#59606b",
        secondaryColor: "#f1f4f7",
        tertiaryColor: "#d6dadf",
        edgeLabelBackground: "#f2f4f7",
        clusterBkg: "#e1e5ea",
        clusterBorder: "#9ba2ac",
        noteBkgColor: "#eef2f6",
        noteBorderColor: "#252a32",
        noteTextColor: "#1f242b",
        plotColorPalette: "#252a32,#3d6899,#147a46",
      },
    },
  },
  {
    id: "fuji-morning",
    name: "Fuji Morning",
    effect: "contour bands",
    stops: ["#F4EAE2", "#ECC8B8", "#C0B7BE", "#7989A7", "#3E5079"],
    dark: {
      bodyBg: "#1b2234",
      pluginTokens: {
        bg: "#171d2d",
        surface: "#29334d",
        panel: "#222a40",
        text: "#F4EAE2",
        muted: "#BFC5D4",
        accent: "#ECC8B8",
        accentInk: "#1B2234",
        success: "#86DFB2",
        danger: "#F28B94",
        border: "rgba(236, 200, 184, 0.18)",
      },
      mermaid: {
        primaryColor: "#29344e",
        primaryTextColor: "#f4eae2",
        primaryBorderColor: "#ecc8b8",
        lineColor: "#a2b0cc",
        secondaryColor: "#222b42",
        tertiaryColor: "#192031",
        edgeLabelBackground: "#1e263a",
        clusterBkg: "#1c2437",
        clusterBorder: "#7989a7",
        noteBkgColor: "#35374a",
        noteBorderColor: "#ecc8b8",
        noteTextColor: "#f7efe8",
        plotColorPalette: "#ecc8b8,#8aa7d6,#86dfb2",
      },
    },
    light: {
      bodyBg: "#f4eae2",
      pluginTokens: {
        bg: "#F8F1EB",
        surface: "#FCF8F4",
        panel: "#F4EAE2",
        text: "#252F47",
        muted: "#5A657F",
        accent: "#3E5079",
        accentInk: "#F8F2EC",
        success: "#1B7A54",
        danger: "#B83B48",
        border: "rgba(62, 80, 121, 0.15)",
      },
      mermaid: {
        primaryColor: "#f7ece3",
        primaryTextColor: "#252f47",
        primaryBorderColor: "#3e5079",
        lineColor: "#5c6d91",
        secondaryColor: "#fbf5ef",
        tertiaryColor: "#ecc8b8",
        edgeLabelBackground: "#fcf7f2",
        clusterBkg: "#f3e5da",
        clusterBorder: "#7989a7",
        noteBkgColor: "#f5dcd0",
        noteBorderColor: "#3e5079",
        noteTextColor: "#252f47",
        plotColorPalette: "#3e5079,#b85d4c,#1b7a54",
      },
    },
  },
  {
    id: "lantern-dusk",
    name: "Lantern Dusk",
    effect: "braille",
    stops: ["#28344F", "#65637A", "#C1AC9A", "#BDA5A3", "#8E939E"],
    dark: {
      bodyBg: "#1d2539",
      pluginTokens: {
        bg: "#192032",
        surface: "#2C3752",
        panel: "#232D44",
        text: "#F0E9E1",
        muted: "#B6B3BD",
        accent: "#D9C1A7",
        accentInk: "#1B2336",
        success: "#83DFA4",
        danger: "#F28D97",
        border: "rgba(193, 172, 154, 0.18)",
      },
      mermaid: {
        primaryColor: "#2c3854",
        primaryTextColor: "#f0e9e1",
        primaryBorderColor: "#c1ac9a",
        lineColor: "#9ba0ad",
        secondaryColor: "#242e46",
        tertiaryColor: "#1b2336",
        edgeLabelBackground: "#20293e",
        clusterBkg: "#1e263a",
        clusterBorder: "#65637a",
        noteBkgColor: "#383549",
        noteBorderColor: "#d9c1a7",
        noteTextColor: "#f5eee6",
        plotColorPalette: "#d9c1a7,#8fa8d6,#bda5a3",
      },
    },
    light: {
      bodyBg: "#eee7e1",
      pluginTokens: {
        bg: "#F6F1EC",
        surface: "#FCF9F6",
        panel: "#F0EAE4",
        text: "#242E46",
        muted: "#5B596E",
        accent: "#28344F",
        accentInk: "#F6F1EC",
        success: "#1A764A",
        danger: "#B03442",
        border: "rgba(40, 52, 79, 0.15)",
      },
      mermaid: {
        primaryColor: "#ede5dd",
        primaryTextColor: "#242e46",
        primaryBorderColor: "#28344f",
        lineColor: "#65637a",
        secondaryColor: "#f8f4f0",
        tertiaryColor: "#d9c1a7",
        edgeLabelBackground: "#faf7f3",
        clusterBkg: "#e9e0d8",
        clusterBorder: "#8e939e",
        noteBkgColor: "#e6d8cc",
        noteBorderColor: "#28344f",
        noteTextColor: "#242e46",
        plotColorPalette: "#28344f,#8c6654,#1a764a",
      },
    },
  },
  {
    id: "shrine-gate",
    name: "Shrine Gate",
    effect: "CRT scanlines",
    stops: ["#10121E", "#2D1827", "#7C2D32", "#C57B71", "#E2D3CE"],
    dark: {
      bodyBg: "#10121e",
      pluginTokens: {
        bg: "#0F101A",
        surface: "#291824",
        panel: "#1C1421",
        text: "#F0E5E1",
        muted: "#C4B1AC",
        accent: "#D98A7E",
        accentInk: "#140D15",
        success: "#7DE09E",
        danger: "#FF7D85",
        border: "rgba(226, 211, 206, 0.16)",
      },
      mermaid: {
        primaryColor: "#2d1a28",
        primaryTextColor: "#f0e5e1",
        primaryBorderColor: "#c57b71",
        lineColor: "#c57b71",
        secondaryColor: "#211522",
        tertiaryColor: "#14121d",
        edgeLabelBackground: "#1b1420",
        clusterBkg: "#18131f",
        clusterBorder: "#7c2d32",
        noteBkgColor: "#3a1e28",
        noteBorderColor: "#e2d3ce",
        noteTextColor: "#f5eae6",
        plotColorPalette: "#d98a7e,#e2d3ce,#7c2d32",
      },
    },
    light: {
      bodyBg: "#efe5e2",
      pluginTokens: {
        bg: "#F8F1EE",
        surface: "#FDF9F7",
        panel: "#F2E9E6",
        text: "#241620",
        muted: "#6B4F55",
        accent: "#7C2D32",
        accentInk: "#FAF2EF",
        success: "#177542",
        danger: "#B32832",
        border: "rgba(124, 45, 50, 0.16)",
      },
      mermaid: {
        primaryColor: "#eedbd6",
        primaryTextColor: "#241620",
        primaryBorderColor: "#7c2d32",
        lineColor: "#8f4549",
        secondaryColor: "#faf4f2",
        tertiaryColor: "#e2d3ce",
        edgeLabelBackground: "#fcf8f6",
        clusterBkg: "#eadad5",
        clusterBorder: "#c57b71",
        noteBkgColor: "#e8cfc9",
        noteBorderColor: "#7c2d32",
        noteTextColor: "#241620",
        plotColorPalette: "#7c2d32,#c57b71,#177542",
      },
    },
  },
  {
    id: "red-horizon",
    name: "Red Horizon",
    effect: "halftone",
    stops: ["#0C0B0C", "#7A2621", "#D7585E", "#EEB0BD", "#C2C6CD"],
    dark: {
      bodyBg: "#0c0b0c",
      pluginTokens: {
        bg: "#0B0A0B",
        surface: "#211517",
        panel: "#171112",
        text: "#F2EDF0",
        muted: "#C2C6CD",
        accent: "#E56B72",
        accentInk: "#120708",
        success: "#78E09B",
        danger: "#FF7582",
        border: "rgba(238, 176, 189, 0.16)",
      },
      mermaid: {
        primaryColor: "#241417",
        primaryTextColor: "#f2edf0",
        primaryBorderColor: "#d7585e",
        lineColor: "#eeb0bd",
        secondaryColor: "#1b1113",
        tertiaryColor: "#110d0e",
        edgeLabelBackground: "#161012",
        clusterBkg: "#140f10",
        clusterBorder: "#7a2621",
        noteBkgColor: "#2e1619",
        noteBorderColor: "#eeb0bd",
        noteTextColor: "#faeef1",
        plotColorPalette: "#d7585e,#eeb0bd,#c2c6cd",
      },
    },
    light: {
      bodyBg: "#f2eaec",
      pluginTokens: {
        bg: "#FAF3F5",
        surface: "#FFFFFF",
        panel: "#F4ECEE",
        text: "#1B1214",
        muted: "#644F54",
        accent: "#9E2E34",
        accentInk: "#FFFFFF",
        success: "#167741",
        danger: "#B3242E",
        border: "rgba(122, 38, 33, 0.15)",
      },
      mermaid: {
        primaryColor: "#f3dfe3",
        primaryTextColor: "#1b1214",
        primaryBorderColor: "#9e2e34",
        lineColor: "#7a2621",
        secondaryColor: "#fcf6f7",
        tertiaryColor: "#eeb0bd",
        edgeLabelBackground: "#ffffff",
        clusterBkg: "#efe1e4",
        clusterBorder: "#d7585e",
        noteBkgColor: "#f5d7de",
        noteBorderColor: "#7a2621",
        noteTextColor: "#1b1214",
        plotColorPalette: "#9e2e34,#d7585e,#167741",
      },
    },
  },
];

export function isBuiltinPack(v: unknown): v is BuiltinPackId {
  return typeof v === "string" && THEME_PACKS.some((p) => p.id === v);
}
