import 'dart:io';
import 'dart:ui' as ui;
import 'package:flutter/rendering.dart';
import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:dicsa_operacion/app/finanzas/control/payment_control_model.dart';
import 'package:dicsa_operacion/app/finanzas/control/payment_control_repository.dart';
import 'package:dicsa_operacion/app/finanzas/control/payment_control_view.dart';
import 'package:dicsa_operacion/app/finanzas/finanzas_theme.dart';
import 'package:dicsa_operacion/app/shared/ui_contract_core/theme/area_theme_scope.dart';

class MemoryControl extends PaymentControlRepository {
  ControlPlan p;
  int writes = 0;
  bool fail = false;
  MemoryControl(this.p);
  @override
  Future<List<ControlPlan>> load() async {
    if (fail) throw StateError('offline');
    return [p];
  }

  @override
  Future<ControlPlan> save(ControlPlan plan, String reason) async {
    writes++;
    p = ControlPlan.fromJson(plan.toJson(), revision: p.revision + 1);
    return p;
  }
}

Widget app(PaymentControlRepository repo) => MaterialApp(
  theme: ThemeData.dark().copyWith(
    textTheme: ThemeData.dark().textTheme.apply(fontFamily: 'Roboto'),
  ),
  home: AreaThemeScope(
    tokens: finanzasAreaTokens,
    child: Scaffold(
      body: Padding(
        padding: const EdgeInsets.all(16),
        child: PaymentControlView(repository: repo),
      ),
    ),
  ),
);
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() async {
    final loader = FontLoader('Roboto');
    loader.addFont(
      Future.value(
        ByteData.sublistView(
          await File('assets/fonts/Roboto-Regular.ttf').readAsBytes(),
        ),
      ),
    );
    await loader.load();
  });
  test('save uses exactly one isolated endpoint and passes revision', () async {
    final requests = <http.Request>[];
    final p = ControlPlan(
      id: 'test',
      name: 'Test',
      start: '2026-01-01',
      end: '2026-12-31',
    );
    final client = SupabaseClient(
      'https://test.invalid',
      'fake',
      httpClient: MockClient((request) async {
        requests.add(request);
        return http.Response(
          jsonEncode({'document': p.toJson(), 'revision': 1}),
          200,
          headers: {'content-type': 'application/json'},
          request: request,
        );
      }),
    );
    final saved = await PaymentControlRepository(
      client: client,
    ).save(p, 'Motivo');
    expect(saved.revision, 1);
    expect(requests.length, 1);
    expect(
      requests.single.url.path,
      '/rest/v1/rpc/finanzas_save_payment_control',
    );
    expect(jsonDecode(requests.single.body)['p_expected_revision'], 0);
    await client.dispose();
  });
  testWidgets('daily control edits internally; escape cancels without write', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(1440, 1000));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final day = controlDate(DateTime.now());
    final repo = MemoryControl(
      ControlPlan(
        id: 'test',
        name: 'Control prueba',
        start: '2020-01-01',
        end: '2030-12-31',
        opening: const {'BANCO': 10000000, 'BOVEDA': 0, 'CAJA': 0},
        floors: const {'BANCO': 0},
        entries: [
          ControlEntry(
            id: 'p',
            date: day,
            kind: 'PAGO',
            category: 'REZAGO',
            name: 'AVON',
            channel: 'BANCO',
            amount: 100000,
          ),
        ],
      ),
    );
    await tester.pumpWidget(app(repo));
    await tester.pumpAndSettle();
    expect(find.textContaining('AVON'), findsOneWidget);
    await tester.tap(find.text('Registrar pago aquí'));
    await tester.pumpAndSettle();
    expect(find.text('Registrar sólo aquí'), findsOneWidget);
    await tester.enterText(
      find.widgetWithText(TextField, 'Comprobante / referencia / motivo'),
      'Transferencia verificada',
    );
    await tester.tap(find.text('Registrar sólo aquí'));
    await tester.pumpAndSettle();
    expect(repo.writes, 1);
    expect(repo.p.entries.single.status, 'COMPLETO');
    await tester.tap(find.text('Editar'));
    await tester.pumpAndSettle();
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect(repo.writes, 1);
    await tester.tap(find.text('Corregir último registro'));
    await tester.pumpAndSettle();
    await tester.enterText(
      find.widgetWithText(TextField, 'Motivo de la corrección'),
      'Captura incorrecta',
    );
    await tester.tap(find.text('Corregir sólo el control'));
    await tester.pumpAndSettle();
    expect(repo.writes, 2);
    expect(repo.p.entries.single.pending, 100000);
    expect(tester.takeException(), null);
    await tester.pumpWidget(const SizedBox());
  });
  testWidgets('report template fits desktop and compact control', (
    tester,
  ) async {
    final p = ControlPlan.fromJson(
      jsonDecode(
        File('assets/budgets/payment_control_2027.json').readAsStringSync(),
      ),
    );
    final repo = MemoryControl(p);
    final key = GlobalKey();
    for (final size in [const Size(1440, 1050), const Size(1000, 760)]) {
      await tester.binding.setSurfaceSize(size);
      await tester.pumpWidget(RepaintBoundary(key: key, child: app(repo)));
      await tester.pumpAndSettle();
      expect(tester.takeException(), null);
      expect(find.text('Pagos programados'), findsOneWidget);
      expect(find.text('Consultar Finanzas'), findsNothing);
      await tester.tap(find.text('Ver disponibilidad y proyección'));
      await tester.pumpAndSettle();
      expect(find.text('Disponibilidad por ubicación'), findsOneWidget);
      await tester.tap(find.byType(SwitchListTile));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Cerrar'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Más opciones'));
      await tester.pumpAndSettle();
      expect(find.text('Consultar Finanzas'), findsOneWidget);
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      expect(repo.writes, 0);
      expect(tester.takeException(), null);
      if (size.width == 1440 &&
          Platform.environment['DICSA_CONTROL_SCREENSHOT'] != null) {
        await tester.runAsync(() async {
          final image =
              await (key.currentContext!.findRenderObject()
                      as RenderRepaintBoundary)
                  .toImage();
          final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
          await File(
            Platform.environment['DICSA_CONTROL_SCREENSHOT']!,
          ).writeAsBytes(bytes!.buffer.asUint8List());
          image.dispose();
        });
      }
    }
    await tester.pumpWidget(const SizedBox());
    await tester.binding.setSurfaceSize(null);
  });
  testWidgets('load failure is explicit, never presented as zero budget', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(1200, 800));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final repo = MemoryControl(
      const ControlPlan(
        id: 'test',
        name: 'Test',
        start: '2026-01-01',
        end: '2026-12-31',
      ),
    )..fail = true;
    await tester.pumpWidget(app(repo));
    await tester.pumpAndSettle();
    expect(find.textContaining('No se pudo leer el control'), findsOneWidget);
    expect(tester.takeException(), null);
    await tester.pumpWidget(const SizedBox());
  });
}
