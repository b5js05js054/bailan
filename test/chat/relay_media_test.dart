import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:baocode/chat/widgets/markdown_view.dart';
import 'package:baocode/chat/side_panel/file_open.dart';
import 'package:baocode/theme/app_theme.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

const _host = 'http://devin.tkaw.cloud';
const _name = '0123456789abcdef01234567';
const _signature =
    '0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef';
const _query = 'exp=1893456000&sig=$_signature';
const _picture = '$_host/v1/media/files/$_name.png?$_query';
const _video = '$_host/v1/media/files/$_name.mp4?$_query';
const _pixel =
    'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg==';
const _preview = MethodChannel('baocode/video_preview');

Widget _message(String markdown) => MaterialApp(
  theme: buildAppTheme(),
  home: Scaffold(body: MarkdownView(markdown)),
);

void main() {
  testWidgets('shows a signed relay image without a workspace file scope', (
    tester,
  ) async {
    final imageClient = _ImageClient(HttpStatus.ok);
    await HttpOverrides.runZoned(() async {
      await tester.pumpWidget(_message('![生成的图片]($_picture)'));
      await tester.pump();
    }, createHttpClient: (_) => imageClient);

    expect(imageClient.urls, [Uri.parse(_picture)]);
    expect(imageClient.request.followRedirects, isFalse);
    expect(
      find.byWidgetPredicate(
        (widget) => widget is Image && widget.semanticLabel == '生成的图片',
      ),
      findsOneWidget,
    );
  });

  testWidgets('keeps the link when the signed image has expired', (
    tester,
  ) async {
    final imageClient = _ImageClient(HttpStatus.notFound);
    await HttpOverrides.runZoned(() async {
      await tester.pumpWidget(_message('![生成的图片]($_picture)'));
      await tester.pump();
    }, createHttpClient: (_) => imageClient);

    expect(imageClient.urls, [Uri.parse(_picture)]);
    expect(find.byType(Image), findsNothing);
    expect(find.text('[生成的图片]'), findsOneWidget);
  });

  testWidgets('does not fetch other hosts or unsigned relay paths', (
    tester,
  ) async {
    final imageClient = _ImageClient(HttpStatus.ok);
    final other = _picture.replaceFirst(_host, 'https://example.com');
    const unsigned = '$_host/v1/media/files/$_name.png';
    await HttpOverrides.runZoned(
      () => tester.pumpWidget(
        _message('![other]($other)\n\n![unsigned]($unsigned)'),
      ),
      createHttpClient: (_) => imageClient,
    );

    expect(imageClient.urls, isEmpty);
    expect(find.byType(Image), findsNothing);
  });

  testWidgets('opens the signed MP4 preview only when clicked', (tester) async {
    final calls = <MethodCall>[];
    final messenger = tester.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(_preview, (call) async {
      calls.add(call);
      return null;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(_preview, null));

    await tester.pumpWidget(
      _message(
        '视频已生成：[点击播放或下载]($_video)\n\n<video src="$_video" controls width="480"></video>',
      ),
    );
    expect(calls, isEmpty);
    final play = find.widgetWithText(OutlinedButton, 'Preview');
    expect(play, findsOneWidget);
    await tester.tap(play);
    await tester.pump();

    expect(calls, hasLength(1));
    expect(calls.single.method, 'open');
    expect((calls.single.arguments as Map<Object?, Object?>)['url'], _video);
  }, variant: TargetPlatformVariant.only(TargetPlatform.windows));

  testWidgets('leaves non-relay tags and video examples without a preview', (
    tester,
  ) async {
    final other = _video.replaceFirst(_host, 'https://example.com');
    await tester.pumpWidget(
      _message(
        '<video src="$other" controls width="480"></video>\n\n```html\n<video src="$_video" controls width="480"></video>\n```',
      ),
    );
    expect(find.widgetWithText(OutlinedButton, 'Preview'), findsNothing);
  });

  testWidgets('shows and enlarges a relay image in the workspace chat', (
    tester,
  ) async {
    final client = _ImageClient(HttpStatus.ok);
    final existence = FileExistence((_) async => false);
    addTearDown(existence.dispose);
    await HttpOverrides.runZoned(() async {
      await tester.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(),
          home: Scaffold(
            body: FileOpenScope(
              root: '/p',
              onOpen: (_) {},
              existence: existence,
              child: SingleChildScrollView(
                child: MarkdownView('![生成的图片]($_picture)'),
              ),
            ),
          ),
        ),
      );
      await tester.pump();
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 50)),
      );
      await tester.pump();
      expect(tester.takeException(), isNull);
      final image = find.byWidgetPredicate(
        (widget) => widget is Image && widget.semanticLabel == '生成的图片',
      );
      expect(image, findsOneWidget);
      await tester.tap(image);
      await tester.pumpAndSettle();
      expect(find.byType(Dialog), findsOneWidget);
    }, createHttpClient: (_) => client);
    expect(client.urls, [Uri.parse(_picture)]);
  });

  testWidgets('does not follow relay image redirects', (tester) async {
    final client = _ImageClient(HttpStatus.found);
    await HttpOverrides.runZoned(() async {
      await tester.pumpWidget(_message('![生成的图片]($_picture)'));
      await tester.pump();
    }, createHttpClient: (_) => client);
    expect(client.request.followRedirects, isFalse);
    expect(client.urls, [Uri.parse(_picture)]);
    expect(find.text('[生成的图片]'), findsOneWidget);
  });

  testWidgets('falls back to the browser when WebView2 is unavailable', (
    tester,
  ) async {
    const shell = MethodChannel('baocode/window');
    final messenger = tester.binding.defaultBinaryMessenger;
    String? opened;
    messenger.setMockMethodCallHandler(_preview, (_) async {
      throw PlatformException(code: 'webview2', message: 'Runtime missing');
    });
    messenger.setMockMethodCallHandler(shell, (call) async {
      if (call.method == 'open') {
        opened = (call.arguments as Map<Object?, Object?>)['target'] as String;
      }
      return true;
    });
    addTearDown(() {
      messenger.setMockMethodCallHandler(_preview, null);
      messenger.setMockMethodCallHandler(shell, null);
    });
    await tester.pumpWidget(
      _message('<video src="$_video" controls width="480"></video>'),
    );
    await tester.tap(find.widgetWithText(OutlinedButton, 'Preview'));
    await tester.pump();
    expect(opened, _video);
  }, variant: TargetPlatformVariant.only(TargetPlatform.windows));
}

