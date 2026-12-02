"""Vistas de consulta de consumos protegidas por permisos de módulo."""

from rest_framework import generics, permissions

from .models import Consumo
from .serializers import ConsumoSerializer
from usuarios.permissions import RolePermission
from usuarios.location_access import AreaScopedQuerysetMixin


class ConsumoListAPIView(AreaScopedQuerysetMixin, generics.ListAPIView):
    queryset = Consumo.objects.select_related('dispositivo', 'sim').all()
    serializer_class = ConsumoSerializer
    permission_classes = [RolePermission]
    area_lookup = 'dispositivo__area_id'


class ConsumoDetailAPIView(AreaScopedQuerysetMixin, generics.RetrieveAPIView):
    queryset = Consumo.objects.select_related('dispositivo', 'sim').all()
    serializer_class = ConsumoSerializer
    permission_classes = [RolePermission]
    area_lookup = 'dispositivo__area_id'
