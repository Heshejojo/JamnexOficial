import 'package:flutter/material.dart';

import 'models/device_snapshot.dart';

class DeviceInfoPage extends StatefulWidget {
  const DeviceInfoPage({
    super.key,
    required this.snapshot,
    required this.loadServerInfo,
  });

  final DeviceSnapshot? snapshot;
  final Future<Map<String, dynamic>> Function() loadServerInfo;

  @override
  State<DeviceInfoPage> createState() => _DeviceInfoPageState();
}

class _DeviceInfoPageState extends State<DeviceInfoPage> {
  late Future<Map<String, dynamic>> _serverInfo;

  @override
  void initState() {
    super.initState();
    _serverInfo = widget.loadServerInfo();
  }

  void _reload() {
    setState(() {
      _serverInfo = widget.loadServerInfo();
    });
  }

  String _value(dynamic value) {
    final text = value?.toString().trim();
    return text == null || text.isEmpty ? 'No disponible' : text;
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('Información del equipo'),
        actions: [
          IconButton(
            tooltip: 'Actualizar',
            onPressed: _reload,
            icon: const Icon(Icons.refresh_rounded),
          ),
        ],
      ),
      body: FutureBuilder<Map<String, dynamic>>(
        future: _serverInfo,
        builder: (context, result) {
          final info = result.data ?? const <String, dynamic>{};
          final snapshot = widget.snapshot;
          final serverSims = info['sims'];
          final sims = serverSims is List && serverSims.isNotEmpty
              ? serverSims.whereType<Map>().toList()
              : snapshot?.sims ?? const <Map<String, dynamic>>[];
          final department = info['departamento'];

          return ListView(
            padding: const EdgeInsets.all(16),
            children: [
              if (result.hasError)
                const Card(
                  color: Color(0xFFFFF7ED),
                  child: Padding(
                    padding: EdgeInsets.all(14),
                    child: Text(
                      'No se pudo consultar la asignación del servidor. '
                      'Se muestran los datos disponibles en el teléfono.',
                    ),
                  ),
                ),
              _InfoSection(
                title: 'Equipo',
                icon: Icons.phone_android_rounded,
                rows: [
                  _InfoRow(
                    'Modelo',
                    _value(info['modelo'] ?? snapshot?.modelo),
                  ),
                  _InfoRow(
                    'Número de serie',
                    _value(info['serial'] ?? snapshot?.serial),
                  ),
                  _InfoRow(
                    'IMEI 1',
                    _value(info['imei_1'] ?? snapshot?.imei1),
                  ),
                  _InfoRow(
                    'IMEI 2',
                    _value(info['imei_2'] ?? snapshot?.imei2),
                  ),
                  _InfoRow('Departamento', _value(department)),
                ],
              ),
              const SizedBox(height: 12),
              _InfoSection(
                title: 'SIM',
                icon: Icons.sim_card_rounded,
                rows: sims.isEmpty
                    ? const [_InfoRow('Estado', 'No hay SIM registrada')]
                    : [
                        for (var index = 0; index < sims.length; index++) ...[
                          if (index > 0) const _InfoDivider(),
                          _InfoRow(
                            'Ranura',
                            _value(
                              sims[index]['slot'] is num
                                  ? (sims[index]['slot'] as num).toInt() + 1
                                  : index + 1,
                            ),
                          ),
                          _InfoRow(
                              'Número',
                              _value(
                                sims[index]['numero_telefonico'] ??
                                    sims[index]['numero'],
                              )),
                          _InfoRow('ICCID', _value(sims[index]['iccid'])),
                        ],
                      ],
              ),
              if (result.connectionState == ConnectionState.waiting)
                const Padding(
                  padding: EdgeInsets.all(16),
                  child: Center(child: CircularProgressIndicator()),
                ),
            ],
          );
        },
      ),
    );
  }
}

class _InfoSection extends StatelessWidget {
  const _InfoSection({
    required this.title,
    required this.icon,
    required this.rows,
  });

  final String title;
  final IconData icon;
  final List<Widget> rows;

  @override
  Widget build(BuildContext context) {
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(icon, color: Theme.of(context).colorScheme.primary),
                const SizedBox(width: 8),
                Text(
                  title,
                  style: Theme.of(context).textTheme.titleMedium?.copyWith(
                        fontWeight: FontWeight.w800,
                      ),
                ),
              ],
            ),
            const SizedBox(height: 10),
            ...rows,
          ],
        ),
      ),
    );
  }
}

class _InfoRow extends StatelessWidget {
  const _InfoRow(this.label, this.value);

  final String label;
  final String value;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 7),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: 120,
            child: Text(
              label,
              style: const TextStyle(color: Color(0xFF64748B)),
            ),
          ),
          Expanded(
            child: SelectableText(
              value,
              style: const TextStyle(fontWeight: FontWeight.w700),
            ),
          ),
        ],
      ),
    );
  }
}

class _InfoDivider extends StatelessWidget {
  const _InfoDivider();

  @override
  Widget build(BuildContext context) => const Divider(height: 12);
}
