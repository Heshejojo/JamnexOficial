"""Vistas de consulta del historial de conectividad de red."""

from rest_framework import generics, permissions

from .models import RegistroRed
from .serializers import RegistroRedSerializer
from usuarios.permissions import RolePermission
from usuarios.location_access import AreaScopedQuerysetMixin


class RegistroRedListAPIView(AreaScopedQuerysetMixin, generics.ListAPIView):
    queryset = RegistroRed.objects.select_related('dispositivo', 'sim', 'operador').all()
    serializer_class = RegistroRedSerializer
    permission_classes = [RolePermission]
    area_lookup = 'dispositivo__area_id'


class RegistroRedDetailAPIView(AreaScopedQuerysetMixin, generics.RetrieveAPIView):
    queryset = RegistroRed.objects.select_related('dispositivo', 'sim', 'operador').all()
    serializer_class = RegistroRedSerializer
    permission_classes = [RolePermission]
    area_lookup = 'dispositivo__area_id'
