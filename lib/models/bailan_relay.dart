import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';

import 'bailan_login.dart';
import 'bailan_shop.dart';
import 'model_provider.dart';
import '../usage/usage_prices.dart';
import 'secret_store.dart';

/// The deployment is chosen at build time, never by an imported workspace.
/// Only the account session is persisted. License tokens are short-lived and
/// obtained again for this device; account tokens never go to model endpoints.
class BailanRelay extends ChangeNotifier {
  BailanRelay({
    Uri? origin,
    required SecretStore secrets,
    required Future<bool> Function(String) openBrowser,
    Future<String> Function()? deviceId,
    this._now = DateTime.now,
  }) : origin =
           origin ??
           Uri.parse(
             const String.fromEnvironment(
               'BAILAN_ORIGIN',
               defaultValue: 'http://devin.tkaw.cloud',
             ),
           ),
       _secrets = secrets,
       _open = openBrowser,
       _deviceId = deviceId ?? (() => relayDeviceId(secrets)) {
    if (!{'http', 'https'}.contains(this.origin.scheme) ||
        this.origin.host.isEmpty ||
        this.origin.userInfo.isNotEmpty ||
        this.origin.hasQuery ||
        this.origin.hasFragment ||
        !{'', '/'}.contains(this.origin.path)) {
      throw ArgumentError('BAILAN_ORIGIN must be an HTTP(S) origin');
    }
  }

  static const id = 'bailan';
  static const _sessionKey = 'bailan.account';
  final Uri origin;
  Uri get accountPage => origin.resolve('/account');
  final SecretStore _secrets;
  final Future<bool> Function(String) _open;
  final Future<String> Function() _deviceId;
  final DateTime Function() _now;
  final _client = HttpClient()..connectionTimeout = const Duration(seconds: 10);
  BailanLogin? _login;
  Timer? _timer;
  bool _disposed = false;
  bool busy = false;
  bool get signingIn => _login != null;
  String? error;
  String? email;
  num? balance;
  bool billingEnabled = false;
  String currency = '';
  bool planActive = false;
  DateTime? planExpires;
  String? _account;
  DateTime? _accountExpires;
  bool get signedIn => _account != null;
  String? _license;
  DateTime? _expires;
  String _card = '';
  DateTime? _heartbeatAt;
  DateTime? _balanceAt;
  Future<void>? _renewing;
  ModelProvider? provider;

  void _changed() {
    if (!_disposed) notifyListeners();
  }

  // Accepted only through the explicit warning, for this origin and login.
  bool _httpAccepted = false;
  bool get _canConnect => origin.scheme == 'https' || _httpAccepted;

  /// Restore only sessions authorized for this exact deployment.
  Future<void> start() => _operate(() async {
    final value = await _secrets.read(_sessionKey);
    if (value == null) return;
    final saved = jsonDecode(value);
    if (saved is! Map<String, dynamic> || saved['origin'] != origin.origin) {
      return;
    }
    _httpAccepted = saved['httpAccepted'] == true;
    if (!_canConnect || _disposed) return;
    _loadAccount(saved);
    await _restore();
  });

  Future<void> signIn({bool acceptHttp = false}) => _operate(() async {
    if (signedIn) return;
    _httpAccepted = acceptHttp && origin.scheme == 'http';
    if (!_canConnect) throw const RelayError('HTTP consent required.');
    final login = _login = BailanLogin();
    _changed();
    try {
      await login.run(accountPage, _open, (proof) async {
        final response = await _request('/api/user/oauth/token', body: proof);
        _loadAccount(response);
        try {
          await _secrets.write(
            _sessionKey,
            jsonEncode({
              'origin': origin.origin,
              if (_httpAccepted) 'httpAccepted': true,
              'token': _account,
              'expires_at': _accountExpires!.toIso8601String(),
              'user': {'email': email},
            }),
          );
        } catch (_) {
          _clearAccount();
          rethrow;
        }
      });
    } finally {
      _login = null;
    }
    if (signedIn && !_disposed) await _restore();
  });

  void cancelSignIn() => _login?.cancel();

  void _loadAccount(Map<String, dynamic> response) {
    if (response
        case {
          'token': final String token,
          'expires_at': final String expiry,
          'user': {'email': final String address},
        }
        when token.isNotEmpty) {
      final expires = DateTime.parse(expiry);
      if (!expires.isAfter(_now())) {
        throw const RelayError('Account expired. Sign in again.');
      }
      _account = token;
      _accountExpires = expires;
      email = address;
    } else {
      throw const FormatException();
    }
  }

  Future<void> signOut() => _operate(() async {
    _clearAccount();
    await _secrets.delete(_sessionKey);
  });

  void _clearAccount() {
    _timer?.cancel();
    _timer = null;
    _httpAccepted = false;
    _account = email = null;
    _accountExpires = null;
    balance = null;
    billingEnabled = false;
    currency = '';
    _clearLicense();
  }

  void _clearLicense() {
    provider = null;
    _license = null;
    _expires = null;
    _card = '';
    planActive = false;
    planExpires = null;
    _heartbeatAt = null;
    _changed();
  }

