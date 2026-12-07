<script setup lang="ts">
import { onMounted, onUnmounted, ref, watch } from "vue";
import { Compartment, EditorState, Prec } from "@codemirror/state";
import {
  EditorView,
  keymap,
  lineNumbers,
  highlightActiveLine,
  highlightActiveLineGutter,
  drawSelection,
} from "@codemirror/view";
import { defaultKeymap, history, historyKeymap, indentWithTab } from "@codemirror/commands";
import { loadLanguageForFile } from "./editorLanguages";
import { indentUnit, HighlightStyle, syntaxHighlighting } from "@codemirror/language";
import { linter, type Diagnostic } from "@codemirror/lint";
import { tags } from "@lezer/highlight";
import { Vim, getCM, vim } from "@replit/codemirror-vim";
import AppIcon from "@/shared/components/AppIcon.vue";
import { useSettingsStore } from "@/features/settings/store";
import { useVimStore } from "@/features/vim/store";
import { useWorkspaceStore } from "./store";

const props = defineProps<{
  focused: boolean;
}>();

const emit = defineEmits<{
  (e: "focus"): void;
}>();

const settings = useSettingsStore();
const vimStore = useVimStore();
const ws = useWorkspaceStore();

const editorHostEl = ref<HTMLElement | null>(null);
let view: EditorView | null = null;
let suppressDocSync = false;

const vimCompartment = new Compartment();
const tabCompartment = new Compartment();
const wrapCompartment = new Compartment();
const lineNumCompartment = new Compartment();
const lintCompartment = new Compartment();
const themeCompartment = new Compartment();
const languageCompartment = new Compartment();

let exDefined = false;
function ensureExCommandsRegistered() {
  if (exDefined) return;
  exDefined = true;
  Vim.defineEx("w", "w", () => {
    void ws.saveFile();
  });
  Vim.defineEx("write", "write", () => {
    void ws.saveFile();
  });
  Vim.defineEx("wq", "wq", () => {
    void ws.saveFile().then(() => vimStore.studioActions?.closeWorkspace());
  });
  Vim.defineEx("run", "run", () => {
    void ws.execute("run");
  });
  Vim.defineEx("test", "test", () => {
    void ws.execute("test");
  });
  Vim.defineEx("hint", "hint", () => {
    void ws.unlockNextHint();
  });
  Vim.defineEx("next", "next", () => {
    vimStore.studioActions?.stepBy(1);
  });
  Vim.defineEx("prev", "prev", () => {
    vimStore.studioActions?.stepBy(-1);
  });
  Vim.defineEx("q", "q", () => {
    vimStore.studioActions?.closeWorkspace();
  });
}

