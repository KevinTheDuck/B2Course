import { describe, expect, it } from "bun:test";
import { canUseNativeViewTransition } from "./themeTransition";

describe("settings view-transition guard", () => {
  it("enables native startViewTransition across browsers and GPU-accelerated desktop runtimes", () => {
    const docWithVt = { startViewTransition: (() => {}) as unknown as Document["startViewTransition"] };
    expect(canUseNativeViewTransition(docWithVt, null)).toBe(true);
    expect(canUseNativeViewTransition(docWithVt, { platform: "linux", softwareWebKit: false })).toBe(true);
    expect(canUseNativeViewTransition(docWithVt, { platform: "macos", softwareWebKit: false })).toBe(true);
    expect(canUseNativeViewTransition(docWithVt, { platform: "windows", softwareWebKit: false })).toBe(true);
  });

  it("uses software-safe fallback only when startViewTransition is missing or WebKitGTK is software-forced", () => {
    const docWithVt = { startViewTransition: (() => {}) as unknown as Document["startViewTransition"] };
    const docWithoutVt = {} as Document;
    expect(canUseNativeViewTransition(docWithVt, { platform: "linux", softwareWebKit: true })).toBe(false);
    expect(canUseNativeViewTransition(docWithoutVt, null)).toBe(false);
    expect(canUseNativeViewTransition(undefined, null)).toBe(false);
  });
});
