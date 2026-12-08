/**
 * Generated contract types aligned 1:1 with openapi/openapi.yaml.
 */

export interface ErrorEnvelope {
  error: {
    code: string;
    message: string;
    details?: string;
  };
}

export interface OkResponse {
  ok: boolean;
}

export interface HealthResponse {
  status: "ok";
  version: string;
  os: string;
}

export interface AppConfigResponse {
  courses_dir: string;
  plugins_dir: string;
  sources_dir: string;
  data_dir: string;
  host: string;
  port: number;
}

export interface CourseSummary {
  id: string;
  title: string;
  subtitle?: string;
  /** Short label for library covers; falls back to title. */
  short_title?: string;
  description: string;
  author?: string;
  language?: string;
  version: string;
  chapter_count: number;
  plugins: string[];
  runner_profiles?: string[];
}

export interface CourseListResponse {
  courses: CourseSummary[];
}

export interface ChapterSummary {
  id: string;
  number: number;
  title: string;
  part?: string;
  summary?: string;
  estimated_minutes: number;
  step_count: number;
  exercise_count: number;
}

export interface CourseDetailResponse {
  course: CourseSummary;
  chapters: ChapterSummary[];
}

export interface DiagramBlock {
  diagram_type: "mermaid" | "svg";
  caption: string;
  reason: string;
  content: string;
}

export interface CheckBlock {
  id: string;
  check_kind: "predict-output" | "spot-bug" | "concept-mcq";
  prompt: string;
  code?: string;
  language?: string;
  options?: string[];
  correct_index?: number;
  expected_answer?: string;
  explanation: string;
}

export interface ExerciseRefBlock {
  id: string;
  difficulty: "easy" | "medium" | "challenging";
  path: string;
}

export interface PluginBlock {
  plugin_id: string;
  block_type: string;
  id: string;
  difficulty?: string;
  payload: Record<string, unknown>;
}

export interface LessonBlock {
  kind: "markdown" | "diagram" | "check" | "exercise" | "plugin";
  markdown?: string;
  diagram?: DiagramBlock;
  check?: CheckBlock;
  exercise_ref?: ExerciseRefBlock;
  plugin_block?: PluginBlock;
}

export interface LessonStep {
  id: string;
  title: string;
  minutes: number;
  blocks: LessonBlock[];
}

export interface ExerciseManifest {
  id: string;
  title: string;
  difficulty: "easy" | "medium" | "challenging";
  runner: string;
  default_profile?: string;
  profiles?: string[];
  description?: string;
  concepts?: string[];
  hints: string[];
  starter_files?: string[];
}

export interface ChapterDetailResponse {
  course_id: string;
  chapter: ChapterSummary;
  steps: LessonStep[];
  exercises: ExerciseManifest[];
  raw_markdown: string;
}

export interface CourseLedger {
  course_id: string;
  concepts_introduced: string[];
  syntax_and_apis_allowed: string[];
  running_examples: string[];
  chapter_summaries: Array<{
    chapter_id: string;
    summary: string;
  }>;
}

export interface ImportGitRequest {
  repo_url: string;
  course_id?: string;
  branch?: string;
  /** Personal access token for private repos. Used for this request only; never stored. */
  access_token?: string;
}

export interface ImportBundleRequest {
  bundle_path: string;
}

export interface CreateWorkspaceRequest {
  course_id: string;
  chapter_id: string;
  exercise_id: string;
}

export interface WorkspaceFileNode {
  path: string;
  name: string;
  is_dir: boolean;
  size: number;
}

export interface WorkspaceResponse {
  workspace_id: string;
  disk_path: string;
  course_id: string;
  chapter_id: string;
  exercise_id: string;
  files: WorkspaceFileNode[];
}

export interface WorkspaceFileTreeResponse {
  workspace_id: string;
  files: WorkspaceFileNode[];
}

export interface WorkspaceFileContent {
  path: string;
  content: string;
  size: number;
}

export interface WriteWorkspaceFileRequest {
  path: string;
  content: string;
}

export interface MkdirWorkspaceRequest {
  path: string;
}

export interface RenameWorkspaceRequest {
  from_path: string;
  to_path: string;
}

