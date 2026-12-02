"""Vistas para consultar y actualizar mediciones de memoria RAM."""

from rest_framework import generics

from usuarios.permissions import RolePermission
from usuarios.location_access import AreaScopedQuerysetMixin

from .models import RegistroRam
from .serializers import RegistroRamSerializer


class RegistroRamListAPIView(AreaScopedQuerysetMixin, generics.ListCreateAPIView):
    queryset = RegistroRam.objects.select_related('dispositivo').all().order_by('-fecha_hora')
    serializer_class = RegistroRamSerializer
    permission_classes = [RolePermission]
    area_lookup = 'dispositivo__area_id'


class RegistroRamDetailAPIView(AreaScopedQuerysetMixin, generics.RetrieveUpdateDestroyAPIView):
    queryset = RegistroRam.objects.all()
    serializer_class = RegistroRamSerializer
    permission_classes = [RolePermission]
    area_lookup = 'dispositivo__area_id'
