import 'git_repo.dart';
import 'html.dart';
import 'version.dart';

const telegramMessageLimit = 4096;
const minorFixesNote = 'Kiçik tuzatişlar';
const truncationMarker = '…';

final _mergeCommit = RegExp(r'Merge pull request #(\d+)');
final _squashCommit = RegExp(r'\(#(\d+)\)');
final _uzbekHeader = RegExp(r'^(\*\*özbekça\*\*|#{2,3}\s*özbekça)$');
final _boldHeader = RegExp(r'^\*\*[^*]+\*\*$');
final _bullet = RegExp(r'^[-*]\s+(.+)$');

/// PR numbers from merge-commit and squash-commit subjects, in order, without duplicates.
List<int> parsePrNumbers(Iterable<String> commitMessages) {
  final numbers = <int>[];
  for (final message in commitMessages) {
    final subject = message.split('\n').first;
    final match = _mergeCommit.firstMatch(subject) ?? _squashCommit.firstMatch(subject);
    if (match == null) continue;

    final number = int.parse(match.group(1)!);
    if (!numbers.contains(number)) numbers.add(number);
  }
  return numbers;
}

/// Bullets of the «Özbekça» section of a PR body; empty when there is none.
List<String> extractUzbekBullets(String? body) {
  if (body == null) return const [];

  final bullets = <String>[];
  var inSection = false;
  for (final rawLine in body.split('\n')) {
    final line = rawLine.trim();

    if (!inSection) {
      inSection = _uzbekHeader.hasMatch(line.toLowerCase());
      continue;
    }

    if (_boldHeader.hasMatch(line) || line.startsWith('#')) break;

    final match = _bullet.firstMatch(line);
    if (match != null) bullets.add(match.group(1)!.trim());
  }
  return bullets;
}

/// Folders of the Android app: a PR changing anything here is visible to employees.
/// `pubspec.yaml` is left out on purpose: alone it means a version bump or a dependency
/// update, whose PR only repeats the notes of the real change.
const androidAppPaths = ['lib/', 'android/', 'assets/'];

/// Whether a PR with these changed files belongs in the employees' release notes: the bot,
/// CI, iOS-only and version-bump PRs do not.
bool changesAndroidApp(Iterable<String> files) =>
    files.any((file) => androidAppPaths.any(file.startsWith));

/// Bullets for one PR: its Özbekça section, or the PR title as a fallback.
List<String> bulletsForPr({required String title, required String? body}) {
  final bullets = extractUzbekBullets(body);
  return bullets.isEmpty ? [title] : bullets;
}

const _abiHint = [
  '📱 <b>arm64</b> — deyarli barça telefonlar uçun',
  '📱 <b>arm32</b> — faqat eski telefonlar uçun',
];

const noReleaseReply = '⏳ Hozirça reliz yöq. Çiqqanda uni şu yerga özim yuboraman.';

/// Reply to `/start` (and the owners' `/apk`); the APKs follow as files.
String buildLatestReleaseReply(String version) => [
      '👋 <b>Assalomu alaykum!</b>',
      'Bu — «Hudud nazorati» ilovasining boti.',
      '',
      '📦 Sönggi versiya: <b>${escapeHtml(version)}</b>',
      '⬇️ Pastdagi faylni yuklab olib örnating — aks holda yangi funksiyalar işlamaydi.',
      '',
      ..._abiHint,
      '',
      '🔔 Yangi versiya çiqqanda uni şu yerga özim yuboraman.',
    ].join('\n');

/// Prod release for the APK group and the subscribers.
String buildReleaseMessage({
  required AppVersion? previous,
  required AppVersion current,
  required List<String> bullets,
  int limit = telegramMessageLimit,
}) =>
    _fitBullets(
      header: [
        '🚀 <b>Hudud nazorati — yangi versiya!</b>',
        '',
        '📦 Versiya: ${_versionChange(previous, current)}',
      ],
      bulletsTitle: '✨ <b>Nima yangi:</b>',
      bullets: bullets,
      footer: [
        '📥 <b>Qanday örnatiladi:</b>',
        '1️⃣ Pastdagi faylni yuklab oling (odatda <b>arm64</b>)',
        '2️⃣ Faylni oçing va «Örnatiş»ni bosing',
        '3️⃣ Telefon ruxsat sörasa — ruxsat bering',
        '',
        ..._abiHint,
        '',
        '⚠️ Yangilamasangiz, yangi funksiyalar işlamaydi.',
      ],
      limit: limit,
    );

/// `1.2.3 → 1.2.4`. A build-number-only bump would read "1.2.3 → 1.2.3", so the full
/// versions are shown then; a rebuild of the same version shows just that version.
String _versionChange(AppVersion? previous, AppVersion current) {
  if (previous == null || previous == current) return '<b>$current</b>';

  return previous.name == current.name
      ? '$previous → <b>$current</b>'
      : '${previous.name} → <b>${current.name}</b>';
}

/// The dev build for the owners: which commit, which server, what was merged.
String buildDevBuildMessage({
  required AppVersion version,
  required String sha,
  required String apiBaseUrl,
  required List<String> bullets,
  int limit = telegramMessageLimit,
}) =>
    _fitBullets(
      header: [
        '🧪 <b>Hudud nazorati — test versiya</b>',
        '',
        '📦 Versiya: <b>$version</b> · <code>${shortSha(sha)}</code>',
        '🌐 Server: <code>${escapeHtml(apiBaseUrl)}</code>',
      ],
      bulletsTitle: '🆕 <b>Nima qöşildi:</b>',
      bullets: bullets,
      footer: _abiHint,
      limit: limit,
    );

/// [header], the titled bullets and [footer]; drops trailing bullets (then cuts the last
/// one) until the message fits Telegram's [limit].
String _fitBullets({
  required List<String> header,
  required String bulletsTitle,
  required List<String> bullets,
  required List<String> footer,
  required int limit,
}) {
  final items = bullets.isEmpty ? [minorFixesNote] : bullets;

  String compose(List<String> shown, {required bool truncated}) {
    final lines = [
      ...header,
      '',
      bulletsTitle,
      ...shown.map((e) => '• ${escapeHtml(e)}'),
      if (truncated) truncationMarker,
      '',
      ...footer,
    ];
    return lines.join('\n');
  }

  var shown = items;
  var message = compose(shown, truncated: false);
  while (message.length > limit && shown.length > 1) {
    shown = shown.sublist(0, shown.length - 1);
    message = compose(shown, truncated: true);
  }

  if (message.length > limit) {
    // One bullet alone does not fit: cut its text by the overflow.
    final overflow = message.length - limit + truncationMarker.length;
    final only = shown.single;
    final cut = only.substring(0, (only.length - overflow).clamp(0, only.length));
    message = compose(['$cut$truncationMarker'], truncated: false);
  }
  return message;
}

String buildPrNotice({
  required String repo,
  required String baseBranch,
  required String title,
  required List<String> bullets,
  required String url,
}) {
  final lines = [
    '<b>${escapeHtml(repo)}</b> · ${escapeHtml(baseBranch)} ga qöşildi',
    '<b>${escapeHtml(title)}</b>',
    ...bullets.map((e) => '- ${escapeHtml(e)}'),
    escapeHtml(url),
  ];
  return lines.join('\n');
}
