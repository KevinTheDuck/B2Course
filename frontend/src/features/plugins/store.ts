import { defineStore } from "pinia";
import { ref } from "vue";
import type { PluginManifestSummary } from "@b2course/api-client";
import type {
  B2CoursePluginHost,
  BlockRendererRegistration,
  FrontendPluginModule,
  VimCommandRegistration,
  WorkspacePaneRegistration,
} from "@b2course/plugin-sdk";
import { createApiClient } from "@/shared/api";
import { useSettingsStore } from "@/features/settings/store";
import { useToastStore } from "@/shared/toast";

const DISABLED_KEY = "b2course.disabled_plugins.v1";

function loadLocalDisabled(): Set<string> {
  try {
    const raw = localStorage.getItem(DISABLED_KEY);
    if (!raw) return new Set();
    const arr = JSON.parse(raw);
    return Array.isArray(arr) ? new Set(arr.map(String)) : new Set();
  } catch {
    return new Set();
  }
}

export const usePluginsStore = defineStore("plugins", () => {
  const settings = useSettingsStore();
  const toast = useToastStore();

  const plugins = ref<PluginManifestSummary[]>([]);
  const loading = ref(false);
  const disabledIds = ref<Set<string>>(loadLocalDisabled());
  const blockRenderers = ref<Map<string, BlockRendererRegistration>>(new Map());
  const workspacePanes = ref<Map<string, WorkspacePaneRegistration>>(new Map());
  const pluginVimCommands = ref<VimCommandRegistration[]>([]);
  const loadedModules = new Set<string>();
  const loadingPromises = new Map<string, Promise<void>>();

  const client = () => createApiClient(settings.state.apiBase);

  function isEnabled(pluginId: string): boolean {
    return !disabledIds.value.has(pluginId);
  }

  async function fetchPlugins() {
    loading.value = true;
    try {
      const [listRes, stateRes] = await Promise.all([
        client().listPlugins(),
        client().getPluginState<string[]>("_host", "disabled_plugins").catch(() => null),
      ]);
      plugins.value = listRes.plugins;
      if (stateRes && Array.isArray(stateRes.value)) {
        disabledIds.value = new Set(stateRes.value.map(String));
        try {
          localStorage.setItem(DISABLED_KEY, JSON.stringify([...disabledIds.value]));
        } catch {
          // ignore
        }
      }
    } catch (err) {
      toast.show(`Failed to load plugins: ${(err as Error).message}`, "err");
    } finally {
      loading.value = false;
    }
  }

  async function togglePlugin(pluginId: string) {
    const next = new Set(disabledIds.value);
    if (next.has(pluginId)) {
      next.delete(pluginId);
    } else {
      next.add(pluginId);
    }
    disabledIds.value = next;
    const arr = [...next];
    try {
      localStorage.setItem(DISABLED_KEY, JSON.stringify(arr));
    } catch {
      // ignore
    }
    try {
      await client().putPluginState("_host", "disabled_plugins", arr);
    } catch {
      // fallback persisted locally
    }
    toast.show(
      next.has(pluginId) ? `Disabled ${pluginId}` : `Enabled ${pluginId}`,
      next.has(pluginId) ? "info" : "ok"
    );
  }

  async function ensurePluginLoaded(pluginId: string): Promise<void> {
    if (!isEnabled(pluginId) || loadedModules.has(pluginId)) return;
    if (loadingPromises.has(pluginId)) return loadingPromises.get(pluginId);

    const p = (async () => {
      if (plugins.value.length === 0) {
        await fetchPlugins();
      }
      const manifest = plugins.value.find((pl) => pl.id === pluginId);
      if (!manifest?.frontend?.asset_url) return;

      const base = settings.state.apiBase ? settings.state.apiBase.replace(/\/+$/, "") : "";
      const url = `${base}${manifest.frontend.asset_url}`;
      const mod = (await import(/* @vite-ignore */ url)) as { default?: FrontendPluginModule };
      if (!mod.default || typeof mod.default.setup !== "function") {
        throw new Error(`Invalid plugin module for ${pluginId}`);
      }

      const host: B2CoursePluginHost = {
        registerBlock(reg) {
          const map = new Map(blockRenderers.value);
          map.set(`${pluginId}:${reg.blockType}`, reg);
          blockRenderers.value = map;
        },
        registerWorkspacePane(reg) {
          const map = new Map(workspacePanes.value);
          map.set(`${pluginId}:${reg.id}`, reg);
          workspacePanes.value = map;
        },
        registerVimCommand(cmd) {
          pluginVimCommands.value = [...pluginVimCommands.value, cmd];
        },
      };

      await mod.default.setup(host);
      loadedModules.add(pluginId);
    })();

    loadingPromises.set(pluginId, p);
    try {
      await p;
    } finally {
      loadingPromises.delete(pluginId);
    }
  }

  function getBlockRenderer(pluginId: string, blockType: string) {
    return blockRenderers.value.get(`${pluginId}:${blockType}`) ?? null;
  }

  return {
    plugins,
    loading,
    disabledIds,
    blockRenderers,
    workspacePanes,
    pluginVimCommands,
    isEnabled,
    fetchPlugins,
    togglePlugin,
    ensurePluginLoaded,
    getBlockRenderer,
  };
});
