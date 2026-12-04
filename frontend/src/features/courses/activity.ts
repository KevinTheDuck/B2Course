import type { ActivityDay, ActivityResponse } from "@b2course/api-client";

/** One number per day for the heatmap: minutes studied plus a little for each thing done. */
export function activityScore(d: ActivityDay): number {
  return d.seconds / 60 + d.steps * 2 + d.checks + d.runs;
}

export function isActive(d: ActivityDay | undefined): boolean {
  return !!d && activityScore(d) > 0;
}

export function parseDay(s: string): Date | null {
  const m = /^(\d{4})-(\d{2})-(\d{2})$/.exec(s);
  return m ? new Date(Number(m[1]), Number(m[2]) - 1, Number(m[3])) : null;
}

export function dayKey(d: Date): string {
  const p = (n: number) => String(n).padStart(2, "0");
  return `${d.getFullYear()}-${p(d.getMonth() + 1)}-${p(d.getDate())}`;
}

export function formatMinutes(seconds: number): string {
  const m = Math.round(seconds / 60);
  if (m < 60) return `${m} min`;
  const h = Math.floor(m / 60);
  const r = m % 60;
  return r ? `${h} h ${r} min` : `${h} h`;
}

/** Hours with one decimal, e.g. "12.5"; whole minutes under an hour. */
export function formatHours(seconds: number): { value: string; unit: string } {
  if (seconds < 3600) return { value: String(Math.round(seconds / 60)), unit: "min" };
  const h = seconds / 3600;
  return { value: h >= 100 ? String(Math.round(h)) : h.toFixed(1).replace(/\.0$/, ""), unit: "h" };
}

export function relativeDay(day: string | null, today: string): string {
  if (!day) return "";
  const a = parseDay(day);
  const b = parseDay(today);
  if (!a || !b) return day;
  const diff = Math.round((b.getTime() - a.getTime()) / 86_400_000);
  if (diff <= 0) return "today";
  if (diff === 1) return "yesterday";
  if (diff < 7) return `${diff} days ago`;
  if (diff < 60) return `${Math.round(diff / 7)} wk ago`;
  return a.toLocaleDateString(undefined, { month: "short", day: "numeric", year: "numeric" });
}

export interface ActivityStats {
  seconds: number;
  secondsWeek: number;
  streak: number;
  bestStreak: number;
  activeDays: number;
  steps: number;
  stepsWeek: number;
  completed: number;
  inProgress: number;
}

export function summarize(a: ActivityResponse): ActivityStats {
  const map = new Map(a.days.map((d) => [d.day, d]));
  const today = parseDay(a.today) ?? new Date();
  const back = (n: number) => dayKey(new Date(today.getFullYear(), today.getMonth(), today.getDate() - n));

  // Current streak: consecutive active days ending today, or yesterday if today has nothing yet.
  let streak = 0;
  let i = isActive(map.get(back(0))) ? 0 : 1;
  while (isActive(map.get(back(i)))) {
    streak++;
    i++;
  }

  let best = 0;
  let run = 0;
  let prev: Date | null = null;
  for (const d of [...a.days].sort((x, y) => x.day.localeCompare(y.day))) {
    if (!isActive(d)) continue;
    const cur = parseDay(d.day);
    if (!cur) continue;
    run = prev && Math.round((cur.getTime() - prev.getTime()) / 86_400_000) === 1 ? run + 1 : 1;
    best = Math.max(best, run);
    prev = cur;
  }

  const week = new Set(Array.from({ length: 7 }, (_, n) => back(n)));
  let secondsWeek = 0;
  let stepsWeek = 0;
  for (const d of a.days) {
    if (!week.has(d.day)) continue;
    secondsWeek += d.seconds;
    stepsWeek += d.steps;
  }

  let completed = 0;
  let inProgress = 0;
  for (const c of a.courses) {
    if (c.steps_total > 0 && c.steps_done >= c.steps_total) completed++;
    else if (c.steps_done > 0 || c.seconds > 0) inProgress++;
  }

  return {
    seconds: a.courses.reduce((s, c) => s + c.seconds, 0),
    secondsWeek,
    streak,
    bestStreak: Math.max(best, streak),
    activeDays: a.days.filter(isActive).length,
    steps: a.courses.reduce((s, c) => s + c.steps_done, 0),
    stepsWeek,
    completed,
    inProgress,
  };
}
