"""Representación de registros de consumo de datos."""

from rest_framework import serializers

from usuarios.location_access import LocationScopedSerializerMixin
from .models import Consumo


class ConsumoSerializer(LocationScopedSerializerMixin, serializers.ModelSerializer):
    class Meta:
        model = Consumo
        fields = ['id', 'dispositivo', 'sim', 'consumo_datos_movil', 'consumo_total', 'fecha', 'periodo', 'fuente']
