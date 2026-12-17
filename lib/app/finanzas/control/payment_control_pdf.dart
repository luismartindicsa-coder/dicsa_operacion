import 'package:flutter/services.dart';
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;

import 'payment_control_model.dart';

/// Read-only snapshot of the agenda. Amounts remain in cents until formatting.
Future<Uint8List> buildPaymentAgendaPdf({
  required ControlPlan plan,
  required String start,
  required String end,
  required String cutoff,
  String search = '',
}) async {
  final entries =
      plan.entries
          .where(
            (e) =>
                e.date.compareTo(start) >= 0 &&
                e.date.compareTo(end) <= 0 &&
                '${e.name} ${e.category} ${e.notes}'.toLowerCase().contains(
                  search.toLowerCase(),
                ),
          )
          .toList()
        ..sort((a, b) {
          final date = a.date.compareTo(b.date);
          return date == 0 ? a.name.compareTo(b.name) : date;
        });
  String money(int cents) =>
      '\$${(cents / 100).toStringAsFixed(2).replaceAllMapped(RegExp(r'(\d)(?=(\d{3})+\.)'), (m) => '${m[1]},')}';
  String date(String value) =>
      '${value.substring(8, 10)}/${value.substring(5, 7)}/${value.substring(0, 4)}';
  int total(String kind) => entries
      .where((e) => e.kind == kind && e.category != 'TRASPASO')
      .fold(0, (sum, e) => sum + e.amount);
  final font = pw.Font.ttf(
    await rootBundle.load('assets/fonts/Roboto-Regular.ttf'),
  );
  final bold = pw.Font.ttf(
    await rootBundle.load('assets/fonts/Roboto-Bold.ttf'),
  );
  final doc = pw.Document(
    title: 'Agenda DICSA ${date(start)} - ${date(end)}',
    author: 'DICSA',
  );
  pw.Widget cell(String text, {bool header = false}) => pw.Padding(
    padding: const pw.EdgeInsets.all(5),
    child: pw.Text(
      text,
      style: pw.TextStyle(
        fontSize: 8,
        fontWeight: header ? pw.FontWeight.bold : pw.FontWeight.normal,
      ),
    ),
  );
  doc.addPage(
    pw.MultiPage(
      pageFormat: PdfPageFormat.a4.landscape,
      margin: const pw.EdgeInsets.all(24),
      maxPages: 1000,
      theme: pw.ThemeData.withFont(base: font, bold: bold),
      header: (_) => pw.Padding(
        padding: const pw.EdgeInsets.only(bottom: 10),
        child: pw.Column(
          crossAxisAlignment: pw.CrossAxisAlignment.start,
          children: [
            pw.Text(
              'DICSA · Agenda de pagos y cobros',
              style: pw.TextStyle(fontSize: 17, fontWeight: pw.FontWeight.bold),
            ),
            pw.Text(
              '${plan.name} · ${plan.status} · Versión ${plan.revision}',
              style: const pw.TextStyle(fontSize: 9),
            ),
            pw.Text(
              'Del ${date(start)} al ${date(end)} · Registros al ${date(cutoff)}',
              style: const pw.TextStyle(fontSize: 9),
            ),
          ],
        ),
      ),
      footer: (context) => pw.Row(
        mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
        children: [
          pw.Text(
            'Control interno · Importes en MXN · Las casillas son para seguimiento en papel.',
            style: const pw.TextStyle(fontSize: 8),
          ),
          pw.Text(
            '${context.pageNumber} / ${context.pagesCount}',
            style: const pw.TextStyle(fontSize: 8),
          ),
        ],
      ),
      build: (_) => [
        pw.Text(
          'Pagos programados: ${money(total('PAGO'))}     Cobros previstos: ${money(total('COBRO'))}',
          style: pw.TextStyle(fontSize: 11, fontWeight: pw.FontWeight.bold),
        ),
        pw.SizedBox(height: 5),
        pw.Text(
          'Los cobros previstos incluyen metas y recursos condicionados; no equivalen a dinero disponible. Los traspasos no se incluyen en los totales.',
          style: const pw.TextStyle(fontSize: 8),
        ),
        if (!plan.openingComplete)
          pw.Text(
            'Saldos iniciales pendientes de validar: este reporte no confirma cobertura.',
            style: const pw.TextStyle(fontSize: 8),
          ),
        if (search.trim().isNotEmpty)
          pw.Text(
            'Filtro aplicado: $search. Totales correspondientes a las partidas filtradas.',
            style: const pw.TextStyle(fontSize: 8),
          ),
        pw.SizedBox(height: 10),
        if (entries.isEmpty)
          pw.Text('No hay partidas para este periodo y filtro.'),
        if (entries.isNotEmpty)
          pw.Table(
            border: pw.TableBorder.all(color: PdfColors.grey400, width: .4),
            columnWidths: {
              0: const pw.FixedColumnWidth(22),
              1: const pw.FixedColumnWidth(54),
              2: const pw.FlexColumnWidth(3.4),
              3: const pw.FlexColumnWidth(1.1),
              4: const pw.FixedColumnWidth(75),
              5: const pw.FixedColumnWidth(75),
              6: const pw.FixedColumnWidth(75),
              7: const pw.FixedColumnWidth(66),
            },
            children: [
              pw.TableRow(
                repeat: true,
                decoration: const pw.BoxDecoration(color: PdfColors.grey200),
                children: [
                  for (final title in [
                    'Listo',
                    'Fecha',
                    'Concepto / contraparte',
                    'Ubicación',
                    'Programado',
                    'Registrado',
                    'Pendiente',
                    'Apartado',
                  ])
                    cell(title, header: true),
                ],
              ),
              for (final e in entries)
                pw.TableRow(
                  children: [
                    pw.Padding(
                      padding: const pw.EdgeInsets.all(6),
                      child: pw.Container(
                        width: 9,
                        height: 9,
                        decoration: pw.BoxDecoration(
                          border: pw.Border.all(width: .6),
                        ),
                      ),
                    ),
                    cell(date(e.date)),
                    cell(
                      '${e.kind == 'COBRO' ? 'COBRAR' : 'PAGAR'} · ${e.name}\n${e.category}${e.kind == 'COBRO' ? ' · ${e.confidence}' : ''}${e.notes.isEmpty ? '' : '\n${e.notes}'}',
                    ),
                    cell(
                      e.channel == 'POR_ASIGNAR' ? 'Por asignar' : e.channel,
                    ),
                    cell(money(e.amount)),
                    cell(money(e.executedAt(cutoff))),
                    cell(
                      money(
                        (e.amount - e.executedAt(cutoff)).clamp(0, e.amount),
                      ),
                    ),
                    cell(e.kind == 'PAGO' ? money(e.heldAt(cutoff)) : '—'),
                  ],
                ),
            ],
          ),
      ],
    ),
  );
  return doc.save();
}
