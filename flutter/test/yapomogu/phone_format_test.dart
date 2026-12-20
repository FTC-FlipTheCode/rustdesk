import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_hbb/yapomogu/phone_format.dart';

TextEditingValue _v(String text, [int? cursor]) =>
    TextEditingValue(text: text, selection: TextSelection.collapsed(offset: cursor ?? text.length));

/// Types [chars] one by one at the end of the field, as a keyboard would.
String _type(RuPhoneInputFormatter f, String chars, {String start = kRuPhonePrefix}) {
  var value = _v(start);
  for (final c in chars.split('')) {
    value = f.formatEditUpdate(value, _v(value.text + c));
  }
  return value.text;
}

/// Pastes [text] at the end of the field.
String _paste(String text, {String start = kRuPhonePrefix}) =>
    RuPhoneInputFormatter().formatEditUpdate(_v(start), _v(start + text)).text;

void main() {
  group('ruPhoneNational', () {
    test('any usual way of writing a number gives the 10 national digits', () {
      for (final s in ['89131234567', '+7 913 123-45-67', '79131234567', '+79131234567', '8 (913) 123-45-67',
          '9131234567', '+7 (913) 123-45-67']) {
        expect(ruPhoneNational(s), '9131234567', reason: s);
      }
    });
    test('a 10-digit number starting with 8 is an 8xx area code, not a trunk prefix', () {
      expect(ruPhoneNational('8121234567'), '8121234567');
    });
    test('more than 10 digits are cut', () => expect(ruPhoneNational('+7 913 123 45 67 89'), '9131234567'));
  });

  group('formatRuPhone', () {
    test('full and partial numbers', () {
      expect(formatRuPhone(''), '+7 ');
      expect(formatRuPhone('9'), '+7 (9');
      expect(formatRuPhone('913'), '+7 (913');
      expect(formatRuPhone('9131'), '+7 (913) 1');
      expect(formatRuPhone('9131234'), '+7 (913) 123-4');
      expect(formatRuPhone('913123456'), '+7 (913) 123-45-6');
      expect(formatRuPhone('9131234567'), '+7 (913) 123-45-67');
    });
    test('the mask has the same shape', () => expect(kRuPhoneMask.length, formatRuPhone('9131234567').length));
  });

  group('complete number and what the bridge gets', () {
    test('exactly 10 digits', () {
      expect(isCompleteRuPhone('+7 (913) 123-45-67'), isTrue);
      expect(isCompleteRuPhone('+7 (913) 123-45-6'), isFalse);
      expect(isCompleteRuPhone('+7 '), isFalse);
    });
    test('+7 and 10 digits', () => expect(ruPhoneE164('+7 (913) 123-45-67'), '+79131234567'));
  });

  group('RuPhoneInputFormatter', () {
    test('paste of 89131234567, +7 913 123-45-67 and 79131234567', () {
      for (final s in ['89131234567', '+7 913 123-45-67', '79131234567', '+79131234567']) {
        expect(_paste(s), '+7 (913) 123-45-67', reason: s);
      }
    });
    test('paste over a selected whole field', () {
      final f = RuPhoneInputFormatter();
      expect(f.formatEditUpdate(_v('+7 (999) 000-00-00'), _v('89131234567')).text, '+7 (913) 123-45-67');
    });
    test('a leading 8 or 7 typed first is dropped', () {
      expect(_type(RuPhoneInputFormatter(), '89131234567'), '+7 (913) 123-45-67');
      expect(_type(RuPhoneInputFormatter(), '79131234567'), '+7 (913) 123-45-67');
      expect(_type(RuPhoneInputFormatter(), '9131234567'), '+7 (913) 123-45-67');
    });
    test('an 8xx area code can be typed after the trunk 8', () {
      expect(_type(RuPhoneInputFormatter(), '88121234567'), '+7 (812) 123-45-67');
    });
    test('an eleventh digit is ignored', () {
      expect(_type(RuPhoneInputFormatter(), '91312345678'), '+7 (913) 123-45-67');
    });
    test('letters are ignored and +7 cannot be deleted', () {
      final f = RuPhoneInputFormatter();
      expect(f.formatEditUpdate(_v('+7 '), _v('+7 a')).text, '+7 ');
      expect(f.formatEditUpdate(_v('+7 '), _v('+7')).text, '+7 ');
      expect(f.formatEditUpdate(_v('+7 (9'), _v('')).text, '+7 ');
    });
    test('Backspace removes digits, also right after a separator', () {
      final f = RuPhoneInputFormatter();
      expect(f.formatEditUpdate(_v('+7 (913) 1'), _v('+7 (913) ')).text, '+7 (913');
      // Backspace right after «-»: the digit before the dash goes, the cursor stays there.
      final d = f.formatEditUpdate(_v('+7 (913) 123-4', 13), _v('+7 (913) 1234', 12));
      expect(d.text, '+7 (913) 124');
      expect(d.selection.baseOffset, '+7 (913) 12'.length);
      // Backspace over «)» in the middle: the digit before it goes.
      final v = f.formatEditUpdate(_v('+7 (913) 123-45-67', 8), _v('+7 (913 123-45-67', 7));
      expect(v.text, '+7 (911) 234-56-7');
      expect(v.selection.baseOffset, '+7 (91'.length);
    });
    test('the trunk 8 is dropped again after the field was cleared', () {
      final f = RuPhoneInputFormatter();
      var v = f.formatEditUpdate(_v('+7 '), _v('+7 8'));
      expect(v.text, '+7 ');
      v = f.formatEditUpdate(v, _v('+7 9'));
      v = f.formatEditUpdate(v, _v('+7 '));
      expect(v.text, '+7 ');
      expect(f.formatEditUpdate(v, _v('+7 8')).text, '+7 ');
    });
  });
}
