import 'package:release_bot/html.dart';
import 'package:release_bot/release_notes.dart';
import 'package:release_bot/version.dart';
import 'package:test/test.dart';

void main() {
  group('extractUzbekBullets', () {
    test('reads bullets under a bold header until the next bold header', () {
      const body = '**Summary**\n- english\n\n**Özbekça**\n- Birinçi\n* Ikkinçi\nmatn\n\n**Boşqa**\n- ignored';
      expect(extractUzbekBullets(body), ['Birinçi', 'Ikkinçi']);
    });

    test('accepts ## and ### headings, case-insensitive, CRLF', () {
      expect(extractUzbekBullets('## ÖZBEKÇA\r\n- A\r\n'), ['A']);
      expect(extractUzbekBullets('### özbekça\n- B\n# Next\n- C'), ['B']);
    });

    test('returns empty without a section or body', () {
      expect(extractUzbekBullets('**Summary**\n- x'), isEmpty);
      expect(extractUzbekBullets(null), isEmpty);
    });

    test('falls back to the PR title', () {
      expect(bulletsForPr(title: 'Fix login', body: '**Summary**\n- x'), ['Fix login']);
      expect(bulletsForPr(title: 'Fix login', body: '**Özbekça**\n- Kirişni tuzatdik'), ['Kirişni tuzatdik']);
    });
  });

  group('changesAndroidApp', () {
    test('app code, Android project or assets — goes into the release notes', () {
      expect(changesAndroidApp(['lib/screens/job_form_screen.dart']), isTrue);
      expect(changesAndroidApp(['android/app/proguard-rules.pro']), isTrue);
      expect(changesAndroidApp(['assets/icon/icon.png']), isTrue);
      expect(changesAndroidApp(['tools/release_bot/lib/bot.dart', 'lib/config.dart']), isTrue);
    });

    test('bot, CI, iOS-only and version-bump PRs — left out', () {
      expect(changesAndroidApp(['tools/release_bot/lib/bot.dart']), isFalse);
      expect(changesAndroidApp(['.github/workflows/ci.yml']), isFalse);
      expect(changesAndroidApp(['ios/Runner/Info.plist']), isFalse);
      expect(changesAndroidApp(['pubspec.yaml']), isFalse);
      expect(changesAndroidApp([]), isFalse);
    });
  });

  group('parsePrNumbers', () {
    test('reads merge and squash commits, deduplicated, in order', () {
      final numbers = parsePrNumbers([
        'Merge pull request #12 from org/feat/a\n\nbody',
        'Add thing (#7)',
        'Merge pull request #12 from org/feat/a',
        'plain commit',
        'Subject has none\nbody mentions (#99)',
      ]);
      expect(numbers, [12, 7]);
    });
  });

  group('AppVersion', () {
    test('compares x.y.z first, then the build number', () {
      AppVersion v(String s) => AppVersion.parse(s);
      expect(v('1.2.4+1').compareTo(v('1.2.3+99')), greaterThan(0));
      expect(v('1.2.3+8').compareTo(v('1.2.3+7')), greaterThan(0));
      expect(v('1.10.0+1').compareTo(v('1.9.0+1')), greaterThan(0));
      expect(v('1.2.3+7'), v('1.2.3+7'));
    });

    test('parses the pubspec version line', () {
      expect(AppVersion.fromPubspec('name: x\nversion: 1.2.4+7\n').toString(), '1.2.4+7');
    });

    test('rejects garbage', () {
      expect(() => AppVersion.parse('abc'), throwsFormatException);
    });
  });

  group('escapeHtml', () {
    test('escapes markup characters', () {
      expect(escapeHtml('a < b & c > d'), 'a &lt; b &amp; c &gt; d');
    });
  });

  group('buildReleaseMessage', () {
    const previous = AppVersion(1, 2, 3, 6);
    const current = AppVersion(1, 2, 4, 7);

    test('formats the message with escaped bullets', () {
      final message = buildReleaseMessage(previous: previous, current: current, bullets: ['A & B']);
      expect(message, contains('1.2.3 → <b>1.2.4</b>'));
      expect(message, contains('• A &amp; B'));
      expect(message, contains('<b>arm64</b> — deyarli barça telefonlar uçun'));
    });

    test('uses the minor-fixes note when there are no bullets', () {
      expect(buildReleaseMessage(previous: previous, current: current, bullets: []), contains('• $minorFixesNote'));
    });

    test('shows a rebuild of the same version once, not as "x → x"', () {
      final message = buildReleaseMessage(previous: current, current: current, bullets: []);
      expect(message, contains('Versiya: <b>1.2.4+7</b>'));
      expect(message, isNot(contains('→')));
    });

    test('truncates the bullet list to the limit with an ellipsis', () {
      final bullets = List.generate(500, (i) => 'Bullet number $i with some text');
      final message = buildReleaseMessage(previous: previous, current: current, bullets: bullets);
      expect(message.length, lessThanOrEqualTo(telegramMessageLimit));
      expect(message, contains('\n$truncationMarker\n'));
      expect(message, contains('• Bullet number 0 '));
    });

    test('cuts a single oversized bullet', () {
      final message = buildReleaseMessage(
        previous: previous,
        current: current,
        bullets: ['x' * 5000],
      );
      expect(message.length, lessThanOrEqualTo(telegramMessageLimit));
      expect(message, contains(truncationMarker));
    });

    test('shows full versions when only the build number changed', () {
      final message = buildReleaseMessage(
        previous: const AppVersion(1, 2, 4, 6),
        current: current,
        bullets: ['A'],
      );
      expect(message, contains('1.2.4+6 → <b>1.2.4+7</b>'));
    });
  });

  group('buildDevBuildMessage', () {
    test('names the commit and the test server and lists the merged changes', () {
      final message = buildDevBuildMessage(
        version: const AppVersion(1, 2, 3, 6),
        sha: 'abcdef1234567890',
        apiBaseUrl: 'https://dev.example.uz',
        bullets: ['Yangi <ekran>'],
      );
      expect(message, contains('test versiya'));
      expect(message, contains('<b>1.2.3+6</b> · <code>abcdef1</code>'));
      expect(message, contains('<code>https://dev.example.uz</code>'));
      expect(message, contains('• Yangi &lt;ekran&gt;'));
    });

    test('fits the Telegram limit', () {
      final message = buildDevBuildMessage(
        version: const AppVersion(1, 2, 3, 6),
        sha: 'abcdef1',
        apiBaseUrl: 'https://dev.example.uz',
        bullets: List.generate(500, (i) => 'Bullet number $i with some text'),
      );
      expect(message.length, lessThanOrEqualTo(telegramMessageLimit));
    });
  });

  test('buildLatestReleaseReply shows the escaped version and no Telegram id', () {
    final reply = buildLatestReleaseReply('1.2.3+6<');
    expect(reply, contains('<b>1.2.3+6&lt;</b>'));
    expect(reply, isNot(contains('ID')));
  });

  test('buildPrNotice escapes the title and lists bullets', () {
    final notice = buildPrNotice(
      repo: 'OXO-backend',
      baseBranch: 'dev',
      title: 'Fix <b>',
      bullets: ['Bir'],
      url: 'https://github.com/o/r/pull/1',
    );
    expect(notice.split('\n'), [
      '<b>OXO-backend</b> · dev ga qöşildi',
      '<b>Fix &lt;b&gt;</b>',
      '- Bir',
      'https://github.com/o/r/pull/1',
    ]);
  });
}
