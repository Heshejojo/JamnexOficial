"""Serializadores para autenticación, cuentas, roles y administración."""

from django.contrib.auth import authenticate
from django.contrib.auth.password_validation import validate_password
from django.core.exceptions import ValidationError as DjangoValidationError
from rest_framework import serializers
from rest_framework_simplejwt.tokens import RefreshToken

from areas.models import Area, Proceso, Subproceso

from .location_access import is_location_admin
from .models import Usuario, Rol

MODULE_PERMISSION_KEYS = ('dashboard', 'dispositivos', 'sims', 'usuarios', 'zonas')


class RolSerializer(serializers.ModelSerializer):
    class Meta:
        model = Rol
        fields = ['id', 'nombre', 'descripcion', 'activo']


class LocationAccessRepresentationMixin:
    access_fields = (
        ('division', 'divisiones_acceso'),
        ('zona', 'zonas_acceso'),
        ('departamento', 'departamentos_acceso'),
    )

    def _access_assignments(self, instance):
        cache_name = '_serializer_location_access_cache'
        cached = getattr(instance, cache_name, None)
        if cached is not None:
            return cached
        assignments = {
            access_type: list(getattr(instance, field).all())
            for access_type, field in self.access_fields
        }
        setattr(instance, cache_name, assignments)
        return assignments

    def get_tipos_acceso_ubicacion(self, instance):
        assignments = self._access_assignments(instance)
        return [access_type for access_type, locations in assignments.items() if locations]

    def _legacy_assignment(self, instance, access_type):
        assignments = self._access_assignments(instance)
        assigned = [
            (assigned_type, location)
            for assigned_type, locations in assignments.items()
            for location in locations
        ]
        if len(assigned) != 1 or assigned[0][0] != access_type:
            return None
        return assigned[0][1].pk

    def get_tipo_acceso_ubicacion(self, instance):
        assignments = self._access_assignments(instance)
        assigned_types = [access_type for access_type, locations in assignments.items() if locations]
        return assigned_types[0] if len(assigned_types) == 1 and sum(
            len(locations) for locations in assignments.values()
        ) == 1 else ''

    def get_division_acceso(self, instance):
        return self._legacy_assignment(instance, 'division')

    def get_zona_acceso(self, instance):
        return self._legacy_assignment(instance, 'zona')

    def get_departamento_acceso(self, instance):
        return self._legacy_assignment(instance, 'departamento')


class UsuarioSerializer(LocationAccessRepresentationMixin, serializers.ModelSerializer):
    rol = RolSerializer(read_only=True)
    tipos_acceso_ubicacion = serializers.SerializerMethodField()
    tipo_acceso_ubicacion = serializers.SerializerMethodField()
    division_acceso = serializers.SerializerMethodField()
    zona_acceso = serializers.SerializerMethodField()
    departamento_acceso = serializers.SerializerMethodField()
    divisiones_acceso = serializers.PrimaryKeyRelatedField(many=True, read_only=True)
    zonas_acceso = serializers.PrimaryKeyRelatedField(many=True, read_only=True)
    departamentos_acceso = serializers.PrimaryKeyRelatedField(many=True, read_only=True)

    class Meta:
        model = Usuario
        fields = [
            'id', 'username', 'first_name', 'last_name', 'email', 'rol',
            'perfil', 'dir_activo', 'activo', 'permisos', 'is_superuser',
            'tipos_acceso_ubicacion',
            'divisiones_acceso', 'zonas_acceso', 'departamentos_acceso',
            'tipo_acceso_ubicacion', 'division_acceso', 'zona_acceso',
            'departamento_acceso', 'ultimo_login', 'created_at', 'updated_at',
        ]
        read_only_fields = [
            'created_at', 'updated_at', 'ultimo_login', 'is_superuser',
        ]


