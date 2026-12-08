import type {
  ActivityResponse,
  ImportCourseResponse,
  CourseBoardResponse,
  CourseKit,
  CreateCourseRequest,
  ReviewComment,
  WritingStylesResponse,
  AgentAcceptResponse,
  AgentChangesResponse,
  AgentCheckpointsResponse,
  AgentDiffResponse,
  AgentKind,
  AgentProviderId,
  AgentProvidersResponse,
  AgentSession,
  AgentSettings,
  AgentSettingsUpdate,
  AgentTurnContext,
  AppConfigResponse,
  AppUpdateJob,
  AppUpdateStatus,
  CourseUpdatesResponse,
  UpdateCourseRequest,
  UpdateCourseResponse,
  BookIndex,
  ChapterDetailResponse,
  CleanupResultResponse,
  CourseDetailResponse,
  CourseEnvironmentStatus,
  CourseSetupJob,
  CourseSetupPlan,
  CourseDependenciesResponse,
  DependencyInstallRequest,
  DependencyInstallResponse,
  DependencyJob,
  InstalledDependenciesResponse,
  LimitationsResponse,
  CourseLedger,
  CourseListResponse,
  CourseProgressResponse,
  CourseSummary,
  CreateWorkspaceRequest,
  EnvironmentCleanupRequest,
  EnvironmentSetupResponse,
  ErrorEnvelope,
  HealthResponse,
  ImportBundleRequest,
  ImportGitRequest,
  IngestBookRequest,
  IngestedBookListResponse,
  InterviewAttemptItem,
  MkdirWorkspaceRequest,
  OkResponse,
  PipelineJob,
  PipelineJobListResponse,
  PipelineProvidersResponse,
  PluginListResponse,
  PluginRpcRequest,
  PluginRpcResponse,
  PluginStateResponse,
  RenameWorkspaceRequest,
  RunnerExecutionResult,
  RunnerInvokeRequest,
  StartPipelineJobRequest,
  StepNoteItem,
  StepProgressItem,
  SubmitCheckRequest,
  SubmitCheckResponse,
  SubmitInterviewRequest,
  UnlockHintRequest,
  UnlockHintResponse,
  ValidateChapterRequest,
  ValidateChapterResponse,
  WorkspaceFileContent,
  WorkspaceFileTreeResponse,
  WorkspaceResponse,
  WriteWorkspaceFileRequest,
} from "./schema.d.ts";

export class B2CourseApiError extends Error {
  readonly status: number;
  readonly code: string;
  readonly details?: string;

  constructor(status: number, code: string, message: string, details?: string) {
    super(message);
    this.status = status;
    this.code = code;
    this.details = details;
  }
}

export class B2CourseClient {
  readonly baseUrl: string;

  constructor(baseUrl = "") {
    this.baseUrl = baseUrl ? baseUrl.replace(/\/+$/, "") : "";
  }

  private async request<T>(path: string, init?: RequestInit): Promise<T> {
    const res = await fetch(`${this.baseUrl}${path}`, {
      ...init,
      headers: {
        "Content-Type": "application/json",
        ...(init?.headers ?? {}),
      },
    });
    if (!res.ok) {
      let body: Partial<ErrorEnvelope> = {};
      try {
        body = (await res.json()) as Partial<ErrorEnvelope>;
      } catch {
        // non-JSON error
      }
      throw new B2CourseApiError(
        res.status,
        body.error?.code ?? "HTTP_ERROR",
        body.error?.message ?? `Request failed with status ${res.status}`,
        body.error?.details
      );
    }
    return (await res.json()) as T;
  }

  getHealth(): Promise<HealthResponse> {
    return this.request("/api/v1/health");
  }

  getConfig(): Promise<AppConfigResponse> {
    return this.request("/api/v1/config");
  }

  listCourses(): Promise<CourseListResponse> {
    return this.request("/api/v1/courses");
  }

  getCourse(courseId: string): Promise<CourseDetailResponse> {
    return this.request(`/api/v1/courses/${encodeURIComponent(courseId)}`);
  }

  getChapter(courseId: string, chapterId: string): Promise<ChapterDetailResponse> {
    return this.request(
      `/api/v1/courses/${encodeURIComponent(courseId)}/chapters/${encodeURIComponent(chapterId)}`
    );
  }

