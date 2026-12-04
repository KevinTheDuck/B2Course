import type { FocusPane, PageListActions, StudioActions, EditorHandle } from "./store";

export type PaneDirection = "h" | "j" | "k" | "l" | "w";

export interface PaneVisibility {
  outline: boolean;
  reader: boolean;
  ws: boolean;
  tree: boolean;
  output: boolean;
}

const PANE_ORDER: FocusPane[] = ["outline", "reader", "tree", "editor", "output"];

export function isPaneVisible(pane: FocusPane, vis: PaneVisibility): boolean {
  switch (pane) {
    case "outline":
      return vis.outline;
    case "reader":
      return vis.reader;
    case "tree":
      return vis.ws && vis.tree;
    case "editor":
      return vis.ws;
    case "output":
      return vis.ws && vis.output;
  }
}

/**
 * Computes next geometric Studio pane focus for Ctrl-w / <Leader>w h/j/k/l/w.
 */
export function nextFocusPane(
  current: FocusPane,
  dir: PaneDirection,
  vis: PaneVisibility
): FocusPane {
  if (dir === "w") {
    const idx = PANE_ORDER.indexOf(current);
    for (let step = 1; step <= PANE_ORDER.length; step++) {
      const candidate = PANE_ORDER[(idx + step) % PANE_ORDER.length];
      if (isPaneVisible(candidate, vis)) return candidate;
    }
    return current;
  }

  if (dir === "j") {
    if ((current === "editor" || current === "tree") && vis.ws && vis.output) return "output";
    return current;
  }

  if (dir === "k") {
    if (current === "output" && vis.ws) return "editor";
    return current;
  }

  if (dir === "l") {
    if (current === "outline") {
      if (vis.reader) return "reader";
      if (vis.ws) return vis.tree ? "tree" : "editor";
    }
    if (current === "reader") {
      if (vis.ws) return vis.tree ? "tree" : "editor";
    }
    if (current === "tree" && vis.ws) return "editor";
    return current;
  }

  // dir === "h"
  if (current === "editor") {
    if (vis.ws && vis.tree) return "tree";
    if (vis.reader) return "reader";
    if (vis.outline) return "outline";
  }
  if (current === "output") {
    if (vis.ws && vis.tree) return "tree";
    if (vis.reader) return "reader";
    if (vis.outline) return "outline";
  }
  if (current === "tree") {
    if (vis.reader) return "reader";
    if (vis.outline) return "outline";
  }
  if (current === "reader") {
    if (vis.outline) return "outline";
  }
  return current;
}

export type AppPageId = "library" | "course" | "studio" | "plugins" | "pipeline";
const PAGE_CYCLE: AppPageId[] = ["library", "course", "studio", "plugins", "pipeline"];

export function resolvePageShortcut(
  key: string,
  currentPage: AppPageId
): AppPageId | "settings" | null {
  switch (key) {
    case "1":
    case "l":
      return "library";
    case "2":
    case "c":
      return "course";
    case "3":
    case "s":
      return "studio";
    case "4":
    case "p":
      return "plugins";
    case "5":
    case "a":
      return "pipeline";
    case ",":
      return "settings";
    case "t": {
      const idx = PAGE_CYCLE.indexOf(currentPage);
      return PAGE_CYCLE[(Math.max(0, idx) + 1) % PAGE_CYCLE.length];
    }
    case "T": {
      const idx = PAGE_CYCLE.indexOf(currentPage);
      return PAGE_CYCLE[(Math.max(0, idx) - 1 + PAGE_CYCLE.length) % PAGE_CYCLE.length];
    }
    default:
      return null;
  }
}

export interface KeyEventLike {
  key: string;
  ctrlKey: boolean;
  metaKey: boolean;
  altKey: boolean;
  shiftKey: boolean;
}

