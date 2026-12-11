import 'dart:convert';

import 'package:flutter/foundation.dart'
    show defaultTargetPlatform, kIsWeb, TargetPlatform;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'device_info_page.dart';
import 'models/device_snapshot.dart';
import 'services/api_service.dart';
import 'services/device_service.dart';
import 'providers/sync_provider.dart';
import 'widgets/capture_identity_dialog.dart';

/// Arranca la interfaz del agente Jamnex para capturar y sincronizar el teléfono.
void main() {
  runApp(const AgenteCfeApp());
}

/// Configuración raíz: tema, nombre visible y pantalla principal.
class AgenteCfeApp extends StatelessWidget {
  const AgenteCfeApp({super.key});

  /// Define la apariencia común y muestra el flujo de captura del dispositivo.
  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'Jamnex',
      debugShowCheckedModeBanner: false,
      theme: ThemeData(
        colorScheme: ColorScheme.fromSeed(
          seedColor: const Color(0xFF1E3A8A),
          brightness: Brightness.light,
        ),
        scaffoldBackgroundColor: const Color(0xFFF5F7FB),
        useMaterial3: true,
      ),
      home: const DeviceAgentHome(),
    );
  }
}

/// Pantalla que presenta los datos del teléfono y permite sincronizarlos.
class DeviceAgentHome extends StatefulWidget {
  const DeviceAgentHome({super.key});

  /// Crea el estado que conserva la última captura y coordina las sincronizaciones.
  @override
  State<DeviceAgentHome> createState() => _DeviceAgentHomeState();
}

