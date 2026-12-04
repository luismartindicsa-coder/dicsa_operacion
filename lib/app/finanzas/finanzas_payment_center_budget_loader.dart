import '../management_reports/finance_weekly_budget_analysis.dart';
import '../management_reports/finance_weekly_budget_source.dart';
import 'finanzas_company_directory_store.dart';
import 'finanzas_payment_center_budget_models.dart';
import 'finanzas_payment_center_reserves_store.dart';
import 'finanzas_payment_learning_store.dart';

Future<FinanzasPaymentCenterSourceSnapshot>
loadFinanzasPaymentCenterSourceSnapshot() async {
  // Strict, paginated financial reads: a failed obligation source cannot be
  // silently interpreted as an empty payable list. All sources remain read-only.
  final results = await Future.wait<dynamic>([
    loadFinanceWeeklyBudgetSource(includeUninvoiced: true),
    FinanzasCompanyDirectoryStore.loadDirectory(),
    FinanzasPaymentLearningStore.loadLogs(),
    FinanzasPaymentCenterReservesStore.loadReserves(),
  ]);
  final finance = results[0] as FinanceWeeklyBudgetSource;
  return FinanzasPaymentCenterSourceSnapshot(
    directory: results[1] as List<FinanzasCompanyDirectoryRecord>,
    tickets: finance.tickets,
    ticketApplications: finance.ticketApplications,
    invoices: finance.invoices,
    agreements: finance.agreements,
    installments: finance.installments,
    agreementInvoiceLinks: finance.agreementLinks,
    bankMovements: finance.movements,
    fixedPayments: finance.fixedPayments,
    learningLogs: results[2] as List<FinanzasPaymentLearningRecord>,
    reserves: results[3] as List<FinanzasPaymentCenterReserveRecord>,
  );
}
