import 'package:flutter/material.dart';
import 'package:image_picker/image_picker.dart';

import '../services/identity_ocr_service.dart';

class CaptureIdentityDialog extends StatefulWidget {
  const CaptureIdentityDialog({
    super.key,
    required this.deviceUuid,
    required this.simTargets,
  });

  final String deviceUuid;
  final Map<String, Map<String, dynamic>> simTargets;

  @override
  State<CaptureIdentityDialog> createState() => _CaptureIdentityDialogState();
}

class _CaptureIdentityDialogState extends State<CaptureIdentityDialog> {
  static const _maximumImages = 5;

  final _picker = ImagePicker();
  final _ocr = IdentityOcrService();
  final List<XFile> _images = [];
  List<String> _serialCandidates = [];
  List<String> _iccidCandidates = [];
  final Map<String, String> _slotSelections = {};
  String _serialSelection = '';
  String? _message;
  bool _isScanning = false;

  List<int> get _availableSlots {
    final slots = widget.simTargets.values
        .map((target) => target['slot'])
        .whereType<int>()
        .toSet();
    slots.addAll([0, 1]);
    return slots.toList()..sort();
  }

  Future<void> _pickImages() async {
    final remaining = _maximumImages - _images.length;
    if (remaining <= 0) return;
    try {
      final selected = await _picker.pickMultiImage(limit: remaining);
      if (selected.isEmpty || !mounted) return;
      setState(() {
        _images.addAll(selected.take(remaining));
        _message = null;
        _serialCandidates = [];
        _iccidCandidates = [];
        _slotSelections.clear();
        _serialSelection = '';
      });
    } catch (error) {
      debugPrint('No se pudieron elegir capturas para OCR: $error');
      if (mounted) {
        setState(() {
          _message = 'No se pudieron abrir las capturas del teléfono.';
        });
      }
    }
  }

  Future<void> _scanImages() async {
    if (_images.isEmpty || _isScanning) return;
    setState(() {
      _isScanning = true;
      _message = null;
    });
    try {
      final result = await _ocr.scanImages(_images);
      if (!mounted) return;
      setState(() {
        _serialCandidates = result.serialCandidates;
        _iccidCandidates = result.iccidCandidates;
        _serialSelection = result.serialCandidates.isEmpty
            ? ''
            : result.serialCandidates.first;
        _slotSelections
          ..clear()
          ..addEntries(
            result.iccidCandidates.asMap().entries.map(
                  (entry) => MapEntry(
                    entry.value,
                    _availableSlots[entry.key % _availableSlots.length]
                        .toString(),
                  ),
                ),
          );
        if (_serialCandidates.isEmpty && _iccidCandidates.isEmpty) {
          _message =
              'No se detectó serie ni ICCID. El código *#06# suele mostrar '
              'el IMEI; para ICCID usa la pantalla de estado de la SIM.';
        }
      });
    } catch (error) {
      debugPrint('No se pudieron leer las capturas con OCR: $error');
      if (mounted) {
        setState(() {
          _message =
              'No se pudieron leer las imágenes. Intenta con otra captura.';
        });
      }
    } finally {
      if (mounted) setState(() => _isScanning = false);
    }
  }

  void _save() {
    final sims = <Map<String, dynamic>>[];
    final usedSlots = <int>{};
    for (final iccid in _iccidCandidates) {
      final slot = int.tryParse(_slotSelections[iccid] ?? '');
      if (slot == null || !usedSlots.add(slot)) continue;
      final target =
          widget.simTargets.values.cast<Map<String, dynamic>?>().firstWhere(
                (item) => item?['slot'] == slot,
                orElse: () => null,
              );
      final simUuid =
          target?['sim_uuid'] as String? ?? 'sim-${widget.deviceUuid}-$slot';
      sims.add({
        'sim_uuid': simUuid,
        'slot': slot,
        'iccid': iccid,
      });
    }

    final serial = _serialSelection;
    if (serial.isEmpty && sims.isEmpty) {
      setState(() {
        _message = 'Selecciona un dato reconocido antes de guardar.';
      });
      return;
    }
    Navigator.of(context).pop({'serial': serial, 'sims': sims});
  }