  Future<void> _restore() async {
    await _grant('restore');
    await _catalog();
  }

  Future<void> refresh() => _operate(_restore);

  Future<void> activate(String code) => _operate(() async {
    await _grant('activate', card: code.trim().toUpperCase());
    await _catalog();
  });

  Future<void> redeem(String code) => _operate(() async {
    final response = await _request(
      '/api/license/redeem',
      token: await credential(),
      body: {'topup_code': code.trim().toUpperCase()},
    );
    _updateBalance(response);
  });

  void _updateBalance(Map<String, dynamic> data) {
    if (data['balance'] case final num amount) balance = amount;
    if (data['billing_enabled'] case final bool enabled) {
      billingEnabled = enabled;
    }
    if (data['currency'] case final String unit) currency = unit;
    _balanceAt = _now().add(const Duration(minutes: 1));
  }

  String _requireAccount() {
    final user = _account;
    if (user == null || !_accountExpires!.isAfter(_now())) {
      _clearAccount();
      throw const RelayError('Sign in again.');
    }
    return user;
  }

  // Shop calls use the account, not the model grant. A result arriving
  // after sign-out must never populate another account's shop.
  Future<Map<String, dynamic>> _shop(
    String action, {
    Map<String, Object>? body,
  }) async {
    final user = _requireAccount();
    final data = await _request(
      '/api/license/shop/$action',
      token: user,
      body: body,
      allowRejection: action == 'buy',
    );
    if (user != _account || _disposed) {
      throw const RelayError('Account changed.');
    }
    return data;
  }

  Future<ShopCatalog> shopCatalog() async =>
      parseShopCatalog(await _shop('products'));

  Future<List<ShopOrder>> shopOrders() async =>
      parseShopOrders(await _shop('orders'));

  /// A missing code selects wallet payment; a blank code never does.
  /// Commit the receipt before refreshing: a failed refresh is not a
  /// failed order and must never cause another charge.
  Future<ShopReceipt> buyPack(int productId, {String? code}) async {
    final card = code?.trim().toUpperCase();
    if (productId <= 0 || card == '') throw ArgumentError();
    if (_working || _disposed || !signedIn) {
      throw const RelayError('Account unavailable.');
    }
    ShopReceipt? receipt;
    await _operate(() async {
      final data = await _shop(
        'buy',
        body: {
          'product_id': productId,
          'pay_method': card == null ? 'balance' : 'card',
          'card_key': ?card,
          'device_id': await _deviceId(),
        },
      );
      final ok = data['ok'];
      if (ok is! bool) throw const FormatException();
      final message = data['message'];
      receipt = (ok: ok, message: message is String ? message.trim() : '');
      if (!ok) return;
      _updateBalance(data);
      planActive = true;
      await _restore();
    });
    return receipt ?? (throw RelayError(error ?? 'Order status unknown.'));
  }

  Future<void> _grant(String action, {String? card}) async {
    final user = _requireAccount();
    try {
      final response = await _request(
        '/api/license/$action',
        token: user,
        body: {
          'device_id': await _deviceId(),
          if (action != 'restore') 'card_key': card ?? _card,
          if (action == 'activate') 'device_name': Platform.localHostname,
        },
      );
      if (user != _account || _disposed) {
        throw const RelayError('Account changed.');
      }
      if (response
          case {
            'ok': true,
            'token': final String token,
            'token_expires_at': final String exp,
          }
          when token.isNotEmpty) {
        final expires = DateTime.parse(exp);
        if (!expires.isAfter(_now())) {
          throw const RelayError('Expired license.');
        }
        _license = token;
        _expires = expires;
        planActive = response['plan_active'] == true;
        planExpires = DateTime.tryParse('${response['card_expires_at']}');
        final key = response['card_key'];
        _card = !planActive
            ? ''
            : key is String && key.isNotEmpty
            ? key
            : card ?? _card;
        _updateBalance(response);
        final heartbeat = _now().add(const Duration(minutes: 10));
        final early = expires.subtract(const Duration(minutes: 5));
        _heartbeatAt = early.isBefore(heartbeat) ? early : heartbeat;
      } else {
        throw const FormatException();
      }
    } on RelayError catch (e) {
      if (user == _account) {
        if (e.status == 401) {
          _clearAccount();
          await _secrets.delete(_sessionKey);
        } else if (action != 'activate' && e.status < 500 && e.status != 429) {
          _clearLicense();
        }
      }
      rethrow;
    }
  }

  /// Looked up at request time, including on an existing tool loop. All
  /// simultaneous turns share one heartbeat. Never send an expired grant.
  Future<String> credential() async {
    final now = _now();
    if (_disposed || !_canConnect || _license == null || !signedIn) {
      throw const RelayError('No active license.');
    }
    if (!_accountExpires!.isAfter(now) ||
        !_heartbeatAt!.isAfter(now) ||
        !_expires!.isAfter(now)) {
      await (_renewing ??= _renew().whenComplete(() => _renewing = null));
    }
    if (_license == null || _disposed || !_expires!.isAfter(_now())) {
      throw const RelayError('Refresh the relay account.');
    }
    return _license!;
  }

