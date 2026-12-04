import 'dart:math' as math;

String controlDate(DateTime d) =>
    '${d.year}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';
const controlChannels = ['BANCO', 'BOVEDA', 'CAJA', 'POR_ASIGNAR'];
const controlCategories = [
  'COBRANZA',
  'FINANCIAMIENTO',
  'MATERIAL NUEVO',
  'REZAGO',
  'NOMINA',
  'OPERACION',
  'SERVICIOS',
  'IMPUESTOS',
  'CREDITO',
  'TARJETA',
  'OTRO',
  'TRASPASO',
];
int cents(dynamic n) {
  if (n is! num || !n.isFinite || n != n.roundToDouble()) {
    throw const FormatException('Importe en centavos inválido');
  }
  return n.toInt();
}

bool validControlDate(String s) {
  final d = DateTime.tryParse(s);
  return d != null && controlDate(d) == s;
}

/// This ledger belongs only to Centro de pagos. References are descriptive;
/// no entry represents a mutation of an operational source.
class ControlEntry {
  final String id,
      date,
      kind,
      category,
      name,
      channel,
      confidence,
      source,
      notes;
  final int amount;
  final List<Map<String, dynamic>> funding, events;
  const ControlEntry({
    required this.id,
    required this.date,
    required this.kind,
    required this.category,
    required this.name,
    required this.channel,
    required this.amount,
    this.confidence = 'META',
    this.source = '',
    this.notes = '',
    this.funding = const [],
    this.events = const [],
  });
  factory ControlEntry.fromJson(Map<String, dynamic> j) => ControlEntry(
    id: j['id'],
    date: j['date'],
    kind: j['kind'],
    category: j['category'],
    name: j['name'],
    channel: j['channel'],
    amount: cents(j['amount']),
    confidence: j['confidence'] ?? 'META',
    source: j['source'] ?? '',
    notes: j['notes'] ?? '',
    funding: (j['funding'] as List? ?? [])
        .map((x) => Map<String, dynamic>.from(x))
        .toList(),
    events: (j['events'] as List? ?? [])
        .map((x) => Map<String, dynamic>.from(x))
        .toList(),
  );
  Map<String, dynamic> toJson() => {
    'id': id,
    'date': date,
    'kind': kind,
    'category': category,
    'name': name,
    'channel': channel,
    'amount': amount,
    'confidence': confidence,
    'source': source,
    'notes': notes,
    'funding': funding,
    'events': events,
  };
  ControlEntry change(Map<String, dynamic> values) =>
      ControlEntry.fromJson({...toJson(), ...values});
  int executedAt(String day) => events
      .where(
        (e) => e['type'] == 'REAL' && (e['date'] as String).compareTo(day) <= 0,
      )
      .fold(0, (s, e) => s + cents(e['amount']));
  int get executed => executedAt('9999-12-31');
  int get pending => math.max(0, amount - executed);
  int heldAt(String day) {
    if (kind != 'PAGO') return 0;
    var held = 0;
    final sorted =
        events
            .asMap()
            .entries
            .where((e) => (e.value['date'] as String).compareTo(day) <= 0)
            .toList()
          ..sort((a, b) {
            final d = (a.value['date'] as String).compareTo(b.value['date']);
            return d == 0 ? a.key.compareTo(b.key) : d;
          });
    for (final item in sorted) {
      final e = item.value;
      final n = cents(e['amount']);
      if (e['type'] == 'APARTAR') held += n;
      if (e['type'] == 'LIBERAR') held -= n;
      if (e['type'] == 'REAL') held = math.max(0, held - n);
    }
    return held;
  }

  int requiredAt(String day) => funding
      .where((e) => (e['date'] as String).compareTo(day) <= 0)
      .fold(0, (s, e) => s + cents(e['amount']));
  int reserveGap(String day) =>
      math.max(0, requiredAt(day) - executedAt(day) - heldAt(day));
  String get status => executed >= amount
      ? 'COMPLETO'
      : executed > 0
      ? 'PARCIAL'
      : 'PENDIENTE';
}

