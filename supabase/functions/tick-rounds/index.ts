// ============================================================
// لمّتنا / Lametna — tick-rounds
// The authoritative clock. Expired rounds and result transitions are
// handled even if every client disconnected. The device clock is never
// trusted: deadlines and scoring are always computed in Postgres.
// Recommended schedule: every 10 seconds (pg_cron) — see DEPLOYMENT.md.
// ============================================================
import { adminClient } from "../_shared/client.ts";
import { assertCronSecret, json, preflight } from "../_shared/cors.ts";

const MAX_PER_TICK = 40;

Deno.serve(async (req) => {
  const pre = preflight(req);
  if (pre) return pre;

  const denied = assertCronSecret(req);
  if (denied) return denied;

  const supabase = adminClient();
  const resolved: string[] = [];
  const advanced: string[] = [];
  const failed: Array<{ id: string; error: string }> = [];

  try {
    const now = new Date().toISOString();
    const { data: due, error } = await supabase
      .from("rounds")
      .select("id, ends_at, game_sessions!inner(status, paused_at)")
      .is("resolved_at", null)
      .lt("ends_at", now)
      .eq("game_sessions.status", "running")
      .is("game_sessions.paused_at", null)
      .order("ends_at", { ascending: true })
      .limit(MAX_PER_TICK);
    if (error) throw error;

    for (const round of due ?? []) {
      const { data, error: rpcError } = await supabase.rpc("resolve_round", { p_round: round.id });
      if (rpcError) failed.push({ id: round.id, error: rpcError.message });
      else if (data?.resolved === true || data?.advanced === true) resolved.push(round.id);
    }

    const { data: transitions, error: transitionError } = await supabase
      .from("rounds")
      .select("id, session_id, next_round_at, game_sessions!inner(status, paused_at)")
      .not("resolved_at", "is", null)
      .not("next_round_at", "is", null)
      .lt("next_round_at", now)
      .eq("game_sessions.status", "running")
      .is("game_sessions.paused_at", null)
      .order("next_round_at", { ascending: true })
      .limit(MAX_PER_TICK);
    if (transitionError) throw transitionError;

    for (const sessionId of new Set((transitions ?? []).map((round) => round.session_id))) {
      const { data, error: rpcError } = await supabase.rpc("advance_round", { p_session: sessionId });
      if (rpcError) failed.push({ id: sessionId, error: rpcError.message });
      else if (data?.advanced === true || data?.game_over === true) advanced.push(sessionId);
    }

    return json({ ok: true, resolved: resolved.length, advanced: advanced.length, failed });
  } catch (e) {
    console.error("tick-rounds failed", e);
    return json({ ok: false, error: String((e as Error).message ?? e) }, 500);
  }
});
