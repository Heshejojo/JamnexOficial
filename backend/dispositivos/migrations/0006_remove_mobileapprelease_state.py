from django.db import migrations


class Migration(migrations.Migration):

    dependencies = [
        ('dispositivos', '0005_mobileapprelease'),
    ]

    operations = [
        migrations.SeparateDatabaseAndState(
            database_operations=[],
            state_operations=[
                migrations.DeleteModel(name='MobileAppRelease'),
            ],
        ),
    ]
