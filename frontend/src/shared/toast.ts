import { defineStore } from "pinia";
import { ref } from "vue";

export type ToastTone = "ok" | "err" | "warn" | "info";

export const useToastStore = defineStore("toast", () => {
  const visible = ref(false);
  const message = ref("");
  const tone = ref<ToastTone>("info");
  let timer: ReturnType<typeof setTimeout> | null = null;

  function show(msg: string, nextTone: ToastTone = "info", durationMs = 2400) {
    message.value = msg;
    tone.value = nextTone;
    visible.value = true;
    if (timer) clearTimeout(timer);
    timer = setTimeout(() => {
      visible.value = false;
    }, durationMs);
  }

  return { visible, message, tone, show };
});
