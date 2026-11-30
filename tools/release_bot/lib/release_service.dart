import 'dart:async';

import 'apk_builder.dart';
import 'config.dart';
import 'git_repo.dart';
import 'github.dart';
import 'html.dart';
import 'logger.dart';
import 'notifier.dart';
import 'release_notes.dart';
import 'stand.dart';
import 'state.dart';
import 'subscriber_broadcast.dart';
import 'telegram.dart';
import 'version.dart';

const _failureTextBudget = 3500;
const _toolsDir = 'tools/';

/// Builds and publishes both stands:
/// - prod, when the version on the release branch grows: APK group + subscribers;
/// - dev, on every new commit of the dev branch: privately to the owners.
/// Builds are serialized: only one runs at a time, and prod goes first.
class ReleaseService {
  ReleaseService({
    required Config config,
    required StateStore store,
    required GitRepo git,
    required GithubClient github,
    required ApkBuilder builder,
    required TelegramClient telegram,
    required Notifier notifier,
    required SubscriberBroadcast broadcast,
    required Logger logger,
  })  : _config = config,
        _store = store,
        _git = git,
        _github = github,
        _builder = builder,
        _telegram = telegram,
        _notifier = notifier,
        _broadcast = broadcast,
        _logger = logger;

  final Config _config;
  final StateStore _store;
  final GitRepo _git;
  final GithubClient _github;
  final ApkBuilder _builder;
  final TelegramClient _telegram;
  final Notifier _notifier;
  final SubscriberBroadcast _broadcast;
  final Logger _logger;

  bool _building = false;

  /// A failed commit is not rebuilt automatically (only by `/build`), per stand.
  final Map<Stand, String> _failedSha = {};

  bool get isBuilding => _building;

  /// Periodic check. One build per tick at most: dev waits while prod has something to build.
  Future<void> checkForRelease() async {
    if (_building) return;

    await _git.sync();
    for (final stand in Stand.values) {
      final head = await _git.readHead(_config.branchOf(stand));
      if (_setBaselineIfFirstStart(stand, head) || !_isNew(stand, head) || head.sha == _failedSha[stand]) {
        continue;
      }
      if (stand == Stand.dev && await _onlyToolsChanged(_store.state.lastDevSha!, head.sha)) {
        _store.state.lastDevSha = head.sha;
        _store.save();
        _logger.log('Dev ${head.sha} changes only $_toolsDir, no build');
        continue;
      }

      // Another trigger may have started a build while we were fetching.
      if (!_tryAcquire()) return;
      await _buildAndPublish(stand, head);
      return;
    }
  }

  /// `/build`: builds the head of the stand's branch even if nothing changed.
  /// Returns the reply for the chat.
  Future<String> forceBuild(Stand stand) async {
    if (_building) return busyReply;

    final branch = _config.branchOf(stand);
    final ReleaseHead head;
    try {
      await _git.sync();
      head = await _git.readHead(branch);
    } on Object catch (error) {
      _logger.log('Cannot read $branch: $error');
      return 'GitHub $branch ni öqib bölmadi.';
    }

    if (!_tryAcquire()) return busyReply;
    unawaited(_buildAndPublish(stand, head));
    return '⚙️ Yiğiş boşlandi: ${stand.label} ${head.version} (${shortSha(head.sha)})';
  }

  static const busyReply = 'Yiğiş allaqaçon davom etmoqda.';

  bool _tryAcquire() {
    if (_building) return false;
    _building = true;
    return true;
  }

  /// On the first start (or the first one with this stand) the current head becomes the
  /// baseline without a build, so a redeploy does not publish anything by itself.
  bool _setBaselineIfFirstStart(Stand stand, ReleaseHead head) {
    final state = _store.state;
    switch (stand) {
      case Stand.prod:
        if (state.lastReleasedVersion != null && state.lastReleasedSha != null) return false;
        state
          ..lastReleasedVersion = '${head.version}'
          ..lastReleasedSha = head.sha;
      case Stand.dev:
        if (state.lastDevSha != null) return false;
        state.lastDevSha = head.sha;
    }

    _store.save();
    _logger.log('First start: ${stand.name} baseline set to ${head.version} (${head.sha}), no build');
    return true;
  }

  /// A merge that touches only tooling (this bot included) changes nothing in the app,
  /// so it needs no test build. If the diff cannot be read (e.g. a rewritten history),
  /// the commit is built.
  Future<bool> _onlyToolsChanged(String from, String to) async {
    try {
      final paths = await _git.changedPaths(from, to);
      return paths.isNotEmpty && paths.every((path) => path.startsWith(_toolsDir));
    } on Object catch (error) {
      _logger.log('Cannot diff $from..$to, building: $error');
      return false;
    }
  }

  bool _isNew(Stand stand, ReleaseHead head) {
    final state = _store.state;
    return switch (stand) {
      Stand.prod => head.version.compareTo(AppVersion.parse(state.lastReleasedVersion!)) > 0,
      Stand.dev => head.sha != state.lastDevSha,
    };
  }

