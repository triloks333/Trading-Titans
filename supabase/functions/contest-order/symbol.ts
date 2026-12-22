// The quotes_cache key for a contest symbol. Indian stocks are stored bare
// (RELIANCE), so exchange prefixes and series suffixes from search results are
// removed; crypto is upper-cased with any INR/USDT quote currency removed.
// US tickers keep their class suffix in the stored form (BRK-B).
export const CONTEST_MARKETS = ["stock", "us_stock", "crypto"];

export function contestSymbolKey(raw: string, market: string): string {
  let s = (raw || "").toUpperCase().trim();
  if (!s) return "";
  if (market === "crypto") {
    s = s.replace(/[-/_]?(INR|USDT)$/, "");
    return /^[A-Z0-9]{1,15}$/.test(s) ? s : "";
  }
  if (market === "us_stock") {
    s = s.replace(/\.([A-Z])$/, "-$1");
    return /^[A-Z]{1,6}(-[A-Z]{1,2})?$/.test(s) ? s : "";
  }
  if (s.startsWith("NSE:") || s.startsWith("BSE:")) s = s.slice(4);
  if (s.endsWith("-EQ")) s = s.slice(0, -3);
  if (s.endsWith(".NS") || s.endsWith(".BO")) s = s.slice(0, -3);
  return /^[A-Z0-9&_-]{1,30}$/.test(s) ? s : "";
}
