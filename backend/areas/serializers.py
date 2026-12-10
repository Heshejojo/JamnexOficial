"""Validación y representación de procesos, áreas y zonas."""

from django.db.models import Q

from rest_framework import serializers

from dispositivos.models import Dispositivo
from usuarios.location_access import (
    LocationScopedSerializerMixin,
    allowed_area_ids,
    get_location_assignments,
    has_scoped_location_profile,
    is_location_admin,
)

from .models import Area, Proceso, Subproceso


class ProcesoSerializer(serializers.ModelSerializer):
    class Meta:
        model = Proceso
        fields = ['id', 'nombre', 'descripcion', 'activo']


class SubprocesoSerializer(LocationScopedSerializerMixin, serializers.ModelSerializer):
    proceso_id = serializers.PrimaryKeyRelatedField(
        source='proceso',
        queryset=Proceso.objects.filter(activo=True),
    )
    proceso_nombre = serializers.CharField(source='proceso.nombre', read_only=True)

    class Meta:
        model = Subproceso
        fields = ['id', 'proceso_id', 'proceso_nombre', 'nombre', 'descripcion', 'activo']

    def to_representation(self, instance):
        data = super().to_representation(instance)
        request = self.context.get('request')
        if request and (
            not is_location_admin(request.user)
            or has_scoped_location_profile(request.user)
        ):
            data['proceso_id'] = None
            data['proceso_nombre'] = None
        return data


class AreaSerializer(LocationScopedSerializerMixin, serializers.ModelSerializer):
    subproceso_id = serializers.PrimaryKeyRelatedField(
        source='subproceso',
        queryset=Subproceso.objects.filter(activo=True, proceso__activo=True),
        required=False,
        allow_null=True,
    )
    subproceso_nombre = serializers.CharField(
        source='subproceso.nombre',
        read_only=True,
        allow_null=True,
    )
    proceso_nombre = serializers.CharField(
        source='subproceso.proceso.nombre',
        read_only=True,
        allow_null=True,
    )

    class Meta:
        model = Area
        fields = [
            'id', 'nombre', 'descripcion', 'activo', 'subproceso_id',
            'subproceso_nombre', 'proceso_nombre',
        ]
        validators = []

    def to_representation(self, instance):
        data = super().to_representation(instance)
        request = self.context.get('request')
        if request and not is_location_admin(request.user):
            data['subproceso_id'] = None
            data['subproceso_nombre'] = None
            data['proceso_nombre'] = None
            department_ids = {
                location.pk
                for location in get_location_assignments(request.user)['departamento']
            }
            if instance.pk not in department_ids:
                data['id'] = None
                data['nombre'] = None
                data['descripcion'] = None
                data['activo'] = None
        return data

    def validate(self, attrs):
        subproceso = attrs.get('subproceso', getattr(self.instance, 'subproceso', None))
        if subproceso is None:
            raise serializers.ValidationError({
                'subproceso_id': 'Selecciona la zona a la que pertenece este departamento.'
            })
        nombre = attrs.get('nombre', getattr(self.instance, 'nombre', None))
        duplicates = Area.objects.filter(subproceso=subproceso, nombre=nombre)
        if self.instance is not None:
            duplicates = duplicates.exclude(pk=self.instance.pk)
        if duplicates.exists():
            raise serializers.ValidationError({
                'nombre': 'Ya existe un departamento con este nombre en la zona seleccionada.'
            })
        return attrs


class DispositivoZonaSerializer(LocationScopedSerializerMixin, serializers.ModelSerializer):
    area_id = serializers.PrimaryKeyRelatedField(
        source='area',
        queryset=Area.objects.filter(activo=True).filter(
            Q(subproceso__isnull=True)
            | Q(subproceso__activo=True, subproceso__proceso__activo=True)
        ),
        required=False,
        allow_null=True,
    )
    zona_nombre = serializers.CharField(source='area.nombre', read_only=True, allow_null=True)
    division_nombre = serializers.CharField(
        source='area.subproceso.nombre',
        read_only=True,
        allow_null=True,
    )
    distribucion_nombre = serializers.CharField(
        source='area.subproceso.proceso.nombre',
        read_only=True,
        allow_null=True,
    )

    class Meta:
        model = Dispositivo
        fields = [
            'id', 'device_uuid', 'fabricante', 'modelo', 'area_id',
            'zona_nombre', 'division_nombre', 'distribucion_nombre',
        ]

    def get_fields(self):
        fields = super().get_fields()
        request = self.context.get('request')
        if request and not is_location_admin(request.user):
            area_ids = allowed_area_ids(request.user)
            if area_ids is not None:
                fields['area_id'].queryset = Area.objects.filter(
                    pk__in=area_ids,
                    activo=True,
                ).filter(
                    Q(subproceso__isnull=True)
                    | Q(subproceso__activo=True, subproceso__proceso__activo=True)
                )
        return fields

    def to_representation(self, instance):
        data = super().to_representation(instance)
        request = self.context.get('request')
        if request and not is_location_admin(request.user):
            data['area_id'] = None
            data['zona_nombre'] = None
            data['division_nombre'] = None
            data['distribucion_nombre'] = None
        return data
