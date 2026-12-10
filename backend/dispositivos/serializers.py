"""Validación de metadatos, estado y sincronizaciones de dispositivos."""

from rest_framework import serializers

from usuarios.location_access import (
    LocationScopedSerializerMixin,
    get_location_assignments,
    is_location_admin,
)
from .models import AsignacionDispositivo, Dispositivo


class DispositivoSerializer(serializers.ModelSerializer):
    en_linea = serializers.BooleanField(source='esta_activo', read_only=True)
    sims_distintas_30d = serializers.IntegerField(read_only=True, default=0)
    zona_nombre = serializers.CharField(source='area.nombre', read_only=True, allow_null=True)
    division_nombre = serializers.CharField(source='area.subproceso.nombre', read_only=True, allow_null=True)
    distribucion_nombre = serializers.CharField(source='area.subproceso.proceso.nombre', read_only=True, allow_null=True)

    class Meta:
        model = Dispositivo
        fields = [
            'id', 'device_uuid', 'fabricante', 'modelo', 'version_android', 'android_sdk',
            'serial', 'imei_1', 'imei_2', 'ram_total', 'almacenamiento_total',
            'activo', 'en_linea', 'ultimo_contacto', 'sim_count_reported',
            'sims_reported_at', 'sims_distintas_30d', 'zona_nombre',
            'division_nombre', 'distribucion_nombre', 'created_at', 'updated_at'
        ]
        read_only_fields = [
            'sim_count_reported', 'sims_reported_at', 'created_at', 'updated_at',
        ]

    def to_representation(self, instance):
        data = super().to_representation(instance)
        request = self.context.get('request')
        if request and not is_location_admin(request.user):
            assignments = get_location_assignments(request.user)
            data['zona_nombre'] = None
            data['division_nombre'] = None
            data['distribucion_nombre'] = None
            area = instance.area
            if area:
                department_ids = {location.pk for location in assignments['departamento']}
                zone_ids = {location.pk for location in assignments['zona']}
                division_ids = {location.pk for location in assignments['division']}
                if area.pk in department_ids:
                    data['zona_nombre'] = area.nombre
                elif area.subproceso_id in zone_ids:
                    data['division_nombre'] = area.subproceso.nombre
                elif area.subproceso_id and area.subproceso.proceso_id in division_ids:
                    data['distribucion_nombre'] = area.subproceso.proceso.nombre
        return data


class DispositivoEditSerializer(serializers.ModelSerializer):
    class Meta:
        model = Dispositivo
        fields = ['serial', 'imei_1']


class DeviceRegisterSerializer(serializers.Serializer):
    device_uuid = serializers.CharField(max_length=255)
    fabricante = serializers.CharField(max_length=120, allow_blank=True, required=False)
    modelo = serializers.CharField(max_length=120, allow_blank=True, required=False)
    version_android = serializers.CharField(max_length=50, allow_blank=True, required=False)
    imei_1 = serializers.CharField(max_length=255, allow_blank=True, required=False, allow_null=True)
    imei_2 = serializers.CharField(max_length=255, allow_blank=True, required=False, allow_null=True)
    serial = serializers.CharField(max_length=255, allow_blank=True, required=False, allow_null=True)
    android_sdk = serializers.IntegerField(min_value=1, required=False, allow_null=True)
    ram_total = serializers.IntegerField(min_value=0, required=False, allow_null=True)
    almacenamiento_total = serializers.IntegerField(min_value=0, required=False, allow_null=True)
    ram_usada = serializers.IntegerField(min_value=0, required=False, allow_null=True)
    ram_disponible = serializers.IntegerField(min_value=0, required=False, allow_null=True)
    almacenamiento_usado = serializers.IntegerField(min_value=0, required=False, allow_null=True)
    almacenamiento_disponible = serializers.IntegerField(min_value=0, required=False, allow_null=True)
    battery_temperature = serializers.FloatField(required=False, allow_null=True)


