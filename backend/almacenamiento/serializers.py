"""Serializadores de mediciones de almacenamiento."""

from rest_framework import serializers

from usuarios.location_access import LocationScopedSerializerMixin
from .models import RegistroAlmacenamiento


class RegistroAlmacenamientoSerializer(LocationScopedSerializerMixin, serializers.ModelSerializer):
    class Meta:
        model = RegistroAlmacenamiento
        fields = ['id', 'dispositivo', 'almacenamiento_total', 'usado', 'disponible', 'porcentaje', 'fecha_hora']
        read_only_fields = ['fecha_hora']
