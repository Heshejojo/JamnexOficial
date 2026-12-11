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
  static const _maximumImages = 4;

  final _picker = ImagePicker();
  final _ocr = IdentityOcrService();
  final List<XFile> _images = [];
  List<String> _serialCandidates = [];
  List<String> _imei1Candidates = [];
  List<String> _imei2Candidates = [];
  List<String> _iccidCandidates = [];
  final Map<String, String> _slotSelections = {};
  String _serialSelection = '';
  String _imei1Selection = '';
  String _imei2Selection = '';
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
        _imei1Candidates = [];
        _imei2Candidates = [];
        _iccidCandidates = [];
        _slotSelections.clear();
        _serialSelection = '';
        _imei1Selection = '';
        _imei2Selection = '';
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
        _imei1Candidates = result.imei1Candidates;
        _imei2Candidates = result.imei2Candidates;
        _iccidCandidates = result.iccidCandidates;
        _serialSelection = result.serialCandidates.isEmpty
            ? ''
            : result.serialCandidates.first;
        _imei1Selection =
            result.imei1Candidates.isEmpty ? '' : result.imei1Candidates.first;
        _imei2Selection =
            result.imei2Candidates.isEmpty ? '' : result.imei2Candidates.first;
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
        if (_serialCandidates.isEmpty &&
            _imei1Candidates.isEmpty &&
            _imei2Candidates.isEmpty &&
            _iccidCandidates.isEmpty) {
          _message =
              'No se detectaron datos. Usa *#06# para IMEI y Estado de SIM para ICCID.';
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
    final imei1 = _imei1Selection;
    final imei2 = _imei2Selection;
    if (serial.isEmpty && imei1.isEmpty && imei2.isEmpty && sims.isEmpty) {
      setState(() {
        _message = 'Selecciona un dato reconocido antes de guardar.';
      });
      return;
    }
    Navigator.of(context).pop({
      'serial': serial,
      'imei_1': imei1,
      'imei_2': imei2,
      'sims': sims,
    });
  }

  Widget _identifierPicker({
    required String label,
    required List<String> candidates,
    required String selection,
    required ValueChanged<String?> onChanged,
  }) {
    if (candidates.isEmpty) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.only(top: 8),
      child: DropdownButtonFormField<String>(
        initialValue: selection,
        isExpanded: true,
        decoration: InputDecoration(labelText: label),
        items: [
          const DropdownMenuItem(value: '', child: Text('No cambiar')),
          ...candidates.map(
            (value) => DropdownMenuItem(
              value: value,
              child: Text(value, overflow: TextOverflow.ellipsis),
            ),
          ),
        ],
        onChanged: onChanged,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final slots = _availableSlots;
    return AlertDialog(
      scrollable: true,
      insetPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
      title: const Text('Leer capturas'),
      content: SizedBox(
        width: double.maxFinite,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              'Selecciona hasta $_maximumImages capturas.',
              style: Theme.of(context).textTheme.bodyMedium,
            ),
            const SizedBox(height: 8),
            const Text(
              '*#06# para IMEI · Estado de SIM para ICCID',
              style: TextStyle(color: Color(0xFF64748B), fontSize: 13),
            ),
            const SizedBox(height: 12),
            OutlinedButton.icon(
              onPressed: _isScanning || _images.length >= _maximumImages
                  ? null
                  : _pickImages,
              icon: const Icon(Icons.add_photo_alternate_outlined),
              label: Text(
                  'Seleccionar capturas · ${_images.length}/$_maximumImages'),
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
                            _imei1Candidates = [];
                            _imei2Candidates = [];
                            _iccidCandidates = [];
                            _slotSelections.clear();
                            _serialSelection = '';
                            _imei1Selection = '';
                            _imei2Selection = '';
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
              _identifierPicker(
                label: 'Número de serie',
                candidates: _serialCandidates,
                selection: _serialSelection,
                onChanged: (value) =>
                    setState(() => _serialSelection = value ?? ''),
              ),
            ],
            _identifierPicker(
              label: 'IMEI 1',
              candidates: _imei1Candidates,
              selection: _imei1Selection,
              onChanged: (value) =>
                  setState(() => _imei1Selection = value ?? ''),
            ),
            _identifierPicker(
              label: 'IMEI 2',
              candidates: _imei2Candidates,
              selection: _imei2Selection,
              onChanged: (value) =>
                  setState(() => _imei2Selection = value ?? ''),
            ),
            if (_images.isNotEmpty &&
                _imei1Candidates.isEmpty &&
                _imei2Candidates.isEmpty)
              const Padding(
                padding: EdgeInsets.only(top: 8),
                child: Text(
                  'No se detectó el IMEI. Asegúrate de que la captura muestre la etiqueta y los 15 dígitos completos.',
                ),
              ),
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
                  (_serialCandidates.isEmpty &&
                      _imei1Candidates.isEmpty &&
                      _imei2Candidates.isEmpty &&
                      _iccidCandidates.isEmpty)
              ? null
              : _save,
          child: const Text('Guardar'),
        ),
      ],
    );
  }
}
