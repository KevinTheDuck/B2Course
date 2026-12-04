export interface JsonRpcRequest<TParams = Record<string, unknown>> {
  jsonrpc: "2.0";
  id: number | string;
  method: string;
  params?: TParams;
}

export interface JsonRpcError {
  code: number;
  message: string;
  data?: unknown;
}

export interface JsonRpcResponse<TResult = unknown> {
  jsonrpc: "2.0";
  id: number | string;
  result?: TResult;
  error?: JsonRpcError;
}

export interface RunnerRunParams {
  workspace_dir: string;
  tests_dir?: string;
  exercise_manifest: Record<string, unknown>;
  profile?: string;
  mode: "run" | "test";
  args?: string[];
  stdin?: string;
  timeout_ms?: number;
}

export interface CompileDiagnostic {
  file: string;
  line: number;
  column: number;
  severity: "error" | "warning" | "note";
  message: string;
}

export interface TestCaseResult {
  name: string;
  passed: boolean;
  message: string;
}

export interface RunnerExecutionResult {
  status: "passed" | "failed" | "compile_error" | "timeout" | "runner_error";
  passed: boolean;
  profile: string;
  compile_exit_code: number;
  run_exit_code: number;
  duration_ms: number;
  stdout: string;
  stderr: string;
  compile_diagnostics: CompileDiagnostic[];
  test_cases: TestCaseResult[];
}
