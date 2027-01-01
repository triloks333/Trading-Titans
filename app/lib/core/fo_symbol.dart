/// The share or index an F&O contract is written on.
///
/// Contracts reach the app in three spellings, and every one has to resolve:
///  - `RELIANCE-2026-12-29-2500-CE` (option chain)
///  - `RELIANCE26DEC2500CE`, `NIFTY26D2224500CE`, `RELIANCE26DECFUT` (exchange
///    names, from search)
///  - `RELIANCE 29 Dec 26 FUT`, `RELIANCE DEC FUT` (futures)
///
/// Missing the second one is what showed a ₹4 lakh profit on a ₹247 put: the
/// whole contract name was taken for the share, so the option's own 7 paise
/// premium was used as the share price and a 150 put looked worth ₹149.93.
///
/// Names that start with a digit (360ONE) or contain a dash (BAJAJ-AUTO) are
/// real, so never cut at the first digit or dash. A plain share symbol is
/// returned unchanged.
String foUnderlying(String symbol) {
  var s = symbol.toUpperCase().trim();
  if (s.startsWith('NSE:') || s.startsWith('BSE:')) s = s.substring(4);
  for (final re in _contractForms) {
    final m = re.firstMatch(s);
    if (m != null) return m.group(1)!;
  }
  return s;
}

final _contractForms = [
  RegExp(r'^(.+?)-\d{4}-\d{1,2}-\d{1,2}(?:-.*)?$'),
  RegExp(r'^(\S+)\s.*$'),
  // Monthly, then weekly (month is one character: 1-9, O, N, D).
  RegExp(r'^(.+?)\d{2}(?:JAN|FEB|MAR|APR|MAY|JUN|JUL|AUG|SEP|OCT|NOV|DEC)(?:FUT|\d+(?:\.\d+)?(?:CE|PE))$'),
  RegExp(r'^(.+?)\d{2}[1-9OND]\d{2}\d+(?:\.\d+)?(?:CE|PE)$'),
  RegExp(r'^(.+)-FUT$'),
];

const _months = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'];

/// A strike as NSE prints it: 205, 177.5.
String strikeLabel(double strike) =>
    strike == strike.roundToDouble() ? strike.toStringAsFixed(0) : strike.toString();

/// What a person calls a contract: `WIPRO 29 Dec 205 CE`, `WIPRO 29 Dec FUT`. The
/// year shows only when it is not this one.
String contractName({required String underlying, DateTime? expiry, double? strike, String? optionType, DateTime? now}) {
  final u = switch (underlying) { '^NSEI' => 'NIFTY', '^NSEBANK' => 'BANKNIFTY', '^BSESN' => 'SENSEX', _ => underlying };
  final year = (now ?? DateTime.now()).year;
  return [
    u,
    if (expiry != null) '${expiry.day} ${_months[expiry.month - 1]}${expiry.year == year ? '' : ' ${expiry.year}'}',
    if (optionType == 'CE' || optionType == 'PE') ...[if (strike != null && strike > 0) strikeLabel(strike), optionType!] else 'FUT',
  ].join(' ');
}
