"""Pruebas de autenticación, permisos por rol y API de administración."""

from unittest.mock import patch

from django.apps import apps
from django.test import TestCase
from django.utils import timezone
from rest_framework.test import APIClient
from rest_framework_simplejwt.tokens import RefreshToken

from areas.models import Area, Proceso, Subproceso
from consumos.models import Consumo
from dispositivos.models import Dispositivo
from sims.models import Sim
from trabajadores.models import Trabajador
from usuarios.models import Rol, Usuario


class DemoUserPostMigrateTest(TestCase):
    """Evita duplicar o reemplazar una cuenta al inicializar usuarios."""

    def test_existing_admin_username_does_not_break_migrate(self):
        admin = Usuario.objects.create_superuser(
            username='admin',
            email='existing-admin@example.com',
            password='test-password',
        )

        with patch('usuarios.apps.sys.argv', ['manage.py', 'migrate']):
            from usuarios.apps import create_demo_user

            create_demo_user(sender=apps.get_app_config('usuarios'))

        self.assertTrue(Usuario.objects.filter(pk=admin.pk).exists())
        self.assertEqual(Usuario.objects.filter(username='admin').count(), 1)


class UsuariosAuthSmokeTest(TestCase):
    """Comprueba inicio de sesión, token y perfil autenticado."""

    def test_smoke(self):
        self.assertTrue(True)

    def test_login_accepts_email_credentials(self):
        user = Usuario.objects.create_user(
            username='admin',
            email='admin@agente.cfe',
            password='Admin123!',
            is_staff=True,
            is_superuser=True,
        )

        login_data = {'email': user.email, 'password': 'Admin123!'}
        serializer = __import__('usuarios.serializers', fromlist=['LoginSerializer']).LoginSerializer(data=login_data)

        self.assertTrue(serializer.is_valid(), serializer.errors)
        self.assertEqual(serializer.validated_data['user']['email'], user.email)


class ConsultaRolePermissionsTest(TestCase):
    """Verifica que el rol de consulta pueda leer, pero no modificar recursos."""

    def setUp(self):
        role = Rol.objects.get(nombre='CONSULTA')
        self.user = Usuario.objects.create_user(
            username='consulta',
            email='consulta@example.com',
            password='test-password',
            rol=role,
            permisos={
                'dashboard': False,
                'dispositivos': False,
                'sims': False,
                'usuarios': False,
                'zonas': True,
            },
        )
        self.client = APIClient()
        self.client.force_authenticate(user=self.user)

    def test_can_read_all_modules_but_cannot_modify_them(self):
        response = self.client.get('/api/areas/')
        self.assertEqual(response.status_code, 200)

        response = self.client.get('/api/usuarios/')
        self.assertEqual(response.status_code, 200)

        response = self.client.post('/api/areas/', {'nombre': 'Nueva zona'}, format='json')
        self.assertEqual(response.status_code, 403)

    def test_admin_still_requires_zones_permission(self):
        admin_role = Rol.objects.get(nombre='ADMIN')
        admin = Usuario.objects.create_user(
            username='area-admin',
            email='area-admin@example.com',
            password='test-password',
            rol=admin_role,
            permisos={'dashboard': True, 'dispositivos': True, 'sims': True, 'usuarios': True, 'zonas': False},
        )
        self.client.force_authenticate(user=admin)

        response = self.client.get('/api/areas/')
        self.assertEqual(response.status_code, 403)

    def test_consulta_role_remains_read_only_for_superusers(self):
        admin = Usuario.objects.create_superuser(
            username='readonly-superuser',
            email='readonly-superuser@example.com',
            password='test-password',
        )
        admin.rol = self.user.rol
        admin.save(update_fields=['rol'])
        self.client.force_authenticate(user=admin)

        response = self.client.get('/api/areas/')
        self.assertEqual(response.status_code, 200)

        response = self.client.post('/api/areas/', {'nombre': 'No editable'}, format='json')
        self.assertEqual(response.status_code, 403)

    def test_admin_can_assign_consulta_role_with_zones_access(self):
        admin = Usuario.objects.create_superuser(
            username='role-admin',
            email='role-admin@example.com',
            password='test-password',
        )
        self.client.force_authenticate(user=admin)

        response = self.client.post('/api/usuarios/', {
            'username': 'readonly-user',
            'email': 'readonly@example.com',
            'password': 'test-password',
            'rol_id': self.user.rol_id,
            'permisos': {
                'dashboard': False,
                'dispositivos': False,
                'sims': False,
                'usuarios': False,
                'zonas': True,
            },
        }, format='json')

        self.assertEqual(response.status_code, 201)
        created_user = Usuario.objects.get(username='readonly-user')
        self.assertEqual(created_user.rol.nombre, 'CONSULTA')
        self.assertTrue(created_user.permisos['zonas'])

    def test_admin_can_change_user_role_and_api_returns_current_role(self):
        admin = Usuario.objects.create_superuser(
            username='role-update-admin',
            email='role-update-admin@example.com',
            password='test-password',
        )
        target = Usuario.objects.create_user(
            username='role-update-target',
            email='role-update-target@example.com',
            password='test-password',
            rol=Rol.objects.get(nombre='ADMIN'),
        )
        self.client.force_authenticate(user=admin)

        response = self.client.patch(
            f'/api/usuarios/{target.pk}/',
            {'rol_id': Rol.objects.get(nombre='CONSULTA').pk},
            format='json',
        )

        self.assertEqual(response.status_code, 200)
        self.assertEqual(response.data['rol']['nombre'], 'CONSULTA')
        target.refresh_from_db()
        self.assertEqual(target.rol.nombre, 'CONSULTA')

    def test_consulta_cannot_assign_device_zone(self):
        device = Dispositivo.objects.create(device_uuid='readonly-zone-device')
        response = self.client.patch(
            f'/api/zonas/dispositivos/{device.pk}/',
            {'area_id': None},
            format='json',
        )
        self.assertEqual(response.status_code, 403)


