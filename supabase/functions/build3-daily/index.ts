import { createClient } from "npm:@supabase/supabase-js@2";
import webpush from "npm:web-push@3.6.7";

// Scheduled phone notifications for Newberry Build 3: the daily tip ("pickprompt" asks the lead to choose, "tip" sends it),
// a morning nudge, an afternoon daily diary reminder, a Friday summary and the daily stock check reminder.
// Mode "due" (called every 15 minutes) sends whatever each project's Notification times say is due, in South African time,
// and delivers messages that were held during quiet hours once they end.
// The fixed modes still work when called directly. Called only by the database scheduler, with the cron key kept in build3_secrets.
// Nothing here ever includes money.
const db = createClient(Deno.env.get("SUPABASE_URL")!, Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!, { auth: { persistSession: false } });
const json = (o: unknown, s = 200) => new Response(JSON.stringify(o), { status: s, headers: { "Content-Type": "application/json" } });

const TZ = "Africa/Johannesburg";
const ymd = (d: Date) => new Intl.DateTimeFormat("en-CA", { timeZone: TZ }).format(d);
const addDays = (s: string, n: number) => { const d = new Date(s + "T12:00:00Z"); d.setUTCDate(d.getUTCDate() + n); return d.toISOString().slice(0, 10); };
const asg = (t: any) => String(t.assignee || "").split(",").filter(Boolean);
const diaryLevel = (p: any) => {
  if (p.perm?.manage) return 2;
  const a = p.perm?.areas?.diary;
  if (typeof a === "number") return Math.max(0, Math.min(2, a));
  return p.perm?.edit === "all" ? 2 : 1;
};
const uniqByKey = (ts: any[]) => { const s = new Set<string>(), o: any[] = []; for (const t of ts) { const k = t.key || t.id; if (s.has(k)) continue; s.add(k); o.push(t); } return o; };
// [id, title, text, "needs"]: the same ideas the app offers in the picker. needs: "" everyone, "money" money access, "manage" the lead.
const TIPS: [string, string, string, string][] = [
  ["swipe", "Swipe to finish", "Swipe a task right to tick it done. Swipe left to assign it or start a discussion.", ""],
  ["again", "Add another", "Adding several of the same product? Tick \"Add another of this product\" and the sheet stays open.", ""],
  ["slip", "Scan a slip", "Photograph a slip and the app reads the total and files it for the export.", "money"],
  ["cmp", "Before and after", "Pick a before and an after photo for each phase, then slide to compare them.", ""],
  ["snag", "Snags have a thread", "Tap a snag to give it an owner and chat about it. Needs an OK asks the lead to sign it off.", ""],
  ["speak", "Hold to speak", "Hold the mic in the site diary and say what happened. No typing.", ""],
  ["week", "Share the week", "Send a photo summary of the week to WhatsApp in one tap.", "manage"],
  ["wx", "Weather on Today", "Today shows the site weather and warns you when it is a poor day for pouring or painting.", ""],
  ["plans", "Plans in your pocket", "All the plans are under Plans on the Build screen. Open them on site, no printing.", ""],
  ["undo", "Made a mistake?", "After you add or change something, tap Undo in the message at the bottom.", ""],
  ["chart", "Money charts", "Money shows where the budget goes in simple charts.", "money"],
  ["upd", "Send an update", "Send a message with a photo to the whole team from Updates.", ""],
  ["ban", "Choose the phase photo", "Pick the photo shown on each phase banner so Build looks like your site.", ""],
  ["slipx", "Export your slips", "Export every scanned slip with its total when the finance team asks for them.", "money"],
];
/* South African public holidays, the same rules as the app (a Sunday holiday moves to Monday, plus Good Friday and Family Day) */
function saHolidays(y: number) {
  const set = new Set<string>(), P = (n: number) => String(n).padStart(2, "0");
  const put = (m: number, d: number) => { const dt = new Date(Date.UTC(y, m - 1, d, 12)); set.add(y + "-" + P(m) + "-" + P(d)); if (dt.getUTCDay() === 0) { const n = new Date(Date.UTC(y, m - 1, d + 1, 12)); set.add(n.getUTCFullYear() + "-" + P(n.getUTCMonth() + 1) + "-" + P(n.getUTCDate())); } };
  [[1, 1], [3, 21], [4, 27], [5, 1], [6, 16], [8, 9], [9, 24], [12, 16], [12, 25], [12, 26]].forEach(([m, d]) => put(m, d));
  const a = y % 19, b = Math.floor(y / 100), c = y % 100, d = Math.floor(b / 4), e = b % 4, f = Math.floor((b + 8) / 25), g = Math.floor((b - f + 1) / 3), h = (19 * a + b - d - g + 15) % 30, i = Math.floor(c / 4), k = c % 4, l = (32 + 2 * e + 2 * i - h - k) % 7, mm = Math.floor((a + 11 * h + 22 * l) / 451), mo = Math.floor((h + l - 7 * mm + 114) / 31), da = ((h + l - 7 * mm + 114) % 31) + 1;
  [-2, 1].forEach((o) => { const dt = new Date(Date.UTC(y, mo - 1, da + o, 12)); set.add(dt.getUTCFullYear() + "-" + P(dt.getUTCMonth() + 1) + "-" + P(dt.getUTCDate())); });
  return set;
}
const isWorkDay = (s: string) => { const d = new Date(s + "T12:00:00Z"), w = d.getUTCDay(); return w !== 0 && w !== 6 && !saHolidays(d.getUTCFullYear()).has(s); };
/* the same rule as the app's lvl(): the lead can change everything, otherwise the area level, 1 (look only) when it is not set */
const areaLevel = (p: any, a: string) => p.perm?.manage ? 2 : (typeof p.perm?.areas?.[a] === "number" ? p.perm.areas[a] : 1);
const hhmm = (n: number) => String(Math.floor(n / 60)).padStart(2, "0") + ":" + String(n % 60).padStart(2, "0");
const list = (a: string[], n: number) => a.slice(0, n).join(", ") + (a.length > n ? " and " + (a.length - n) + " more" : "");

