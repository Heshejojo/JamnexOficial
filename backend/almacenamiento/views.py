"""Vistas de lectura para el historial de almacenamiento."""

from rest_framework import generics

from usuarios.permissions import RolePermission
from usuarios.location_access import AreaScopedQuerysetMixin

from .models import RegistroAlmacenamiento
from .serializers import RegistroAlmacenamientoSerializer


class RegistroAlmacenamientoListAPIView(AreaScopedQuerysetMixin, generics.ListCreateAPIView):
    queryset = RegistroAlmacenamiento.objects.select_related('dispositivo').all().order_by('-fecha_hora')
    serializer_class = RegistroAlmacenamientoSerializer
    permission_classes = [RolePermission]
    area_lookup = 'dispositivo__area_id'


class RegistroAlmacenamientoDetailAPIView(AreaScopedQuerysetMixin, generics.RetrieveUpdateDestroyAPIView):
    queryset = RegistroAlmacenamiento.objects.all()
    serializer_class = RegistroAlmacenamientoSerializer
    permission_classes = [RolePermission]
    area_lookup = 'dispositivo__area_id'