class DeviceStatusSerializer(serializers.Serializer):
    device_uuid = serializers.CharField(max_length=255)
    activo = serializers.BooleanField(required=False)
    battery_percent = serializers.IntegerField(min_value=0, max_value=100, required=False, allow_null=True)
    battery_status = serializers.CharField(max_length=30, required=False, allow_blank=True)
    connected = serializers.BooleanField(required=False)
    ram_total = serializers.IntegerField(min_value=0, required=False, allow_null=True)
    almacenamiento_total = serializers.IntegerField(min_value=0, required=False, allow_null=True)
    ram_usada = serializers.IntegerField(min_value=0, required=False, allow_null=True)
    ram_disponible = serializers.IntegerField(min_value=0, required=False, allow_null=True)
    almacenamiento_usado = serializers.IntegerField(min_value=0, required=False, allow_null=True)
    almacenamiento_disponible = serializers.IntegerField(min_value=0, required=False, allow_null=True)
    battery_temperature = serializers.FloatField(required=False, allow_null=True)
    timestamp = serializers.DateTimeField(required=False)


class DeviceConsumptionSerializer(serializers.Serializer):
    consumo_datos_movil = serializers.FloatField(min_value=0, default=0)
    consumo_total = serializers.FloatField(min_value=0, required=False)
    periodo = serializers.ChoiceField(choices=['diario', 'semanal', 'mensual', 'personalizado'], default='diario')
    fecha = serializers.DateTimeField(required=False)
    sim = serializers.IntegerField(required=False, allow_null=True)
    sim_slot = serializers.IntegerField(required=False, allow_null=True)


class DeviceNetworkSerializer(serializers.Serializer):
    tipo_conexion = serializers.ChoiceField(choices=['WIFI', 'DATOS_MOVILES', 'SIN_CONEXION'])


class DeviceSimSerializer(serializers.Serializer):
    sim_uuid = serializers.CharField(max_length=255)
    iccid = serializers.CharField(max_length=255, required=False, allow_blank=True, allow_null=True)
    slot = serializers.IntegerField(min_value=-1, required=False, allow_null=True)
    operador_nombre = serializers.CharField(max_length=120, required=False, allow_blank=True, allow_null=True)
    pais = serializers.CharField(max_length=100, required=False, allow_blank=True, allow_null=True)
    mcc = serializers.CharField(max_length=10, required=False, allow_blank=True, allow_null=True)
    mnc = serializers.CharField(max_length=10, required=False, allow_blank=True, allow_null=True)
    numero_telefonico = serializers.CharField(max_length=50, required=False, allow_blank=True, allow_null=True)
    carrier_id = serializers.IntegerField(required=False, allow_null=True)
    esim = serializers.BooleanField(required=False, allow_null=True)
    tecnologia = serializers.CharField(max_length=30, required=False, allow_blank=True, allow_null=True)
    roaming = serializers.BooleanField(required=False, allow_null=True)


class DeviceIdentitySimSerializer(serializers.Serializer):
    """Valida la identidad de SIM requerida para asociar un ICCID al dispositivo."""

    sim_uuid = serializers.CharField(max_length=255, required=False)
    slot = serializers.IntegerField(min_value=0, required=False)
    iccid = serializers.CharField(max_length=255, allow_blank=False)

    def validate(self, attrs):
        if not attrs.get('sim_uuid') and 'slot' not in attrs:
            raise serializers.ValidationError('Se requiere sim_uuid o slot.')
        return attrs


class DeviceIdentitySerializer(serializers.Serializer):
    """Acepta una identidad de equipo, SIM o ambas para la actualización."""

    serial = serializers.CharField(max_length=255, required=False, allow_blank=False)
    imei_1 = serializers.CharField(max_length=255, required=False, allow_blank=False)
    imei_2 = serializers.CharField(max_length=255, required=False, allow_blank=False)
    sims = DeviceIdentitySimSerializer(many=True, required=False, allow_empty=False)

    def validate(self, attrs):
        if not any(attrs.get(field) for field in ('serial', 'imei_1', 'imei_2', 'sims')):
            raise serializers.ValidationError('Indica un identificador del equipo o una SIM.')
        return attrs


class DeviceSimStatusSerializer(serializers.Serializer):
    """Valida la cantidad y las ranuras SIM presentes en un reporte del equipo."""

    sim_count = serializers.IntegerField(min_value=0, max_value=10)
    sim_slots = serializers.ListField(
        child=serializers.IntegerField(min_value=0, max_value=10),
        required=False,
        allow_empty=True,
    )


class AsignacionDispositivoSerializer(LocationScopedSerializerMixin, serializers.ModelSerializer):
    class Meta:
        model = AsignacionDispositivo
        fields = ['id', 'dispositivo', 'trabajador', 'fecha_asignacion', 'fecha_finalizacion', 'activo']