  getCourseLedger(courseId: string): Promise<CourseLedger> {
    return this.request(`/api/v1/courses/${encodeURIComponent(courseId)}/ledger`);
  }

  importCourseGit(body: ImportGitRequest): Promise<ImportCourseResponse> {
    return this.request("/api/v1/courses/import/git", {
      method: "POST",
      body: JSON.stringify(body),
    });
  }

  importCourseBundle(body: ImportBundleRequest): Promise<ImportCourseResponse> {
    return this.request("/api/v1/courses/import/bundle", {
      method: "POST",
      body: JSON.stringify(body),
    });
  }

  async importCourseBundleFile(file: Blob): Promise<ImportCourseResponse> {
    const res = await fetch(`${this.baseUrl}/api/v1/courses/import/bundle`, {
      method: "POST",
      headers: { "Content-Type": "application/octet-stream" },
      body: file,
    });
    if (!res.ok) {
      let body: Partial<ErrorEnvelope> = {};
      try {
        body = (await res.json()) as Partial<ErrorEnvelope>;
      } catch {
        // non-JSON error
      }
      throw new B2CourseApiError(
        res.status,
        body.error?.code ?? "HTTP_ERROR",
        body.error?.message ?? `Bundle upload failed with status ${res.status}`,
        body.error?.details
      );
    }
    return (await res.json()) as ImportCourseResponse;
  }

  getCourseExportUrl(courseId: string): string {
    return `${this.baseUrl}/api/v1/courses/${encodeURIComponent(courseId)}/export`;
  }

  deleteCourse(courseId: string): Promise<CleanupResultResponse> {
    return this.request(`/api/v1/courses/${encodeURIComponent(courseId)}`, {
      method: "DELETE",
    });
  }

  getCourseEnvironment(courseId: string): Promise<CourseEnvironmentStatus> {
    return this.request(`/api/v1/courses/${encodeURIComponent(courseId)}/environment`);
  }

  setupCourseEnvironment(courseId: string): Promise<EnvironmentSetupResponse> {
    return this.request(`/api/v1/courses/${encodeURIComponent(courseId)}/environment/setup`, {
      method: "POST",
    });
  }

  cleanupCourseEnvironment(
    courseId: string,
    body: EnvironmentCleanupRequest = {}
  ): Promise<CleanupResultResponse> {
    return this.request(`/api/v1/courses/${encodeURIComponent(courseId)}/environment/cleanup`, {
      method: "POST",
      body: JSON.stringify(body),
    });
  }

  /** What setting up the course would do (or is doing: see job_id). */
  getCourseSetup(courseId: string): Promise<CourseSetupPlan> {
    return this.request(`/api/v1/courses/${encodeURIComponent(courseId)}/setup`);
  }

  /** Sets up everything the course needs in one background job. */
  startCourseSetup(courseId: string): Promise<{ job_id: number }> {
    return this.request(`/api/v1/courses/${encodeURIComponent(courseId)}/setup`, { method: "POST" });
  }

  getSetupJob(jobId: number): Promise<CourseSetupJob> {
    return this.request(`/api/v1/setup/jobs/${jobId}`);
  }

  getCourseDependencies(courseId: string): Promise<CourseDependenciesResponse> {
    return this.request(`/api/v1/courses/${encodeURIComponent(courseId)}/deps`);
  }

  listDependencies(): Promise<InstalledDependenciesResponse> {
    return this.request("/api/v1/deps");
  }

  installDependency(body: DependencyInstallRequest): Promise<DependencyInstallResponse> {
    return this.request("/api/v1/deps/install", {
      method: "POST",
      body: JSON.stringify(body),
    });
  }

  getDependencyJob(jobId: number): Promise<DependencyJob> {
    return this.request(`/api/v1/deps/jobs/${jobId}`);
  }

  removeDependency(id: string): Promise<{ ok: boolean; removed: boolean }> {
    return this.request(`/api/v1/deps/${encodeURIComponent(id)}`, { method: "DELETE" });
  }

  listLimitations(includeDismissed = false): Promise<LimitationsResponse> {
    return this.request(`/api/v1/limitations${includeDismissed ? "?all=1" : ""}`);
  }

