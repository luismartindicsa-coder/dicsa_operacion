import 'dart:convert';
import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:dicsa_operacion/app/finanzas/control/payment_control_model.dart';
import 'package:dicsa_operacion/app/finanzas/control/payment_control_pdf.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test(
    'agenda renders full annual budget and empty filtered period without mutations',
    () async {
      final plan = ControlPlan.fromJson(
        jsonDecode(
          File('assets/budgets/payment_control_2027.json').readAsStringSync(),
        ),
      );
      final original = jsonEncode(plan.toJson());
      for (final filter in ['', 'no matching entry']) {
        final bytes = await buildPaymentAgendaPdf(
          plan: plan,
          start: '2027-01-01',
          end: '2027-12-31',
          cutoff: '2026-12-07',
          search: filter,
        );
        expect(ascii.decode(bytes.take(5).toList()), '%PDF-');
        expect(bytes.length, greaterThan(1000));
        expect(jsonEncode(plan.toJson()), original);
      }
    },
  );
}
