/**
 * Volatility per strike from the last NSE close (public.option_vols). The app reads
 * the same function (app/lib/services/option_vol_service.dart): both sides must pick
 * the same number, or an order fills at a price the screen never showed.
 */

/** Expiry YYYY-MM-DD, strike, volatility. */
export interface VolPoint {
  e: string;
  k: number;
  v: number;
}

/** Used when NSE has no recent close to read a volatility from (SENSEX, new listings). */
export const FLAT_VOL = 0.25;

/** The strike's own volatility, else the nearest strike of the same expiry (the lower on a tie). */
export function pickVol(points: VolPoint[], expiry: string | null | undefined, strike: number): number {
  const day = String(expiry ?? "").slice(0, 10);
  let best: VolPoint | null = null;
  for (const p of points) {
    if (p.e !== day) continue;
    const gap = Math.abs(p.k - strike) - (best ? Math.abs(best.k - strike) : Infinity);
    if (gap < 0 || (gap === 0 && best && p.k < best.k)) best = p;
  }
  return best?.v ?? FLAT_VOL;
}

const TTL_MS = 10 * 60 * 1000;
const cache = new Map<string, { at: number; points: VolPoint[] }>();

/**
 * Loads one underlying's volatilities. A failed read keeps the last good ones.
 * The order functions pass the person: people on an app older than 2.1.4 get none
 * (public.option_vols_for), so their orders fill at the flat price their screen shows.
 */
export async function loadVols(
  underlying: string,
  read: (underlying: string) => PromiseLike<unknown>,
  userId = "",
): Promise<VolPoint[]> {
  const key = `${userId}|${underlying}`;
  const hit = cache.get(key);
  if (hit && Date.now() - hit.at < TTL_MS) return hit.points;
  try {
    const data = await read(underlying);
    if (Array.isArray(data)) {
      // None is not kept for a person: their app may start showing the new price any moment.
      if (data.length > 0 || !userId) cache.set(key, { at: Date.now(), points: data as VolPoint[] });
      return data as VolPoint[];
    }
  } catch (e) {
    console.log(`[option_vol] ${underlying}: ${e instanceof Error ? e.message : String(e)}`);
  }
  return hit?.points ?? [];
}

/** Reader for functions that have no database client of their own. */
export async function readVolsOverRest(underlying: string): Promise<unknown> {
  const key = Deno.env.get("SUPABASE_ANON_KEY") ?? "";
  const r = await fetch(`${Deno.env.get("SUPABASE_URL")}/rest/v1/rpc/option_vols`, {
    method: "POST",
    headers: { apikey: key, Authorization: `Bearer ${key}`, "Content-Type": "application/json" },
    body: JSON.stringify({ p_underlying: underlying }),
    signal: AbortSignal.timeout(3000),
  });
  if (!r.ok) throw new Error(`HTTP ${r.status}`);
  return await r.json();
}
