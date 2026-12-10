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
    class Perfil(models.TextChoices):
        NACIONAL = 'NACIONAL', 'Nacional'
        DIVISIONAL = 'DIVISIONAL', 'Divisional'
        AREA = 'AREA', 'Área'
        PERSONALIZADO = 'PERSONALIZADO', 'Personalizado'

    rol = models.ForeignKey('Rol', on_delete=models.SET_NULL, null=True, blank=True, related_name='usuarios')
    perfil = models.CharField(
        max_length=20,
        choices=Perfil.choices,
        default=Perfil.PERSONALIZADO,
    )
    dir_activo = models.BooleanField(default=False)
    activo = models.BooleanField(default=True)
    permisos = models.JSONField(default=default_permisos)
    divisiones_acceso = models.ManyToManyField(
        'areas.Proceso',
        blank=True,
        related_name='usuarios_con_acceso',
    )
    zonas_acceso = models.ManyToManyField(
        'areas.Subproceso',
        blank=True,
        related_name='usuarios_con_acceso',
    )
    departamentos_acceso = models.ManyToManyField(
        'areas.Area',
        blank=True,
        related_name='usuarios_con_acceso',
    )
    ultimo_login = models.DateTimeField(null=True, blank=True)
    created_at = models.DateTimeField(auto_now_add=True)
    updated_at = models.DateTimeField(auto_now=True)

    def __str__(self):
        return self.email or self.username