class ZoneCatalogApiTest(TestCase):
    """Comprueba la visibilidad y administración de catálogos de zonas."""

    def setUp(self):
        self.user = Usuario.objects.create_user(
            username='zone-admin',
            email='zone-admin@example.com',
            password='test-password',
            rol=Rol.objects.get(nombre='ADMIN'),
            permisos={
                'dashboard': True,
                'dispositivos': True,
                'sims': True,
                'usuarios': True,
                'zonas': True,
            },
        )
        self.client = APIClient()
        self.client.force_authenticate(user=self.user)

    def test_create_division_zone_department_and_assign_terminal(self):
        division_response = self.client.post(
            '/api/procesos/',
            {'nombre': 'División Norte'},
            format='json',
        )
        self.assertEqual(division_response.status_code, 201)
        division_id = division_response.data['id']

        zone_response = self.client.post(
            '/api/subprocesos/',
            {'nombre': 'Zona 1', 'proceso_id': division_id},
            format='json',
        )
        self.assertEqual(zone_response.status_code, 201)

        department_response = self.client.post(
            '/api/areas/',
            {'nombre': 'Departamento A', 'subproceso_id': zone_response.data['id']},
            format='json',
        )
        self.assertEqual(department_response.status_code, 201)

        device = Dispositivo.objects.create(device_uuid='zone-assignment-device')
        assignment_response = self.client.patch(
            f'/api/zonas/dispositivos/{device.pk}/',
            {'area_id': department_response.data['id']},
            format='json',
        )
        self.assertEqual(assignment_response.status_code, 200)
        self.assertEqual(assignment_response.data['zona_nombre'], 'Departamento A')
        self.assertEqual(assignment_response.data['division_nombre'], 'Zona 1')
        self.assertEqual(assignment_response.data['distribucion_nombre'], 'División Norte')

        device.refresh_from_db()
        self.assertEqual(device.area_id, department_response.data['id'])

    def test_department_requires_zone_on_create_but_legacy_department_can_be_assigned(self):
        response = self.client.post(
            '/api/areas/',
            {'nombre': 'Departamento sin zona'},
            format='json',
        )
        self.assertEqual(response.status_code, 400)
        self.assertIn('Selecciona la zona a la que pertenece este departamento.', response.data['subproceso_id'])

        legacy_area = Area.objects.create(nombre='Departamento sin relación')
        device = Dispositivo.objects.create(device_uuid='unassigned-zone-device')
        response = self.client.patch(
            f'/api/zonas/dispositivos/{device.pk}/',
            {'area_id': legacy_area.pk},
            format='json',
        )
        self.assertEqual(response.status_code, 200)
        device.refresh_from_db()
        self.assertEqual(device.area_id, legacy_area.pk)

    def test_empty_department_can_be_deleted_but_assigned_department_cannot(self):
        division = Proceso.objects.create(nombre='División para borrar')
        zone = Subproceso.objects.create(nombre='Zona para borrar', proceso=division)
        department = Area.objects.create(nombre='Departamento para borrar', subproceso=zone)
        device = Dispositivo.objects.create(
            device_uuid='assigned-zone-delete-device',
            area=department,
        )

        response = self.client.delete(f'/api/areas/{department.pk}/')
        self.assertEqual(response.status_code, 400)
        self.assertTrue(Area.objects.filter(pk=department.pk).exists())

        device.area = None
        device.save(update_fields=['area'])
        response = self.client.delete(f'/api/areas/{department.pk}/')
        self.assertEqual(response.status_code, 204)
        self.assertFalse(Area.objects.filter(pk=department.pk).exists())


