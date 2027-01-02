// Copyright © 2026 Meherab Hossain. All rights reserved. See LICENSE.

import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:dio/dio.dart';

import 'dart:async';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';

import '../time/server_clock.dart';
import 'device_proof.dart';

/// Generates a token for the `Idempotency-Key` header (see
/// `services/backend/src/api/middleware/idempotency.rs`). Not an RFC 4122
/// UUID — the backend treats this header as an opaque string (it's SHA-256
/// hashed, never parsed), so a 128-bit cryptographically random hex string is
/// equally sufficient without adding a new package dependency just for this.
String _generateIdempotencyKey() {
  final rand = Random.secure();
  final bytes = List<int>.generate(16, (_) => rand.nextInt(256));
  return bytes.map((b) => b.toRadixString(16).padLeft(2, '0')).join();
}

/// Raw bytes paired with the server's own `Content-Type` header, lower-cased
/// with any `; charset=...` parameter stripped. `null` means the server sent
/// no usable content-type; callers must treat that as "unknown", never as a
/// safe default to render.
class TypedBytes {
  const TypedBytes({required this.bytes, required this.contentType});
  final Uint8List bytes;
  final String? contentType;
}

/// What an access token says; null when it cannot be read. Only the server
/// decides whether it is valid.
Map<String, dynamic>? tokenClaims(String? token) {
  final parts = token?.split('.') ?? const <String>[];
  if (parts.length != 3) return null;
  try {
    final claims = jsonDecode(
        utf8.decode(base64Url.decode(base64Url.normalize(parts[1]))));
    return claims is Map<String, dynamic> ? claims : null;
  } catch (_) {
    return null;
  }
}

abstract class TokenStore {
  Future<String?> read(String key);
  Future<void> write(String key, String value);
  Future<void> delete(String key);
  Future<void> clear();
}

/// The Android preferences file that has always held session tokens: the
/// plugin's own default name, so naming it changes no stored data.
const sessionSecureStorageFile = 'FlutterSecureStorage';

/// Session storage with its preferences file named explicitly.
///
/// flutter_secure_storage 9.x on Android keeps one native instance and only
/// *sets* the preferences file name when a call supplies one; it never resets
/// it to the default (`FlutterSecureStorage.ensureOptions`). After any call
/// from a store with its own file (reminders, boot diagnostics), every later
/// call that omits the name silently reads and writes that other file. Session
/// tokens then read back as null, requests go out unauthenticated and the
/// session is expired locally. Every store in this app therefore names its
/// file on every call.
const sessionSecureStorage = FlutterSecureStorage(
  aOptions: AndroidOptions(sharedPreferencesName: sessionSecureStorageFile),
);

/// "Onboarding seen" flags: `onboarding_seen_v1:<account>` per patient
/// account on this phone (plain key when the token has no subject). They
/// belong to the install, not the session, so [SecureTokenStore] keeps them
/// when sign-out clears the session.
const onboardingSeenKey = 'onboarding_seen_v1';

/// The app language chosen on this phone. A device setting, so sign-out and
/// session expiry keep it too (bug audit B3: it was deleted with the session).
const localeStorageKey = 'patient_locale_v1';

/// Whose turn it is on Home's friendly card, `home_tip_turn_v1:<account>`.
/// Kept too: a turn, nothing about the person's health.
const homeTipTurnKey = 'home_tip_turn_v1';

/// Sign-outs the server has not confirmed yet: a list of refresh tokens, used
/// for nothing but telling it (`/auth/logout`, which also stops this phone's
/// notifications for that account). Kept when the session is cleared, or a
/// sign-out on a weak network would never reach the server (edge cases
/// 2027-01-01, EC-21).
const signOutsToTellKey = 'sign_outs_to_tell_v1';

class SecureTokenStore implements TokenStore {
  SecureTokenStore([FlutterSecureStorage? storage])
      : storage = storage ?? sessionSecureStorage;
  final FlutterSecureStorage storage;
  @override
  Future<String?> read(String key) => storage.read(key: key);
  @override
  Future<void> write(String key, String value) =>
      storage.write(key: key, value: value);
  @override
  Future<void> delete(String key) => storage.delete(key: key);
  @override
  Future<void> clear() async {
    var kept = const <String, String>{};
    try {
      kept = {
        for (final e in (await storage.readAll()).entries)
          if (e.key == onboardingSeenKey ||
              e.key.startsWith('$onboardingSeenKey:') ||
              e.key.startsWith('$homeTipTurnKey:') ||
              e.key == localeStorageKey ||
              e.key == signOutsToTellKey)
            e.key: e.value
      };
    } catch (_) {/* cleared with the rest; onboarding shows once more */}
    await storage.deleteAll();
    for (final e in kept.entries) {
      await storage.write(key: e.key, value: e.value);
    }
  }
}

/// Shown for every server failure (5xx, including a restarting or overloaded
/// server behind the proxy). Users see a network problem; the real cause is
/// in the backend's Admin incident log and this app's client error report.
const kNetworkErrorMessage =
    'Network error. Please check your connection and try again.';

/// `GATEWAY_502/503/504` when the proxy answered instead of the backend (no
/// backend error body: it was down or restarting), `CLIENT_TIMEOUT` when the
/// app gave up waiting; null for everything the backend itself answered,
/// which it has already put on the Admin incident log.
String? transportFailureKind(DioException e) {
  final status = e.response?.statusCode;
  final body = e.response?.data;
  final fromBackend = body is Map && body['error'] is Map;
  if (!fromBackend && (status == 502 || status == 503 || status == 504)) {
    return 'GATEWAY_$status';
  }
  return switch (e.type) {
    DioExceptionType.connectionTimeout ||
    DioExceptionType.receiveTimeout ||
    DioExceptionType.sendTimeout =>
      'CLIENT_TIMEOUT',
    _ => null,
  };
}

