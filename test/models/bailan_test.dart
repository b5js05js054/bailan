import 'dart:io';

import 'package:baocode/main.dart';
import 'package:baocode/models/model_provider.dart';
import 'package:baocode/models/model_providers.dart';
import 'package:baocode/models/proxy/translate/openai_chat_response.dart';
import 'package:baocode/platform/data_dir.dart';
import 'package:baocode/settings/user_settings.dart';
import 'package:baocode/workspace/preference_store.dart';
import 'package:baocode/workspace/workspace.dart';
import 'package:flutter_test/flutter_test.dart';

import '../workspace_test.dart' show claude;

void main() {
  test(
    'desktop startup ignores old manual providers without erasing them',
    () async {
      final dir = await Directory.systemTemp.createTemp('bailan-test');
      final files = SettingsFiles(DataDirectory(dir.path));
      addTearDown(() async {
        files.dispose();
        await dir.delete(recursive: true);
      });
      await files.load();
      await files.settings.update(ModelProviders.providersKey, [
        const ModelProvider(
          id: 'old',
          name: 'Old',
          baseUrl: 'https://old.invalid',
          models: [ProviderModel(id: 'm')],
        ).toJson(),
      ]);
      await files.settings.update(ModelProviders.defaultKey, '@old/m');
      final previous = ModelProviders.current;
      followSettingsFiles(files);
      addTearDown(() {
        ModelProviders.current.relay?.dispose();
        ModelProviders.current.dispose();
        ModelProviders.current = previous;
      });
      final models = ModelProviders.current;
      expect(models.enabled, isEmpty);
      expect(models.builtinAvailable, isFalse);
      expect(models.defaultModel, isNull);
      expect(files.settings[ModelProviders.providersKey], isNotEmpty);
      final workspace = Workspace(
        kernels: [claude],
        preferences: MemoryPreferenceStore({
          'settings': {'model': '@old/m'},
        }),
      );
      addTearDown(workspace.dispose);
      await workspace.load();
      expect(workspace.newAgentModel, isNull);
    },
  );

  test('relay stream errors cannot finish as successful empty tool turns', () {
    final translator = OpenAIChatResponseTranslator({'stream': true});
    final frames = [
      ...translator.convert('data: {"error":{"message":"quota exhausted"}}'),
      ...translator.convert('data: [DONE]'),
    ].join();
    expect(frames, contains('event: error'));
    expect(frames, contains('quota exhausted'));
    expect(frames, isNot(contains('message_stop')));
  });
}
