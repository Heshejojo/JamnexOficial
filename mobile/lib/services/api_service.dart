import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';

/// Cliente de la API del dispositivo; en Android delega el transporte a Kotlin
/// para conservar una ruta celular o Wi-Fi durante cada sincronización.
class ApiService {
  // Estos canales deben coincidir con los nombres registrados en MainActivity.kt.
  static const MethodChannel _apiChannel = MethodChannel('agente_cfe/api');
  // Dirección del backend interno; la app móvil sincroniza directamente por HTTP.
  static const String baseUrl = String.fromEnvironment(
    'API_BASE_URL',
    defaultValue: 'http://10.14.64.15:8000/api',
  );

  String? _deviceToken;

  /// Abre y siempre cierra la sesión de red nativa alrededor de un grupo de llamadas.
  Future<T> withNetworkSession<T>(Future<T> Function() action) async {
    if (kIsWeb || defaultTargetPlatform != TargetPlatform.android) {
      return action();
    }

    await _apiChannel.invokeMethod<void>('beginNetworkSession');
    try {
      return await action();
    } finally {
      await _apiChannel.invokeMethod<void>('endNetworkSession');
    }
  }

  /// Actualiza el token en memoria y lo guarda para los siguientes arranques.
  void setDeviceToken(String token) {
    _deviceToken = token;
    SharedPreferences.getInstance().then((preferences) {
      preferences.setString('device_token', token);
    });
  }

  /// Restaura la credencial emitida por el backend desde almacenamiento local.
  Future<void> loadDeviceToken() async {
    final preferences = await SharedPreferences.getInstance();
    _deviceToken = preferences.getString('device_token');
  }

  /// Lee el código instalado desde Android, que es el valor usado por el servidor.
  Future<int> getInstalledVersionCode() async {
    _requireAndroidUpdates();
    final response = await _apiChannel.invokeMapMethod<String, dynamic>(
      'appVersion',
    );
    final versionCode = response?['versionCode'];
    if (versionCode is! num) {
      throw const ApiException(
        statusCode: 502,
        message: 'Android no devolvió el código de versión instalado.',
      );
    }
    return versionCode.toInt();
  }

  /// Consulta si el backend tiene una publicación superior a la versión instalada.
  Future<Map<String, dynamic>?> checkForAppUpdate(
      int currentVersionCode) async {
    _requireAndroidUpdates();
    final token = _deviceToken;
    if (token == null || token.isEmpty) {
      throw const ApiException(
        statusCode: 401,
        message: 'El dispositivo no está registrado.',
      );
    }
    final response = await _apiChannel.invokeMapMethod<String, dynamic>(
      'getJson',
      {
        'baseUrl': baseUrl,
        'endpoint':
            '/device/app-update/?current_version_code=$currentVersionCode',
        'token': token,
      },
    );
    final data = _decodeNativeResponse(response);
    return data['available'] == true ? data : null;
  }

  /// Descarga y verifica el hash, package ID y código de versión antes de instalar.
  Future<String> downloadAppUpdate(Map<String, dynamic> release) async {
    _requireAndroidUpdates();
    final token = _deviceToken;
    final endpoint = release['download_endpoint'];
    final versionCode = release['version_code'];
    final sha256 = release['sha256'];
    if (token == null ||
        token.isEmpty ||
        endpoint is! String ||
        versionCode is! num ||
        sha256 is! String) {
      throw const ApiException(
        statusCode: 400,
        message: 'La información de la actualización está incompleta.',
      );
    }
    final response = await _apiChannel.invokeMapMethod<String, dynamic>(
      'downloadApk',
      {
        'baseUrl': baseUrl,
        'endpoint': endpoint,
        'token': token,
        'versionCode': versionCode.toInt(),
        'sha256': sha256,
      },
    );
    final path = response?['path'];
    if (path is! String || path.isEmpty) {
      throw const ApiException(
        statusCode: 502,
        message: 'Android no devolvió la ubicación de la APK.',
      );
    }
    return path;
  }

  /// Abre el instalador Android; la instalación siempre requiere confirmación del usuario.
  Future<bool> installDownloadedApk(String path) async {
    _requireAndroidUpdates();
    final response = await _apiChannel.invokeMapMethod<String, dynamic>(
      'installApk',
      {'path': path},
    );
    if (response?['permissionRequired'] is! bool) {
      throw const ApiException(
        statusCode: 502,
        message: 'Android no confirmó la apertura del instalador.',
      );
    }
    return response!['permissionRequired'] != true;
  }

  void _requireAndroidUpdates() {
    if (kIsWeb || defaultTargetPlatform != TargetPlatform.android) {
      throw UnsupportedError(
          'La actualización de APK solo está disponible en Android.');
    }
  }

