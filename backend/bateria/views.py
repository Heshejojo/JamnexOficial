"""Vistas de lectura para las mediciones de batería."""

from rest_framework import generics

from usuarios.permissions import RolePermission
from usuarios.location_access import AreaScopedQuerysetMixin

from .models import RegistroBateria
from .serializers import RegistroBateriaSerializer


class RegistroBateriaListAPIView(AreaScopedQuerysetMixin, generics.ListCreateAPIView):
    queryset = RegistroBateria.objects.select_related('dispositivo').all().order_by('-fecha_hora')
    serializer_class = RegistroBateriaSerializer
    permission_classes = [RolePermission]
    area_lookup = 'dispositivo__area_id'


class RegistroBateriaDetailAPIView(AreaScopedQuerysetMixin, generics.RetrieveUpdateDestroyAPIView):
    queryset = RegistroBateria.objects.all()
    serializer_class = RegistroBateriaSerializer
    permission_classes = [RolePermission]
    area_lookup = 'dispositivo__area_id'