/// A session refresh got an answer that is not the API's JSON. Says nothing
/// about the session, so callers keep it (bug audit B2).
class UnexpectedRefreshResponse implements Exception {
  const UnexpectedRefreshResponse();
  @override
  String toString() => 'UnexpectedRefreshResponse';
}

/// The app's own words for common failures, so they can be shown in the
/// patient's language (bug audit B9/B10: they were English only).
enum ApiText {
  serverError,
  sessionExpired,
  forbidden,
  notFound,
  conflict,
  fileTooLarge,
  checkInput,
  tooManyAttempts,
  unreachable,
  timedOut,
  offline,
  cancelled,
  sessionRenewed,
  needsInternet,
  uploadNotReceived,
}

class ApiException implements Exception {
  const ApiException(this.status, this.message,
      {this.requestId, this.code, this.retryAfter, this.clientKind});

  /// Set by the app to word [userMessage] in the chosen language; null
  /// (tests, very early start-up) keeps the English below.
  static String? Function(ApiText text)? translate;
  static String _say(ApiText text, String english) =>
      translate?.call(text) ?? english;

  /// Why no answer came back, when none did: `TIMEOUT`, `OFFLINE`,
  /// `CANCELLED` or `UNREACHABLE`. Separate from the server's [code].
  final String? clientKind;
  final int? status;
  final String message;
  final String? requestId;

  /// How long the server asked the app to wait (`Retry-After`, on 429).
  final Duration? retryAfter;

  /// The backend's stable machine-readable error code (e.g. `NOT_YET_OPEN`),
  /// when the response carried one. Decide behaviour from this, never from
  /// the human `message`.
  final String? code;

  /// The sign-in was renewed while this was sent: the server refused it and did
  /// nothing. Sent again, it goes through. Never a real conflict, although the
  /// app itself answers it with a 409.
  bool get sessionRenewed => code == 'SESSION_RENEWED';

  /// Refused because of something that happened before.
  bool get isConflict => status == 409 && !sessionRenewed;

  /// The server may have done what was asked although the app was not told:
  /// no answer came, it failed on its side, or the answer was about the
  /// session or the pace of requests, not about the request itself.
  bool get outcomeUnknown =>
      !uploadNotReceived &&
      (status == null ||
          status! >= 500 ||
          const {401, 408, 429}.contains(status) ||
          sessionRenewed);

  /// The connection was too weak for the file: the server never had all of
  /// it, so nothing was done.
  bool get uploadNotReceived =>
      code == 'UPLOAD_TOO_SLOW' || code == 'UPLOAD_INTERRUPTED';

  String get userMessage {
    if (uploadNotReceived) {
      return _say(ApiText.uploadNotReceived,
          'Your connection is weak right now, so this was not sent. Please try again.');
    }
    if (sessionRenewed) {
      return _say(ApiText.sessionRenewed,
          'Your session was renewed. Please retry this action.');
    }
    if (status != null && status! >= 500) {
      return _say(ApiText.serverError, kNetworkErrorMessage);
    }
    switch (status) {
      case 401:
        return _say(ApiText.sessionExpired,
            'Your session expired. Please sign in again.');
      case 403:
        return _say(ApiText.forbidden,
            'You do not have permission to perform this action.');
      case 404:
        return _say(ApiText.notFound, 'This record is no longer available.');
      case 409:
        return message.isNotEmpty
            ? message
            : _say(ApiText.conflict,
                'This action conflicts with the current server state.');
      case 413:
        return _say(ApiText.fileTooLarge,
            'The selected file exceeds the upload size limit.');
      case 422:
        return message.isNotEmpty
            ? message
            : _say(ApiText.checkInput, 'Please check the entered information.');
      case 429:
        return _say(ApiText.tooManyAttempts,
            'Too many attempts. Please try again shortly.');
      case null:
        switch (clientKind) {
          case 'TIMEOUT':
            return _say(ApiText.timedOut, message);
          case 'OFFLINE':
            return _say(ApiText.offline, message);
          case 'CANCELLED':
            return _say(ApiText.cancelled, message);
          case 'UNREACHABLE':
            return _say(ApiText.unreachable, message);
          case 'NEEDS_INTERNET':
            return _say(ApiText.needsInternet, message);
        }
        return message.isNotEmpty
            ? message
            : _say(ApiText.unreachable,
                'Unable to reach AfyaMkononi. Check your connection and retry.');
      default:
        return message;
    }
  }
}

/// True for loopback, the Android emulator's host alias, and RFC 1918
/// private ranges. These addresses qualify for an explicitly enabled local
/// development exception; private addressing itself does not encrypt traffic.
bool _isLanTestHost(String host) {
  if (host == 'localhost' || host == '127.0.0.1' || host == '::1') {
    return true;
  }
  final octets = host.split('.').map(int.tryParse).toList();
  if (octets.length != 4 || octets.any((o) => o == null)) return false;
  final a = octets[0]!, b = octets[1]!;
  return a == 10 || // 10.0.0.0/8 (also covers the 10.0.2.2 emulator alias)
      (a == 172 && b >= 16 && b <= 31) || // 172.16.0.0/12
      (a == 192 && b == 168); // 192.168.0.0/16
}

/// Whether a release build is allowed to talk to [baseUri] over plain HTTP.
///
/// Deliberately a plain top-level function (not private, not buried in the
/// constructor) so a unit test can pin this down directly. Getting this
/// wrong in either direction is a real-world incident: too strict and a
/// correctly configured production build white-screens for every patient on
/// launch; too loose and a production build could silently send clinical
/// data over an unencrypted public connection.
bool allowsInsecureHttp({
  required bool allowInsecureHttpFlag,
  required Uri baseUri,
  required String environment,
}) =>
    baseUri.scheme == 'https' ||
    (baseUri.scheme == 'http' &&
        environment == 'development' &&
        allowInsecureHttpFlag &&
        _isLanTestHost(baseUri.host));

