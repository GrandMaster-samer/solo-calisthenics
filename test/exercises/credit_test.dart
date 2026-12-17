import 'package:flutter_test/flutter_test.dart';
import 'package:solo_calisthenics/features/exercises/domain/credit.dart';

void main() {
  group('credit name', () {
    test('accepts ordinary names and handles, in any script', () {
      for (final ok in [
        'Samer',
        'Samer Monzer',
        'samer_monzer',
        '@grandmaster.samer',
        "O'Brien",
        'سامر منذر',
        'Coach-7',
      ]) {
        expect(CreditRules.isValidName(ok), isTrue, reason: ok);
      }
    });

    test('refuses empty, padded, overlong, markup and control characters', () {
      final bad = [
        null,
        '',
        ' Samer',
        'Samer ',
        'Sa  mer',
        '...',
        'A' * (CreditRules.maxNameLength + 1),
        '<b>Samer</b>',
        'Samer<script>',
        'javascript:alert(1)',
        'Samer\nMonzer',
        'Samer\u202Ereversed', // right-to-left override
        'Samer\u2066x\u2069', // bidi isolate
        'Samer\u0000',
        'https://x.com/samer',
        'Samer 😀',
      ];
      for (final b in bad) {
        expect(CreditRules.isValidName(b), isFalse, reason: '$b');
      }
    });
  });

  group('profile link', () {
    test('accepts https links to the known platforms', () {
      for (final ok in [
        'https://instagram.com/samer',
        'https://www.instagram.com/samer/',
        'https://www.tiktok.com/@samer',
        'https://youtube.com/@samer',
        'https://youtu.be/abc',
        'https://x.com/samer',
        'https://www.facebook.com/samer?ref=1',
        'https://WWW.INSTAGRAM.COM/samer',
      ]) {
        expect(CreditRules.safeProfileUrl(ok), isNotNull, reason: ok);
      }
    });

    test(
      'refuses other schemes, hosts, look-alikes, credentials and ports',
      () {
        for (final bad in [
          null,
          '',
          'http://instagram.com/samer',
          'javascript:alert(1)',
          'intent://instagram.com/samer',
          'file:///etc/passwd',
          'https://evil.com/instagram.com',
          'https://instagram.com.evil.com/samer',
          'https://evilinstagram.com/samer',
          'https://user:pass@instagram.com/samer',
          'https://instagram.com:8443/samer',
          'instagram.com/samer',
          'https://instagram.com/${'a' * CreditRules.maxUrlLength}',
        ]) {
          expect(CreditRules.safeProfileUrl(bad), isNull, reason: '$bad');
        }
      },
    );
  });
}
