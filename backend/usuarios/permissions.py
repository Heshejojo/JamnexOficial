"""Políticas de acceso a módulos según rol, método HTTP y permisos asignados."""

from rest_framework.permissions import BasePermission

from .location_access import is_location_admin


class DashboardPermission(BasePermission):
    """Permite consultar el resumen solo a roles o cuentas autorizados."""

    message = 'No tienes permiso para consultar el Dashboard.'

    def has_permission(self, request, view):
        user = request.user
        if not user or not user.is_authenticated:
            return False
        role = getattr(getattr(user, 'rol', None), 'nombre', '').upper()
        if role == 'CONSULTA':
            return True
        if getattr(user, 'is_superuser', False):
            return True
        permisos = getattr(user, 'permisos', None)
        return isinstance(permisos, dict) and permisos.get('dashboard') is True


class RolePermission(BasePermission):
    """Restringe módulos y operaciones según el rol y permisos del usuario."""

    message = 'No tienes permisos para realizar esta acción.'

    def has_module_permission(self, request):
        """Asocia rutas API a los permisos configurados para cada módulo."""
        role = getattr(getattr(request.user, 'rol', None), 'nombre', '').upper()
        if role == 'CONSULTA':
            return True

        path = request.path.strip('/').split('/')
        section = path[1] if path and path[0] == 'api' and len(path) > 1 else 'dashboard'
        if section == 'reportes' and len(path) > 2:
            section = path[2]
        section = {
            'device': 'dispositivos',
            'dispositivos': 'dispositivos',
            'bateria': 'dispositivos',
            'ram': 'dispositivos',
            'almacenamiento': 'dispositivos',
            'redes': 'sims',
            'sims': 'sims',
            'consumos': 'sims',
            'usuarios': 'usuarios',
            'roles': 'usuarios',
            'procesos': 'zonas',
            'subprocesos': 'zonas',
            'areas': 'zonas',
            'zonas': 'zonas',
        }.get(section, section)
        permisos = getattr(request.user, 'permisos', None)
        if section == 'dashboard':
            return isinstance(permisos, dict) and permisos.get('dashboard') is True
        if section in {'dispositivos', 'sims', 'usuarios', 'zonas'}:
            return isinstance(permisos, dict) and permisos.get(section) is True
        return True

    def has_permission(self, request, view):
        """Aplica primero el acceso por rol y después la restricción por módulo."""
        user = request.user
        if not user or not user.is_authenticated:
            return False
        role = getattr(getattr(user, 'rol', None), 'nombre', '').upper()
        if role == 'CONSULTA':
            return request.method in {'GET', 'HEAD', 'OPTIONS'}
        if getattr(user, 'is_superuser', False):
            return True
        if not self.has_module_permission(request):
            return False

        if role == 'ADMIN':
            return True
        if role == 'SUPERVISOR':
            return request.method in {'GET', 'HEAD', 'OPTIONS', 'POST', 'PUT', 'PATCH'}
        if role in {'CONSULTA', 'TRABAJADOR'}:
            return request.method in {'GET', 'HEAD', 'OPTIONS'}
        return False


class LocationAdminWritePermission(RolePermission):
    message = 'Solo un administrador puede modificar ubicaciones o asignaciones territoriales.'

    def has_permission(self, request, view):
        if request.method not in {'GET', 'HEAD', 'OPTIONS'} and not is_location_admin(request.user):
            return False
        return super().has_permission(request, view)


class LocationAccessAdminPermission(BasePermission):
    message = 'Solo un administrador puede consultar opciones para asignar accesos geográficos.'

    def has_permission(self, request, view):
        return is_location_admin(request.user)
