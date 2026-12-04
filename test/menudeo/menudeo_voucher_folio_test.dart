import 'dart:convert';
import 'dart:io';

import 'package:dicsa_operacion/app/menudeo/menudeo_cash_taxonomy_store.dart';
import 'package:dicsa_operacion/app/menudeo/menudeo_deposits_expenses_page.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final requests = <http.Request>[];
  final receipts = <String, Map<String, dynamic>>{};
  final sequences = <String, int>{};
  var loseReply = false;
  var failSequence = false;
  var duplicate = false;
  var saves = 0;

  setUpAll(() async {
    await (FontLoader('Roboto')..addFont(
          File(
            'assets/fonts/Roboto-Regular.ttf',
          ).readAsBytes().then(ByteData.sublistView),
        ))
        .load();
    SharedPreferences.setMockInitialValues({});
    await Supabase.initialize(
      url: 'https://menudeo-voucher-test.invalid',
      anonKey: 'test-only',
      debug: false,
      authOptions: const FlutterAuthClientOptions(
        autoRefreshToken: false,
        detectSessionInUri: false,
        localStorage: EmptyLocalStorage(),
      ),
      httpClient: MockClient((request) async {
        requests.add(request);
        final table = request.url.pathSegments.last;
        dynamic response = <dynamic>[];
        var status = 200;
        if (table == 'men_next_cash_voucher_folio') {
          if (failSequence) {
            status = 403;
            response = {'code': '42501', 'message': 'Permission denied'};
          } else {
            final kind = jsonDecode(request.body)['p_voucher_type'] as String;
            response = sequences[kind]! + 1;
          }
        } else if (table == 'men_create_cash_voucher') {
          final body = jsonDecode(request.body) as Map<String, dynamic>;
          final requestId = body['p_request_id'] as String;
          final voucher = body['p_voucher'] as Map<String, dynamic>;
          if (duplicate) {
            status = 409;
            response = {
              'code': '23505',
              'message': 'men_cash_vouchers_type_folio_uidx',
            };
          } else {
            if (!receipts.containsKey(requestId)) {
              saves++;
              final kind = voucher['voucher_type'] as String;
              final folio = voucher['folio'] ?? '${sequences[kind]! + 1}';
              if (voucher['folio'] == null || kind == 'expense') {
                sequences[kind] = int.parse(folio as String);
              }
              receipts[requestId] = {'id': 'saved-$saves', 'folio': folio};
              if (loseReply) {
                loseReply = false;
                throw http.ClientException('Response lost after commit');
              }
            }
            response = receipts[requestId];
          }
        }
        return http.Response(
          jsonEncode(response),
          status,
          headers: {'content-type': 'application/json'},
          request: request,
        );
      }),
    );
    final catalog = MenudeoCashTaxonomyStore.instance;
    await catalog.ensureLoaded();
    catalog.value = [
      for (final type in MenudeoCashMovementType.values)
        MenudeoCashRubricDefinition(
          movementType: type,
          label: 'RUBRO PRUEBA',
          concepts: const [
            MenudeoCashConceptDefinition(id: 'test', label: 'CONCEPTO PRUEBA'),
          ],
        ),
    ];
    catalog.depositPeople.value = ['PERSONA PRUEBA'];
    catalog.expensePeople.value = ['PERSONA PRUEBA'];
  });
  tearDownAll(() => Supabase.instance.dispose());
  setUp(() {
    requests.clear();
    receipts.clear();
    sequences
      ..clear()
      ..addAll({'deposit': 1009, 'expense': 20927});
    loseReply = false;
    failSequence = false;
    duplicate = false;
    saves = 0;
  });

  Finder field(String hint) => find.byWidgetPredicate(
    (w) => w is TextField && w.decoration?.hintText == hint,
  );
  List<http.Request> creations() => requests
      .where((r) => r.url.path.endsWith('/men_create_cash_voucher'))
      .toList();
  Future<void> openPage(WidgetTester tester) async {
    tester.view.physicalSize = const Size(1920, 1200);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(
      const MaterialApp(home: MenudeoDepositsExpensesPage(instantOpen: true)),
    );
    await tester.pumpAndSettle();
  }

  Future<void> openNew(WidgetTester tester, String kind) async {
    await tester.tap(find.text('Nuevo voucher'));
    await tester.pumpAndSettle();
    if (kind == 'deposit') {
      await tester.tap(find.text('Depósito'));
      await tester.pumpAndSettle();
    }
  }

  Future<void> fillLine(WidgetTester tester) async {
    await tester.tap(find.text('Seleccionar concepto'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('CONCEPTO PRUEBA').last);
    await tester.pumpAndSettle();
    await tester.enterText(field('0.00'), '100');
    await tester.pumpAndSettle();
  }

  for (final kind in ['deposit', 'expense']) {
    testWidgets('$kind uses confirmed server folio after a concurrent save', (
      tester,
    ) async {
      await openPage(tester);
      await openNew(tester, kind);
      final suggested = '${sequences[kind]! + 1}';
      expect(
        tester.widget<TextField>(field('Folio')).controller!.text,
        suggested,
      );
      await fillLine(tester);
      sequences[kind] = sequences[kind]! + 1; // Another cashier saves first.
      final confirmed = '${sequences[kind]! + 1}';
      await tester.tap(find.text('Guardar voucher'));
      await tester.pumpAndSettle();
      expect(saves, 1);
      final body = jsonDecode(creations().single.body) as Map;
      expect(body['p_voucher']['folio'], isNull);
      expect(body['p_voucher']['voucher_type'], kind);
      expect((body['p_lines'] as List).single['amount'], 100);
      expect(
        tester.widget<TextField>(field('Folio')).controller!.text,
        confirmed,
      );
      expect(find.text('Imprimir voucher'), findsOneWidget);
      // An edit of the saved voucher retains its ID/folio, without allocating.
      await tester.tap(find.text('Guardar y cerrar'));
      await tester.pumpAndSettle();
      expect(creations(), hasLength(1));
      final update = requests.singleWhere((r) => r.method == 'PATCH');
      expect(update.url.queryParameters['id'], 'eq.saved-1');
      expect(jsonDecode(update.body)['folio'], confirmed);
      expect(tester.takeException(), isNull);
    });

    testWidgets('$kind retries a lost response using the same request ID', (
      tester,
    ) async {
      await openPage(tester);
      await openNew(tester, kind);
      await fillLine(tester);
      loseReply = true;
      await tester.tap(find.text('Guardar voucher'));
      await tester.pumpAndSettle();
      expect(saves, 1);
      expect(find.text('Guardar voucher'), findsOneWidget);
      await tester.tap(find.text('Guardar voucher'));
      await tester.pumpAndSettle();
      expect(saves, 1);
      expect(creations(), hasLength(2));
      expect(creations()[0].body, creations()[1].body);
      expect(
        tester.widget<TextField>(field('Folio')).controller!.text,
        receipts.values.single['folio'],
      );
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('high manual deposit leaves the automatic series at 1010', (
    tester,
  ) async {
    await openPage(tester);
    await openNew(tester, 'deposit');
    expect(tester.widget<TextField>(field('Folio')).controller!.text, '1010');
    await fillLine(tester);
    await tester.enterText(field('Folio'), '100077');
    await tester.tap(find.text('Guardar voucher'));
    await tester.pumpAndSettle();
    expect(tester.widget<TextField>(field('Folio')).controller!.text, '100077');
    await tester.tap(find.text('Cancelar'));
    await tester.pumpAndSettle();
    await openNew(tester, 'deposit');
    expect(tester.widget<TextField>(field('Folio')).controller!.text, '1010');
  });

  testWidgets('manual folio is retained and duplicates do not allocate', (
    tester,
  ) async {
    await openPage(tester);
    await openNew(tester, 'deposit');
    await fillLine(tester);
    await tester.enterText(field('Folio'), '1234');
    duplicate = true;
    await tester.tap(find.text('Guardar voucher'));
    await tester.pumpAndSettle();
    expect(jsonDecode(creations().single.body)['p_voucher']['folio'], '1234');
    expect(saves, 0);
    expect(tester.widget<TextField>(field('Folio')).controller!.text, '1234');
    expect(
      find.textContaining('Ya existe un depósito con el folio 1234'),
      findsOneWidget,
    );
  });

  testWidgets(
    'sequence failure blocks new form instead of suggesting an old folio',
    (tester) async {
      await openPage(tester);
      failSequence = true;
      await tester.tap(find.text('Nuevo voucher'));
      await tester.pumpAndSettle();
      expect(field('Folio'), findsNothing);
      expect(
        find.textContaining('No se pudo consultar el consecutivo'),
        findsOneWidget,
      );
      expect(creations(), isEmpty);
    },
  );
}
