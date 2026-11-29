import 'config.dart';
import 'github.dart';
import 'logger.dart';
import 'notifier.dart';
import 'release_notes.dart';
import 'state.dart';
import 'telegram.dart';

/// Tells the recipients about PRs merged into the base branch of the watched repos.
class PrNoticeService {
  PrNoticeService({
    required Config config,
    required StateStore store,
    required GithubClient github,
    required Notifier notifier,
    required Logger logger,
  })  : _config = config,
        _store = store,
        _github = github,
        _notifier = notifier,
        _logger = logger;

  final Config _config;
  final StateStore _store;
  final GithubClient _github;
  final Notifier _notifier;
  final Logger _logger;

  final Set<String> _inaccessibleRepos = {};

  Future<void> checkAll() async {
    for (final repo in _config.prRepos) {
      try {
        await _checkRepo(repo);
      } on GithubException catch (error) {
        if (!error.isNoAccess) {
          _logger.log('PR check failed for $repo: $error');
          continue;
        }
        await _reportNoAccess(repo, error);
      } on Object catch (error) {
        _logger.log('PR check failed for $repo: $error');
      }
    }
  }

  Future<void> _checkRepo(String repo) async {
    final pulls = await _github.recentClosedPulls(repo, _config.prBaseBranch);
    final seenRaw = _store.state.prSeenMergedAt[repo];

    if (seenRaw == null) {
      _store.state.prSeenMergedAt[repo] = DateTime.now().toUtc().toIso8601String();
      _store.save();
      _logger.log('PR watch started for $repo');
      return;
    }

    final seen = DateTime.parse(seenRaw);
    final fresh = pulls.where((pr) => pr.mergedAt != null && pr.mergedAt!.isAfter(seen)).toList()
      ..sort((a, b) => a.mergedAt!.compareTo(b.mergedAt!));

    for (final pr in fresh) {
      await _notifier.toUsers(
        [..._store.state.recipients],
        buildPrNotice(
          repo: repo,
          baseBranch: _config.prBaseBranch,
          title: pr.title,
          bullets: extractUzbekBullets(pr.body),
          url: pr.htmlUrl,
        ),
      );

      _store.state.prSeenMergedAt[repo] = pr.mergedAt!.toUtc().toIso8601String();
      _store.save();
    }
  }

  Future<void> _reportNoAccess(String repo, GithubException error) async {
    if (!_inaccessibleRepos.add(repo)) return;

    _logger.log('No access to $repo: $error');
    try {
      await _notifier.toOwners('GitHub tokenida $repo repozitoriyasiga ruxsat yöq (HTTP ${error.statusCode}).');
    } on TelegramException catch (sendError) {
      _logger.log('Cannot report missing access: $sendError');
    }
  }
}
