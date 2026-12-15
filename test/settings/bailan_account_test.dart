import 'dart:io';

import 'package:baocode/main.dart' show followSettingsFiles;
import 'package:baocode/models/model_welcome.dart';
import 'package:baocode/platform/data_dir.dart';
import 'package:baocode/settings/app_locale.dart';
import 'package:baocode/settings/app_settings.dart';
import 'package:baocode/settings/settings_dialog.dart';
import 'package:baocode/settings/user_settings.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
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