function buildThemeExtensions() {
  const editorTheme = EditorView.theme({
    "&": {
      backgroundColor: "var(--code-bg)",
      color: "var(--fg)",
      height: "100%",
    },
    // The selection is drawn as a layer (the Vim plugin hides the native one).
    ".cm-selectionBackground": {
      backgroundColor: "color-mix(in srgb, var(--accent) 18%, transparent)",
    },
    "&.cm-focused > .cm-scroller > .cm-selectionLayer .cm-selectionBackground": {
      backgroundColor: "color-mix(in srgb, var(--accent) 28%, transparent)",
    },
    // Tooltips (compile errors on hover) and panels in the app's colors.
    ".cm-tooltip": {
      backgroundColor: "var(--panel)",
      color: "var(--fg)",
      border: "1px solid var(--line-2)",
      borderRadius: "var(--r-sm)",
      boxShadow: "var(--shadow)",
      overflow: "hidden",
      maxWidth: "min(560px, 80vw)",
    },
    ".cm-tooltip-lint": { padding: "0" },
    ".cm-diagnostic": {
      padding: "7px 12px 7px 10px",
      marginLeft: "0",
      borderLeft: "3px solid var(--fg-3)",
      fontFamily: "var(--font-code)",
      fontSize: "calc(var(--cfs) - 1px)",
      lineHeight: "1.5",
      whiteSpace: "pre-wrap",
      color: "var(--fg)",
    },
    ".cm-diagnostic + .cm-diagnostic": { borderTop: "1px solid var(--line)" },
    ".cm-diagnostic-error": { borderLeftColor: "var(--err)" },
    ".cm-diagnostic-warning": { borderLeftColor: "var(--warn)" },
    ".cm-diagnostic-info": { borderLeftColor: "var(--info)" },
    ".cm-panels": { backgroundColor: "var(--panel)", color: "var(--fg)" },
    ".cm-panels-bottom": { borderTop: "1px solid var(--line)" },
    ".cm-content": {
      caretColor: "var(--fg)",
      fontFamily: "var(--font-code)",
      fontSize: "var(--cfs)",
    },
    ".cm-gutters": {
      backgroundColor: "var(--code-bg)",
      color: "var(--fg-3)",
      borderRight: "1px solid var(--line)",
    },
  }, { dark: settings.resolvedTheme === "dark" });

  const highlight = syntaxHighlighting(
    HighlightStyle.define([
      { tag: [tags.keyword, tags.controlKeyword, tags.moduleKeyword, tags.operatorKeyword], color: "var(--c-kw)" },
      { tag: [tags.typeName, tags.className, tags.namespace], color: "var(--c-ty)" },
      { tag: [tags.string, tags.special(tags.string)], color: "var(--c-str)" },
      { tag: [tags.number, tags.bool, tags.null], color: "var(--c-num)" },
      { tag: [tags.comment, tags.lineComment, tags.blockComment], color: "var(--c-com)", fontStyle: "italic" },
      { tag: [tags.function(tags.variableName), tags.function(tags.propertyName)], color: "var(--c-fn)", fontWeight: "500" },
      { tag: [tags.meta, tags.macroName, tags.processingInstruction], color: "var(--c-pre)" },
    ])
  );

  return [editorTheme, highlight];
}

function buildLineNumbersExtension() {
  if (!settings.state.relNums) return lineNumbers();
  return lineNumbers({
    formatNumber(lineNo, state) {
      const curLine = state.doc.lineAt(state.selection.main.head).number;
      if (lineNo === curLine) return String(lineNo);
      return String(Math.abs(lineNo - curLine));
    },
  });
}

function buildLintExtension() {
  return linter((v) => {
    const res = ws.lastResult;
    if (!res || !ws.activeFile) return [];
    const activeBase = ws.activeFile.split("/").pop() || ws.activeFile;
    const diags: Diagnostic[] = [];

    for (const d of res.compile_diagnostics) {
      const dBase = d.file.split("/").pop() || d.file;
      if (d.file !== ws.activeFile && dBase !== activeBase) continue;
      const lineNum = Math.max(1, Math.min(v.state.doc.lines, d.line || 1));
      const lineInfo = v.state.doc.line(lineNum);
      const colOffset = Math.max(0, (d.column || 1) - 1);
      const from = Math.min(lineInfo.to, lineInfo.from + colOffset);
      const to = Math.max(from + 1, lineInfo.to);
      diags.push({
        from,
        to: Math.min(v.state.doc.length, to),
        severity: d.severity === "warning" ? "warning" : d.severity === "note" ? "info" : "error",
        message: d.message,
      });
    }
    return diags;
  });
}

function syncVimModeListener() {
  if (!view) return;
  const cm = getCM(view) as unknown as {
    on?: (ev: string, fn: (data: { mode?: string; subMode?: string }) => void) => void;
    state?: { vim?: { mode?: string } };
  } | null;
  if (!cm) {
    vimStore.editorMode = settings.state.vim ? "NORMAL" : "STANDARD";
    return;
  }
  const rawMode = cm.state?.vim?.mode || "normal";
  vimStore.editorMode = rawMode.toUpperCase();
  cm.on?.("vim-mode-change", (data) => {
    const m = (data?.mode || "normal").toUpperCase();
    const sub = data?.subMode ? ` ${data.subMode.toUpperCase()}` : "";
    vimStore.editorMode = `${m}${sub}`.trim();
  });
}

