import 'package:google_mlkit_text_recognition/google_mlkit_text_recognition.dart';
import 'package:image_picker/image_picker.dart';

class IdentityOcrResult {
  const IdentityOcrResult({
    required this.serialCandidates,
    required this.iccidCandidates,
  });

  final List<String> serialCandidates;
  final List<String> iccidCandidates;
}

class IdentityOcrService {
  static final _iccidLabel = RegExp(r'\bICCID\b', caseSensitive: false);
  static final _serialLabel = RegExp(
    r'\b(?:S\s*[/\\]\s*N|S\.?\s*N\.?|SERIAL(?:\s+(?:NO\.?|NUMBER))?|'
    r'N[ÚU]MERO\s+DE\s+SERIE|SERIE)\b',
    caseSensitive: false,
  );

  Future<IdentityOcrResult> scanImages(List<XFile> images) async {
    final recognizer = TextRecognizer(script: TextRecognitionScript.latin);
    final serials = <String>{};
    final iccids = <String>{};
    try {
      for (final image in images) {
        final recognized = await recognizer.processImage(
          InputImage.fromFilePath(image.path),
        );
        final parsed = parseText(recognized.text);
        serials.addAll(parsed.serialCandidates);
        iccids.addAll(parsed.iccidCandidates);
      }
    } finally {
      await recognizer.close();
    }

    return IdentityOcrResult(
      serialCandidates: serials.toList(),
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
    final iccids = <String>{};

    for (var index = 0; index < lines.length; index++) {
      final line = lines[index];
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

    return IdentityOcrResult(
      serialCandidates: serials.toList(),
      iccidCandidates: iccids.toList(),
    );
  }

  static String _digits(String value) => value.replaceAll(RegExp(r'\D'), '');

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