/// Independent client checks prevent a wrongly configured backend from enabling
/// development OTP behavior in a deployed app.
bool developmentOtpEnabled({required String environment, required bool flag}) =>
    environment == 'development' && flag;

void validateMobileDeployment({
  required String environment,
  required bool release,
  required Uri baseUri,
  required bool allowHttp,
  required bool devOtp,
}) {
  if (!release && environment.isEmpty) return;
  if (!['development', 'test', 'staging', 'production'].contains(environment)) {
    throw StateError('An explicit valid ENVIRONMENT is required.');
  }
  if (environment != 'development' && (allowHttp || devOtp)) {
    throw StateError('Development flags are forbidden outside development.');
  }
  if (!allowsInsecureHttp(
    allowInsecureHttpFlag: allowHttp,
    baseUri: baseUri,
    environment: environment,
  )) {
    throw StateError(
      'API_BASE_URL requires HTTPS. LAN HTTP requires explicit '
      'ENVIRONMENT=development and ALLOW_INSECURE_HTTP=true.',
    );
  }
}

final _uuidPattern = RegExp(
    r'[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}');

/// Debug-only session diagnostics. Records *why* a 401, refresh or local
/// session expiry happened (path with ids redacted, server error code and
/// message, token-presence booleans) and never a token, proof or body.
/// Compiled out of release builds by the `kDebugMode` guard.
void authDiag(String event, [Map<String, Object?> fields = const {}]) {
  if (!kDebugMode) return;
  final details = fields.entries
      .map((e) =>
          '${e.key}=${e.value is String ? (e.value as String).replaceAll(_uuidPattern, ':id') : e.value}')
      .join(' ');
  debugPrint('[auth-diag] $event $details');
}

