import { defineStore } from "pinia";
import { ref } from "vue";

export type FocusPane = "outline" | "reader" | "tree" | "editor" | "output";
export type PendingMode = null | "leader" | "win" | "g";

export interface EditorHandle {
  focus(): void;
  blur(): void;
  isIdleNormal(): boolean;
  jumpToLine(line: number, col?: number): void;
  save(): void;
}

export interface StudioActions {
  isStudioActive(): boolean;
  isOutlineOpen(): boolean;
  isWorkspaceOpen(): boolean;
  isTreeOpen(): boolean;
  isOutputOpen(): boolean;
  stepBy(delta: number): void;
  toggleComplete(): void;
  toggleReaderMode(): void;
  setReaderMode(mode: "focus" | "full"): void;
  toggleOutline(): void;
  openWorkspace(): void;
  closeWorkspace(): void;
  toggleTree(): void;
  toggleOutput(): void;
  toggleMaximize(): void;
  toggleNotes(): void;
  runCode(): void;
  testCode(): void;
  nextHint(): void;
  setProfile(profile: string): void;
  askResetWorkspace(): void;
  moveTree(delta: number): void;
  openSelectedTreeItem(): void;
  collapseTreeOrMoveLeft(): void;
  promptNewFile(): void;
  promptNewDir(): void;
  promptRenameTreeEntry(): void;
  promptDeleteTreeEntry(): void;
  moveOutline(delta: number): void;
  openSelectedOutline(): void;
  toggleSelectedOutlineDone(): void;
  scrollReader(deltaPx: number, edge?: "top" | "bottom"): void;
  moveOutput(delta: number): void;
  cycleOutputTab(delta: number): void;
  activateSelectedOutput(): void;
}

export interface PageListActions {
  moveCursor(delta: number): void;
  jumpCursor(edge: "top" | "bottom"): void;
  activateSelected(): void;
  focusSearch?(): void;
}

export const useVimStore = defineStore("vim", () => {
  const focusPane = ref<FocusPane>("reader");
  const editorMode = ref<string>("NORMAL");
  const pending = ref<PendingMode>(null);
  const paletteOpen = ref(false);
  const exOpen = ref(false);
  const settingsOpen = ref(false);
  const pageCursor = ref(0);

  const editorHandle = ref<EditorHandle | null>(null);
  const studioActions = ref<StudioActions | null>(null);
  const pageListActions = ref<PageListActions | null>(null);

  let pendingTimer: ReturnType<typeof setTimeout> | null = null;

  function setPending(next: PendingMode) {
    if (pendingTimer) {
      clearTimeout(pendingTimer);
      pendingTimer = null;
    }
    pending.value = next;
    if (next) {
      pendingTimer = setTimeout(() => {
        pending.value = null;
      }, 2200);
    }
  }

  function setFocusPane(pane: FocusPane) {
    focusPane.value = pane;
    if (pane === "editor") {
      editorHandle.value?.focus();
    } else {
      editorHandle.value?.blur();
    }
  }

  function registerEditor(handle: EditorHandle | null) {
    editorHandle.value = handle;
  }

  function registerStudioActions(actions: StudioActions | null) {
    studioActions.value = actions;
  }

  function registerPageListActions(actions: PageListActions | null) {
    pageListActions.value = actions;
  }

  function closeAllOverlays() {
    paletteOpen.value = false;
    exOpen.value = false;
    settingsOpen.value = false;
    setPending(null);
  }

  return {
    focusPane,
    editorMode,
    pending,
    paletteOpen,
    exOpen,
    settingsOpen,
    pageCursor,
    editorHandle,
    studioActions,
    pageListActions,
    setPending,
    setFocusPane,
    registerEditor,
    registerStudioActions,
    registerPageListActions,
    closeAllOverlays,
  };
});
