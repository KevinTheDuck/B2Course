/**
 * @b2course/plugin-sdk frontend ES module for `interview-drill`.
 * Framework-agnostic DOM mount so any Vue/TS UI host can embed it seamlessly.
 */

export default {
  id: "interview-drill",

  setup(host) {
    host.registerBlock({
      blockType: "question",
      mount(el, ctx) {
        const p = ctx.payload || {};
        const difficulty = String(p.difficulty || "medium");
        const prompt = String(p.prompt || "");
        const concepts = Array.isArray(p.concepts) ? p.concepts : [];
        const rubric = Array.isArray(p.rubric) ? p.rubric : [];
        const modelAnswer = String(p.model_answer || "");
        const traps = Array.isArray(p.follow_up_traps) ? p.follow_up_traps : [];
        const saved = p._savedAttempt || null;

        const accentInk = ctx.theme.accentInk || (ctx.theme.mode === "dark" ? "#0D0D0D" : "#FFFFFF");
        const diffColor =
          difficulty === "challenging"
            ? "#FF5DE7"
            : difficulty === "medium"
              ? ctx.theme.muted
              : ctx.theme.success;

        const root = document.createElement("div");
        root.className = "b2c-interview-drill panel";
        root.style.cssText = `
          border: 1px solid ${ctx.theme.border};
          background: ${ctx.theme.surface};
          color: ${ctx.theme.text};
          border-radius: var(--r, 12px);
          padding: 18px 20px;
          margin: 18px 0;
          font-family: inherit;
        `;

        const header = document.createElement("div");
        header.style.cssText = "display:flex;justify-content:space-between;align-items:center;margin-bottom:10px;gap:8px;";
        header.innerHTML = `
          <span style="display:inline-flex;align-items:center;gap:8px;font-weight:500;">
            <span style="width:7px;height:7px;border-radius:50%;background:#FF5DE7;display:inline-block;"></span>
            <span>Interview Drill</span>
          </span>
          <span style="font-size:12px;padding:2px 9px;border-radius:var(--r-pill, 999px);border:1px solid ${ctx.theme.border};color:${diffColor};background:${ctx.theme.bg};text-transform:lowercase;">${escapeHtml(difficulty)}</span>
        `;
        root.appendChild(header);

        if (concepts.length > 0) {
          const tags = document.createElement("div");
          tags.style.cssText = "display:flex;flex-wrap:wrap;gap:6px;margin-bottom:12px;";
          for (const c of concepts) {
            const chip = document.createElement("span");
            chip.textContent = String(c);
            chip.style.cssText = `font-size:11.5px;padding:2px 8px;border-radius:var(--r-pill, 999px);background:${ctx.theme.bg};color:${ctx.theme.muted};border:1px solid ${ctx.theme.border};`;
            tags.appendChild(chip);
          }
          root.appendChild(tags);
        }

        const qEl = document.createElement("p");
        qEl.textContent = prompt;
        qEl.style.cssText = "margin:0 0 12px 0;line-height:1.65;font-weight:500;";
        root.appendChild(qEl);

        const textarea = document.createElement("textarea");
        textarea.rows = 4;
        textarea.placeholder = "Write your explanation before checking the rubric and model answer...";
        if (saved && typeof saved.answer_text === "string") {
          textarea.value = saved.answer_text;
        }
        textarea.style.cssText = `
          width:100%;box-sizing:border-box;padding:10px 12px;border-radius:var(--r-md, 10px);
          border:1px solid ${ctx.theme.border};background:${ctx.theme.bg};
          color:${ctx.theme.text};font-family:inherit;font-size:inherit;resize:vertical;margin-bottom:10px;
        `;
        root.appendChild(textarea);

        const actions = document.createElement("div");
        actions.style.cssText = "display:flex;gap:8px;flex-wrap:wrap;align-items:center;margin-bottom:4px;";

        const revealBtn = document.createElement("button");
        revealBtn.type = "button";
        revealBtn.textContent = "Check against rubric";
        revealBtn.style.cssText = `
          padding:7px 14px;border-radius:var(--r-md, 10px);border:1px solid transparent;
          background:${ctx.theme.accent};color:${accentInk};cursor:pointer;font-weight:500;font-family:inherit;font-size:0.92em;
        `;

        const saveBtn = document.createElement("button");
        saveBtn.type = "button";
        saveBtn.textContent = "Save attempt";
        saveBtn.style.cssText = `
          padding:7px 14px;border-radius:var(--r-md, 10px);border:1px solid ${ctx.theme.border};
          background:${ctx.theme.bg};color:${ctx.theme.text};cursor:pointer;font-family:inherit;font-size:0.92em;
        `;

        const confLabel = document.createElement("label");
        confLabel.style.cssText = `font-size:12.5px;color:${ctx.theme.muted};display:flex;align-items:center;gap:6px;margin-left:auto;`;
        confLabel.textContent = "Confidence:";
        const confSelect = document.createElement("select");
        confSelect.style.cssText = `padding:4px 8px;border-radius:var(--r-sm, 8px);border:1px solid ${ctx.theme.border};background:${ctx.theme.bg};color:${ctx.theme.text};font-family:inherit;`;
        for (let i = 1; i <= 5; i++) {
          const opt = document.createElement("option");
          opt.value = String(i);
          opt.textContent = `${i}/5`;
          if ((saved && Number(saved.confidence) === i) || (!saved && i === 3)) opt.selected = true;
          confSelect.appendChild(opt);
        }
        confLabel.appendChild(confSelect);

        actions.appendChild(revealBtn);
        actions.appendChild(saveBtn);
        actions.appendChild(confLabel);
        root.appendChild(actions);

        const revealBox = document.createElement("div");
        revealBox.style.cssText = `display:none;border-top:1px solid ${ctx.theme.border};padding-top:12px;margin-top:12px;`;

        const rubricList = document.createElement("div");
        rubricList.style.marginBottom = "12px";
        const rubricTitle = document.createElement("div");
        rubricTitle.textContent = "Self-Check Rubric:";
        rubricTitle.style.cssText = `font-size:12px;color:${ctx.theme.muted};text-transform:uppercase;letter-spacing:0.06em;margin-bottom:6px;`;
        rubricList.appendChild(rubricTitle);

        const savedIndices = new Set(Array.isArray(saved?.checked_rubric_indices) ? saved.checked_rubric_indices : []);
        const checkboxes = [];
        rubric.forEach((item, idx) => {
          const row = document.createElement("label");
          row.style.cssText = "display:flex;gap:8px;align-items:flex-start;margin:5px 0;cursor:pointer;line-height:1.5;";
          const cb = document.createElement("input");
          cb.type = "checkbox";
          cb.dataset.index = String(idx);
          cb.checked = savedIndices.has(idx);
          checkboxes.push(cb);
          const span = document.createElement("span");
          span.textContent = String(item);
          row.appendChild(cb);
          row.appendChild(span);
          rubricList.appendChild(row);
        });
        revealBox.appendChild(rubricList);

        const ansBox = document.createElement("div");
        ansBox.style.marginBottom = "12px";
        ansBox.innerHTML = `<div style="font-size:12px;color:${ctx.theme.muted};text-transform:uppercase;letter-spacing:0.06em;margin-bottom:4px;">Model Answer</div><div style="line-height:1.65;white-space:pre-wrap;padding:10px 12px;border-radius:var(--r-md, 10px);border:1px solid ${ctx.theme.border};background:${ctx.theme.bg};">${escapeHtml(modelAnswer)}</div>`;
        revealBox.appendChild(ansBox);

        if (traps.length > 0) {
          const trapsBox = document.createElement("div");
          const trapsHtml = traps.map((t) => `<li style="margin:4px 0;color:${ctx.theme.muted};">${escapeHtml(String(t))}</li>`).join("");
          trapsBox.innerHTML = `<div style="font-size:12px;color:${ctx.theme.muted};text-transform:uppercase;letter-spacing:0.06em;margin-bottom:4px;">Follow-up Traps</div><ul style="margin:0;padding-left:20px;line-height:1.55;">${trapsHtml}</ul>`;
          revealBox.appendChild(trapsBox);
        }

        root.appendChild(revealBox);

        let revealed = false;
        revealBtn.addEventListener("click", () => {
          revealed = !revealed;
          revealBox.style.display = revealed ? "block" : "none";
          revealBtn.textContent = revealed ? "Hide rubric & answer" : "Check against rubric";
        });

        saveBtn.addEventListener("click", async () => {
          const checkedIndices = checkboxes
            .filter((cb) => cb.checked)
            .map((cb) => Number(cb.dataset.index));
          await ctx.api.post(
            `/api/v1/progress/${encodeURIComponent(ctx.courseId)}/interviews/${encodeURIComponent(ctx.blockId || "")}`,
            {
              chapter_id: ctx.chapterId,
              answer_text: textarea.value,
              checked_rubric_indices: checkedIndices,
              confidence: Number(confSelect.value),
            }
          );
          if (ctx.notify) ctx.notify("Interview self-assessment saved", "success");
        });

        el.innerHTML = "";
        el.appendChild(root);

        return {
          destroy() {
            el.innerHTML = "";
          },
        };
      },
    });
  },
};

function escapeHtml(str) {
  return str
    .replaceAll("&", "&amp;")
    .replaceAll("<", "&lt;")
    .replaceAll(">", "&gt;")
    .replaceAll('"', "&quot;");
}