export interface VimEngineRuntime {
  vimEnabled: boolean;
  leaderKey: " " | ",";
  currentPage: AppPageId;
  focusPane: FocusPane;
  pending: "leader" | "win" | "g" | null;
  hasModalOpen: boolean;
  inTextInputOutsideEditor: boolean;
  inCodeMirror: boolean;
  editorHandle: EditorHandle | null;
  studio: StudioActions | null;
  pageList: PageListActions | null;
  setFocusPane(p: FocusPane): void;
  setPending(p: "leader" | "win" | "g" | null): void;
  openPalette(): void;
  openEx(): void;
  openSettings(): void;
  closeOverlays(): void;
  blurActiveInput(): void;
  navigateTo(page: AppPageId): void;
}

/**
 * Pure dispatcher returning true if event should be prevented/stopped.
 */
export function handleVimKeyEvent(ev: KeyEventLike, rt: VimEngineRuntime): boolean {
  const mod = ev.ctrlKey || ev.metaKey;
  const k = ev.key;

  // Universal shortcuts active in BOTH Vim ON and Vim OFF modes
  if (mod && k.toLowerCase() === "k") {
    rt.openPalette();
    return true;
  }
  if (mod && k === ",") {
    rt.openSettings();
    return true;
  }
  if (mod && k.toLowerCase() === "s") {
    rt.editorHandle?.save();
    return true;
  }
  if (mod && k === "Enter" && rt.studio?.isStudioActive()) {
    rt.studio.testCode();
    return true;
  }

  if (rt.hasModalOpen) {
    // Let active overlay handle its own keys
    return false;
  }

  // If Vim is OFF, stop all Vim-specific chords cleanly
  if (!rt.vimEnabled) {
    return false;
  }

  // Standard HTML inputs / textareas outside CodeMirror
  if (rt.inTextInputOutsideEditor) {
    if (k === "Escape") {
      rt.blurActiveInput();
      return true;
    }
    return false;
  }

  // Ignore pure modifier presses
  if (k === "Shift" || k === "Control" || k === "Meta" || k === "Alt") {
    return false;
  }

  // Pending Ctrl-w / <Leader>w window motion (works BOTH inside and outside CodeMirror)
  if (rt.pending === "win") {
    rt.setPending(null);
    if (k === "Escape") return true;
    if (k === "h" || k === "j" || k === "k" || k === "l" || k === "w") {
      if (rt.studio?.isStudioActive()) {
        const next = nextFocusPane(rt.focusPane, k, {
          outline: rt.studio.isOutlineOpen(),
          reader: true,
          ws: rt.studio.isWorkspaceOpen(),
          tree: rt.studio.isTreeOpen(),
          output: rt.studio.isOutputOpen(),
        });
        rt.setFocusPane(next);
      }
      return true;
    }
    return true;
  }

  // Inside CodeMirror 6: let @replit/codemirror-vim handle editing,
  // EXCEPT Ctrl-w (pane switch), idle Normal <Leader>, and idle Normal `:`.
  if (rt.inCodeMirror) {
    if (rt.pending === "leader") {
      return handleLeaderAction(k, rt);
    }
    if (ev.ctrlKey && !ev.altKey && !ev.metaKey && k.toLowerCase() === "w") {
      // Only intercept Ctrl-w in non-Insert mode so standard Ctrl-w delete word or Vim window still works cleanly
      if (rt.editorHandle?.isIdleNormal()) {
        rt.setPending("win");
        return true;
      }
    }
    if (!mod && !ev.altKey && rt.editorHandle?.isIdleNormal()) {
      if (k === rt.leaderKey) {
        rt.setPending("leader");
        return true;
      }
      if (k === ":") {
        rt.openEx();
        return true;
      }
    }
    return false;
  }

  // Global Normal mode (outside inputs & outside CodeMirror)
  if (k === "Escape") {
    rt.closeOverlays();
    if (rt.studio?.isStudioActive() && rt.focusPane === "tree") {
      rt.setFocusPane("editor");
    }
    return true;
  }

  if (rt.pending === "leader") {
    return handleLeaderAction(k, rt);
  }

  if (rt.pending === "g") {
    rt.setPending(null);
    if (k === "Escape") return true;
    if (k === "g") {
      if (rt.studio?.isStudioActive()) {
        if (rt.focusPane === "tree") rt.studio.moveTree(-9999);
        else if (rt.focusPane === "outline") rt.studio.moveOutline(-9999);
        else if (rt.focusPane === "output") rt.studio.moveOutput(-9999);
        else rt.studio.scrollReader(0, "top");
      } else {
        rt.pageList?.jumpCursor("top");
      }
      return true;
    }
    const target = resolvePageShortcut(k, rt.currentPage);
    if (target === "settings") {
      rt.openSettings();
      return true;
    }
    if (target) {
      rt.navigateTo(target);
      return true;
    }
    return true;
  }

  if (ev.ctrlKey && !ev.altKey && !ev.metaKey) {
    if (k.toLowerCase() === "w") {
      rt.setPending("win");
      return true;
    }
    if (k.toLowerCase() === "d") {
      if (rt.studio?.isStudioActive() && rt.focusPane === "reader") {
        rt.studio.scrollReader(260);
      } else if (!rt.studio?.isStudioActive()) {
        rt.pageList?.moveCursor(4);
      }
      return true;
    }
    if (k.toLowerCase() === "u") {
      if (rt.studio?.isStudioActive() && rt.focusPane === "reader") {
        rt.studio.scrollReader(-260);
      } else if (!rt.studio?.isStudioActive()) {
        rt.pageList?.moveCursor(-4);
      }
      return true;
    }
    return false;
  }

  if (mod || ev.altKey) return false;

  if (k === rt.leaderKey) {
    rt.setPending("leader");
    return true;
  }
  if (k === "g") {
    rt.setPending("g");
    return true;
  }
  if (k === ":") {
    rt.openEx();
    return true;
  }
  if (k === "/") {
    if (rt.pageList?.focusSearch) {
      rt.pageList.focusSearch();
    } else {
      rt.openPalette();
    }
    return true;
  }
  if (k === "G") {
    if (rt.studio?.isStudioActive()) {
      if (rt.focusPane === "tree") rt.studio.moveTree(9999);
      else if (rt.focusPane === "outline") rt.studio.moveOutline(9999);
      else if (rt.focusPane === "output") rt.studio.moveOutput(9999);
      else rt.studio.scrollReader(0, "bottom");
    } else {
      rt.pageList?.jumpCursor("bottom");
    }
    return true;
  }

  // Studio-specific contextual motions by active pane
  if (rt.studio?.isStudioActive()) {
    if (k === "H") {
      rt.studio.stepBy(-1);
      return true;
    }
    if (k === "L") {
      rt.studio.stepBy(1);
      return true;
    }

    if (rt.focusPane === "tree") {
      if (k === "j" || k === "ArrowDown") {
        rt.studio.moveTree(1);
        return true;
      }
      if (k === "k" || k === "ArrowUp") {
        rt.studio.moveTree(-1);
        return true;
      }
      if (k === "Enter" || k === "l" || k === "o") {
        rt.studio.openSelectedTreeItem();
        return true;
      }
      if (k === "h") {
        rt.studio.collapseTreeOrMoveLeft();
        return true;
      }
      if (k === "a") {
        rt.studio.promptNewFile();
        return true;
      }
      if (k === "A") {
        rt.studio.promptNewDir();
        return true;
      }
      if (k === "r") {
        rt.studio.promptRenameTreeEntry();
        return true;
      }
      if (k === "d" || k === "x") {
        rt.studio.promptDeleteTreeEntry();
        return true;
      }
    } else if (rt.focusPane === "outline") {
      if (k === "j" || k === "ArrowDown") {
        rt.studio.moveOutline(1);
        return true;
      }
      if (k === "k" || k === "ArrowUp") {
        rt.studio.moveOutline(-1);
        return true;
      }
      if (k === "Enter" || k === "l") {
        rt.studio.openSelectedOutline();
        return true;
      }
      if (k === "x" || k === "c") {
        rt.studio.toggleSelectedOutlineDone();
        return true;
      }
    } else if (rt.focusPane === "output") {
      if (k === "j" || k === "ArrowDown") {
        rt.studio.moveOutput(1);
        return true;
      }
      if (k === "k" || k === "ArrowUp") {
        rt.studio.moveOutput(-1);
        return true;
      }
      if (k === "h" || k === "[") {
        rt.studio.cycleOutputTab(-1);
        return true;
      }
      if (k === "l" || k === "]") {
        rt.studio.cycleOutputTab(1);
        return true;
      }
      if (k === "Enter") {
        rt.studio.activateSelectedOutput();
        return true;
      }
    } else {
      // reader (or fallback)
      if (k === "j") {
        rt.studio.scrollReader(100);
        return true;
      }
      if (k === "k") {
        rt.studio.scrollReader(-100);
        return true;
      }
      if (k === "l" && rt.studio.isWorkspaceOpen()) {
        rt.setFocusPane(rt.studio.isTreeOpen() ? "tree" : "editor");
        return true;
      }
      if (k === "h" && rt.studio.isOutlineOpen()) {
        rt.setFocusPane("outline");
        return true;
      }
    }
    return false;
  }

  // Non-studio page list navigation (Library, Course, Plugins, Pipeline)
  if (rt.pageList) {
    if (k === "j" || k === "ArrowDown") {
      rt.pageList.moveCursor(1);
      return true;
    }
    if (k === "k" || k === "ArrowUp") {
      rt.pageList.moveCursor(-1);
      return true;
    }
    if (k === "Enter" || k === "l") {
      rt.pageList.activateSelected();
      return true;
    }
  }

  return false;
}

