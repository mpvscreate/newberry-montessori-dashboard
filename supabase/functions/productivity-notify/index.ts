import { createClient } from "npm:@supabase/supabase-js@2";
import webpush from "npm:web-push@3.6.7";
import { message, saDay, workDay } from "./due.ts";

// Newberry Facilities: one reminder a work day on each phone that asked for it, when a need is due today or overdue.
// Called every 15 minutes by the database scheduler with the cron key. See productivity-reminders.sql.
const db = createClient(Deno.env.get("SUPABASE_URL")!, Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!, { auth: { persistSession: false } });
const json = (o: unknown, s = 200) => new Response(JSON.stringify(o), { status: s, headers: { "Content-Type": "application/json" } });

Deno.serve(async (req: Request) => {
  try {
    const { data: sec } = await db.from("build3_secrets").select("k,v").in("k", ["cron_key", "vapid_public", "vapid_private"]);
    const m: Record<string, string> = Object.fromEntries((sec || []).map((r: any) => [r.k, r.v]));
    if (!m.cron_key || req.headers.get("x-cron-key") !== m.cron_key) return json({ error: "denied" }, 403);
    if (!m.vapid_public || !m.vapid_private) return json({ error: "no push keys" }, 500);
    webpush.setVapidDetails("https://newberry-facilities.vercel.app", m.vapid_public, m.vapid_private);
    const now = Date.now(), today = saDay(now), hm = new Date(now + 72e5).toISOString().slice(11, 16);
    if (!workDay(today)) return json({ sent: 0, failed: 0 });
    const mins = (t: string) => +t.slice(0, 2) * 60 + +t.slice(3);
    const { data: subs, error } = await db.from("productivity_push").select("endpoint,p256dh,auth,at_time,who,told,productivity_sessions(org)");
    if (error) throw error;
    const kept: Record<string, any[]> = {};
    const rowsOf = async (org: string) => {
      if (kept[org]) return kept[org];
      const rows: any[] = [];
      for (let from = 0; ; from += 1000) {
        const { data, error } = await db.from("productivity_records").select("id,kind,data,deleted").eq("org", org).in("kind", ["list", "need"]).eq("deleted", false).order("id").range(from, from + 999);
        if (error) throw error;
        rows.push(...(data || []));
        if (!data || data.length < 1000) return kept[org] = rows;
      }
    };
    let sent = 0, failed = 0;
    for (const s of (subs || []) as any[]) {
      const over = mins(hm) - mins(s.at_time);
      if (!s.productivity_sessions || s.told === today || over < 0 || over > 180) continue;
      const msg = message(await rowsOf(s.productivity_sessions.org), today, s.who || "");
      if (!msg) continue;
      // claim the day first, so two runs at the same time never send twice
      const { data: mine } = await db.from("productivity_push").update({ told: today }).eq("endpoint", s.endpoint).or("told.is.null,told.neq." + today).select("endpoint");
      if (!mine?.length) continue;
      try { await webpush.sendNotification({ endpoint: s.endpoint, keys: { p256dh: s.p256dh, auth: s.auth } }, JSON.stringify(msg), { TTL: 28800 }); sent++; }
      catch (e: any) { failed++; if (e?.statusCode === 404 || e?.statusCode === 410) await db.from("productivity_push").delete().eq("endpoint", s.endpoint); }
    }
    return json({ sent, failed });
  } catch (e: any) {
    return json({ error: String(e?.message || e) }, 500);
  }
});
