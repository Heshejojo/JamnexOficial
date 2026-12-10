from django.db import migrations, models


PROFILE_ROWS = (
    ('NACIONAL', 'Nacional', 'NAC', 1, 'Acceso nacional', 1),
    ('DIVISIONAL', 'Divisional', 'DIV', 2, 'Acceso limitado a una división', 2),
    ('AREA', 'Área', 'AREA', 3, 'Acceso limitado a un departamento o área', 3),
)


def create_location_profiles(apps, schema_editor):
    connection = schema_editor.connection
    if connection.vendor != 'postgresql':
        return

    with connection.cursor() as cursor:
        cursor.execute("SELECT to_regclass('jmn_priv.perfiles')")
        if cursor.fetchone()[0] is None:
            raise RuntimeError(
                'No existe jmn_priv.perfiles; crea el esquema antes de migrar usuarios.'
            )

        cursor.execute('LOCK TABLE jmn_priv.perfiles IN SHARE ROW EXCLUSIVE MODE')
        cursor.execute(
            'SELECT pg_get_serial_sequence(%s, %s)',
            ['jmn_priv.perfiles', 'perf_id'],
        )
        sequence = cursor.fetchone()[0]
        for key, name, abbreviation, order, description, level in PROFILE_ROWS:
            cursor.execute(
                'SELECT perf_id FROM jmn_priv.perfiles '
                'WHERE perf_clave = %s LIMIT 1',
                [key],
            )
            if cursor.fetchone() is not None:
                continue

            profile_fields = (
                'perf_clave, perf_nombre, perf_abreviatura, perf_orden, '
                'perf_descripcion, perf_nivel'
            )
            profile_values = [
                key,
                name,
                abbreviation,
                order,
                description,
                level,
            ]
            if sequence:
                cursor.execute(
                    f'INSERT INTO jmn_priv.perfiles ({profile_fields}) '
                    'VALUES (%s, %s, %s, %s, %s, %s)',
                    profile_values,
                )
            else:
                cursor.execute(
                    'SELECT COALESCE(MAX(perf_id), 0) + 1 '
                    'FROM jmn_priv.perfiles'
                )
                profile_id = cursor.fetchone()[0]
                cursor.execute(
                    f'INSERT INTO jmn_priv.perfiles '
                    f'(perf_id, {profile_fields}) '
                    'VALUES (%s, %s, %s, %s, %s, %s, %s)',
                    [profile_id, *profile_values],
                )


class Migration(migrations.Migration):

    dependencies = [
        ('usuarios', '0006_multi_location_access'),
    ]

    operations = [
        migrations.AddField(
            model_name='usuario',
            name='perfil',
            field=models.CharField(
                choices=[
                    ('NACIONAL', 'Nacional'),
                    ('DIVISIONAL', 'Divisional'),
                    ('AREA', 'Área'),
                    ('PERSONALIZADO', 'Personalizado'),
                ],
                default='PERSONALIZADO',
                max_length=20,
            ),
        ),
        migrations.AddField(
            model_name='usuario',
            name='dir_activo',
            field=models.BooleanField(default=False),
        ),
        migrations.RunPython(create_location_profiles, migrations.RunPython.noop),
    ]
