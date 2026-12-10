import 'package:google_mlkit_text_recognition/google_mlkit_text_recognition.dart';
import 'package:image_picker/image_picker.dart';

class IdentityOcrResult {
  const IdentityOcrResult({
    required this.serialCandidates,
    required this.imei1Candidates,
    required this.imei2Candidates,
    required this.iccidCandidates,
  });

  final List<String> serialCandidates;
  final List<String> imei1Candidates;
  final List<String> imei2Candidates;
  final List<String> iccidCandidates;
}

class IdentityOcrService {
  static final _iccidLabel = RegExp(r'\bICCID\b', caseSensitive: false);
  static final _imeiLabel = RegExp(
    r'\bIME[1I][12]\b|\bIME[1I]\b',
    caseSensitive: false,
  );
  static final _imeiSlotLabel = RegExp(
    r'\bIME[1I]\s*([12])\b|\bSIM(?:\s*SLOT)?\s*([12])\b',
    caseSensitive: false,
  );
  static final _serialLabel = RegExp(
    r'\b(?:S\s*[/\\]\s*N|S\.?\s*N\.?|SERIAL(?:\s+(?:NO\.?|NUMBER))?|'
    r'N[ÚU]MERO\s+DE\s+SERIE|SERIE)\b',
    caseSensitive: false,
  );

  Future<IdentityOcrResult> scanImages(List<XFile> images) async {
    final recognizer = TextRecognizer(script: TextRecognitionScript.latin);
    final serials = <String>{};
    final imei1s = <String>{};
    final imei2s = <String>{};
    final iccids = <String>{};
    try {
      for (final image in images) {
        final recognized = await recognizer.processImage(
          InputImage.fromFilePath(image.path),
        );
        final parsed = parseText(recognized.text);
        serials.addAll(parsed.serialCandidates);
        imei1s.addAll(parsed.imei1Candidates);
        imei2s.addAll(parsed.imei2Candidates);
        iccids.addAll(parsed.iccidCandidates);
      }
    } finally {
      await recognizer.close();
    }

    return IdentityOcrResult(
      serialCandidates: serials.toList(),
      imei1Candidates: imei1s.toList(),
      imei2Candidates: imei2s.toList(),
      iccidCandidates: iccids.toList(),
    );
  }

  static IdentityOcrResult parseText(String text) {
    final lines = text
        .split(RegExp(r'[\r\n]+'))
        .map((line) => line.trim())
        .where((line) => line.isNotEmpty)
        .toList();
    final serials = <String>{};
    final imei1s = <String>{};
    final imei2s = <String>{};
    final iccids = <String>{};
    var unlabelledImeiCount = 0;

    for (var index = 0; index < lines.length; index++) {
      final line = lines[index];
      final imeiLabel = _imeiLabel.firstMatch(line);
      if (imeiLabel != null) {
        final slotLabel = _imeiSlotLabel.firstMatch(line);
        final explicitSlot = slotLabel?.group(1) ?? slotLabel?.group(2);
        final imeiSlot =
            explicitSlot ?? (unlabelledImeiCount++ == 0 ? '1' : '2');
        final separator = line.indexOf(RegExp(r'[:=]'));
        var value = separator >= 0
            ? line.substring(separator + 1)
            : line
                .substring(imeiLabel.end)
                .replaceAll(RegExp(r'\([^)]*\)'), '')
                .replaceFirst(RegExp(r'^\s*[12]\b'), '');
        var digits = _digits(value);
        if (digits.length != 15) {
          for (var next = index + 1;
              next < lines.length && digits.length < 15;
              next++) {
            if (_hasIdentifierLabel(lines[next]) ||
                !_isNumericLine(lines[next])) {
              break;
            }
            digits += _digits(lines[next]);
          }
        }
        if (digits.length == 15) {
          (imeiSlot == '2' ? imei2s : imei1s).add(digits);
        }
        continue;
      }

      if (_iccidLabel.hasMatch(line)) {
        final label = _iccidLabel.firstMatch(line)!;
        var value = line.substring(label.end);
        value = value
            .replaceFirst(RegExp(r'^\s*\([^)]*\)\s*'), '')
            .replaceFirst(RegExp(r'^\s*[:#=\-]\s*'), '');
        var digits = _digits(value);
        if (digits.length < 19 && index + 1 < lines.length) {
          digits += _digits(lines[index + 1]);
        }
        if (digits.startsWith('89') &&
            digits.length >= 19 &&
            digits.length <= 20) {
          iccids.add(digits);
        }
        continue;
      }

      if (_serialLabel.hasMatch(line) &&
          !RegExp(r'\b(?:IMEI|ICCID)\b', caseSensitive: false).hasMatch(line)) {
        final label = _serialLabel.firstMatch(line)!;
        var value = line
            .substring(label.end)
            .replaceFirst(RegExp(r'^\s*\([^)]*\)\s*'), '');
        var candidate = _serialValue(value);
        if (candidate.isEmpty && index + 1 < lines.length) {
          candidate = _serialValue(lines[index + 1]);
        }
        if (candidate.length >= 4 && candidate.length <= 32) {
          serials.add(candidate);
        }
      }
    }

    for (final candidate in _unlabelledImeiCandidates(lines)) {
      if (imei1s.contains(candidate) || imei2s.contains(candidate)) continue;
      if (imei1s.isEmpty) {
        imei1s.add(candidate);
      } else if (imei2s.isEmpty) {
        imei2s.add(candidate);
      }
    }

    return IdentityOcrResult(
      serialCandidates: serials.toList(),
      imei1Candidates: imei1s.toList(),
      imei2Candidates: imei2s.toList(),
      iccidCandidates: iccids.toList(),
    );
  }

  static String _digits(String value) => value.replaceAll(RegExp(r'\D'), '');

  static bool _hasIdentifierLabel(String line) =>
      _imeiLabel.hasMatch(line) ||
      _iccidLabel.hasMatch(line) ||
      _serialLabel.hasMatch(line);

  static bool _isNumericLine(String line) =>
      RegExp(r'^[\d\s.,\-()]+$').hasMatch(line) && _digits(line).isNotEmpty;

  static List<String> _unlabelledImeiCandidates(List<String> lines) {
    final candidates = <String>{};
    for (var index = 0; index < lines.length; index++) {
      if (!_isNumericLine(lines[index])) continue;
      var digits = _digits(lines[index]);
      for (var next = index + 1;
          digits.length < 15 &&
              next < lines.length &&
              _isNumericLine(lines[next]);
          next++) {
        digits += _digits(lines[next]);
      }
      if (digits.length == 15 && _hasValidImeiChecksum(digits)) {
        candidates.add(digits);
      }
    }
    return candidates.toList();
  }

  static bool _hasValidImeiChecksum(String imei) {
    var sum = 0;
    for (var index = 0; index < imei.length; index++) {
      var digit = int.parse(imei[imei.length - index - 1]);
      if (index.isOdd) {
        digit *= 2;
        if (digit > 9) digit -= 9;
      }
      sum += digit;
    }
    return sum % 10 == 0;
  }

  static String _serialValue(String value) {
    final cleaned = value
        .replaceFirst(RegExp(r'^\s*[:#=\-]\s*'), '')
        .replaceAll(RegExp(r'[^A-Za-z0-9_-]'), '');
    if (cleaned.toUpperCase().startsWith('IMEI') ||
        cleaned.toUpperCase().startsWith('ICCID')) {
      return '';
    }
    return cleaned;
  }
}
