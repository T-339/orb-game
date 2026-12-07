// Sends "you blew it" style push notifications for new game events.
// Called every minute by a database timer. Each player gets at most ONE notification per run,
// summing up everything since the last one ("You blew it 12 times"). Events older than
// 15 minutes are dropped rather than sent late, and quiet hours hold everything until morning.
import { createClient } from "npm:@supabase/supabase-js@2";
import webpush from "npm:web-push@3.6.7";

const sb = createClient(Deno.env.get("SUPABASE_URL")!, Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!);
const STALE_MS = 15 * 60 * 1000;
// Most important first: a player only hears the top item, with a count of the rest.
const RANK = ["ended", "started", "duel", "truce", "truce_broken", "exploded", "shielded", "caught", "cashed", "truce_over", "joined"];

function isQuiet(g: { quiet_start: number; quiet_end: number; tz: string }) {
  if (g.quiet_start === g.quiet_end) return false;
  const hour = Number(new Intl.DateTimeFormat("en-GB", { hour: "numeric", hourCycle: "h23", timeZone: g.tz }).format(new Date()));
  return g.quiet_start > g.quiet_end
    ? hour >= g.quiet_start || hour < g.quiet_end
    : hour >= g.quiet_start && hour < g.quiet_end;
}

type Ev = { id: number; group_id: string; kind: string; actor: string | null; created_at: string };

Deno.serve(async (req) => {
  const { data: sec } = await sb.from("app_secrets").select("key,value");
  const S = Object.fromEntries((sec ?? []).map((r) => [r.key, r.value]));
  if (!S.cron_secret || req.headers.get("x-cron-secret") !== S.cron_secret) {
    return new Response("unauthorised", { status: 401 });
  }
  webpush.setVapidDetails("mailto:orb-game@users.noreply.github.com", S.vapid_public, S.vapid_private);

  const { data: evs } = await sb.from("events").select("id,group_id,kind,actor,created_at")
    .eq("pushed", false).order("id").limit(2000);
  if (!evs?.length) return Response.json({ sent: 0 });

  const gids = [...new Set(evs.map((e) => e.group_id))];
  const { data: groups } = await sb.from("groups").select("id,quiet_start,quiet_end,tz").in("id", gids);
  const { data: players } = await sb.from("players").select("id,group_id,name").in("group_id", gids);
  const { data: subs } = await sb.from("push_subs").select("endpoint,player,p256dh,auth")
    .in("player", (players ?? []).map((p) => p.id));
  const nameOf = (id: string | null) => (players ?? []).find((p) => p.id === id)?.name || "Someone";

  // collect, per player, what happened to them since the last run
  const inbox = new Map<string, Record<string, Ev[]>>();
  const done: number[] = [];
  const now = Date.now();
  // a shielded player is told their shield held, not that their pot blew away
  const saved = new Set((evs as Ev[]).filter((e) => e.kind === "shielded").map((e) => e.actor + "|" + e.created_at));
  for (const e of evs as Ev[]) {
    const g = groups?.find((x) => x.id === e.group_id);
    if (!g) { done.push(e.id); continue; }
    if (isQuiet(g) && e.kind !== "test_push") continue; // held until the morning (a test you asked for goes straight away)
    done.push(e.id);
    if (now - new Date(e.created_at).getTime() > STALE_MS && e.kind !== "ended") continue; // too old to matter
    const members = (players ?? []).filter((p) => p.group_id === e.group_id).map((p) => p.id);
    const to: string[] = ["exploded", "shielded", "test_push"].includes(e.kind) ? (e.actor ? [e.actor] : [])
      : ["ended", "started"].includes(e.kind) ? members
      : e.kind === "duel" ? [] // filled in below: only the challenged player
      : ["ended", "started", "truce", "truce_broken", "truce_over"].includes(e.kind) ? members
      : ["cashed", "caught", "joined", "parried"].includes(e.kind) ? members.filter((id) => id !== e.actor)
      : [];
    if (e.kind === "duel") {
      const { data: d } = await sb.from("duels").select("target").eq("challenger", e.actor).order("created_at", { ascending: false }).limit(1);
      if (d?.[0]) to.push(d[0].target);
    }
    for (const pid of to) {
      if (e.kind === "cashed" && saved.has(pid + "|" + e.created_at)) continue;
      const box = inbox.get(pid) ?? {};
      (box[e.kind] ??= []).push(e);
      inbox.set(pid, box);
    }
  }

  let sent = 0;
  for (const [pid, box] of inbox) {
    const kind = RANK.find((k) => box[k]?.length);
    if (!kind) continue;
    const list = box[kind], n = list.length, last = list[list.length - 1];
    const others = Object.entries(box).filter(([k]) => k !== kind).reduce((a, [, v]) => a + v.length, 0);
    const more = others ? ` (+${others} more)` : "";
    let title = "", body = "";
    switch (kind) {
      case "ended": title = "The round is over"; body = "Open Spamly Wars to see who won."; break;
      case "started": title = "The game has started"; body = "Now try to forget about it."; break;
      case "test_push": title = "Notifications are working"; body = "This is how Spamly Wars will tell you when something happens to you."; break;
      case "exploded": title = "An orb was waiting for you"; body = "You didn't cash in for a while, so it went off and cost you some points. Orbs are secret until you cash in, so check in now and then."; break;
      case "caught": title = n > 1 ? `${n} players got caught` : `${nameOf(last.actor)} got caught`;
        body = (n > 1 ? "They cashed in with orbs waiting." : "They cashed in with an orb waiting.") + more; break;
      case "shielded": title = "Your shield held!"; body = (n > 1 ? `It saved your pot ${n} times.` : "Someone cashed in, but your shield saved your pot.") + more; break;
      case "cashed": title = n > 1 ? `You blew it ${n} times` : "You blew it";
        body = (n > 1 ? "People keep cashing in. Gusts are hitting your pot." : "Someone cashed in. A gust hit your pot.") + more; break;
      case "truce": title = "TRUCE!"; body = "Nobody cash in until your pot reaches the truce number, or pay for it."; break;
      case "truce_broken": title = `${nameOf(last.actor)} broke the truce!`; body = "They cashed in early and got docked." + more; break;
      case "truce_over": title = `${nameOf(last.actor)} won the truce`; body = "They held their nerve and cashed in first." + more; break;
      case "duel": title = "QUICKDRAW!"; body = `${nameOf(last.actor)} challenges you to a duel. Answer fast or lose the prize.`; break;
      case "parried": title = `${nameOf(last.actor)} parried an orb!`; body = "Their sword blocked it, and now they get to fire back." + more; break;
      case "joined": title = n > 1 ? `${n} players joined` : `${nameOf(last.actor)} joined the game`; body = "Another player for the orb."; break;
    }
    for (const s of (subs ?? []).filter((s) => s.player === pid)) {
      try {
        await webpush.sendNotification(
          { endpoint: s.endpoint, keys: { p256dh: s.p256dh, auth: s.auth } },
          JSON.stringify({ title, body, tag: kind }),
          { TTL: 900 },
        );
        sent++;
      } catch (err) {
        const code = (err as { statusCode?: number }).statusCode;
        if (code === 404 || code === 410) await sb.from("push_subs").delete().eq("endpoint", s.endpoint);
        else console.error("push failed", code, String(err));
      }
    }
  }
  for (let i = 0; i < done.length; i += 500) {
    await sb.from("events").update({ pushed: true }).in("id", done.slice(i, i + 500));
  }
  return Response.json({ sent, events: done.length });
});
