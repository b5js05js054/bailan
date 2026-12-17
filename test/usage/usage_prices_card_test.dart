import 'package:baocode/ide/ide_input.dart';
import 'package:baocode/l10n/app_localizations.dart';
import 'package:baocode/usage/ui/usage_prices_card.dart';
import 'package:baocode/usage/usage_prices.dart';
import 'package:baocode/usage/usage_query.dart';
import 'package:baocode/usage/usage_record.dart';
import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';

UsageCall _call(String upstream, int input) => UsageCall(
  at: DateTime(2026, 12, 17),
  duration: const Duration(seconds: 1),
  status: 200,
  provider: upstream,
  providerName: upstream,
  model: 'x',
  session: 's1',
  input: input,
);

void main() {
  testWidgets('relay price rows stay separate from global prices and costs', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1200, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final prices = UsagePrices({
      '*/x': const ModelPrice(input: 10, output: 20),
    });
    addTearDown(prices.dispose);
    await prices.syncRelay('bailan', const [
      {'id': 'x', 'price_in': 2, 'price_out': 8, 'currency': 'CNY'},
    ]);
    await prices.syncRelay('other', const [
      {'id': 'x', 'price_in': 4, 'price_out': 12, 'currency': 'CNY'},
    ]);
    final summary = UsageSummary.of(
      [
        _call('global', 3000000),
        _call('other', 2000000),
        _call('bailan', 1000000),
      ],
      const UsageFilter(),
      now: DateTime(2026, 12, 17, 1),
      prices: prices,
    );
    await tester.pumpWidget(
      MaterialApp(
        locale: const Locale('en'),
        localizationsDelegates: const [
          AppLocalizations.delegate,
          GlobalMaterialLocalizations.delegate,
          GlobalWidgetsLocalizations.delegate,
          GlobalCupertinoLocalizations.delegate,
        ],
        supportedLocales: AppLocalizations.supportedLocales,
        home: Material(
          child: SingleChildScrollView(
            child: UsagePricesCard(summary: summary, prices: prices),
          ),
        ),
      ),
    );

    final global = find.byKey(const ValueKey('*/x'));
    final relay = find.byKey(const ValueKey('bailan/x'));
    final other = find.byKey(const ValueKey('other/x'));
    expect(global, findsOneWidget);
    expect(relay, findsOneWidget);
    expect(other, findsOneWidget);
    expect(
      find.descendant(of: global, matching: find.text(r'$30.00')),
      findsOneWidget,
    );
    expect(
      find.descendant(of: relay, matching: find.text('¥2.00')),
      findsOneWidget,
    );
    expect(
      find.descendant(of: other, matching: find.text('¥8.00')),
      findsOneWidget,
    );
    final relayInput = tester.widget<IdeInputBox>(
      find.descendant(of: relay, matching: find.byType(IdeInputBox)).first,
    );
    expect(relayInput.placeholder, '2');

    await prices.syncRelay('bailan', const []);
    await tester.pump();
    expect(relay, findsNothing);
    expect(other, findsOneWidget);
    expect(
      find.descendant(of: global, matching: find.text(r'$40.00')),
      findsOneWidget,
    );
    expect(prices.all.keys, ['*/x']);
    await tester.pumpWidget(const SizedBox.shrink());
  });
}