  Map<String, dynamic> _decodeNativeResponse(Map<String, dynamic>? response) {
    if (response == null || response['statusCode'] is! int) {
      throw const ApiException(
        statusCode: 502,
        message: 'Respuesta inválida del cliente de red Android.',
      );
    }
    final statusCode = response['statusCode'] as int;
    final body = response['body'] as String? ?? '';
    if (statusCode < 200 || statusCode >= 300) {
      throw ApiException(statusCode: statusCode, message: body);
    }
    final decoded = jsonDecode(body);
    if (decoded is! Map<String, dynamic>) {
      throw const ApiException(
        statusCode: 502,
        message: 'La respuesta de actualización no tiene un formato válido.',
      );
    }
    return decoded;
  }

  /// Registra el equipo y conserva el token que autoriza sus siguientes reportes.
  Future<String> registerDevice(Map<String, dynamic> payload) async {
    final response = await _post('/device/register/', payload);
    final token = response['token'] as String?;
    if (token == null || token.isEmpty) {
      throw const ApiException(
          statusCode: 502,
          message: 'El backend no devolvió token de dispositivo.');
    }
    setDeviceToken(token);
    return token;
  }

  /// Devuelve la credencial guardada o registra el equipo si aún no existe.
  Future<String> ensureDeviceRegistered(Map<String, dynamic> payload) async {
    final token = _deviceToken;
    if (token != null && token.isNotEmpty) return token;
    return registerDevice(payload);
  }

  /// Envía un evento autenticado; si el servidor revoca el token, lo renueva una vez.
  Future<Map<String, dynamic>> postDeviceJson(
    String endpoint,
    Map<String, dynamic> payload, {
    Map<String, dynamic>? registrationPayload,
  }) async {
    var token = _deviceToken;
    if (token == null || token.isEmpty) {
      if (registrationPayload != null) {
        token = await registerDevice(registrationPayload);
      } else {
        throw const ApiException(
            statusCode: 401, message: 'El dispositivo no está registrado.');
      }
    }

    try {
      return await _post(endpoint, payload, deviceToken: token);
    } on ApiException catch (error) {
      if (registrationPayload == null ||
          (error.statusCode != 401 && error.statusCode != 403)) {
        rethrow;
      }
      final refreshedToken = await registerDevice(registrationPayload);
      return _post(endpoint, payload, deviceToken: refreshedToken);
    }
  }

  /// Envía un reporte opcional: solo ignora 404 para que backend antiguo sea compatible.
  Future<void> postDeviceJsonIfAvailable(
    String endpoint,
    Map<String, dynamic> payload, {
    Map<String, dynamic>? registrationPayload,
  }) async {
    try {
      await postDeviceJson(
        endpoint,
        payload,
        registrationPayload: registrationPayload,
      );
    } on ApiException catch (error) {
      if (error.statusCode != 404) rethrow;
      debugPrint(
        'El backend aún no admite $endpoint; se omite solo este reporte.',
      );
    }
  }

  /// Implementa el POST común y traduce respuestas nativas/HTTP a un mismo resultado.
  Future<Map<String, dynamic>> _post(
    String endpoint,
    Map<String, dynamic> payload, {
    String? deviceToken,
  }) async {
    late final int statusCode;
    late final String responseBody;
    if (!kIsWeb && defaultTargetPlatform == TargetPlatform.android) {
      // Android abre la URL sobre la red seleccionada y devuelve código más cuerpo.
      final response = await _apiChannel.invokeMapMethod<String, dynamic>(
        'postJson',
        {
          'baseUrl': baseUrl,
          'endpoint': endpoint,
          'payload': payload,
          'token': deviceToken,
        },
      );
      if (response == null || response['statusCode'] is! int) {
        throw const ApiException(
          statusCode: 502,
          message: 'Respuesta inválida del cliente de red Android.',
        );
      }
      statusCode = response['statusCode'] as int;
      responseBody = response['body'] as String? ?? '';
    } else {
      // Para pruebas web/no Android se usa el cliente HTTP de Dart directamente.
      final response = await http
          .post(
            Uri.parse('$baseUrl$endpoint'),
            headers: {
              'Content-Type': 'application/json',
              if (deviceToken != null) 'Authorization': 'Device $deviceToken',
            },
            body: jsonEncode(payload),
          )
          .timeout(const Duration(seconds: 60));
      statusCode = response.statusCode;
      responseBody = response.body;
    }

    if (statusCode >= 200 && statusCode < 300) {
      if (responseBody.isEmpty) {
        return <String, dynamic>{};
      }
      return jsonDecode(responseBody) as Map<String, dynamic>;
    }

    throw ApiException(
      statusCode: statusCode,
      message: responseBody,
    );
  }
}

/// Error de transporte/API con estado HTTP y texto de respuesta para diagnóstico.
class ApiException implements Exception {
  final int statusCode;
  final String message;

  const ApiException({required this.statusCode, required this.message});

  @override
  String toString() =>
      'ApiException(statusCode: $statusCode, message: $message)';
}