  Future<void> _renew() async {
    try {
      await _grant('heartbeat');
      _changed();
    } on Exception catch (e) {
      if (_license == null || !_expires!.isAfter(_now())) {
        _clearLicense();
        rethrow;
      }
      _heartbeatAt = _now().add(const Duration(minutes: 2));
      error = _message(e);
      _changed();
    }
  }

  Future<void> _catalog() async {
    final data = await _request('/api/v1/models', token: _license);
    if (data['data'] is! List) throw const FormatException();
    final models = <String, ProviderModel>{};
    for (final entry in data['data'] as List) {
      if (entry is! Map) continue;
      final model = ProviderModel.fromJson({
        'id': entry['id'],
        'label': entry['label'] ?? entry['name'],
        'contextWindow': entry['context_window'],
        'maxOutput': entry['max_output'],
        'free': entry['free'] == true || entry['ratio'] == 0,
        'categoryMultiplier': entry['category_multiplier'],
        'contexts': entry['context_options'],
        'efforts': entry['reasoning_efforts'],
        'images':
            (entry['input_modalities'] as List?)?.contains('image') ?? false,
        'kind': 'chat',
      });
      if (model != null) models[model.id] = model;
    }
    // Keep local usage estimates in sync with explicit relay prices. Missing
    // prices remain unknown; an empty catalog also clears stale prices.
    unawaited(UsagePrices.current.syncRelay(id, data['data'] as List));
    if (models.isEmpty) {
      provider = null;
      throw const RelayError('No chat models available.');
    }
    final next = ModelProvider(
      id: id,
      name: 'bailan',
      protocol: ProviderProtocol.openaiChat,
      baseUrl: origin.resolve('/api/v1').toString(),
      auth: ProviderAuth.bearer,
      disableNonessentialTraffic: true,
      modelsOrdered: true,
      models: models.values.toList(),
      preserveThinking: true,
      roles: ProviderRoles(main: models.keys.first),
    );
    if (!listEquals(provider?.models, next.models)) provider = next;
  }

  Future<void> _poll() => _operate(() async {
    if (_license == null) return _restore();
    final token = await credential();
    await _catalog();
    if (!(_balanceAt?.isAfter(_now()) ?? false)) {
      _updateBalance(await _request('/api/license/balance', token: token));
    }
  }, background: true);

  Future<void> _operate(
    Future<void> Function() operation, {
    bool background = false,
  }) async {
    if (_disposed || _working) return;
    _working = true;
    final before = (provider, balance, currency, billingEnabled, error);
    if (!background) {
      busy = true;
      error = null;
      _changed();
    }
    try {
      await operation();
      if (background) error = null;
    } on Exception catch (e) {
      error = _message(e);
    } finally {
      busy = _working = false;
      if (!_disposed && signedIn) {
        _timer ??= Timer.periodic(
          const Duration(seconds: 15),
          (_) => unawaited(_poll()),
        );
      }
      if (!background ||
          before != (provider, balance, currency, billingEnabled, error)) {
        _changed();
      }
    }
  }

  bool _working = false;

  static String _message(Exception e) => switch (e) {
    RelayError() => e.message,
    TimeoutException() => 'Request timed out.',
    SecretStoreException() => 'Cannot access the system credential store.',
    IOException() => 'Cannot connect to the relay or open the browser.',
    _ => 'Invalid relay response.',
  };

  Future<Map<String, dynamic>> _request(
    String path, {
    String? token,
    Map<String, Object>? body,
    bool allowRejection = false,
  }) async {
    if (_disposed || !_canConnect) throw const RelayError('Not connected.');
    final request = await _client
        .openUrl(body == null ? 'GET' : 'POST', origin.resolve(path))
        .timeout(const Duration(seconds: 15));
    request.followRedirects = false;
    if (token != null) {
      request.headers.set(HttpHeaders.authorizationHeader, 'Bearer $token');
    }
    if (body != null) {
      request.headers.contentType = ContentType.json;
      request.add(utf8.encode(jsonEncode(body)));
    }
    final response = await request.close().timeout(
      const Duration(seconds: 20),
      onTimeout: () {
        request.abort();
        throw TimeoutException(path);
      },
    );
    final text = await utf8.decodeStream(
      response.timeout(const Duration(seconds: 15)),
    );
    final status = response.statusCode;
    if (status < 200 || status >= 300) {
      if (status == 401 && token == _license && token != null) _clearLicense();
      throw RelayError('Relay HTTP $status ($path)', status);
    }
    final data = jsonDecode(text);
    if (data is! Map<String, dynamic>) throw const FormatException();
    if ((!allowRejection && data['ok'] == false) || data['error'] != null) {
      throw RelayError('Relay rejected $path.');
    }
    return data;
  }

  @override
  void dispose() {
    _disposed = true;
    _timer?.cancel();
    _login?.cancel();
    _client.close(force: true);
    super.dispose();
  }
}

class RelayError implements Exception {
  const RelayError(this.message, [this.status = 0]);
  final String message;
  final int status;
  @override
  String toString() => message;
}
