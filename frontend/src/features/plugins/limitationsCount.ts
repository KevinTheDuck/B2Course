import { ref } from "vue";
import { createApiClient } from "@/shared/api";

/** Open reported limitations, shown as a badge on the sidebar's Plugins item. */
export const openLimitations = ref(0);

export async function refreshOpenLimitations(apiBase: string): Promise<void> {
  try {
    const res = await createApiClient(apiBase).listLimitations(false);
    openLimitations.value = res.open;
  } catch {
    // Offline or an older backend: no badge.
    openLimitations.value = 0;
  }
}
