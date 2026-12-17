import 'dart:async';
import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:uuid/uuid.dart';
import '../../shared/ui_contract_core/dialogs/contract_dialog_shell.dart';
import '../../shared/ui_contract_core/theme/glass_styles.dart';
import '../../shared/ui_contract_core/theme/area_theme_scope.dart';
import '../../shared/utils/file_download_save.dart';
import '../finanzas_payment_center_budget_models.dart';
import '../finanzas_payment_center_budget_loader.dart';
import '../finanzas_payment_center_budget_engine.dart';
import 'payment_control_model.dart';
import 'payment_control_pdf.dart';
import 'payment_control_repository.dart';

/// Hybrid Centro de pagos surface; reuses its cards and auxiliary dialog
/// contract, not an editable grid. All mutations remain in its own repository.
class PaymentControlView extends StatefulWidget {
  final List<FinanzasPaymentCenterOperationalItem> references;
  final FinanzasPaymentCenterOperationalItem? incoming;
  final PaymentControlRepository? repository;
  const PaymentControlView({
    super.key,
    this.references = const [],
    this.incoming,
    this.repository,
  });
  @override
  State<PaymentControlView> createState() => _PaymentControlViewState();
}

class _PaymentControlViewState extends State<PaymentControlView> {
  late final repo = widget.repository ?? PaymentControlRepository();
  List<ControlPlan> plans = [];
  ControlPlan? plan;
  String? error;
  bool loading = true, busy = false, editing = false, targets = false;
  DateTime day = DateUtils.dateOnly(DateTime.now());
  String period = 'Semana', search = '', section = 'Agenda';
  bool incomingHandled = false, loadInFlight = false;
  Timer? timer;
  @override
  void initState() {
    super.initState();
    unawaited(load());
    timer = Timer.periodic(const Duration(seconds: 30), (_) {
      if (!busy && !editing) unawaited(load(silent: true));
    });
  }

  @override
  void dispose() {
    timer?.cancel();
    super.dispose();
  }

