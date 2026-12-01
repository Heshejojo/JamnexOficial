import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'models/device_snapshot.dart';
import 'services/api_service.dart';
import 'services/device_service.dart';
import 'providers/sync_provider.dart';
import 'widgets/edit_identity_dialog.dart';

/// Arranca la interfaz Flutter del agente Jamnex.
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

  @override
  State<DeviceAgentHome> createState() => _DeviceAgentHomeState();
}

class _DeviceAgentHomeState extends State<DeviceAgentHome> {
  // Estos servicios separan la captura, la comunicación HTTP y la cola offline.
  final DeviceService _deviceService = DeviceService();
  final ApiService _apiService = ApiService();
  final SyncProvider _syncProvider = SyncProvider();
  static const MethodChannel _simChannel = MethodChannel('agente_cfe/sim');
  bool _isLoading = false;
  bool _isCheckingUpdate = false;
  String _status = 'Pendiente';
  String _lastSync = 'Nunca';
  String? _identitySyncError;
  DeviceSnapshot? _snapshot;
  String? _serialOverride;
  String? _downloadedUpdatePath;
  Map<String, dynamic>? _availableUpdate;
  final Map<String, Map<String, dynamic>> _iccidOverrides = {};

  @override
  void initState() {
    super.initState();
    _initialize();
  }

  /// Restaura credenciales y cola, configura WorkManager y realiza una captura.
  Future<void> _initialize() async {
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
    await _checkForAppUpdate();
  }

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
      final deviceUuid = snapshot.deviceId ??
          'flutter-${DateTime.now().millisecondsSinceEpoch}';
      snapshot = _applyIdentityOverrides(snapshot, deviceUuid);
      if (mounted) {
        setState(() {
          _snapshot = snapshot;
        });
      }