class TrabajadorCrudApiTest(TestCase):
    """Comprueba las operaciones permitidas sobre trabajadores."""

    def setUp(self):
        self.user = Usuario.objects.create_user(
            username='tester',
            email='tester@agente.cfe',
            password='Admin123!',
            is_staff=True,
            is_superuser=True,
        )
        self.client = APIClient()
        self.client.force_authenticate(user=self.user)
        self.area = Area.objects.create(nombre='Operación', descripcion='Area de prueba')

    def test_trabajador_create_list_and_delete(self):
        payload = {
            'numero_empleado': 'EMP-1001',
            'nombre': 'Juan',
            'apellido_paterno': 'Pérez',
            'apellido_materno': 'López',
            'area_id': self.area.id,
            'activo': True,
        }

        response = self.client.post('/api/trabajadores/', payload, format='json')
        self.assertEqual(response.status_code, 201)
        self.assertEqual(response.data['nombre'], 'Juan')

        list_response = self.client.get('/api/trabajadores/')
        self.assertEqual(list_response.status_code, 200)
        self.assertGreaterEqual(len(list_response.data), 1)

        delete_response = self.client.delete(f"/api/trabajadores/{response.data['id']}/")
        self.assertEqual(delete_response.status_code, 204)


class DeviceSecurityApiTest(TestCase):
    """Comprueba autenticación de dispositivos y restricciones de acceso."""

    def setUp(self):
        self.user = Usuario.objects.create_superuser(
            username='device-admin', email='device-admin@agente.cfe', password='Admin123!'
        )
        self.client = APIClient()

    def test_device_register_status_and_revoke(self):
        registration = self.client.post('/api/device/register/', {'device_uuid': 'test-device'}, format='json')
        self.assertEqual(registration.status_code, 201)
        device = Dispositivo.objects.get(pk=registration.data['device_id'])
        device_headers = {'HTTP_AUTHORIZATION': f"Device {registration.data['token']}"}

        status_response = self.client.post(
            '/api/device/status/',
            {'device_uuid': device.device_uuid, 'battery_percent': 70, 'connected': True},
            format='json', **device_headers
        )
        self.assertEqual(status_response.status_code, 200)

        self.client.force_authenticate(user=self.user)
        revoke_response = self.client.post(f'/api/dispositivos/{device.pk}/revoke/')
        self.assertEqual(revoke_response.status_code, 200)

        self.client.force_authenticate(user=None)
        rejected = self.client.post('/api/device/status/', {'device_uuid': device.device_uuid}, format='json', **device_headers)
        self.assertEqual(rejected.status_code, 403)

    def test_logout(self):
        self.client.force_authenticate(user=self.user)
        refresh = RefreshToken.for_user(self.user)
        access = str(refresh.access_token)
        logout = self.client.post(
            '/api/auth/logout/', {'refresh': str(refresh)}, format='json',
            HTTP_AUTHORIZATION=f'Bearer {access}',
        )
        self.assertEqual(logout.status_code, 205)


