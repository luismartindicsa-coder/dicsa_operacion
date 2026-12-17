import 'dart:async';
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
  final savedRows = <Map<String, dynamic>>[];
  final savedLines = <Map<String, dynamic>>[];
  final openedPaths = <String>[];
  Completer<void>? refreshGate;
  Completer<void>? viewerGate;
  var opened = Completer<void>();
  var failRefresh = false;
  var failViewer = false;
  var failSave = false;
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
      url: 'https://menudeo-print-test.invalid',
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
          response = 1001;
        } else if (table == 'men_create_cash_voucher') {
          if (failSave) {
            status = 403;
            response = {'code': '42501', 'message': 'Save rejected'};
          } else {
            saves++;
            final body = jsonDecode(request.body) as Map<String, dynamic>;
            final row = body['p_voucher'] as Map<String, dynamic>;
            // Deliberately different from the suggested folio: another cashier
            // may have saved first. Printing must use the server's confirmation.
            final saved = {
              ...row,
              'id': 'saved-$saves',
              'folio': '${1016 + saves}',
            };
            savedRows.add(saved);
            for (final line in body['p_lines'] as List) {
              savedLines.add({
                ...line as Map<String, dynamic>,
                'voucher_id': saved['id'],
              });
            }
            response = {'id': saved['id'], 'folio': saved['folio']};
          }
        } else if (table == 'vw_men_cash_vouchers_grid') {
          final snapshot = savedRows.map((row) => Map.of(row)).toList();
          final shouldFail = saves > 0 && failRefresh;
          if (saves > 0) await refreshGate?.future;
          if (shouldFail) {
            status = 403;
            response = {'code': '42501', 'message': 'Refresh rejected'};
          } else {
            response = snapshot;
          }
        } else if (table == 'men_cash_voucher_lines') {
          response = savedLines;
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
    savedRows.clear();
    savedLines.clear();
    openedPaths.clear();
    refreshGate = null;
    viewerGate = null;
    opened = Completer<void>();
    failRefresh = false;
    failViewer = false;
    failSave = false;
    saves = 0;
  });
  tearDown(() {
    for (final path in openedPaths) {
      final file = File(path);
      if (file.existsSync()) file.deleteSync();
    }
  });

  Finder field(String hint) => find.byWidgetPredicate(
    (w) => w is TextField && w.decoration?.hintText == hint,
  );

  Future<void> fillNewDraft(WidgetTester tester, String kind) async {
    await tester.tap(find.text('Nuevo voucher'));
    await tester.pumpAndSettle();
    if (kind == 'deposit') {
      await tester.tap(find.text('Depósito'));
      await tester.pumpAndSettle();
    }
    await tester.tap(find.text('Seleccionar concepto'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('CONCEPTO PRUEBA').last);
    await tester.pumpAndSettle();
    await tester.enterText(field('0.00'), '1234.50');
    await tester.enterText(
      field('Observación general del voucher'),
      'PRUEBA SIN VALOR',
    );
    await tester.pumpAndSettle();
  }

  Future<void> openDraft(WidgetTester tester, String kind) async {
    tester.view.physicalSize = const Size(1920, 1200);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(
      MaterialApp(
        home: MenudeoDepositsExpensesPage(
          instantOpen: true,
          openVoucherPdf: (path) async {
            openedPaths.add(path);
            if (!opened.isCompleted) opened.complete();
            await viewerGate?.future;
            if (failViewer) {
              throw const FileSystemException('PDF viewer unavailable');
            }
          },
        ),
      ),
    );
    await tester.pumpAndSettle();
    await fillNewDraft(tester, kind);
  }

  Future<bool> printAndWait(WidgetTester tester, String action) async {
    return (await tester.runAsync(() async {
      // Create the completion in the real async zone used for PDF/file I/O.
      opened = Completer<void>();
      await tester.tap(find.text(action));
      return opened.future
          .then((_) => true)
          .timeout(const Duration(seconds: 3), onTimeout: () => false);
    }))!;
  }

  Future<void> verifyPdf(WidgetTester tester, String kind) async {
    await tester.runAsync(() async {
      final bytes = await File(openedPaths.last).readAsBytes();
      final pdf = latin1.decode(bytes);
      expect(pdf, startsWith('%PDF-'));
      expect(RegExp(r'/Type\s*/Page\b').allMatches(pdf), hasLength(1));
      final box = RegExp(r'/MediaBox\s*\[([^\]]+)\]').firstMatch(pdf)!;
      final size = box
          .group(1)!
          .trim()
          .split(RegExp(r'\s+'))
          .map(double.parse)
          .toList();
      expect(size[2] * 25.4 / 72, closeTo(78, .01));
      expect(size[3] * 25.4 / 72, closeTo(133, .01));
      expect(openedPaths.last, contains('menudeo_${kind}_1017_'));
      final qaDir = Platform.environment['DICSA_PRINT_QA_DIR'];
      if (qaDir != null) {
        await Directory(qaDir).create(recursive: true);
        await File('$qaDir/voucher_$kind.pdf').writeAsBytes(bytes);
      }
    });
  }

  for (final kind in ['deposit', 'expense']) {
    testWidgets('$kind opens PDF before a slow history refresh completes', (
      tester,
    ) async {
      await openDraft(tester, kind);
      refreshGate = Completer<void>();
      final stopwatch = Stopwatch()..start();
      final openedBeforeRefresh = await printAndWait(
        tester,
        'Guardar e imprimir',
      );
      stopwatch.stop();
      // Always release the request, including when running against the old code.
      refreshGate!.complete();
      await tester.runAsync(() async {
        await opened.future.timeout(const Duration(seconds: 3));
      });
      await tester.pumpAndSettle();
      expect(
        openedBeforeRefresh,
        isTrue,
        reason: 'History reload must not block PDF generation or opening',
      );
      // ignore: avoid_print
      print(
        '$kind click-to-PDF: ${stopwatch.elapsedMilliseconds} ms (mock server; history held pending)',
      );
      expect(saves, 1);
      expect(tester.widget<TextField>(field('Folio')).controller!.text, '1017');
      await verifyPdf(tester, kind);
      final requestsBeforeReprint = requests.length;
      expect(await printAndWait(tester, 'Imprimir voucher'), isTrue);
      await tester.pumpAndSettle();
      expect(
        requests.length,
        requestsBeforeReprint,
        reason: 'Reprinting must not read or write financial records',
      );
      expect(saves, 1);
      expect(openedPaths, hasLength(2));
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets(
    'failed refresh retains the confirmed voucher and allows printing',
    (tester) async {
      await openDraft(tester, 'expense');
      failRefresh = true;
      expect(await printAndWait(tester, 'Guardar e imprimir'), isTrue);
      await tester.pumpAndSettle();
      expect(saves, 1);
      await tester.tap(find.text('Cancelar'));
      await tester.pumpAndSettle();
      expect(find.text('1017'), findsOneWidget);
      expect(find.text('PERSONA PRUEBA'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'failed PDF viewer reports saved state and retry does not save again',
    (tester) async {
      await openDraft(tester, 'deposit');
      failViewer = true;
      expect(await printAndWait(tester, 'Guardar e imprimir'), isTrue);
      await tester.pumpAndSettle();
      expect(
        find.textContaining('Voucher guardado, pero no se pudo abrir el PDF'),
        findsOneWidget,
      );
      expect(saves, 1);
      final requestCount = requests.length;
      failViewer = false;
      expect(await printAndWait(tester, 'Imprimir voucher'), isTrue);
      await tester.pumpAndSettle();
      expect(saves, 1);
      expect(requests.length, requestCount);
    },
  );

  testWidgets('failed save never opens a PDF', (tester) async {
    await openDraft(tester, 'expense');
    failSave = true;
    await tester.tap(find.text('Guardar e imprimir'));
    await tester.pumpAndSettle();
    expect(openedPaths, isEmpty);
    expect(saves, 0);
    expect(
      find.textContaining('No se pudo guardar el voucher'),
      findsOneWidget,
    );
  });

  for (final staleFailure in [false, true]) {
    testWidgets(
      'late refresh (failure=$staleFailure) cannot replace newer saved vouchers',
      (tester) async {
        await openDraft(tester, 'expense');
        final oldRefresh = Completer<void>();
        refreshGate = oldRefresh;
        failRefresh = staleFailure;
        expect(await printAndWait(tester, 'Guardar e imprimir'), isTrue);
        await tester.pumpAndSettle();
        await tester.tap(find.text('Cancelar'));
        await tester.pumpAndSettle();
        expect(find.text('1017'), findsOneWidget);

        refreshGate = null;
        failRefresh = false;
        await fillNewDraft(tester, 'deposit');
        expect(await printAndWait(tester, 'Guardar e imprimir'), isTrue);
        await tester.pumpAndSettle();
        await tester.tap(find.text('Cancelar'));
        await tester.pumpAndSettle();
        expect(find.text('1017'), findsOneWidget);
        expect(find.text('1018'), findsOneWidget);

        oldRefresh.complete();
        await tester.pumpAndSettle();
        expect(find.text('1017'), findsOneWidget);
        expect(find.text('1018'), findsOneWidget);
        expect(
          find.textContaining('No se pudo actualizar depósitos'),
          findsNothing,
        );
        expect(saves, 2);
        expect(tester.takeException(), isNull);
      },
    );
  }

  testWidgets(
    'repeated click while the viewer opens does not duplicate the request',
    (tester) async {
      await openDraft(tester, 'expense');
      viewerGate = Completer<void>();
      expect(await printAndWait(tester, 'Guardar e imprimir'), isTrue);
      await tester.pumpAndSettle();
      final printButton = tester.widget<FilledButton>(
        find.ancestor(
          of: find.text('Imprimir voucher'),
          matching: find.byWidgetPredicate((w) => w is FilledButton),
        ),
      );
      expect(printButton.onPressed, isNull);
      await tester.tap(find.text('Imprimir voucher'));
      await tester.pump();
      expect(openedPaths, hasLength(1));
      expect(saves, 1);
      viewerGate!.complete();
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
    },
  );
}