      // La API recibe registro, estado, red, SIMs y consumo como eventos separados.
      final devicePayload = snapshot.toBackendPayload()
        ..['device_uuid'] = deviceUuid;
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
      // Solo se envían correcciones manuales de SIM que siguen presentes en el equipo.
      final currentSimIds =
          snapshot.sims.map((sim) => _simUuid(deviceUuid, sim)).toSet();
      final identitySims = _iccidOverrides.entries
          .where((entry) => currentSimIds.contains(entry.key))
          .map((entry) {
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

  Future<void> _checkForAppUpdate() async {
    if (_isCheckingUpdate || !mounted) return;
    setState(() {
      _isCheckingUpdate = true;
    });
    try {
      final currentVersionCode = await _apiService.getInstalledVersionCode();
      final release = await _apiService.checkForAppUpdate(currentVersionCode);
      if (release == null) return;

      final apkPath = await _apiService.downloadAppUpdate(release);
      if (!mounted) return;
      setState(() {
        _availableUpdate = release;
        _downloadedUpdatePath = apkPath;
      });
      await _showAppUpdateDialog();
    } on ApiException catch (error) {
      debugPrint('No se pudo consultar o descargar la actualización: $error');
      _showUpdateError(
        'No se pudo descargar la actualización. Revisa la conexión e inténtalo de nuevo.',
      );
    } on PlatformException catch (error) {
      debugPrint('Error nativo al comprobar la actualización: $error');
      _showUpdateError(
        'No se pudo comprobar la actualización en este momento.',
      );
    } on MissingPluginException catch (error) {
      debugPrint(
          'El canal Android de actualizaciones no está disponible: $error');
    } on FormatException catch (error) {
      debugPrint('Respuesta inválida al comprobar la actualización: $error');
      _showUpdateError(
          'El servidor devolvió datos de actualización inválidos.');
    } finally {
      if (mounted) {
        setState(() {
          _isCheckingUpdate = false;
        });
      }
    }
  }

  Future<void> _showAppUpdateDialog() async {
    final update = _availableUpdate;
    if (update == null || !mounted) return;
    final shouldInstall = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text('Jamnex ${update['version_name']} está lista'),
        content: Text(
          update['release_notes'] is String &&
                  (update['release_notes'] as String).trim().isNotEmpty
              ? 'La actualización se descargó correctamente.\n\n${update['release_notes']}'
              : 'La actualización se descargó correctamente y está lista para instalar.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Después'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Actualizar ahora'),
          ),
        ],
      ),
    );
    if (shouldInstall == true) await _installDownloadedUpdate();
  }

  Future<void> _installDownloadedUpdate() async {
    final apkPath = _downloadedUpdatePath;
    if (apkPath == null) return;
    try {
      final installerOpened = await _apiService.installDownloadedApk(apkPath);
      if (!installerOpened && mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text(
              'Permite a Jamnex instalar aplicaciones desde esta fuente y vuelve a tocar Actualizar ahora.',
            ),
          ),
        );
      }
    } on PlatformException catch (error) {
      debugPrint('No se pudo abrir el instalador Android: $error');
      _showUpdateError('Android no pudo abrir el instalador de la APK.');
    } on MissingPluginException catch (error) {
      debugPrint('El canal Android de instalación no está disponible: $error');
      _showUpdateError(
          'No está disponible la instalación de APK en este equipo.');
    } on ApiException catch (error) {
      debugPrint('Error preparando la instalación Android: $error');
      _showUpdateError('No fue posible preparar la instalación.');
    }
  }

  void _showUpdateError(String message) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(message)),
    );
  }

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
    return snapshot.copyWith(serial: _serialOverride, sims: sims);
  }

  String _simUuid(String deviceUuid, Map<String, dynamic> sim) {
    // La suscripción es el identificador preferido; la ranura es el respaldo estable.
    final subscriptionId = sim['subscription_id']?.toString().trim();
    if (subscriptionId != null && subscriptionId.isNotEmpty) {
      return subscriptionId;
    }
    return 'sim-$deviceUuid-${sim['slot'] ?? 0}';
  }

  Future<void> _editIdentity() async {
    final snapshot = _snapshot;
    if (snapshot == null) return;

    // Prepara etiquetas y valores iniciales para cada ICCID editable en el diálogo.
    final deviceUuid =
        snapshot.deviceId ?? 'flutter-${DateTime.now().millisecondsSinceEpoch}';
    final simTargets = <String, Map<String, dynamic>>{};
    final initialIccids = <String, String>{};
    for (var index = 0; index < snapshot.sims.length; index++) {
      final sim = snapshot.sims[index];
      final simUuid = _simUuid(deviceUuid, sim);
      simTargets[simUuid] = {
        'sim_uuid': simUuid,
        if (sim['slot'] is num) 'slot': (sim['slot'] as num).toInt(),
        'label': 'ICCID · SIM ${index + 1}',
      };
      initialIccids[simUuid] = sim['iccid']?.toString() ?? '';
    }

    final updates = await showDialog<Map<String, dynamic>>(
      context: context,
      builder: (_) => EditIdentityDialog(
        serial: snapshot.serial ?? '',
        simTargets: simTargets,
        initialIccids: initialIccids,
      ),
    );
    if (updates == null || !mounted) return;

    final serial = updates['serial'] as String;
    final sims = List<Map<String, dynamic>>.from(updates['sims'] as List);
    final updatedSerial = serial.isNotEmpty ? serial : _serialOverride;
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
    _iccidOverrides
      ..clear()
      ..addAll(updatedIccidOverrides);
    await _collectAndSend();
  }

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

  Future<void> _requestDevicePermissions() async {
    // Android controla los permisos de telefonía y el acceso especial a estadísticas.
    try {
      await _simChannel.invokeMethod<void>('requestPermissions');
    } on PlatformException catch (error) {
      debugPrint('No se pudieron solicitar permisos del dispositivo: $error');
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('No fue posible abrir la solicitud de permisos.'),
          ),
        );
      }
    } on MissingPluginException catch (error) {
      debugPrint('El canal Android de permisos no está disponible: $error');
    }
  }

  String _networkType(String? connectionType) {
    // Convierte las etiquetas de presentación al vocabulario que espera la API.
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
              if (_downloadedUpdatePath != null) ...[
                Card(
                  color: const Color(0xFFEFF6FF),
                  child: ListTile(
                    leading: const Icon(
                      Icons.system_update_alt_rounded,
                      color: Color(0xFF1D4ED8),
                    ),
                    title: Text(
                      'Jamnex ${_availableUpdate?['version_name']} está lista',
                      style: const TextStyle(fontWeight: FontWeight.w800),
                    ),
                    subtitle: const Text(
                      'La APK se descargó y verificó. Android pedirá confirmar la instalación.',
                    ),
                    trailing: IconButton(
                      tooltip: 'Actualizar ahora',
                      onPressed: _installDownloadedUpdate,
                      icon: const Icon(Icons.download_done_rounded),
                    ),
                  ),
                ),
                const SizedBox(height: 12),
              ],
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
                  icon: const Icon(Icons.edit_outlined),
                  label: const Text('Editar serie e ICCID'),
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
                    onPressed: _requestDevicePermissions,
                    icon: const Icon(Icons.security_rounded),
                    label: const Text('Solicitar permisos de SIM'),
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
                    const SizedBox(height: 8),
                    SizedBox(
                      width: double.infinity,
                      child: OutlinedButton.icon(
                        onPressed:
                            _isCheckingUpdate ? null : _checkForAppUpdate,
                        icon: _isCheckingUpdate
                            ? const SizedBox(
                                width: 18,
                                height: 18,
                                child:
                                    CircularProgressIndicator(strokeWidth: 2),
                              )
                            : const Icon(Icons.system_update_alt_rounded),
                        label: Text(_isCheckingUpdate
                            ? 'Buscando actualización...'
                            : 'Buscar actualización'),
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

  /// Presenta una etiqueta y su valor con el mismo diseño en todas las secciones.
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
