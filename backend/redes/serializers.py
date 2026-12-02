"""Validación y representación de estados de conectividad."""

from rest_framework import serializers

from usuarios.location_access import LocationScopedSerializerMixin
from .models import RegistroRed


class RegistroRedSerializer(LocationScopedSerializerMixin, serializers.ModelSerializer):
    class Meta:
        model = RegistroRed
        fields = ['id', 'dispositivo', 'sim', 'tipo_conexion', 'fecha_hora']
