/**
 * Colors and fonts of the current theme. Plugin UI is mounted inside the app's page, so it can
 * also use the app's CSS variables. For corners use the radius scale, which follows the user's
 * Corner radius setting: var(--r-xs), var(--r-sm), var(--r-md), var(--r) (cards), var(--r-lg)
 * and var(--r-pill).
 */
export interface ThemeTokens {
  mode: "dark" | "light";
  bg: string;
  surface: string;
  panel?: string;
  text: string;
  muted: string;
  accent: string;
  accentInk?: string;
  success: string;
  danger: string;
  border: string;
  monoFont: string;
}

export interface VimCommandRegistration {
  name: string;
  description: string;
  handler: (args: string[]) => void | Promise<void>;
}

export interface PluginApiBridge {
  get<T = unknown>(path: string): Promise<T>;
  post<T = unknown>(path: string, body?: unknown): Promise<T>;
  put<T = unknown>(path: string, body?: unknown): Promise<T>;
  callBackendRpc<T = unknown>(method: string, params?: Record<string, unknown>): Promise<T>;
}

export interface PluginMountContext<TPayload = Record<string, unknown>> {
  pluginId: string;
  courseId: string;
  chapterId: string;
  stepId?: string;
  blockId?: string;
  payload: TPayload;
  theme: ThemeTokens;
  api: PluginApiBridge;
  /** Saves/restores plugin-specific UI or progress state via backend API. */
  saveState(key: string, value: unknown): Promise<void>;
  loadState<T = unknown>(key: string): Promise<T | null>;
  registerVimCommand?(cmd: VimCommandRegistration): () => void;
  notify?(message: string, kind?: "info" | "success" | "warning" | "error"): void;
}

export interface MountedPluginInstance {
  update?(nextPayload: Record<string, unknown>): void;
  destroy?(): void;
}

export interface BlockRendererRegistration<TPayload = Record<string, unknown>> {
  blockType: string;
  mount(el: HTMLElement, ctx: PluginMountContext<TPayload>): MountedPluginInstance | void;
}

export interface WorkspacePaneRegistration {
  id: string;
  title: string;
  icon?: string;
  mount(el: HTMLElement, ctx: PluginMountContext): MountedPluginInstance | void;
}

export interface B2CoursePluginHost {
  registerBlock(reg: BlockRendererRegistration<any>): void;
  registerWorkspacePane(reg: WorkspacePaneRegistration): void;
  registerVimCommand(cmd: VimCommandRegistration): void;
}

export interface FrontendPluginModule {
  id: string;
  setup(host: B2CoursePluginHost): void | Promise<void>;
}

/**
 * Helper for Vue 3 plugins or vanilla DOM plugins to keep setup clean.
 */
export function defineFrontendPlugin(plugin: FrontendPluginModule): FrontendPluginModule {
  return plugin;
}
