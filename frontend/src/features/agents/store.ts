import { defineStore } from "pinia";
import { computed, ref, watch } from "vue";
import type {
  AgentChange,
  AgentEvent,
  AgentKind,
  AgentProviderId,
  AgentProviderInfo,
  AgentSession,
  AgentSettings,
  AgentTurnContext,
  ReviewComment,
} from "@b2course/api-client";
import { createApiClient } from "@/shared/api";
import { useSettingsStore } from "@/features/settings/store";
import { useCoursesStore } from "@/features/courses/store";
import { useToastStore } from "@/shared/toast";

const PREFS_KEY = "b2course.agentPrefs";

interface AgentPrefs {
  provider?: AgentProviderId;
  /** model per `${provider}:${kind}` */
  models?: Record<string, string>;
  /** reasoning effort per `${provider}:${kind}` */
  efforts?: Record<string, string>;
}

function loadPrefs(): AgentPrefs {
  try {
    return JSON.parse(localStorage.getItem(PREFS_KEY) || "{}") as AgentPrefs;
  } catch {
    return {};
  }
}

/**
 * The in-app agent: a study companion ("tutor") and a course editor ("author"), both backed by the
 * user's own signed-in agent CLI. One conversation per course + kind is reused to save tokens.
 */
export const useAgentStore = defineStore("agents", () => {
  const settingsStore = useSettingsStore();
  const courses = useCoursesStore();
  const toast = useToastStore();
  const client = () => createApiClient(settingsStore.state.apiBase);

  const open = ref(false);
  const mode = ref<AgentKind>("tutor");
  const view = ref<"chat" | "setup" | "review">("chat");

  const providers = ref<AgentProviderInfo[]>([]);
  const agentSettings = ref<AgentSettings | null>(null);
  const loadingProviders = ref(false);
  const prefs = ref<AgentPrefs>(loadPrefs());
  watch(prefs, (p) => localStorage.setItem(PREFS_KEY, JSON.stringify(p)), { deep: true });

  /** Active session per `${courseId}:${kind}`. */
  const sessions = ref<Record<string, AgentSession>>({});
  const events = ref<Record<string, AgentEvent[]>>({});
  const sending = ref(false);
  const attachment = ref<{ selection: string } | null>(null);
  const draftText = ref("");

  const changes = ref<AgentChange[]>([]);
  const loadingChanges = ref(false);

  /** Bumped when accepted changes touched plugins/ so views can reload plugins and course kinds. */
  const pluginsChanged = ref(0);

  /** Open review notes for the current chapter (anchored comments the agent can resolve). */
  const notes = ref<ReviewComment[]>([]);

  let source: EventSource | null = null;
  let sourceSessionId = "";

  const readyProviders = computed(() => providers.value.filter((p) => p.ready));
  const provider = computed<AgentProviderInfo | null>(() => {
    const want = prefs.value.provider || agentSettings.value?.default_provider;
    return (
      providers.value.find((p) => p.id === want && p.ready) ??
      readyProviders.value.find((p) => !p.experimental) ??
      readyProviders.value[0] ??
      null
    );
  });
  // Saved choices that the CLI no longer offers fall back to the CLI default.
  const modelFor = (kind: AgentKind) => {
    const p = provider.value;
    const m = p ? prefs.value.models?.[`${p.id}:${kind}`] ?? "" : "";
    return p && p.models.some((x) => x.id === m) ? m : "";
  };
  const effortFor = (kind: AgentKind) => {
    const p = provider.value;
    const e = p ? prefs.value.efforts?.[`${p.id}:${kind}`] ?? "" : "";
    return p && p.efforts.includes(e) ? e : "";
  };

  /** Plugin sessions edit plugins/ (not a course); the backend uses this target id for them. */
  const PLUGINS_TARGET = "_plugins";
  const courseId = computed(() => courses.currentCourseId);
  const targetFor = (kind: AgentKind) => (kind === "plugin" ? PLUGINS_TARGET : courseId.value);
  const key = computed(() => `${targetFor(mode.value)}:${mode.value}`);
  /** Modes whose turns produce a reviewable draft. */
  const editsDraft = computed(() => mode.value === "author" || mode.value === "plugin");
  const session = computed<AgentSession | null>(() => sessions.value[key.value] ?? null);
  const sessionEvents = computed<AgentEvent[]>(() =>
    session.value ? events.value[session.value.id] ?? [] : []
  );
  const running = computed(() => !!session.value?.running);

  async function loadProviders(refresh = false) {
    loadingProviders.value = true;
    try {
      const res = await client().getAgentProviders(refresh);
      providers.value = res.providers;
      agentSettings.value = res.settings;
    } catch (err) {
      toast.show(`Couldn't check agents: ${(err as Error).message}`, "err");
    } finally {
      loadingProviders.value = false;
    }
  }

  function setProvider(id: AgentProviderId) {
    prefs.value = { ...prefs.value, provider: id };
  }

  function setEffort(kind: AgentKind, effort: string) {
    if (!provider.value) return;
    prefs.value = {
      ...prefs.value,
      efforts: { ...(prefs.value.efforts ?? {}), [`${provider.value.id}:${kind}`]: effort },
    };
  }

  function setModel(kind: AgentKind, model: string) {
    if (!provider.value) return;
    prefs.value = {
      ...prefs.value,
      models: { ...(prefs.value.models ?? {}), [`${provider.value.id}:${kind}`]: model },
    };
  }

  async function saveSettings(update: Parameters<ReturnType<typeof client>["updateAgentSettings"]>[0]) {
    agentSettings.value = await client().updateAgentSettings(update);
    await loadProviders(true);
  }

  function storeSession(s: AgentSession, replaceEvents: boolean) {
    sessions.value = { ...sessions.value, [`${s.course_id}:${s.kind}`]: { ...s, events: undefined } };
    if (s.events) {
      const prev = replaceEvents ? [] : events.value[s.id] ?? [];
      events.value = { ...events.value, [s.id]: mergeEvents(prev, s.events) };
    }
  }

  function mergeEvents(prev: AgentEvent[], incoming: AgentEvent[]): AgentEvent[] {
    const bySeq = new Map(prev.map((e) => [e.seq, e]));
    for (const e of incoming) bySeq.set(e.seq, e);
    return [...bySeq.values()].sort((a, b) => a.seq - b.seq);
  }

  /** Loads the most recent conversation for this course + mode (does not create one). */
  async function restore() {
    if (!targetFor(mode.value)) return;
    try {
      if (!providers.value.length) await loadProviders();
      const res = await client().listAgentSessions(targetFor(mode.value), mode.value);
      // Show the conversation that belongs to the agent currently selected.
      const latest = provider.value
        ? res.sessions.find((s) => s.provider === provider.value!.id)
        : res.sessions[0];
      if (!latest) {
        const { [key.value]: _drop, ...rest } = sessions.value;
        sessions.value = rest;
        changes.value = [];
      }
      if (latest) {
        const full = await client().getAgentSession(latest.id);
        storeSession(full, true);
        if (full.running) follow(full.id);
        if (editsDraft.value) void refreshChanges();
      }
    } catch {
      /* offline or no sessions yet */
    }
  }

  async function ensureSession(forceNew = false): Promise<AgentSession | null> {
    if (mode.value !== "plugin" && !courseId.value) {
      toast.show("Open a course first", "warn");
      return null;
    }
    const p = provider.value;
    if (!p) {
      view.value = "setup";
      return null;
    }
    const existing = session.value;
    if (
      !forceNew &&
      existing &&
      existing.provider === p.id &&
      existing.turn_count < existing.max_turns &&
      existing.model === modelFor(mode.value) &&
      existing.effort === effortFor(mode.value)
    ) {
      return existing;
    }
    const s = await client().openAgentSession({
      course_id: targetFor(mode.value),
      kind: mode.value,
      provider: p.id,
      model: modelFor(mode.value),
      effort: effortFor(mode.value),
      new: forceNew,
    });
    const full = await client().getAgentSession(s.id);
    storeSession(full, true);
    return full;
  }

  async function newConversation() {
    if (running.value) return;
    await ensureSession(true);
    changes.value = [];
  }

  function currentContext(): AgentTurnContext {
    const step = courses.steps[courses.currentStepIdx];
    return {
      chapter_id: courses.currentChapterId || undefined,
      step_id: step?.id,
      step_title: step?.title,
      selection: attachment.value?.selection,
    };
  }

  async function send(text: string, extraContext?: Partial<AgentTurnContext>) {
    const body = text.trim();
    if (!body || sending.value) return;
    sending.value = true;
    try {
      const s = await ensureSession();
      if (!s) return;
      const ctx = { ...currentContext(), ...(extraContext ?? {}) };
      const since = s.next_seq - 1;
      await client().sendAgentMessage(s.id, body, ctx);
      // Show the user's message right away, then stream the rest.
      const fresh = await client().getAgentSession(s.id, since);
      storeSession(fresh, false);
      attachment.value = null;
      draftText.value = "";
      follow(s.id, fresh.events?.at(-1)?.seq ?? since);
    } catch (err) {
      toast.show((err as Error).message, "err", 4000);
    } finally {
      sending.value = false;
    }
  }

  function follow(sessionId: string, since?: number) {
    stopFollowing();
    const s = Object.values(sessions.value).find((x) => x.id === sessionId);
    const from = since ?? Math.max(0, (events.value[sessionId]?.at(-1)?.seq ?? 0));
    source = client().subscribeAgentSession(sessionId, from);
    sourceSessionId = sessionId;
    source.addEventListener("agent", (ev) => {
      try {
        const e = JSON.parse((ev as MessageEvent).data) as AgentEvent;
        events.value = { ...events.value, [sessionId]: mergeEvents(events.value[sessionId] ?? [], [e]) };
      } catch {
        /* ignore malformed frame */
      }
    });
    source.addEventListener("end", () => void finish(sessionId));
    source.onerror = () => {
      // Server ends the stream after each turn; on network errors fall back to a refresh.
      void finish(sessionId);
    };
    if (s) sessions.value = { ...sessions.value, [`${s.course_id}:${s.kind}`]: { ...s, running: true } };
  }

  async function finish(sessionId: string) {
    if (sourceSessionId === sessionId) stopFollowing();
    try {
      const full = await client().getAgentSession(sessionId);
      storeSession(full, true);
      if (full.running) {
        follow(sessionId);
        return;
      }
      if (full.kind === "author" || full.kind === "plugin") {
        await refreshChanges();
        await loadNotes();
      }
    } catch {
      /* ignore */
    }
  }

  function stopFollowing() {
    source?.close();
    source = null;
    sourceSessionId = "";
  }

  async function cancel() {
    if (!session.value) return;
    await client().cancelAgentTurn(session.value.id);
  }

  async function refreshChanges() {
    const s = editsDraft.value ? session.value : null;
    if (!s) {
      changes.value = [];
      return;
    }
    loadingChanges.value = true;
    try {
      changes.value = (await client().getAgentChanges(s.id)).changes;
    } finally {
      loadingChanges.value = false;
    }
  }

  async function accept(paths?: string[]) {
    const s = editsDraft.value ? session.value : null;
    if (!s) return;
    const summary = s.title ? `Agent: ${s.title}` : "Accept agent changes";
    const res = await client().acceptAgentChanges(s.id, paths, summary);
    toast.show(res.git_committed ? "Saved · committed" : "Saved", "ok", 1600);
    await refreshChanges();
    if (mode.value === "plugin" || (res.plugins_applied ?? 0) > 0) pluginsChanged.value++;
    if (mode.value !== "plugin") await reloadCourseView();
  }

  async function discard() {
    const s = editsDraft.value ? session.value : null;
    if (!s) return;
    await client().discardAgentChanges(s.id);
    toast.show("Discarded", "info", 1400);
    await refreshChanges();
    const full = await client().getAgentSession(s.id);
    storeSession(full, true);
  }

  async function undoLast() {
    const target = targetFor(mode.value);
    if (!target) return;
    try {
      await client().undoLastAgentChange(target);
      toast.show("Undone", "ok", 1400);
      if (mode.value === "plugin") pluginsChanged.value++;
      else await reloadCourseView();
    } catch (err) {
      toast.show((err as Error).message, "warn");
    }
  }

  async function reloadCourseView() {
    if (courses.currentCourseId) {
      await courses.fetchCourseDetail(courses.currentCourseId);
      if (courses.currentChapterId) {
        const idx = courses.currentStepIdx;
        await courses.fetchChapter(courses.currentCourseId, courses.currentChapterId);
        courses.selectStep(Math.min(idx, Math.max(0, courses.steps.length - 1)));
      }
    }
  }

  async function loadNotes() {
    if (!courseId.value || !courses.currentChapterId) {
      notes.value = [];
      return;
    }
    try {
      const res = await client().listReviewComments(courseId.value, courses.currentChapterId);
      notes.value = res.comments.filter((c) => c.status === "open");
    } catch {
      notes.value = [];
    }
  }

  async function addNote(body: string) {
    const text = body.trim();
    if (!text || !courseId.value || !courses.currentChapterId) return;
    const step = courses.steps[courses.currentStepIdx];
    await client().addReviewComment(courseId.value, {
      chapter_id: courses.currentChapterId,
      step_id: step?.id,
      quote: attachment.value?.selection,
      body: text,
    });
    attachment.value = null;
    draftText.value = "";
    await loadNotes();
  }

  async function resolveNote(id: string) {
    if (!courseId.value) return;
    await client().setReviewCommentStatus(courseId.value, id, true);
    await loadNotes();
  }

  async function sendNotes() {
    if (!notes.value.length) return;
    const lines = notes.value.map((n) => {
      const where = n.step_id ? ` (step ${n.step_id})` : "";
      const quote = n.quote ? ` on "${n.quote.slice(0, 160)}"` : "";
      return `- [${n.id}]${where}${quote}: ${n.body}`;
    });
    mode.value = "author";
    await send(
      `Address these review notes for chapter ${courses.currentChapterId}. After fixing each one, call resolve_comment(course_id, comment_id, note).\n${lines.join("\n")}`
    );
  }

  function openPanel(kind?: AgentKind, opts?: { selection?: string; prefill?: string }) {
    if (kind) mode.value = kind;
    if (opts?.selection) attachment.value = { selection: opts.selection };
    if (opts?.prefill) draftText.value = opts.prefill;
    open.value = true;
    if (!providers.value.length) void loadProviders();
  }

  watch(
    () => provider.value?.id,
    (next, prev) => {
      if (open.value && prev && next !== prev) void restore();
    }
  );
  watch([courseId, mode], () => {
    stopFollowing();
    if (open.value) void restore();
  });
  watch(open, (o) => {
    if (o) {
      void restore();
      void loadNotes();
    }
  });
  watch(
    () => courses.currentChapterId,
    () => {
      if (open.value) void loadNotes();
    }
  );

  return {
    open,
    mode,
    view,
    providers,
    readyProviders,
    agentSettings,
    loadingProviders,
    provider,
    prefs,
    session,
    sessionEvents,
    running,
    sending,
    attachment,
    draftText,
    changes,
    loadingChanges,
    modelFor,
    effortFor,
    setEffort,
    loadProviders,
    setProvider,
    setModel,
    saveSettings,
    restore,
    newConversation,
    send,
    cancel,
    refreshChanges,
    accept,
    discard,
    undoLast,
    openPanel,
    notes,
    pluginsChanged,
    editsDraft,
    loadNotes,
    addNote,
    resolveNote,
    sendNotes,
  };
});