class ApiClient {
  ApiClient({
    String? baseUrl,
    Dio? dio,
    Dio? refreshDio,
    FlutterSecureStorage? storage,
    DeviceProofSigner? proofSigner,
    TokenStore? tokenStore,
    this.keepUnanswered = const Duration(minutes: 5),
  })  : _proofSigner = proofSigner ??
            DeviceProofSigner(enabled: dio == null || kReleaseMode),
        _storage = tokenStore ?? SecureTokenStore(storage),
        _dio = dio ??
            Dio(
              BaseOptions(
                baseUrl: baseUrl ??
                    const String.fromEnvironment(
                      'API_BASE_URL',
                      defaultValue: 'http://10.0.2.2:8080/api/v1',
                    ),
                connectTimeout: const Duration(seconds: 15),
                sendTimeout: const Duration(seconds: 20),
                receiveTimeout: const Duration(seconds: 20),
              ),
            ) {
    const allowInsecureHttp = bool.fromEnvironment(
      'ALLOW_INSECURE_HTTP',
      defaultValue: false,
    );
    final baseUri = Uri.parse(_dio.options.baseUrl);
    if (dio == null || kReleaseMode) {
      validateMobileDeployment(
        environment: const String.fromEnvironment('ENVIRONMENT'),
        release: true,
        baseUri: baseUri,
        allowHttp: allowInsecureHttp,
        devOtp: const bool.fromEnvironment('DEV_AUTH_OTP_ENABLED'),
      );
    }
    // API redirects must not downgrade transport or forward credentials to a
    // different origin. API endpoints return JSON directly.
    _dio.options.followRedirects = false;
    _refreshDio = refreshDio ?? Dio(_dio.options.copyWith());
    _refreshDio.options.followRedirects = false;
    _refreshDio.interceptors.add(
      InterceptorsWrapper(
        onRequest: (options, handler) async {
          try {
            await _attachDeviceProof(options);
            handler.next(options);
          } catch (error) {
            handler.reject(DioException(requestOptions: options, error: error));
          }
        },
        onResponse: (response, handler) {
          _learnTime(response);
          handler.next(response);
        },
        onError: (error, handler) async {
          _learnTime(error.response);
          final again = _signAgain(_refreshDio, error);
          if (again == null) return handler.next(error);
          try {
            handler.resolve(await again);
          } on DioException catch (second) {
            handler.next(second);
          }
        },
      ),
    );
    _dio.interceptors.add(
      InterceptorsWrapper(
        onRequest: (options, handler) async {
          final requestHex = _generateIdempotencyKey();
          options.headers.putIfAbsent(
            'X-Request-Id',
            () =>
                '${requestHex.substring(0, 8)}-${requestHex.substring(8, 12)}-${requestHex.substring(12, 16)}-${requestHex.substring(16, 20)}-${requestHex.substring(20)}',
          );
          options.headers['X-Client-Type'] = 'PATIENT_FLUTTER';
          options.headers['X-Client-Build'] = const String.fromEnvironment(
            'APP_BUILD',
            defaultValue: 'unreported',
          );
          if (_proofSigner.enabled) {
            options.headers['X-Device-Proof-Required'] = '1';
          }
          if (options.extra['client_incident'] == true) {
            if (options.extra['session_generation'] != _sessionGeneration) {
              return handler.reject(
                DioException(
                  requestOptions: options,
                  type: DioExceptionType.cancel,
                ),
              );
            }
            try {
              await _attachDeviceProof(options);
            } catch (error) {
              return handler.reject(
                DioException(requestOptions: options, error: error),
              );
            }
            if (options.extra['session_generation'] != _sessionGeneration) {
              return handler.reject(
                DioException(
                  requestOptions: options,
                  type: DioExceptionType.cancel,
                ),
              );
            }
            return handler.next(options);
          }
          options.extra.putIfAbsent(
            'session_generation',
            () => _sessionGeneration,
          );
          if (!options.path.startsWith('/auth/')) {
            await _waitForRenewal();
            final token = await read('access_token');
            if (options.extra['session_generation'] != _sessionGeneration) {
              return handler.reject(
                DioException(
                  requestOptions: options,
                  type: DioExceptionType.cancel,
                ),
              );
            }
            if (token != null) {
              options.headers['Authorization'] = 'Bearer $token';
            }
          }
          try {
            await _attachDeviceProof(options);
          } catch (error) {
            return handler.reject(
              DioException(requestOptions: options, error: error),
            );
          }
          if (options.extra['session_generation'] != _sessionGeneration) {
            return handler.reject(
              DioException(
                requestOptions: options,
                type: DioExceptionType.cancel,
              ),
            );
          }
          handler.next(options);
        },
        onResponse: (response, handler) {
          _learnTime(response);
          if (_proofSigner.enabled &&
              _isSessionEstablishment(response.requestOptions.path)) {
            final body = response.data;
            if (body is! Map ||
                body['data'] is! Map ||
                body['data']['device_bound'] != true) {
              return handler.reject(
                DioException(
                  requestOptions: response.requestOptions,
                  response: response,
                  error: 'A device-bound session is required.',
                ),
              );
            }
          }
          handler.next(response);
        },
        onError: (error, handler) async {
          _learnTime(error.response);
          final options = error.requestOptions;
          if (options.extra['client_incident'] == true) {
            return handler.next(error);
          }
          if (options.extra['session_generation'] != _sessionGeneration) {
            return handler.next(error);
          }
          final again = _signAgain(_dio, error);
          if (again != null) {
            try {
              return handler.resolve(await again);
            } on DioException catch (second) {
              return handler.next(second);
            }
          }
          if (error.response?.statusCode != 401 ||
              options.path.startsWith('/auth/')) {
            return handler.next(error);
          }
          if (kDebugMode) {
            final body = error.response?.data;
            final err =
                body is Map && body['error'] is Map ? body['error'] : null;
            authDiag('http401', {
              'path': options.path,
              'code': err?['code'],
              'message': err?['message'],
              'retried': options.extra['retried'] == true,
              'gen': _sessionGeneration,
              'hasAuthHeader': options.headers.containsKey('Authorization'),
              'hasProofHeader': options.headers.containsKey('X-Device-Proof'),
              'storedAccess': await _storage.read('access_token') != null,
              'storedRefresh': await _storage.read('refresh_token') != null,
              'deviceBound': await _storage.read('device_bound'),
            });
          }
          if (options.extra['retried'] == true) {
            await expireSession(reason: 'retried request still 401');
            return handler.next(error);
          }
          try {
            await refreshSession();
            final token = await read('access_token');
            if (options.extra['session_generation'] != _sessionGeneration) {
              return handler.next(error);
            }
            if (token == null) return handler.next(error);
            if (options.method != 'GET' && options.method != 'HEAD') {
              return handler.reject(
                DioException(
                  requestOptions: options,
                  type: DioExceptionType.badResponse,
                  response: Response(
                    requestOptions: options,
                    statusCode: 409,
                    data: {
                      'error': {
                        'code': 'SESSION_RENEWED',
                        'message':
                            'Your session was renewed. Please retry this action.',
                      },
                    },
                  ),
                ),
              );
            }
            options.headers['Authorization'] = 'Bearer $token';
            options.extra['retried'] = true;
            final Response<dynamic> retried;
            try {
              retried = await _dio.fetch<dynamic>(options);
            } on DioException catch (retryError) {
              // The session was renewed; this is the retry's own failure
              // (offline, server error), not an expired session (bug audit
              // B8: the original 401 was reported as "session expired").
              return handler.next(retryError);
            }
            handler.resolve(retried);
          } catch (_) {
            handler.next(error);
          }
        },
      ),
    );
  }
  final Dio _dio;
  final DeviceProofSigner _proofSigner;

  /// A right reset code signs nobody in: its answer names no phone.
  bool _isSessionEstablishment(String path) =>
      path.endsWith('/verify-otp') && !path.contains('/password-reset/');

  /// Learns the server's time from its answer. A copy kept by a cache, which
  /// says so with `Age`, carries an old time. A refused signature means the
  /// time known so far is wrong, so the answer's own time replaces it.
  void _learnTime(Response<dynamic>? answer) {
    if (answer == null || answer.headers.value('age') != null) return;
    ServerClock.observe(
      answer.headers.value('date'),
      sentAt: _signatureRefused(answer)
          ? null
          : answer.requestOptions.extra['sent_at'] as DateTime?,
    );
  }

  bool _signatureRefused(Response<dynamic>? answer) {
    final body = answer?.data;
    final error = body is Map ? body['error'] : null;
    final message = error is Map ? error['message'] : null;
    return answer?.statusCode == 401 &&
        '$message'.startsWith('Session proof is invalid');
  }

  /// Sends a request once more when the server refused nothing but its
  /// signature (`device_proof.rs`). The usual reason is a phone set to the
  /// wrong time, and the refusal has just corrected [ServerClock]. The server
  /// did nothing with the first one. Null when that was not the reason.
  Future<Response<dynamic>>? _signAgain(Dio dio, DioException refused) {
    final options = refused.requestOptions;
    if (!_signatureRefused(refused.response) ||
        options.extra['signed_again'] == true) {
      return null;
    }
    options.extra['signed_again'] = true;
    return dio.fetch<dynamic>(options);
  }

