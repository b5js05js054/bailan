import 'package:baocode/ide/ide_button.dart';
import 'package:baocode/l10n/l10n.dart';
import 'package:baocode/models/bailan_relay.dart';
import 'package:baocode/models/bailan_shop.dart';
import 'package:baocode/models/model_providers.dart';
import 'package:baocode/models/secret_store.dart';
import 'package:baocode/settings/pages/bailan_account_page.dart';
import 'package:baocode/theme/app_theme.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

class _Relay extends BailanRelay {
  _Relay()
    : super(
        origin: Uri.parse('https://relay.invalid'),
        secrets: MemorySecretStore(),
        openBrowser: (_) async => false,
      );

  bool loggedIn = true;
  bool failOrders = false;
  bool empty = false;
  bool unknown = false;
  int reads = 0;
  final purchases = <(int, String?)>[];

  @override
  Future<ShopCatalog> shopCatalog() async {
    reads++;
    return (
      currency: 'CNY',
      products: [
        if (!empty)
          (id: 7, name: '月度包', description: '示例说明', days: 30, price: 5),
      ],
    );
  }

  @override
  Future<List<ShopOrder>> shopOrders() async {
    if (failOrders) throw const RelayError('offline');
    return [
      for (var i = 0; i < 6; i++)
        (name: '历史订单$i', amount: 0, byCard: true, refunded: i == 0),
    ];
  }

  @override
  Future<ShopReceipt> buyPack(int productId, {String? code}) async {
    purchases.add((productId, code));
    if (unknown) throw const RelayError('timeout');
    return (ok: true, message: '已发放月度包');
  }

  @override
  bool get signedIn => loggedIn;

  @override
  Future<void> signOut() async {
    loggedIn = false;
    notifyListeners();
  }
}

void main() {
  late _Relay relay;

  Future<void> mount(WidgetTester tester, {double width = 900}) async {
    tester.view.physicalSize = Size(width, 1500);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    relay = _Relay()
      ..email = 'test@example.invalid'
      ..billingEnabled = true
      ..balance = 8
      ..currency = 'CNY';
    final store = ModelProviders(
      read: (_) => null,
      write: (_, _) async {},
      relay: relay,
    );
    addTearDown(relay.dispose);
    addTearDown(store.dispose);
    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        locale: const Locale('zh'),
        home: Scaffold(body: BailanAccountPage(store: store)),
      ),
    );
    await tester.pumpAndSettle();
  }

  Future<void> press(WidgetTester tester, String text) async {
    await tester.tap(find.text(text));
    await tester.pumpAndSettle();
  }

  testWidgets('shop opens inside the account page and closes on sign out', (
    tester,
  ) async {
    await mount(tester);
    expect(find.text('商城'), findsOneWidget);
    expect(find.text('最近订单'), findsNothing);
    await press(tester, '打开商城');
    expect(find.text('收起商城'), findsOneWidget);
    expect(find.text('最近订单'), findsOneWidget);
    await press(tester, '退出登录');
    expect(find.text('商城'), findsNothing);
    expect(find.text('最近订单'), findsNothing);
  });

  testWidgets('shop confirms the price and retries only reads after purchase', (
    tester,
  ) async {
    await mount(tester);
    expect(relay.reads, 0);
    await press(tester, '打开商城');
    expect(find.text('月度包'), findsOneWidget);
    expect(find.textContaining('30 天免费模型'), findsOneWidget);
    expect(find.textContaining('示例说明'), findsOneWidget);
    expect(find.textContaining('已退款'), findsOneWidget);
    expect(find.text('历史订单4'), findsOneWidget);
    expect(find.text('历史订单5'), findsNothing);
    await press(tester, '余额购买');
    expect(find.textContaining('5.00 CNY'), findsWidgets);
    await press(tester, '取消');
    expect(relay.purchases, isEmpty);
    await press(tester, '余额购买');
    relay.failOrders = true;
    await press(tester, '确认购买');
    expect(find.text('已发放月度包'), findsOneWidget);
    expect(find.text('重试刷新'), findsOneWidget);
    relay.failOrders = false;
    await press(tester, '重试刷新');
    expect(find.text('已发放月度包'), findsOneWidget);
    expect(find.text('重试刷新'), findsNothing);
    expect(relay.purchases, [(7, null)]);
    expect(relay.reads, 3);
  });

  testWidgets(
    'shop allows product codes without enough balance at narrow widths',
    (tester) async {
      await mount(tester, width: 400);
      relay.balance = 0;
      await press(tester, '打开商城');
      final buy = tester.widget<IdeButton>(
        find.widgetWithText(IdeButton, '余额购买'),
      );
      expect(buy.onPressed, isNull);
      await press(tester, '激活码兑换');
      final field = find.byType(TextField);
      expect(tester.widget<TextField>(field).obscureText, isTrue);
      await tester.enterText(field, ' test-code ');
      await press(tester, '确认兑换');
      expect(relay.purchases, [(7, 'test-code')]);
      expect(find.text('已发放月度包'), findsOneWidget);
      await press(tester, '收起商城');
      expect(find.text('月度包'), findsNothing);
      relay.empty = true;
      await press(tester, '打开商城');
      expect(find.text('暂无上架的效益包。'), findsOneWidget);
      expect(find.text('最近订单'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'shop checks orders rather than resubmitting an uncertain charge',
    (tester) async {
      await mount(tester);
      relay.unknown = true;
      await press(tester, '打开商城');
      await press(tester, '余额购买');
      await press(tester, '确认购买');
      expect(find.textContaining('请先核对最近订单'), findsOneWidget);
      await press(tester, '重试刷新');
      expect(relay.purchases, [(7, null)]);
      expect(relay.reads, 2);
    },
  );
}