/* Notification times: the same defaults as the app (settings.notify). Days are 0 Sunday to 6 Saturday. */
const NT_DEF: Record<string, any> = {
  pick: { on: true, t: "06:30", d: [1, 2, 3, 4, 5, 6] }, tip: { on: true, t: "07:00", d: [1, 2, 3, 4, 5, 6] },
  morning: { on: true, t: "07:00", d: [1, 2, 3, 4, 5, 6] }, diary: { on: true, t: "16:30", d: [1, 2, 3, 4, 5] },
  friday: { on: true, t: "16:00", d: [5] }, quiet: { on: false, from: "18:00", to: "06:30", d: [0] },
};
const MODE_OF: Record<string, string> = { pick: "pickprompt", tip: "tip", morning: "morning", diary: "afternoon", friday: "friday" };
const cfgOf = (settings: any) => { const n = settings?.notify || {}, o: Record<string, any> = {}; for (const k of Object.keys(NT_DEF)) o[k] = { ...NT_DEF[k], ...(n[k] || {}) }; return o; };
const mins = (t: string) => { const m = /^(\d{1,2}):(\d{2})/.exec(String(t || "")); return m ? +m[1] * 60 + +m[2] : -1; };
function saNow() {
  const parts = Object.fromEntries(new Intl.DateTimeFormat("en-GB", { timeZone: TZ, hour: "2-digit", minute: "2-digit", weekday: "short", hourCycle: "h23" }).formatToParts(new Date()).map((p) => [p.type, p.value]));
  const dow = ["Sun", "Mon", "Tue", "Wed", "Thu", "Fri", "Sat"].indexOf(String(parts.weekday));
  return { min: +parts.hour * 60 + +parts.minute, dow };
}
export function inQuiet(q: any, now: { min: number; dow: number }) {
  if (!q?.on) return false;
  if (Array.isArray(q.d) && q.d.includes(now.dow)) return true;
  const f = mins(q.from), t = mins(q.to);
  if (f < 0 || t < 0 || f === t) return false;
  return f < t ? now.min >= f && now.min < t : now.min >= f || now.min < t;
}