class ControlPlan {
  final String id, name, start, end, status, notes;
  final int revision;
  final Map<String, int?> opening;
  final Map<String, int> floors;
  final List<ControlEntry> entries, baseline;
  const ControlPlan({
    required this.id,
    required this.name,
    required this.start,
    required this.end,
    this.status = 'BORRADOR',
    this.notes = '',
    this.revision = 0,
    this.opening = const {'BANCO': null, 'BOVEDA': null, 'CAJA': null},
    this.floors = const {'BANCO': 25000000, 'BOVEDA': 0, 'CAJA': 0},
    this.entries = const [],
    this.baseline = const [],
  });
  factory ControlPlan.fromJson(Map<String, dynamic> j, {int revision = 0}) =>
      ControlPlan(
        id: j['id'],
        name: j['name'],
        start: j['start'],
        end: j['end'],
        status: j['status'] ?? 'BORRADOR',
        notes: j['notes'] ?? '',
        revision: revision,
        opening: Map<String, dynamic>.from(
          j['opening'] ?? {'BANCO': null, 'BOVEDA': null, 'CAJA': null},
        ).map((k, v) => MapEntry(k, v == null ? null : cents(v))),
        floors: Map<String, dynamic>.from(
          j['floors'] ?? {'BANCO': 25000000, 'BOVEDA': 0, 'CAJA': 0},
        ).map((k, v) => MapEntry(k, cents(v))),
        entries: (j['entries'] as List? ?? [])
            .map((x) => ControlEntry.fromJson(Map<String, dynamic>.from(x)))
            .toList(),
        baseline: (j['baseline'] as List? ?? [])
            .map((x) => ControlEntry.fromJson(Map<String, dynamic>.from(x)))
            .toList(),
      );
  Map<String, dynamic> toJson() => {
    'id': id,
    'name': name,
    'start': start,
    'end': end,
    'status': status,
    'notes': notes,
    'opening': opening,
    'floors': floors,
    'entries': entries.map((x) => x.toJson()).toList(),
    'baseline': baseline.map((x) => x.toJson()).toList(),
  };
  ControlPlan change(Map<String, dynamic> v) =>
      ControlPlan.fromJson({...toJson(), ...v}, revision: revision);
  ControlPlan replace(ControlEntry entry) => change({
    'entries': [
      ...entries.where((e) => e.id != entry.id).map((e) => e.toJson()),
      entry.toJson(),
    ],
  });
  bool get openingComplete =>
      ['BANCO', 'BOVEDA', 'CAJA'].every((k) => opening[k] != null);
  int actualCash(String channel, String day) =>
      (opening[channel] ?? 0) +
      entries
          .where((e) => e.channel == channel)
          .fold(
            0,
            (s, e) => s + (e.kind == 'COBRO' ? 1 : -1) * e.executedAt(day),
          );
  int held(String channel, String day) => entries
      .where((e) => e.channel == channel)
      .fold(0, (s, e) => s + e.heldAt(day));
  int free(String channel, String day) =>
      actualCash(channel, day) - held(channel, day) - (floors[channel] ?? 0);

  /// Starts from actual cash at cutoff, never adds an actual collection twice.
  /// Overdue pending items remain visible at cutoff; unconfirmed receipts only
  /// participate in the explicit commercial-target scenario.
  int projected(
    String channel,
    String cutoff,
    String through, {
    bool targets = false,
  }) {
    if (through.compareTo(cutoff) < 0) return actualCash(channel, through);
    var n = actualCash(channel, cutoff);
    for (final e in entries.where(
      (e) => e.channel == channel && e.date.compareTo(through) <= 0,
    )) {
      if (e.kind == 'COBRO' && e.confidence != 'CONFIRMADO' && !targets) {
        continue;
      }
      n +=
          (e.kind == 'COBRO' ? 1 : -1) *
          math.max(0, e.amount - e.executedAt(cutoff));
    }
    return n;
  }

  int projectedFree(
    String channel,
    String cutoff,
    String through, {
    bool targets = false,
  }) {
    final cash = projected(channel, cutoff, through, targets: targets);
    final pendingReserves = entries
        .where(
          (e) =>
              e.channel == channel &&
              e.kind == 'PAGO' &&
              e.date.compareTo(through) > 0,
        )
        .fold<int>(
          0,
          (s, e) =>
              s +
              math.max(
                e.heldAt(cutoff),
                math.max(0, e.requiredAt(through) - e.executedAt(cutoff)),
              ),
        );
    return cash - pendingReserves - (floors[channel] ?? 0);
  }

  ControlPlan transfer(
    String id,
    String from,
    String to,
    int amount,
    String date,
    String reason,
  ) {
    if (from == to ||
        !['BANCO', 'BOVEDA', 'CAJA'].contains(from) ||
        !['BANCO', 'BOVEDA', 'CAJA'].contains(to) ||
        !openingComplete ||
        amount <= 0 ||
        amount > free(from, date) ||
        reason.trim().isEmpty ||
        !validControlDate(date) ||
        date.compareTo(start) < 0 ||
        date.compareTo(end) > 0 ||
        date.compareTo(controlDate(DateTime.now())) > 0) {
      throw const FormatException(
        'Revisa fecha, cuentas, motivo y disponible libre.',
      );
    }
    var p = this;
    for (final kind in ['PAGO', 'COBRO']) {
      p = p.replace(
        ControlEntry(
          id: '$id-$kind',
          date: date,
          kind: kind,
          category: 'TRASPASO',
          name: 'Traspaso $from → $to',
          channel: kind == 'PAGO' ? from : to,
          amount: amount,
          confidence: 'CONFIRMADO',
          source: 'interno:$id',
          events: [
            {
              'type': 'REAL',
              'amount': amount,
              'date': date,
              'reference': reason,
            },
          ],
        ),
      );
    }
    return p;
  }

