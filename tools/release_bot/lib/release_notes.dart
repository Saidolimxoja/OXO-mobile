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

/// Bullets for one PR: its Özbekça section, or the PR title as a fallback.
List<String> bulletsForPr({required String title, required String? body}) {
  final bullets = extractUzbekBullets(body);
  return bullets.isEmpty ? [title] : bullets;
}

String buildReleaseMessage({
  required AppVersion? previous,
  required AppVersion current,
  required List<String> bullets,
  int limit = telegramMessageLimit,
}) {
  // A build-number-only bump would read "1.2.3 → 1.2.3", so show the full versions then.
  final useFull = previous != null && previous.name == current.name;
  final from = previous ?? current;
  final versionLine = useFull
      ? '$from → $current'
      : '${from.name} → ${current.name}';

  final items = bullets.isEmpty ? [minorFixesNote] : bullets;

  String compose(List<String> shown, {required bool truncated}) {
    final lines = [
      '<b>Hudud nazorati — yangi versiya</b>',
      versionLine,
      '',
      '<b>Nima özgardi:</b>',
      ...shown.map((e) => '- ${escapeHtml(e)}'),
      if (truncated) truncationMarker,
      '',
      'arm64 — deyarli barça telefonlar uçun',
      'arm32 — eski 32-bitli telefonlar uçun',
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
