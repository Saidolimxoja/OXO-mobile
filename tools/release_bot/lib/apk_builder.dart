import 'dart:collection';
import 'dart:io';

import 'package:path/path.dart' as p;

import 'config.dart';
import 'git_repo.dart';
import 'key_properties.dart';
import 'logger.dart';
import 'redactor.dart';
import 'shell.dart';
import 'stand.dart';
import 'version.dart';

const _failureTailLines = 40;
const _targetPlatforms = 'android-arm,android-arm64';
const _apkOutputDir = 'build/app/outputs/flutter-apk';
const _mappingFile = 'build/app/outputs/mapping/release/mapping.txt';
const _keyPropertiesTarget = 'android/key.properties';
const _arm64Source = 'app-arm64-v8a-release.apk';
const _arm32Source = 'app-armeabi-v7a-release.apk';

class BuildArtifacts {
  const BuildArtifacts({required this.arm64, required this.arm32, required this.symbolsDir});

  final File arm64;
  final File arm32;
  final Directory symbolsDir;
}

class BuildFailure implements Exception {
  BuildFailure({required this.reason, required this.tail, required this.logPath});

  final String reason;
  final List<String> tail;
  final String logPath;

  @override
  String toString() => 'Build failed: $reason (log: $logPath)';
}

/// Reproduces the prod branch of `build-apk.ps1` on Linux.
class ApkBuilder {
  ApkBuilder(this._config, this._redactor, this._logger);

  final Config _config;
  final Redactor _redactor;
  final Logger _logger;

  Map<String, String> get _environment => {
        ...gitNoPromptEnv,
        'GRADLE_USER_HOME': _config.gradleHome,
        'PUB_CACHE': _config.pubCache,
      };

  /// Creates cache dirs and the user-level gradle.properties (it overrides the project's one).
  /// Kotlin compiles inside the Gradle process: a separate Kotlin daemon would take as much
  /// memory again and push the build past the container limit.
  void prepareEnvironment() {
    Directory(_config.pubCache).createSync(recursive: true);
    Directory(_config.gradleHome).createSync(recursive: true);

    File(p.join(_config.gradleHome, 'gradle.properties')).writeAsStringSync(
      'org.gradle.jvmargs=${_config.gradleJvmArgs}\n'
      'org.gradle.daemon=false\n'
      'kotlin.compiler.execution.strategy=in-process\n',
    );
  }

  Future<BuildArtifacts> build({required String sha, required AppVersion version, required Stand stand}) async {
    Directory(_config.logsDir).createSync(recursive: true);
    final stamp = DateTime.now().toUtc().toIso8601String().replaceAll(RegExp(r'[:.]'), '-');
    final logPath = p.join(_config.logsDir, '$stamp.log');
    _logger.log('Build log: $logPath');

    final sink = File(logPath).openWrite();
    final tail = ListQueue<String>();

    void onLine(String raw) {
      final line = _redactor.redact(raw);
      sink.writeln(line);
      tail.add(line);
      if (tail.length > _failureTailLines) tail.removeFirst();
    }

    // The full output goes to the log file only; the container log gets one line per
    // step, so a long silent Gradle phase is not mistaken for a hang.
    Future<void> run(String executable, List<String> args) async {
      final command = '$executable ${args.join(' ')}';
      _logger.log('Build step: $command');
      onLine('\$ $command');

      final code = await streamProcess(
        executable,
        args,
        onLine: onLine,
        workingDirectory: _config.repoDir,
        environment: _environment,
      );
      if (code != 0) throw CommandFailure('$executable ${args.take(2).join(' ')}', code);
    }

    final symbolsDir = _symbolsDir(stand, version);
    final releaseDir = _releaseDir(stand, version);
    try {
      await run('git', ['checkout', '--force', sha]);
      await run('git', ['clean', '-fdx']);
      _writeKeyProperties();

      _prepareOutputDir(symbolsDir, stand);
      _prepareOutputDir(releaseDir, stand);
      await run('flutter', ['pub', 'get']);
      await run('flutter', [
        'build',
        'apk',
        '--release',
        '--split-per-abi',
        '--target-platform',
        _targetPlatforms,
        '--obfuscate',
        '--split-debug-info=${symbolsDir.path}',
        '--dart-define=API_BASE_URL=${_config.apiBaseUrlOf(stand)}',
      ]);

      final artifacts = _collectOutputs(
        releaseDir: releaseDir,
        symbolsDir: symbolsDir,
        fileStem: _fileStem(stand, version, sha),
      );
      onLine('Build finished: ${artifacts.arm64.path}');
      return artifacts;
    } on Object catch (error) {
      onLine('BUILD FAILED: $error');
      throw BuildFailure(reason: '$error', tail: tail.toList(), logPath: logPath);
    } finally {
      await sink.close();
    }
  }

  void _writeKeyProperties() {
    final original = File(_config.keyPropertiesSource).readAsStringSync();
    final properties = parseProperties(original);
    for (final key in [keyStorePassword, keyKeyPassword]) {
      _redactor.add(properties[key] ?? '');
    }

    File(p.join(_config.repoDir, _keyPropertiesTarget))
        .writeAsStringSync(rewriteKeyProperties(original, secretsDir: _config.secretsDir));
  }

  /// Prod outputs are kept per version (symbols decode crash reports of that release).
  /// Dev is rebuilt on every merge, so only its latest build is kept.
  Directory _symbolsDir(Stand stand, AppVersion version) => Directory(switch (stand) {
        Stand.prod => p.join(_config.symbolsRoot, '$version', stand.name),
        Stand.dev => p.join(_config.symbolsRoot, stand.name),
      });

  Directory _releaseDir(Stand stand, AppVersion version) => Directory(switch (stand) {
        Stand.prod => p.join(_config.releasesDir, '$version'),
        Stand.dev => p.join(_config.releasesDir, stand.name),
      });

  void _prepareOutputDir(Directory dir, Stand stand) {
    if (stand == Stand.dev && dir.existsSync()) dir.deleteSync(recursive: true);
    dir.createSync(recursive: true);
  }

  /// `HududNazorati-PROD-v1.2.3`, or `HududNazorati-DEV-v1.2.3-abc1234`: dev builds of one
  /// version differ only by commit.
  String _fileStem(Stand stand, AppVersion version, String sha) {
    final stem = 'HududNazorati-${stand.label}-v${version.name}';
    return stand == Stand.dev ? '$stem-${shortSha(sha)}' : stem;
  }

  BuildArtifacts _collectOutputs({
    required Directory releaseDir,
    required Directory symbolsDir,
    required String fileStem,
  }) {
    File copy(String source, String suffix) =>
        File(p.join(_config.repoDir, _apkOutputDir, source)).copySync(p.join(releaseDir.path, '$fileStem-$suffix.apk'));

    final arm64 = copy(_arm64Source, 'arm64');
    final arm32 = copy(_arm32Source, 'arm32');

    File(p.join(_config.repoDir, _mappingFile)).copySync(p.join(symbolsDir.path, 'mapping.txt'));

    return BuildArtifacts(arm64: arm64, arm32: arm32, symbolsDir: symbolsDir);
  }
}
