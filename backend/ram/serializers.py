"""Serializador de mediciones de memoria RAM."""

from rest_framework import serializers

from usuarios.location_access import LocationScopedSerializerMixin
from .models import RegistroRam


class RegistroRamSerializer(LocationScopedSerializerMixin, serializers.ModelSerializer):
    class Meta:
        model = RegistroRam
        fields = ['id', 'dispositivo', 'ram_total', 'ram_usada', 'ram_disponible', 'porcentaje', 'fecha_hora']
        read_only_fields = ['fecha_hora']
