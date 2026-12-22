/// Brokerage, taxes and fees on an order, and the share count an amount buys.
/// Shared so place-order's cash check and the engine's fill use the same sums.

export interface Charges {
  brokerage: number;
  stamp_duty: number;
  tax_charges: number;
  total_charges: number;
}

export function computeCharges(
  cfg: Record<string, number>,
  itype: string,
  side: string,
  quantity: number,
  price: number,
): Charges {
  const g = (k: string, d: number) => (cfg && cfg[k] != null ? Number(cfg[k]) : d);
  const totalValue = price * quantity;
  let brokerage = 0, stampDuty = 0, stt = 0, exchange = 0;
  if (itype === "EQUITY") {
    brokerage = Math.min(totalValue * g("equity_brokerage_rate", 0.0005), g("equity_brokerage_max", 20));
    if (side === "buy") stampDuty = totalValue * g("stamp_duty_delivery", 0.00015);
    stt = totalValue * g("stt_delivery", 0.001);
    exchange = totalValue * g("exchange_delivery", 0.0000322);
  } else if (itype === "FUTURE") {
    brokerage = g("fo_brokerage_flat", 20);
    if (side === "buy") stampDuty = totalValue * g("stamp_duty_futures", 0.00002);
    if (side === "sell") stt = totalValue * g("stt_futures_sell", 0.000125);
    exchange = totalValue * g("exchange_futures", 0.000019);
  } else if (itype === "OPTION") {
    brokerage = g("fo_brokerage_flat", 20);
    if (side === "buy") stampDuty = totalValue * g("stamp_duty_options", 0.00003);
    if (side === "sell") stt = totalValue * g("stt_options_sell", 0.000625);
    exchange = totalValue * g("exchange_options", 0.00053);
  }
  const clearing = totalValue * g("clearing_fee_rate", 0.000002);
  const sebi = totalValue * g("sebi_regulatory_fee_rate", 0.000001);
  const turnover = totalValue * g("turnover_tax_rate", 0.000001);
  const dp = (itype === "EQUITY" && side === "sell") ? g("dp_charges_flat", 13.5) : 0;
  const otherFee = g("other_broker_fee_flat", 0);
  const gst = (brokerage + exchange + clearing + sebi + turnover + otherFee) * g("gst_rate", 0.18);
  const taxCharges = stt + exchange + gst + clearing + sebi + turnover;
  const totalCharges = brokerage + stampDuty + taxCharges + dp + otherFee;
  const r = (n: number) => Math.round(n * 100) / 100;
  return { brokerage: r(brokerage), stamp_duty: r(stampDuty), tax_charges: r(taxCharges), total_charges: r(totalCharges) };
}

/// Only the Indian market carries charges in this simulator.
export function chargesFor(
  cfg: Record<string, number>,
  market: string,
  itype: string,
  side: string,
  quantity: number,
  priceInr: number,
): Charges {
  return market === "stock"
    ? computeCharges(cfg, itype, side, quantity, priceInr)
    : { brokerage: 0, stamp_duty: 0, tax_charges: 0, total_charges: 0 };
}

/// Shares that `amountInr` buys, with charges coming out of the amount. Rounded
/// down, so shares plus charges never cost more than the amount.
export function quantityForAmount(
  cfg: Record<string, number>,
  market: string,
  amountInr: number,
  priceInr: number,
): number {
  if (!(amountInr > 0) || !(priceInr > 0)) return 0;
  const charges = chargesFor(cfg, market, "EQUITY", "buy", amountInr / priceInr, priceInr).total_charges;
  // Crypto needs more digits: a millionth of a bitcoin is worth several rupees.
  const unit = market === "crypto" ? 1e8 : 1e6;
  const q = Math.floor(((amountInr - charges) / priceInr) * unit) / unit;
  return q > 0 ? q : 0;
}