  Future<void> _attachDeviceProof(RequestOptions options) async {
    options.extra['sent_at'] = DateTime.now();
    if (!_proofSigner.enabled) return;
    String? binding;
    final body = options.data;
    if (body is Map && _isSessionEstablishment(options.path)) {
      binding = (body['challenge_token'] ??
          body['session_token'] ??
          body['phone_number']) as String?;
    } else if (body is Map &&
        (options.path.endsWith('/auth/refresh') ||
            options.path.endsWith('/auth/logout'))) {
      binding = body['refresh_token'] as String?;
    } else if (!options.path.startsWith('/auth/')) {
      // Sign for the token this request carries. Reading the store again
      // could return a token a refresh saved in between; the proof and the
      // token then differ and the server refuses the request (product owner,
      // 2026-12-23: a photo upload failed on the first try).
      final header = options.headers['Authorization'];
      binding = header is String && header.startsWith('Bearer ')
          ? header.substring('Bearer '.length)
          : await read('access_token');
    }
    // Always replace a previous proof when Dio retries the same RequestOptions.
    options.headers.remove('X-Device-Proof');
    if (binding != null) {
      options.headers['X-Device-Proof'] = await _proofSigner.sign(
        options.method,
        options.uri.path,
        binding,
      );
    }
  }

  late final Dio _refreshDio;
  final TokenStore _storage;
  Uri resolveServerUrl(String value) =>
      Uri.parse(_dio.options.baseUrl).resolve(value);

  /// The live chat socket's address and handshake headers: the same client
  /// type, bearer token and device proof as any authenticated request, so
  /// the upgrade passes the normal auth middleware. Null when signed out.
  Future<({Uri uri, Map<String, String> headers})?> liveSocket() async {
    final token = await read('access_token');
    if (token == null) return null;
    final base = Uri.parse(_dio.options.baseUrl);
    final path =
        '${base.path.endsWith('/') ? base.path.substring(0, base.path.length - 1) : base.path}/chat/live';
    final uri = base.replace(
        scheme: base.scheme == 'https' ? 'wss' : 'ws', path: path, query: null);
    final headers = <String, String>{
      'Authorization': 'Bearer $token',
      'X-Client-Type': 'PATIENT_FLUTTER',
      'X-Client-Build':
          const String.fromEnvironment('APP_BUILD', defaultValue: 'unreported'),
    };
    if (_proofSigner.enabled) {
      headers['X-Device-Proof-Required'] = '1';
      final proof = await _proofSigner.sign('GET', path, token);
      if (proof != null) headers['X-Device-Proof'] = proof;
    }
    return (uri: uri, headers: headers);
  }

  Future<void>? _refresh;
  int _sessionGeneration = 0;
  Future<void> _storageWrites = Future<void>.value();

  Future<void> _serializeSessionStorage(Future<void> Function() operation) {
    final result = Completer<void>();
    _storageWrites = _storageWrites.then((_) async {
      try {
        await operation();
        result.complete();
      } catch (error, stack) {
        result.completeError(error, stack);
      }
    });
    return result.future;
  }

  void Function()? onSessionExpired;
  void Function(Object, StackTrace)? onUnexpectedError;

  /// A request the backend never answered; see [transportFailureKind].
  void Function(String kind, String route)? onTransportFailure;

  void _observeUnexpectedTransport(DioException error) {
    final transport = transportFailureKind(error);
    if (transport != null &&
        error.requestOptions.extra['client_incident'] != true) {
      try {
        onTransportFailure?.call(transport,
            '${error.requestOptions.method} ${error.requestOptions.uri.path}');
      } catch (_) {}
      return;
    }
    // A JSON decoder failure is a contract incident, not an offline response.
    // Reporting errors must never escape into this clinical transport.
    if (error.error is! FormatException ||
        error.requestOptions.extra['client_incident'] == true ||
        (error.response?.statusCode != null &&
            error.response!.statusCode! >= 400 &&
            error.response!.statusCode! < 500)) {
      return;
    }
    try {
      onUnexpectedError?.call(error.error!, error.stackTrace);
    } catch (_) {}
  }

  /// A request made while the session is being renewed waits for the new token
  /// if its own has run out: the server would refuse it.
  Future<void> _waitForRenewal() async {
    final renewal = _refresh;
    if (renewal == null) return;
    final ends = tokenClaims(await read('access_token'))?['exp'];
    if (ends is num &&
        ends * 1000 > ServerClock.now().millisecondsSinceEpoch + 30000) {
      return;
    }
    try {
      await renewal.timeout(const Duration(seconds: 8));
    } catch (_) {/* the request finds out for itself */}
  }

  /// Renews the session if its access token has run out or soon will. For
  /// the return to the app: the server checks every request anyway, so a
  /// session ended elsewhere shows at the next one, and each renewal that is
  /// not needed is one more reply a weak network can lose.
  Future<void> renewIfDue() async {
    final ends = tokenClaims(await read('access_token'))?['exp'];
    if (ends is num &&
        ends * 1000 > ServerClock.now().millisecondsSinceEpoch + 120000) {
      return;
    }
    return refreshSession();
  }

  Future<void> refreshSession() async {
    final pending = _refresh;
    if (pending != null) return pending;
    final operation = _rotate();
    _refresh = operation;
    try {
      await operation;
    } finally {
      if (identical(_refresh, operation)) _refresh = null;
    }
  }