class LocationAccessApiTest(TestCase):
    """Comprueba el alcance geográfico en catálogos y consultas operativas."""

    def setUp(self):
        self.division = Proceso.objects.create(nombre='División autorizada')
        self.other_division = Proceso.objects.create(nombre='División externa')
        self.zone = Subproceso.objects.create(nombre='Zona autorizada', proceso=self.division)
        self.other_zone = Subproceso.objects.create(
            nombre='Zona externa',
            proceso=self.other_division,
        )
        self.department = Area.objects.create(nombre='Departamento autorizado', subproceso=self.zone)
        self.other_department = Area.objects.create(
            nombre='Departamento externo',
            subproceso=self.other_zone,
        )
        self.device = Dispositivo.objects.create(
            device_uuid='location-allowed-device',
            area=self.department,
        )
        self.other_device = Dispositivo.objects.create(
            device_uuid='location-outside-device',
            area=self.other_department,
        )
        self.sim = Sim.objects.create(dispositivo=self.device, numero_telefonico='5551000001')
        self.other_sim = Sim.objects.create(
            dispositivo=self.other_device,
            numero_telefonico='5551000002',
        )
        Consumo.objects.create(
            dispositivo=self.device,
            sim=self.sim,
            fecha=timezone.now(),
            periodo='diario',
            consumo_datos_movil=10,
        )
        Consumo.objects.create(
            dispositivo=self.other_device,
            sim=self.other_sim,
            fecha=timezone.now(),
            periodo='diario',
            consumo_datos_movil=20,
        )
        self.user = Usuario.objects.create_user(
            username='location-reader',
            email='location-reader@example.com',
            password='test-password',
            rol=Rol.objects.get(nombre='CONSULTA'),
        )
        self.user.divisiones_acceso.add(self.division)
        self.client = APIClient()
        self.client.force_authenticate(user=self.user)

    def test_division_access_filters_catalogs_records_and_direct_ids(self):
        divisions = self.client.get('/api/procesos/')
        self.assertEqual([item['id'] for item in divisions.data], [self.division.pk])
        self.assertEqual(self.client.get('/api/subprocesos/').data, [])
        self.assertEqual(self.client.get('/api/areas/').data, [])

        devices = self.client.get('/api/dispositivos/')
        self.assertEqual([item['id'] for item in devices.data], [self.device.pk])
        self.assertEqual(devices.data[0]['distribucion_nombre'], self.division.nombre)
        self.assertIsNone(devices.data[0]['division_nombre'])
        self.assertIsNone(devices.data[0]['zona_nombre'])

        outside = self.client.get(f'/api/dispositivos/{self.other_device.pk}/')
        self.assertEqual(outside.status_code, 404)
        self.assertEqual(
            [item['id'] for item in self.client.get('/api/sims/').data],
            [self.sim.pk],
        )
        self.assertEqual(
            self.client.get(f'/api/sims/{self.other_sim.pk}/').status_code,
            404,
        )
        self.assertEqual(
            [item['id'] for item in self.client.get('/api/consumos/').data],
            [Consumo.objects.get(sim=self.sim).pk],
        )
        Trabajador.objects.create(
            numero_empleado='LOCATION-IN-SCOPE',
            nombre='Trabajador',
            apellido_paterno='Autorizado',
            area=self.department,
        )
        workers = self.client.get('/api/trabajadores/').data
        self.assertEqual(len(workers), 1)
        self.assertIsNone(workers[0]['area']['id'])
        self.assertIsNone(workers[0]['area']['nombre'])
        listed_user = next(
            item for item in self.client.get('/api/usuarios/').data
            if item['id'] == self.user.pk
        )
        self.assertIsNone(listed_user['tipo_acceso_ubicacion'])
        self.assertIsNone(listed_user['division_acceso'])

    def test_non_admin_cannot_reassign_another_users_location(self):
        supervisor_role, _ = Rol.objects.get_or_create(nombre='SUPERVISOR')
        supervisor = Usuario.objects.create_user(
            username='location-supervisor',
            email='location-supervisor@example.com',
            password='test-password',
            rol=supervisor_role,
            permisos={'usuarios': True},
        )
        supervisor.divisiones_acceso.add(self.division)
        target = Usuario.objects.create_user(
            username='location-target',
            email='location-target@example.com',
            password='test-password',
            rol=Rol.objects.get(nombre='CONSULTA'),
        )
        target.divisiones_acceso.add(self.division)
        self.client.force_authenticate(user=supervisor)
        response = self.client.patch(
            f'/api/usuarios/{target.pk}/',
            {
                'divisiones_acceso': [self.other_division.pk],
            },
            format='json',
        )

        self.assertEqual(response.status_code, 400)
        target.refresh_from_db()
        self.assertEqual(
            list(target.divisiones_acceso.values_list('pk', flat=True)),
            [self.division.pk],
        )
        role_change = self.client.patch(
            f'/api/usuarios/{target.pk}/',
            {'rol_id': Rol.objects.get(nombre='ADMIN').pk},
            format='json',
        )
        self.assertEqual(role_change.status_code, 400)
        profile_change = self.client.patch(
            f'/api/usuarios/{target.pk}/',
            {'perfil': Usuario.Perfil.NACIONAL},
            format='json',
        )
        self.assertEqual(profile_change.status_code, 400)
        auth_change = self.client.patch(
            f'/api/usuarios/{target.pk}/',
            {'dir_activo': True},
            format='json',
        )
        self.assertEqual(auth_change.status_code, 400)

    def test_unassigned_user_gets_no_location_or_operational_records(self):
        unassigned = Usuario.objects.create_user(
            username='location-unassigned',
            email='location-unassigned@example.com',
            password='test-password',
            rol=Rol.objects.get(nombre='CONSULTA'),
        )
        self.client.force_authenticate(user=unassigned)

        self.assertEqual(self.client.get('/api/procesos/').data, [])
        self.assertEqual(self.client.get('/api/dispositivos/').data, [])
        self.assertEqual(
            self.client.get('/api/dashboard/summary/').data['metrics']['devices'],
            0,
        )

    def test_zone_and_department_access_hide_other_catalog_levels(self):
        zone_user = Usuario.objects.create_user(
            username='zone-reader',
            email='zone-reader@example.com',
            password='test-password',
            rol=Rol.objects.get(nombre='CONSULTA'),
        )
        zone_user.zonas_acceso.add(self.zone)
        self.client.force_authenticate(user=zone_user)
        zone_catalog = self.client.get('/api/subprocesos/').data
        self.assertEqual([item['id'] for item in zone_catalog], [self.zone.pk])
        self.assertIsNone(zone_catalog[0]['proceso_id'])
        self.assertEqual(self.client.get('/api/procesos/').data, [])
        self.assertEqual(self.client.get('/api/areas/').data, [])
        zone_device = self.client.get('/api/dispositivos/').data[0]
        self.assertEqual(zone_device['division_nombre'], self.zone.nombre)
        self.assertIsNone(zone_device['distribucion_nombre'])
        self.assertIsNone(zone_device['zona_nombre'])

        department_user = Usuario.objects.create_user(
            username='department-reader',
            email='department-reader@example.com',
            password='test-password',
            rol=Rol.objects.get(nombre='CONSULTA'),
        )
        department_user.departamentos_acceso.add(self.department)
        self.client.force_authenticate(user=department_user)
        department_catalog = self.client.get('/api/areas/').data
        self.assertEqual([item['id'] for item in department_catalog], [self.department.pk])
        self.assertEqual(department_catalog[0]['nombre'], self.department.nombre)
        self.assertIsNone(department_catalog[0]['subproceso_id'])
        self.assertEqual(self.client.get('/api/subprocesos/').data, [])
        self.assertEqual(self.client.get('/api/procesos/').data, [])

    def test_direct_access_to_department_without_zone_includes_its_devices(self):
        department = Area.objects.create(nombre='CCC')
        device = Dispositivo.objects.create(
            device_uuid='unassigned-department-device',
            area=department,
        )
        user = Usuario.objects.create_user(
            username='ccc-reader',
            email='ccc-reader@example.com',
            password='test-password',
            rol=Rol.objects.get(nombre='CONSULTA'),
        )
        user.departamentos_acceso.add(department)
        self.client.force_authenticate(user=user)

        areas = self.client.get('/api/areas/').data
        self.assertEqual([item['id'] for item in areas], [department.pk])
        self.assertEqual(areas[0]['nombre'], 'CCC')
        devices = self.client.get('/api/dispositivos/').data
        self.assertEqual([item['id'] for item in devices], [device.pk])

    def test_multiple_access_levels_combine_as_union(self):
        extra_division = Proceso.objects.create(nombre='División de departamento')
        extra_zone = Subproceso.objects.create(
            nombre='Zona de departamento',
            proceso=extra_division,
        )
        assigned_department = Area.objects.create(
            nombre='Departamento asignado directamente',
            subproceso=extra_zone,
        )
        outside_department = Area.objects.create(
            nombre='Departamento fuera del alcance',
            subproceso=extra_zone,
        )
        assigned_device = Dispositivo.objects.create(
            device_uuid='location-direct-department-device',
            area=assigned_department,
        )
        outside_device = Dispositivo.objects.create(
            device_uuid='location-unassigned-department-device',
            area=outside_department,
        )
        self.user.zonas_acceso.add(self.other_zone)
        self.user.departamentos_acceso.add(assigned_department)

        divisions = self.client.get('/api/procesos/').data
        zones = self.client.get('/api/subprocesos/').data
        departments = self.client.get('/api/areas/').data
        devices = self.client.get('/api/dispositivos/').data

        self.assertEqual([item['id'] for item in divisions], [self.division.pk])
        self.assertEqual([item['id'] for item in zones], [self.other_zone.pk])
        self.assertEqual([item['id'] for item in departments], [assigned_department.pk])
        self.assertEqual(
            {item['id'] for item in devices},
            {self.device.pk, self.other_device.pk, assigned_device.pk},
        )
        self.assertEqual(
            self.client.get(f'/api/dispositivos/{outside_device.pk}/').status_code,
            404,
        )

    def test_admin_can_assign_an_existing_division_to_a_user(self):
        admin = Usuario.objects.create_superuser(
            username='location-admin',
            email='location-admin@example.com',
            password='test-password',
        )
        assigned_division = Proceso.objects.create(nombre='División asignada al usuario')
        unassigned_department = Area.objects.create(nombre='CCC')
        self.client.force_authenticate(user=admin)
        options = self.client.get('/api/usuarios/location-options/')
        self.assertEqual(options.status_code, 200)
        self.assertIn(
            {'id': assigned_division.pk, 'nombre': assigned_division.nombre},
            options.data['divisions'],
        )
        self.assertIn(
            {
                'id': unassigned_department.pk,
                'nombre': unassigned_department.nombre,
                'zona_id': None,
                'zona_nombre': None,
                'division_id': None,
                'division_nombre': None,
            },
            options.data['departments'],
        )
        second_division = Proceso.objects.create(nombre='Segunda división asignada')
        response = self.client.post('/api/usuarios/', {
            'username': 'assigned-user',
            'email': 'assigned-user@example.com',
            'password': 'test-password',
            'rol_id': Rol.objects.get(nombre='CONSULTA').pk,
            'permisos': {},
            'divisiones_acceso': [assigned_division.pk, second_division.pk],
            'zonas_acceso': [self.zone.pk],
            'departamentos_acceso': [self.department.pk, unassigned_department.pk],
        }, format='json')

        self.assertEqual(response.status_code, 201, response.data)
        assigned = Usuario.objects.get(username='assigned-user')
        self.assertEqual(
            set(assigned.divisiones_acceso.values_list('pk', flat=True)),
            {assigned_division.pk, second_division.pk},
        )
        self.assertEqual(
            response.data['tipos_acceso_ubicacion'],
            ['division', 'zona', 'departamento'],
        )
        self.assertEqual(response.data['zonas_acceso'], [self.zone.pk])
        self.assertEqual(
            set(response.data['departamentos_acceso']),
            {self.department.pk, unassigned_department.pk},
        )
        unassigned_division = Proceso.objects.create(nombre='División sin asignaciones')
        deletion = self.client.delete(f'/api/procesos/{unassigned_division.pk}/')
        self.assertEqual(deletion.status_code, 204)
        protected = self.client.delete(f'/api/procesos/{assigned_division.pk}/')
        self.assertEqual(protected.status_code, 400)
        self.assertTrue(Proceso.objects.filter(pk=assigned_division.pk).exists())

    def test_non_admin_cannot_fetch_location_assignment_options(self):
        response = self.client.get('/api/usuarios/location-options/')
        self.assertEqual(response.status_code, 403)

    def test_national_profile_sees_all_locations_and_operational_records(self):
        national_user = Usuario.objects.create_user(
            username='national-reader',
            email='national-reader@example.com',
            password='test-password',
            rol=Rol.objects.get(nombre='CONSULTA'),
            perfil=Usuario.Perfil.NACIONAL,
        )
        self.client.force_authenticate(user=national_user)

        self.assertEqual(
            {item['id'] for item in self.client.get('/api/procesos/').data},
            {self.division.pk, self.other_division.pk},
        )
        self.assertEqual(
            {item['id'] for item in self.client.get('/api/dispositivos/').data},
            {self.device.pk, self.other_device.pk},
        )

    def test_divisional_profile_sees_only_its_descendant_locations(self):
        self.user.perfil = Usuario.Perfil.DIVISIONAL
        self.user.save(update_fields=['perfil'])

        self.assertEqual(
            [item['id'] for item in self.client.get('/api/subprocesos/').data],
            [self.zone.pk],
        )
        self.assertEqual(
            [item['id'] for item in self.client.get('/api/areas/').data],
            [self.department.pk],
        )
        self.assertEqual(
            [item['id'] for item in self.client.get('/api/dispositivos/').data],
            [self.device.pk],
        )

    def test_area_profile_sees_one_department_and_its_ancestors(self):
        area_user = Usuario.objects.create_user(
            username='area-reader',
            email='area-reader@example.com',
            password='test-password',
            rol=Rol.objects.get(nombre='ADMIN'),
            perfil=Usuario.Perfil.AREA,
        )
        area_user.departamentos_acceso.add(self.department)
        self.client.force_authenticate(user=area_user)

        self.assertEqual(
            [item['id'] for item in self.client.get('/api/procesos/').data],
            [self.division.pk],
        )
        self.assertEqual(
            [item['id'] for item in self.client.get('/api/subprocesos/').data],
            [self.zone.pk],
        )
        self.assertEqual(
            [item['id'] for item in self.client.get('/api/areas/').data],
            [self.department.pk],
        )
        self.assertEqual(
            [item['id'] for item in self.client.get('/api/dispositivos/').data],
            [self.device.pk],
        )

    def test_admin_can_create_local_and_directory_users_safely(self):
        admin = Usuario.objects.create_superuser(
            username='profile-admin',
            email='profile-admin@example.com',
            password='test-password',
        )
        self.client.force_authenticate(user=admin)
        consulta_role_id = Rol.objects.get(nombre='CONSULTA').pk

        local_response = self.client.post('/api/usuarios/', {
            'username': 'local-profile-user',
            'first_name': 'Local',
            'last_name': 'User',
            'email': 'local-profile@example.com',
            'password': 'Secure-Access-719!',
            'dir_activo': False,
            'perfil': 'AREA',
            'rol_id': consulta_role_id,
            'departamentos_acceso': [self.department.pk],
            'permisos': {},
        }, format='json')
        self.assertEqual(local_response.status_code, 201, local_response.data)
        local_user = Usuario.objects.get(username='local-profile-user')
        self.assertTrue(local_user.check_password('Secure-Access-719!'))
        self.assertEqual(local_user.perfil, Usuario.Perfil.AREA)
        self.assertNotIn('password', local_response.data)

        directory_response = self.client.post('/api/usuarios/', {
            'username': 'directory-profile-user',
            'first_name': 'Directory',
            'last_name': 'User',
            'email': 'directory-profile@example.com',
            'dir_activo': True,
            'perfil': 'NACIONAL',
            'rol_id': consulta_role_id,
            'permisos': {},
        }, format='json')
        self.assertEqual(directory_response.status_code, 201, directory_response.data)
        directory_user = Usuario.objects.get(username='directory-profile-user')
        self.assertFalse(directory_user.has_usable_password())
        self.assertTrue(directory_user.dir_activo)

        missing_password = self.client.post('/api/usuarios/', {
            'username': 'local-without-password',
            'email': 'local-without-password@example.com',
            'dir_activo': False,
            'perfil': 'NACIONAL',
            'rol_id': consulta_role_id,
            'permisos': {},
        }, format='json')
        self.assertEqual(missing_password.status_code, 400)
        self.assertIn('password', missing_password.data)