  @override
  Widget build(BuildContext context) {
    final slots = _availableSlots;
    return AlertDialog(
      scrollable: true,
      insetPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
      title: const Text('Leer identificadores de capturas'),
      content: SizedBox(
        width: double.maxFinite,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text(
              'Elige hasta 5 capturas. El OCR se procesa en este teléfono; '
              'las imágenes no se suben.',
            ),
            const SizedBox(height: 8),
            const Text(
              'La pantalla *#06# normalmente muestra el IMEI, no el ICCID. '
              'Para leer el ICCID, captura Estado de SIM.',
              style: TextStyle(color: Color(0xFF64748B)),
            ),
            const SizedBox(height: 12),
            OutlinedButton.icon(
              onPressed: _isScanning || _images.length >= _maximumImages
                  ? null
                  : _pickImages,
              icon: const Icon(Icons.add_photo_alternate_outlined),
              label:
                  Text('Elegir capturas (${_images.length}/$_maximumImages)'),
            ),
            for (var index = 0; index < _images.length; index++)
              ListTile(
                dense: true,
                contentPadding: EdgeInsets.zero,
                leading: const Icon(Icons.image_outlined),
                title: Text(
                  _images[index].name,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
                trailing: IconButton(
                  tooltip: 'Quitar captura',
                  onPressed: _isScanning
                      ? null
                      : () => setState(() {
                            _images.removeAt(index);
                            _serialCandidates = [];
                            _iccidCandidates = [];
                            _slotSelections.clear();
                            _serialSelection = '';
                          }),
                  icon: const Icon(Icons.close_rounded),
                ),
              ),
            if (_images.isNotEmpty)
              SizedBox(
                width: double.infinity,
                child: FilledButton.tonalIcon(
                  onPressed: _isScanning ? null : _scanImages,
                  icon: _isScanning
                      ? const SizedBox(
                          width: 18,
                          height: 18,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : const Icon(Icons.document_scanner_outlined),
                  label: Text(_isScanning ? 'Leyendo...' : 'Leer capturas'),
                ),
              ),
            if (_serialCandidates.isNotEmpty) ...[
              const SizedBox(height: 12),
              DropdownButtonFormField<String>(
                initialValue: _serialSelection,
                isExpanded: true,
                decoration: const InputDecoration(labelText: 'Número de serie'),
                items: [
                  const DropdownMenuItem(value: '', child: Text('No cambiar')),
                  ..._serialCandidates.map(
                    (value) => DropdownMenuItem(
                      value: value,
                      child: Text(value, overflow: TextOverflow.ellipsis),
                    ),
                  ),
                ],
                onChanged: (value) =>
                    setState(() => _serialSelection = value ?? ''),
              ),
            ],
            for (final iccid in _iccidCandidates)
              Padding(
                padding: const EdgeInsets.only(top: 8),
                child: DropdownButtonFormField<String>(
                  initialValue: _slotSelections[iccid],
                  isExpanded: true,
                  decoration: InputDecoration(
                    labelText: 'ICCID reconocido: $iccid',
                  ),
                  items: slots
                      .map(
                        (slot) => DropdownMenuItem(
                          value: slot.toString(),
                          child: Text('Asignar a ranura ${slot + 1}'),
                        ),
                      )
                      .toList(),
                  onChanged: (value) => setState(() {
                    if (value != null) _slotSelections[iccid] = value;
                  }),
                ),
              ),
            if (_message != null) ...[
              const SizedBox(height: 8),
              Text(
                _message!,
                style: TextStyle(color: Theme.of(context).colorScheme.error),
              ),
            ],
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: _isScanning ? null : () => Navigator.of(context).pop(),
          child: const Text('Cancelar'),
        ),
        FilledButton(
          onPressed: _isScanning ||
                  (_serialCandidates.isEmpty && _iccidCandidates.isEmpty)
              ? null
              : _save,
          child: const Text('Guardar datos leídos'),
        ),
      ],
    );
  }
}