  dismissLimitation(id: string): Promise<{ ok: boolean }> {
    return this.request(`/api/v1/limitations/${encodeURIComponent(id)}/dismiss`, { method: "POST" });
  }

  ensureWorkspace(body: CreateWorkspaceRequest): Promise<WorkspaceResponse> {
    return this.request("/api/v1/workspaces", {
      method: "POST",
      body: JSON.stringify(body),
    });
  }

  listWorkspaceFiles(workspaceId: string): Promise<WorkspaceFileTreeResponse> {
    return this.request(`/api/v1/workspaces/${encodeURIComponent(workspaceId)}/files`);
  }

  readWorkspaceFile(workspaceId: string, path: string): Promise<WorkspaceFileContent> {
    return this.request(
      `/api/v1/workspaces/${encodeURIComponent(workspaceId)}/file?path=${encodeURIComponent(path)}`
    );
  }

  writeWorkspaceFile(
    workspaceId: string,
    body: WriteWorkspaceFileRequest
  ): Promise<WorkspaceFileContent> {
    return this.request(`/api/v1/workspaces/${encodeURIComponent(workspaceId)}/file`, {
      method: "PUT",
      body: JSON.stringify(body),
    });
  }

  deleteWorkspaceFile(workspaceId: string, path: string): Promise<OkResponse> {
    return this.request(
      `/api/v1/workspaces/${encodeURIComponent(workspaceId)}/file?path=${encodeURIComponent(path)}`,
      { method: "DELETE" }
    );
  }

  mkdirWorkspace(workspaceId: string, body: MkdirWorkspaceRequest): Promise<OkResponse> {
    return this.request(`/api/v1/workspaces/${encodeURIComponent(workspaceId)}/mkdir`, {
      method: "POST",
      body: JSON.stringify(body),
    });
  }

  renameWorkspaceEntry(workspaceId: string, body: RenameWorkspaceRequest): Promise<OkResponse> {
    return this.request(`/api/v1/workspaces/${encodeURIComponent(workspaceId)}/rename`, {
      method: "POST",
      body: JSON.stringify(body),
    });
  }

  /** Asks the course runner plugin to turn a lesson snippet into runnable playground files. */
  loadSnippet(
    workspaceId: string,
    body: { code: string; language?: string }
  ): Promise<{ files: WorkspaceFileContent[]; open: string }> {
    return this.request(`/api/v1/workspaces/${encodeURIComponent(workspaceId)}/snippet`, {
      method: "POST",
      body: JSON.stringify(body),
    });
  }

  resetWorkspace(workspaceId: string): Promise<WorkspaceResponse> {
    return this.request(`/api/v1/workspaces/${encodeURIComponent(workspaceId)}/reset`, {
      method: "POST",
    });
  }

  subscribeWorkspaceEvents(workspaceId: string): EventSource {
    return new EventSource(
      `${this.baseUrl}/api/v1/workspaces/${encodeURIComponent(workspaceId)}/events`
    );
  }

  runWorkspace(workspaceId: string, body?: RunnerInvokeRequest): Promise<RunnerExecutionResult> {
    return this.request(`/api/v1/workspaces/${encodeURIComponent(workspaceId)}/run`, {
      method: "POST",
      body: JSON.stringify(body ?? {}),
    });
  }

  testWorkspace(workspaceId: string, body?: RunnerInvokeRequest): Promise<RunnerExecutionResult> {
    return this.request(`/api/v1/workspaces/${encodeURIComponent(workspaceId)}/test`, {
      method: "POST",
      body: JSON.stringify(body ?? {}),
    });
  }

  getCourseProgress(courseId: string): Promise<CourseProgressResponse> {
    return this.request(`/api/v1/progress/${encodeURIComponent(courseId)}`);
  }

  updateStepProgress(
    courseId: string,
    stepId: string,
    completed: boolean
  ): Promise<StepProgressItem> {
    return this.request(
      `/api/v1/progress/${encodeURIComponent(courseId)}/steps/${encodeURIComponent(stepId)}`,
      {
        method: "PUT",
        body: JSON.stringify({ completed }),
      }
    );
  }

