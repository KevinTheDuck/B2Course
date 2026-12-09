import { afterEach, beforeEach, describe, expect, test } from "bun:test";
import { createPinia, setActivePinia } from "pinia";
import { nextTick } from "vue";
import { useCoursesStore } from "./store";

const LAST_KEY = "b2course.lastOpened";

function createMockStorage(initial: Record<string, string> = {}): Storage {
  const map = new Map<string, string>(Object.entries(initial));
  return {
    get length() {
      return map.size;
    },
    clear: () => map.clear(),
    getItem: (key: string) => map.get(key) ?? null,
    key: (index: number) => Array.from(map.keys())[index] ?? null,
    removeItem: (key: string) => {
      map.delete(key);
    },
    setItem: (key: string, value: string) => {
      map.set(key, String(value));
    },
  };
}

function jsonResponse(body: unknown, status = 200) {
  return new Response(JSON.stringify(body), {
    status,
    headers: { "content-type": "application/json" },
  });
}

describe("courses store stale selection cleanup", () => {
  const origLocalStorage = globalThis.localStorage;
  const origFetch = globalThis.fetch;

  beforeEach(() => {
    setActivePinia(createPinia());
  });

  afterEach(() => {
    Object.defineProperty(globalThis, "localStorage", {
      value: origLocalStorage,
      configurable: true,
      writable: true,
    });
    globalThis.fetch = origFetch;
  });

  test("fetchCourses clears stale lastOpened when library is empty", async () => {
    const storage = createMockStorage({
      [LAST_KEY]: JSON.stringify({ course: "professional-cpp-6e", chapter: "01-crash-course" }),
    });
    Object.defineProperty(globalThis, "localStorage", { value: storage, configurable: true, writable: true });
    globalThis.fetch = (async () => jsonResponse({ courses: [] })) as unknown as typeof fetch;

    const store = useCoursesStore();
    expect(store.currentCourseId).toBe("professional-cpp-6e");
    expect(store.currentChapterId).toBe("01-crash-course");

    await store.fetchCourses();
    await nextTick();

    expect(store.currentCourseId).toBe("");
    expect(store.currentChapterId).toBe("");
    expect(store.currentCourse).toBeNull();
    expect(storage.getItem(LAST_KEY)).toBeNull();
  });

  test("fetchCourses switches to first valid course and clears stale chapter when remembered course is missing", async () => {
    const storage = createMockStorage({
      [LAST_KEY]: JSON.stringify({ course: "professional-cpp-6e", chapter: "01-crash-course" }),
    });
    Object.defineProperty(globalThis, "localStorage", { value: storage, configurable: true, writable: true });
    globalThis.fetch = (async () =>
      jsonResponse({
        courses: [{ id: "go-basics", title: "Go Basics", description: "", version: "0.1.0", chapter_count: 1, plugins: [] }],
      })) as unknown as typeof fetch;

    const store = useCoursesStore();
    await store.fetchCourses();
    await nextTick();

    expect(store.currentCourseId).toBe("go-basics");
    expect(store.currentChapterId).toBe("");
    expect(JSON.parse(storage.getItem(LAST_KEY) || "{}")).toEqual({ course: "go-basics", chapter: "" });
  });

  test("deleteCourse clears currentCourseId, currentChapterId, and localStorage when last course is deleted", async () => {
    const storage = createMockStorage({
      [LAST_KEY]: JSON.stringify({ course: "demo-course", chapter: "01-intro" }),
    });
    Object.defineProperty(globalThis, "localStorage", { value: storage, configurable: true, writable: true });

    let deleted = false;
    globalThis.fetch = (async (_input: unknown, init?: RequestInit) => {
      if (init?.method === "DELETE") {
        deleted = true;
        return jsonResponse({ ok: true, course_id: "demo-course", freed_bytes: 0, removed_paths: [] });
      }
      return jsonResponse({
        courses: deleted
          ? []
          : [{ id: "demo-course", title: "Demo", description: "", version: "0.1.0", chapter_count: 1, plugins: [] }],
      });
    }) as unknown as typeof fetch;

    const store = useCoursesStore();
    await store.fetchCourses();
    expect(store.currentCourseId).toBe("demo-course");

    await store.deleteCourse("demo-course");
    await nextTick();

    expect(store.currentCourseId).toBe("");
    expect(store.currentChapterId).toBe("");
    expect(store.currentCourse).toBeNull();
    expect(storage.getItem(LAST_KEY)).toBeNull();
  });
});
