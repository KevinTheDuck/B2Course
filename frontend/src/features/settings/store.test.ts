import { describe, expect, it } from "bun:test";
import { shouldUseViewTransition } from "./store";

describe("settings view-transition guard", () => {
  it("disables startViewTransition only in Tauri on Linux WebKitGTK", () => {
    expect(
      shouldUseViewTransition(true, "Mozilla/5.0 (X11; Linux x86_64) AppleWebKit/605.1.15 (KHTML, like Gecko)")
    ).toBe(false);
    expect(
      shouldUseViewTransition(false, "Mozilla/5.0 (X11; Linux x86_64) AppleWebKit/537.36 Chrome/131.0.0.0 Safari/537.36")
    ).toBe(true);
    expect(
      shouldUseViewTransition(true, "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15")
    ).toBe(true);
  });
});
