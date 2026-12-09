import { afterEach, describe, expect, it } from "bun:test";
import {
  canUseNativeViewTransition,
  computeRevealRadius,
  resetActiveThemeTransitionForTest,
  runCircleThemeTransition,
  type ViewTransitionLike,
} from "./themeTransition";

describe("themeTransition", () => {
  afterEach(() => {
    resetActiveThemeTransitionForTest();
  });

  it("computes corner-to-origin reveal radius", () => {
    expect(computeRevealRadius(0, 0, 300, 400)).toBe(500);
    expect(computeRevealRadius(300, 400, 300, 400)).toBe(500);
  });

  it("commits immediately without animation when reduced motion is active or no event is provided", () => {
    const order: string[] = [];
    let vtCalled = false;
    const mockDoc = {
      startViewTransition: () => {
        vtCalled = true;
        return { ready: Promise.resolve() };
      },
    } as unknown as Document;

    runCircleThemeTransition(() => order.push("apply"), {
      ev: { clientX: 50, clientY: 50 },
      reducedMotion: true,
      onBeforeCommit: () => order.push("before"),
      doc: mockDoc,
      desktop: { platform: "linux", softwareWebKit: false },
    });
    expect(order).toEqual(["before", "apply"]);
    expect(vtCalled).toBe(false);

    order.length = 0;
    runCircleThemeTransition(() => order.push("apply"), {
      reducedMotion: false,
      onBeforeCommit: () => order.push("before"),
      doc: mockDoc,
      desktop: { platform: "linux", softwareWebKit: false },
    });
    expect(order).toEqual(["before", "apply"]);
    expect(vtCalled).toBe(false);
  });

  it("skips overlapping native transitions and awaits afterUpdate before resolving VT callback", async () => {
    const events: string[] = [];
    const animateCalls: unknown[] = [];
    let skippedFirst = false;

    let releaseFirstFinished!: () => void;
    const firstFinished = new Promise<void>((r) => {
      releaseFirstFinished = r;
    });

    let callIdx = 0;
    const mockDoc = {
      documentElement: {
        animate: (...args: unknown[]) => {
          animateCalls.push(args);
        },
      },
      startViewTransition: (cb: () => Promise<void>) => {
        const idx = ++callIdx;
        events.push(`start-${idx}`);
        const ready = cb().then(() => {
          events.push(`ready-${idx}`);
        });
        const tx: ViewTransitionLike = {
          ready,
          finished: idx === 1 ? firstFinished : ready.then(() => Promise.resolve()),
          skipTransition: () => {
            if (idx === 1) skippedFirst = true;
          },
        };
        return tx;
      },
    } as unknown as Document;

    expect(canUseNativeViewTransition(mockDoc, { platform: "linux", softwareWebKit: false })).toBe(true);

    runCircleThemeTransition(() => events.push("apply-1"), {
      ev: { clientX: 100, clientY: 40 },
      onBeforeCommit: () => events.push("before-1"),
      afterUpdate: async () => {
        await Promise.resolve();
        events.push("flush-1");
      },
      doc: mockDoc,
      desktop: { platform: "linux", softwareWebKit: false },
    });

    runCircleThemeTransition(() => events.push("apply-2"), {
      ev: { clientX: 200, clientY: 60 },
      onBeforeCommit: () => events.push("before-2"),
      afterUpdate: async () => {
        await Promise.resolve();
        events.push("flush-2");
      },
      doc: mockDoc,
      desktop: { platform: "linux", softwareWebKit: false },
    });

    releaseFirstFinished();
    await new Promise((r) => setTimeout(r, 10));

    expect(skippedFirst).toBe(true);
    expect(events).toContain("flush-2");
    expect(events.indexOf("before-2")).toBeLessThan(events.indexOf("apply-2"));
    expect(events.indexOf("apply-2")).toBeLessThan(events.indexOf("flush-2"));
    expect(events.indexOf("flush-2")).toBeLessThan(events.indexOf("ready-2"));
    expect(animateCalls.length).toBe(1);
  });

  it("uses fallback radial ripple cleanly when softwareWebKit is true", () => {
    const committed: string[] = [];
    let appendedEl: { style: { cssText: string }; remove: () => void; animate?: () => { finished: Promise<void> } } | null = null;
    let removed = false;
    let vtCalled = false;

    const mockDoc = {
      startViewTransition: () => {
        vtCalled = true;
        return { ready: Promise.resolve() };
      },
      createElement: () => {
        appendedEl = {
          style: { cssText: "" },
          setAttribute: () => {},
          remove: () => {
            removed = true;
          },
        } as unknown as NonNullable<typeof appendedEl>;
        return appendedEl;
      },
      body: {
        appendChild: () => {},
      },
    } as unknown as Document;

    runCircleThemeTransition(() => committed.push("apply"), {
      ev: { clientX: 120, clientY: 48 },
      onBeforeCommit: () => committed.push("before"),
      doc: mockDoc,
      desktop: { platform: "linux", softwareWebKit: true },
    });

    expect(vtCalled).toBe(false);
    expect(committed).toEqual(["before", "apply"]);
    expect(appendedEl).not.toBeNull();
    expect(removed).toBe(true);
  });
});
