"""Serializador de mediciones de batería."""

from rest_framework import serializers

from usuarios.location_access import LocationScopedSerializerMixin
from .models import RegistroBateria


class RegistroBateriaSerializer(LocationScopedSerializerMixin, serializers.ModelSerializer):
    class Meta:
        model = RegistroBateria
        fields = ['id', 'dispositivo', 'porcentaje', 'estado', 'temperatura', 'fecha_hora']
        read_only_fields = ['fecha_hora']