function handleLeaderAction(k: string, rt: VimEngineRuntime): boolean {
  rt.setPending(null);
  if (k === "Escape") return true;

  const lower = k.toLowerCase();
  if (lower === "w") {
    rt.setPending("win");
    return true;
  }
  if (lower === "f") {
    rt.openPalette();
    return true;
  }
  if (k === "1" || k === "2" || k === "3" || k === "4" || k === "5") {
    const target = resolvePageShortcut(k, rt.currentPage);
    if (target && target !== "settings") rt.navigateTo(target);
    return true;
  }

  if (rt.studio?.isStudioActive()) {
    switch (lower) {
      case "e": {
        if (!rt.studio.isWorkspaceOpen()) {
          rt.studio.openWorkspace();
          if (!rt.studio.isTreeOpen()) rt.studio.toggleTree();
          rt.setFocusPane("tree");
        } else if (!rt.studio.isTreeOpen()) {
          rt.studio.toggleTree();
          rt.setFocusPane("tree");
        } else if (rt.focusPane !== "tree") {
          // Focus tree cleanly from editor or reader without closing it
          rt.setFocusPane("tree");
        } else {
          // Pressing <Space>e again while inside tree closes it and focuses editor
          rt.studio.toggleTree();
          rt.setFocusPane("editor");
        }
        return true;
      }
      case "r":
        rt.studio.runCode();
        return true;
      case "t":
        rt.studio.testCode();
        return true;
      case "h":
        rt.studio.nextHint();
        return true;
      case "m":
        rt.studio.toggleReaderMode();
        return true;
      case "c":
        rt.studio.toggleComplete();
        return true;
      case "o":
        rt.studio.toggleOutput();
        return true;
      case "z":
        rt.studio.toggleMaximize();
        return true;
      case "b":
        rt.studio.toggleOutline();
        return true;
      case "n":
        rt.studio.toggleNotes();
        return true;
    }
  }
  return true;
}
