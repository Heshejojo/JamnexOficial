"""Alcance geográfico común para consultas y operaciones autenticadas."""

from django.db.models import Q

from areas.models import Area, Proceso, Subproceso


def is_location_admin(user):
    if not getattr(user, 'is_authenticated', False):
        return False
    role_name = getattr(getattr(user, 'rol', None), 'nombre', '').upper()
    return bool(getattr(user, 'is_superuser', False) or role_name == 'ADMIN')


def has_scoped_location_profile(user):
    return (
        not getattr(user, 'is_superuser', False)
        and getattr(user, 'perfil', '') in {'DIVISIONAL', 'AREA'}
    )


def get_location_assignments(user):
    if not getattr(user, 'is_authenticated', False):
        return {}
    cache_name = '_location_assignments_cache'
    cached = getattr(user, cache_name, None)
    if cached is not None:
        return cached
    profile = getattr(user, 'perfil', '')
    if profile == 'NACIONAL':
        assignments = {
            'division': list(Proceso.objects.filter(activo=True)),
            'zona': list(Subproceso.objects.filter(activo=True, proceso__activo=True)),
            'departamento': list(
                Area.objects.filter(activo=True).filter(
                    Q(subproceso__isnull=True)
                    | Q(subproceso__activo=True, subproceso__proceso__activo=True)
                )
            ),
        }
        setattr(user, cache_name, assignments)
        return assignments

    if profile == 'DIVISIONAL':
        divisions = list(user.divisiones_acceso.filter(activo=True))
        division_ids = [location.pk for location in divisions]
        zones = list(Subproceso.objects.filter(
            activo=True,
            proceso__activo=True,
            proceso_id__in=division_ids,
        ))
        departments = list(Area.objects.filter(
            activo=True,
            subproceso__activo=True,
            subproceso__proceso__activo=True,
            subproceso__proceso_id__in=division_ids,
        ))
        assignments = {
            'division': divisions,
            'zona': zones,
            'departamento': departments,
        }
        setattr(user, cache_name, assignments)
        return assignments

    if profile == 'AREA':
        departments = list(
            user.departamentos_acceso.filter(activo=True).filter(
                Q(subproceso__isnull=True)
                | Q(subproceso__activo=True, subproceso__proceso__activo=True)
            )
        )
        zone_ids = [location.subproceso_id for location in departments if location.subproceso_id]
        zones = list(Subproceso.objects.filter(
            pk__in=zone_ids,
            activo=True,
            proceso__activo=True,
        ))
        division_ids = [location.proceso_id for location in zones]
        divisions = list(Proceso.objects.filter(pk__in=division_ids, activo=True))
        assignments = {
            'division': divisions,
            'zona': zones,
            'departamento': departments,
        }
        setattr(user, cache_name, assignments)
        return assignments

    if is_location_admin(user):
        return {}

    assignments = {
        'division': list(user.divisiones_acceso.filter(activo=True)),
        'zona': list(user.zonas_acceso.filter(activo=True, proceso__activo=True)),
        'departamento': list(
            user.departamentos_acceso.filter(activo=True).filter(
                Q(subproceso__isnull=True)
                | Q(subproceso__activo=True, subproceso__proceso__activo=True)
            )
        ),
    }
    setattr(user, cache_name, assignments)
    return assignments


def allowed_area_ids(user):
    if getattr(user, 'is_superuser', False) or (
        is_location_admin(user) and not has_scoped_location_profile(user)
    ):
        return None
    if getattr(user, 'perfil', '') == 'NACIONAL':
        return None

    assignments = get_location_assignments(user)
    division_ids = [location.pk for location in assignments['division']]
    zone_ids = [location.pk for location in assignments['zona']]
    department_ids = [location.pk for location in assignments['departamento']]
    if not (division_ids or zone_ids or department_ids):
        return Area.objects.none().values_list('pk', flat=True)

    active_areas = Area.objects.filter(activo=True).filter(
        Q(subproceso__isnull=True)
        | Q(subproceso__activo=True, subproceso__proceso__activo=True)
    )
    scope = Q()
    if division_ids:
        scope |= Q(subproceso__proceso_id__in=division_ids)
    if zone_ids:
        scope |= Q(subproceso_id__in=zone_ids)
    if department_ids:
        scope |= Q(pk__in=department_ids)
    return active_areas.filter(scope).values_list('pk', flat=True).distinct()


def filter_by_area(queryset, user, lookup='area_id'):
    area_ids = allowed_area_ids(user)
    if area_ids is None:
        return queryset
    return queryset.filter(**{f'{lookup}__in': area_ids})


class AreaScopedQuerysetMixin:
    area_lookup = 'area_id'

    def get_queryset(self):
        return filter_by_area(
            super().get_queryset(),
            self.request.user,
            self.area_lookup,
        )


class LocationScopedSerializerMixin:
    def get_fields(self):
        fields = super().get_fields()
        request = self.context.get('request')
        if request and (
            not is_location_admin(request.user)
            or has_scoped_location_profile(request.user)
        ):
            area_ids = allowed_area_ids(request.user)
            if area_ids is not None:
                from dispositivos.models import Dispositivo
                from sims.models import Sim
                from trabajadores.models import Trabajador

                related_querysets = {
                    'proceso_id': Proceso.objects.filter(
                        pk__in=[
                            location.pk
                            for location in get_location_assignments(request.user)['division']
                        ]
                    ),
                    'subproceso_id': Subproceso.objects.filter(
                        pk__in=[
                            location.pk
                            for location in get_location_assignments(request.user)['zona']
                        ]
                    ),
                    'area': Area.objects.filter(pk__in=area_ids),
                    'area_id': Area.objects.filter(pk__in=area_ids),
                    'dispositivo': filter_by_area(Dispositivo.objects.all(), request.user),
                    'sim': filter_by_area(Sim.objects.all(), request.user, 'dispositivo__area_id'),
                    'trabajador': Trabajador.objects.filter(area_id__in=area_ids),
                }
                for name, queryset in related_querysets.items():
                    field = fields.get(name)
                    if field is not None and hasattr(field, 'queryset'):
                        field.queryset = queryset
        return fields

    def to_representation(self, instance):
        data = super().to_representation(instance)
        request = self.context.get('request')
        if not request or (
            is_location_admin(request.user)
            and not has_scoped_location_profile(request.user)
        ):
            return data

        area_ids = allowed_area_ids(request.user)
        if area_ids is None:
            return data
        for name in ('dispositivo', 'sim', 'trabajador'):
            if name not in data:
                continue
            related = getattr(instance, name, None)
            if related is None:
                continue
            if name == 'sim':
                area_id = related.dispositivo.area_id if related.dispositivo_id else None
            else:
                area_id = getattr(related, 'area_id', None)
            if area_id is None or not Area.objects.filter(pk=area_id, pk__in=area_ids).exists():
                data[name] = None
        return data


def filter_location_catalog(queryset, user, access_type):
    if is_location_admin(user) and not has_scoped_location_profile(user):
        return queryset
    locations = get_location_assignments(user).get(access_type, [])
    return queryset.filter(pk__in=[location.pk for location in locations])
