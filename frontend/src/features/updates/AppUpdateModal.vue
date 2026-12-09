<script setup lang="ts">
import { computed, onMounted, onUnmounted, watch } from "vue";
import AppIcon from "@/shared/components/AppIcon.vue";
import { useUpdatesStore } from "./store";

/** The app update: installing it (portable copies) or where to get it. */
const updates = useUpdatesStore();
const app = computed(() => updates.app);

function onWindowKeydown(ev: KeyboardEvent) {
  if (ev.key === "Escape" && updates.modalOpen && !updates.restarting) {
    ev.preventDefault();
    ev.stopImmediatePropagation();
    updates.modalOpen = false;
  }
}

onMounted(() => {
  window.addEventListener("keydown", onWindowKeydown, true);
});

onUnmounted(() => {
  window.removeEventListener("keydown", onWindowKeydown, true);
});

watch(
  () => updates.modalOpen,
  (open) => {
    if (open && !updates.app) void updates.checkApp(false);
  }
);

function formatSize(bytes: number): string {
  if (bytes < 1024 * 1024) return `${Math.max(1, Math.round(bytes / 1024))} KB`;
  return `${(bytes / (1024 * 1024)).toFixed(1)} MB`;
}

const progress = computed(() => {
  const j = updates.job;
  if (!j) return { pct: 0, text: "" };
  if (j.phase === "download") {
    const pct = j.total > 0 ? Math.min(100, Math.round((j.received / j.total) * 100)) : 0;
    const text = j.total > 0 ? `Downloading ${formatSize(j.received)} of ${formatSize(j.total)}` : `Downloading ${formatSize(j.received)}`;
    return { pct, text };
  }
  if (j.phase === "verify" || j.phase === "extract") return { pct: 100, text: "Installing…" };
  return { pct: 0, text: "Getting ready…" };
});

const canInstall = computed(() => app.value?.install_kind === "portable" && app.value.can_install);

const title = computed(() => {
  const a = app.value;
  if (!a) return "Updates";
  if (a.installed) return `B2Course ${a.installed} is ready`;
  if (a.available) return `B2Course ${a.latest} is available`;
  return "Updates";
});

function checkedText(at: number): string {
  if (!at) return "not checked yet";
  const mins = Math.round((Date.now() / 1000 - at) / 60);
  if (mins < 1) return "checked just now";
  if (mins < 60) return `checked ${mins} min ago`;
  return `checked ${Math.round(mins / 60)} h ago`;
}
</script>

<template>
  <Transition leave-active-class="leave-modal">
    <div v-if="updates.modalOpen" class="scrim" @mousedown.self="updates.modalOpen = false">
      <div class="sheet env-modal" role="dialog" aria-modal="true" :aria-label="title">
        <div class="env-modal-head">
          <div style="min-width: 0">
            <div class="label" style="margin-bottom: 1px">Update</div>
            <h2 class="setup-title">{{ title }}</h2>
          </div>
          <button type="button" class="icon-sm" aria-label="Close" @click="updates.modalOpen = false">
            <AppIcon name="close" :size="15" />
          </button>
        </div>

        <div class="env-modal-body">
          <div v-if="!app" class="muted setup-note"><span class="spinner" /> Checking…</div>
          <template v-else>
            <p v-if="app.available && !app.installed" class="muted setup-note prose">
              You have {{ app.current }}.
            </p>

            <div v-if="updates.restarting" class="setup-progress">
              <span class="spinner" />
              <span class="muted">Restarting…</span>
            </div>

            <div v-else-if="app.installed" class="setup-ready">
              <span class="t-ic ok"><AppIcon name="check" :size="12" /></span>
              <div>
                <strong>Ready to restart</strong>
                <div class="muted">Restart B2Course to finish updating. Your courses and progress are kept.</div>
              </div>
            </div>

            <template v-else-if="app.available">
              <div v-if="updates.installing" class="setup-progress">
                <div class="setup-bar"><span :style="{ width: `${progress.pct}%` }" /></div>
                <span class="muted">{{ progress.text }}</span>
              </div>
              <p v-else-if="app.install_kind === 'source'" class="muted setup-note prose">
                Get the new version with <span class="mono">git pull</span>, then start B2Course again.
              </p>
              <p v-else-if="!canInstall" class="muted setup-note prose">
                Download the new version and install it. Your courses and progress are kept.
              </p>
              <div v-if="updates.job?.state === 'failed'" class="result err" style="margin-top: 10px">
                <div><strong>Update failed</strong>{{ updates.job.message }}</div>
              </div>
            </template>

            <div v-else-if="!app.error" class="setup-ready">
              <span class="t-ic ok"><AppIcon name="check" :size="12" /></span>
              <div>
                <strong>You're up to date</strong>
                <div class="muted">B2Course {{ app.current }} · {{ checkedText(app.checked_at) }}</div>
              </div>
            </div>

            <div v-if="app.error" class="result err" style="margin-top: 10px">
              <div><strong>Couldn't check for updates</strong>{{ app.error }}</div>
            </div>
          </template>
        </div>

        <div class="env-modal-foot">
          <button
            type="button"
            class="btn sm btn-ghost"
            :disabled="updates.checkingApp || updates.installing || updates.restarting"
            @click="updates.checkApp(true)"
          >
            <span v-if="updates.checkingApp" class="spinner" />
            <AppIcon v-else name="refresh" :size="13" />
            Check again
          </button>
          <span style="flex: 1" />
          <a v-if="app?.release_url" class="btn sm btn-ghost" :href="app.release_url" target="_blank" rel="noopener">
            What's new
          </a>
          <template v-if="app?.installed">
            <button type="button" class="btn sm" :disabled="updates.restarting" @click="updates.modalOpen = false">Later</button>
            <button type="button" class="btn sm btn-primary" :disabled="updates.restarting" @click="updates.restartApp()">
              <span v-if="updates.restarting" class="spinner" />
              Restart now
            </button>
          </template>
          <button
            v-else-if="app?.available && canInstall"
            type="button"
            class="btn sm btn-primary"
            :disabled="updates.installing"
            @click="updates.installApp()"
          >
            <span v-if="updates.installing" class="spinner" />
            <AppIcon v-else name="download" :size="13" />
            Update
          </button>
          <a
            v-else-if="app?.available && app.install_kind !== 'source'"
            class="btn sm btn-primary"
            :href="app.release_url"
            target="_blank"
            rel="noopener"
          >
            <AppIcon name="download" :size="13" />
            Download
          </a>
        </div>
      </div>
    </div>
  </Transition>
</template>
