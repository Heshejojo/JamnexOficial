import 'package:agente_cfe/services/identity_ocr_service.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('extracts serial, both IMEIs, and ICCID from labelled text', () {
    final result = IdentityOcrService.parseText(
      'S/N: NLS123456\nIMEI (SIM 1): 123456789012345\n'
      'IMEI (SIM 2): 543210987654321\n'
      'ICCID (SIM 1): 8952020320430379646',
    );

    expect(result.serialCandidates, ['NLS123456']);
    expect(result.imei1Candidates, ['123456789012345']);
    expect(result.imei2Candidates, ['543210987654321']);
    expect(result.iccidCandidates, ['8952020320430379646']);
  });

  test('reads unnumbered IMEI labels in order and does not treat them as ICCID',
      () {
    final result = IdentityOcrService.parseText(
      'IMEI: 123456789012345\nIMEI: 543210987654321',
    );

    expect(result.imei1Candidates, ['123456789012345']);
    expect(result.imei2Candidates, ['543210987654321']);
    expect(result.iccidCandidates, isEmpty);
    expect(result.serialCandidates, isEmpty);
  });

  test('reads values on the line after their labels', () {
    final result = IdentityOcrService.parseText(
      'Número de serie:\nNLS123456\nIMEI 1\n123456789012345\n'
      'ICCID\n8952020320430379646',
    );

    expect(result.serialCandidates, ['NLS123456']);
    expect(result.imei1Candidates, ['123456789012345']);
    expect(result.iccidCandidates, ['8952020320430379646']);
  });

  test('reads compact IMEI labels and IMEIs split across OCR lines', () {
    final result = IdentityOcrService.parseText(
      'IMEI1\n49015420\n3237518\nIMEI2: 356938035643809',
    );

    expect(result.imei1Candidates, ['490154203237518']);
    expect(result.imei2Candidates, ['356938035643809']);
  });

  test('detects an unlabelled IMEI by its checksum', () {
    final result = IdentityOcrService.parseText('490154203237518');

    expect(result.imei1Candidates, ['490154203237518']);
  });

  test('reads the IMEI when the SIM slot label is on a separate line', () {
    final result = IdentityOcrService.parseText(
      'IMEI\nSIM slot 1\n490154203237518\n'
      'ICCID\n8952020320430379646',
    );

    expect(result.imei1Candidates, ['490154203237518']);
    expect(result.iccidCandidates, ['8952020320430379646']);
  });

  test('recovers a labelled IMEI when OCR adds one digit', () {
    final result = IdentityOcrService.parseText('IMEI 1: 1490154203237518');

    expect(result.imei1Candidates, ['490154203237518']);
  });

  test('reads Spanish SIM-slot IMEI labels with slash-separated OCR suffixes',
      () {
    final result = IdentityOcrService.parseText(
      'IMEI (ranura de SIM 1) (principal)\n867702072711982 / 25\n'
      'IMEI (ranura de SIM 2)\n867702072711990 / 25',
    );

    expect(result.imei1Candidates, ['867702072711982']);
    expect(result.imei2Candidates, ['867702072711990']);
  });
}
