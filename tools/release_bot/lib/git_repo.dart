import 'dart:io';

import 'package:path/path.dart' as p;

import 'config.dart';
import 'redactor.dart';
import 'shell.dart';
import 'version.dart';

const gitNoPromptEnv = {'GIT_TERMINAL_PROMPT': '0'};

class ReleaseHead {
  const ReleaseHead({required this.sha, required this.version});

  final String sha;
  final AppVersion version;
}

/// The work clone of the mobile repo at `<DATA_DIR>/repo`.
class GitRepo {
  GitRepo(this._config, this._redactor);

  final Config _config;
  final Redactor _redactor;

  Future<String> _git(List<String> args, {String? workingDirectory}) => captureProcess(
        'git',
        args,
        redactor: _redactor,
        workingDirectory: workingDirectory ?? _config.repoDir,
        environment: gitNoPromptEnv,
      );

  /// Clones on first use, then fetches.
  Future<void> sync() async {
    final repo = Directory(_config.repoDir);
    if (!Directory(p.join(_config.repoDir, '.git')).existsSync()) {
      if (repo.existsSync()) repo.deleteSync(recursive: true);
      Directory(_config.dataDir).createSync(recursive: true);
      await _git(['clone', _config.repoRemoteUrl, _config.repoDir], workingDirectory: _config.dataDir);
    }

    await _git(['fetch', '--prune', 'origin']);
  }

  /// Sha and app version at the tip of `origin/<RELEASE_BRANCH>`.
  Future<ReleaseHead> readHead() async {
    final ref = 'origin/${_config.releaseBranch}';
    final sha = (await _git(['rev-parse', ref])).trim();
    final pubspec = await _git(['show', '$ref:pubspec.yaml']);

    return ReleaseHead(sha: sha, version: AppVersion.fromPubspec(pubspec));
  }
}