  Future<void> _rotate() async {
    final generation = _sessionGeneration;
    try {
      final refresh = await read('refresh_token');
      authDiag('refresh.start', {
        'gen': generation,
        'hasRefresh': refresh != null,
        'storedRefresh': await _storage.read('refresh_token') != null,
        'deviceBound': await _storage.read('device_bound'),
      });
      if (refresh == null) throw const ApiException(401, '');
      final response = await _refreshDio.post<dynamic>(
        '/auth/refresh',
        data: {'refresh_token': refresh},
      );
      final body = response.data;
      final data =
          body is Map && body['data'] is Map ? body['data'] as Map : null;
      if (data == null ||
          data['access_token'] is! String ||
          data['refresh_token'] is! String) {
        // Not the API's answer (a Wi-Fi sign-in page, a proxy error page):
        // the session was not rejected, so nothing is cleared (bug audit B2).
        throw const UnexpectedRefreshResponse();
      }
      await _serializeSessionStorage(() async {
        if (_sessionGeneration != generation) {
          // Signed out meanwhile: the server now knows the session by the new
          // token, so that is the one to end it with.
          final toTell = await _signOutsToTell();
          if (toTell.contains(refresh)) {
            await _writeSignOutsToTell([
              for (final kept in toTell)
                kept == refresh ? data['refresh_token'] as String : kept
            ]);
          }
          throw const ApiException(401, 'The account session changed.');
        }
        // The one the server will ask for next goes first: if the app is
        // closed between the two, the old access token still finds its way.
        await _storage.write('refresh_token', data['refresh_token'] as String);
        await _storage.write('access_token', data['access_token'] as String);
      });
    } on DioException catch (e) {
      final body = e.response?.data;
      authDiag('refresh.failed', {
        'status': e.response?.statusCode,
        'type': e.type.name,
        'message': body is Map && body['error'] is Map
            ? body['error']['message']
            : null,
        'sameGen': generation == _sessionGeneration,
      });
      if (generation == _sessionGeneration) _observeUnexpectedTransport(e);
      if (generation == _sessionGeneration &&
          (e.response?.statusCode == 401 || e.response?.statusCode == 403)) {
        await expireSession(reason: 'refresh rejected');
      }
      throw _mapError(e);
    } on ApiException catch (e) {
      authDiag('refresh.aborted', {
        'status': e.status,
        'sameGen': generation == _sessionGeneration,
      });
      if (generation == _sessionGeneration) {
        await expireSession(reason: 'refresh aborted locally');
      }
      rethrow;
    }
  }

  final _inflightReads = <String, Future<Response<dynamic>>>{};
  Future<Response<dynamic>> get(String path, {Map<String, dynamic>? query}) {
    final parameters = Map<String, dynamic>.from(query ?? {});
    final keys = parameters.keys.toList()..sort();
    final key = jsonEncode([
      _sessionGeneration,
      path,
      [
        for (final key in keys) [key, parameters[key]],
      ],
    ]);
    final existing = _inflightReads[key];
    if (existing != null) return existing;
    late final Future<Response<dynamic>> work;
    work = _request(
      (options) =>
          _dio.get(path, queryParameters: parameters, options: options),
    ).whenComplete(() {
      if (identical(_inflightReads[key], work)) _inflightReads.remove(key);
    });
    _inflightReads[key] = work;
    return work;
  }

  /// `Idempotency-Key`s of sends the server has not clearly answered, by what
  /// was sent (a hash, never the content). Memory only.
  final _unansweredKeys = <String, ({String key, DateTime at})>{};

  /// How long the same content still counts as a retry. After that it is
  /// meant as a new send: a second "Yes" in a chat must not be swallowed.
  final Duration keepUnanswered;

  /// What was asked for has been taken back: asking again is a new request.
  void forgetUnansweredSends() => _unansweredKeys.clear();

  /// What makes two sends the same send. Photos count by their length, hash
  /// code and ends: hashing megabytes would stall the screen, and the server
  /// itself refuses a key that comes back with different content.
  static String _sameSend(String path, Object? data) {
    Object? brief(Object? value) => switch (value) {
          final Map<dynamic, dynamic> map => {
              for (final entry in map.entries)
                '${entry.key}': brief(entry.value)
            },
          final List<dynamic> list => [for (final item in list) brief(item)],
          final String text when text.length > 4096 => [
              text.length,
              text.hashCode,
              text.substring(0, 64),
              text.substring(text.length - 64),
            ],
          _ => value,
        };
    return sha256
        .convert(utf8.encode(jsonEncode([path, brief(data)])))
        .toString();
  }

  /// [idempotent]: attaches an `Idempotency-Key`, so the server does this
  /// once however often it arrives. When the outcome is unknown
  /// ([ApiException.outcomeUnknown]) the key is kept, and sending the same
  /// thing again gets the first result instead of a duplicate or a false
  /// "already taken". After a clear answer the next send, even of the same
  /// content, is a new one. Pass it for consequential mutations (appointment
  /// booking, prescription upload, chat send, grievance submission); skip it
  /// for naturally idempotent "set to this value" calls (profile update) and
  /// reads.
  /// How long an upload may take each way. Every other request keeps the
  /// shorter limits below, so a dead connection still shows quickly. The
  /// server waits 75 seconds for an upload to arrive
  /// (`admission::receive_upload`) and answers within 10 more.
  static const uploadTimeout = Duration(seconds: 90);

  Future<Response<dynamic>> post(
    String path, {
    Object? data,
    ProgressCallback? onSendProgress,
    bool idempotent = false,
    String? idempotencyKey,
    CancelToken? cancelToken,
    bool upload = false,
  }) async {
    final send =
        idempotent && idempotencyKey == null ? _sameSend(path, data) : null;
    final oldest = DateTime.now().subtract(keepUnanswered);
    _unansweredKeys.removeWhere((_, kept) => !kept.at.isAfter(oldest));
    final key = send == null
        ? idempotencyKey
        : (_unansweredKeys[send] ??=
                (key: _generateIdempotencyKey(), at: DateTime.now()))
            .key;
    try {
      final response = await _request(
        (options) => _dio.post(
          path,
          data: data,
          onSendProgress: onSendProgress,
          options: upload
              ? options.copyWith(
                  sendTimeout: uploadTimeout, receiveTimeout: uploadTimeout)
              : options,
          cancelToken: cancelToken,
        ),
        idempotencyKey: key,
      );
      _unansweredKeys.remove(send);
      return response;
    } on ApiException catch (error) {
      if (!error.outcomeUnknown) _unansweredKeys.remove(send);
      rethrow;
    }
  }