  String? validate() {
    if (name.trim().isEmpty ||
        !validControlDate(start) ||
        !validControlDate(end) ||
        start.compareTo(end) > 0) {
      return 'Revisa nombre y periodo.';
    }
    if (floors.values.any((n) => n < 0) ||
        opening.values.any((n) => n != null && n < 0)) {
      return 'Saldos y pisos no pueden ser negativos.';
    }
    final ids = <String>{};
    for (final e in entries) {
      if (!validControlDate(e.date) ||
          !ids.add(e.id) ||
          e.name.trim().isEmpty ||
          e.amount <= 0 ||
          e.amount > 100000000000000 ||
          !controlChannels.contains(e.channel) ||
          !['COBRO', 'PAGO'].contains(e.kind) ||
          !controlCategories.contains(e.category) ||
          !['CONFIRMADO', 'META', 'CONDICIONAL'].contains(e.confidence)) {
        return 'Hay partidas inválidas o repetidas.';
      }
      if (e.date.compareTo(start) < 0 || e.date.compareTo(end) > 0) {
        return 'Una partida está fuera del periodo.';
      }
      if (e.executed > e.amount) {
        return 'El importe no puede ser menor a lo ya registrado.';
      }
      if (e.funding.any(
            (f) =>
                cents(f['amount']) < 0 ||
                (f['date'] as String).compareTo(e.date) > 0,
          ) ||
          e.funding.fold<int>(0, (s, f) => s + cents(f['amount'])) > e.amount) {
        return 'Las aportaciones exceden la partida o su vencimiento.';
      }
      for (final event in e.events) {
        if (!validControlDate(event['date']) ||
            !['REAL', 'APARTAR', 'LIBERAR'].contains(event['type']) ||
            cents(event['amount']) <= 0 ||
            (event['date'] as String).compareTo(start) < 0 ||
            (event['date'] as String).compareTo(end) > 0) {
          return 'Movimiento interno inválido.';
        }
      }
      if (e.heldAt('9999-12-31') < 0 || e.heldAt('9999-12-31') > e.pending) {
        return 'Reserva fuera del saldo pendiente.';
      }
    }
    return null;
  }

  ControlPlan record(
    String id,
    String type,
    int amount,
    String date,
    String reference,
  ) {
    final e = entries.singleWhere((e) => e.id == id);
    if (e.channel == 'POR_ASIGNAR') {
      throw const FormatException(
        'Asigna banco, bóveda o caja antes de registrar.',
      );
    }
    if (!validControlDate(date) ||
        amount <= 0 ||
        date.compareTo(start) < 0 ||
        date.compareTo(end) > 0 ||
        date.compareTo(controlDate(DateTime.now())) > 0) {
      throw const FormatException(
        'Usa un importe positivo y una fecha real dentro del periodo.',
      );
    }
    if (type == 'REAL' && (amount > e.pending || reference.trim().isEmpty)) {
      throw const FormatException(
        'Revisa el saldo pendiente e indica comprobante o referencia.',
      );
    }
    if (type != 'REAL' && e.kind != 'PAGO') {
      throw const FormatException('Sólo se aparta para pagos.');
    }
    if (type == 'APARTAR' &&
        (amount > e.pending - e.heldAt(date) ||
            !openingComplete ||
            e.channel == 'POR_ASIGNAR' ||
            amount > free(e.channel, date))) {
      throw const FormatException(
        'No hay disponible libre suficiente o falta asignar los saldos.',
      );
    }
    if (type == 'LIBERAR' && amount > e.heldAt(date)) {
      throw const FormatException('No puedes liberar más de lo apartado.');
    }
    if (e.events.isNotEmpty && date.compareTo(e.events.last['date']) < 0) {
      throw const FormatException(
        'Registra después del último movimiento de esta partida.',
      );
    }
    final result = replace(
      e.change({
        'events': [
          ...e.events,
          {
            'type': type,
            'amount': amount,
            'date': date,
            'reference': reference,
          },
        ],
      }),
    );
    final error = result.validate();
    if (error != null) throw FormatException(error);
    return result;
  }
}
