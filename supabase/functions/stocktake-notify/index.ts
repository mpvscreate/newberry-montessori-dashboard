import { createClient } from "npm:@supabase/supabase-js@2";
import webpush from "npm:web-push@3.6.7";
import { dueCounts, saDay, workDay } from "./due.ts";

// Newberry Stock take: one reminder a work day on each phone that asked for it, while a count is due or late.
// Called every 15 minutes by the database scheduler with the cron key. NOT DEPLOYED YET, see stocktake-reminders.sql.
const db = createClient(Deno.env.get("SUPABASE_URL")!, Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!, { auth: { persistSession: false } });
const json = (o: unknown, s = 200) => new Response(JSON.stringify(o), { status: s, headers: { "Content-Type": "application/json" } });
const NAME: Record<string, string> = { maintenance: "Maintenance", cleaning: "Cleaning", garden: "Garden" };

Deno.serve(async (req: Request) => {
  try {
    const { data: sec } = await db.from("build3_secrets").select("k,v").in("k", ["cron_key", "vapid_public", "vapid_private"]);
    const m: Record<string, string> = Object.fromEntries((sec || []).map((r: any) => [r.k, r.v]));
    if (!m.cron_key || req.headers.get("x-cron-key") !== m.cron_key) return json({ error: "denied" }, 403);
    if (!m.vapid_public || !m.vapid_private) return json({ error: "no push keys" }, 500);
    webpush.setVapidDetails("https://newberry-stocktake.vercel.app", m.vapid_public, m.vapid_private);
    const now = Date.now(), today = saDay(now), hm = new Date(now + 72e5).toISOString().slice(11, 16);
    if (!workDay(today)) return json({ sent: 0 });
    const mins = (t: string) => +t.slice(0, 2) * 60 + +t.slice(3);
    const { data: subs, error } = await db.from("stocktake_push").select("endpoint,p256dh,auth,at_time,told,stocktake_sessions(org,dept)");
    if (error) throw error;
    const { data: acc, error: e2 } = await db.from("stocktake_access").select("org,dept,code").not("code", "is", null);
    if (e2) throw e2;
    const kept: Record<string, any[]> = {};
    const rowsOf = async (code: string) => {
      if (kept[code]) return kept[code];
      const rows: any[] = [];
      for (let from = 0; ; from += 1000) {
        const { data, error } = await db.from("stocktake_items").select("id:item_id,kind,data,deleted").eq("code", code).order("item_id").range(from, from + 999);
        if (error) throw error;
        rows.push(...(data || []));
        if (!data || data.length < 1000) return kept[code] = rows;
      }
    };
    let sent = 0, failed = 0;
    for (const s of (subs || []) as any[]) {
      const over = mins(hm) - mins(s.at_time), who = s.stocktake_sessions;
      if (s.told === today || over < 0 || over > 180 || !who) continue;
      const due = [];
      for (const a of (acc || []).filter((a: any) => a.org === who.org && a.dept !== "manager" && (who.dept === "manager" || a.dept === who.dept)))
        due.push(...dueCounts(await rowsOf(a.code), today, who.dept === "manager" ? NAME[a.dept] : ""));
      if (!due.length) continue;
      // claim the day first, so two runs at the same time never send twice
      const { data: mine } = await db.from("stocktake_push").update({ told: today }).eq("endpoint", s.endpoint).or("told.is.null,told.neq." + today).select("endpoint");
      if (!mine?.length) continue;
      const body = due.slice(0, 3).map((d) => d.text).join(", ") + (due.length > 3 ? " and " + (due.length - 3) + " more" : "") + ".";
      try { await webpush.sendNotification({ endpoint: s.endpoint, keys: { p256dh: s.p256dh, auth: s.auth } }, JSON.stringify({ title: due.some((d) => d.late) ? "Stock count is late" : "Stock count is due", body, n: due.length }), { TTL: 28800 }); sent++; }
      catch (e: any) { failed++; if (e?.statusCode === 404 || e?.statusCode === 410) await db.from("stocktake_push").delete().eq("endpoint", s.endpoint); }
    }
    return json({ sent, failed });
  } catch (e: any) {
    return json({ error: String(e?.message || e) }, 500);
  }
});