  Future<Response<dynamic>> put(
    String path, {
    Object? data,
    bool idempotent = false,
  }) =>
      _request(
        (options) => _dio.put(path, data: data, options: options),
        idempotencyKey: idempotent ? _generateIdempotencyKey() : null,
      );
  Future<Response<dynamic>> patch(String path, {Object? data}) =>
      _request((options) => _dio.patch(path, data: data, options: options));
  Future<Response<dynamic>> delete(String path,
          {Map<String, dynamic>? query}) =>
      _request((options) =>
          _dio.delete(path, queryParameters: query, options: options));

  /// Raw-bytes GET (a profile photo, not JSON) — everything else in this
  /// client assumes a JSON body, so this bypasses Dio's default JSON
  /// response parsing explicitly rather than trying to coerce bytes through
  /// it. A 404 (no photo set) still throws `ApiException` like any other
  /// error; the caller decides how to treat "no photo" (see
  /// `ProfileRepository.fetchPhotoBytes`).
  Future<List<int>> getBytes(String path, {Map<String, dynamic>? query}) async {
    final response = await _request(
      (options) => _dio.get<List<int>>(
        path,
        queryParameters: query,
        options: options.copyWith(responseType: ResponseType.bytes),
      ),
    );
    return response.data as List<int>;
  }

  /// Like [getBytes], but also returns the server's authoritative
  /// `Content-Type` response header (Remediation E2). Clinical-document
  /// viewing must decide how to render a file from what the server actually
  /// served, not only from a possibly-stale `mimeType` value recorded
  /// earlier in a listing response — this lets a caller cross-check the two.
  /// [path] may be a full absolute URL (e.g. an already-resolved, single-use
  /// signed document-download URL): Dio uses an absolute URL as-is rather
  /// than prefixing it with `baseUrl`.
  Future<TypedBytes> getBytesWithType(String path,
      {Map<String, dynamic>? query}) async {
    final response = await _request(
      (options) => _dio.get<List<int>>(
        path,
        queryParameters: query,
        options: options.copyWith(responseType: ResponseType.bytes),
      ),
    );
    final contentType = response.headers.value('content-type');
    return TypedBytes(
      bytes: Uint8List.fromList(response.data as List<int>),
      contentType: contentType?.split(';').first.trim().toLowerCase(),
    );
  }

  Future<Response<dynamic>> _request(
    Future<Response<dynamic>> Function(Options options) call, {
    String? idempotencyKey,
  }) async {
    final generation = _sessionGeneration;
    try {
      final response = await call(
        Options(
          extra: {'session_generation': generation},
          headers: idempotencyKey != null
              ? {'Idempotency-Key': idempotencyKey}
              : null,
        ),
      );
      if (_sessionGeneration != generation) {
        throw const ApiException(401, 'The account session changed.');
      }
      return response;
    } on DioException catch (e) {
      if (generation == _sessionGeneration) _observeUnexpectedTransport(e);
      throw _mapError(e);
    }
  }

  ApiException _mapError(DioException e) {
    final body = e.response?.data;
    final status = e.response?.statusCode;
    final message = status != null && status >= 500
        ? kNetworkErrorMessage
        : body is Map && body['error'] is Map
            ? (body['error']['message'] ?? 'Request failed').toString()
            // Refused, but not in our words: [ApiException.userMessage] has
            // them. The connection is fine (EC-30).
            : status == 422
                ? ''
                : switch (e.type) {
                    DioExceptionType.connectionTimeout ||
                    DioExceptionType.receiveTimeout ||
                    DioExceptionType.sendTimeout =>
                      'The request timed out. Please retry.',
                    DioExceptionType.connectionError =>
                      'You appear to be offline. Check your connection and retry.',
                    DioExceptionType.cancel => 'The request was cancelled.',
                    _ =>
                      'Unable to reach AfyaMkononi. Check your connection and retry.',
                  };
    final requestId = body is Map && body['meta'] is Map
        ? body['meta']['request_id']?.toString()
        : null;
    final code = body is Map && body['error'] is Map
        ? body['error']['code']?.toString()
        : null;
    final retrySeconds =
        int.tryParse(e.response?.headers.value('retry-after') ?? '');
    final clientKind = status != null || (body is Map && body['error'] is Map)
        ? null
        : switch (e.type) {
            DioExceptionType.connectionTimeout ||
            DioExceptionType.receiveTimeout ||
            DioExceptionType.sendTimeout =>
              'TIMEOUT',
            DioExceptionType.connectionError => 'OFFLINE',
            DioExceptionType.cancel => 'CANCELLED',
            _ => 'UNREACHABLE',
          };
    return ApiException(status, message,
        requestId: requestId,
        code: code,
        clientKind: clientKind,
        retryAfter: retrySeconds == null || retrySeconds < 0
            ? null
            : Duration(seconds: retrySeconds));
  }

  /// When the person signed in. The server ends a session a week after that,
  /// however often it is renewed (`REFRESH_TOKEN_TTL_DAYS`).
  static const signedInAtKey = 'signed_in_at';
  static const _sessionLife = Duration(days: 7);

  /// Changes with every sign-in and sign-out.
  int get sessionGeneration => _sessionGeneration;

