import 'package:agente_cfe/main.dart';
import 'package:agente_cfe/widgets/capture_identity_dialog.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets('capture dialog has no manual fields and shows image limit',
      (WidgetTester tester) async {
    await tester.pumpWidget(
      const MaterialApp(
        home: Scaffold(
          body: CaptureIdentityDialog(
            deviceUuid: 'test-device',
            simTargets: {},
          ),
        ),
      ),
    );

    expect(find.byType(TextField), findsNothing);
    expect(find.text('Seleccionar capturas · 0/4'), findsOneWidget);
    expect(find.text('Leer capturas'), findsOneWidget);
  });

  // Comprueba que la pantalla raíz y su estado básico se construyen correctamente.
  testWidgets('Agente CFE app loads', (WidgetTester tester) async {
    await tester.pumpWidget(const AgenteCfeApp());

    expect(find.text('Agente CFE'), findsOneWidget);
    expect(find.text('Estado del dispositivo'), findsOneWidget);
  });
}
