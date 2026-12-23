// [agent] Who asks to connect (task 41). Only an ID listed in the panel's «Сотрудники» is shown as our
// specialist; anyone else gets a warning, never the brand as a guarantee. The name RustDesk sends is set by
// whoever connects, so it is not shown for an unknown ID. Pure, so it is unit-tested without the native bridge.

/// Seconds the client has to press «Принять» before the request declines by itself (owner: 60 s).
const kYpAcceptSeconds = 60;

/// Seconds between reminder sounds while the request waits.
const kYpAcceptRingEvery = 15;

enum RequesterKind {
  /// The bridge has not answered yet.
  checking,

  /// The ID is in «Сотрудники».
  staff,

  /// The bridge does not know the ID.
  unknown,

  /// The bridge could not be asked (offline, error): neither ours nor a stranger for sure.
  unverified,
}

class Requester {
  final RequesterKind kind;

  /// The staff name from the bridge; empty unless [kind] is staff.
  final String name;
  const Requester(this.kind, [this.name = '']);

  static const checking = Requester(RequesterKind.checking);
  static const unknown = Requester(RequesterKind.unknown);
  static const unverified = Requester(RequesterKind.unverified);
}

/// "123456789" → "123 456 789", as the home screen shows IDs.
String formatRustdeskId(String id) {
  final digits = id.replaceAll(' ', '');
  if (!RegExp(r'^\d{7,}$').hasMatch(digits)) return id;
  final b = StringBuffer();
  for (var i = 0; i < digits.length; i++) {
    if (i > 0 && (digits.length - i) % 3 == 0) b.write(' ');
    b.write(digits[i]);
  }
  return b.toString();
}

class RequestText {
  final String title;
  final String subtitle;

  /// Red warning styling, and «Отклонить» is the main button.
  final bool warn;
  const RequestText(this.title, this.subtitle, {this.warn = false});
}

/// Header of the «просит подключиться» window.
RequestText requestText(Requester r, String rustdeskId) {
  final id = formatRustdeskId(rustdeskId);
  switch (r.kind) {
    case RequesterKind.staff:
      return RequestText('${r.name.isEmpty ? 'Специалист' : r.name} просит подключиться',
          'Специалист техподдержки «Я ПОМОГУ!»');
    case RequesterKind.unknown:
      return RequestText('Неизвестный ID $id просит подключиться',
          'Этого ID нет среди специалистов «Я ПОМОГУ!». Не принимайте, если вы не просили помощь.',
          warn: true);
    case RequesterKind.unverified:
      return RequestText('ID $id просит подключиться',
          'Не удалось проверить, кто это. Принимайте, только если вы сами просили помощь.',
          warn: true);
    case RequesterKind.checking:
      return RequestText('ID $id просит подключиться', 'Проверяем, кто подключается…');
  }
}

/// The session banner's line as (lead, bold, tail). A stranger is never called «техник».
(String, String, String) sessionLine(Requester r, String rustdeskId, {required bool byPassword}) {
  final how = byPassword ? ' подключился по паролю' : ' подключён к вашему компьютеру';
  if (r.kind == RequesterKind.staff) return ('Техник ', r.name.isEmpty ? 'IT-отдела' : r.name, how);
  if (r.kind == RequesterKind.unknown) return ('Подключён ', 'неизвестный ID ${formatRustdeskId(rustdeskId)}', '');
  return ('Подключён ', 'ID ${formatRustdeskId(rustdeskId)}', '');
}
