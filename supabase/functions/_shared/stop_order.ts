/// Rules for stop-loss orders (SL and SL-M).
///
/// A stop sleeps until the price reaches its trigger: a sell stop when the price
/// falls to it, a buy stop when it rises to it. SL-M then fills at the market;
/// SL becomes a normal limit order. The engine looks once a minute, so a fill can
/// land past the trigger, as a real SL-M can in a fast market.

export function stopReached(side: string, trigger: number, price: number): boolean {
  return side === "sell" ? price <= trigger : price >= trigger;
}

/// Why this stop cannot be accepted, or null when it can. `price` is the last
/// known price; `limit` is null for SL-M.
export function stopProblem(
  side: string,
  trigger: number,
  price: number,
  limit: number | null,
): string | null {
  if (!Number.isFinite(trigger) || trigger <= 0) return "Enter a trigger price above zero.";
  if (price > 0 && stopReached(side, trigger, price)) {
    return side === "sell"
      ? "The trigger price must be below the current price for a sell stop-loss."
      : "The trigger price must be above the current price for a buy stop order.";
  }
  if (limit != null) {
    if (side === "sell" && limit > trigger) return "For a sell stop-loss, the limit price can't be above the trigger price.";
    if (side === "buy" && limit < trigger) return "For a buy stop order, the limit price can't be below the trigger price.";
  }
  return null;
}
