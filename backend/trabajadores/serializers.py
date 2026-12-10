"""Validación y representación de trabajadores."""

from rest_framework import serializers

from areas.models import Area
from areas.serializers import AreaSerializer
from usuarios.location_access import (
    LocationScopedSerializerMixin,
    allowed_area_ids,
    has_scoped_location_profile,
    is_location_admin,
)
from .models import Trabajador


class TrabajadorSerializer(LocationScopedSerializerMixin, serializers.ModelSerializer):
    area = AreaSerializer(read_only=True)
    area_id = serializers.PrimaryKeyRelatedField(
        source='area',
        queryset=Area.objects.all(),
        write_only=True,
        required=False,
        allow_null=True,
    )

    class Meta:
        model = Trabajador
        fields = [
            'id', 'numero_empleado', 'nombre', 'apellido_paterno', 'apellido_materno',
            'area', 'area_id', 'activo', 'created_at', 'updated_at'
        ]
        read_only_fields = ['created_at', 'updated_at']

    def get_fields(self):
        fields = super().get_fields()
        request = self.context.get('request')
        if request and (
            not is_location_admin(request.user)
            or has_scoped_location_profile(request.user)
        ):
            area_ids = allowed_area_ids(request.user)
            if area_ids is not None:
                fields['area_id'].queryset = Area.objects.filter(pk__in=area_ids)
        return fields

    def validate(self, attrs):
        if attrs.get('area') is None:
            request = self.context.get('request')
            if request and not is_location_admin(request.user):
                raise serializers.ValidationError({
                    'area_id': 'Selecciona un departamento dentro de tu ubicación autorizada.'
                })
            area, _ = Area.objects.get_or_create(
                nombre='General',
                subproceso=None,
                defaults={'descripcion': 'Área por defecto del sistema', 'activo': True},
            )
            attrs['area'] = area
        return attrs
