"""Alcance geográfico común para consultas y operaciones autenticadas."""

from areas.models import Area


LOCATION_FIELDS = {
    'division': 'division_acceso',
    'zona': 'zona_acceso',
    'departamento': 'departamento_acceso',
}


def is_location_admin(user):
    if not getattr(user, 'is_authenticated', False):
        return False
    role_name = getattr(getattr(user, 'rol', None), 'nombre', '').upper()
    return bool(getattr(user, 'is_superuser', False) or role_name == 'ADMIN')


def get_location_assignment(user):
    if not getattr(user, 'is_authenticated', False) or is_location_admin(user):
        return None
    access_type = getattr(user, 'tipo_acceso_ubicacion', '')
    location_field = LOCATION_FIELDS.get(access_type)
    location = getattr(user, location_field, None) if location_field else None
    if location is None or not location.activo:
        return None
    if access_type == 'zona' and not location.proceso.activo:
        return None
    if access_type == 'departamento':
        if (
            location.subproceso_id is None
            or not location.subproceso.activo
            or not location.subproceso.proceso.activo
        ):
            return None
    return access_type, location


def allowed_area_ids(user):
    if is_location_admin(user):
        return None

    assignment = get_location_assignment(user)
    if assignment is None:
        return Area.objects.none().values_list('pk', flat=True)

    access_type, location = assignment
    active_areas = Area.objects.filter(
        activo=True,
        subproceso__activo=True,
        subproceso__proceso__activo=True,
    )
    if access_type == 'division':
        return active_areas.filter(
            subproceso__proceso_id=location.pk,
        ).values_list('pk', flat=True)
    if access_type == 'zona':
        return active_areas.filter(
            subproceso_id=location.pk,
        ).values_list('pk', flat=True)
    return active_areas.filter(pk=location.pk).values_list('pk', flat=True)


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
        if request and not is_location_admin(request.user):
            area_ids = allowed_area_ids(request.user)
            from dispositivos.models import Dispositivo
            from sims.models import Sim
            from trabajadores.models import Trabajador

            related_querysets = {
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
        if not request or is_location_admin(request.user):
            return data

        area_ids = allowed_area_ids(request.user)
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
    if is_location_admin(user):
        return queryset
    assignment = get_location_assignment(user)
    if assignment is None or assignment[0] != access_type:
        return queryset.none()
    return queryset.filter(pk=assignment[1].pk)
