"""Modelos de cuenta, roles y permisos configurables por usuario."""

from django.contrib.auth.models import AbstractUser
from django.db import models


def default_permisos():
    """Permisos iniciales para cuentas nuevas, organizados por módulo."""
    return {
        'dashboard': True,
        'dispositivos': True,
        'sims': True,
        'usuarios': True,
        'zonas': True,
    }


class Rol(models.Model):
    nombre = models.CharField(max_length=50, unique=True)
    descripcion = models.TextField(blank=True)
    activo = models.BooleanField(default=True)

    def __str__(self):
        return self.nombre


class Usuario(AbstractUser):
    class TipoAccesoUbicacion(models.TextChoices):
        DIVISION = 'division', 'División'
        ZONA = 'zona', 'Zona'
        DEPARTAMENTO = 'departamento', 'Departamento'

    rol = models.ForeignKey('Rol', on_delete=models.SET_NULL, null=True, blank=True, related_name='usuarios')
    activo = models.BooleanField(default=True)
    permisos = models.JSONField(default=default_permisos)
    tipo_acceso_ubicacion = models.CharField(
        max_length=16,
        choices=TipoAccesoUbicacion.choices,
        blank=True,
        default='',
    )
    division_acceso = models.ForeignKey(
        'areas.Proceso',
        on_delete=models.PROTECT,
        null=True,
        blank=True,
        related_name='usuarios_con_acceso',
    )
    zona_acceso = models.ForeignKey(
        'areas.Subproceso',
        on_delete=models.PROTECT,
        null=True,
        blank=True,
        related_name='usuarios_con_acceso',
    )
    departamento_acceso = models.ForeignKey(
        'areas.Area',
        on_delete=models.PROTECT,
        null=True,
        blank=True,
        related_name='usuarios_con_acceso',
    )
    ultimo_login = models.DateTimeField(null=True, blank=True)
    created_at = models.DateTimeField(auto_now_add=True)
    updated_at = models.DateTimeField(auto_now=True)

    class Meta:
        constraints = [
            models.CheckConstraint(
                condition=(
                    models.Q(
                        tipo_acceso_ubicacion='',
                        division_acceso__isnull=True,
                        zona_acceso__isnull=True,
                        departamento_acceso__isnull=True,
                    )
                    | models.Q(
                        tipo_acceso_ubicacion='division',
                        division_acceso__isnull=False,
                        zona_acceso__isnull=True,
                        departamento_acceso__isnull=True,
                    )
                    | models.Q(
                        tipo_acceso_ubicacion='zona',
                        division_acceso__isnull=True,
                        zona_acceso__isnull=False,
                        departamento_acceso__isnull=True,
                    )
                    | models.Q(
                        tipo_acceso_ubicacion='departamento',
                        division_acceso__isnull=True,
                        zona_acceso__isnull=True,
                        departamento_acceso__isnull=False,
                    )
                ),
                name='usuario_ubicacion_acceso_coherente',
            ),
        ]

    def __str__(self):
        return self.email or self.username
