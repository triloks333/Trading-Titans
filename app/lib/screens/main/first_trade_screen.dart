import 'package:flutter/material.dart';

import '../../core/theme.dart';
import '../../services/currency_service.dart';
import '../../widgets/auth_kit.dart';
import '../auth/first_trade_flow.dart';

/// The onboarding's guided first trade, opened again from the home card for
/// users who skipped it. Pops `true` when they bought, `false` otherwise.
class FirstTradeScreen extends StatelessWidget {
  const FirstTradeScreen({super.key});

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: SafeArea(
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(20, AppSpacing.md, 20, 0),
            child: Row(children: [
              AuthIconButton(
                icon: Icons.close_rounded,
                label: 'Close',
                onTap: () => Navigator.of(context).pop(false),
              ),
            ]),
          ),
          Expanded(
            child: FirstTradeFlow(
              markets: CurrencyService.instance.preferredMarkets,
              fromHome: true,
              onFinish: ({required bool traded}) => Navigator.of(context).pop(traded),
            ),
          ),
        ]),
      ),
    );
  }
}