  submitCheckAttempt(
    courseId: string,
    checkId: string,
    body: SubmitCheckRequest
  ): Promise<SubmitCheckResponse> {
    return this.request(
      `/api/v1/progress/${encodeURIComponent(courseId)}/checks/${encodeURIComponent(checkId)}`,
      {
        method: "POST",
        body: JSON.stringify(body),
      }
    );
  }

  unlockExerciseHint(
    courseId: string,
    exerciseId: string,
    body: UnlockHintRequest
  ): Promise<UnlockHintResponse> {
    return this.request(
      `/api/v1/progress/${encodeURIComponent(courseId)}/exercises/${encodeURIComponent(exerciseId)}/hint`,
      {
        method: "POST",
        body: JSON.stringify(body),
      }
    );
  }

  submitInterviewAttempt(
    courseId: string,
    drillId: string,
    body: SubmitInterviewRequest
  ): Promise<InterviewAttemptItem> {
    return this.request(
      `/api/v1/progress/${encodeURIComponent(courseId)}/interviews/${encodeURIComponent(drillId)}`,
      {
        method: "POST",
        body: JSON.stringify(body),
      }
    );
  }

  saveStepNote(courseId: string, stepId: string, content: string): Promise<StepNoteItem> {
    return this.request(
      `/api/v1/progress/${encodeURIComponent(courseId)}/notes/${encodeURIComponent(stepId)}`,
      {
        method: "PUT",
        body: JSON.stringify({ content }),
      }
    );
  }

  listPlugins(): Promise<PluginListResponse> {
    return this.request("/api/v1/plugins");
  }

  callPluginRpc(pluginId: string, body: PluginRpcRequest): Promise<PluginRpcResponse> {
    return this.request(`/api/v1/plugins/${encodeURIComponent(pluginId)}/rpc`, {
      method: "POST",
      body: JSON.stringify(body),
    });
  }

  getPluginState<T = unknown>(pluginId: string, key: string): Promise<PluginStateResponse<T>> {
    return this.request(
      `/api/v1/plugins/${encodeURIComponent(pluginId)}/state/${encodeURIComponent(key)}`
    );
  }

  putPluginState<T = unknown>(
    pluginId: string,
    key: string,
    value: T
  ): Promise<PluginStateResponse<T>> {
    return this.request(
      `/api/v1/plugins/${encodeURIComponent(pluginId)}/state/${encodeURIComponent(key)}`,
      {
        method: "PUT",
        body: JSON.stringify({ value }),
      }
    );
  }

  listPipelineProviders(): Promise<PipelineProvidersResponse> {
    return this.request("/api/v1/pipeline/providers");
  }

  validateCourseChapter(body: ValidateChapterRequest): Promise<ValidateChapterResponse> {
    return this.request("/api/v1/pipeline/validate", {
      method: "POST",
      body: JSON.stringify(body),
    });
  }

  listIngestedBooks(): Promise<IngestedBookListResponse> {
    return this.request("/api/v1/pipeline/books");
  }

  ingestBook(body: IngestBookRequest): Promise<BookIndex> {
    return this.request("/api/v1/pipeline/ingest", {
      method: "POST",
      body: JSON.stringify(body),
    });
  }

  getBookIndex(bookId: string): Promise<BookIndex> {
    return this.request(`/api/v1/pipeline/books/${encodeURIComponent(bookId)}`);
  }

  listPipelineJobs(): Promise<PipelineJobListResponse> {
    return this.request("/api/v1/pipeline/jobs");
  }

  startPipelineJob(body: StartPipelineJobRequest): Promise<PipelineJob> {
    return this.request("/api/v1/pipeline/jobs", {
      method: "POST",
      body: JSON.stringify(body),
    });
  }

  getPipelineJob(jobId: string): Promise<PipelineJob> {
    return this.request(`/api/v1/pipeline/jobs/${encodeURIComponent(jobId)}`);
  }

  cancelPipelineJob(jobId: string): Promise<PipelineJob> {
    return this.request(`/api/v1/pipeline/jobs/${encodeURIComponent(jobId)}/cancel`, {
      method: "POST",
    });
  }

  subscribePipelineJobEvents(jobId: string): EventSource {
    return new EventSource(
      `${this.baseUrl}/api/v1/pipeline/jobs/${encodeURIComponent(jobId)}/events`
    );
  }

  // ---------------------------------------------------------------- Agents

