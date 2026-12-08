import 'package:agente_cfe/services/api_service.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  // Simula un token revocado: el servicio debe registrarse de nuevo y repetir el POST.
  test('refreshes a rejected device token and retries the request', () async {
    SharedPreferences.setMockInitialValues({'device_token': 'stale-token'});
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    addTearDown(() {
      debugDefaultTargetPlatformOverride = null;
    });

    const channel = MethodChannel('agente_cfe/api');
    final calls = <MethodCall>[];
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
      calls.add(call);
      final arguments = call.arguments as Map<dynamic, dynamic>;
      final endpoint = arguments['endpoint'] as String;
      final token = arguments['token'] as String?;
      if (endpoint == '/device/status/' && token == 'stale-token') {
        return {
          'statusCode': 403,
          'body': '{"detail":"Las credenciales no son válidas."}',
        };
      }
      if (endpoint == '/device/register/') {
        return {
          'statusCode': 201,
          'body': '{"token":"fresh-token"}',
        };
      }
      if (endpoint == '/device/status/' && token == 'fresh-token') {
        return {
          'statusCode': 200,
          'body': '{"received":true}',
        };
      }
      throw StateError('Solicitud inesperada: $endpoint');
    });
    addTearDown(
      () => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, null),
    );

    final apiService = ApiService();
    await apiService.loadDeviceToken();
    final result = await apiService.postDeviceJson(
      '/device/status/',
      {'connected': true},
      registrationPayload: {'device_uuid': 'test-device'},
    );

    expect(result['received'], isTrue);
    expect(
      calls
          .map((call) => (call.arguments as Map<dynamic, dynamic>)['endpoint'])
          .toList(),
      ['/device/status/', '/device/register/', '/device/status/'],
    );
  });

  test('refreshes the device token when reading its information', () async {
    SharedPreferences.setMockInitialValues({'device_token': 'stale-token'});
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    addTearDown(() {
      debugDefaultTargetPlatformOverride = null;
    });

    const channel = MethodChannel('agente_cfe/api');
    final calls = <MethodCall>[];
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
      calls.add(call);
      final arguments = call.arguments as Map<dynamic, dynamic>;
      final token = arguments['token'] as String?;
      if (call.method == 'getJson' && token == 'stale-token') {
        return {
          'statusCode': 403,
          'body': '{"detail":"Las credenciales no son válidas."}',
        };
      }
      if (call.method == 'postJson' &&
          arguments['endpoint'] == '/device/register/') {
        return {
          'statusCode': 201,
          'body': '{"token":"fresh-token"}',
        };
      }
      if (call.method == 'getJson' && token == 'fresh-token') {
        return {
          'statusCode': 200,
          'body': '{"departamento":"CCC","sims":[]}',
        };
      }
      throw StateError('Solicitud inesperada: ${call.method}');
    });
    addTearDown(
      () => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, null),
    );

    final apiService = ApiService();
    await apiService.loadDeviceToken();
    final info = await apiService.getDeviceInfo(
      registrationPayload: {'device_uuid': 'test-device'},
    );

    expect(info['departamento'], 'CCC');
    expect(calls.map((call) => call.method).toList(), [
      'getJson',
      'postJson',
      'getJson',
    ]);
  });
}
