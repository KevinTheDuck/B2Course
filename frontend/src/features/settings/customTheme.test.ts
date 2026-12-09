import { describe, expect, it } from "bun:test";
import { customPackCss, stripLook, TEXTURES, textureLayers } from "./customTheme";

describe("customTheme textures and stripLook", () => {
  it("generates GPU-friendly fine grain without feTurbulence and computes positive driftY", () => {
    for (const { id } of TEXTURES) {
      const layer = textureLayers(id, "#ffffff", 0.5, 0.62);
      if (id === "none") {
        expect(layer.image).toBe("none");
        expect(layer.driftY).toBe(0);
      } else {
        expect(layer.image).not.toBe("none");
        expect(layer.image).not.toContain("feTurbulence");
        expect(layer.driftY).toBeGreaterThanOrEqual(80);
      }
    }

    const grain = textureLayers("grain", "#e2d8c7", 0.45, 0.62);
    expect(decodeURIComponent(grain.image)).toContain("<rect ");
  });

  it("returns separate fadeStyle and driftY in stripLook without maskImage", () => {
    const stops = ["#111111", "#222222", "#555555", "#aaaaaa", "#eeeeee"] as const;
    const look = stripLook(stops, "flow");
    expect(look.fadeStyle.background).toContain("linear-gradient(180deg");
    expect(look.driftY).toBeGreaterThan(0);

    const lightFirst = [...stops].reverse();
    const reversed = stripLook(lightFirst, "flow");
    expect(reversed.fadeStyle.background).toContain("linear-gradient(0deg");
  });

  it("emits both dark and light rules in customPackCss", () => {
    const css = customPackCss({
      id: "custom-test01",
      name: "Test",
      stops: ["#101218", "#202636", "#42506d", "#8fa0be", "#dce4f2"],
      texture: "grain",
    });
    expect(css).toContain(".app[data-theme='dark'][data-theme-pack='custom-test01']");
    expect(css).toContain(".app[data-theme='light'][data-theme-pack='custom-test01']");
    expect(css).toContain(".app[data-grid='on'][data-theme='dark'][data-theme-pack='custom-test01'] .bg-grid");
  });
});
