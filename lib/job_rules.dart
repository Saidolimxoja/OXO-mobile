import 'api/models.dart';

/// Длина ИНН (СТИР) организации.
const innLength = 9;

const _countryCode = '998';
const _phonePrefix = '+$_countryCode';
const _nationalLength = 9;

/// Границы групп национальной части номера: `90 123-45-67`.
const _phoneGroupEnds = [2, 5, 7, 9];
const _phoneGroupSeparators = [' ', '-', '-'];

final _nonDigits = RegExp(r'\D');

String _digitsOnly(String raw) => raw.replaceAll(_nonDigits, '');

/// Только цифры из введённого, не больше [innLength].
String innDigits(String raw) {
  final digits = _digitsOnly(raw);
  return digits.length > innLength ? digits.substring(0, innLength) : digits;
}

bool isValidInn(String raw) => RegExp('^\\d{$innLength}\$').hasMatch(raw);

/// 9 цифр номера без кода страны; лишние цифры отбрасываются.
String _nationalDigits(String raw) {
  var digits = _digitsOnly(raw);
  if (digits.startsWith(_countryCode)) digits = digits.substring(_countryCode.length);

  return digits.length > _nationalLength ? digits.substring(0, _nationalLength) : digits;
}

/// `+998XXXXXXXXX` или null, если номер неполный.
String? normalizeUzPhone(String raw) {
  final digits = _digitsOnly(raw);
  final national = digits.startsWith(_countryCode) && digits.length == _countryCode.length + _nationalLength
      ? digits.substring(_countryCode.length)
      : digits;

  return national.length == _nationalLength ? '$_phonePrefix$national' : null;
}

/// Вид номера в поле по мере ввода: `+998 90 123-45-67`.
String formatUzPhone(String raw) {
  final national = _nationalDigits(raw);
  if (national.isEmpty) return '';

  final buffer = StringBuffer('$_phonePrefix ');
  var start = 0;
  for (var i = 0; i < _phoneGroupEnds.length && start < national.length; i++) {
    final end = _phoneGroupEnds[i] < national.length ? _phoneGroupEnds[i] : national.length;
    if (i > 0) buffer.write(_phoneGroupSeparators[i - 1]);
    buffer.write(national.substring(start, end));
    start = end;
  }

  return buffer.toString();
}

/// Организации, в названии которых есть [query] (подстрока, без учёта регистра).
List<OrgMatch> filterOrgs(List<OrgMatch> all, String query) {
  final needle = query.trim().toLowerCase();
  if (needle.isEmpty) return all;

  return all.where((org) => org.name.toLowerCase().contains(needle)).toList();
}
