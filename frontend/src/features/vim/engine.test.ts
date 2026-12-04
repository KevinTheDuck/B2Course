import { describe, expect, test } from "bun:test";
import {
  handleVimKeyEvent,
  nextFocusPane,
  resolvePageShortcut,
  type AppPageId,
  type VimEngineRuntime,
} from "./engine";
import type { FocusPane, StudioActions } from "./store";

function createMockRuntime(overrides: Partial<VimEngineRuntime> = {}) {
  const calls: string[] = [];
  const { focusPane: initPane, pending: initPending, ...restOverrides } = overrides;
  let focusPane: FocusPane = initPane ?? "reader";
  let pending: "leader" | "win" | "g" | null = initPending ?? null;
  let treeOpen = true;
  let wsOpen = true;
  let outputOpen = true;
  let outlineOpen = true;

  const studio: StudioActions = {
    isStudioActive: () => true,
    isOutlineOpen: () => outlineOpen,
    isWorkspaceOpen: () => wsOpen,
    isTreeOpen: () => treeOpen,
    isOutputOpen: () => outputOpen,
    stepBy: (d) => calls.push(`step:${d}`),
    toggleComplete: () => calls.push("complete"),
    toggleReaderMode: () => calls.push("mode"),
    setReaderMode: (m) => calls.push(`mode:${m}`),
    toggleOutline: () => {
      outlineOpen = !outlineOpen;
      calls.push("outline");
    },
    openWorkspace: () => {
      wsOpen = true;
      calls.push("openWs");
    },
    closeWorkspace: () => {
      wsOpen = false;
      calls.push("closeWs");
    },
    toggleTree: () => {
      treeOpen = !treeOpen;
      calls.push("toggleTree");
    },
    toggleOutput: () => {
      outputOpen = !outputOpen;
      calls.push("toggleOutput");
    },
    toggleMaximize: () => calls.push("max"),
    toggleNotes: () => calls.push("notes"),
    runCode: () => calls.push("run"),
    testCode: () => calls.push("test"),
    nextHint: () => calls.push("hint"),
    setProfile: (p) => calls.push(`profile:${p}`),
    askResetWorkspace: () => calls.push("reset"),
    moveTree: (d) => calls.push(`moveTree:${d}`),
    openSelectedTreeItem: () => calls.push("openTree"),
    collapseTreeOrMoveLeft: () => calls.push("collapseTree"),
    promptNewFile: () => calls.push("newFile"),
    promptNewDir: () => calls.push("newDir"),
    promptRenameTreeEntry: () => calls.push("rename"),
    promptDeleteTreeEntry: () => calls.push("delete"),
    moveOutline: (d) => calls.push(`moveOutline:${d}`),
    openSelectedOutline: () => calls.push("openOutline"),
    toggleSelectedOutlineDone: () => calls.push("toggleOutlineDone"),
    scrollReader: (px, edge) => calls.push(`scroll:${px}:${edge ?? ""}`),
    moveOutput: (d) => calls.push(`moveOutput:${d}`),
    cycleOutputTab: (d) => calls.push(`cycleOut:${d}`),
    activateSelectedOutput: () => calls.push("actOut"),
  };

  const rt: VimEngineRuntime = {
    vimEnabled: true,
    leaderKey: " ",
    currentPage: "studio",
    get focusPane() {
      return focusPane;
    },
    set focusPane(v: FocusPane) {
      focusPane = v;
    },
    get pending() {
      return pending;
    },
    set pending(v) {
      pending = v;
    },
    hasModalOpen: false,
    inTextInputOutsideEditor: false,
    inCodeMirror: false,
    editorHandle: {
      focus: () => calls.push("editor:focus"),
      blur: () => calls.push("editor:blur"),
      isIdleNormal: () => true,
      jumpToLine: () => {},
      save: () => calls.push("editor:save"),
    },
    studio,
    pageList: null,
    setFocusPane: (p) => {
      focusPane = p;
      calls.push(`focus:${p}`);
    },
    setPending: (p) => {
      pending = p;
    },
    openPalette: () => calls.push("palette"),
    openEx: () => calls.push("ex"),
    openSettings: () => calls.push("settings"),
    closeOverlays: () => calls.push("closeOverlays"),
    blurActiveInput: () => calls.push("blurInput"),
    navigateTo: (page: AppPageId) => calls.push(`nav:${page}`),
    ...restOverrides,
  };

  return { rt, calls, getFocusPane: () => focusPane, getTreeOpen: () => treeOpen };
}

