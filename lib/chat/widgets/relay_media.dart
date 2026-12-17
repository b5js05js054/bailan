import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:markdown/markdown.dart' as md;

import '../../l10n/l10n.dart';
import '../../models/bailan_media.dart';
import '../../network/network_proxy_io.dart';
import '../../network/tls.dart';
import '../../platform/app_platform.dart';
import '../../theme/codicons.dart';
import '../../workspace/editor_launcher.dart';
import 'content_image.dart' show contentImageMaxWidth;

/// The relay's one-line video tag, not HTML or code supplied by a page.
class RelayVideoBlockSyntax extends md.BlockSyntax {
  const RelayVideoBlockSyntax();

  static final _tag = RegExp(
    r'^ {0,3}<video\b([^<>]*)>\s*</video>\s*$',
    caseSensitive: false,
  );
  static final _src = RegExp(
    r'''\bsrc\s*=\s*(?:"([^"]+)"|'([^']+)')''',
    caseSensitive: false,
  );

  @override
  RegExp get pattern => _tag;

  static Uri? _uri(String line) {
    final tag = _tag.firstMatch(line);
    if (tag == null) return null;
    final src = _src.firstMatch(tag[1]!);
    if (src == null) return null;
    final uri = bailanMediaUri((src[1] ?? src[2]!).replaceAll('&amp;', '&'));
    return uri != null && bailanVideoUri(uri) ? uri : null;
  }

  @override
  bool canParse(md.BlockParser parser) => _uri(parser.current.content) != null;

  @override
  md.Node parse(md.BlockParser parser) {
    final uri = _uri(parser.current.content)!;
    parser.advance();
    return md.Element.empty('relay-video')..attributes['src'] = uri.toString();
  }
}

/// A signed relay picture. No account/provider credentials or redirects.
class RelayImage extends StatefulWidget {
  const RelayImage({
    super.key,
    required this.uri,
    required this.alt,
    required this.fallback,
  });

  final Uri uri;
  final String alt;
  final Widget fallback;

  @override
  State<RelayImage> createState() => _RelayImageState();
}

class _RelayImageState extends State<RelayImage> {
  static const _timeout = Duration(seconds: 30);
  static const _maxBytes = 64 << 20;
  HttpClient? _client;
  int _generation = 0;
  late Future<Uint8List> _bytes = _load();

  @override
  void didUpdateWidget(RelayImage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.uri != widget.uri) {
      _client?.close(force: true);
      _bytes = _load();
    }
  }

  Future<Uint8List> _load() async {
    final generation = ++_generation;
    final uri = widget.uri;
    final context = uri.scheme == 'https'
        ? await upstreamSecurityContext()
        : null;
    if (!mounted || generation != _generation) {
      throw const HttpException('Relay image request cancelled');
    }
    final client = HttpClient(context: context)
      ..connectionTimeout = _timeout
      ..findProxy = NetworkProxy.instance.current.findProxy;
    _client = client;
    try {
      return await (() async {
        final request = await client.getUrl(uri);
        request.followRedirects = false;
        final response = await request.close();
        if (response.statusCode != HttpStatus.ok) {
          throw const HttpException('Relay image is unavailable');
        }
        if (response.contentLength > _maxBytes) {
          throw const HttpException('Relay image is too large');
        }
        final bytes = BytesBuilder(copy: false);
        await for (final chunk in response) {
          if (bytes.length + chunk.length > _maxBytes) {
            throw const HttpException('Relay image is too large');
          }
          bytes.add(chunk);
        }
        if (bytes.isEmpty) throw const HttpException('Relay image is empty');
        return bytes.takeBytes();
      })().timeout(_timeout);
    } finally {
      client.close(force: true);
      if (identical(_client, client)) _client = null;
    }
  }

  @override
  void dispose() {
    _generation++;
    _client?.close(force: true);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => FutureBuilder<Uint8List>(
    future: _bytes,
    builder: (context, snapshot) {
      if (snapshot.hasError) return widget.fallback;
      final bytes = snapshot.data;
      if (bytes == null) {
        return const SizedBox(
          width: 120,
          height: 80,
          child: Center(child: CircularProgressIndicator(strokeWidth: 2)),
        );
      }
      return ConstrainedBox(
        constraints: const BoxConstraints(
          maxWidth: contentImageMaxWidth,
          maxHeight: 480,
        ),
        child: MouseRegion(
          cursor: SystemMouseCursors.click,
          child: GestureDetector(
            onTap: () => showDialog<void>(
              context: context,
              builder: (context) => Dialog(
                child: Stack(
                  children: [
                    InteractiveViewer(
                      child: Image.memory(bytes, fit: BoxFit.contain),
                    ),
                    Positioned(
                      top: 4,
                      right: 4,
                      child: IconButton(
                        tooltip: context.l10n.commonDismiss,
                        icon: const Icon(Icons.close),
                        onPressed: () => Navigator.pop(context),
                      ),
                    ),
                  ],
                ),
              ),
            ),
            child: Image.memory(
              bytes,
              fit: BoxFit.contain,
              semanticLabel: widget.alt,
              errorBuilder: (context, error, stack) => widget.fallback,
            ),
          ),
        ),
      );
    },
  );
}

/// Opens generated MP4s on demand in the runner's separate WebView2 window.
/// Other desktops (or a missing WebView2 runtime) use the default browser.
class RelayVideo extends StatelessWidget {
  const RelayVideo({super.key, required this.src});

  final String src;
  static const _preview = MethodChannel('baocode/video_preview');

  Future<void> _open(String title) async {
    if (AppPlatform.isWindows) {
      try {
        await _preview.invokeMethod<void>('open', {'url': src, 'title': title});
        return;
      } on PlatformException {
        // Retain a usable way to play/download without WebView2.
      } on MissingPluginException {
        // A runner without the preview channel can still open the URL.
      }
    }
    await openExternal(src);
  }

  @override
  Widget build(BuildContext context) => Align(
    alignment: Alignment.centerLeft,
    child: OutlinedButton.icon(
      onPressed: () => _open(context.l10n.fileLinkPreview),
      icon: const Icon(Codicons.playCircle, size: 18),
      label: Text(context.l10n.fileLinkPreview),
    ),
  );
}
