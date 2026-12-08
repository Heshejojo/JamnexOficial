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

  /// Consulta la ficha privada del equipo y renueva su credencial una sola vez si hace falta.
  Future<Map<String, dynamic>> getDeviceInfo({
    required Map<String, dynamic> registrationPayload,
  }) async {
    var token = _deviceToken;
    if (token == null || token.isEmpty) {
      token = await registerDevice(registrationPayload);
    }

    try {
      return await _get('/device/info/', deviceToken: token);
    } on ApiException catch (error) {
      if (error.statusCode != 401 && error.statusCode != 403) rethrow;
      final refreshedToken = await registerDevice(registrationPayload);
      return _get('/device/info/', deviceToken: refreshedToken);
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

  Future<Map<String, dynamic>> _get(
    String endpoint, {
    required String deviceToken,
  }) async {
    late final int statusCode;
    late final String responseBody;
    if (!kIsWeb && defaultTargetPlatform == TargetPlatform.android) {
      final response = await _apiChannel.invokeMapMethod<String, dynamic>(
        'getJson',
        {
          'baseUrl': baseUrl,
          'endpoint': endpoint,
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
      final response = await http.get(
        Uri.parse('$baseUrl$endpoint'),
        headers: {'Authorization': 'Device $deviceToken'},
      ).timeout(const Duration(seconds: 60));
      statusCode = response.statusCode;
      responseBody = response.body;
    }

    if (statusCode >= 200 && statusCode < 300) {
      return jsonDecode(responseBody) as Map<String, dynamic>;
    }
    throw ApiException(statusCode: statusCode, message: responseBody);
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
