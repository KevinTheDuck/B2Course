<script setup lang="ts">
import { ref } from "vue";
import type { AgentProviderInfo } from "@b2course/api-client";
import AppIcon from "@/shared/components/AppIcon.vue";
import SegmentedControl from "@/shared/components/SegmentedControl.vue";
import { useToastStore } from "@/shared/toast";
import { useAgentStore } from "./store";

const agent = useAgentStore();
const toast = useToastStore();
const geminiKey = ref("");
const savingKey = ref(false);

function statusClass(p: AgentProviderInfo) {
  if (p.ready) return "ok";
  if (p.installed) return "warn";
  return "";
}

function statusText(p: AgentProviderInfo) {
  if (p.ready) return p.auth_label;
  if (!p.installed) return "Not installed";
  return p.auth_label;
}

async function copy(cmd: string) {
  try {
    await navigator.clipboard.writeText(cmd);
    toast.show("Copied", "ok", 1200);
  } catch {
    toast.show("Copy failed", "err");
  }
}

async function setAuth(p: AgentProviderInfo, mode: string) {
  if (p.id === "claude") await agent.saveSettings({ claude_auth: mode });
  if (p.id === "codex") await agent.saveSettings({ codex_auth: mode });
}

async function saveGeminiKey() {
  savingKey.value = true;
  try {
    await agent.saveSettings({ gemini_api_key: geminiKey.value.trim() });
    geminiKey.value = "";
    toast.show("Saved", "ok", 1400);
  } finally {
    savingKey.value = false;
  }
}

const INSTALL_HELP: Record<string, string> = {
  claude: "https://code.claude.com/docs",
  codex: "https://developers.openai.com/codex",
  gemini: "https://github.com/google-gemini/gemini-cli",
};
</script>

<template>
  <div class="ag-setup">
    <div class="ag-setup-head">
      <div>
        <div class="ag-empty-title">Agents</div>
      </div>
      <button
        type="button"
        class="btn sm"
        :disabled="agent.loadingProviders"
        title="Check again"
        @click="agent.loadProviders(true)"
      >
        <span v-if="agent.loadingProviders" class="spinner" />
        <AppIcon v-else name="refresh" :size="13" />
      </button>
    </div>

    <div
      v-for="p in agent.providers"
      :key="p.id"
      class="ag-prov"
      :class="{ chosen: agent.provider?.id === p.id }"
    >
      <div class="ag-prov-top">
        <div class="ag-prov-name">
          <strong>{{ p.label }}</strong>
          <span v-if="p.experimental" class="chip warn">Experimental</span>
          <span v-if="p.version" class="muted mono ag-ver">{{ p.version }}</span>
        </div>
        <span class="chip" :class="statusClass(p)">{{ statusText(p) }}</span>
      </div>

      <p v-if="p.id === 'gemini'" class="muted ag-note">API key only — required by Google's terms.</p>

      <!-- Not installed -->
      <div v-if="!p.installed" class="ag-step">
        <a :href="INSTALL_HELP[p.id]" target="_blank" rel="noopener">Install</a>
      </div>

      <!-- Installed, needs sign-in (Claude/Codex) -->
      <div v-else-if="!p.ready && p.login_command" class="ag-step">
        <span class="muted">Sign in from a terminal:</span>
        <div class="ag-cmd">
          <code>{{ p.login_command }}</code>
          <button type="button" class="icon-sm" aria-label="Copy command" @click="copy(p.login_command)">
            <AppIcon name="copy" :size="13" />
          </button>
        </div>
      </div>

      <!-- Gemini: API key only (Google's terms) -->
      <form v-if="p.id === 'gemini' && p.installed" class="ag-step" @submit.prevent="saveGeminiKey">
        <label class="muted" for="gem-key">AI Studio API key</label>
        <div class="ag-cmd">
          <input
            id="gem-key"
            v-model="geminiKey"
            class="input mono"
            type="password"
            autocomplete="off"
            :placeholder="agent.agentSettings?.gemini_api_key_set ? 'Saved' : 'Key'"
          />
          <button type="submit" class="btn sm" :disabled="!geminiKey.trim() || savingKey">Save</button>
        </div>
      </form>

      <!-- Auth mode for subscription providers -->
      <div v-if="p.installed && (p.id === 'claude' || p.id === 'codex')" class="ag-auth">
        <SegmentedControl
          :model-value="(p.id === 'claude' ? agent.agentSettings?.claude_auth : agent.agentSettings?.codex_auth) === 'api_key' ? 'api_key' : 'subscription'"
          :options="[
            { value: 'subscription', label: p.id === 'claude' ? 'Claude plan' : 'ChatGPT plan' },
            { value: 'api_key', label: 'API key' },
          ]"
          :aria-label="`${p.label} billing`"
          @update:model-value="(m) => setAuth(p, m)"
        />
      </div>

      <span v-if="p.ready && agent.provider?.id === p.id" class="chip ok ag-inuse">In use</span>
      <button
        v-else-if="p.ready"
        type="button"
        class="btn sm"
        @click="agent.setProvider(p.id); agent.view = 'chat'"
      >
        Use
      </button>
    </div>

  </div>
</template>
