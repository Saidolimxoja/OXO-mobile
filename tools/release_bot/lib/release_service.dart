import 'dart:async';

import 'apk_builder.dart';
import 'config.dart';
import 'git_repo.dart';
import 'github.dart';
import 'html.dart';
import 'logger.dart';
import 'notifier.dart';
import 'release_notes.dart';
import 'state.dart';
import 'telegram.dart';
import 'version.dart';

const _failureTextBudget = 3500;

/// Detects a new version on the release branch, builds it and publishes the result.
/// Builds are serialized: only one runs at a time.
class ReleaseService {
  ReleaseService({
    required Config config,
    required StateStore store,
    required GitRepo git,
    required GithubClient github,
    required ApkBuilder builder,
    required TelegramClient telegram,
    required Notifier notifier,
    required Logger logger,
  })  : _config = config,
        _store = store,
        _git = git,
        _github = github,
        _builder = builder,
        _telegram = telegram,
        _notifier = notifier,
        _logger = logger;

  final Config _config;
  final StateStore _store;
  final GitRepo _git;
  final GithubClient _github;
  final ApkBuilder _builder;
  final TelegramClient _telegram;
  final Notifier _notifier;
  final Logger _logger;

  bool _building = false;
  String? _failedSha;

  bool get isBuilding => _building;

  /// Periodic check: builds when the version on the release branch grew.
  Future<void> checkForRelease() async {
    if (_building) return;

    await _git.sync();
    final head = await _git.readHead();
    final state = _store.state;

    if (state.lastReleasedVersion == null || state.lastReleasedSha == null) {
      state
        ..lastReleasedVersion = '${head.version}'
        ..lastReleasedSha = head.sha;
      _store.save();
      _logger.log('First start: baseline set to ${head.version} (${head.sha}), no build');
      return;
    }

    final grew = head.version.compareTo(AppVersion.parse(state.lastReleasedVersion!)) > 0;
    if (!grew || head.sha == _failedSha) return;

    // Another trigger may have started a build while we were fetching.
    if (!_tryAcquire()) return;
    await _buildAndPublish(head);
  }

  /// `/build`: builds the current head even if the version did not change.
  /// Returns the reply for the chat.
  Future<String> forceBuild() async {
    if (_building) return busyReply;

    final ReleaseHead head;
    try {
      await _git.sync();
      head = await _git.readHead();
    } on Object catch (error) {
      _logger.log('Cannot read ${_config.releaseBranch}: $error');
      return 'GitHub ${_config.releaseBranch} ni öqib bölmadi.';
    }

    if (!_tryAcquire()) return busyReply;
    unawaited(_buildAndPublish(head));
    return 'Yiğiş boşlandi: ${head.version}';
  }

  static const busyReply = 'Yiğiş allaqaçon davom etmoqda.';

  bool _tryAcquire() {
    if (_building) return false;
    _building = true;
    return true;
  }

  Future<void> _buildAndPublish(ReleaseHead head) async {
    final state = _store.state;
    final previous = state.lastReleasedVersion == null ? null : AppVersion.parse(state.lastReleasedVersion!);

    try {
      _logger.log('Build started: ${head.version} (${head.sha})');
      final artifacts = await _builder.build(sha: head.sha, version: head.version);
      final bullets = await _collectNotes(state.lastReleasedSha, head.sha);

      await _telegram.sendMessage(
        _config.apkChatId,
        buildReleaseMessage(previous: previous, current: head.version, bullets: bullets),
      );
      final fileIds = [
        await _telegram.sendDocument(_config.apkChatId, artifacts.arm64),
        await _telegram.sendDocument(_config.apkChatId, artifacts.arm32),
      ];

      state
        ..lastReleasedVersion = '${head.version}'
        ..lastReleasedSha = head.sha
        ..lastBuildAt = DateTime.now().toUtc().toIso8601String()
        ..lastReleaseFileIds = fileIds;
      _store.save();
      _failedSha = null;
      _logger.log('Release published: ${head.version}');
    } on Object catch (error) {
      _failedSha = head.sha;
      _logger.log('Release failed: $error');
      await _reportFailure(head.version, error);
    } finally {
      _building = false;
    }
  }

  Future<List<String>> _collectNotes(String? previousSha, String newSha) async {
    if (previousSha == null || previousSha == newSha) return const [];

    final bullets = <String>[];
    try {
      final messages = await _github.compareCommitMessages(_config.mobileRepo, previousSha, newSha);
      for (final number in parsePrNumbers(messages)) {
        final pr = await _github.getPull(_config.mobileRepo, number);
        // dev -> main release PRs only repeat what the feature PRs already say.
        if (pr.headRef == _config.prBaseBranch) continue;
        bullets.addAll(bulletsForPr(title: pr.title, body: pr.body));
      }
    } on Object catch (error) {
      _logger.log('Release notes unavailable, sending without them: $error');
    }
    return bullets;
  }

  Future<void> _reportFailure(AppVersion version, Object error) async {
    final lines = error is BuildFailure ? error.tail : ['$error'];

    var text = lines.join('\n');
    if (text.length > _failureTextBudget) text = text.substring(text.length - _failureTextBudget);

    try {
      await _notifier.toOwners('<b>Yiğiş xatosi: $version</b>\n<pre>${escapeHtml(text)}</pre>');
    } on Object catch (sendError) {
      _logger.log('Cannot report build failure: $sendError');
    }
  }
}