  @override
  void didUpdateWidget(covariant PaymentControlView old) {
    super.didUpdateWidget(old);
    if (widget.incoming != null && old.incoming != widget.incoming) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        importReference(widget.incoming!);
      });
    }
  }

  Future<void> load({bool silent = false}) async {
    if (busy || editing || loadInFlight) return;
    loadInFlight = true;
    try {
      final rows = await repo.load();
      if (!mounted || busy || editing) return;
      setState(() {
        final firstLoad = plan == null;
        plans = rows;
        plan =
            rows.where((p) => p.id == plan?.id).firstOrNull ?? rows.firstOrNull;
        if (firstLoad &&
            plan != null &&
            (controlDate(day).compareTo(plan!.start) < 0 ||
                controlDate(day).compareTo(plan!.end) > 0)) {
          day = DateTime.parse(plan!.start);
        }
        error = null;
        loading = false;
      });
      if (!incomingHandled && widget.incoming != null && plan != null) {
        incomingHandled = true;
        unawaited(importReference(widget.incoming!));
      }
    } catch (e) {
      if (mounted) {
        setState(() {
          loading = false;
          error =
              'No se pudo leer el control. No se asumen saldos en cero. Verifica conexión, permisos y habilitación del módulo.';
        });
      }
    } finally {
      loadInFlight = false;
    }
  }

  void message(String text) {
    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(text)));
    }
  }

  Future<bool> save(ControlPlan next, String reason) async {
    if (busy) return false;
    setState(() => busy = true);
    try {
      final saved = await repo.save(next, reason);
      if (!mounted) return false;
      setState(() {
        plan = saved;
        plans = [...plans.where((p) => p.id != saved.id), saved];
        error = null;
      });
      return true;
    } catch (e) {
      message('No se guardó: $e');
      return false;
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  String money(int n) =>
      '\$${(n / 100).toStringAsFixed(2).replaceAllMapped(RegExp(r'(\d)(?=(\d{3})+\.)'), (m) => '${m[1]},')}';
  int parse(String s) {
    final n = double.tryParse(
      s.replaceAll(',', '').replaceAll('\$', '').trim(),
    );
    if (n == null || !n.isFinite || n < 0) {
      throw const FormatException('Importe inválido');
    }
    return (n * 100).round();
  }

  (String, String) get bounds {
    if (period == 'Día') return (controlDate(day), controlDate(day));
    if (period == 'Semana') {
      final a = day.subtract(Duration(days: day.weekday - 1));
      return (controlDate(a), controlDate(a.add(const Duration(days: 6))));
    }
    if (period == 'Mes') {
      return (
        controlDate(DateTime(day.year, day.month, 1)),
        controlDate(DateTime(day.year, day.month + 1, 0)),
      );
    }
    return (plan!.start, plan!.end);
  }

  Future<T?> modal<T>(Widget child) async {
    editing = true;
    try {
      final tokens = AreaThemeScope.of(context);
      final route = DialogRoute<T>(
        context: context,
        themes: InheritedTheme.capture(
          from: context,
          to: Navigator.of(context, rootNavigator: true).context,
        ),
        builder: (c) => AreaThemeScope(
          tokens: tokens,
          child: ContractDialogShell(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 700, maxHeight: 760),
              child: SingleChildScrollView(
                padding: const EdgeInsets.all(24),
                child: child,
              ),
            ),
          ),
        ),
      );
      final result = await Navigator.of(
        context,
        rootNavigator: true,
      ).push(route);
      await route.completed;
      return result;
    } finally {
      editing = false;
    }
  }

  Future<void> seed([String year = '2027']) async {
    editing = true;
    try {
      final data =
          jsonDecode(
                await rootBundle.loadString(
                  'assets/budgets/payment_control_$year.json',
                ),
              )
              as Map<String, dynamic>;
      final draft = ControlPlan.fromJson(data);
      if (plans.any((p) => p.id == draft.id)) {
        message('Este presupuesto ya existe; no se reemplazará.');
        return;
      }
      if (!mounted) return;
      final ok = await modal<bool>(
        Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              'Cargar presupuesto $year',
              style: const TextStyle(fontSize: 22, fontWeight: FontWeight.bold),
            ),
            Text(
              '${draft.entries.length} partidas y aportaciones del reporte. Se guardará como borrador, sin pagos realizados ni saldos reales. Las metas de cobro y los desembolsos siguen sujetos a confirmación.',
            ),
            const SizedBox(height: 16),
            FilledButton(
              onPressed: () => Navigator.pop(context, true),
              child: const Text('Cargar borrador'),
            ),
          ],
        ),
      );
      if (ok == true) {
        await save(
          draft,
          'Importación del reporte $year; no ejecuta operaciones',
        );
        if (mounted) setState(() => day = DateTime.parse(draft.start));
      }
    } catch (e) {
      message('No se pudo cargar el presupuesto: $e');
    } finally {
      editing = false;
    }
  }

  Future<void> setup({bool create = false}) async {
    final p = create
        ? ControlPlan(
            id: const Uuid().v4(),
            name: 'Presupuesto ${day.year}',
            start: '${day.year}-01-01',
            end: '${day.year}-12-31',
          )
        : plan!;
    final name = TextEditingController(text: p.name),
        start = TextEditingController(text: p.start),
        end = TextEditingController(text: p.end);
    final opening = {
      for (final k in ['BANCO', 'BOVEDA', 'CAJA'])
        k: TextEditingController(
          text: p.opening[k] == null
              ? ''
              : (p.opening[k]! / 100).toStringAsFixed(2),
        ),
    };
    final floors = {
      for (final k in opening.keys)
        k: TextEditingController(
          text: ((p.floors[k] ?? 0) / 100).toStringAsFixed(2),
        ),
    };
    final reason = TextEditingController();
    final hasEvents = p.entries.any((e) => e.events.isNotEmpty);
    try {
      await modal<void>(
        Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              create ? 'Nuevo presupuesto' : 'Saldos y piso protegido',
              style: const TextStyle(fontSize: 22, fontWeight: FontWeight.bold),
            ),
            field(name, 'Nombre', focus: true),
            field(start, 'Fecha inicial AAAA-MM-DD', enabled: !hasEvents),
            field(end, 'Fecha final AAAA-MM-DD', enabled: !hasEvents),
            const Text(
              'Saldos al inicio del periodo, antes de los registros internos. Déjalos vacíos si no están verificados. No se sincronizan con bancos.',
            ),
            for (final k in opening.keys)
              Row(
                children: [
                  Expanded(
                    child: field(opening[k]!, 'Saldo $k', enabled: !hasEvents),
                  ),
                  const SizedBox(width: 12),
                  Expanded(child: field(floors[k]!, 'Piso $k')),
                ],
              ),
            if (hasEvents)
              const Text(
                'El saldo inicial está bloqueado porque ya hay registros; corrige diferencias con partidas internas identificadas.',
              ),
            field(reason, 'Motivo del cambio'),
            FilledButton(
              onPressed: () async {
                try {
                  DateTime.parse(start.text);
                  DateTime.parse(end.text);
                  if (reason.text.trim().isEmpty) {
                    throw const FormatException('Indica el motivo');
                  }
                  final next = p.change({
                    'name': name.text,
                    'start': start.text,
                    'end': end.text,
                    'opening': {
                      for (final k in opening.keys)
                        k: opening[k]!.text.trim().isEmpty
                            ? null
                            : parse(opening[k]!.text),
                    },
                    'floors': {
                      for (final k in floors.keys) k: parse(floors[k]!.text),
                    },
                  });
                  if (await save(next, reason.text) && mounted) {
                    Navigator.pop(context);
                  }
                } catch (e) {
                  message('$e');
                }
              },
              child: const Text('Guardar en el centro'),
            ),
          ],
        ),
      );
    } finally {
      for (final c in [
        name,
        start,
        end,
        reason,
        ...opening.values,
        ...floors.values,
      ]) {
        c.dispose();
      }
    }
  }

  Widget field(
    TextEditingController c,
    String label, {
    bool focus = false,
    bool enabled = true,
  }) => Padding(
    padding: const EdgeInsets.symmetric(vertical: 6),
    child: TextField(
      controller: c,
      autofocus: focus,
      enabled: enabled,
      decoration: InputDecoration(labelText: label),
    ),
  );
  Future<void> edit([ControlEntry? original]) async {
    final p = plan;
    if (p == null) {
      message('Crea o carga primero un presupuesto.');
      return;
    }
    final e =
        original ??
        ControlEntry(
          id: const Uuid().v4(),
          date: controlDate(day).compareTo(p.start) < 0
              ? p.start
              : controlDate(day).compareTo(p.end) > 0
              ? p.end
              : controlDate(day),
          kind: 'PAGO',
          category: 'OTRO',
          name: '',
          channel: 'POR_ASIGNAR',
          amount: 0,
        );
    final name = TextEditingController(text: e.name),
        amount = TextEditingController(
          text: (e.amount / 100).toStringAsFixed(2),
        ),
        date = TextEditingController(text: e.date),
        notes = TextEditingController(text: e.notes),
        reason = TextEditingController();
    var channel = e.channel,
        kind = e.kind,
        category = e.category,
        confidence = e.confidence;
    try {
      await modal<void>(
        StatefulBuilder(
          builder: (c, local) => Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text(
                'Partida del presupuesto',
                style: TextStyle(fontSize: 22, fontWeight: FontWeight.bold),
              ),
              field(name, 'Concepto / contraparte', focus: true),
              Row(
                children: [
                  Expanded(child: field(amount, 'Importe MXN')),
                  const SizedBox(width: 12),
                  Expanded(child: field(date, 'Fecha AAAA-MM-DD')),
                ],
              ),
              dropdown('Acción', kind, [
                'PAGO',
                'COBRO',
              ], e.events.isEmpty ? (v) => local(() => kind = v) : null),
              dropdown(
                'Concepto',
                category,
                controlCategories,
                (v) => local(() => category = v),
              ),
              dropdown(
                'Ubicación',
                channel,
                controlChannels,
                e.events.isEmpty ? (v) => local(() => channel = v) : null,
              ),
              if (kind == 'COBRO')
                dropdown('Certeza del cobro', confidence, [
                  'CONFIRMADO',
                  'META',
                  'CONDICIONAL',
                ], (v) => local(() => confidence = v)),
              field(notes, 'Notas / condición / referencia'),
              if (e.source.isNotEmpty) Text('Origen de consulta: ${e.source}'),
              if (e.funding.isNotEmpty)
                const Text(
                  'Al cambiar monto o fecha se regeneran las aportaciones en las fechas existentes, sin modificar lo ya apartado.',
                ),
              field(reason, 'Motivo'),
              FilledButton(
                onPressed: () async {
                  try {
                    DateTime.parse(date.text);
                    if (reason.text.trim().isEmpty) {
                      throw const FormatException('Indica el motivo');
                    }
                    final n = parse(amount.text);
                    var funding = e.funding;
                    if (funding.isNotEmpty &&
                        (n != e.amount || date.text != e.date)) {
                      final dates =
                          funding
                              .map(
                                (f) =>
                                    (f['date'] as String).compareTo(date.text) >
                                        0
                                    ? date.text
                                    : f['date'] as String,
                              )
                              .toSet()
                              .toList()
                            ..sort();
                      funding = [
                        for (var i = 0; i < dates.length; i++)
                          {
                            'date': dates[i],
                            'amount':
                                n ~/ dates.length +
                                (i == dates.length - 1 ? n % dates.length : 0),
                          },
                      ];
                    }
                    final next = e.change({
                      'name': name.text.trim(),
                      'date': date.text,
                      'amount': n,
                      'kind': kind,
                      'category': category,
                      'channel': channel,
                      'confidence': confidence,
                      'notes': notes.text,
                      'funding': kind == 'PAGO' ? funding : [],
                    });
                    if (await save(p.replace(next), reason.text) && mounted) {
                      Navigator.pop(context);
                    }
                  } catch (e) {
                    message('$e');
                  }
                },
                child: const Text('Guardar partida'),
              ),
            ],
          ),
        ),
      );
    } finally {
      for (final c in [name, amount, date, notes, reason]) {
        c.dispose();
      }
    }
  }

  Widget dropdown(
    String label,
    String value,
    List<String> values,
    ValueChanged<String>? onChange,
  ) => Padding(
    padding: const EdgeInsets.symmetric(vertical: 6),
    child: DropdownButtonFormField<String>(
      initialValue: value,
      decoration: InputDecoration(labelText: label),
      items: values
          .map((v) => DropdownMenuItem(value: v, child: Text(v)))
          .toList(),
      onChanged: onChange == null ? null : (v) => onChange(v!),
    ),
  );
  Future<void> record(ControlEntry e, String type) async {
    final p = plan!;
    final n = type == 'APARTAR'
        ? e.reserveGap(controlDate(DateTime.now()))
        : type == 'LIBERAR'
        ? e.heldAt(controlDate(DateTime.now()))
        : e.pending;
    final amount = TextEditingController(text: (n / 100).toStringAsFixed(2)),
        date = TextEditingController(text: controlDate(DateTime.now())),
        reference = TextEditingController();
    try {
      await modal<void>(
        Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              '$type · ${e.name}',
              style: const TextStyle(fontSize: 20, fontWeight: FontWeight.bold),
            ),
            const Text(
              'Registro interno únicamente. No ejecuta ni modifica bancos, caja, facturas o convenios.',
            ),
            field(amount, 'Importe MXN', focus: true),
            field(date, 'Fecha real AAAA-MM-DD'),
            field(reference, 'Comprobante / referencia / motivo'),
            FilledButton(
              onPressed: () async {
                try {
                  DateTime.parse(date.text);
                  if (reference.text.trim().isEmpty) {
                    throw const FormatException('Indica la referencia');
                  }
                  final next = p.record(
                    e.id,
                    type,
                    parse(amount.text),
                    date.text,
                    reference.text,
                  );
                  if (await save(next, '$type: ${e.name}. ${reference.text}') &&
                      mounted) {
                    Navigator.pop(context);
                  }
                } catch (e) {
                  message('$e');
                }
              },
              child: const Text('Registrar sólo aquí'),
            ),
          ],
        ),
      );
    } finally {
      amount.dispose();
      date.dispose();
      reference.dispose();
    }
  }

  Future<void> correct(ControlEntry e) async {
    final p = plan!;
    final reason = TextEditingController();
    try {
      await modal<void>(
        Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text(
              'Corregir último registro interno',
              style: TextStyle(fontSize: 20, fontWeight: FontWeight.bold),
            ),
            Text(
              '${e.name}: se retirará del control el último registro, ${e.events.last['type']} por ${money(cents(e.events.last['amount']))}. El historial conservará la versión anterior. Esto no revierte ninguna operación real.',
            ),
            field(reason, 'Motivo de la corrección', focus: true),
            FilledButton(
              onPressed: () async {
                if (reason.text.trim().isEmpty) {
                  message('Indica el motivo');
                  return;
                }
                if (await save(
                      p.replace(
                        e.change({
                          'events': e.events.take(e.events.length - 1).toList(),
                        }),
                      ),
                      'Corrección interna: ${e.name}. ${reason.text}',
                    ) &&
                    mounted) {
                  Navigator.pop(context);
                }
              },
              child: const Text('Corregir sólo el control'),
            ),
          ],
        ),
      );
    } finally {
      reason.dispose();
    }
  }

  Future<void> funding(ControlEntry e) async {
    final p = plan!;
    final dates = TextEditingController(
      text: e.funding.map((f) => f['date']).join('\n'),
    );
    try {
      await modal<void>(
        Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              'Aportaciones · ${e.name}',
              style: const TextStyle(fontSize: 20, fontWeight: FontWeight.bold),
            ),
            const Text(
              'Una fecha AAAA-MM-DD por renglón. El total se distribuye entre ellas. Esto indica cuánto debes apartar; no declara dinero apartado.',
            ),
            TextField(
              controller: dates,
              autofocus: true,
              minLines: 4,
              maxLines: 12,
            ),
            FilledButton(
              onPressed: () async {
                try {
                  final ds =
                      dates.text
                          .split(RegExp(r'\s+'))
                          .where((d) => d.isNotEmpty)
                          .toSet()
                          .toList()
                        ..sort();
                  if (ds.isEmpty) {
                    throw const FormatException('Agrega al menos una fecha');
                  }
                  for (final d in ds) {
                    DateTime.parse(d);
                  }
                  final f = [
                    for (var i = 0; i < ds.length; i++)
                      {
                        'date': ds[i],
                        'amount':
                            e.amount ~/ ds.length +
                            (i == ds.length - 1 ? e.amount % ds.length : 0),
                      },
                  ];
                  if (await save(
                        p.replace(e.change({'funding': f})),
                        'Ajuste de aportaciones: ${e.name}',
                      ) &&
                      mounted) {
                    Navigator.pop(context);
                  }
                } catch (e) {
                  message('$e');
                }
              },
              child: const Text('Guardar aportaciones'),
            ),
          ],
        ),
      );
    } finally {
      dates.dispose();
    }
  }

  Future<void> approve() async {
    final p = plan!;
    final ok = await modal<bool>(
      Column(
        children: [
          const Text(
            'Fijar presupuesto base',
            style: TextStyle(fontSize: 22, fontWeight: FontWeight.bold),
          ),
          const Text(
            'Conserva esta versión para comparar ajustes y cumplimiento. No confirma ingresos ni autoriza pagos en otras áreas.',
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Fijar base'),
          ),
        ],
      ),
    );
    if (ok == true) {
      await save(
        p.change({
          'status': 'APROBADO',
          'baseline': p.entries.map((e) => e.toJson()).toList(),
        }),
        'Base aprobada para seguimiento interno',
      );
    }
  }

  Future<void> importReference(FinanzasPaymentCenterOperationalItem r) async {
    if (plan == null) {
      message('Carga o crea un presupuesto primero.');
      return;
    }
    final source =
        '${r.itemType}:${r.linkedInvoiceId ?? r.linkedFixedPaymentId ?? r.linkedAgreementId ?? r.providerId}:${r.sourceLabel}:${r.dueDate}';
    if (plan!.entries.any((e) => e.source == source)) {
      message('Esta referencia ya está en el presupuesto.');
      return;
    }
    await edit(
      ControlEntry(
        id: const Uuid().v4(),
        date: controlDate(r.dueDate ?? day),
        kind: 'PAGO',
        category: r.itemType == 'Convenio' ? 'REZAGO' : 'OTRO',
        name: r.providerName,
        channel: 'POR_ASIGNAR',
        amount: (r.amountSuggested * 100).round(),
        source: source,
        notes:
            'Copia para revisión; cotejar con partidas existentes antes de guardar.',
      ),
    );
  }

  Future<void> sources() async {
    editing = true;
    try {
      final source = await loadFinanzasPaymentCenterSourceSnapshot();
      final references = buildFinanzasPaymentCenterOperationalSnapshot(
        source,
      ).items;
      if (!mounted) return;
      final chosen = await modal<FinanzasPaymentCenterOperationalItem>(
        Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text(
              'Referencias de Finanzas · sólo lectura',
              style: TextStyle(fontSize: 20, fontWeight: FontWeight.bold),
            ),
            const Text(
              'Copiar una referencia no modifica su origen. Revisa que no esté ya presupuestada con otro nombre.',
            ),
            for (final r in references)
              ListTile(
                title: Text(r.providerName),
                subtitle: Text(
                  '${r.sourceLabel} · ${money((r.amountSuggested * 100).round())}',
                ),
                trailing: const Icon(Icons.add),
                onTap: () => Navigator.pop(context, r),
              ),
          ],
        ),
      );
      if (chosen != null) await importReference(chosen);
    } catch (e) {
      message('No se pudieron consultar las referencias. $e');
    } finally {
      editing = false;
    }
  }

  Future<void> incomeReferences() async {
    final p = plan!;
    editing = true;
    try {
      final entries = await repo.collections(p.end);
      if (!mounted) return;
      final chosen = await modal<ControlEntry>(
        Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text(
              'Cobranza Mayoreo · sólo lectura',
              style: TextStyle(fontSize: 20, fontWeight: FontWeight.bold),
            ),
            const Text(
              'Se descuenta lo cobrado en origen. Copiar no registra un cobro ni modifica la venta.',
            ),
            for (final e in entries)
              ListTile(
                title: Text(e.name),
                subtitle: Text('${e.date} · ${money(e.amount)}'),
                onTap: () => Navigator.pop(context, e),
              ),
          ],
        ),
      );
      if (chosen != null) {
        if (plan!.entries.any((e) => e.source == chosen.source)) {
          message('La cuenta ya tiene una referencia en el centro.');
          return;
        }
        await edit(chosen);
      }
    } catch (e) {
      message('No se pudo consultar cobranza; no se asumió cero. $e');
    } finally {
      editing = false;
    }
  }

  Future<void> transfer() async {
    final p = plan!;
    final amount = TextEditingController(),
        reason = TextEditingController(),
        date = TextEditingController(text: controlDate(DateTime.now()));
    var from = 'BANCO', to = 'BOVEDA';
    try {
      await modal<void>(
        StatefulBuilder(
          builder: (c, local) => Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text(
                'Traspaso interno',
                style: TextStyle(fontSize: 22, fontWeight: FontWeight.bold),
              ),
              const Text(
                'Mueve el saldo sólo en este control. No genera ingreso ni gasto y no registra movimientos en otras páginas.',
              ),
              dropdown('De', from, [
                'BANCO',
                'BOVEDA',
                'CAJA',
              ], (v) => local(() => from = v)),
              dropdown('A', to, [
                'BANCO',
                'BOVEDA',
                'CAJA',
              ], (v) => local(() => to = v)),
              field(amount, 'Importe', focus: true),
              field(date, 'Fecha real AAAA-MM-DD'),
              field(reason, 'Referencia'),
              FilledButton(
                onPressed: () async {
                  try {
                    final next = p.transfer(
                      const Uuid().v4(),
                      from,
                      to,
                      parse(amount.text),
                      date.text,
                      reason.text,
                    );
                    if (await save(next, 'Traspaso interno: ${reason.text}') &&
                        mounted) {
                      Navigator.pop(context);
                    }
                  } catch (e) {
                    message('$e');
                  }
                },
                child: const Text('Registrar sólo aquí'),
              ),
            ],
          ),
        ),
      );
    } finally {
      amount.dispose();
      reason.dispose();
      date.dispose();
    }
  }

  Future<void> history() async {
    editing = true;
    try {
      final rows = await repo.history(plan!.id);
      if (!mounted) return;
      await modal<void>(
        Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text(
              'Historial del centro',
              style: TextStyle(fontSize: 22, fontWeight: FontWeight.bold),
            ),
            for (final r in rows)
              ListTile(
                title: Text('Versión ${r['revision']} · ${r['reason']}'),
                subtitle: Text('${r['created_at']} · ${r['created_by']}'),
              ),
          ],
        ),
      );
    } catch (e) {
      message('$e');
    } finally {
      editing = false;
    }
  }

  Future<void> exportAgendaPdf() async {
    final current = plan;
    if (current == null || busy) return;
    final range = bounds;
    setState(() => busy = true);
    editing = true;
    try {
      final bytes = await buildPaymentAgendaPdf(
        plan: current,
        start: range.$1,
        end: range.$2,
        cutoff: controlDate(DateTime.now()),
        search: search,
      );
      final path = await saveBytesAs(
        bytes: bytes,
        suggestedFileName: 'Agenda_DICSA_${range.$1}_${range.$2}.pdf',
        dialogTitle: 'Guardar agenda PDF para imprimir',
        throwOnPickerError: true,
      );
      if (path != null) {
        message('Agenda guardada en $path. Abre el PDF para imprimir.');
      }
    } catch (e) {
      message('No se pudo guardar la agenda PDF: $e');
    } finally {
      editing = false;
      if (mounted) setState(() => busy = false);
    }
  }

  Future<void> export() async {
    editing = true;
    try {
      await saveBytesAs(
        bytes: Uint8List.fromList(
          utf8.encode(
            const JsonEncoder.withIndent('  ').convert(plan!.toJson()),
          ),
        ),
        suggestedFileName: 'Presupuesto_control_${plan!.id}.json',
      );
    } finally {
      editing = false;
    }
  }

  String firstShortfall(ControlPlan p, String cutoff, String through) {
    if (through.compareTo(cutoff) < 0) {
      return 'Periodo pasado: los saldos reflejan registros internos.';
    }
    var date = DateTime.parse(cutoff.compareTo(p.start) < 0 ? p.start : cutoff);
    final end = DateTime.parse(through);
    while (!date.isAfter(end)) {
      final ds = controlDate(date);
      for (final k in ['BANCO', 'BOVEDA', 'CAJA']) {
        final n = p.projectedFree(k, cutoff, ds, targets: targets);
        if (n < 0) {
          return 'Primer faltante previsto: $ds · $k · ${money(-n)}. No se resuelve moviendo el pago sin acuerdo.';
        }
      }
      date = date.add(const Duration(days: 1));
    }
    return p.entries.any((e) => e.channel == 'POR_ASIGNAR')
        ? 'Sin faltante en ubicaciones clasificadas; faltan partidas por asignar.'
        : 'Sin faltantes en este periodo bajo los cobros seleccionados; no equivale a cobro garantizado.';
  }

  @override
  Widget build(BuildContext context) {
    if (loading) return const Center(child: CircularProgressIndicator());
    final p = plan;
    final range = p == null ? ('', '') : bounds;
    final today = controlDate(DateTime.now());
    final visible =
        p?.entries
            .where(
              (e) =>
                  (section == 'Apartados'
                      ? e.kind == 'PAGO' &&
                            e.funding.any(
                              (f) =>
                                  (f['date'] as String).compareTo(range.$1) >=
                                      0 &&
                                  (f['date'] as String).compareTo(range.$2) <=
                                      0,
                            )
                      : e.date.compareTo(range.$1) >= 0 &&
                            e.date.compareTo(range.$2) <= 0) &&
                  ('${e.name} ${e.category} ${e.notes}'.toLowerCase().contains(
                    search.toLowerCase(),
                  )),
            )
            .toList() ??
        [];
    visible.sort((a, b) {
      final d = a.date.compareTo(b.date);
      return d == 0 ? a.name.compareTo(b.name) : d;
    });
    final all =
        p?.entries
            .where(
              (e) =>
                  e.date.compareTo(range.$1) >= 0 &&
                  e.date.compareTo(range.$2) <= 0,
            )
            .toList() ??
        [];
    int sum(Iterable<ControlEntry> es, String kind) => es
        .where((e) => e.kind == kind && e.category != 'TRASPASO')
        .fold(0, (s, e) => s + e.amount);
    final base =
        p?.baseline.where(
          (e) =>
              e.date.compareTo(range.$1) >= 0 &&
              e.date.compareTo(range.$2) <= 0,
        ) ??
        [];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Wrap(
          spacing: 8,
          runSpacing: 8,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            if (p != null)
              FilledButton.icon(
                onPressed: busy ? null : () => edit(),
                icon: const Icon(Icons.add, size: 18),
                label: const Text('Agregar partida'),
              ),
            if (p != null)
              OutlinedButton.icon(
                onPressed: busy ? null : () => setup(),
                icon: const Icon(
                  Icons.account_balance_wallet_outlined,
                  size: 18,
                ),
                label: Text(
                  p.openingComplete
                      ? 'Actualizar saldos'
                      : 'Capturar saldos iniciales',
                ),
              ),
            if (p != null)
              OutlinedButton.icon(
                onPressed: busy ? null : exportAgendaPdf,
                icon: const Icon(Icons.print_outlined, size: 18),
                label: const Text('Agenda PDF'),
              ),
            PopupMenuButton<VoidCallback>(
              enabled: !busy,
              tooltip: 'Opciones del presupuesto',
              onSelected: (action) => action(),
              itemBuilder: (_) => [
                PopupMenuItem(
                  value: () => setup(create: true),
                  child: const Text('Nuevo presupuesto'),
                ),
                if (!plans.any((x) => x.id == 'reporte-dicsa-2027-20261203'))
                  PopupMenuItem(
                    value: () => seed(),
                    child: const Text('Cargar reporte 2027'),
                  ),
                if (!plans.any((x) => x.id == 'reporte-dicsa-diciembre-2026'))
                  PopupMenuItem(
                    value: () => seed('2026'),
                    child: const Text('Cargar cierre diciembre'),
                  ),
                if (p != null) ...[
                  PopupMenuItem(
                    value: sources,
                    child: const Text('Consultar Finanzas'),
                  ),
                  PopupMenuItem(
                    value: incomeReferences,
                    child: const Text('Consultar cobranza'),
                  ),
                  PopupMenuItem(
                    value: transfer,
                    child: const Text('Traspaso interno'),
                  ),
                  PopupMenuItem(value: history, child: const Text('Historial')),
                  PopupMenuItem(value: export, child: const Text('Exportar')),
                  if (p.status == 'BORRADOR')
                    PopupMenuItem(
                      value: approve,
                      child: const Text('Fijar base del presupuesto'),
                    ),
                ],
              ],
              child: const Padding(
                padding: EdgeInsets.all(12),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(Icons.more_horiz),
                    SizedBox(width: 8),
                    Text('Más opciones'),
                  ],
                ),
              ),
            ),
          ],
        ),
        if (error != null)
          Padding(padding: const EdgeInsets.all(8), child: Text(error!)),
        if (p == null)
          const Expanded(
            child: Center(
              child: Text(
                'Crea un presupuesto o carga el reporte 2027 como borrador.',
              ),
            ),
          )
        else ...[
          Wrap(
            spacing: 12,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              DropdownButton<String>(
                value: p.id,
                items: plans
                    .map(
                      (x) => DropdownMenuItem(
                        value: x.id,
                        child: Text('${x.name} · ${x.status}'),
                      ),
                    )
                    .toList(),
                onChanged: busy
                    ? null
                    : (id) => setState(
                        () => plan = plans.singleWhere((x) => x.id == id),
                      ),
              ),
              for (final v in ['Día', 'Semana', 'Mes', 'Todo'])
                ChoiceChip(
                  label: Text(v),
                  selected: period == v,
                  onSelected: (_) => setState(() => period = v),
                ),
              TextButton(
                onPressed: () async {
                  editing = true;
                  final picked = await showDatePicker(
                    context: context,
                    initialDate: day,
                    firstDate: DateTime(2020),
                    lastDate: DateTime(2040),
                  );
                  editing = false;
                  if (picked != null && mounted) setState(() => day = picked);
                },
                child: Text(controlDate(day)),
              ),
            ],
          ),
          const SizedBox(height: 8),
          LayoutBuilder(
            builder: (context, constraints) {
              final width = constraints.maxWidth < 650
                  ? (constraints.maxWidth - 8) / 2
                  : (constraints.maxWidth - 16) / 3;
              Widget metric(String title, String value, String hint) =>
                  SizedBox(
                    width: width,
                    child: ContractGlassCard(
                      padding: const EdgeInsets.all(14),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(title),
                          Text(
                            value,
                            style: const TextStyle(
                              fontSize: 23,
                              fontWeight: FontWeight.bold,
                            ),
                          ),
                          Text(
                            hint,
                            style: Theme.of(context).textTheme.bodySmall,
                          ),
                        ],
                      ),
                    ),
                  );
              return Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  metric(
                    'Pagos programados',
                    money(sum(all, 'PAGO')),
                    'Total del periodo seleccionado',
                  ),
                  metric(
                    'Cobros previstos',
                    money(sum(all, 'COBRO')),
                    'Incluye metas; no es dinero disponible',
                  ),
                  metric(
                    'Resguardo programado',
                    money(
                      p.entries
                          .where((e) => e.kind == 'PAGO')
                          .fold<int>(
                            0,
                            (s, e) =>
                                s +
                                e.funding
                                    .where(
                                      (f) =>
                                          (f['date'] as String).compareTo(
                                                range.$1,
                                              ) >=
                                              0 &&
                                          (f['date'] as String).compareTo(
                                                range.$2,
                                              ) <=
                                              0,
                                    )
                                    .fold<int>(
                                      0,
                                      (s, f) => s + cents(f['amount']),
                                    ),
                          ),
                    ),
                    'Para pagos actuales y futuros; no se suma al gasto',
                  ),
                ],
              );
            },
          ),
          Wrap(
            spacing: 12,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              Text('${range.$1} al ${range.$2}'),
              if (!p.openingComplete)
                const Text(
                  'Captura los saldos para saber cuánto tienes disponible.',
                ),
              TextButton.icon(
                icon: const Icon(Icons.account_balance_outlined, size: 18),
                label: const Text('Ver disponibilidad y proyección'),
                onPressed: () => modal<void>(
                  StatefulBuilder(
                    builder: (context, refresh) => Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        const Text(
                          'Disponibilidad por ubicación',
                          style: TextStyle(
                            fontSize: 22,
                            fontWeight: FontWeight.bold,
                          ),
                        ),
                        const SizedBox(height: 12),
                        if (!p.openingComplete)
                          const Text(
                            'Faltan saldos iniciales verificados. No se puede confirmar cobertura.',
                          ),
                        if (p.entries.any((e) => e.channel == 'POR_ASIGNAR'))
                          const Text(
                            'Hay partidas pendientes de asignar a banco, bóveda o caja.',
                          ),
                        SwitchListTile(
                          contentPadding: EdgeInsets.zero,
                          title: const Text(
                            'Incluir metas y préstamos por confirmar',
                          ),
                          subtitle: const Text(
                            'Sólo para simular. No aumenta el dinero disponible.',
                          ),
                          value: targets,
                          onChanged: (v) {
                            setState(() => targets = v);
                            refresh(() {});
                          },
                        ),
                        if (p.openingComplete)
                          Text(firstShortfall(p, today, range.$2)),
                        Wrap(
                          spacing: 16,
                          runSpacing: 6,
                          children: [
                            for (final k in ['BANCO', 'BOVEDA', 'CAJA'])
                              Text(
                                '$k · saldo de control ${p.opening[k] == null ? 'sin saldo' : money(p.actualCash(k, today))} · apartado ${money(p.held(k, today))} · libre ${p.opening[k] == null ? 'sin validar' : money(p.free(k, today))}\nLibre proyectado al cierre (tras reservas y piso): ${p.opening[k] == null ? 'sin validar' : money(p.projectedFree(k, today, range.$2, targets: targets))}',
                              ),
                          ],
                        ),

                        const SizedBox(height: 16),
                        if (p.notes.isNotEmpty) Text(p.notes),
                        Text(
                          'Versión ${p.revision}. Los registros sólo afectan este control.',
                        ),
                        if (p.status == 'APROBADO')
                          Text(
                            'Ajuste sobre tope base: ${money(sum(all, 'PAGO') - sum(base, 'PAGO'))}',
                          ),
                        Align(
                          alignment: Alignment.centerRight,
                          child: TextButton(
                            onPressed: () => Navigator.of(context).pop(),
                            child: const Text('Cerrar'),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ],
          ),
          Wrap(
            spacing: 8,
            children: [
              for (final v in ['Agenda', 'Apartados', 'Resumen', 'Rezago'])
                ChoiceChip(
                  label: Text(v),
                  selected: section == v,
                  onSelected: (_) => setState(() => section = v),
                ),
            ],
          ),
          if (section == 'Rezago')
            Expanded(
              child: ListView(
                children: [
                  for (final name
                      in (p.entries
                          .where((e) => e.category == 'REZAGO')
                          .map((e) => e.name)
                          .toSet()
                          .toList()
                        ..sort()))
                    ListTile(
                      title: Text(name),
                      subtitle: Text(
                        'Presupuestado ${money(p.entries.where((e) => e.category == 'REZAGO' && e.name == name).fold<int>(0, (s, e) => s + e.amount))} · registrado aquí ${money(p.entries.where((e) => e.category == 'REZAGO' && e.name == name).fold<int>(0, (s, e) => s + e.executed))} · pendiente ${money(p.entries.where((e) => e.category == 'REZAGO' && e.name == name).fold<int>(0, (s, e) => s + e.pending))}',
                      ),
                    ),
                ],
              ),
            ),
          if (section == 'Resumen')
            Expanded(
              child: ListView(
                children: [
                  for (final category in controlCategories.where(
                    (c) => c != 'TRASPASO',
                  ))
                    ListTile(
                      title: Text(category),
                      subtitle: Text(
                        'Base ${money(base.where((e) => e.category == category).fold(0, (s, e) => s + e.amount))} · vigente ${money(all.where((e) => e.category == category).fold(0, (s, e) => s + e.amount))} · registrado ${money(p.entries.where((e) => e.category == category).fold<int>(0, (s, e) => s + e.events.where((v) => v['type'] == 'REAL' && (v['date'] as String).compareTo(range.$1) >= 0 && (v['date'] as String).compareTo(range.$2) <= 0).fold<int>(0, (s, v) => s + cents(v['amount']))))}',
                      ),
                    ),
                ],
              ),
            ),
          if (section != 'Resumen' && section != 'Rezago')
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 8),
              child: TextField(
                decoration: const InputDecoration(
                  labelText: 'Buscar concepto o contraparte',
                ),
                onChanged: (v) => setState(() => search = v),
              ),
            ),
          if (section != 'Resumen' && section != 'Rezago')
            Expanded(
              child: ListView.builder(
                itemCount: visible.length,
                itemBuilder: (context, i) {
                  final e = visible[i];
                  final held = e.heldAt(today);
                  final gap = e.reserveGap(today);
                  return Padding(
                    padding: const EdgeInsets.only(bottom: 8),
                    child: ContractGlassCard(
                      padding: const EdgeInsets.all(14),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Row(
                            children: [
                              Expanded(
                                child: Text(
                                  '${e.date} · ${e.kind == 'COBRO' ? 'Cobrar' : 'Pagar'} · ${e.name}',
                                  style: const TextStyle(
                                    fontWeight: FontWeight.bold,
                                  ),
                                ),
                              ),
                              Text(money(e.amount)),
                            ],
                          ),
                          Text(
                            '${e.category} · ${e.channel} · ${e.status}${e.kind == 'COBRO' ? ' · ${e.confidence}' : ''}',
                          ),
                          Text(
                            'Registrado ${money(e.executed)} · pendiente ${money(e.pending)}${e.kind == 'PAGO' ? ' · apartado ${money(held)} · falta apartar a hoy ${money(gap)}' : ''}',
                          ),
                          if (section == 'Apartados')
                            Text(
                              'Apartar en este periodo: ${money(e.funding.where((f) => (f['date'] as String).compareTo(range.$1) >= 0 && (f['date'] as String).compareTo(range.$2) <= 0).fold<int>(0, (s, f) => s + cents(f['amount'])))}',
                            ),
                          if (e.notes.isNotEmpty)
                            Tooltip(
                              message: e.notes,
                              child: Text(
                                e.notes,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                              ),
                            ),
                          Wrap(
                            spacing: 8,
                            children: [
                              TextButton(
                                onPressed: busy || e.category == 'TRASPASO'
                                    ? null
                                    : () => edit(e),
                                child: const Text('Editar'),
                              ),
                              if (e.pending > 0)
                                TextButton(
                                  onPressed: busy
                                      ? null
                                      : () => record(e, 'REAL'),
                                  child: Text(
                                    e.kind == 'COBRO'
                                        ? 'Registrar cobro aquí'
                                        : 'Registrar pago aquí',
                                  ),
                                ),
                              if (e.kind == 'PAGO' &&
                                  e.category != 'TRASPASO') ...[
                                TextButton(
                                  onPressed: busy ? null : () => funding(e),
                                  child: const Text('Aportaciones'),
                                ),
                                if (e.pending > held)
                                  TextButton(
                                    onPressed: busy
                                        ? null
                                        : () => record(e, 'APARTAR'),
                                    child: const Text('Apartar'),
                                  ),
                                if (held > 0)
                                  TextButton(
                                    onPressed: busy
                                        ? null
                                        : () => record(e, 'LIBERAR'),
                                    child: const Text('Liberar'),
                                  ),
                              ],
                              if (e.events.isNotEmpty &&
                                  e.category != 'TRASPASO')
                                TextButton(
                                  onPressed: busy ? null : () => correct(e),
                                  child: const Text('Corregir último registro'),
                                ),
                              if (e.events.isNotEmpty)
                                TextButton(
                                  onPressed: () => modal<void>(
                                    Column(
                                      children: [
                                        for (final v in e.events)
                                          ListTile(
                                            title: Text(
                                              '${v['date']} · ${v['type']} · ${money(cents(v['amount']))}',
                                            ),
                                            subtitle: Text('${v['reference']}'),
                                          ),
                                      ],
                                    ),
                                  ),
                                  child: const Text('Registros'),
                                ),
                            ],
                          ),
                        ],
                      ),
                    ),
                  );
                },
              ),
            ),
        ],
      ],
    );
  }
}
