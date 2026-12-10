import 'package:flutter_test/flutter_test.dart';
import 'package:oxo_mobile/api/models.dart';
import 'package:oxo_mobile/job_rules.dart';

OrgMatch _org(int id, String name) => OrgMatch.fromJson({'id': id, 'name': name});

void main() {
  test('ИНН: остаются только цифры, не больше 9', () {
    expect(innDigits('200 256-5461'), '200256546');
    expect(innDigits('abc'), '');
  });

  test('ИНН валиден только при ровно 9 цифрах', () {
    expect(isValidInn('200256546'), isTrue);
    expect(isValidInn('20025654'), isFalse);
    expect(isValidInn('2002565461'), isFalse);
  });

  test('телефон: приводится к +998XXXXXXXXX или null', () {
    expect(normalizeUzPhone('+998 90 123-45-67'), '+998901234567');
    expect(normalizeUzPhone('998901234567'), '+998901234567');
    expect(normalizeUzPhone('901234567'), '+998901234567');
    expect(normalizeUzPhone('90123456'), isNull);
    expect(normalizeUzPhone(''), isNull);
  });

  test('телефон: форматируется по мере ввода', () {
    expect(formatUzPhone('998901234567'), '+998 90 123-45-67');
    expect(formatUzPhone('+998 90 123'), '+998 90 123');
    expect(formatUzPhone('9989'), '+998 9');
    expect(formatUzPhone(''), '');
    expect(formatUzPhone('99890123456789'), '+998 90 123-45-67');
  });

  test('поиск организаций: подстрока без учёта регистра, пустой запрос — всё', () {
    final all = [_org(1, 'Urgut tumani 12-MAKTAB'), _org(2, 'Андижон 5-МАКТАБ')];

    expect(filterOrgs(all, 'maktab').map((o) => o.id), [1]);
    expect(filterOrgs(all, 'мактаб').map((o) => o.id), [2]);
    expect(filterOrgs(all, '').length, 2);
    expect(filterOrgs(all, '  ').length, 2);
  });
}
