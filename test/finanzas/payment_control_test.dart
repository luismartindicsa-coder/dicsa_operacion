import 'dart:convert';
import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:dicsa_operacion/app/finanzas/control/payment_control_model.dart';

ControlPlan plan() => const ControlPlan(
  id: 'test',
  name: 'Control',
  start: '2026-01-01',
  end: '2027-12-31',
  opening: {'BANCO': 100000, 'BOVEDA': 20000, 'CAJA': 0},
  floors: {'BANCO': 10000},
  entries: [
    ControlEntry(
      id: 'p',
      date: '2026-02-10',
      kind: 'PAGO',
      category: 'NOMINA',
      name: 'Nómina',
      channel: 'BANCO',
      amount: 60000,
      funding: [
        {'date': '2026-02-01', 'amount': 30000},
        {'date': '2026-02-08', 'amount': 30000},
      ],
    ),
    ControlEntry(
      id: 'i',
      date: '2026-02-05',
      kind: 'COBRO',
      category: 'COBRANZA',
      name: 'Cliente',
      channel: 'BANCO',
      amount: 40000,
      confidence: 'CONFIRMADO',
    ),
    ControlEntry(
      id: 'c',
      date: '2026-02-05',
      kind: 'COBRO',
      category: 'FINANCIAMIENTO',
      name: 'Condicionado',
      channel: 'BANCO',
      amount: 50000,
      confidence: 'CONDICIONAL',
    ),
  ],
);
void main() {
  test('apartado is not expense; partial payment consumes it once', () {
    var p = plan().record('p', 'APARTAR', 30000, '2026-02-01', 'Apartado');
    expect(p.actualCash('BANCO', '2026-02-01'), 100000);
    expect(p.free('BANCO', '2026-02-01'), 60000);
    p = p.record('p', 'REAL', 10000, '2026-02-02', 'Comprobante');
    expect(p.actualCash('BANCO', '2026-02-02'), 90000);
    expect(p.held('BANCO', '2026-02-02'), 20000);
    expect(p.free('BANCO', '2026-02-02'), 60000);
    expect(
      p.entries.singleWhere((e) => e.id == 'p').reserveGap('2026-02-02'),
      0,
    );
    expect(
      p.entries.singleWhere((e) => e.id == 'p').reserveGap('2026-02-08'),
      30000,
    );
  });
  test(
    'actual collection does not double count in forecast; targets explicit',
    () {
      var p = plan().record('i', 'REAL', 15000, '2026-02-03', 'Transferencia');
      expect(p.projected('BANCO', '2026-02-03', '2026-02-11'), 80000);
      expect(
        p.projected('BANCO', '2026-02-03', '2026-02-11', targets: true),
        130000,
      );
      expect(p.actualCash('BANCO', '2026-02-03'), 115000);
      expect(p.projected('BANCO', '2026-02-03', '2026-02-01'), 100000);
    },
  );
  test('missing opening and overspending reserves rejected', () {
    expect(
      () => plan()
          .change({
            'opening': {'BANCO': null, 'BOVEDA': 0, 'CAJA': 0},
          })
          .record('p', 'APARTAR', 1000, '2026-02-01', 'x'),
      throwsFormatException,
    );
    expect(
      () => plan().record('p', 'REAL', 60001, '2026-02-01', 'x'),
      throwsFormatException,
    );
    expect(
      () => plan().record('p', 'LIBERAR', 1, '2026-02-01', 'x'),
      throwsFormatException,
    );
    expect(
      () => plan().record('p', 'APARTAR', 100001, '2026-02-01', 'x'),
      throwsFormatException,
    );
    expect(
      () => plan().record('p', 'REAL', 1, '2026-02-31', 'x'),
      throwsFormatException,
    );
  });
  test('internal transfer conserves cash and does not consume reserves', () {
    final p = plan().transfer(
      't',
      'BANCO',
      'CAJA',
      20000,
      '2026-02-01',
      'Caja menudeo',
    );
    expect(p.actualCash('BANCO', '2026-02-01'), 80000);
    expect(p.actualCash('CAJA', '2026-02-01'), 20000);
    expect(p.entries.where((e) => e.category == 'TRASPASO').length, 2);
    expect(p.validate(), null);
  });
  test('planned future reserves and floor remain protected', () {
    final p = plan();
    expect(p.projectedFree('BANCO', '2026-01-31', '2026-02-02'), 60000);
    expect(p.projectedFree('BANCO', '2026-01-31', '2026-02-11'), 70000);
  });
  test(
    'seed budgets contain no executed operations and annual total reconciles',
    () {
      for (final year in ['2026', '2027']) {
        final p = ControlPlan.fromJson(
          jsonDecode(
            File(
              'assets/budgets/payment_control_$year.json',
            ).readAsStringSync(),
          ),
        );
        expect(p.validate(), null, reason: year);
        expect(p.entries.every((e) => e.events.isEmpty), true);
        expect(p.openingComplete, false);
        expect(p.status, 'BORRADOR');
        if (year == '2027') {
          expect(
            p.entries
                .where(
                  (e) => e.kind == 'PAGO' && e.date.compareTo('2028-01-01') < 0,
                )
                .fold<int>(0, (s, e) => s + e.amount),
            8781352606,
          );
        }
      }
    },
  );
  test('repository writes only isolated RPC; no bank launch from center', () {
    final repo = File(
      'lib/app/finanzas/control/payment_control_repository.dart',
    ).readAsStringSync();
    expect(RegExp(r'\.rpc\(').allMatches(repo).length, 1);
    expect(repo, contains("'finanzas_save_payment_control'"));
    expect(RegExp(r'\.(insert|upsert|delete)\(').hasMatch(repo), false);
    final page = File(
      'lib/app/finanzas/finanzas_payment_center_page.dart',
    ).readAsStringSync();
    expect(page, isNot(contains('FinanzasBankMovementLaunchPreset')));
  });
}
