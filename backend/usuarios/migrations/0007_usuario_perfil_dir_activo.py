from django.db import migrations, models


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
    ]
