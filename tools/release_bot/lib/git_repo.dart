import 'dart:io';

import 'package:path/path.dart' as p;

import 'config.dart';
import 'redactor.dart';
import 'shell.dart';
import 'version.dart';

const gitNoPromptEnv = {'GIT_TERMINAL_PROMPT': '0'};
const _shortShaLength = 7;

String shortSha(String sha) => sha.length <= _shortShaLength ? sha : sha.substring(0, _shortShaLength);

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
        environment: {...gitNoPromptEnv, ..._config.gitAuthEnvironment},
      );

  /// Clones on first use, then fetches.
  Future<void> sync() async {
    final repo = Directory(_config.repoDir);
    if (!Directory(p.join(_config.repoDir, '.git')).existsSync()) {
      if (repo.existsSync()) repo.deleteSync(recursive: true);
      Directory(_config.dataDir).createSync(recursive: true);
      await _git(['clone', _config.repoRemoteUrl, _config.repoDir], workingDirectory: _config.dataDir);
    }

    // Clones made by older versions kept the token in the remote URL, i.e. in .git/config
    await _git(['remote', 'set-url', 'origin', _config.repoRemoteUrl]);
    await _git(['fetch', '--prune', 'origin']);
  }

  /// Writes the files of [sha] as a tar archive to [path] (the build gets the files only,
  /// never the clone and its `.git`).
  Future<void> archive(String sha, String path) => _git(['archive', '--format=tar', '--output=$path', sha]);

  /// Paths changed between two fetched commits.
  Future<List<String>> changedPaths(String from, String to) async {
    final output = await _git(['diff', '--name-only', from, to]);
    return output.split('\n').map((line) => line.trim()).where((line) => line.isNotEmpty).toList();
  }

  /// Sha and app version at the tip of `origin/<branch>`.
  Future<ReleaseHead> readHead(String branch) async {
    final ref = 'origin/$branch';
    final sha = (await _git(['rev-parse', ref])).trim();
    final pubspec = await _git(['show', '$ref:pubspec.yaml']);

    return ReleaseHead(sha: sha, version: AppVersion.fromPubspec(pubspec));
  }
}
