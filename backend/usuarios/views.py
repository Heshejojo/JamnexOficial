"""API de inicio de sesión, perfil propio y administración de cuentas y roles."""

from django.db.models import Q

from rest_framework import generics, permissions, status
from rest_framework.response import Response
from rest_framework.views import APIView
from rest_framework_simplejwt.tokens import RefreshToken

from areas.models import Area, Proceso, Subproceso
from .models import Rol, Usuario
from .serializers import LoginSerializer, RolSerializer, UsuarioAdminSerializer, UsuarioSerializer
from .permissions import LocationAccessAdminPermission, RolePermission


class LoginView(APIView):
    permission_classes = [permissions.AllowAny]

    def post(self, request, *args, **kwargs):
        serializer = LoginSerializer(data=request.data)
        serializer.is_valid(raise_exception=True)
        return Response(serializer.validated_data, status=status.HTTP_200_OK)


class UserMeView(generics.RetrieveAPIView):
    serializer_class = UsuarioSerializer
    permission_classes = [permissions.IsAuthenticated]

    def get_object(self):
        return self.request.user


class UsuarioAdminListCreateAPIView(generics.ListCreateAPIView):
    queryset = Usuario.objects.select_related('rol').prefetch_related(
        'divisiones_acceso',
        'zonas_acceso',
        'departamentos_acceso',
    ).all().order_by('id')
    serializer_class = UsuarioAdminSerializer
    permission_classes = [RolePermission]


class UsuarioAdminDetailAPIView(generics.RetrieveUpdateDestroyAPIView):
    queryset = Usuario.objects.select_related('rol').prefetch_related(
        'divisiones_acceso',
        'zonas_acceso',
        'departamentos_acceso',
    ).all()
    serializer_class = UsuarioAdminSerializer
    permission_classes = [RolePermission]


class UsuarioLocationOptionsAPIView(APIView):
    permission_classes = [RolePermission, LocationAccessAdminPermission]

    def get(self, request):
        divisions = Proceso.objects.filter(activo=True).order_by('nombre')
        zones = Subproceso.objects.select_related('proceso').filter(
            activo=True,
            proceso__activo=True,
        ).order_by('nombre')
        departments = Area.objects.select_related(
            'subproceso',
            'subproceso__proceso',
        ).filter(activo=True).filter(
            Q(subproceso__isnull=True)
            | Q(subproceso__activo=True, subproceso__proceso__activo=True)
        ).order_by('nombre')
        return Response({
            'divisions': [{'id': item.pk, 'nombre': item.nombre} for item in divisions],
            'zones': [
                {
                    'id': item.pk,
                    'nombre': item.nombre,
                    'division_id': item.proceso_id,
                    'division_nombre': item.proceso.nombre,
                }
                for item in zones
            ],
            'departments': [
                {
                    'id': item.pk,
                    'nombre': item.nombre,
                    'zona_id': item.subproceso_id,
                    'zona_nombre': item.subproceso.nombre if item.subproceso_id else None,
                    'division_id': item.subproceso.proceso_id if item.subproceso_id else None,
                    'division_nombre': (
                        item.subproceso.proceso.nombre if item.subproceso_id else None
                    ),
                }
                for item in departments
            ],
        })


class RolListAPIView(generics.ListCreateAPIView):
    queryset = Rol.objects.all()
    serializer_class = RolSerializer
    permission_classes = [RolePermission]


class LogoutView(APIView):
    permission_classes = [permissions.IsAuthenticated]

    def post(self, request):
        refresh = request.data.get('refresh')
        if refresh:
            RefreshToken(refresh).blacklist()
        return Response({'detail': 'Sesión cerrada.'}, status=status.HTTP_205_RESET_CONTENT)
