"""Serializadores para autenticación, cuentas, roles y administración."""

from django.contrib.auth import authenticate
from rest_framework import serializers
from rest_framework_simplejwt.tokens import RefreshToken

from .location_access import is_location_admin
from .models import Usuario, Rol

MODULE_PERMISSION_KEYS = ('dashboard', 'dispositivos', 'sims', 'usuarios', 'zonas')


class RolSerializer(serializers.ModelSerializer):
    class Meta:
        model = Rol
        fields = ['id', 'nombre', 'descripcion', 'activo']


class UsuarioSerializer(serializers.ModelSerializer):
    rol = RolSerializer(read_only=True)

    class Meta:
        model = Usuario
        fields = [
            'id', 'username', 'first_name', 'last_name', 'email', 'rol',
            'activo', 'permisos', 'is_superuser', 'tipo_acceso_ubicacion',
            'division_acceso', 'zona_acceso', 'departamento_acceso',
            'ultimo_login', 'created_at', 'updated_at'
        ]
        read_only_fields = [
            'created_at', 'updated_at', 'ultimo_login', 'is_superuser',
            'tipo_acceso_ubicacion', 'division_acceso', 'zona_acceso',
            'departamento_acceso',
        ]


class UsuarioAdminSerializer(serializers.ModelSerializer):
    password = serializers.CharField(write_only=True, required=False, allow_blank=True)
    rol = RolSerializer(read_only=True)
    rol_id = serializers.IntegerField(write_only=True, required=False, allow_null=True)

    class Meta:
        model = Usuario
        fields = [
            'id', 'username', 'first_name', 'last_name', 'email', 'password',
            'rol', 'rol_id', 'activo', 'is_staff', 'permisos',
            'tipo_acceso_ubicacion', 'division_acceso', 'zona_acceso',
            'departamento_acceso',
        ]

    def to_representation(self, instance):
        data = super().to_representation(instance)
        request = self.context.get('request')
        if request and not is_location_admin(request.user):
            data['tipo_acceso_ubicacion'] = None
            data['division_acceso'] = None
            data['zona_acceso'] = None
            data['departamento_acceso'] = None
        return data

    def validate(self, attrs):
        instance = self.instance
        access_type = attrs.get(
            'tipo_acceso_ubicacion',
            getattr(instance, 'tipo_acceso_ubicacion', ''),
        )
        assignments = {
            'division': attrs.get('division_acceso', getattr(instance, 'division_acceso', None)),
            'zona': attrs.get('zona_acceso', getattr(instance, 'zona_acceso', None)),
            'departamento': attrs.get(
                'departamento_acceso',
                getattr(instance, 'departamento_acceso', None),
            ),
        }
        selected = assignments.get(access_type)
        if access_type == '':
            if any(value is not None for value in assignments.values()):
                raise serializers.ValidationError({
                    'tipo_acceso_ubicacion': 'Quita la ubicación para dejar el acceso sin asignar.'
                })
        elif access_type not in assignments or selected is None:
            raise serializers.ValidationError({
                'tipo_acceso_ubicacion': 'Selecciona un tipo de acceso y su ubicación.'
            })
        if any(value is not None for key, value in assignments.items() if key != access_type):
            raise serializers.ValidationError({
                'tipo_acceso_ubicacion': 'Solo se permite una ubicación del tipo seleccionado.'
            })
        if access_type == 'division' and not selected.activo:
            raise serializers.ValidationError({'division_acceso': 'La división debe estar activa.'})
        if access_type == 'zona' and (
            not selected.activo or not selected.proceso.activo
        ):
            raise serializers.ValidationError({'zona_acceso': 'La zona y su división deben estar activas.'})
        if access_type == 'departamento' and (
            not selected.activo
            or selected.subproceso_id is None
            or not selected.subproceso.activo
            or not selected.subproceso.proceso.activo
        ):
            raise serializers.ValidationError({
                'departamento_acceso': 'El departamento y sus ubicaciones superiores deben estar activos.'
            })
        attrs['tipo_acceso_ubicacion'] = access_type
        for key, value in assignments.items():
            attrs[key + '_acceso'] = value if key == access_type else None
        request = self.context.get('request')
        if request and not is_location_admin(request.user):
            current = {
                'tipo_acceso_ubicacion': getattr(instance, 'tipo_acceso_ubicacion', ''),
                'division_acceso': getattr(instance, 'division_acceso_id', None),
                'zona_acceso': getattr(instance, 'zona_acceso_id', None),
                'departamento_acceso': getattr(instance, 'departamento_acceso_id', None),
            }
            submitted = {
                'tipo_acceso_ubicacion': access_type,
                'division_acceso': assignments['division'].pk if assignments['division'] else None,
                'zona_acceso': assignments['zona'].pk if assignments['zona'] else None,
                'departamento_acceso': (
                    assignments['departamento'].pk if assignments['departamento'] else None
                ),
            }
            if submitted != current:
                raise serializers.ValidationError({
                    'tipo_acceso_ubicacion': 'Solo un administrador puede modificar el acceso geográfico.'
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
        request = self.context.get('request')
        if role_id is None and request and not is_location_admin(request.user):
            raise serializers.ValidationError({
                'rol_id': 'Solo un administrador puede crear usuarios con el rol ADMIN.'
            })
        role = self._role(role_id)
        if role.nombre.upper() == 'CONSULTA':
            validated_data['permisos'] = {key: True for key in MODULE_PERMISSION_KEYS}
        user = Usuario(**validated_data, rol=role)
        if password:
            user.set_password(password)
        else:
            user.set_unusable_password()
        user.save()
        return user

    def update(self, instance, validated_data):
        password = validated_data.pop('password', None)
        role_id = validated_data.pop('rol_id', instance.rol_id)
        role = self._role(role_id)
        if role.nombre.upper() == 'CONSULTA':
            validated_data['permisos'] = {key: True for key in MODULE_PERMISSION_KEYS}
        for key, value in validated_data.items():
            setattr(instance, key, value)
        instance.rol = role
        if password:
            instance.set_password(password)
        instance.save()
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