  /// Whether the app may open on the stored session while that is renewed. One
  /// that is over by now, or of unknown age, is asked about first, or its pages
  /// would show for a moment before the sign-in screen.
  Future<bool> mayOpenStoredSession() async {
    try {
      if (tokenClaims(await read('access_token')) == null) return false;
      final since = DateTime.tryParse(await _storage.read(signedInAtKey) ?? '');
      if (since == null) return false;
      final age = DateTime.now().difference(since);
      return !age.isNegative && age < _sessionLife;
    } catch (_) {
      return false;
    }
  }

  Future<void> saveTokens(String access, String refresh) async {
    final generation = ++_sessionGeneration;
    authDiag('session.save', {'gen': generation});
    await _serializeSessionStorage(() async {
      if (generation != _sessionGeneration) return;
      await _storage.write('access_token', access);
      await _storage.write('refresh_token', refresh);
      await _storage.write(
          signedInAtKey, DateTime.now().toUtc().toIso8601String());
      if (_proofSigner.enabled) await _storage.write('device_bound', 'true');
    });
    unawaited(tellSignOuts());
  }

  Future<String?> read(String key) async {
    // Existing bearer sessions must authenticate again after adopting device
    // binding. Never silently bind a copied refresh token to a new device key.
    if (_proofSigner.enabled &&
        (key == 'access_token' || key == 'refresh_token') &&
        await _storage.read('device_bound') != 'true') {
      return null;
    }
    return _storage.read(key);
  }

  /// Uses the current session snapshot without refreshing, expiring it or
  /// replaying a mutation when best-effort diagnostics fail.
  Future<bool> sendClientIncident(Map<String, dynamic> payload) async {
    final generation = _sessionGeneration;
    try {
      final token = await read('access_token');
      if (token == null || generation != _sessionGeneration) return false;
      final result = await _dio.post(
        '/client-errors',
        data: payload,
        options: Options(
          headers: {'Authorization': 'Bearer $token'},
          extra: {'client_incident': true, 'session_generation': generation},
          sendTimeout: const Duration(seconds: 2),
          receiveTimeout: const Duration(seconds: 3),
        ),
      );
      return result.statusCode == 202;
    } catch (_) {
      return false;
    }
  }

  /// Stores a value beside the session; it is cleared with it at sign-out.
  Future<void> writeSessionValue(String key, String value) =>
      _serializeSessionStorage(() => _storage.write(key, value));

  Future<void> deleteSessionValue(String key) =>
      _serializeSessionStorage(() => _storage.delete(key));

  /// Signs out on this phone at once; [tellSignOuts] then tells the server. A
  /// slow answer must not look as if nothing happened, nor leave the person
  /// signed in when they close the app meanwhile (EC-21).
  Future<void> endSession() async {
    _renewalAtSignOut = _refresh;
    // From here on a renewal answers for a session that has ended.
    ++_sessionGeneration;
    try {
      await _serializeSessionStorage(() async {
        final refresh = await read('refresh_token');
        if (refresh == null) return;
        await _writeSignOutsToTell([...await _signOutsToTell(), refresh]);
      });
    } catch (_) {/* signing out here comes first */}
    await clearSession();
  }

  Future<void>? _renewalAtSignOut;

  Future<List<String>> _signOutsToTell() async {
    try {
      final kept = await _storage.read(signOutsToTellKey);
      return [
        if (kept != null)
          for (final token in jsonDecode(kept) as List) token as String
      ];
    } catch (_) {
      return const [];
    }
  }

  Future<void> _writeSignOutsToTell(List<String> tokens) => tokens.isEmpty
      ? _storage.delete(signOutsToTellKey)
      : _storage.write(signOutsToTellKey, jsonEncode(tokens));

  Future<void>? _telling;

  /// Tells the server about every sign-out it has not confirmed. Called at
  /// sign-out, when the app starts or returns, and at the next sign-in, until
  /// the server itself has answered. True when nothing is left to tell. Never
  /// throws.
  Future<bool> tellSignOuts() async {
    try {
      await _renewalAtSignOut;
    } catch (_) {/* only its end matters */}
    while (_telling != null) {
      await _telling;
    }
    final telling = _tellSignOuts();
    _telling = telling;
    await telling;
    _telling = null;
    return (await _signOutsToTell()).isEmpty;
  }

  Future<void> _tellSignOuts() async {
    for (final token in await _signOutsToTell()) {
      try {
        Object? answer;
        int status;
        try {
          final response = await _refreshDio
              .post<dynamic>('/auth/logout', data: {'refresh_token': token});
          answer = response.data;
          status = response.statusCode ?? 0;
        } on DioException catch (e) {
          answer = e.response?.data;
          status = e.response?.statusCode ?? 0;
        }
        // Not told: no answer, a Wi-Fi sign-in page, or a server that is busy
        // or failing. Any other refusal is final; asking again changes nothing.
        if (answer is! Map || status == 408 || status == 429 || status >= 500) {
          continue;
        }
        await _serializeSessionStorage(() async => _writeSignOutsToTell([
              for (final kept in await _signOutsToTell())
                if (kept != token) kept
            ]));
      } catch (_) {/* told at the next start */}
    }
  }

  Future<void> clearSession() async {
    ++_sessionGeneration;
    authDiag('session.clear', {'gen': _sessionGeneration});
    _refresh = null;
    await _serializeSessionStorage(_storage.clear);
  }

  Future<void> expireSession({String reason = 'unspecified'}) async {
    authDiag('session.expire', {'reason': reason, 'gen': _sessionGeneration});
    await clearSession();
    onSessionExpired?.call();
  }

  void dispose() {
    onUnexpectedError = null;
    onTransportFailure = null;
    _dio.close();
    _refreshDio.close();
  }
}