const ev = (key: string, mods: Partial<{ ctrlKey: boolean; metaKey: boolean; altKey: boolean; shiftKey: boolean }> = {}) => ({
  key,
  ctrlKey: mods.ctrlKey ?? false,
  metaKey: mods.metaKey ?? false,
  altKey: mods.altKey ?? false,
  shiftKey: mods.shiftKey ?? false,
});

describe("Vim engine navigation & tree fixes", () => {
  test("<Space>e inside CodeMirror Normal focuses tree, j/k moves tree selection, Enter opens file", () => {
    const { rt, calls, getFocusPane, getTreeOpen } = createMockRuntime({
      inCodeMirror: true,
      focusPane: "editor",
    });

    // Press <Space> inside CodeMirror idle Normal -> enters leader
    expect(handleVimKeyEvent(ev(" "), rt)).toBe(true);
    expect(rt.pending).toBe("leader");

    // Press e -> focuses tree (stays open!)
    expect(handleVimKeyEvent(ev("e"), rt)).toBe(true);
    expect(getFocusPane()).toBe("tree");
    expect(getTreeOpen()).toBe(true);

    // Move selection outside CodeMirror while focusPane === 'tree'
    rt.inCodeMirror = false;
    expect(handleVimKeyEvent(ev("j"), rt)).toBe(true);
    expect(handleVimKeyEvent(ev("k"), rt)).toBe(true);
    expect(handleVimKeyEvent(ev("Enter"), rt)).toBe(true);

    expect(calls).toEqual(["focus:tree", "moveTree:1", "moveTree:-1", "openTree"]);
  });

  test("second <Space>e while focused inside tree closes tree and returns to editor", () => {
    const { rt, getFocusPane, getTreeOpen } = createMockRuntime({
      inCodeMirror: false,
      focusPane: "tree",
    });

    expect(handleVimKeyEvent(ev(" "), rt)).toBe(true);
    expect(handleVimKeyEvent(ev("e"), rt)).toBe(true);
    expect(getTreeOpen()).toBe(false);
    expect(getFocusPane()).toBe("editor");
  });

  test("Ctrl-w h/j/k/l seamlessly navigates Studio panes from inside CodeMirror", () => {
    const vis = { outline: true, reader: true, ws: true, tree: true, output: true };
    expect(nextFocusPane("editor", "h", vis)).toBe("tree");
    expect(nextFocusPane("tree", "h", vis)).toBe("reader");
    expect(nextFocusPane("reader", "h", vis)).toBe("outline");
    expect(nextFocusPane("editor", "j", vis)).toBe("output");
    expect(nextFocusPane("output", "k", vis)).toBe("editor");

    const { rt, getFocusPane } = createMockRuntime({
      inCodeMirror: true,
      focusPane: "editor",
    });
    expect(handleVimKeyEvent(ev("w", { ctrlKey: true }), rt)).toBe(true);
    expect(rt.pending).toBe("win");
    expect(handleVimKeyEvent(ev("h"), rt)).toBe(true);
    expect(getFocusPane()).toBe("tree");
  });

  test("g motions jump cleanly between pages and cycle with gt/gT", () => {
    expect(resolvePageShortcut("1", "library")).toBe("library");
    expect(resolvePageShortcut("c", "library")).toBe("course");
    expect(resolvePageShortcut("s", "course")).toBe("studio");
    expect(resolvePageShortcut("p", "studio")).toBe("plugins");
    expect(resolvePageShortcut("a", "plugins")).toBe("pipeline");
    expect(resolvePageShortcut("t", "studio")).toBe("plugins");
    expect(resolvePageShortcut("T", "library")).toBe("pipeline");

    const { rt, calls } = createMockRuntime({ currentPage: "studio" });
    expect(handleVimKeyEvent(ev("g"), rt)).toBe(true);
    expect(handleVimKeyEvent(ev("c"), rt)).toBe(true);
    expect(calls).toContain("nav:course");
  });

  test("Vim OFF completely disables Vim chords while keeping Ctrl+K", () => {
    const { rt, calls } = createMockRuntime({ vimEnabled: false });
    expect(handleVimKeyEvent(ev("j"), rt)).toBe(false);
    expect(handleVimKeyEvent(ev(" "), rt)).toBe(false);
    expect(handleVimKeyEvent(ev(":"), rt)).toBe(false);
    expect(handleVimKeyEvent(ev("g"), rt)).toBe(false);
    expect(handleVimKeyEvent(ev("k", { ctrlKey: true }), rt)).toBe(true);
    expect(calls).toEqual(["palette"]);
  });
});
