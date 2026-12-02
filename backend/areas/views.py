"""API de consulta y administración de catálogos y zonas operativas."""

from rest_framework import generics
from rest_framework.exceptions import ValidationError

from dispositivos.models import Dispositivo
from usuarios.location_access import filter_by_area, filter_location_catalog

from .models import Area, Proceso, Subproceso
from .serializers import AreaSerializer, DispositivoZonaSerializer, ProcesoSerializer, SubprocesoSerializer
from usuarios.permissions import LocationAdminWritePermission


class ProcesoListCreateAPIView(generics.ListCreateAPIView):
    queryset = Proceso.objects.all().order_by('nombre')
    serializer_class = ProcesoSerializer
    permission_classes = [LocationAdminWritePermission]

    def get_queryset(self):
        return filter_location_catalog(super().get_queryset(), self.request.user, 'division')


class ProcesoDetailAPIView(generics.RetrieveUpdateDestroyAPIView):
    queryset = Proceso.objects.all()
    serializer_class = ProcesoSerializer
    permission_classes = [LocationAdminWritePermission]

    def get_queryset(self):
        return filter_location_catalog(super().get_queryset(), self.request.user, 'division')

    def perform_destroy(self, instance):
        if instance.divisiones.exists() or instance.zonas.exists():
            raise ValidationError('Primero elimina las zonas y relaciones de esta división.')
        if instance.usuarios_con_acceso.exists():
            raise ValidationError('No se puede eliminar: hay usuarios con acceso asignado a esta división.')
        instance.delete()


class SubprocesoListCreateAPIView(generics.ListCreateAPIView):
    queryset = Subproceso.objects.select_related('proceso').all().order_by('nombre')
    serializer_class = SubprocesoSerializer
    permission_classes = [LocationAdminWritePermission]

    def get_queryset(self):
        return filter_location_catalog(super().get_queryset(), self.request.user, 'zona')


class SubprocesoDetailAPIView(generics.RetrieveUpdateDestroyAPIView):
    queryset = Subproceso.objects.select_related('proceso').all()
    serializer_class = SubprocesoSerializer
    permission_classes = [LocationAdminWritePermission]

    def get_queryset(self):
        return filter_location_catalog(super().get_queryset(), self.request.user, 'zona')

    def perform_destroy(self, instance):
        if instance.zonas.exists():
            raise ValidationError('Primero elimina los departamentos de esta zona.')
        if instance.usuarios_con_acceso.exists():
            raise ValidationError('No se puede eliminar: hay usuarios con acceso asignado a esta zona.')
        instance.delete()


class AreaListAPIView(generics.ListCreateAPIView):
    queryset = Area.objects.select_related('subproceso', 'subproceso__proceso').all().order_by('nombre')
    serializer_class = AreaSerializer
    permission_classes = [LocationAdminWritePermission]

    def get_queryset(self):
        return filter_location_catalog(super().get_queryset(), self.request.user, 'departamento')


class AreaDetailAPIView(generics.RetrieveUpdateDestroyAPIView):
    queryset = Area.objects.select_related('subproceso', 'subproceso__proceso').all()
    serializer_class = AreaSerializer
    permission_classes = [LocationAdminWritePermission]

    def get_queryset(self):
        return filter_location_catalog(super().get_queryset(), self.request.user, 'departamento')

    def perform_destroy(self, instance):
        if (
            instance.dispositivos.exists()
            or instance.trabajadores.exists()
            or instance.procesos_zona.exists()
            or instance.usuarios_con_acceso.exists()
        ):
            raise ValidationError(
                'No se puede eliminar: primero quita las terminales, trabajadores, relaciones y usuarios asignados a este departamento.'
            )
        instance.delete()


class ZonaDispositivoListAPIView(generics.ListAPIView):
    queryset = Dispositivo.objects.select_related('area', 'area__subproceso', 'area__subproceso__proceso').all().order_by('id')
    serializer_class = DispositivoZonaSerializer
    permission_classes = [LocationAdminWritePermission]

    def get_queryset(self):
        return filter_by_area(super().get_queryset(), self.request.user)


class ZonaDispositivoDetailAPIView(generics.RetrieveUpdateAPIView):
    queryset = Dispositivo.objects.select_related('area', 'area__subproceso', 'area__subproceso__proceso').all()
    serializer_class = DispositivoZonaSerializer
    permission_classes = [LocationAdminWritePermission]

    def get_queryset(self):
        return filter_by_area(super().get_queryset(), self.request.user)