  Future<void> _buildAndPublish(Stand stand, ReleaseHead head) async {
    try {
      _logger.log('Build started: ${stand.name} ${head.version} (${head.sha})');
      final artifacts = await _builder.build(sha: head.sha, version: head.version, stand: stand);

      switch (stand) {
        case Stand.prod:
          await _publishProd(head, artifacts);
        case Stand.dev:
          await _publishDev(head, artifacts);
      }
      _failedSha.remove(stand);
    } on Object catch (error) {
      _failedSha[stand] = head.sha;
      _logger.log('${stand.label} build failed: $error');
      await _reportFailure(stand, head.version, error);
    } finally {
      _building = false;
    }
  }

  Future<void> _publishProd(ReleaseHead head, BuildArtifacts artifacts) async {
    final state = _store.state;
    final previous = state.lastReleasedVersion == null ? null : AppVersion.parse(state.lastReleasedVersion!);
    final bullets = await _collectNotes(state.lastReleasedSha, head.sha, androidAppOnly: true);
    final message = buildReleaseMessage(previous: previous, current: head.version, bullets: bullets);

    await _telegram.sendMessage(_config.apkChatId, message);
    final fileIds = [
      await _telegram.sendDocument(_config.apkChatId, artifacts.arm64),
      await _telegram.sendDocument(_config.apkChatId, artifacts.arm32),
    ];

    // Saved before the broadcast: a failure there must not republish the release.
    state
      ..lastReleasedVersion = '${head.version}'
      ..lastReleasedSha = head.sha
      ..lastBuildAt = DateTime.now().toUtc().toIso8601String()
      ..lastReleaseFileIds = fileIds;
    _store.save();
    _logger.log('Release published: ${head.version}');

    await _broadcast.send(message, fileIds);
  }

  /// Uploads the APKs once (to the first owner who can receive them), then re-sends them
  /// by `file_id`. An owner who never pressed Start (403) is skipped.
  Future<void> _publishDev(ReleaseHead head, BuildArtifacts artifacts) async {
    final state = _store.state;
    final bullets = await _collectNotes(state.lastDevSha, head.sha, androidAppOnly: false);
    final message = buildDevBuildMessage(
      version: head.version,
      sha: head.sha,
      apiBaseUrl: _config.apiBaseUrlOf(Stand.dev),
      bullets: bullets,
    );

    List<String>? fileIds;
    for (final ownerId in _config.ownerIds) {
      try {
        await _telegram.sendMessage(ownerId, message);
        if (fileIds == null) {
          fileIds = [
            await _telegram.sendDocument(ownerId, artifacts.arm64),
            await _telegram.sendDocument(ownerId, artifacts.arm32),
          ];
        } else {
          for (final fileId in fileIds) {
            await _telegram.sendDocumentById(ownerId, fileId);
          }
        }
      } on TelegramException catch (error) {
        if (error.code != forbiddenCode) rethrow;
        _logger.log('Cannot send the dev build to $ownerId (they have not started the bot)');
      }
    }
    if (fileIds == null) throw StateError('No owner could receive the dev build');

    state
      ..lastDevSha = head.sha
      ..lastDevBuildAt = DateTime.now().toUtc().toIso8601String();
    _store.save();
    _logger.log('Dev build sent: ${head.version} (${head.sha})');
  }

  /// Notes of the PRs merged in `previousSha...newSha`. With [androidAppOnly] (prod, sent
  /// to employees) only PRs that change the Android app count; dev builds for the owners
  /// list every PR.
  Future<List<String>> _collectNotes(
    String? previousSha,
    String newSha, {
    required bool androidAppOnly,
  }) async {
    if (previousSha == null || previousSha == newSha) return const [];

    final bullets = <String>[];
    try {
      final messages = await _github.compareCommitMessages(_config.mobileRepo, previousSha, newSha);
      for (final number in parsePrNumbers(messages)) {
        final pr = await _github.getPull(_config.mobileRepo, number);
        // dev -> main release PRs only repeat what the feature PRs already say.
        if (pr.headRef == _config.prBaseBranch) continue;
        if (androidAppOnly && !changesAndroidApp(await _github.pullFiles(_config.mobileRepo, number))) {
          continue;
        }
        bullets.addAll(bulletsForPr(title: pr.title, body: pr.body));
      }
    } on Object catch (error) {
      _logger.log('Release notes unavailable, sending without them: $error');
    }
    return bullets;
  }

  Future<void> _reportFailure(Stand stand, AppVersion version, Object error) async {
    final lines = error is BuildFailure ? error.tail : ['$error'];

    var text = lines.join('\n');
    if (text.length > _failureTextBudget) text = text.substring(text.length - _failureTextBudget);

    try {
      await _notifier.toOwners('❌ <b>Yiğiş xatosi: ${stand.label} $version</b>\n<pre>${escapeHtml(text)}</pre>');
    } on Object catch (sendError) {
      _logger.log('Cannot report build failure: $sendError');
    }
  }
}