  getAgentProviders(refresh = false): Promise<AgentProvidersResponse> {
    return this.request(`/api/v1/agents/providers${refresh ? "?refresh=1" : ""}`);
  }

  updateAgentSettings(body: AgentSettingsUpdate): Promise<AgentSettings> {
    return this.request("/api/v1/agents/settings", { method: "PUT", body: JSON.stringify(body) });
  }

  listAgentSessions(courseId?: string, kind?: AgentKind): Promise<{ sessions: AgentSession[] }> {
    const q = new URLSearchParams();
    if (courseId) q.set("course_id", courseId);
    if (kind) q.set("kind", kind);
    const qs = q.toString();
    return this.request(`/api/v1/agents/sessions${qs ? `?${qs}` : ""}`);
  }

  openAgentSession(body: {
    course_id: string;
    kind: AgentKind;
    provider: AgentProviderId;
    model?: string;
    effort?: string;
    new?: boolean;
  }): Promise<AgentSession> {
    return this.request("/api/v1/agents/sessions", { method: "POST", body: JSON.stringify(body) });
  }

  getAgentSession(id: string, since = 0): Promise<AgentSession> {
    return this.request(`/api/v1/agents/sessions/${encodeURIComponent(id)}?since=${since}`);
  }

  deleteAgentSession(id: string): Promise<{ ok: boolean }> {
    return this.request(`/api/v1/agents/sessions/${encodeURIComponent(id)}`, { method: "DELETE" });
  }

  sendAgentMessage(id: string, text: string, context?: AgentTurnContext): Promise<AgentSession> {
    return this.request(`/api/v1/agents/sessions/${encodeURIComponent(id)}/messages`, {
      method: "POST",
      body: JSON.stringify({ text, context }),
    });
  }

  cancelAgentTurn(id: string): Promise<{ ok: boolean }> {
    return this.request(`/api/v1/agents/sessions/${encodeURIComponent(id)}/cancel`, { method: "POST" });
  }

  subscribeAgentSession(id: string, since: number): EventSource {
    return new EventSource(
      `${this.baseUrl}/api/v1/agents/sessions/${encodeURIComponent(id)}/stream?since=${since}`
    );
  }

  getAgentChanges(id: string): Promise<AgentChangesResponse> {
    return this.request(`/api/v1/agents/sessions/${encodeURIComponent(id)}/changes`);
  }

  getAgentDiff(id: string, path: string): Promise<AgentDiffResponse> {
    return this.request(
      `/api/v1/agents/sessions/${encodeURIComponent(id)}/diff?path=${encodeURIComponent(path)}`
    );
  }

  acceptAgentChanges(id: string, paths?: string[], message?: string): Promise<AgentAcceptResponse> {
    return this.request(`/api/v1/agents/sessions/${encodeURIComponent(id)}/accept`, {
      method: "POST",
      body: JSON.stringify({ paths: paths ?? [], message }),
    });
  }

  discardAgentChanges(id: string): Promise<{ ok: boolean }> {
    return this.request(`/api/v1/agents/sessions/${encodeURIComponent(id)}/discard`, { method: "POST" });
  }

  getAgentCheckpoints(courseId: string): Promise<AgentCheckpointsResponse> {
    return this.request(`/api/v1/agents/courses/${encodeURIComponent(courseId)}/checkpoints`);
  }

  undoLastAgentChange(courseId: string): Promise<{ restored: number }> {
    return this.request(`/api/v1/agents/courses/${encodeURIComponent(courseId)}/undo`, { method: "POST" });
  }

  enableCourseGit(courseId: string): Promise<{ ok: boolean; committed: boolean }> {
    return this.request(`/api/v1/agents/courses/${encodeURIComponent(courseId)}/git-init`, { method: "POST" });
  }

  // ---------------------------------------------------------------- Authoring

  listKits(): Promise<{ kits: CourseKit[] }> {
    return this.request("/api/v1/authoring/kits");
  }

  listWritingStyles(): Promise<WritingStylesResponse> {
    return this.request("/api/v1/authoring/styles");
  }

  getCourseStyle(courseId: string): Promise<WritingStylesResponse> {
    return this.request(`/api/v1/authoring/courses/${encodeURIComponent(courseId)}/style`);
  }

