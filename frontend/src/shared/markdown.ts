import MarkdownIt from "markdown-it";

// Keyword sets per language family. Unknown languages still get strings/numbers/comments highlighted.
const KEYWORDS: Record<string, Set<string>> = {
  cpp: new Set(
    "alignas alignof and asm auto bitand bitor bool break case catch char char8_t char16_t char32_t class co_await co_return co_yield concept const consteval constexpr constinit const_cast continue decltype default delete do double dynamic_cast else enum explicit export extern false float for friend goto if import inline int long module mutable namespace new noexcept not nullptr operator or private protected public register reinterpret_cast requires return short signed sizeof static static_assert static_cast struct switch template this thread_local throw true try typedef typeid typename union unsigned using virtual void volatile while xor final override".split(" ")
  ),
  python: new Set(
    "False None True and as assert async await break class continue def del elif else except finally for from global if import in is lambda nonlocal not or pass raise return try while with yield match case self".split(" ")
  ),
  js: new Set(
    "async await break case catch class const continue debugger default delete do else export extends false finally for function if import in instanceof let new null return super switch this throw true try typeof undefined var void while with yield interface type enum implements readonly as from of".split(" ")
  ),
  go: new Set(
    "break case chan const continue default defer else fallthrough for func go goto if import interface map package range return select struct switch type var nil true false".split(" ")
  ),
  rust: new Set(
    "as async await break const continue crate dyn else enum extern false fn for if impl in let loop match mod move mut pub ref return self Self static struct super trait true type unsafe use where while".split(" ")
  ),
  zig: new Set(
    "const var fn pub return if else while for switch break continue defer errdefer try catch comptime struct enum union error null undefined true false orelse and or test inline".split(" ")
  ),
};

/** Maps fence info strings to a language family. */
const LANG_ALIASES: Record<string, string> = {
  cpp: "cpp", "c++": "cpp", c: "cpp", cxx: "cpp", cc: "cpp", hpp: "cpp", h: "cpp", cppm: "cpp",
  py: "python", python: "python",
  js: "js", javascript: "js", ts: "js", typescript: "js", jsx: "js", tsx: "js",
  go: "go", golang: "go",
  rs: "rust", rust: "rust",
  zig: "zig",
};

export function languageFamily(lang: string): string {
  const key = lang.trim().toLowerCase();
  return LANG_ALIASES[key] ?? key;
}

/** Language families the current course's runner can execute (drives the "Try" button). */
let runnableFamilies = new Set<string>();
export function setRunnableLanguages(langs: readonly string[]): void {
  runnableFamilies = new Set(langs.filter(Boolean).map(languageFamily));
}

function escapeHtml(raw: string): string {
  return raw
    .replaceAll("&", "&amp;")
    .replaceAll("<", "&lt;")
    .replaceAll(">", "&gt;")
    .replaceAll('"', "&quot;");
}

const PLAIN_LANGS = new Set(["", "text", "txt", "plain", "plaintext", "output", "console", "md", "markdown"]);

export function highlightCodeLine(line: string, lang = "text"): string {
  if (!line) return " ";
  const family = languageFamily(lang);
  if (PLAIN_LANGS.has(family)) return escapeHtml(line);
  const keywords = KEYWORDS[family];
  const hashComment = family === "python" || family === "yaml" || family === "sh" || family === "bash";

  const tokens: string[] = [];
  const re =
    /(\/\/.*$)|("(?:[^"\\]|\\.)*"(?:sv|s)?)|('(?:[^'\\]|\\.)*')|(\[\[[^\]]*\]\])|(^\s*#\s*\w+)|(\b\d[\d'.a-fA-FxXbBuUlLzZ]*\b)|([A-Za-z_]\w*)|([^\w"'#\/\[]+)/g;
  let match: RegExpExecArray | null;
  let lastIdx = 0;

  while ((match = re.exec(line)) !== null) {
    if (match.index > lastIdx) {
      tokens.push(escapeHtml(line.slice(lastIdx, match.index)));
    }
    const text = match[0];
    let cls = "";
    if (match[1] || (hashComment && match[5])) cls = "t-com";
    else if (match[2] || match[3]) cls = "t-str";
    else if (match[4]) cls = "t-attr";
    else if (match[5]) cls = family === "cpp" ? "t-pre" : "";
    else if (match[6]) cls = "t-num";
    else if (match[7]) {
      const prev = line.slice(0, match.index);
      const next = line.slice(match.index + text.length);
      if (keywords?.has(text)) cls = "t-kw";
      else if (/^\s*\(/.test(next)) cls = "t-fn";
      else if (text === "std" || /::\s*$/.test(prev) || /^[A-Z]/.test(text)) cls = "t-ty";
    }
    tokens.push(cls ? `<span class="${cls}">${escapeHtml(text)}</span>` : escapeHtml(text));
    lastIdx = re.lastIndex;
  }

  if (lastIdx < line.length) {
    tokens.push(escapeHtml(line.slice(lastIdx)));
  }
  return tokens.join("");
}