class _ImageClient extends Fake implements HttpClient {
  _ImageClient(int status) : request = _ImageRequest(status);

  final urls = <Uri>[];
  final _ImageRequest request;

  @override
  set connectionTimeout(Duration? duration) {}

  @override
  set findProxy(String Function(Uri url)? proxy) {}

  @override
  Future<HttpClientRequest> getUrl(Uri url) async {
    urls.add(url);
    return request;
  }

  @override
  void close({bool force = false}) {}
}

class _ImageRequest extends Fake implements HttpClientRequest {
  _ImageRequest(this.status);
  final int status;

  @override
  bool followRedirects = true;

  @override
  Future<HttpClientResponse> close() async => _ImageResponse(
    status,
    status == HttpStatus.ok ? base64Decode(_pixel) : const <int>[],
  );
}

class _ImageResponse extends Stream<List<int>> implements HttpClientResponse {
  _ImageResponse(this.statusCode, this.bytes);

  final List<int> bytes;

  @override
  final int statusCode;

  @override
  int get contentLength => bytes.length;

  @override
  StreamSubscription<List<int>> listen(
    void Function(List<int>)? onData, {
    Function? onError,
    void Function()? onDone,
    bool? cancelOnError,
  }) => Stream<List<int>>.value(bytes).listen(
    onData,
    onError: onError,
    onDone: onDone,
    cancelOnError: cancelOnError,
  );

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
