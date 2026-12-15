import 'dart:io';

import 'package:baocode/l10n/l10n.dart';
import 'package:baocode/main.dart' show followSettingsFiles;
import 'package:baocode/models/bailan_relay.dart';
import 'package:baocode/models/model_provider.dart';
import 'package:baocode/models/model_providers.dart';
import 'package:baocode/models/model_welcome.dart';
import 'package:baocode/models/secret_store.dart';
import 'package:baocode/platform/data_dir.dart';
import 'package:baocode/settings/app_locale.dart';
import 'package:baocode/settings/app_settings.dart';
import 'package:baocode/settings/pages/bailan_account_page.dart';
import 'package:baocode/settings/pages/settings_dropdown.dart';
import 'package:baocode/settings/settings_dialog.dart';
import 'package:baocode/settings/user_settings.dart';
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

  @override
  bool get signedIn => true;
}

void main() {
  testWidgets(
    'the default-model menu distinguishes duplicate relay labels and preserves IDs',
    (tester) async {
      tester.view.physicalSize = const Size(1000, 1200);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final relay = _Relay();
      relay.provider = const ModelProvider(
        id: BailanRelay.id,
        name: 'BaiLan',
        protocol: ProviderProtocol.openaiChat,
        baseUrl: 'https://relay.invalid/api/v1',
        roles: ProviderRoles(main: 'one'),
        modelsOrdered: true,
        models: [
          ProviderModel(id: 'one', label: 'Shared label'),
          ProviderModel(id: 'two', label: 'Shared label'),
        ],
      );
      final values = <String, Object?>{};
      final changes = ChangeNotifier();
      final store = ModelProviders(
        read: (key) => values[key],
        write: (key, value) async {
          values[key] = value;
          changes.notifyListeners();
        },
        changes: changes,
        relay: relay,
      );
      addTearDown(() {
        store.dispose();
        relay.dispose();
        changes.dispose();
      });
      await tester.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(),
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: Scaffold(body: BailanAccountPage(store: store)),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.byType(SettingsDropdown), findsOneWidget);
      await tester.tap(find.byType(SettingsDropdown));
      await tester.pumpAndSettle();
      expect(find.bySemanticsLabel('Shared label (one)'), findsOneWidget);
      expect(find.bySemanticsLabel('Shared label (two)'), findsOneWidget);
      expect(find.bySemanticsLabel('Shared label'), findsNothing);
      await tester.tap(find.bySemanticsLabel('Shared label (two)'));
      await tester.pumpAndSettle();
      expect(store.defaultModel, '@bailan/two');
      final dropdown = tester.widget<SettingsDropdown>(
        find.byType(SettingsDropdown),
      );
      expect(dropdown.current, 'Shared label (two)');
      expect(dropdown.semanticLabel, contains('Shared label (two)'));
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'model setup opens the relay account instead of adding a provider',
    (tester) async {
      final temp = Directory.systemTemp.createTempSync('account-ui');
      final files = SettingsFiles(DataDirectory(temp.path));
      addTearDown(() {
        files.dispose();
        temp.deleteSync(recursive: true);
      });
      followSettingsFiles(files);
      final app = AppSettings(locale: AppLocale(), files: files);
      SettingsSection? opened;
      await tester.pumpWidget(
        MaterialApp(
          home: Builder(
            builder: (context) =>
                app.buildPage(context, SettingsSection.models),
          ),
        ),
      );
      expect(find.text('Sign in with browser'), findsOneWidget);
      expect(find.textContaining('API Key'), findsNothing);
      await showModelWelcome(
        tester.element(find.text('Sign in with browser')),
        openSettings: (section) => opened = section,
      );
      expect(opened, SettingsSection.models);
    },
  );
}