  setCourseStyle(courseId: string, pluginId: string): Promise<WritingStylesResponse> {
    return this.request(`/api/v1/authoring/courses/${encodeURIComponent(courseId)}/style`, {
      method: "PUT",
      body: JSON.stringify({ plugin_id: pluginId }),
    });
  }

  createCourse(body: CreateCourseRequest): Promise<{ ok: boolean }> {
    return this.request("/api/v1/authoring/courses", { method: "POST", body: JSON.stringify(body) });
  }

  getCourseBoard(courseId: string): Promise<CourseBoardResponse> {
    return this.request(`/api/v1/authoring/courses/${encodeURIComponent(courseId)}/board`);
  }

  listReviewComments(courseId: string, chapterId?: string): Promise<{ comments: ReviewComment[] }> {
    const q = chapterId ? `?chapter_id=${encodeURIComponent(chapterId)}` : "";
    return this.request(`/api/v1/authoring/courses/${encodeURIComponent(courseId)}/comments${q}`);
  }

  addReviewComment(
    courseId: string,
    body: { chapter_id: string; step_id?: string; quote?: string; body: string }
  ): Promise<ReviewComment> {
    return this.request(`/api/v1/authoring/courses/${encodeURIComponent(courseId)}/comments`, {
      method: "POST",
      body: JSON.stringify(body),
    });
  }

  setReviewCommentStatus(courseId: string, commentId: string, resolved: boolean): Promise<{ ok: boolean }> {
    return this.request(
      `/api/v1/authoring/courses/${encodeURIComponent(courseId)}/comments/${encodeURIComponent(commentId)}/${resolved ? "resolve" : "reopen"}`,
      { method: "POST", body: "{}" }
    );
  }

  deleteReviewComment(courseId: string, commentId: string): Promise<{ ok: boolean }> {
    return this.request(
      `/api/v1/authoring/courses/${encodeURIComponent(courseId)}/comments/${encodeURIComponent(commentId)}`,
      { method: "DELETE" }
    );
  }

  approveChapter(courseId: string, chapterId: string, approved: boolean): Promise<{ ok: boolean }> {
    return this.request(
      `/api/v1/authoring/courses/${encodeURIComponent(courseId)}/chapters/${encodeURIComponent(chapterId)}/approve`,
      { method: "POST", body: JSON.stringify({ approved }) }
    );
  }

  getActivity(): Promise<ActivityResponse> {
    return this.request("/api/v1/activity");
  }

  /** Adds active study time (seconds, capped server-side) to today's total for a course. */
  sendStudyHeartbeat(courseId: string, seconds: number): Promise<{ ok: boolean }> {
    return this.request("/api/v1/activity/heartbeat", {
      method: "POST",
      body: JSON.stringify({ course_id: courseId, seconds }),
    });
  }

  /** The newest release vs this build (checked at most every 6 hours unless `refresh`). */
  getAppUpdate(refresh = false): Promise<AppUpdateStatus> {
    return this.request(`/api/v1/updates/app${refresh ? "?refresh=1" : ""}`);
  }

  /** Portable copies: downloads and installs the newest release in the background. */
  installAppUpdate(): Promise<{ job_id: number }> {
    return this.request("/api/v1/updates/app/install", { method: "POST", body: "{}" });
  }

  getAppUpdateJob(jobId: number): Promise<AppUpdateJob> {
    return this.request(`/api/v1/updates/app/jobs/${jobId}`);
  }

  /** Restarts into the installed update on the same address; poll getHealth for the new version. */
  restartApp(): Promise<{ ok: boolean }> {
    return this.request("/api/v1/updates/app/restart", { method: "POST", body: "{}" });
  }

  /** Every course cloned from Git: up to date, or what's new (cached 6 hours unless `refresh`). */
  getCourseUpdates(refresh = false): Promise<CourseUpdatesResponse> {
    return this.request(`/api/v1/updates/courses${refresh ? "?refresh=1" : ""}`);
  }

  /** Moves a Git course to the newest commit of its branch. */
  updateCourse(courseId: string, body: UpdateCourseRequest = {}): Promise<UpdateCourseResponse> {
    return this.request(`/api/v1/courses/${encodeURIComponent(courseId)}/update`, {
      method: "POST",
      body: JSON.stringify(body),
    });
  }
}
