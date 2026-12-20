import 'package:flutter/services.dart';

// [agent] Task 32: a Russian phone field that already holds «+7» and shows the mask
// «+7 (___) ___-__-__». The client types or pastes the number in any usual form —
// «89131234567», «+7 913 123-45-67», «79131234567» — and the field keeps the 10 national digits.

const kRuPhonePrefix = '+7 ';
const kRuPhoneMask = '+7 (___) ___-__-__';

/// The national digits (up to 10) in [text]: a leading «+7» is the country code, and in an
/// 11-digit number a leading 8 or 7 is the trunk prefix.
String ruPhoneNational(String text) {
  var t = text.trimLeft();
  if (t.startsWith('+7')) t = t.substring(2);
  var d = t.replaceAll(RegExp(r'\D'), '');
  if (d.length > 10 && (d[0] == '8' || d[0] == '7')) d = d.substring(1);
  return d.length > 10 ? d.substring(0, 10) : d;
}

/// «9131234567» → «+7 (913) 123-45-67»; a partial number gets separators only before digits that are
/// there, so Backspace always removes a digit.
String formatRuPhone(String national) {
  final d = national;
  final b = StringBuffer(kRuPhonePrefix);
  for (var i = 0; i < d.length; i++) {
    if (i == 0) b.write('(');
    if (i == 3) b.write(') ');
    if (i == 6 || i == 8) b.write('-');
    b.write(d[i]);
  }
  return b.toString();
}

/// Exactly 10 national digits — «Далее» and «Отправить» wait for this.
bool isCompleteRuPhone(String text) => ruPhoneNational(text).length == 10;

/// What the bridge gets: «+79131234567» (the bridge matches GLPI contacts by the last 10 digits).
String ruPhoneE164(String text) => '+7${ruPhoneNational(text)}';

/// Keeps the field in the «+7 (913) 123-45-67» form while the client types, pastes or deletes.
class RuPhoneInputFormatter extends TextInputFormatter {
  /// A trunk 8 (or 7) typed as the first digit is dropped once; typed again right after, it stays —
  /// so an «8xx» area code (812, 843…) can still be typed.
  bool _trunkDropped = false;

  @override
  TextEditingValue formatEditUpdate(TextEditingValue oldValue, TextEditingValue newValue) {
    final oldNat = ruPhoneNational(oldValue.text);
    var nat = ruPhoneNational(newValue.text);
    final cursorAtEnd = !newValue.selection.isValid || newValue.selection.baseOffset >= newValue.text.length;

    // The number is complete: an eleventh typed digit is ignored (it must not shift the others out).
    if (oldNat.length == 10 && newValue.text.length == oldValue.text.length + 1) return oldValue;
    if (oldNat.isNotEmpty && nat.isEmpty) _trunkDropped = false;

    int? cursorDigits;
    // Backspace over a separator: nothing but punctuation went away — remove the digit before it.
    if (newValue.text.length < oldValue.text.length && nat == oldNat && nat.isNotEmpty) {
      final at = _digitsBefore(newValue.text, newValue.selection.baseOffset).clamp(0, nat.length);
      if (at > 0) {
        nat = nat.substring(0, at - 1) + nat.substring(at);
        cursorDigits = at - 1;
      }
    } else if (oldNat.isEmpty && (nat == '8' || nat == '7') && !_trunkDropped) {
      // «8» or «7» typed first is the trunk prefix, the field already has +7.
      _trunkDropped = true;
      nat = '';
    }

    final text = formatRuPhone(nat);
    var offset = text.length;
    if (!cursorAtEnd && newValue.text.length <= oldValue.text.length + 1) {
      final k = (cursorDigits ?? _digitsBefore(newValue.text, newValue.selection.baseOffset)).clamp(0, nat.length);
      offset = _offsetAfterDigits(text, k);
    }
    return TextEditingValue(text: text, selection: TextSelection.collapsed(offset: offset));
  }

  /// National digits in text[0, offset): the country code «+7» at the start is not counted.
  static int _digitsBefore(String text, int offset) {
    if (offset < 0) return 0;
    final head = text.substring(0, offset.clamp(0, text.length));
    final t = head.trimLeft();
    final rest = t.startsWith('+7') ? t.substring(2) : (t.startsWith('+') ? t.substring(1) : t);
    return rest.replaceAll(RegExp(r'\D'), '').length;
  }

  static int _offsetAfterDigits(String formatted, int k) {
    if (k <= 0) return formatted.length > kRuPhonePrefix.length ? kRuPhonePrefix.length + 1 : kRuPhonePrefix.length;
    var seen = 0;
    for (var i = kRuPhonePrefix.length; i < formatted.length; i++) {
      if (RegExp(r'\d').hasMatch(formatted[i])) {
        seen++;
        if (seen == k) return i + 1;
      }
    }
    return formatted.length;
  }
}
