/// Modelo ligero de estado del dispositivo para serializaciones auxiliares.
class DeviceStatus {
  // Identificadores y versión del dispositivo.
  final String? deviceId;
  final String? model;
  final String? androidVersion;
  // Estado observado al momento del reporte.
  final int? batteryLevel;
  final bool? connected;
  // Fecha/hora del reporte en el formato que proporciona el llamador.
  final String? timestamp;

  DeviceStatus({
    this.deviceId,
    this.model,
    this.androidVersion,
    this.batteryLevel,
    this.connected,
    this.timestamp,
  });

  /// Convierte el modelo al contrato JSON usado por servicios compatibles.
  Map<String, dynamic> toJson() => {
        'device_id': deviceId,
        'model': model,
        'android_version': androidVersion,
        'battery_level': batteryLevel,
        'connected': connected,
        'timestamp': timestamp,
      };
}