class UsuarioAdminSerializer(LocationAccessRepresentationMixin, serializers.ModelSerializer):
    password = serializers.CharField(write_only=True, required=False, allow_blank=True)
    rol = RolSerializer(read_only=True)
    rol_id = serializers.IntegerField(write_only=True, required=False, allow_null=True)
    tipos_acceso_ubicacion = serializers.SerializerMethodField()
    tipo_acceso_ubicacion = serializers.SerializerMethodField()
    division_acceso = serializers.SerializerMethodField()
    zona_acceso = serializers.SerializerMethodField()
    departamento_acceso = serializers.SerializerMethodField()
    divisiones_acceso = serializers.PrimaryKeyRelatedField(
        many=True,
        queryset=Proceso.objects.all(),
        required=False,
    )
    zonas_acceso = serializers.PrimaryKeyRelatedField(
        many=True,
        queryset=Subproceso.objects.all(),
        required=False,
    )
    departamentos_acceso = serializers.PrimaryKeyRelatedField(
        many=True,
        queryset=Area.objects.all(),
        required=False,
    )

    class Meta:
        model = Usuario
        fields = [
            'id', 'username', 'first_name', 'last_name', 'email', 'password',
            'rol', 'rol_id', 'perfil', 'dir_activo', 'activo', 'is_staff', 'permisos',
            'tipos_acceso_ubicacion', 'divisiones_acceso', 'zonas_acceso',
            'departamentos_acceso', 'tipo_acceso_ubicacion',
            'division_acceso', 'zona_acceso', 'departamento_acceso',
        ]

    def to_representation(self, instance):
        data = super().to_representation(instance)
        request = self.context.get('request')
        if request and not is_location_admin(request.user):
            data['tipos_acceso_ubicacion'] = []
            data['divisiones_acceso'] = []
            data['zonas_acceso'] = []
            data['departamentos_acceso'] = []
            data['tipo_acceso_ubicacion'] = None
            data['division_acceso'] = None
            data['zona_acceso'] = None
            data['departamento_acceso'] = None
        return data

    def validate(self, attrs):
        instance = self.instance
        assignments = {
            'divisiones_acceso': attrs.get(
                'divisiones_acceso',
                list(instance.divisiones_acceso.all()) if instance else [],
            ),
            'zonas_acceso': attrs.get(
                'zonas_acceso',
                list(instance.zonas_acceso.all()) if instance else [],
            ),
            'departamentos_acceso': attrs.get(
                'departamentos_acceso',
                list(instance.departamentos_acceso.all()) if instance else [],
            ),
        }
        profile = attrs.get(
            'perfil',
            instance.perfil if instance else Usuario.Perfil.PERSONALIZADO,
        )
        request = self.context.get('request')
        current_profile = instance.perfil if instance else Usuario.Perfil.PERSONALIZADO
        if request and not is_location_admin(request.user) and profile != current_profile:
            raise serializers.ValidationError({
                'perfil': 'Solo un administrador puede modificar el perfil geográfico.'
            })
        if profile == Usuario.Perfil.NACIONAL and any(assignments.values()):
            raise serializers.ValidationError({
                'perfil': 'El perfil Nacional no lleva una ubicación asignada.'
            })
        if profile == Usuario.Perfil.DIVISIONAL and (
            len(assignments['divisiones_acceso']) != 1
            or assignments['zonas_acceso']
            or assignments['departamentos_acceso']
        ):
            raise serializers.ValidationError({
                'perfil': 'El perfil Divisional requiere exactamente una división.'
            })
        if profile == Usuario.Perfil.AREA and (
            len(assignments['departamentos_acceso']) != 1
            or assignments['divisiones_acceso']
            or assignments['zonas_acceso']
        ):
            raise serializers.ValidationError({
                'perfil': 'El perfil Área requiere exactamente un departamento.'
            })

        dir_activo = attrs.get(
            'dir_activo',
            instance.dir_activo if instance else False,
        )
        current_dir_activo = instance.dir_activo if instance else False
        if (
            request
            and not is_location_admin(request.user)
            and dir_activo != current_dir_activo
        ):
            raise serializers.ValidationError({
                'dir_activo': 'Solo un administrador puede cambiar el tipo de autenticación.'
            })
        password = attrs.get('password')
        if dir_activo and password:
            raise serializers.ValidationError({
                'password': 'Las cuentas de Directorio Activo no llevan contraseña local.'
            })
        if not dir_activo and (instance is None or instance.dir_activo) and not password:
            raise serializers.ValidationError({
                'password': 'La contraseña es obligatoria para una cuenta local.'
            })
        if password:
            try:
                password_user = instance or Usuario(
                    username=attrs.get('username', ''),
                    email=attrs.get('email', ''),
                    first_name=attrs.get('first_name', ''),
                    last_name=attrs.get('last_name', ''),
                )
                validate_password(password, user=password_user)
            except DjangoValidationError as error:
                raise serializers.ValidationError({'password': error.messages}) from error

        if any(not location.activo for location in assignments['divisiones_acceso']):
            raise serializers.ValidationError({
                'divisiones_acceso': 'Todas las divisiones asignadas deben estar activas.'
            })
        if any(
            not location.activo or not location.proceso.activo
            for location in assignments['zonas_acceso']
        ):
            raise serializers.ValidationError({
                'zonas_acceso': 'Todas las zonas y sus divisiones deben estar activas.'
            })
        if any(
            not location.activo
            or (
                location.subproceso_id is not None
                and (
                    not location.subproceso.activo
                    or not location.subproceso.proceso.activo
                )
            )
            for location in assignments['departamentos_acceso']
        ):
            raise serializers.ValidationError({
                'departamentos_acceso': 'Todos los departamentos y sus ubicaciones superiores deben estar activos.'
            })
        request = self.context.get('request')
        if request and not is_location_admin(request.user):
            current = {
                field: sorted(getattr(instance, field).values_list('pk', flat=True))
                for field in assignments
            } if instance else {field: [] for field in assignments}
            submitted = {
                field: sorted(location.pk for location in locations)
                for field, locations in assignments.items()
            }
            if submitted != current:
                raise serializers.ValidationError({
                    'tipos_acceso_ubicacion': 'Solo un administrador puede modificar el acceso geográfico.'
                })
        return attrs

    def validate_permisos(self, value):
        base = {
            key: False for key in MODULE_PERMISSION_KEYS
        }
        if not isinstance(value, dict):
            raise serializers.ValidationError('Permisos inválidos.')
        return {key: bool(value.get(key, False)) for key in base}

    def validate_rol_id(self, value):
        if value is not None:
            role = Rol.objects.filter(
                pk=value, nombre__in=['ADMIN', 'CONSULTA'], activo=True
            ).first()
            if not role:
                raise serializers.ValidationError('Solo se permite el rol ADMIN o CONSULTA.')
            request = self.context.get('request')
            if (
                role.nombre.upper() == 'ADMIN'
                and request
                and not is_location_admin(request.user)
                and (self.instance is None or value != self.instance.rol_id)
            ):
                raise serializers.ValidationError('Solo un administrador puede asignar el rol ADMIN.')
        return value

    def _role(self, role_id):
        role = None
        if role_id is not None:
            role = Rol.objects.filter(
                pk=role_id,
                nombre__in=['ADMIN', 'CONSULTA'],
                activo=True,
            ).first()
        else:
            role = Rol.objects.filter(nombre__iexact='ADMIN', activo=True).first()
        if not role:
            raise serializers.ValidationError({'rol_id': 'No existe un rol ADMIN o CONSULTA activo.'})
        return role

    def create(self, validated_data):
        password = validated_data.pop('password', None)
        role_id = validated_data.pop('rol_id', None)
        assignments = {
            field: validated_data.pop(field, [])
            for field in (
                'divisiones_acceso',
                'zonas_acceso',
                'departamentos_acceso',
            )
        }
        request = self.context.get('request')
        if role_id is None and request and not is_location_admin(request.user):
            raise serializers.ValidationError({
                'rol_id': 'Solo un administrador puede crear usuarios con el rol ADMIN.'
            })
        role = self._role(role_id)
        if role.nombre.upper() == 'CONSULTA':
            validated_data['permisos'] = {key: True for key in MODULE_PERMISSION_KEYS}
        user = Usuario(**validated_data, rol=role)
        if user.dir_activo:
            user.set_unusable_password()
        elif password:
            user.set_password(password)
        user.save()
        for field, locations in assignments.items():
            getattr(user, field).set(locations)
        return user

    def update(self, instance, validated_data):
        password = validated_data.pop('password', None)
        role_id = validated_data.pop('rol_id', instance.rol_id)
        assignments = {
            field: validated_data.pop(field)
            for field in (
                'divisiones_acceso',
                'zonas_acceso',
                'departamentos_acceso',
            )
            if field in validated_data
        }
        role = self._role(role_id)
        if role.nombre.upper() == 'CONSULTA':
            validated_data['permisos'] = {key: True for key in MODULE_PERMISSION_KEYS}
        for key, value in validated_data.items():
            setattr(instance, key, value)
        instance.rol = role
        if instance.dir_activo:
            instance.set_unusable_password()
        elif password:
            instance.set_password(password)
        instance.save()
        for field, locations in assignments.items():
            getattr(instance, field).set(locations)
        return instance


class LoginSerializer(serializers.Serializer):
    identifier = serializers.CharField(required=False, allow_blank=False)
    email = serializers.CharField(required=False, allow_blank=False)
    password = serializers.CharField(write_only=True)

    def validate(self, attrs):
        identifier = attrs.get('identifier') or attrs.get('email')
        password = attrs.get('password')

        user = None

        if identifier:
            user = Usuario.objects.filter(email__iexact=identifier).first()
            if not user:
                user = Usuario.objects.filter(username__iexact=identifier).first()
            if user and not user.check_password(password):
                user = None

        if not user:
            user = authenticate(username=identifier, password=password)

        if not user:
            user = authenticate(email=identifier, password=password)

        if not user:
            raise serializers.ValidationError('Credenciales inválidas.')

        refresh = RefreshToken.for_user(user)
        return {
            'user': UsuarioSerializer(user).data,
            'refresh': str(refresh),
            'access': str(refresh.access_token),
        }
