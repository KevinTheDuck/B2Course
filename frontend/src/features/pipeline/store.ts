import { defineStore } from "pinia";
import { ref } from "vue";
import type {
  AppConfigResponse,
  IngestedBookSummary,
  ValidateChapterResponse,
} from "@b2course/api-client";
import { createApiClient } from "@/shared/api";
import { useSettingsStore } from "@/features/settings/store";
import { useToastStore } from "@/shared/toast";

function deriveBookId(sourcePath: string): string {
  const base = sourcePath.split(/[/\\]/).filter(Boolean).pop() ?? "book";
  return (
    base
      .replace(/\.[^.]+$/, "")
      .toLowerCase()
      .replace(/[^a-z0-9]+/g, "-")
      .replace(/^-+|-+$/g, "") || "book"
  );
}

export const usePipelineStore = defineStore("pipeline", () => {
  const settings = useSettingsStore();
  const toast = useToastStore();

  const books = ref<IngestedBookSummary[]>([]);
  const config = ref<AppConfigResponse | null>(null);
  const loading = ref(false);
  const ingesting = ref(false);
  const validatingChapterId = ref<string | null>(null);
  const validationResults = ref<Record<string, ValidateChapterResponse>>({});

  const client = () => createApiClient(settings.state.apiBase);

  async function refreshAll() {
    loading.value = true;
    try {
      const [bookRes, cfg] = await Promise.all([
        client().listIngestedBooks(),
        client().getConfig().catch(() => null),
      ]);
      books.value = bookRes.books;
      config.value = cfg;
    } catch (err) {
      toast.show(`Failed to load authoring data: ${(err as Error).message}`, "err");
    } finally {
      loading.value = false;
    }
  }

  async function ingestBook(sourcePath: string, bookId?: string, maxPagesPerSlice?: number) {
    ingesting.value = true;
    try {
      const res = await client().ingestBook({
        source_path: sourcePath,
        book_id: bookId?.trim() || deriveBookId(sourcePath),
        max_pages_per_slice: maxPagesPerSlice,
      });
      toast.show(`Ingested ${res.book_id} (${res.slices.length} slices)`, "ok");
      await refreshAll();
      return res;
    } catch (err) {
      toast.show(`Ingest failed: ${(err as Error).message}`, "err");
      throw err;
    } finally {
      ingesting.value = false;
    }
  }

  async function validateChapter(courseId: string, chapterId: string) {
    validatingChapterId.value = chapterId;
    try {
      const res = await client().validateCourseChapter({
        course_id: courseId,
        chapter_id: chapterId,
      });
      validationResults.value = {
        ...validationResults.value,
        [chapterId]: res,
      };
      if (res.ok) {
        toast.show(`${chapterId} validated cleanly`, "ok");
      } else {
        toast.show(`${chapterId}: ${res.errors.length} error(s)`, "warn");
      }
      return res;
    } catch (err) {
      toast.show(`Validation failed: ${(err as Error).message}`, "err");
      return null;
    } finally {
      validatingChapterId.value = null;
    }
  }

  return {
    books,
    config,
    loading,
    ingesting,
    validatingChapterId,
    validationResults,
    refreshAll,
    ingestBook,
    validateChapter,
  };
});
