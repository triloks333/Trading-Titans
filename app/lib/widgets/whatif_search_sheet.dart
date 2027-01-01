import 'dart:async';

import 'package:flutter/material.dart';

import '../core/theme.dart';
import '../services/whatif_service.dart';
import 'empty_state.dart';

/// Search over everything the simulator has a history for on one market. Opens
/// on that market's best-known names, so there is something to tap at once.
class WhatIfSearchSheet extends StatefulWidget {
  const WhatIfSearchSheet({super.key, required this.market, required this.marketName, required this.service, this.note});

  final String market;
  final String marketName;
  final WhatIfService service;

  /// What this market can't cover, shown under the search box.
  final String? note;

  @override
  State<WhatIfSearchSheet> createState() => _WhatIfSearchSheetState();
}

class _WhatIfSearchSheetState extends State<WhatIfSearchSheet> {
  final _query = TextEditingController();
  Timer? _debounce;
  List<WhatIfHit>? _hits;
  WhatIfFailure? _failure;

  @override
  void initState() {
    super.initState();
    _search();
  }

  @override
  void dispose() {
    _query.dispose();
    _debounce?.cancel();
    super.dispose();
  }

  void _onChanged(String _) {
    setState(() {
      _hits = null;
      _failure = null;
    });
    _debounce?.cancel();
    _debounce = Timer(const Duration(milliseconds: 350), _search);
  }

  Future<void> _search() async {
    final q = _query.text.trim();
    if (_failure != null) setState(() => _failure = null);
    try {
      final hits = await widget.service.search(q, widget.market);
      if (mounted && q == _query.text.trim()) setState(() => _hits = hits);
    } on WhatIfFailure catch (e) {
      if (mounted && q == _query.text.trim()) setState(() => _failure = e);
    }
  }

  @override
  Widget build(BuildContext context) => Padding(
        padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(context).bottom),
        child: SizedBox(
          height: MediaQuery.sizeOf(context).height * 0.75,
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(AppSpacing.lg, 10, 6, 4),
              child: Row(children: [
                Expanded(child: Text(widget.marketName, style: AppFonts.sans(size: 18, weight: FontWeight.w700, color: AppColors.ink))),
                IconButton(tooltip: 'Close', icon: Icon(Icons.close_rounded, color: AppColors.ink3), onPressed: () => Navigator.pop(context)),
              ]),
            ),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: AppSpacing.lg),
              child: TextField(
                controller: _query,
                onChanged: _onChanged,
                textInputAction: TextInputAction.search,
                style: AppFonts.sans(size: 15, color: AppColors.ink),
                decoration: InputDecoration(hintText: 'Search by name or symbol', prefixIcon: Icon(Icons.search_rounded, size: 20, color: AppColors.ink4)),
              ),
            ),
            if (widget.note != null)
              Padding(
                padding: const EdgeInsets.fromLTRB(AppSpacing.lg, 8, AppSpacing.lg, 0),
                child: Text(widget.note!, style: AppFonts.sans(size: 12, color: AppColors.ink4)),
              ),
            const SizedBox(height: 8),
            Expanded(child: _body()),
          ]),
        ),
      );

  Widget _body() {
    final failure = _failure, hits = _hits, q = _query.text.trim();
    if (failure != null) {
      return EmptyState(icon: Icons.cloud_off_rounded, title: 'Search didn\'t work', message: failure.message, actionLabel: 'Try again', onAction: _search);
    }
    if (hits == null) return const Center(child: CircularProgressIndicator());
    if (hits.isEmpty) {
      return EmptyState(
        icon: Icons.search_off_rounded,
        title: 'No results',
        message: 'Nothing in ${widget.marketName} matches "$q" and has a price history.',
        actionLabel: 'Clear search',
        onAction: () {
          _query.clear();
          _onChanged('');
        },
      );
    }
    return ListView.separated(
      padding: const EdgeInsets.fromLTRB(AppSpacing.lg, 0, AppSpacing.lg, AppSpacing.lg),
      itemCount: hits.length,
      separatorBuilder: (_, _) => const Divider(),
      itemBuilder: (context, i) {
        final h = hits[i], label = whatIfTicker(h.symbol);
        return ListTile(
          contentPadding: EdgeInsets.zero,
          leading: WhatIfBadge(symbol: h.symbol),
          title: Text(h.name, maxLines: 1, overflow: TextOverflow.ellipsis, style: AppFonts.sans(size: 14, weight: FontWeight.w600, color: AppColors.ink)),
          subtitle: Text(h.place == null ? label : '$label · ${h.place}', style: AppFonts.mono(size: 12, color: AppColors.ink4)),
          onTap: () => Navigator.pop(context, h),
        );
      },
    );
  }
}

/// A symbol without the parts only the price source needs: LUCK.KA is LUCK,
/// PEPE24478-USD is PEPE, GC=F is GOLD.
String whatIfTicker(String symbol) =>
    const {'GC=F': 'GOLD', 'SI=F': 'SILVER', 'CL=F': 'CRUDE', 'NG=F': 'NATGAS', 'HG=F': 'COPPER'}[symbol] ??
    symbol.replaceFirst(RegExp(r'\d*-USD$'), '').replaceFirst(RegExp(r'\.[A-Z]+$'), '').replaceFirst('^', '');

/// Round initials badge, used in the picker and the search list.
class WhatIfBadge extends StatelessWidget {
  const WhatIfBadge({super.key, required this.symbol});
  final String symbol;

  @override
  Widget build(BuildContext context) {
    final t = whatIfTicker(symbol);
    return Container(
      width: 40,
      height: 40,
      alignment: Alignment.center,
      decoration: BoxDecoration(color: AppColors.goldPale, shape: BoxShape.circle, border: Border.all(color: AppColors.goldBorder)),
      child: Text(t.length > 2 ? t.substring(0, 2) : t, style: AppFonts.sans(size: 12, weight: FontWeight.w700, color: AppColors.goldDeep)),
    );
  }
}
