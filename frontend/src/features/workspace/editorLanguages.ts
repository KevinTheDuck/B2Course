import type { Extension } from "@codemirror/state";

/**
 * Editor language registry, keyed by file extension. Languages are lazy-loaded so a course only
 * pays for the grammars it actually uses. Unknown extensions open as plain text.
 */
type Loader = () => Promise<Extension>;

const cpp: Loader = async () => (await import("@codemirror/lang-cpp")).cpp();
const python: Loader = async () => (await import("@codemirror/lang-python")).python();
const js: Loader = async () => (await import("@codemirror/lang-javascript")).javascript();
const ts: Loader = async () =>
  (await import("@codemirror/lang-javascript")).javascript({ typescript: true });
const jsx: Loader = async () => (await import("@codemirror/lang-javascript")).javascript({ jsx: true });
const tsx: Loader = async () =>
  (await import("@codemirror/lang-javascript")).javascript({ jsx: true, typescript: true });
const json: Loader = async () => (await import("@codemirror/lang-json")).json();
const yaml: Loader = async () => (await import("@codemirror/lang-yaml")).yaml();
const markdown: Loader = async () => (await import("@codemirror/lang-markdown")).markdown();
const go: Loader = async () => (await import("@codemirror/lang-go")).go();
const rust: Loader = async () => (await import("@codemirror/lang-rust")).rust();
const legacy = (name: "shell" | "toml" | "dockerFile" | "lua" | "glsl"): Loader => async () => {
  const { StreamLanguage } = await import("@codemirror/language");
  switch (name) {
    case "shell":
      return StreamLanguage.define((await import("@codemirror/legacy-modes/mode/shell")).shell);
    case "toml":
      return StreamLanguage.define((await import("@codemirror/legacy-modes/mode/toml")).toml);
    case "dockerFile":
      return StreamLanguage.define((await import("@codemirror/legacy-modes/mode/dockerfile")).dockerFile);
    case "lua":
      return StreamLanguage.define((await import("@codemirror/legacy-modes/mode/lua")).lua);
    case "glsl": {
      const { shader } = await import("@codemirror/legacy-modes/mode/clike");
      return StreamLanguage.define(shader);
    }
  }
};

const BY_EXTENSION: Record<string, Loader> = {
  c: cpp, h: cpp, cc: cpp, cpp: cpp, cxx: cpp, hpp: cpp, hh: cpp, hxx: cpp, cppm: cpp, ixx: cpp, ipp: cpp,
  py: python, pyi: python,
  js: js, mjs: js, cjs: js, ts, mts: ts, jsx, tsx,
  json, jsonc: json,
  yml: yaml, yaml,
  md: markdown, markdown,
  go,
  rs: rust,
  sh: legacy("shell"), bash: legacy("shell"), zsh: legacy("shell"),
  toml: legacy("toml"),
  lua: legacy("lua"),
  glsl: legacy("glsl"), vert: legacy("glsl"), frag: legacy("glsl"), osl: legacy("glsl"),
};

const BY_FILENAME: Record<string, Loader> = {
  dockerfile: legacy("dockerFile"),
  makefile: legacy("shell"),
};

export async function loadLanguageForFile(path: string): Promise<Extension> {
  const base = (path.split("/").pop() ?? "").toLowerCase();
  const byName = BY_FILENAME[base];
  if (byName) return byName();
  const ext = base.includes(".") ? base.slice(base.lastIndexOf(".") + 1) : "";
  const loader = BY_EXTENSION[ext];
  if (!loader) return [];
  try {
    return await loader();
  } catch {
    return [];
  }
}
