import 'package:agente_cfe/services/identity_ocr_service.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('extracts labelled serial and ICCID but ignores the IMEI value', () {
    final result = IdentityOcrService.parseText(
      'S/N: NLS123456\nIMEI (SIM 1): 123456789012345\n'
      'ICCID (SIM 1): 8952020320430379646',
    );

    expect(result.serialCandidates, ['NLS123456']);
    expect(result.iccidCandidates, ['8952020320430379646']);
  });

  test('does not treat an IMEI screenshot as an ICCID', () {
    final result = IdentityOcrService.parseText(
      'IMEI 1: 123456789012345\nIMEI 2: 543210987654321',
    );

    expect(result.iccidCandidates, isEmpty);
    expect(result.serialCandidates, isEmpty);
  });

  test('reads values on the line after their labels', () {
    final result = IdentityOcrService.parseText(
      'Número de serie:\nNLS123456\nICCID\n8952020320430379646',
    );

    expect(result.serialCandidates, ['NLS123456']);
    expect(result.iccidCandidates, ['8952020320430379646']);
  });
}
