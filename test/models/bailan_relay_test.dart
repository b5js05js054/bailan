import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:baocode/models/bailan_relay.dart';
import 'package:baocode/models/model_providers.dart';
import 'package:baocode/models/proxy/model_proxy.dart';
import 'package:baocode/models/secret_store.dart';
import 'package:baocode/settings/settings_transfer.dart';
import 'package:baocode/settings/user_settings.dart';
import 'package:baocode/usage/usage_prices.dart';
import 'package:baocode/platform/data_dir.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';

import 'proxy/model_proxy_test.dart' show post;

void main() {
  late HttpServer server;
  late Uri origin;
  late BailanRelay relay;
  late SettingsFiles files;
  late ModelProviders store;
  late SecretStore secrets;
  late DateTime clock;
  late List<({String path, String? auth, Map body})> calls;
  late int modelsStatus;
  late int heartbeatStatus;
  late int restoreStatus;
  late bool redirectChat;
  late bool rejectHeartbeat;
  late String challenge;
  late Completer<void> opened;
  late bool cancel;
  late int catalogVersion;
  late List<Map<String, Object?>> extraModels;
  late String? mediaContent;
  late Map<String, Object> billing;
  late Map<String, Object> shopResponse;
  late bool purchased;
  late List<int> callbackResults;

  Future<bool> browser(String url) async {
    final query = Uri.parse(url).queryParameters;
    final redirect = Uri.parse(query['redirect_uri']!);
    expect(redirect.host, '127.0.0.1');
    expect(redirect.path, '/callback');
    challenge = query['code_challenge']!;
    opened.complete();
    if (cancel) return true;
    final client = HttpClient();
    try {
      for (final state in ['wrong', query['state']!]) {
        final request = await client.getUrl(
          redirect.replace(
            queryParameters: {'code': 'one-time', 'state': state},
          ),
        );
        request.followRedirects = false;
        final response = await request.close();
        callbackResults.add(response.statusCode);
        await response.drain<void>();
      }
    } finally {
      client.close();
    }
    return true;
  }

  BailanRelay connect() => BailanRelay(
    origin: origin,
    secrets: secrets,
    openBrowser: browser,
    deviceId: () async => 'test-device',
    now: () => clock,
  );

  setUp(() async {
    HttpOverrides.global = null;
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    origin = Uri.parse('http://127.0.0.1:${server.port}');
    calls = [];
    callbackResults = [];
    modelsStatus = heartbeatStatus = restoreStatus = 200;
    redirectChat = false;
    rejectHeartbeat = cancel = false;
    opened = Completer();
    catalogVersion = 1;
    extraModels = [];
    mediaContent = null;
    billing = {};
    purchased = false;
    shopResponse = {
      'ok': true,
      'message': 'Purchased',
      'balance': 4.5,
      'currency': 'CNY',
      'billing_enabled': true,
    };
    clock = DateTime.utc(2026, 8, 10);
    final dir = await Directory.systemTemp.createTemp('bailan-relay');
    files = SettingsFiles(DataDirectory(dir.path));
    await files.load();
    secrets = MemorySecretStore();
    relay = connect();
    store = ModelProviders.settings(
      files.settings,
      secrets: secrets,
      relay: relay,
    );
    server.listen((request) async {
      final raw = await utf8.decodeStream(request);
      final path = request.uri.path;
      final body = raw.isEmpty ? {} : jsonDecode(raw) as Map;
      calls.add((
        path: path,
        auth: request.headers.value('authorization'),
        body: body,
      ));
      final response = request.response;
      response.headers.contentType = ContentType.json;
      if (path.endsWith('/shop/buy') && shopResponse['ok'] == true) {
        purchased = true;
      }
      final json = switch (path) {
        '/api/user/oauth/token' => {
          'token': 'account-fixture',
          'expires_at': '2026-10-01T00:00:00Z',
          'user': {'email': 'test@example.invalid'},
        },
        '/api/license/restore' ||
        '/api/license/activate' ||
        '/api/license/heartbeat' => {
          'ok': !(rejectHeartbeat && path.endsWith('heartbeat')),
          'token': path.endsWith('restore')
              ? 'wallet-fixture'
              : 'renewed-fixture',
          'token_expires_at': clock
              .add(const Duration(minutes: 12))
              .toIso8601String(),
          'plan_active': purchased || !path.endsWith('restore'),
          if (purchased) 'card_expires_at': '2026-09-09T00:00:00Z',
          'balance': purchased ? 4.5 : 7,
          'billing_enabled': true,
          'currency': 'CNY',
        },
        '/api/license/balance' || '/api/license/redeem' => {
          'ok': true,
          'balance': 12.5,
          'currency': 'CNY',
        },
        '/api/license/shop/products' => {
          'ok': true,
          'currency': 'CNY',
          'items': [
            {'id': 3, 'name': 'Month', 'price': 2.5, 'duration_days': 30},
            {
              'id': 4,
              'name': 'Hidden',
              'price': 2,
              'duration_days': 7,
              'enabled': false,
            },
          ],
        },
        '/api/license/shop/orders' => {
          'ok': true,
          'items': [
            {
              'id': 10,
              'product_id': 3,
              'product_name': 'Month',
              'pay_method': 'card',
              'amount': 0,
              'refunded': true,
              'card_codes': ['not-for-display'],
            },
          ],
        },
        '/api/license/shop/buy' => shopResponse,
        '/api/v1/models' => {
          'data': [
            ...extraModels,
            if (catalogVersion == 1)
              {
                'id': 'z/chat',
                'name': 'First',
                'reasoning_efforts': ['low', 'high'],
                'context_window': 64000,
                'context_options': [32000, 64000],
                'input_modalities': ['text'],
                'max_output': 1024,
                ...billing,
              },
            if (catalogVersion != 0)
              {
                'id': 'a-chat',
                'input_modalities': ['text', 'image'],
              },
          ],
        },
        _ => {
          'error': {'message': 'unexpected path'},
        },
      };
      if (path.endsWith('/models')) response.statusCode = modelsStatus;
      if (path.endsWith('/heartbeat')) response.statusCode = heartbeatStatus;
      if (path.endsWith('/restore')) response.statusCode = restoreStatus;
      if (path == '/api/v1/chat/completions' && redirectChat) {
        response.statusCode = HttpStatus.seeOther;
        response.headers.set(
          HttpHeaders.locationHeader,
          '/unexpected-redirect',
        );
        await response.close();
        return;
      }
      if (path == '/api/v1/chat/completions') {
        response.headers.contentType = ContentType(
          'text',
          'event-stream',
          charset: 'utf-8',
        );
        response.writeln(': keep-alive');
        if (mediaContent case final content?) {
          for (final delta in [
            {'role': 'assistant', 'content': ''},
            {'reasoning_content': 'Generating\n'},
            {'content': content},
            <String, Object?>{},
          ]) {
            response.writeln(
              'data: ${jsonEncode({
                'id': 'chatcmpl-media',
                'object': 'chat.completion.chunk',
                'model': body['model'],
                'choices': [
                  {'index': 0, 'delta': delta, 'finish_reason': delta.isEmpty ? 'stop' : null},
                ],
              })}',
            );
          }
          response.writeln('data: [DONE]');
          await response.close();
          return;
        }
        for (final delta in [
          {
            'tool_calls': [
              {
                'index': 0,
                'id': 'call-x',
                'type': 'function',
                'function': {'name': 'Read', 'arguments': '{"file_'},
              },
            ],
          },
          {
            'tool_calls': [
              {
                'index': 0,
                'function': {'arguments': 'path":"a"}'},
              },
            ],
          },
          <String, Object?>{},
        ]) {
          response.writeln(
            'data: ${jsonEncode({
              'model': 'z/chat',
              'choices': [
                {'index': 0, 'delta': delta, if (delta.isEmpty) 'finish_reason': 'tool_calls'},
              ],
            })}',
          );
        }
        response.writeln('data: [DONE]');
      } else {
        response.write(jsonEncode(json));
      }
      await response.close();
    });
    addTearDown(() async {
      store.dispose();
      relay.dispose();
      files.dispose();
      await server.close(force: true);
      await dir.delete(recursive: true);
    });
  });

  test(
    'the relay catalog keeps media entries and every distinct model ID',
    () async {
      extraModels = [
        {
          'id': 'first-model',
          'name': 'Shared label',
          'input_modalities': ['text'],
        },
        {
          'id': 'second-model',
          'name': 'Shared label',
          'input_modalities': ['text'],
        },
        {
          'id': 'minimax-h3',
          'name': 'MiniMax-H3',
          'input_modalities': ['text'],
        },
        {
          'id': 'gpt-image-2',
          'name': 'GPT Image 2',
          'media_kind': 'image',
          'input_modalities': ['text'],
        },
        {
          'id': 'relay-video',
          'name': 'Video',
          'media_kind': 'video',
          'input_modalities': ['text'],
        },
      ];
      await relay.signIn(acceptHttp: true);
      expect(relay.error, isNull);
      expect(store.proxyModelRefs, [
        '@bailan/first-model',
        '@bailan/second-model',
        '@bailan/minimax-h3',
        '@bailan/gpt-image-2',
        '@bailan/relay-video',
        '@bailan/z/chat',
        '@bailan/a-chat',
      ]);
      expect(relay.provider!.model('gpt-image-2')!.displayName, 'GPT Image 2');
      expect(store.imageModels, isEmpty);
    },
  );

  for (final (kind, id, content) in [
    (
      'image',
      'gpt-image-2',
      '![生成的图片](https://relay.invalid/v1/media/files/image.png)',
    ),
    (
      'video',
      'relay-video',
      '视频已生成：[点击播放或下载](https://relay.invalid/v1/media/files/video.mp4)',
    ),
  ]) {
    test(
      'a media-only $kind catalog can be selected and used through Chat',
      () async {
        catalogVersion = 0;
        extraModels = [
          {
            'id': id,
            'name': 'Media',
            'media_kind': kind,
            'input_modalities': ['text'],
          },
        ];
        mediaContent = content;
        await relay.signIn(acceptHttp: true);
        expect(relay.error, isNull);
        expect(store.defaultModel, '@bailan/$id');
        expect(store.proxyModelRefs, ['@bailan/$id']);
        final model = store.resolve(store.defaultModel)!.$2;
        expect(model.id, id);
        expect(store.imageModels, isEmpty);

        final proxy = ModelProxy(
          provider: store.provider,
          key: store.requestKey,
          findProxy: (_) => 'DIRECT',
        );
        addTearDown(proxy.close);
        final endpoint = await proxy.endpoint('bailan');
        final answer = await post(
          Uri.parse('${endpoint.baseUrl}/v1/messages'),
          {
            'model': model.id,
            'stream': true,
            'max_tokens': 1024,
            'messages': [
              {'role': 'user', 'content': 'Draw a cat'},
            ],
          },
          headers: {'x-api-key': endpoint.token},
        );
        expect(answer.status, 200);
        expect(calls.last.path, '/api/v1/chat/completions');
        expect(calls.last.auth, calls[2].auth);
        expect(calls.last.body['model'], id);
        expect((calls.last.body['messages'] as List).last, {
          'role': 'user',
          'content': 'Draw a cat',
        });
        expect(
          answer.data
              .where((event) => event['type'] == 'content_block_delta')
              .map((event) => event['delta'])
              .whereType<Map>()
              .where((delta) => delta['type'] == 'text_delta')
              .map((delta) => delta['text'])
              .join(),
          content,
        );
        expect(answer.text, contains('"stop_reason":"end_turn"'));
      },
    );
  }

  test('shop requests use the account and return only on-sale packs', () async {
    await expectLater(relay.shopCatalog(), throwsA(isA<RelayError>()));
    expect(calls, isEmpty);
    await relay.signIn(acceptHttp: true);
    expect(calls.where((c) => c.path.contains('/shop/')), isEmpty);
    final account = calls[1].auth;
    final catalog = await relay.shopCatalog();
    expect(catalog.currency, 'CNY');
    expect(catalog.products.single.id, 3);
    expect(catalog.products.single.days, 30);
    expect(catalog.products.single.price, 2.5);
    final order = (await relay.shopOrders()).single;
    expect(order.name, 'Month');
    expect(order.byCard, isTrue);
    expect(order.refunded, isTrue);
    expect(order.toString(), isNot(contains('not-for-display')));
    expect(calls.skip(3).map((c) => c.auth), [account, account]);
    await relay.signOut();
    await expectLater(relay.shopOrders(), throwsA(isA<RelayError>()));
    await expectLater(relay.buyPack(3), throwsA(isA<RelayError>()));
    expect(calls, hasLength(5));
  });

  test('shop balance order is single-flight and restores plan and models', () async {
    await relay.signIn(acceptHttp: true);
    expect(relay.billingEnabled, isTrue);
    final pending = relay.buyPack(3);
    await expectLater(relay.buyPack(3), throwsA(isA<RelayError>()));
    expect((await pending).ok, isTrue);
    expect(calls.skip(3).map((c) => c.path), [
      '/api/license/shop/buy',
      '/api/license/restore',
      '/api/v1/models',
    ]);
    expect(calls[3].auth, calls[1].auth);
    expect(calls[3].body, {
      'product_id': 3,
      'pay_method': 'balance',
      'device_id': 'test-device',
    });
    expect(relay.balance, 4.5);
    expect(relay.planActive, isTrue);
    expect(relay.planExpires?.day, 9);
  });

  test('shop card rejection is not a top-up and preserves the wallet', () async {
    await relay.signIn(acceptHttp: true);
    shopResponse = {'ok': false, 'message': 'Wrong product'};
    await expectLater(relay.buyPack(3, code: '  '), throwsArgumentError);
    final result = await relay.buyPack(3, code: '  pack-one  ');
    expect(result.ok, isFalse);
    expect(result.message, 'Wrong product');
    expect(calls, hasLength(4));
    expect(calls.last.body, {
      'product_id': 3,
      'pay_method': 'card',
      'card_key': 'PACK-ONE',
      'device_id': 'test-device',
    });
    expect(relay.balance, 7);
    expect(relay.planActive, isFalse);
    expect(relay.error, isNull);
  });

  test('shop purchase survives a failed account refresh without rebuying', () async {
    await relay.signIn(acceptHttp: true);
    restoreStatus = 503;
    final receipt = await relay.buyPack(3, code: 'test-code');
    expect(receipt.ok, isTrue);
    expect(receipt.message, 'Purchased');
    expect(relay.planActive, isTrue);
    expect(relay.balance, 4.5);
    expect(relay.error, isNotNull);
    restoreStatus = 200;
    await relay.refresh();
    expect(relay.error, isNull);
    expect(calls.where((c) => c.path.endsWith('/buy')), hasLength(1));
  });

  test('model billing badges follow the relay and refresh independently of names', () async {
    billing = {'ratio': 4, 'category_multiplier': 1.3};
    await relay.signIn(acceptHttp: true);
    final first = store.resolve('@bailan/z/chat')!.$2;
    expect(first.displayName, 'First');
    expect(first.toJson()['categoryMultiplier'], 1.3);
    expect(first.copyWith(enabled: false).toJson()['categoryMultiplier'], 1.3);

    for (final (fields, free, multiplier) in <(Map<String, Object>, bool, num?)>[
      ({'ratio': 4, 'category_multiplier': 0}, false, 0),
      ({'category_multiplier': 0.0125}, false, 0.0125),
      ({'free': true, 'ratio': 4, 'category_multiplier': 1.3}, true, 1.3),
      ({'free': false, 'ratio': 0}, true, null),
      ({'ratio': 1.333}, false, null),
      ({'category_multiplier': -1}, false, null),
      ({'category_multiplier': '0', 'free': 'true'}, false, null),
      ({}, false, null),
    ]) {
      billing = fields;
      await relay.refresh();
      expect(relay.error, isNull);
      final model = store.resolve('@bailan/z/chat')!.$2;
      expect(model.displayName, 'First');
      expect(model.toJson()['free'] == true, free, reason: '$fields');
      expect(model.toJson()['categoryMultiplier'], multiplier, reason: '$fields');
    }
  });

  test('HTTP login requires consent before opening a browser', () async {
    await relay.signIn();
    expect(opened.isCompleted, isFalse);
    expect(calls, isEmpty);
    expect(relay.signedIn, isFalse);
    expect(relay.error, isNotNull);
  });

  test(
    'startup never restores an HTTP session without saved consent',
    () async {
      await secrets.write(
        'bailan.account',
        jsonEncode({
          'origin': origin.origin,
          'token': 'legacy-test-account',
          'expires_at': clock.add(const Duration(days: 1)).toIso8601String(),
          'user': {'email': 'legacy@example.invalid'},
        }),
      );
      await relay.start();
      expect(calls, isEmpty);
      expect(relay.signedIn, isFalse);
    },
  );

  test(
    'a temporary renewal failure is paced and cannot extend the grant',
    () async {
      await relay.signIn(acceptHttp: true);
      final original = await relay.credential();
      heartbeatStatus = 503;
      clock = clock.add(const Duration(minutes: 8));
      expect(await relay.credential(), original);
      expect(await relay.credential(), original);
      expect(
        calls.where((call) => call.path.endsWith('/heartbeat')),
        hasLength(1),
      );
      clock = clock.add(const Duration(minutes: 4));
      await expectLater(relay.credential(), throwsA(isA<RelayError>()));
      expect(relay.provider, isNull);
    },
  );

  test(
    'a failed license restore keeps the signed-in account for retry',
    () async {
      restoreStatus = 503;
      await relay.signIn(acceptHttp: true);
      expect(relay.signedIn, isTrue);
      expect(relay.provider, isNull);
      expect(relay.error, isNotNull);
      restoreStatus = 200;
      await relay.refresh();
      expect(relay.provider?.models, isNotEmpty);
      expect(relay.error, isNull);
      expect(calls.where((call) => call.path.endsWith('/token')), hasLength(1));
    },
  );

  test(
    'PKCE, wallet restore, model capabilities and settings isolation',
    () async {
      await relay.signIn(acceptHttp: true);
      expect(relay.error, isNull);
      expect(callbackResults, [400, 303]);
      expect(calls.map((c) => c.path), [
        '/api/user/oauth/token',
        '/api/license/restore',
        '/api/v1/models',
      ]);
      final verifier = calls.first.body['code_verifier'] as String;
      expect(
        base64Url
            .encode(sha256.convert(utf8.encode(verifier)).bytes)
            .replaceAll('=', ''),
        challenge,
      );
      expect(calls[1].body['device_id'], 'test-device');
      expect(calls[1].auth, 'Bearer account-fixture');
      expect(calls[2].auth, 'Bearer wallet-fixture');
      expect(relay.planActive, isFalse);
      expect(store.defaultModel, '@bailan/z/chat');
      expect(store.proxyModelRefs, ['@bailan/z/chat', '@bailan/a-chat']);
      final model = store.resolve(store.defaultModel)!.$2;
      expect(model.contextOptions, [32000, 64000]);
      expect(model.initialContext, 64000);
      expect(model.images, isFalse);
      expect(model.effortLevels, ['low', 'high']);
      final exported = await SettingsTransfer.export(
        settings: files.settings,
        keybindings: files.keybindings,
        providers: store,
        keys: true,
      );
      expect(exported, isNot(contains('-fixture')));
      expect(await store.key('bailan'), isNull);
      await store.setDefaultModel('@bailan/a-chat');
      expect(store.defaultModel, '@bailan/a-chat');
      final second = connect();
      addTearDown(second.dispose);
      await second.start();
      expect(second.provider?.models.length, 2);
      expect(calls.where((r) => r.path.endsWith('/token')), hasLength(1));
      await second.signOut();
      final third = connect();
      addTearDown(third.dispose);
      await third.start();
      expect(third.signedIn, isFalse);
    },
  );

  test('activation and top-up use different authorizations; renewal is single-flight and fails closed', () async {
    await relay.signIn(acceptHttp: true);
    await relay.activate('abc');
    expect(
      calls.firstWhere((r) => r.path.endsWith('activate')).body['card_key'],
      'ABC',
    );
    expect(relay.planActive, isTrue);
    await relay.redeem('top');
    expect(calls.last.auth, 'Bearer renewed-fixture');
    expect(calls.last.body['topup_code'], 'TOP');
    expect(relay.balance, 12.5);
    clock = clock.add(const Duration(minutes: 15));
    await Future.wait([relay.credential(), relay.credential()]);
    expect(calls.where((r) => r.path.endsWith('heartbeat')), hasLength(1));
    expect(calls.last.body['card_key'], 'ABC');
    rejectHeartbeat = true;
    clock = clock.add(const Duration(minutes: 15));
    await expectLater(relay.credential(), throwsException);
    expect(store.enabled, isEmpty);
    expect(store.defaultModel, isNull);
  });

  test(
    'a changed catalog drops stale defaults; an empty catalog is actionable',
    () async {
      await relay.signIn(acceptHttp: true);
      await store.setDefaultModel('@bailan/z/chat');
      catalogVersion = 2;
      await relay.refresh();
      expect(store.defaultModel, '@bailan/a-chat');
      catalogVersion = 0;
      await relay.refresh();
      expect(store.enabled, isEmpty);
      expect(relay.error, isNotNull);
    },
  );

  test('an empty relay catalog clears previously synced prices', () async {
    final previous = UsagePrices.current;
    final prices = UsagePrices();
    UsagePrices.current = prices;
    addTearDown(() {
      UsagePrices.current = previous;
      prices.dispose();
    });
    billing = {'price_in': 2, 'price_out': 8, 'currency': 'USD'};
    await relay.signIn(acceptHttp: true);
    expect(prices.of(BailanRelay.id, 'z/chat')?.input, 2);

    catalogVersion = 0;
    await relay.refresh();

    expect(relay.provider, isNull);
    expect(relay.error, isNotNull);
    expect(prices.of(BailanRelay.id, 'z/chat'), isNull);
  });

  test('cancel closes the callback without exchanging a code', () async {
    cancel = true;
    final login = relay.signIn(acceptHttp: true);
    await opened.future;
    relay.cancelSignIn();
    await login;
    expect(calls, isEmpty);
    expect(relay.signedIn, isFalse);
  });

  test('the local model proxy streams tools and sends results back to the same relay', () async {
    await relay.signIn(acceptHttp: true);
    final proxy = ModelProxy(
      provider: store.provider,
      key: store.requestKey,
      findProxy: (_) => 'DIRECT',
    );
    addTearDown(proxy.close);
    final endpoint = await proxy.endpoint('bailan');
    final uri = Uri.parse('${endpoint.baseUrl}/v1/messages');
    final headers = {'x-api-key': endpoint.token};
    final req = {
      'model': 'z/chat(high)',
      'stream': true,
      'max_tokens': 5000,
      'tools': [
        {
          'name': 'Read',
          'input_schema': {'type': 'object'},
        },
      ],
      'messages': [
        {'role': 'user', 'content': 'Read a'},
      ],
    };
    final first = await post(uri, req, headers: headers);
    expect(first.status, 200);
    expect(calls.last.path, '/api/v1/chat/completions');
    expect(calls.last.auth, 'Bearer wallet-fixture');
    expect(calls.last.body['tools'][0]['function']['name'], 'Read');
    expect(calls.last.body['max_tokens'], 1024);
    expect(calls.last.body['reasoning_effort'], 'high');
    expect(first.text, contains('call-x'));
    expect(first.text, contains('tool_use'));
    await post(uri, {
      ...req,
      'messages': [
        {
          'role': 'assistant',
          'content': [
            {
              'type': 'tool_use',
              'id': 'call-x',
              'name': 'Read',
              'input': {'file_path': 'a'},
            },
          ],
        },
        {
          'role': 'user',
          'content': [
            {
              'type': 'tool_result',
              'tool_use_id': 'call-x',
              'content': 'result',
            },
          ],
        },
      ],
    }, headers: headers);
    final messages = calls.last.body['messages'] as List;
    expect(messages.last['role'], 'tool');
    expect(messages.last['tool_call_id'], 'call-x');
    expect(messages.last['content'], 'result');
    redirectChat = true;
    final rejected = await post(uri, req, headers: headers);
    expect(rejected.status, 502);
    expect(calls.last.path, '/api/v1/chat/completions');
    await relay.signOut();
    expect((await post(uri, req, headers: headers)).status, 404);
  });
}
