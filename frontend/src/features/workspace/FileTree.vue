<script setup lang="ts">
import { nextTick, ref, watch } from "vue";
import AppIcon from "@/shared/components/AppIcon.vue";
import { useToastStore } from "@/shared/toast";
import { useWorkspaceStore, type FlatTreeRow } from "./store";

const props = defineProps<{
  focused: boolean;
}>();

const emit = defineEmits<{
  (e: "focus"): void;
  (e: "opened-file"): void;
}>();

const ws = useWorkspaceStore();
const toast = useToastStore();

const listEl = ref<HTMLElement | null>(null);
const inlineInputEl = ref<HTMLInputElement | null>(null);
const inlineMode = ref<null | "new-file" | "new-dir" | "rename">(null);
const inlineValue = ref("");
const renameTargetPath = ref("");

watch(
  () => [ws.selectedTreeIdx, props.focused] as const,
  async ([idx]) => {
    await nextTick();
    const el = listEl.value?.querySelector(`[data-tree-idx="${idx}"]`) as HTMLElement | null;
    el?.scrollIntoView({ block: "nearest" });
  }
);

function selectAndActivate(row: FlatTreeRow, idx: number) {
  ws.selectedTreeIdx = idx;
  if (row.is_dir) {
    ws.toggleDir(row.path);
  } else {
    void ws.openFile(row.path).then(() => emit("opened-file"));
  }
}

async function startNewFile() {
  inlineMode.value = "new-file";
  inlineValue.value = "";
  await nextTick();
  inlineInputEl.value?.focus();
}

async function startNewDir() {
  inlineMode.value = "new-dir";
  inlineValue.value = "";
  await nextTick();
  inlineInputEl.value?.focus();
}

async function startRenameSelected() {
  const row = ws.flatTreeRows[ws.selectedTreeIdx];
  if (!row) return;
  inlineMode.value = "rename";
  renameTargetPath.value = row.path;
  inlineValue.value = row.path;
  await nextTick();
  inlineInputEl.value?.focus();
  inlineInputEl.value?.select();
}

async function deleteSelected() {
  const row = ws.flatTreeRows[ws.selectedTreeIdx];
  if (!row) return;
  try {
    await ws.deleteEntry(row.path);
  } catch (err) {
    toast.show(`Delete failed: ${(err as Error).message}`, "err");
  }
}

async function commitInline() {
  const val = inlineValue.value.trim();
  const mode = inlineMode.value;
  inlineMode.value = null;
  if (!val || !mode) return;
  try {
    if (mode === "new-file") {
      await ws.createFile(val);
      emit("opened-file");
    } else if (mode === "new-dir") {
      await ws.createDir(val);
    } else if (mode === "rename") {
      await ws.renameEntry(renameTargetPath.value, val);
    }
  } catch (err) {
    toast.show(`Action failed: ${(err as Error).message}`, "err");
  }
}

function cancelInline() {
  inlineMode.value = null;
  inlineValue.value = "";
}

function moveSelection(delta: number) {
  const rows = ws.flatTreeRows;
  if (rows.length === 0) return;
  if (delta <= -9999) ws.selectedTreeIdx = 0;
  else if (delta >= 9999) ws.selectedTreeIdx = rows.length - 1;
  else ws.selectedTreeIdx = Math.max(0, Math.min(rows.length - 1, ws.selectedTreeIdx + delta));
}

function openSelected() {
  const row = ws.flatTreeRows[ws.selectedTreeIdx];
  if (!row) return;
  selectAndActivate(row, ws.selectedTreeIdx);
}

function collapseSelectedOrMoveLeft(): boolean {
  const row = ws.flatTreeRows[ws.selectedTreeIdx];
  if (row?.is_dir && row.expanded) {
    ws.toggleDir(row.path);
    return true;
  }
  return false;
}

defineExpose({
  moveSelection,
  openSelected,
  collapseSelectedOrMoveLeft,
  startNewFile,
  startNewDir,
  startRenameSelected,
  deleteSelected,
});
</script>

<template>
  <aside
    class="tree sub"
    data-pane="tree"
    :data-focused="focused ? 'true' : 'false'"
    aria-label="Files"
    @mousedown="emit('focus')"
  >
    <div class="tree-head">
      <span class="label">Files</span>
      <div style="display: flex; gap: 2px">
        <button type="button" class="icon-sm" aria-label="New file" title="New file (a)" @click="startNewFile">
          <AppIcon name="plus" :size="13" />
        </button>
        <button type="button" class="icon-sm" aria-label="New folder" title="New folder (A)" @click="startNewDir">
          <AppIcon name="folder" :size="13" />
        </button>
        <button type="button" class="icon-sm" aria-label="Rename" title="Rename (r)" @click="startRenameSelected">
          <AppIcon name="edit" :size="13" />
        </button>
        <button type="button" class="icon-sm" aria-label="Delete" title="Delete (d)" @click="deleteSelected">
          <AppIcon name="trash" :size="13" />
        </button>
      </div>
    </div>

    <div v-if="inlineMode" style="padding: 6px 8px; border-bottom: 1px solid var(--line)">
      <div class="label" style="margin-bottom: 4px">
        {{ inlineMode === "new-file" ? "New file path" : inlineMode === "new-dir" ? "New folder path" : "Rename to" }}
      </div>
      <input
        ref="inlineInputEl"
        v-model="inlineValue"
        class="input mono"
        style="height: 28px; min-height: 28px; font-size: 0.85em"
        @keydown.enter.prevent="commitInline"
        @keydown.escape.prevent="cancelInline"
      />
    </div>

    <div ref="listEl" class="scroll" style="padding: 6px" role="tree">
      <button
        v-for="(row, idx) in ws.flatTreeRows"
        :key="row.path"
        :data-tree-idx="idx"
        type="button"
        class="tree-row"
        :class="{
          dir: row.is_dir,
          'active-file': !row.is_dir && row.path === ws.activeFile,
          'kbd-sel': focused && idx === ws.selectedTreeIdx,
        }"
        :style="{ paddingLeft: `${10 + row.depth * 14}px` }"
        role="treeitem"
        :aria-selected="idx === ws.selectedTreeIdx ? 'true' : 'false'"
        @click="selectAndActivate(row, idx)"
      >
        <AppIcon :name="row.is_dir ? 'folder' : 'file'" :size="13" />
        <span class="tr-name mono">{{ row.name }}</span>
        <span v-if="!row.is_dir && ws.buffers[row.path]?.dirty" class="dot" style="background: var(--warn)" />
      </button>

      <div v-if="ws.flatTreeRows.length === 0" class="empty" style="padding: 18px 8px">
        Empty workspace
      </div>
    </div>
  </aside>
</template>