export function highlightCodeBlockHtml(code: string, lang = "text"): string {
  const lines = code.replace(/\r\n/g, "\n").split("\n");
  if (lines.length > 0 && lines[lines.length - 1] === "") {
    lines.pop();
  }
  return lines.map((ln) => `<span class="cl">${highlightCodeLine(ln, lang)}</span>`).join("");
}

const CALLOUT_LABELS: Record<string, string> = {
  note: "Note",
  warning: "Warning",
  tip: "Tip",
  important: "Important",
  caution: "Caution",
};

const md = new MarkdownIt({
  html: false,
  linkify: true,
  typographer: true,
  highlight(str: string, lang: string): string {
    const cleanLang = (lang || "text").trim() || "text";
    const encoded = encodeURIComponent(str);
    const tryBtn = runnableFamilies.has(languageFamily(cleanLang))
      ? `<button type="button" class="btn-code-act try" data-try-code="1" aria-label="Try snippet in playground" title="Load & run in Playground"><svg width="11" height="11" viewBox="0 0 24 24" fill="currentColor" aria-hidden="true"><polygon points="6,4 20,12 6,20"></polygon></svg>Try</button>`
      : "";
    const copyBtn = `<button type="button" class="icon-sm copy" data-copy-code="1" aria-label="Copy code" title="Copy"><svg width="14" height="14" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.7" stroke-linecap="round" aria-hidden="true"><rect x="9" y="9" width="11" height="11" rx="2"></rect><path d="M5 15V6a2 2 0 0 1 2-2h8"></path></svg></button>`;
    return `<div class="codeblock" data-code="${encoded}" data-lang="${escapeHtml(cleanLang)}"><div class="codeblock-actions">${tryBtn}${copyBtn}</div><pre><code>${highlightCodeBlockHtml(str, cleanLang)}</code></pre></div>`;
  },
});

// Transform GitHub-style alerts (> [!NOTE], > [!WARNING], etc.) cleanly before inline rendering
md.core.ruler.after("block", "b2c_callouts", (state) => {
  const tokens = state.tokens;
  const openMap = new Map<number, string>();
  const closeSet = new Set<number>();

  for (let i = 0; i < tokens.length; i++) {
    if (tokens[i].type !== "blockquote_open") continue;
    const baseLevel = tokens[i].level;
    let closeIdx = -1;
    let firstInlineIdx = -1;
    for (let j = i + 1; j < tokens.length; j++) {
      if (firstInlineIdx === -1 && tokens[j].type === "inline") {
        firstInlineIdx = j;
      }
      if (tokens[j].type === "blockquote_close" && tokens[j].level === baseLevel) {
        closeIdx = j;
        break;
      }
    }
    if (closeIdx === -1 || firstInlineIdx === -1) continue;

    const inlineTok = tokens[firstInlineIdx];
    const match = inlineTok.content.match(/^\[!(NOTE|WARNING|TIP|IMPORTANT|CAUTION)\]\s*(?:\r?\n)?/i);
    if (!match) continue;

    const kind = match[1].toLowerCase();
    inlineTok.content = inlineTok.content.slice(match[0].length);
    openMap.set(i, kind);
    closeSet.add(closeIdx);
  }

  if (openMap.size === 0) return;

  for (let i = 0; i < tokens.length; i++) {
    const kind = openMap.get(i);
    if (kind) {
      const tok = new state.Token("html_block", "", 0);
      const label = CALLOUT_LABELS[kind] ?? kind.toUpperCase();
      tok.content = `<div class="callout callout-${kind}" role="note"><div class="callout-head">${label}</div><div class="callout-body">\n`;
      tokens[i] = tok;
    } else if (closeSet.has(i)) {
      const tok = new state.Token("html_block", "", 0);
      tok.content = `</div></div>\n`;
      tokens[i] = tok;
    }
  }
});

md.renderer.rules.table_open = () => '<div class="table-wrap"><table>\n';
md.renderer.rules.table_close = () => "</table></div>\n";

// Override fence rule so we do not wrap in an extra <pre><code>
md.renderer.rules.fence = (tokens, idx) => {
  const token = tokens[idx];
  const info = token.info ? token.info.trim().split(/\s+/)[0] : "text";
  return md.options.highlight ? md.options.highlight(token.content, info, "") : "";
};

export function renderMarkdown(source: string): string {
  return md.render(source || "");
}
