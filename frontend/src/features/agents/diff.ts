export interface DiffLine {
  kind: "same" | "add" | "del";
  text: string;
}

/** Line diff via LCS. Falls back to "all removed / all added" for very large inputs. */
export function diffLines(before: string, after: string): DiffLine[] {
  const a = before.replace(/\r\n/g, "\n").split("\n");
  const b = after.replace(/\r\n/g, "\n").split("\n");
  // Trim common prefix/suffix first: keeps the LCS table small for typical focused edits.
  let start = 0;
  while (start < a.length && start < b.length && a[start] === b[start]) start++;
  let endA = a.length;
  let endB = b.length;
  while (endA > start && endB > start && a[endA - 1] === b[endB - 1]) {
    endA--;
    endB--;
  }
  const head: DiffLine[] = a.slice(0, start).map((text) => ({ kind: "same", text }));
  const tail: DiffLine[] = a.slice(endA).map((text) => ({ kind: "same", text }));
  const ma = a.slice(start, endA);
  const mb = b.slice(start, endB);
  if (ma.length * mb.length > 4_000_000) {
    return [
      ...head,
      ...ma.map((text) => ({ kind: "del" as const, text })),
      ...mb.map((text) => ({ kind: "add" as const, text })),
      ...tail,
    ];
  }
  const n = ma.length;
  const m = mb.length;
  const dp = Array.from({ length: n + 1 }, () => new Uint32Array(m + 1));
  for (let i = n - 1; i >= 0; i--) {
    for (let j = m - 1; j >= 0; j--) {
      dp[i][j] = ma[i] === mb[j] ? dp[i + 1][j + 1] + 1 : Math.max(dp[i + 1][j], dp[i][j + 1]);
    }
  }
  const mid: DiffLine[] = [];
  let i = 0;
  let j = 0;
  while (i < n && j < m) {
    if (ma[i] === mb[j]) {
      mid.push({ kind: "same", text: ma[i] });
      i++;
      j++;
    } else if (dp[i + 1][j] >= dp[i][j + 1]) {
      mid.push({ kind: "del", text: ma[i++] });
    } else {
      mid.push({ kind: "add", text: mb[j++] });
    }
  }
  while (i < n) mid.push({ kind: "del", text: ma[i++] });
  while (j < m) mid.push({ kind: "add", text: mb[j++] });
  return [...head, ...mid, ...tail];
}

/** Collapses long unchanged runs, keeping `context` lines around each change. */
export function withContext(lines: DiffLine[], context = 3): (DiffLine | { kind: "gap"; count: number })[] {
  const keep = new Array(lines.length).fill(false);
  lines.forEach((l, idx) => {
    if (l.kind === "same") return;
    for (let k = Math.max(0, idx - context); k <= Math.min(lines.length - 1, idx + context); k++) keep[k] = true;
  });
  const out: (DiffLine | { kind: "gap"; count: number })[] = [];
  let gap = 0;
  lines.forEach((l, idx) => {
    if (keep[idx]) {
      if (gap) out.push({ kind: "gap", count: gap });
      gap = 0;
      out.push(l);
    } else {
      gap++;
    }
  });
  if (gap) out.push({ kind: "gap", count: gap });
  return out;
}

export interface LessonStepChunk {
  id: string;
  title: string;
  body: string;
}

/** Splits lesson.md into steps so reviewers see changes per step, not per file. */
export function splitLessonSteps(md: string): LessonStepChunk[] {
  const out: LessonStepChunk[] = [];
  const re = /^:::step\{([^}]*)\}\s*$/gm;
  const marks: { idx: number; attrs: string; len: number }[] = [];
  let m: RegExpExecArray | null;
  while ((m = re.exec(md)) !== null) marks.push({ idx: m.index, attrs: m[1], len: m[0].length });
  if (!marks.length) return [{ id: "(file)", title: "Whole file", body: md }];
  if (marks[0].idx > 0 && md.slice(0, marks[0].idx).trim()) {
    out.push({ id: "(preamble)", title: "Before the first step", body: md.slice(0, marks[0].idx) });
  }
  marks.forEach((mk, k) => {
    const end = k + 1 < marks.length ? marks[k + 1].idx : md.length;
    const id = /id="([^"]*)"/.exec(mk.attrs)?.[1] ?? `step-${k + 1}`;
    const title = /title="([^"]*)"/.exec(mk.attrs)?.[1] ?? id;
    out.push({ id, title, body: md.slice(mk.idx, end) });
  });
  return out;
}

export interface StepChange {
  id: string;
  title: string;
  status: "added" | "modified" | "deleted";
  before: string;
  after: string;
}

export function diffLessonSteps(before: string, after: string): StepChange[] {
  const a = splitLessonSteps(before);
  const b = splitLessonSteps(after);
  const aMap = new Map(a.map((s) => [s.id, s]));
  const bMap = new Map(b.map((s) => [s.id, s]));
  const out: StepChange[] = [];
  for (const s of b) {
    const prev = aMap.get(s.id);
    if (!prev) out.push({ id: s.id, title: s.title, status: "added", before: "", after: s.body });
    else if (prev.body !== s.body) out.push({ id: s.id, title: s.title, status: "modified", before: prev.body, after: s.body });
  }
  for (const s of a) {
    if (!bMap.has(s.id)) out.push({ id: s.id, title: s.title, status: "deleted", before: s.body, after: "" });
  }
  return out;
}

const BLOCK_LABELS: Record<string, string> = {
  check: "Quick check",
  diagram: "Diagram",
  exercise: "Coding lab",
};

/** Turns a changed step into readable prose for preview; interactive blocks become labelled placeholders. */
export function stepPreviewMarkdown(chunk: string): string {
  const label = (kind: string, attrs: string) => {
    const name = kind.startsWith("plugin:") ? kind.split(":")[1] : BLOCK_LABELS[kind] ?? kind;
    const caption = /(?:caption|id)="([^"]*)"/.exec(attrs)?.[1];
    return `\n> **${name}**${caption ? ` — ${caption}` : ""}\n`;
  };
  return chunk
    .replace(/^:::step\{[^}]*\}\s*$/gm, "")
    .replace(/^:::endstep\s*$/gm, "")
    .replace(/^:::(check|diagram|exercise|plugin:[\w-]+:[\w-]+)\{([^}]*)\}[^\n]*\n[\s\S]*?^:::\s*$/gm, (_m, k, a) => label(k, a))
    .replace(/^:::([\w:-]+)\{([^}]*)\}.*$/gm, (_m, k, a) => label(k, a))
    .replace(/^:::\s*$/gm, "")
    .trim();
}
