import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';

import 'codex/codex_oauth.dart' show CodexPkce, codexState;
import 'secret_store.dart';

/// Browser authorization for /account. Only a valid, single-use localhost
/// callback can reach [exchange]; the verifier never leaves the app URL.
class BailanLogin {
  final _callback = Completer<HttpRequest?>();

  void cancel() {
    if (!_callback.isCompleted) _callback.complete(null);
  }

  Future<void> run(
    Uri account,
    Future<bool> Function(String) open,
    Future<void> Function(Map<String, String>) exchange,
  ) async {
    final pkce = CodexPkce.generate();
    final state = codexState();
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    final redirect = 'http://127.0.0.1:${server.port}/callback';
    final url = account.replace(
      queryParameters: {
        'redirect_uri': redirect,
        'state': state,
        'code_challenge': pkce.challenge,
      },
    );
    server.listen(
      (request) {
        final query = request.uri.queryParameters;
        request.response.headers
          ..set('Cache-Control', 'no-store')
          ..set('Referrer-Policy', 'no-referrer');
        if (!_callback.isCompleted &&
            request.method == 'GET' &&
            request.uri.path == '/callback' &&
            query['state'] == state &&
            (query['code']?.isNotEmpty ?? false)) {
          _callback.complete(request);
        } else {
          request.response.statusCode = HttpStatus.badRequest;
          unawaited(request.response.close());
        }
      },
      onError: (Object e) {
        if (!_callback.isCompleted) _callback.completeError(e);
      },
    );
    try {
      if (_callback.isCompleted) return;
      // Process the callback while the browser is still awaiting our 303.
      final launched = open(url.toString()).then(
        (ok) {
          if (!ok && !_callback.isCompleted) {
            _callback.completeError(
              const HttpException('Browser launch failed'),
            );
          }
        },
        onError: (Object e) {
          if (!_callback.isCompleted) _callback.completeError(e);
        },
      );
      final request = await _callback.future.timeout(
        const Duration(minutes: 5),
      );
      if (request == null) return;
      final response = request.response;
      try {
        await exchange({
          'code': request.uri.queryParameters['code']!,
          'code_verifier': pkce.verifier,
          'redirect_uri': redirect,
        });
        response.statusCode = HttpStatus.seeOther;
        response.headers.set(HttpHeaders.locationHeader, account.toString());
      } catch (_) {
        response.statusCode = HttpStatus.badRequest;
        rethrow;
      } finally {
        await response.close();
      }
      await launched.timeout(const Duration(seconds: 10));
    } finally {
      cancel();
      await server.close(force: true);
    }
  }
}

/// Derive the same device binding as relay-license. Only the digest is kept.
Future<String> relayDeviceId(SecretStore secrets) async {
  const key = 'bailan.device';
  final saved = await secrets.read(key);
  if (saved != null && saved.isNotEmpty) return saved;
  String? machine;
  try {
    if (Platform.isWindows || Platform.isMacOS) {
      final result =
          await (Platform.isWindows
                  ? Process.run('reg.exe', [
                      'query',
                      r'HKLM\SOFTWARE\Microsoft\Cryptography',
                      '/v',
                      'MachineGuid',
                    ])
                  : Process.run('/usr/sbin/ioreg', [
                      '-rd1',
                      '-c',
                      'IOPlatformExpertDevice',
                    ]))
              .timeout(const Duration(seconds: 4));
      final pattern = Platform.isWindows
          ? RegExp(r'MachineGuid\s+REG_SZ\s+(\S+)')
          : RegExp(r'"IOPlatformUUID"\s*=\s*"([^"]+)"');
      if (result.exitCode == 0) {
        machine = pattern.firstMatch(result.stdout as String)?.group(1);
      }
    } else if (Platform.isLinux) {
      machine = (await File('/etc/machine-id').readAsString()).trim();
    }
  } on IOException {
    // Machines without a readable platform identifier get an install ID.
  } on TimeoutException {
    // Use the same persistent fallback when the system service is unavailable.
  }
  if (machine == null || machine.isEmpty) machine = codexState();
  final id = sha256
      .convert(utf8.encode('$machine|${Platform.localHostname}'))
      .toString()
      .substring(0, 32);
  await secrets.write(key, id);
  return id;
}
