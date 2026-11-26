// Sends "you lost the game" style push notifications for new game events.
// Called every minute by a database timer; respects each game's quiet hours.
import { createClient } from "npm:@supabase/supabase-js@2";
import webpush from "npm:web-push@3.6.7";

const sb = createClient(Deno.env.get("SUPABASE_URL")!, Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!);

function isQuiet(g: { quiet_start: number; quiet_end: number; tz: string }) {
  const hour = Number(new Intl.DateTimeFormat("en-GB", { hour: "numeric", hourCycle: "h23", timeZone: g.tz }).format(new Date()));
  return g.quiet_start > g.quiet_end
    ? hour >= g.quiet_start || hour < g.quiet_end
    : hour >= g.quiet_start && hour < g.quiet_end;
}

Deno.serve(async (req) => {
  const { data: sec } = await sb.from("app_secrets").select("key,value");
  const S = Object.fromEntries((sec ?? []).map((r) => [r.key, r.value]));
  if (!S.cron_secret || req.headers.get("x-cron-secret") !== S.cron_secret) {
    return new Response("unauthorised", { status: 401 });
  }
  webpush.setVapidDetails("mailto:orb-game@users.noreply.github.com", S.vapid_public, S.vapid_private);

  const { data: evs } = await sb.from("events").select("id,group_id,kind,actor").eq("pushed", false).order("id").limit(100);
  if (!evs?.length) return Response.json({ sent: 0 });

  const gids = [...new Set(evs.map((e) => e.group_id))];
  const { data: groups } = await sb.from("groups").select("id,quiet_start,quiet_end,tz").in("id", gids);
  const { data: players } = await sb.from("players").select("id,group_id,name").in("group_id", gids);
  const { data: subs } = await sb.from("push_subs").select("endpoint,player,p256dh,auth")
    .in("player", (players ?? []).map((p) => p.id));

  let sent = 0;
  const done: number[] = [];
  for (const e of evs) {
    const g = groups?.find((x) => x.id === e.group_id);
    if (!g) { done.push(e.id); continue; }
    if (isQuiet(g)) continue; // held until the morning

    const members = (players ?? []).filter((p) => p.group_id === e.group_id).map((p) => p.id);
    const others = members.filter((id) => id !== e.actor);
    const name = (players ?? []).find((p) => p.id === e.actor)?.name || "Someone";
    let to: string[] = [], title = "", body = "";
    switch (e.kind) {
      case "cashed": to = others; title = "You lost the game"; body = "Someone cashed in. Your pot blew away."; break;
      case "caught": to = others; title = `${name} has lost the game`; body = "They cashed in with a ball waiting."; break;
      case "exploded": to = e.actor ? [e.actor] : []; title = "Your orb went off!"; body = "You left it too long. It cost you points and bounced to someone else."; break;
      case "joined": to = others; title = `${name} joined the game`; body = "Another player for the orb."; break;
      case "ended": to = members; title = "The round is over"; body = "Open Orb to see who won."; break;
      case "started": to = members; title = "The game has started"; body = "Now try to forget about it."; break;
    }
    for (const s of (subs ?? []).filter((s) => to.includes(s.player))) {
      try {
        await webpush.sendNotification(
          { endpoint: s.endpoint, keys: { p256dh: s.p256dh, auth: s.auth } },
          JSON.stringify({ title, body, tag: e.kind }),
          { TTL: 86400 },
        );
        sent++;
      } catch (err) {
        const code = (err as { statusCode?: number }).statusCode;
        if (code === 404 || code === 410) await sb.from("push_subs").delete().eq("endpoint", s.endpoint);
        else console.error("push failed", code, String(err));
      }
    }
    done.push(e.id);
  }
  if (done.length) await sb.from("events").update({ pushed: true }).in("id", done);
  return Response.json({ sent, events: done.length });
});