class _DeviceAgentHomeState extends State<DeviceAgentHome>
    with WidgetsBindingObserver {
  // Estos servicios separan la captura, la comunicación HTTP y la cola offline.
  final DeviceService _deviceService = DeviceService();
  final ApiService _apiService = ApiService();
  final SyncProvider _syncProvider = SyncProvider();
  static const MethodChannel _simChannel = MethodChannel('agente_cfe/sim');
  bool _isLoading = false;
  bool _permissionRefreshPending = false;
  bool _deviceInfoRouteOpen = false;
  String _status = 'Pendiente';
  String _lastSync = 'Nunca';
  String? _identitySyncError;
  DeviceSnapshot? _snapshot;
  String? _serialOverride;
  String? _imei1Override;
  String? _imei2Override;
  String? _deviceUuid;
  final Map<String, Map<String, dynamic>> _iccidOverrides = {};

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _simChannel.setMethodCallHandler(_handleNativeCall);
    _initialize();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _simChannel.setMethodCallHandler(null);
    super.dispose();
  }

  Future<dynamic> _handleNativeCall(MethodCall call) async {
    if (call.method == 'openDeviceInfo') {
      await _simChannel.invokeMethod<void>('acknowledgeDeviceInfoOpen');
      await _openDeviceInfo();
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed && _permissionRefreshPending) {
      _permissionRefreshPending = false;
      _collectAndSend();
    }
  }

  /// Restaura la sesión local, agenda trabajo en segundo plano e inicia el primer envío.
  Future<void> _initialize() async {
    // Leer token y cola en paralelo evita retrasar el arranque esperando una tarea tras otra.
    await Future.wait([
      _apiService.loadDeviceToken(),
      _syncProvider.load(),
    ]);
    await _loadIdentityOverrides();

    // El canal nativo programa reintentos periódicos incluso si se cierra la UI.
    try {
      await _simChannel.invokeMethod<void>(
        'scheduleBackgroundSync',
        {'baseUrl': ApiService.baseUrl},
      );
    } on PlatformException catch (error) {
      debugPrint(
          'No se pudo programar la sincronización en segundo plano: $error');
    }

    await _collectAndSend();
    if (!kIsWeb && defaultTargetPlatform == TargetPlatform.android) {
      try {
        final shouldOpen = await _simChannel.invokeMethod<bool>(
          'consumePendingDeviceInfoOpen',
        );
        if (shouldOpen == true) await _openDeviceInfo();
      } on MissingPluginException catch (error) {
        debugPrint('No se pudo leer la acción de la baldosa Jamnex: $error');
      }
    }
  }

  Future<void> _openDeviceInfo() async {
    if (!mounted || _deviceInfoRouteOpen) return;
    _deviceInfoRouteOpen = true;
    try {
      await Navigator.of(context).push<void>(
        MaterialPageRoute(
          builder: (_) => DeviceInfoPage(
            snapshot: _snapshot,
            loadServerInfo: _loadServerDeviceInfo,
          ),
        ),
      );
    } finally {
      _deviceInfoRouteOpen = false;
    }
  }

  Future<Map<String, dynamic>> _loadServerDeviceInfo() async {
    final snapshot = _snapshot ?? await _deviceService.collectDeviceSnapshot();
    final deviceUuid = _deviceUuid ??
        snapshot.deviceId ??
        'flutter-${DateTime.now().millisecondsSinceEpoch}';
    _deviceUuid = deviceUuid;
    final registrationPayload = snapshot.toBackendPayload()
      ..['device_uuid'] = deviceUuid;
    return _apiService.getDeviceInfo(
      registrationPayload: registrationPayload,
    );
  }

  /// Captura el estado del teléfono, compone reportes y los envía en orden.
  Future<void> _collectAndSend() async {
    // Evita que el botón, el arranque y una acción del usuario dupliquen una captura.
    if (_isLoading) return;
    final pendingEvents = <Map<String, dynamic>>[];
    if (mounted) {
      setState(() {
        _isLoading = true;
        _status = 'Sincronizando';
      });
    }

    try {
      // Primero recupera la identidad local y obtiene una lectura nueva del teléfono.
      await _apiService.loadDeviceToken();
      final collectedSnapshot = await _deviceService.collectDeviceSnapshot();
      var snapshot = collectedSnapshot;
      // Si Android no entrega UUID, el identificador alternativo permite registrar el equipo.
      final deviceUuid = snapshot.deviceId ??
          'flutter-${DateTime.now().millisecondsSinceEpoch}';
      _deviceUuid = deviceUuid;
      // Mantiene separada la captura del sistema de la copia corregida por el usuario.
      snapshot = _applyIdentityOverrides(snapshot, deviceUuid);
      if (mounted) {
        setState(() {
          _snapshot = snapshot;
        });
      }
      await _updateDeviceInfoWidget(snapshot);
      // La API recibe registro, estado, red, SIMs y consumo como eventos separados.
      final devicePayload = snapshot.toBackendPayload()
        ..['device_uuid'] = deviceUuid;
      // El evento de estado incluye solo campos que cambian en cada lectura.
      final statusPayload = <String, dynamic>{
        'device_uuid': deviceUuid,
        'battery_percent': snapshot.batteryPercent,
        'battery_status': snapshot.batteryStatus,
        'connected': snapshot.connected,
        'ram_total': snapshot.ramTotalMb,
        'almacenamiento_total': snapshot.almacenamientoTotalMb,
        'ram_usada': snapshot.ramUsedMb,
        'ram_disponible': snapshot.ramAvailableMb,
        'almacenamiento_usado': snapshot.almacenamientoUsadoMb,
        'almacenamiento_disponible': snapshot.almacenamientoDisponibleMb,
        'battery_temperature': snapshot.batteryTemperature,
        'timestamp': snapshot.timestamp.toUtc().toIso8601String(),
      };
      pendingEvents
          .add({'endpoint': '/device/status/', 'payload': statusPayload});
      pendingEvents.add({
        'endpoint': '/device/network/',
        'payload': {
          'tipo_conexion': _networkType(snapshot.connectionType),
        },
      });
      // Conserva los identificadores originales del hardware al enviar SIMs.
      for (var index = 0; index < snapshot.sims.length; index++) {
        final sim = snapshot.sims[index];
        final reportedSim = collectedSnapshot.sims[index];
        pendingEvents.add({
          'endpoint': '/device/sim/',
          'payload': {
            'sim_uuid': _simUuid(deviceUuid, sim),
            'iccid': reportedSim['iccid'],
            'slot': sim['slot'],
            'operador_nombre': sim['operador'],
            'pais': sim['pais'],
            'mcc': sim['mcc'],
            'mnc': sim['mnc'],
            'numero_telefonico': sim['numero'],
            'carrier_id': sim['carrier_id'],
            'esim': sim['esim'],
            'tecnologia': snapshot.networkTechnology,
            'roaming': snapshot.roaming,
          },
        });
      }
      // Incluye ICCIDs leídos por OCR aunque el permiso impida enumerar las SIM.
      final identitySims = _iccidOverrides.entries.map((entry) {
        final slot = entry.value['slot'];
        return <String, dynamic>{
          if (slot is int && slot >= 0)
            'slot': slot
          else
            'sim_uuid': entry.value['sim_uuid'],
          'iccid': entry.value['iccid'],
        };
      }).toList();
      final identityPayload = <String, dynamic>{
        if (_serialOverride != null) 'serial': _serialOverride,
        if (_imei1Override != null) 'imei_1': _imei1Override,
        if (_imei2Override != null) 'imei_2': _imei2Override,
        if (identitySims.isNotEmpty) 'sims': identitySims,
      };
      // Un reporte explícito de lectura permite distinguir "sin SIM" de "sin permiso".
      if (snapshot.simsReadable == true) {
        pendingEvents.add({
          'endpoint': '/device/sims/status/',
          'payload': {
            'sim_count': snapshot.sims.length,
            'sim_slots': snapshot.sims
                .map((sim) => sim['slot'])
                .whereType<num>()
                .map((slot) => slot.toInt())
                .toList(),
          },
        });
      }
      if (snapshot.mobileDataDayMb != null) {
        pendingEvents.add({
          'endpoint': '/device/consumption/',
          'payload': {
            'consumo_datos_movil': snapshot.mobileDataDayMb,
            'periodo': 'diario',
            'sim_slot': snapshot.mobileDataSimSlot ?? -1,
          },
        });
      }
      // Android mantiene una sesión de red elegida mientras transmite todo el lote.
      await _apiService.withNetworkSession(() async {
        await _apiService.ensureDeviceRegistered(devicePayload);
        // Vacía eventos anteriores antes de los nuevos para preservar el orden temporal.
        await _syncProvider.retry((item) async {
          final payload =
              Map<String, dynamic>.from(item['payload'] as Map? ?? {});
          payload['device_uuid'] = deviceUuid;
          await _postDeviceEvent(
            item['endpoint'] as String,
            payload,
            devicePayload,
          );
        });
        for (final event in pendingEvents) {
          await _postDeviceEvent(
            event['endpoint'] as String,
            Map<String, dynamic>.from(event['payload'] as Map),
            devicePayload,
          );
        }
        // Los cambios de serie/ICCID no se agregan a la cola de telemetría general.
        // Se muestran como pendientes si fallan; la siguiente sincronización los vuelve a intentar.
        if (identityPayload.isNotEmpty) {
          try {
            await _apiService.postDeviceJson(
              '/device/identity/',
              identityPayload,
              registrationPayload: devicePayload,
            );
            _identitySyncError = null;
          } catch (error) {
            debugPrint(
                'No se pudieron sincronizar los identificadores: $error');
            _identitySyncError = error is ApiException
                ? 'El servidor rechazó la edición (HTTP ${error.statusCode}). '
                    'Verifica que la SIM siga asignada a este equipo y que el ICCID no esté duplicado.'
                : 'No se pudieron enviar los identificadores; se volverán a intentar en la próxima sincronización.';
          }
        }
      });

      if (mounted) {
        setState(() {
          _snapshot = snapshot;
          _status = _identitySyncError == null
              ? 'Sincronizado'
              : 'Identificadores pendientes';
          _lastSync = DateTime.now().toLocal().toString().substring(0, 16);
        });
        if (_identitySyncError != null) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(content: Text(_identitySyncError!)),
          );
        }
      }
    } catch (error) {
      debugPrint('Error al sincronizar datos del dispositivo: $error');
      // En un fallo de red, guarda cada evento para reenviarlo en la próxima sesión.
      for (final event in pendingEvents) {
        await _syncProvider.enqueue({
          ...event,
          'type': 'device_event',
          'created_at': DateTime.now().toUtc().toIso8601String(),
        });
      }
      if (mounted) {
        setState(() {
          _status = 'Error de sincronización';
        });
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text(
                'No se pudieron enviar los cambios. Revisa la conexión y vuelve a sincronizar.'),
          ),
        );
      }
    } finally {
      if (mounted) {
        setState(() {
          _isLoading = false;
        });
      }
    }
  }

  Future<void> _updateDeviceInfoWidget(DeviceSnapshot snapshot) async {
    if (kIsWeb || defaultTargetPlatform != TargetPlatform.android) return;
    final iccids = <String>{
      ...snapshot.sims
          .map((sim) => sim['iccid']?.toString().trim() ?? '')
          .where((iccid) => iccid.isNotEmpty),
      ..._iccidOverrides.values
          .map((sim) => sim['iccid']?.toString().trim() ?? '')
          .where((iccid) => iccid.isNotEmpty),
    }.toList();
    try {
      await _simChannel.invokeMethod<void>('updateDeviceInfoWidget', {
        'serial': snapshot.serial,
        'imei1': snapshot.imei1,
        'imei2': snapshot.imei2,
        'iccids': iccids,
      });
    } on MissingPluginException catch (error) {
      debugPrint('No se pudo actualizar el widget Jamnex: $error');
    } on PlatformException catch (error) {
      debugPrint('El widget Jamnex no se pudo actualizar: ${error.message}');
    }
  }

  /// Recupera los identificadores verificados mediante OCR y conserva instalaciones previas.
  Future<void> _loadIdentityOverrides() async {
    // Las correcciones manuales se guardan localmente y sobreviven a reinicios.
    final preferences = await SharedPreferences.getInstance();
    final storedIdentity = preferences.getString('manual_device_identity');
    if (storedIdentity == null) return;

    final decoded = jsonDecode(storedIdentity);
    if (decoded is! Map) {
      throw const FormatException(
          'Los identificadores locales no son válidos.');
    }
    final serial = decoded['serial'];
    if (serial != null && serial is! String) {
      throw const FormatException('El número de serie local no es válido.');
    }
    _serialOverride = serial as String?;
    final imei1 = decoded['imei_1'];
    final imei2 = decoded['imei_2'];
    if (imei1 != null && imei1 is! String) {
      throw const FormatException('El IMEI 1 local no es válido.');
    }
    if (imei2 != null && imei2 is! String) {
      throw const FormatException('El IMEI 2 local no es válido.');
    }
    _imei1Override = imei1 as String?;
    _imei2Override = imei2 as String?;
    final storedOverrides = decoded['sims'];
    if (storedOverrides == null) return;
    if (storedOverrides is! Map) {
      throw const FormatException(
          'Los ICCID editados localmente no son válidos.');
    }
    for (final entry in storedOverrides.entries) {
      if (entry.key is! String || entry.value is! Map) {
        throw const FormatException(
            'Un ICCID editado localmente no es válido.');
      }
      final override = Map<String, dynamic>.from(entry.value as Map);
      if (override['sim_uuid'] is! String || override['iccid'] is! String) {
        throw const FormatException(
            'Faltan datos de un ICCID editado localmente.');
      }
      _iccidOverrides[entry.key as String] = override;
    }
  }

  /// Devuelve una copia de la captura con las correcciones manuales vigentes.
  DeviceSnapshot _applyIdentityOverrides(
    DeviceSnapshot snapshot,
    String deviceUuid,
  ) {
    // No modifica el dato leído del sistema; crea una copia con la identidad corregida.
    final sims = snapshot.sims.map((sim) {
      final override = _iccidOverrides[_simUuid(deviceUuid, sim)];
      return override == null
          ? sim
          : <String, dynamic>{...sim, 'iccid': override['iccid']};
    }).toList();
    return snapshot.copyWith(
      serial: _serialOverride,
      imei1: _imei1Override,
      imei2: _imei2Override,
      sims: sims,
    );
  }

  /// Obtiene un identificador de SIM estable para vincular sus correcciones locales.
  String _simUuid(String deviceUuid, Map<String, dynamic> sim) {
    // La suscripción es el identificador preferido; la ranura es el respaldo estable.
    final subscriptionId = sim['subscription_id']?.toString().trim();
    if (subscriptionId != null && subscriptionId.isNotEmpty) {
      return subscriptionId;
    }
    return 'sim-$deviceUuid-${sim['slot'] ?? 0}';
  }

  /// Lee serie e ICCID de capturas, persiste las selecciones y sincroniza.
  Future<void> _editIdentity() async {
    final snapshot = _snapshot;
    if (snapshot == null) return;

    final deviceUuid =
        snapshot.deviceId ?? 'flutter-${DateTime.now().millisecondsSinceEpoch}';
    final simTargets = <String, Map<String, dynamic>>{};
    for (var index = 0; index < snapshot.sims.length; index++) {
      final sim = snapshot.sims[index];
      final simUuid = _simUuid(deviceUuid, sim);
      simTargets[simUuid] = {
        'sim_uuid': simUuid,
        'slot': sim['slot'] is num ? (sim['slot'] as num).toInt() : index,
      };
    }

    final updates = await showDialog<Map<String, dynamic>>(
      context: context,
      builder: (_) => CaptureIdentityDialog(
        deviceUuid: deviceUuid,
        simTargets: simTargets,
      ),
    );
    if (updates == null || !mounted) return;

    final serial = updates['serial'] as String;
    final imei1 = updates['imei_1'] as String;
    final imei2 = updates['imei_2'] as String;
    final sims = List<Map<String, dynamic>>.from(updates['sims'] as List);
    final updatedSerial = serial.isNotEmpty ? serial : _serialOverride;
    final updatedImei1 = imei1.isNotEmpty ? imei1 : _imei1Override;
    final updatedImei2 = imei2.isNotEmpty ? imei2 : _imei2Override;
    final updatedIccidOverrides =
        Map<String, Map<String, dynamic>>.from(_iccidOverrides);
    for (final sim in sims) {
      final simUuid = sim['sim_uuid'] as String;
      final override = Map<String, dynamic>.from(sim)..remove('label');
      updatedIccidOverrides[simUuid] = override;
    }

    // Persiste los cambios antes de sincronizar para no perderlos si la red falla.
    final preferences = await SharedPreferences.getInstance();
    final saved = await preferences.setString(
      'manual_device_identity',
      jsonEncode({
        if (updatedSerial != null) 'serial': updatedSerial,
        if (updatedImei1 != null) 'imei_1': updatedImei1,
        if (updatedImei2 != null) 'imei_2': updatedImei2,
        'sims': updatedIccidOverrides,
      }),
    );
    if (!saved) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content:
                Text('No se pudieron guardar los cambios en este teléfono.'),
          ),
        );
      }
      return;
    }
    _serialOverride = updatedSerial;
    _imei1Override = updatedImei1;
    _imei2Override = updatedImei2;
    _iccidOverrides
      ..clear()
      ..addAll(updatedIccidOverrides);
    await _collectAndSend();
  }

  /// Envía un evento y mantiene compatibilidad con backends que no conocen el estado SIM.
  Future<void> _postDeviceEvent(
    String endpoint,
    Map<String, dynamic> payload,
    Map<String, dynamic> registrationPayload,
  ) async {
    // El endpoint de estado de SIM es opcional en versiones antiguas del backend.
    if (endpoint == '/device/sims/status/') {
      await _apiService.postDeviceJsonIfAvailable(
        endpoint,
        payload,
        registrationPayload: registrationPayload,
      );
      return;
    }
    await _apiService.postDeviceJson(
      endpoint,
      payload,
      registrationPayload: registrationPayload,
    );
  }

  /// Abre la solicitud de permisos nativos y muestra un error si Android no responde.
  Future<void> _requestDevicePermissions() async {
    _permissionRefreshPending = true;
    try {
      final result =
          await _simChannel.invokeMethod<String>('requestPermissions');
      if (result == 'granted') {
        _permissionRefreshPending = false;
        await _collectAndSend();
      }
    } on PlatformException catch (error) {
      _permissionRefreshPending = false;
      debugPrint('No se pudieron solicitar permisos del dispositivo: $error');
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('No fue posible abrir la solicitud de permisos.'),
          ),
        );
      }
    } on MissingPluginException catch (error) {
      _permissionRefreshPending = false;
      debugPrint('El canal Android de permisos no está disponible: $error');
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('Esta acción requiere la versión Android de Jamnex.'),
          ),
        );
      }
    }
  }

  /// Convierte las etiquetas de conectividad de la interfaz al contrato de la API.
  String _networkType(String? connectionType) {
    switch (connectionType) {
      case 'Wi‑Fi':
        return 'WIFI';
      case 'Datos móviles':
        return 'DATOS_MOVILES';
      default:
        return 'SIN_CONEXION';
    }
  }

  @override
  Widget build(BuildContext context) {
    // La pantalla muestra el estado, resumen del equipo, consumo y controles de sync.
    return Scaffold(
      appBar: AppBar(
        title: const Text('Jamnex'),
        actions: [
          IconButton(
            tooltip: 'Información del equipo',
            onPressed: _openDeviceInfo,
            icon: const Icon(Icons.info_outline_rounded),
          ),
          Chip(
            label: Text(_status),
            backgroundColor: _status == 'Sincronizado'
                ? const Color(0xFFDCFCE7)
                : _status == 'Sincronizando'
                    ? const Color(0xFFDBEAFE)
                    : const Color(0xFFFEE2E2),
            labelStyle: TextStyle(
              color: _status == 'Sincronizado'
                  ? const Color(0xFF166534)
                  : _status == 'Sincronizando'
                      ? const Color(0xFF1D4ED8)
                      : const Color(0xFF991B1B),
              fontWeight: FontWeight.w700,
            ),
          ),
          const SizedBox(width: 12),
        ],
      ),
      body: SafeArea(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(18),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text(
                'Consumo de datos',
                style: TextStyle(fontSize: 22, fontWeight: FontWeight.w800),
              ),
              const SizedBox(height: 18),
              _snapshot == null
                  ? const DeviceSummaryCard(
                      title: 'Equipo no revisado',
                      value: 'Sin datos aún',
                      subtitle:
                          'Presiona sincronizar para recoger información.',
                      icon: Icons.phone_android_rounded,
                      color: Color(0xFF3B82F6),
                    )
                  : DeviceSummaryCard(
                      title: _snapshot!.fabricante ?? 'Dispositivo',
                      value: _snapshot!.modelo ?? 'Modelo no disponible',
                      subtitle:
                          '${_snapshot!.versionAndroid ?? 'Android no disponible'} · ${_snapshot!.batteryPercent ?? 0}% batería\nIMEI: ${_snapshot!.imei1 ?? 'No disponible'}\nSerie: ${_snapshot!.serial ?? 'No disponible'}',
                      icon: Icons.phone_android_rounded,
                      color: const Color(0xFF2563EB),
                    ),
              const SizedBox(height: 10),
              SizedBox(
                width: double.infinity,
                child: OutlinedButton.icon(
                  onPressed:
                      _snapshot == null || _isLoading ? null : _editIdentity,
                  icon: const Icon(Icons.photo_library_outlined),
                  label: const Text('Leer capturas'),
                ),
              ),
              const SizedBox(height: 18),
              _MobileDataHero(snapshot: _snapshot),
              const SizedBox(height: 20),
              _MonitoringPanel(snapshot: _snapshot),
              if (_snapshot?.simsReadable != true) ...[
                const SizedBox(height: 8),
                SizedBox(
                  width: double.infinity,
                  child: OutlinedButton.icon(
                    onPressed: _isLoading ? null : _requestDevicePermissions,
                    icon: const Icon(Icons.security_rounded),
                    label: const Text('Conceder permisos'),
                  ),
                ),
              ],
              const SizedBox(height: 20),
              Container(
                padding: const EdgeInsets.all(18),
                decoration: BoxDecoration(
                  color: Colors.white,
                  borderRadius: BorderRadius.circular(20),
                  boxShadow: [
                    BoxShadow(
                      color: Colors.black.withOpacity(0.04),
                      blurRadius: 12,
                      offset: const Offset(0, 8),
                    ),
                  ],
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Text(
                      'Sincronización',
                      style:
                          TextStyle(fontSize: 18, fontWeight: FontWeight.w800),
                    ),
                    const SizedBox(height: 10),
                    Text('Última sincronización: $_lastSync'),
                    const SizedBox(height: 16),
                    SizedBox(
                      width: double.infinity,
                      child: FilledButton.icon(
                        onPressed: _isLoading ? null : _collectAndSend,
                        icon: _isLoading
                            ? const SizedBox(
                                width: 18,
                                height: 18,
                                child:
                                    CircularProgressIndicator(strokeWidth: 2),
                              )
                            : const Icon(Icons.sync_rounded),
                        label: Text(_isLoading
                            ? 'Sincronizando...'
                            : 'Sincronizar ahora'),
                      ),
                    ),
                    const SizedBox(height: 18),
                    const Center(
                      child: Column(
                        children: [
                          Text(
                            'Developed by Julio Cesar C Acosta & Adrian M Mancha',
                            textAlign: TextAlign.center,
                            style: TextStyle(
                              color: Color(0xFF64748B),
                              fontSize: 12,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                          SizedBox(height: 4),
                          Text(
                            '© 2026 Jamnex. All rights reserved.',
                            textAlign: TextAlign.center,
                            style: TextStyle(
                              color: Color(0xFF94A3B8),
                              fontSize: 10,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Tarjeta destacada con consumo diario y progreso respecto al límite configurado.
class _MobileDataHero extends StatelessWidget {
  final DeviceSnapshot? snapshot;

  const _MobileDataHero({required this.snapshot});

  /// Convierte una medición en MB a una cifra legible para el panel.
  String _formatMb(num? megabytes) {
    if (megabytes == null) return 'No disponible';
    return '${megabytes.toStringAsFixed(2)} MB';
  }

  /// El límite se conserva en MB y se presenta en GB para facilitar su lectura.
  String _formatGb(num? megabytes) {
    if (megabytes == null) return 'No disponible';
    return '${(megabytes / 1024).toStringAsFixed(2)} GB';
  }

  @override
  Widget build(BuildContext context) {
    // El progreso queda acotado entre 0 y 100 %, aunque el consumo supere el límite.
    final used = snapshot?.mobileDataDayMb;
    final limit = snapshot?.mobileDataLimitMb ?? 2048;
    final progress =
        used == null ? 0.0 : (used / limit).clamp(0.0, 1.0).toDouble();
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(22),
      decoration: BoxDecoration(
        color: const Color(0xFF0F766E),
        borderRadius: BorderRadius.circular(22),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Row(
            children: [
              Icon(Icons.data_usage_rounded, color: Colors.white),
              SizedBox(width: 10),
              Text('Datos móviles',
                  style: TextStyle(
                      color: Colors.white,
                      fontSize: 18,
                      fontWeight: FontWeight.w800)),
            ],
          ),
          const SizedBox(height: 18),
          Text(_formatMb(used),
              style: const TextStyle(
                  color: Colors.white,
                  fontSize: 36,
                  fontWeight: FontWeight.w900)),
          const SizedBox(height: 4),
          const Text('Usados hoy',
              style: TextStyle(color: Color(0xFFCCFBF1), fontSize: 13)),
          const SizedBox(height: 18),
          ClipRRect(
            borderRadius: BorderRadius.circular(8),
            child: LinearProgressIndicator(
              value: progress,
              minHeight: 10,
              backgroundColor: const Color(0xFF115E59),
              valueColor:
                  const AlwaysStoppedAnimation<Color>(Color(0xFFFDE68A)),
            ),
          ),
          const SizedBox(height: 12),
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Text('${(progress * 100).toStringAsFixed(1)}% del límite',
                  style: const TextStyle(
                      color: Colors.white, fontWeight: FontWeight.w700)),
              Text('Límite ${_formatGb(limit)}',
                  style: const TextStyle(color: Color(0xFFCCFBF1))),
            ],
          ),
          const SizedBox(height: 14),
        ],
      ),
    );
  }
}

/// Panel expandible con recursos del equipo, conectividad y datos de cada SIM.
class _MonitoringPanel extends StatelessWidget {
  final DeviceSnapshot? snapshot;

  const _MonitoringPanel({required this.snapshot});

  /// Formatea medidas opcionales; null significa que el equipo no pudo reportarlas.
  String _formatMb(num? megabytes) {
    if (megabytes == null) return 'No disponible';
    return '${megabytes.toStringAsFixed(2)} MB';
  }

  /// Convierte la misma unidad base para las tarjetas de memoria y almacenamiento.
  String _formatGb(num? megabytes) {
    if (megabytes == null) return 'No disponible';
    return '${(megabytes / 1024).toStringAsFixed(2)} GB';
  }

  /// Evita mostrar valores vacíos o nulos en los detalles de cada SIM.
  String _value(Map<String, dynamic> sim, String key) {
    final value = sim[key];
    return value == null || value.toString().isEmpty
        ? 'No disponible'
        : value.toString();
  }

  /// Presenta una fila accesible de etiqueta y valor para los detalles técnicos.
  Widget _detail(String label, String value) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: 116,
            child: Text(label,
                style: const TextStyle(color: Color(0xFF64748B), fontSize: 12)),
          ),
          Expanded(
              child: Text(value,
                  style: const TextStyle(
                      fontWeight: FontWeight.w600, fontSize: 12))),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    // Los detalles de red cambian según transporte; cada SIM se expande por separado.
    final current = snapshot;
    final usingMobile = current?.connectionType == 'Datos móviles';
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const Text('Supervisión del dispositivo',
            style: TextStyle(fontSize: 18, fontWeight: FontWeight.w800)),
        const SizedBox(height: 10),
        _resourceCard(
          title: 'Sistema',
          icon: Icons.memory_rounded,
          children: [
            _detail('RAM total', _formatGb(current?.ramTotalMb)),
            _detail('RAM usada', _formatGb(current?.ramUsedMb)),
            _detail('RAM libre', _formatGb(current?.ramAvailableMb)),
            _detail('Almacenamiento total',
                _formatGb(current?.almacenamientoTotalMb)),
            _detail('Almacenamiento usado',
                _formatGb(current?.almacenamientoUsadoMb)),
            _detail('Almacenamiento libre',
                _formatGb(current?.almacenamientoDisponibleMb)),
          ],
          expandable: true,
        ),
        const SizedBox(height: 10),
        Card(
          margin: EdgeInsets.zero,
          elevation: 0,
          color: Colors.white,
          child: ExpansionTile(
            leading: Icon(
                usingMobile
                    ? Icons.signal_cellular_alt_rounded
                    : Icons.wifi_rounded,
                color: const Color(0xFF2563EB)),
            title: Text(current?.connectionType ?? 'Sin datos',
                style: const TextStyle(fontWeight: FontWeight.w800)),
            subtitle: Text(usingMobile
                ? 'Datos móviles'
                : current?.connectionType == 'Wi‑Fi'
                    ? 'Wi-Fi en uso'
                    : 'Wi-Fi no está en uso'),
            childrenPadding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
            children: usingMobile
                ? [
                    _detail('Consumo hoy', _formatMb(current?.mobileDataDayMb)),
                    _detail('Límite', _formatGb(current?.mobileDataLimitMb)),
                    _detail('Tecnología',
                        current?.networkTechnology ?? 'No disponible'),
                    _detail(
                        'Operador', current?.carrierName ?? 'No disponible'),
                    _detail('Roaming',
                        current?.roaming == true ? 'Activo' : 'Inactivo'),
                  ]
                : [
                    _detail(
                        'Estado',
                        current?.connectionType == 'Wi‑Fi'
                            ? 'Wi-Fi en uso'
                            : 'Wi-Fi no está en uso'),
                  ],
          ),
        ),
        const SizedBox(height: 14),
        const Text('Estado de SIM',
            style: TextStyle(fontSize: 16, fontWeight: FontWeight.w800)),
        const SizedBox(height: 8),
        if (current == null || current.sims.isEmpty)
          const Text('No se detectaron SIM o faltan permisos.')
        else
          ...current.sims.asMap().entries.map((entry) {
            final index = entry.key;
            final sim = entry.value;
            return Card(
              margin: const EdgeInsets.only(bottom: 8),
              elevation: 0,
              color: Colors.white,
              child: ExpansionTile(
                leading: Icon(sim['activa'] == true
                    ? Icons.sim_card_rounded
                    : Icons.sim_card_alert_rounded),
                title: Text(_value(sim, 'operador'),
                    style: const TextStyle(fontWeight: FontWeight.w700)),
                subtitle: Text(
                    'SIM ${index + 1} · ${sim['esim'] == true ? 'eSIM' : 'Física'}'),
                childrenPadding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
                children: [
                  _detail(
                      'Estado', sim['activa'] == true ? 'Activa' : 'Inactiva'),
                  _detail('Tipo hardware',
                      sim['esim'] == true ? 'eSIM / digital' : 'SIM física'),
                  _detail('Operador', _value(sim, 'operador')),
                  _detail('País', _value(sim, 'pais')),
                  _detail('MCC / MNC',
                      '${_value(sim, 'mcc')} / ${_value(sim, 'mnc')}'),
                  _detail('Carrier ID', _value(sim, 'carrier_id')),
                  _detail('Número celular', _value(sim, 'numero')),
                  _detail('ICCID', _value(sim, 'iccid')),
                  _detail('ID SIM', _value(sim, 'subscription_id')),
                  _detail(
                      'Ranura',
                      sim['slot'] is num
                          ? 'Ranura ${(sim['slot'] as num).toInt() + 1}'
                          : _value(sim, 'slot')),
                  _detail('Tecnología',
                      current.networkTechnology ?? 'No disponible'),
                  _detail('Roaming', current.roaming ? 'Activo' : 'Inactivo'),
                ],
              ),
            );
          }),
      ],
    );
  }

  /// Renderiza los recursos como tarjeta expandible o como bloque compacto.
  Widget _resourceCard(
      {required String title,
      required IconData icon,
      required List<Widget> children,
      bool expandable = false}) {
    // Permite reutilizar la tarjeta del sistema tanto expandible como compacta.
    if (expandable) {
      return Card(
        margin: EdgeInsets.zero,
        elevation: 0,
        color: Colors.white,
        child: ExpansionTile(
          leading: Icon(icon, color: const Color(0xFF8B5CF6)),
          title:
              Text(title, style: const TextStyle(fontWeight: FontWeight.w800)),
          childrenPadding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
          children: children,
        ),
      );
    }
    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(18),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(icon, color: const Color(0xFF8B5CF6)),
              const SizedBox(width: 10),
              Text(title, style: const TextStyle(fontWeight: FontWeight.w800)),
            ],
          ),
          const SizedBox(height: 12),
          ...children,
        ],
      ),
    );
  }
}

/// Tarjeta reutilizable con identidad del equipo, valor principal e información auxiliar.
class DeviceSummaryCard extends StatelessWidget {
  final String title;
  final String value;
  final String subtitle;
  final IconData icon;
  final Color color;

  const DeviceSummaryCard({
    super.key,
    required this.title,
    required this.value,
    required this.subtitle,
    required this.icon,
    required this.color,
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(22),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withOpacity(0.04),
            blurRadius: 12,
            offset: const Offset(0, 8),
          ),
        ],
      ),
      child: Row(
        children: [
          Container(
            width: 52,
            height: 52,
            decoration: BoxDecoration(
              color: color.withOpacity(0.14),
              borderRadius: BorderRadius.circular(16),
            ),
            child: Icon(icon, color: color),
          ),
          const SizedBox(width: 14),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  title,
                  style: const TextStyle(
                      fontWeight: FontWeight.w700, fontSize: 18),
                ),
                const SizedBox(height: 4),
                Text(value,
                    style: const TextStyle(fontWeight: FontWeight.w800)),
                const SizedBox(height: 2),
                Text(
                  subtitle,
                  style:
                      const TextStyle(fontSize: 12, color: Color(0xFF64748B)),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