function buildVimExtensions() {
  if (!settings.state.vim) return [];
  // Guard against stray beforeinput/char events inserting characters while Vim is in Normal/Visual mode
  const normalGuard = Prec.low(
    EditorView.inputHandler.of((v) => {
      const cm = getCM(v) as unknown as {
        curOp?: { isVimOp?: boolean };
        state?: {
          vim?: { insertMode?: boolean };
          vimPlugin?: { useNextTextInput?: boolean };
        };
      } | null;
      const vs = cm?.state?.vim;
      if (!vs) return false;
      if (!vs.insertMode && !cm?.curOp?.isVimOp && !cm?.state?.vimPlugin?.useNextTextInput) {
        return true;
      }
      return false;
    })
  );
  return [vim({ status: false }), normalGuard];
}

function initEditor() {
  if (!editorHostEl.value) return;
  ensureExCommandsRegistered();

  let lastCursorLine = -1;
  const initialDoc = ws.activeBuffer?.content ?? "";
  const state = EditorState.create({
    doc: initialDoc,
    extensions: [
      vimCompartment.of(buildVimExtensions()),
      lineNumCompartment.of(buildLineNumbersExtension()),
      highlightActiveLineGutter(),
      highlightActiveLine(),
      drawSelection(),
      history(),
      tabCompartment.of([
        EditorState.tabSize.of(settings.state.tabSize),
        indentUnit.of(" ".repeat(settings.state.tabSize)),
      ]),
      wrapCompartment.of(settings.state.wrap ? EditorView.lineWrapping : []),
      languageCompartment.of([]),
      lintCompartment.of(buildLintExtension()),
      themeCompartment.of(buildThemeExtensions()),
      keymap.of([indentWithTab, ...defaultKeymap, ...historyKeymap]),
      EditorView.domEventHandlers({
        mousedown: () => {
          emit("focus");
          return false;
        },
        focus: () => {
          emit("focus");
          return false;
        },
      }),
      EditorView.updateListener.of((update) => {
        if (update.docChanged && !suppressDocSync && ws.activeFile) {
          ws.updateBufferContent(ws.activeFile, update.state.doc.toString());
        }
        // Defer relative line number reconfiguration outside update listener to avoid re-entrant dispatch
        if (settings.state.relNums && update.selectionSet && view) {
          const curLine = update.state.doc.lineAt(update.state.selection.main.head).number;
          if (curLine !== lastCursorLine) {
            lastCursorLine = curLine;
            queueMicrotask(() => {
              view?.dispatch({
                effects: lineNumCompartment.reconfigure(buildLineNumbersExtension()),
              });
            });
          }
        }
      }),
    ],
  });

  view = new EditorView({
    state,
    parent: editorHostEl.value,
  });

  syncVimModeListener();
  if (props.focused) {
    view.focus();
  }

  vimStore.registerEditor({
    focus() {
      view?.focus();
    },
    blur() {
      if (view && view.hasFocus) {
        view.contentDOM.blur();
      }
    },
    isIdleNormal() {
      if (!settings.state.vim || !view) return false;
      const cm = getCM(view) as unknown as {
        state?: {
          vim?: {
            insertMode?: boolean;
            visualMode?: boolean;
            exMode?: boolean;
            inputState?: { keyBuffer?: string[]; operator?: unknown };
          };
        };
      } | null;
      const vs = cm?.state?.vim;
      if (!vs) return true;
      if (vs.insertMode || vs.visualMode || vs.exMode) return false;
      if (vs.inputState?.operator) return false;
      if (vs.inputState?.keyBuffer && vs.inputState.keyBuffer.length > 0) return false;
      return true;
    },
    jumpToLine(line, col = 1) {
      if (!view) return;
      const ln = Math.max(1, Math.min(view.state.doc.lines, line));
      const info = view.state.doc.line(ln);
      const pos = Math.min(info.to, info.from + Math.max(0, col - 1));
      view.dispatch({
        selection: { anchor: pos },
        effects: EditorView.scrollIntoView(pos, { y: "center" }),
      });
      view.focus();
    },
    save() {
      void ws.saveFile();
    },
  });
}

