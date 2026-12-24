// What a phone is reminded of. Days are South African (UTC+2, no daylight saving).
export type Row = { id: string; kind: string; data: any; deleted: boolean };
const DAY = 864e5;
export const saDay = (ms: number) => new Date(ms + 72e5).toISOString().slice(0, 10);
const addD = (s: string, n: number) => new Date(Date.parse(s + "T12:00:00Z") + n * DAY).toISOString().slice(0, 10);

// South African public holidays; one on a Sunday moves to the Monday
export function holiday(d: string): boolean {
  const y = +d.slice(0, 4), a = y % 19, b = Math.floor(y / 100), c = y % 100, e = (19 * a + b - Math.floor(b / 4) - Math.floor((b - Math.floor((b + 8) / 25) + 1) / 3) + 15) % 30;
  const f = (32 + 2 * (b % 4) + 2 * Math.floor(c / 4) - e - (c % 4)) % 7, g = Math.floor((a + 11 * e + 22 * f) / 451), n = e + f - 7 * g + 114;
  const easter = y + "-" + String(Math.floor(n / 31)).padStart(2, "0") + "-" + String((n % 31) + 1).padStart(2, "0");
  const fixed = ["01-01", "03-21", "04-27", "05-01", "06-16", "08-09", "09-24", "12-16", "12-25", "12-26"].map((x) => y + "-" + x);
  return [...fixed, addD(easter, -2), addD(easter, 1)].includes(d) || (new Date(d + "T12:00:00Z").getUTCDay() === 1 && fixed.includes(addD(d, -1)));
}
export const workDay = (d: string) => ![0, 6].includes(new Date(d + "T12:00:00Z").getUTCDay()) && !holiday(d);

// the message for one phone, or null when there is nothing to say. With a first name only that person's needs count
export function message(rows: Row[], today: string, who = ""): { title: string; body: string; n: number } | null {
  const lists = new Set(rows.filter((r) => r.kind === "list" && !r.deleted).map((r) => r.id)), name = (s: unknown) => String(s).trim().toLowerCase();
  const due = rows.filter((r) => r.kind === "need" && !r.deleted && r.data.status !== "done" && lists.has(r.data.list || "week") && /^\d{4}-\d\d-\d\d$/.test(r.data.due || "") && r.data.due <= today
    && (!who || (Array.isArray(r.data.who) && r.data.who.some((w: unknown) => name(w) === name(who))))).sort((a, b) => (a.data.due < b.data.due ? -1 : a.data.due > b.data.due ? 1 : 0));
  if (!due.length) return null;
  const late = due.filter((r) => r.data.due < today).length, now = due.length - late, show = [...due.filter((r) => r.data.due === today), ...due.filter((r) => r.data.due < today)];
  return {
    n: due.length,
    title: now && late ? now + " due today, " + late + " overdue" : (now || late) + ((now || late) === 1 ? " need" : " needs") + (now ? " due today" : " overdue"),
    body: show.slice(0, 3).map((r) => String(r.data.text).slice(0, 60) + " (" + String(r.data.place).slice(0, 30) + ")").join(", ") + (show.length > 3 ? " and " + (show.length - 3) + " more" : "") + ".",
  };
}
