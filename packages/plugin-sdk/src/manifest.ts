export type PluginCapability =
  | "runner"
  | "lesson-block"
  | "workspace-pane"
  | "vim-commands"
  | "authoring-hook";

export interface PluginBlockSchemaSpec {
  type: string;
  title: string;
  description?: string;
  required_fields?: string[];
}

export interface PluginRunnerSpec {
  language: string;
  profiles: string[];
  default_profile: string;
  declarative?: {
    compile_cmd?: string[];
    run_cmd: string[];
    test_cmd?: string[];
    timeout_ms?: number;
  };
}

export interface PluginManifest {
  id: string;
  name: string;
  version: string;
  description: string;
  capabilities: PluginCapability[];
  frontend?: {
    entry: string;
    styles?: string[];
    asset_url?: string;
  };
  backend?: {
    command: string[];
    protocol: "json-rpc-stdio";
    timeout_ms?: number;
  };
  runner?: PluginRunnerSpec;
  blocks?: PluginBlockSchemaSpec[];
  authoring_prompt?: string;
}