export interface RunnerInvokeRequest {
  profile?: string;
  args?: string[];
  stdin?: string;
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

export interface EnvironmentCheckItem {
  id: string;
  label: string;
  status: "ready" | "needs_setup" | "missing" | string;
  detail: string;
}

export interface CourseEnvironmentStatus {
  course_id: string;
  ready: boolean;
  runner_plugin: string;
  sandbox_mode: string;
  env_dir: string;
  env_disk_bytes: number;
  workspace_disk_bytes: number;
  notes: string;
  missing_plugins: string[];
  items: EnvironmentCheckItem[];
  actions_needed: string[];
}

export interface EnvironmentSetupResponse extends CourseEnvironmentStatus {
  logs?: string[];
}

export interface EnvironmentCleanupRequest {
  include_workspaces?: boolean;
}

export interface CleanupResultResponse {
  ok: boolean;
  course_id: string;
  freed_bytes: number;
  removed_paths: string[];
}

export interface RunnerExecutionResult {
  status: "passed" | "failed" | "compile_error" | "timeout" | "runner_error";
  passed: boolean;
  profile: string;
  sandbox_mode?: string;
  compile_exit_code: number;
  run_exit_code: number;
  duration_ms: number;
  stdout: string;
  stderr: string;
  compile_diagnostics: CompileDiagnostic[];
  test_cases: TestCaseResult[];
}

export interface StepProgressItem {
  step_id: string;
  completed: boolean;
  updated_at: string;
}

export interface SubmitCheckRequest {
  chapter_id: string;
  selected_index?: number;
  answer_text?: string;
}

export interface SubmitCheckResponse {
  check_id: string;
  passed: boolean;
  explanation: string;
}

export interface UnlockHintRequest {
  chapter_id: string;
  level: number;
}

export interface UnlockHintResponse {
  exercise_id: string;
  unlocked_level: number;
  hints: string[];
  solution_files: WorkspaceFileContent[];
}

export interface SubmitInterviewRequest {
  chapter_id: string;
  answer_text: string;
  checked_rubric_indices: number[];
  confidence: number;
}

export interface InterviewAttemptItem {
  drill_id: string;
  chapter_id: string;
  answer_text: string;
  checked_rubric_indices: number[];
  confidence: number;
  updated_at: string;
}

export interface StepNoteItem {
  step_id: string;
  content: string;
  updated_at: string;
}

export interface CourseProgressResponse {
  course_id: string;
  steps: StepProgressItem[];
  checks: Array<{ check_id: string; passed: boolean; updated_at: string }>;
  exercise_passes: Array<{
    exercise_id: string;
    passed: boolean;
    profile: string;
    updated_at: string;
  }>;
  hints: Array<{ exercise_id: string; unlocked_level: number }>;
  interviews: InterviewAttemptItem[];
  notes: StepNoteItem[];
}

export interface PluginManifestSummary {
  id: string;
  name: string;
  version: string;
  description: string;
  capabilities: string[];
  frontend?: {
    entry: string;
    asset_url?: string;
    styles?: string[];
  };
  runner?: {
    language: string;
    profiles: string[];
    default_profile: string;
  };
  blocks?: Array<{ type: string; title: string }>;
  has_backend_rpc: boolean;
  authoring_prompt?: string;
}

export interface PluginListResponse {
  plugins: PluginManifestSummary[];
}

export interface PluginRpcRequest {
  method: string;
  params?: Record<string, unknown>;
}

export interface PluginRpcResponse {
  ok: boolean;
  result?: Record<string, unknown>;
  error?: { code: number; message: string };
}

export interface IngestBookRequest {
  source_path: string;
  book_id: string;
  max_pages_per_slice?: number;
}

export interface BookSliceEntry {
  slice_id: string;
  chapter_id: string;
  chapter_title: string;
  section_title: string;
  part_title?: string;
  start_page: number;
  end_page: number;
  word_count: number;
  file_path: string;
}

export interface BookIndex {
  book_id: string;
  title: string;
  source_path: string;
  total_pages: number;
  slices: BookSliceEntry[];
}

export interface PipelineProviderInfo {
  id: string;
  label: string;
  installed: boolean;
  default_model: string;
  source: string;
  models: string[];
}

export interface PipelineProvidersResponse {
  providers: PipelineProviderInfo[];
}

export interface ValidateChapterRequest {
  course_id: string;
  chapter_id: string;
}

export interface ValidationIssue {
  severity: "error" | "warning";
  step_id: string;
  exercise_id: string;
  message: string;
}

export interface ValidateChapterResponse {
  ok: boolean;
  errors: string[];
  warnings: string[];
  /** Structured problems (lesson format + lab results), each tied to a step or lab when possible. */
  issues?: ValidationIssue[];
  exercise_checks: Array<{
    exercise_id: string;
    profile: string;
    solution_passed: boolean;
    starter_passed: boolean;
    ok: boolean;
  }>;
}

export interface StartPipelineJobRequest {
  book_id?: string;
  course_id: string;
  provider: string;
  model: string;
  mode?: "convert" | "revise";
  feedback?: string;
  target_chapter_id?: string;
  chapter_ids?: string[];
  plugins?: string[];
}

export interface PipelineJob {
  job_id: string;
  book_id: string;
  course_id: string;
  provider: string;
  model: string;
  mode?: string;
  feedback?: string;
  target_chapter_id?: string;
  status: "queued" | "running" | "completed" | "failed" | "cancelled";
  current_slice: string;
  completed_slices: number;
  total_slices: number;
  logs: string[];
}

export interface PipelineJobListResponse {
  jobs: PipelineJob[];
}

export interface PluginStateResponse<T = unknown> {
  plugin_id: string;
  key: string;
  value: T | null;
}

export interface IngestedBookChapterSummary {
  chapter_id: string;
  chapter_title: string;
}

export interface IngestedBookSummary {
  book_id: string;
  title: string;
  source_path: string;
  total_pages: number;
  slice_count: number;
  chapters: IngestedBookChapterSummary[];
}

export interface IngestedBookListResponse {
  books: IngestedBookSummary[];
}

// ---------------------------------------------------------------- Agents (tutor + authoring)

export type AgentProviderId = "claude" | "codex" | "gemini";
export type AgentKind = "tutor" | "author" | "plugin";

export interface AgentModelOption {
  id: string;
  label: string;
}

export interface AgentProviderInfo {
  id: AgentProviderId;
  label: string;
  installed: boolean;
  signed_in: boolean;
  ready: boolean;
  experimental: boolean;
  version: string;
  /** "subscription" | "api_key" | "none" */
  auth: string;
  auth_label: string;
  login_command: string;
  note: string;
  models: AgentModelOption[];
  /** Reasoning effort levels the CLI accepts (empty = not supported). */
  efforts: string[];
}

export interface AgentSettings {
  claude_auth: "subscription" | "api_key" | string;
  codex_auth: "subscription" | "api_key" | string;
  gemini_api_key_set: boolean;
  default_provider: string;
  tutor_model: string;
  author_model: string;
}

export interface AgentSettingsUpdate {
  claude_auth?: string;
  codex_auth?: string;
  /** Write-only; never returned. */
  gemini_api_key?: string;
  default_provider?: string;
  tutor_model?: string;
  author_model?: string;
}

export interface AgentProvidersResponse {
  providers: AgentProviderInfo[];
  settings: AgentSettings;
}

export type AgentEventKind = "user" | "text" | "tool" | "status" | "error" | "done";

export interface AgentEvent {
  seq: number;
  ts: number;
  kind: AgentEventKind;
  text?: string;
  tool?: string;
  detail?: string;
  delta?: boolean;
}

export interface AgentUsage {
  input_tokens: number;
  output_tokens: number;
  cached_tokens: number;
  cost_usd: number;
}

export interface AgentSession {
  id: string;
  course_id: string;
  kind: AgentKind;
  provider: AgentProviderId;
  provider_label: string;
  model: string;
  effort: string;
  title: string;
  created_ms: number;
  updated_ms: number;
  turn_count: number;
  max_turns: number;
  running: boolean;
  last_error: string;
  usage: AgentUsage;
  has_draft: boolean;
  next_seq: number;
  events?: AgentEvent[];
}

export interface AgentTurnContext {
  chapter_id?: string;
  step_id?: string;
  step_title?: string;
  selection?: string;
}

export interface AgentChange {
  path: string;
  status: "added" | "modified" | "deleted";
}

export interface AgentChangesResponse {
  running: boolean;
  has_draft: boolean;
  changes: AgentChange[];
}

export interface AgentDiffResponse {
  path: string;
  before: string | null;
  after: string | null;
}

export interface AgentAcceptResponse {
  applied: number;
  /** How many of the applied files were plugin files (Edit sessions can build plugins). */
  plugins_applied?: number;
  checkpoint_ms: number;
  git_committed: boolean;
}

export interface AgentCheckpoint {
  id: string;
  created_ms: number;
  message: string;
  files: number;
}

export interface AgentCheckpointsResponse {
  storage: "files" | "git";
  has_git: boolean;
  checkpoints: AgentCheckpoint[];
}

// ---------------------------------------------------------------- Authoring (kits, styles, board, comments)

export interface CourseKit {
  id: string;
  name: string;
  description: string;
  language: string;
  plugins: string[];
}

export interface WritingStyleOption {
  id: string;
  name: string;
  description: string;
}

export interface WritingStyle {
  mode: "verbatim-uncompressed" | "plugin-override" | string;
  plugin_id: string;
  plugin_name: string;
  instructions?: string;
}

export interface WritingStylesResponse {
  options: WritingStyleOption[];
  current?: WritingStyle;
}

export type ChapterReviewStatus = "not_started" | "needs_review" | "changes_requested" | "approved";

export interface BoardChapter {
  id: string;
  number: number;
  title: string;
  step_count: number;
  exercise_count: number;
  open_comments: number;
  status: ChapterReviewStatus;
}

export interface CourseBoardResponse {
  chapters: BoardChapter[];
  style: WritingStyle;
  /** Ingested book this course is built from ("" if none). */
  book_id: string;
}

export interface ReviewComment {
  id: string;
  chapter_id: string;
  step_id: string;
  quote: string;
  body: string;
  status: "open" | "resolved";
  resolution: string;
  created_ms: number;
}

export interface CreateCourseRequest {
  course_id: string;
  title: string;
  kit_id: string;
  book_id?: string;
  style_plugin?: string;
}

export interface ActivityDay {
  /** Local calendar day, YYYY-MM-DD. */
  day: string;
  seconds: number;
  steps: number;
  checks: number;
  runs: number;
}

export interface CourseActivity {
  course_id: string;
  seconds: number;
  steps_done: number;
  /** 0 when the course has no progress yet (lessons are not parsed). */
  steps_total: number;
  last_active: string | null;
}

export interface ActivityResponse {
  today: string;
  days: ActivityDay[];
  courses: CourseActivity[];
}

/** Import result: the course plus the plugins it carried that were installed now. */
export interface ImportCourseResponse extends CourseSummary {
  /** Carried plugins installed into this app by the import. */
  installed_plugins: string[];
  /** Plugins the course needs that are neither installed nor carried. */
  missing_plugins: string[];
}

/** POST /courses/{id}/update: the course after the update. */
export interface UpdateCourseResponse extends ImportCourseResponse {
  /** False when the course was already up to date. */
  updated: boolean;
}

/** One way to install a dependency on this platform. */
export type DependencyOption =
  | { type: "archive"; version: string; host: string; url: string; source: string; size: number }
  | { type: "manual"; url: string; label: string };

/** A dependency a course needs (declared by the course or one of its plugins). */
export interface DependencyItem {
  id: string;
  label: string;
  description: string;
  min_version: string;
  optional: boolean;
  /** "course" and/or plugin ids. */
  needed_by: string[];
  status: "ready" | "missing" | "too_old" | "unavailable" | "unknown";
  version: string;
  /** "managed" (installed by B2Course), "system", or "". */
  where: string;
  detail: string;
  installed: { version: string } | null;
  options: DependencyOption[];
  /** Parts of this dependency's declarations that were ignored. */
  warnings: DependencyWarning[];
}

/** Something in a `requires` declaration the app ignored. */
export interface DependencyWarning {
  text: string;
  /** "course" or the declaring plugin id ("" for host notes). */
  by: string;
  /** True when a newer B2Course might support it (also recorded as a reported limitation). */
  unsupported: boolean;
}

export interface CourseDependenciesResponse {
  course_id: string;
  platform: string;
  ready: boolean;
  items: DependencyItem[];
  /** Declarations that were dropped entirely (for example an invalid id). */
  warnings: DependencyWarning[];
}

export interface DependencyInstallRequest {
  course_id: string;
  id: string;
  type?: "archive" | "plugin";
}

export interface DependencyInstallResponse {
  /** Set for downloads; poll getDependencyJob. */
  job_id?: number;
  /** Set for plugin installers, which finish in the request. */
  ok?: boolean;
  message?: string;
}

export interface DependencyJob {
  job_id: number;
  id: string;
  state: "running" | "done" | "failed";
  phase: "starting" | "download" | "verify" | "extract" | "finish";
  received: number;
  total: number;
  message: string;
}

export interface InstalledDependenciesResponse {
  platform: string;
  installed: { id: string; version: string; size: number }[];
  python: { version: string; managed: boolean; command: string[] } | null;
}

/** One row of a course's setup: what happens, or happened, for one thing the course needs. */
export interface SetupStep {
  /** os_component: an OS part (Apple's Command Line Tools); tool: a catalog download; manual: software
   * the learner installs; command: a course setup command; prepare: the runner plugin's preparation. */
  kind: "os_component" | "tool" | "manual" | "command" | "prepare";
  id: string;
  label: string;
  optional: boolean;
  state: "pending" | "running" | "done" | "failed" | "skipped" | "waiting";
  /** Tools while running: "download", "verify", "extract", "finish". */
  phase: string;
  received: number;
  /** Tools: download size in bytes. */
  total: number;
  /** Manual software: its download page. */
  url: string;
  /** Commands: the command line. */
  command: string;
  message: string;
}

/** What setting up a course would do, without doing it. */
export interface CourseSetupPlan {
  course_id: string;
  /** A setup job already running for this course. */
  job_id: number | null;
  ready: boolean;
  /** Bytes to download. */
  total: number;
  steps: SetupStep[];
  /** Parts of the course's or plugins' declarations that were ignored. */
  warnings: string[];
}

export interface CourseSetupJob {
  job_id: number;
  course_id: string;
  state: "running" | "done" | "failed";
  ready: boolean;
  received: number;
  total: number;
  steps: SetupStep[];
}

/** Something B2Course met but does not support yet, reported by an agent or the host. */
export interface Limitation {
  id: string;
  status: "open" | "dismissed";
  /** "agent:plugin", "agent:author", "agent:tutor", "agent", "deps". */
  source: string;
  area: "dependencies" | "plugins" | "runner" | "lesson-format" | "authoring" | "platform" | "app" | "other";
  summary: string;
  details: string;
  workaround: string;
  context: string;
  /** Unix seconds. */
  first_seen: number;
  last_seen: number;
  count: number;
}

export interface LimitationsResponse {
  open: number;
  items: Limitation[];
}

/** The newest B2Course release compared with this build. */
export interface AppUpdateStatus {
  current: string;
  /** Newest release, "" until a check succeeded. */
  latest: string;
  available: boolean;
  /** portable: the unpacked download (updates itself); desktop: an installer put it there; source: a checkout. */
  install_kind: "portable" | "desktop" | "source";
  can_install: boolean;
  platform: string;
  release_url: string;
  /** Unix seconds of the last check (0: never). */
  checked_at: number;
  error: string;
  /** Version installed by an update and waiting for a restart ("" when none). */
  installed: string;
  /** The last install job (0: none). */
  job_id: number;
}

export interface AppUpdateJob {
  job_id: number;
  state: "running" | "done" | "failed";
  phase: "starting" | "download" | "verify" | "extract" | "finish";
  received: number;
  total: number;
  message: string;
}

export interface CourseUpdateStatus {
  course_id: string;
  state: "up_to_date" | "available" | "local_changes" | "ahead" | "diverged" | "no_upstream" | "needs_token" | "failed";
  /** Commits behind; 0 when unknown (shallow copies). */
  behind: number;
  current: string;
  latest: string;
  latest_subject: string;
  /** ISO 8601. */
  latest_date: string;
  message: string;
}

export interface CourseUpdatesResponse {
  checked_at: number;
  courses: CourseUpdateStatus[];
}

export interface UpdateCourseRequest {
  /** For private repositories; used for this request only, never stored. */
  access_token?: string;
}
