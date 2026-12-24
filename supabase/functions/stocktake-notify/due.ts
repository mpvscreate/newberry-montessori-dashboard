// Which counts are due, by the same rules as the app. Days are South African (UTC+2, no daylight saving).
export type Row = { kind: string; data: any; deleted: boolean };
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

// is a reminder somebody planned for this day? A monthly one on the 31st comes on the last day of a shorter month
export function planned(date: string | null, repeat: string, today: string): boolean {
  if (!date || today < date) return false;
  if (today === date) return true;
  if (repeat === "week") return Math.round((Date.parse(today) - Date.parse(date)) / DAY) % 7 === 0;
  if (repeat !== "month") return false;
  const last = new Date(Date.UTC(+today.slice(0, 4), +today.slice(5, 7), 0)).getUTCDate();
  return +today.slice(8) === Math.min(+date.slice(8), last);
}

// days until the next count: below 0 is late, null is never due
export function dueIn(l: any, today: string): number | null {
  if (!["day", "week", "month", "quarter", "year"].includes(l.every)) return null;
  if (!(+l.done > 0)) return 0;
  const d = saDay(+l.done);
  let next: string;
  if (l.every === "day") next = addD(d, 1);
  else if (l.every === "week") next = addD(d, 7);
  else {
    const add = ({ month: 1, quarter: 3, year: 12 } as Record<string, number>)[l.every], y = +d.slice(0, 4), m = +d.slice(5, 7) - 1 + add, day = +d.slice(8);
    next = new Date(Date.UTC(y, m, Math.min(day, new Date(Date.UTC(y, m + 1, 0)).getUTCDate()), 12)).toISOString().slice(0, 10);
  }
  return Math.round((Date.parse(next) - Date.parse(today)) / DAY);
}
// Weekly and Monthly are built into the app and only reach the database once somebody changes or finishes them
const BUILT_IN = [{ id: "weekly", name: "Weekly", every: "week" }, { id: "monthly", name: "Monthly", every: "month" }];
export function dueCounts(rows: Row[], today: string, dept = ""): { text: string; late: boolean }[] {
  const its = rows.filter((r) => r.kind === "item" && !r.deleted), out: { text: string; late: boolean }[] = [];
  const lists = [...rows, ...BUILT_IN.filter((b) => !rows.some((r: any) => r.id === b.id)).map((b) => ({ id: b.id, kind: "list", deleted: false, data: { name: b.name, every: b.every, done: 0 } }))];
  for (const r of lists.filter((r) => r.kind === "list" && !r.deleted) as any[]) {
    const n = dueIn(r.data, today);
    if (n === null || n > 0 || !its.some((i) => Array.isArray(i.data?.lists) && i.data.lists.includes(r.id))) continue;
    out.push({ late: n < 0, text: (dept ? dept + ": " : "") + String(r.data.name || "Checklist").slice(0, 40) + (!(+r.data.done > 0) ? " not done yet" : n < 0 ? " " + -n + (n === -1 ? " day" : " days") + " late" : " due today") });
  }
  return out.sort((a, b) => +b.late - +a.late);
}