Deno.serve(async (req: Request) => {
  try {
    const { data: sec } = await db.from("build3_secrets").select("k,v").in("k", ["cron_key", "vapid_public", "vapid_private"]);
    const m: Record<string, string> = Object.fromEntries((sec || []).map((r: any) => [r.k, r.v]));
    if (!m.cron_key || req.headers.get("x-cron-key") !== m.cron_key) return json({ error: "denied" }, 403);
    const b = await req.json().catch(() => ({}));
    const mode = String(b.mode || "");
    if (!["due", "morning", "afternoon", "friday", "tip", "pickprompt"].includes(mode)) return json({ error: "mode" }, 400);
    webpush.setVapidDetails("https://newberry-montessori-dashboard.vercel.app", m.vapid_public, m.vapid_private);

    const td = ymd(new Date()), wk = addDays(td, -6), nx = addDays(td, 7);
    const { data: people } = await db.from("build3_people").select("code,pid,name,perm,active").eq("active", true);
    const { data: subs } = await db.from("build3_push").select("endpoint,code,pid,p256dh,auth");
    const byPerson = new Map<string, any[]>();
    for (const s of subs || []) { const k = s.code + "|" + s.pid; (byPerson.get(k) || byPerson.set(k, []).get(k)!).push(s); }
    const allCodes = [...new Set((people || []).map((p: any) => p.code))];
    let sent = 0, failed = 0, skipped = 0, held = 0;
    const sendRaw = async (code: string, pid: string, payload: string, ttl: number) => {
      const ss = byPerson.get(code + "|" + pid) || [];
      await Promise.all(ss.map(async (s: any) => {
        try { await webpush.sendNotification({ endpoint: s.endpoint, keys: { p256dh: s.p256dh, auth: s.auth } }, payload, { TTL: ttl }); sent++; }
        catch (e: any) { failed++; if (e?.statusCode === 404 || e?.statusCode === 410) await db.from("build3_push").delete().eq("endpoint", s.endpoint); }
      }));
    };
    const send = (code: string, pid: string, title: string, body: string, open: string) =>
      sendRaw(code, pid, JSON.stringify({ title: title.slice(0, 80), body: body.slice(0, 160), open }), 43200);

    /* one scheduled notification for some projects */
    const run = async (md: string, codes: string[]) => {
      if (md === "tip" || md === "pickprompt") {
        for (const code of codes) {
          const ppl = (people || []).filter((p: any) => p.code === code && byPerson.has(code + "|" + p.pid));
          const { data: rows } = await db.from("build3_tips").select("day,chosen,sent").eq("code", code).order("day", { ascending: false }).limit(40);
          const todayRow = (rows || []).find((r: any) => r.day === td);
          if (md === "pickprompt") {
            if (todayRow?.chosen || todayRow?.sent) { skipped++; continue; }
            for (const p of ppl.filter((p: any) => p.perm?.manage)) await send(code, p.pid, "Pick today's tip", "3 ideas are ready. Tap to choose.", "tippick");
            continue;
          }
          if (todayRow?.sent) { skipped += ppl.length; continue; }
          const used = (rows || []).filter((r: any) => r.sent && r.chosen).map((r: any) => r.chosen);
          let id = todayRow?.chosen && TIPS.some((t) => t[0] === todayRow.chosen) ? todayRow.chosen : "";
          if (!id) { const recent = used.slice(0, Math.max(0, TIPS.length - 3)); id = (TIPS.find((t) => !recent.includes(t[0])) || TIPS[0])[0]; }
          const t = TIPS.find((x) => x[0] === id)!;
          for (const p of ppl) {
            const money = p.perm?.manage || (p.perm?.money && p.perm.money !== "none");
            if ((t[3] === "money" && !money) || (t[3] === "manage" && !p.perm?.manage)) { skipped++; continue; }
            await send(code, p.pid, "Did you know? " + t[1], t[2], "tip");
          }
          await db.from("build3_tips").upsert({ code, day: td, chosen: id, sent: true });
        }
        return;
      }
      for (const code of codes) {
        const { data: recs } = await db.from("build3_records").select("kind,data").eq("code", code).eq("deleted", false).in("kind", ["tasks", "diary", "logs"]);
        const tasks = (recs || []).filter((r: any) => r.kind === "tasks").map((r: any) => r.data).filter(Boolean);
        const diary = (recs || []).filter((r: any) => r.kind === "diary").map((r: any) => r.data).filter(Boolean);
        const open = tasks.filter((t: any) => t.status !== "done");
        const overdue = uniqByKey(open.filter((t: any) => t.due && t.due < td));
        const ppl = (people || []).filter((p: any) => p.code === code && byPerson.has(code + "|" + p.pid));
        if (md === "morning") {
          for (const p of ppl) {
            const mine = uniqByKey(open.filter((t: any) => asg(t).includes(p.pid) && (t.status === "doing" || t.status === "check" || (t.due && t.due <= td))));
            const od = mine.filter((t: any) => t.due && t.due < td).length;
            if (mine.length) {
              await send(code, p.pid, "Good morning, " + p.name, mine.length + " task" + (mine.length === 1 ? "" : "s") + " for you today: " + list(mine.map((t: any) => t.title), 2) + (od ? ". " + od + " overdue." : ""), "tasks");
            } else if (p.perm?.manage && overdue.length) {
              await send(code, p.pid, "Good morning, " + p.name, overdue.length + " task" + (overdue.length === 1 ? " is" : "s are") + " overdue across the project.", "tasks");
            } else skipped++;
          }
        } else if (md === "afternoon") {
          const filled = diary.some((e: any) => e.date === td);
          const recent = addDays(td, -14);
          const writers = new Set(diary.filter((e: any) => e.date >= recent && e.by).map((e: any) => e.by));
          if (filled) { skipped += ppl.length; continue; }
          for (const p of ppl) {
            if (diaryLevel(p) < 2 || !(writers.has(p.pid) || (writers.size === 0 && p.perm?.manage))) { skipped++; continue; }
            await send(code, p.pid, "Daily diary", "Today's daily diary is not filled in yet. Weather, people on site and the work done take a minute.", "diary");
          }
        } else {
          const done = uniqByKey(tasks.filter((t: any) => t.status === "done" && t.doneOn && t.doneOn >= wk));
          const soon = uniqByKey(open.filter((t: any) => t.due && t.due > td && t.due <= nx));
          const days = new Set(diary.filter((e: any) => e.date >= wk).map((e: any) => e.date)).size;
          const bits = [done.length + " task" + (done.length === 1 ? "" : "s") + " done this week", soon.length ? soon.length + " due next week" : "", overdue.length ? overdue.length + " overdue" : "", days ? days + " daily diary day" + (days === 1 ? "" : "s") : ""].filter(Boolean);
          for (const p of ppl) await send(code, p.pid, "Your week on site", bits.join(", ") + ". Open the report to share it.", "report");
        }
      }
    };

    if (mode !== "due") {
      // the old fixed schedule (kept for a direct call); weekend rules as before
      const dow = new Date(td + "T12:00:00Z").getUTCDay();
      if (mode === "afternoon" && (dow === 0 || dow === 6)) return json({ mode, sent, failed, skipped });
      await run(mode, allCodes);
      return json({ mode, sent, failed, skipped });
    }

    /* due: every 15 minutes, per project, follow its Notification times */
    const now = saNow();
    const { data: setRows } = await db.from("build3_records").select("code,data").eq("kind", "settings").eq("id", "main").in("code", allCodes);
    const settingsOf = new Map((setRows || []).map((r: any) => [r.code, r.data]));
    const { data: sentRows } = await db.from("build3_sent").select("code,mode").eq("day", td);
    const already = new Set((sentRows || []).map((r: any) => r.code + "|" + r.mode));
    const ran: string[] = [];
    for (const code of allCodes) {
      const cfg = cfgOf(settingsOf.get(code));
      for (const k of ["pick", "tip", "morning", "diary", "friday"]) {
        const c = cfg[k], t = mins(c.t);
        // due from its time for one hour, once a day, so a late or missed run still sends it but a time set later in the day does not fire hours late
        if (!c.on || t < 0 || !Array.isArray(c.d) || !c.d.includes(now.dow) || now.min < t || now.min >= t + 60) continue;
        if (already.has(code + "|" + k)) continue;
        const { error } = await db.from("build3_sent").insert({ code, mode: k, day: td });
        if (error) continue; // another run got there first
        await run(MODE_OF[k], [code]);
        ran.push(k);
      }
      /* stock check: at the count-by time, a reminder to whoever counts (everyone who can change Materials when nobody is chosen),
         and an hour later to the backup. Only on work days and only while nobody has counted today. Opens the count. */
      const st = settingsOf.get(code) || {}, at = mins(st.stockAt || "07:30");
      if (at >= 0 && isWorkDay(td) && (!st.start || st.start <= td)) {
        for (const [k, t] of [["stock", at], ["stock2", at + 60]] as [string, number][]) {
          if (now.min < t || now.min >= t + 60 || already.has(code + "|" + k)) continue;
          const ppl = (people || []).filter((p: any) => p.code === code);
          const who = st.stockWho && ppl.some((p: any) => p.pid === st.stockWho) ? st.stockWho : "";
          const back = who && st.stockBack && st.stockBack !== who && ppl.some((p: any) => p.pid === st.stockBack) ? st.stockBack : "";
          if (k === "stock2" && !back) continue;
          const { data: mrecs } = await db.from("build3_records").select("data").eq("code", code).eq("kind", "mats").eq("deleted", false);
          const daily = (mrecs || []).map((r: any) => r.data).filter((m: any) => m && m.daily && (m.sec || "stock") === "stock");
          if (!daily.length) continue;
          const { error } = await db.from("build3_sent").insert({ code, mode: k, day: td });
          if (error) continue; // another run got there first
          if (daily.some((m: any) => (m.moves || []).some((x: any) => x.t === "count" && x.date === td))) { skipped++; continue; }
          const names = daily.map((m: any) => String(m.name || "")).filter(Boolean);
          if (k === "stock") {
            const to = who ? [who] : ppl.filter((p: any) => areaLevel(p, "mats") >= 2).map((p: any) => p.pid);
            for (const pid of to) await send(code, pid, "Stock check due", "Count " + list(names, 3) + " by " + hhmm(at) + ". Tap to start.", "stockcheck");
          } else {
            const wn = String(ppl.find((p: any) => p.pid === who)?.name || "The counter").split(" ")[0];
            await send(code, back, "Stock check not done", wn + " has not counted yet. Can you do today's stock check?", "stockcheck");
          }
          ran.push(k);
        }
      }
      /* quiet hours are over: deliver what waited. More than 3 for one person become one summary */
      if (!inQuiet(cfg.quiet, now)) {
        const { data: rows } = await db.from("build3_held").select("id,pids,payload").eq("code", code).order("id", { ascending: true }).limit(200);
        if (rows && rows.length) {
          const per = new Map<string, any[]>();
          for (const r of rows) for (const pid of r.pids || []) (per.get(pid) || per.set(pid, []).get(pid)!).push(r.payload);
          for (const [pid, ps] of per) {
            if (ps.length > 3) await sendRaw(code, pid, JSON.stringify({ title: ps.length + " updates while it was quiet", body: "Open the app to read them.", open: "inbox" }), 86400);
            else for (const p of ps) await sendRaw(code, pid, JSON.stringify(p), 86400);
            held += ps.length;
          }
          await db.from("build3_held").delete().in("id", rows.map((r: any) => r.id));
        }
      }
    }
    return json({ mode, ran, sent, failed, skipped, delivered: held });
  } catch (e: any) {
    return json({ error: String(e?.message || e) }, 500);
  }
});