onMounted(() => {
  initEditor();
  void applyLanguage(ws.activeFile);
});

onUnmounted(() => {
  vimStore.registerEditor(null);
  view?.destroy();
  view = null;
});

// Load the grammar for the active file (lazy; plain text for unknown extensions)
let languageToken = 0;
async function applyLanguage(file: string) {
  const token = ++languageToken;
  const ext = file ? await loadLanguageForFile(file) : [];
  if (token !== languageToken || !view) return;
  view.dispatch({ effects: languageCompartment.reconfigure(ext) });
}
watch(() => ws.activeFile, (file) => void applyLanguage(file));

// Sync active file content into CodeMirror when switching tabs or resetting workspace
watch(
  () => [ws.activeFile, ws.activeBuffer?.savedContent, ws.activeBuffer?.content] as const,
  ([file, , content]) => {
    if (!view || !file || content === undefined) return;
    const currentDoc = view.state.doc.toString();
    if (currentDoc !== content) {
      suppressDocSync = true;
      view.dispatch({
        changes: { from: 0, to: currentDoc.length, insert: content },
      });
      suppressDocSync = false;
    }
  }
);

watch(
  () => settings.state.vim,
  () => {
    if (!view) return;
    view.dispatch({
      effects: vimCompartment.reconfigure(buildVimExtensions()),
    });
    syncVimModeListener();
  }
);

watch(
  () => settings.state.tabSize,
  (size) => {
    view?.dispatch({
      effects: tabCompartment.reconfigure([
        EditorState.tabSize.of(size),
        indentUnit.of(" ".repeat(size)),
      ]),
    });
  }
);

watch(
  () => settings.state.wrap,
  (w) => {
    view?.dispatch({
      effects: wrapCompartment.reconfigure(w ? EditorView.lineWrapping : []),
    });
  }
);

watch(
  () => settings.state.relNums,
  () => {
    view?.dispatch({
      effects: lineNumCompartment.reconfigure(buildLineNumbersExtension()),
    });
  }
);

watch(
  () => ws.lastResult,
  () => {
    view?.dispatch({
      effects: lintCompartment.reconfigure(buildLintExtension()),
    });
  }
);

watch(
  () => [settings.resolvedTheme, settings.state.themePack, settings.state.accent] as const,
  () => {
    view?.dispatch({
      effects: themeCompartment.reconfigure(buildThemeExtensions()),
    });
  }
);
</script>

<template>
  <div class="editor sub" data-pane="editor" :data-focused="focused ? 'true' : 'false'" @mousedown="emit('focus')">
    <div class="tabs" role="tablist" aria-label="Open files">
      <button
        v-for="tab in ws.openTabs"
        :key="tab"
        type="button"
        class="tab"
        :class="{ on: tab === ws.activeFile }"
        role="tab"
        :aria-selected="tab === ws.activeFile ? 'true' : 'false'"
        @click="ws.openFile(tab)"
      >
        <span class="mono">{{ tab.split("/").pop() || tab }}</span>
        <span
          v-if="ws.buffers[tab]?.dirty"
          class="dot"
          style="background: var(--warn)"
          title="Unsaved changes"
        />
        <span
          class="icon-sm"
          style="width: 18px; height: 18px"
          aria-label="Close tab"
          @click.stop="ws.closeTab(tab)"
        >
          <AppIcon name="close" :size="11" />
        </span>
      </button>

      <span style="flex: 1" />
      <button
        v-if="ws.activeBuffer?.dirty"
        type="button"
        class="btn xs"
        style="margin-bottom: 5px"
        @click="ws.saveFile()"
      >
        Save
      </button>
    </div>

    <div ref="editorHostEl" class="cm-host" />
  </div>
</template>
