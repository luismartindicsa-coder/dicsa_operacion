import 'package:supabase_flutter/supabase_flutter.dart';
import 'payment_control_model.dart';
import '../../shared/utils/fetch_all_supabase_rows.dart';
import '../../mayoreo/mayoreo_expected_collections.dart';

/// Write boundary: only the dedicated control RPC. Never imports operational
/// repositories, and never writes bank, invoice, sales, cash or agreement tables.
class PaymentControlRepository {
  final SupabaseClient? client;
  PaymentControlRepository({this.client});
  SupabaseClient get _db => client ?? Supabase.instance.client;
  Future<List<ControlPlan>> load() async {
    final rows = await _db
        .from('finanzas_payment_control_plans')
        .select()
        .order('id');
    return rows
        .map(
          (r) => ControlPlan.fromJson(
            Map<String, dynamic>.from(r['document']),
            revision: r['revision'] as int,
          ),
        )
        .toList();
  }

  Future<List<ControlEntry>> collections(String through) async {
    final results = await Future.wait([
      fetchAllSupabaseRows(
        (from, to) => _db
            .from('mayoreo_accounts')
            .select()
            .lte('estimated_payment_date', through)
            .order('id')
            .range(from, to),
        pageSize: 500,
      ),
      fetchAllSupabaseRows(
        (from, to) => _db
            .from('finanzas_bank_movements')
            .select('linked_external_ref,credit_amount')
            .eq('source_type', 'VENTA_FACTURA')
            .order('id')
            .range(from, to),
        pageSize: 500,
      ),
    ]);
    final credits = <String, double>{};
    for (final r in results[1]) {
      final id = r['linked_external_ref'] as String?;
      if (id != null) {
        credits.update(
          id,
          (v) => v + (r['credit_amount'] as num).toDouble(),
          ifAbsent: () => (r['credit_amount'] as num).toDouble(),
        );
      }
    }
    return mayoreoExpectedCollections(results[0], credits)
        .map(
          (r) => ControlEntry(
            id: 'mayoreo-${r.accountId}',
            date: controlDate(r.dueDate),
            kind: 'COBRO',
            category: 'COBRANZA',
            name: r.client,
            channel: 'POR_ASIGNAR',
            amount: r.pendingCents,
            confidence: 'META',
            source: 'mayoreo:${r.accountId}',
            notes:
                '${r.document} · ${r.material}. Fecha esperada, por confirmar. Sustituir la meta agregada correspondiente para no duplicarla.',
          ),
        )
        .toList();
  }

  Future<ControlPlan> save(ControlPlan plan, String reason) async {
    final error = plan.validate();
    if (error != null) throw FormatException(error);
    final row = await _db.rpc(
      'finanzas_save_payment_control',
      params: {
        'p_id': plan.id,
        'p_expected_revision': plan.revision,
        'p_document': plan.toJson(),
        'p_reason': reason,
      },
    );
    return ControlPlan.fromJson(
      Map<String, dynamic>.from(row['document']),
      revision: row['revision'] as int,
    );
  }

  Future<List<Map<String, dynamic>>> history(String id) async {
    final rows = await _db
        .from('finanzas_payment_control_history')
        .select('revision,reason,created_at,created_by')
        .eq('plan_id', id)
        .order('revision', ascending: false)
        .limit(100);
    return rows.map((r) => Map<String, dynamic>.from(r)).toList();
  }
}
