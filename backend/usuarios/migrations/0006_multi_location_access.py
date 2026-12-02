from django.db import migrations, models


ACCESS_FIELDS = (
    ('division', 'division_acceso', 'divisiones_acceso'),
    ('zona', 'zona_acceso', 'zonas_acceso'),
    ('departamento', 'departamento_acceso', 'departamentos_acceso'),
)


def copy_single_access_assignments(apps, schema_editor):
    Usuario = apps.get_model('usuarios', 'Usuario')
    database = schema_editor.connection.alias
    for user in Usuario.objects.using(database).all().iterator():
        for _, old_field, new_field in ACCESS_FIELDS:
            location_id = getattr(user, f'{old_field}_id')
            if location_id:
                getattr(user, new_field).add(location_id)


def restore_single_access_assignments(apps, schema_editor):
    Usuario = apps.get_model('usuarios', 'Usuario')
    database = schema_editor.connection.alias
    for user in Usuario.objects.using(database).all().iterator():
        assigned = [
            (access_type, list(getattr(user, new_field).values_list('pk', flat=True)))
            for access_type, _, new_field in ACCESS_FIELDS
        ]
        locations = [
            (access_type, location_id)
            for access_type, location_ids in assigned
            for location_id in location_ids
        ]
        if len(locations) > 1:
            raise RuntimeError(
                'No se puede revertir el acceso geográfico múltiple sin perder asignaciones.'
            )
        user.tipo_acceso_ubicacion = locations[0][0] if locations else ''
        user.division_acceso_id = next(
            (location_id for access_type, location_id in locations if access_type == 'division'),
            None,
        )
        user.zona_acceso_id = next(
            (location_id for access_type, location_id in locations if access_type == 'zona'),
            None,
        )
        user.departamento_acceso_id = next(
            (location_id for access_type, location_id in locations if access_type == 'departamento'),
            None,
        )
        user.save(update_fields=[
            'tipo_acceso_ubicacion',
            'division_acceso',
            'zona_acceso',
            'departamento_acceso',
        ])


class Migration(migrations.Migration):

    dependencies = [
        ('usuarios', '0005_alter_usuario_options_usuario_departamento_acceso_and_more'),
    ]

    operations = [
        migrations.AlterModelOptions(
            name='usuario',
            options={'verbose_name': 'user', 'verbose_name_plural': 'users'},
        ),
        migrations.AddField(
            model_name='usuario',
            name='divisiones_acceso',
            field=models.ManyToManyField(
                blank=True,
                related_name='usuarios_con_acceso',
                to='areas.proceso',
            ),
        ),
        migrations.AddField(
            model_name='usuario',
            name='zonas_acceso',
            field=models.ManyToManyField(
                blank=True,
                related_name='usuarios_con_acceso',
                to='areas.subproceso',
            ),
        ),
        migrations.AddField(
            model_name='usuario',
            name='departamentos_acceso',
            field=models.ManyToManyField(
                blank=True,
                related_name='usuarios_con_acceso',
                to='areas.area',
            ),
        ),
        migrations.RunPython(
            copy_single_access_assignments,
            restore_single_access_assignments,
        ),
        migrations.RemoveConstraint(
            model_name='usuario',
            name='usuario_ubicacion_acceso_coherente',
        ),
        migrations.RemoveField(
            model_name='usuario',
            name='division_acceso',
        ),
        migrations.RemoveField(
            model_name='usuario',
            name='zona_acceso',
        ),
        migrations.RemoveField(
            model_name='usuario',
            name='departamento_acceso',
        ),
        migrations.RemoveField(
            model_name='usuario',
            name='tipo_acceso_ubicacion',
        ),
    ]
