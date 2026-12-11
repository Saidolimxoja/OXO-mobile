import 'dart:collection';
import 'dart:io';
import 'dart:math';

import 'package:path/path.dart' as p;

import 'build_sandbox.dart';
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
const _keyPropertiesName = 'key.properties';
const _arm64Source = 'app-arm64-v8a-release.apk';
const _arm32Source = 'app-armeabi-v7a-release.apk';
const _sourceArchiveName = 'source.tar';
const _gradlePropertiesName = 'gradle.properties';

const _devKeystoreName = 'dev.jks';
const _devKeyAlias = 'dev';
const _devKeyPasswordBytes = 24;
const _devKeyPasswordVariable = 'DEV_KEY_PASSWORD';
const _devKeyValidityDays = '10000';
const _devKeyDistinguishedName = 'CN=Hudud Nazorati DEV';

const _modeOwnerOnly = '0700';
const _modeTraverseOnly = '0711';
const _modeOwnerFile = '0600';
const _modeReadableFile = '0644';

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

/// Reproduces `build-apk.ps1` on Linux. Every step that runs code from the repository runs
/// inside the stand's [BuildSandbox]; the bot (root) only prepares files and copies results.
class ApkBuilder {
  ApkBuilder(this._config, this._git, this._redactor, this._logger);

  final Config _config;
  final GitRepo _git;
  final Redactor _redactor;
  final Logger _logger;

  /// Locks down the dirs, creates both sandboxes and the dev signing key.
  Future<void> prepareEnvironment() async {
    // The clone, state, logs, symbols and the dev key: nothing there is for the builders
    Directory(_config.dataDir).createSync(recursive: true);
    await _root('chmod', [_modeOwnerOnly, _config.dataDir]);

    Directory(_config.workDir).createSync(recursive: true);
    await _root('chmod', [_modeTraverseOnly, _config.workDir]);

    for (final stand in Stand.values) {
      await _prepareSandbox(_config.sandboxOf(stand));
    }

    await _ensureDevKey();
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

    final sandbox = _config.sandboxOf(stand);
    final environment = sandbox.environment(Platform.environment);

    // The full output goes to the log file only; the container log gets one line per
    // step, so a long silent Gradle phase is not mistaken for a hang.
    Future<void> runAsBuilder(String executable, List<String> args) async {
      final command = '$executable ${args.join(' ')}';
      _logger.log('Build step: $command');
      onLine('\$ $command');

      final code = await streamProcess(
        'setpriv',
        sandbox.runAsArguments(executable, args),
        onLine: onLine,
        workingDirectory: sandbox.sourceDir,
        environment: environment,
        includeParentEnvironment: false,
      );
      if (code != 0) throw CommandFailure('$executable ${args.take(2).join(' ')}', code);
    }

    final symbolsDir = _symbolsDir(stand, version);
    final releaseDir = _releaseDir(stand, version);
    final stagedKey = <File>[];
    try {
      await _stopBuilderProcesses(sandbox);
      await _recreateSource(sandbox, sha, runAsBuilder);

      stagedKey.addAll(await _stageSigningKey(sandbox));
      await runAsBuilder('cp', [stagedKey.first.path, p.join(sandbox.sourceDir, _keyPropertiesTarget)]);

      _prepareOutputDir(symbolsDir, stand);
      _prepareOutputDir(releaseDir, stand);
      await runAsBuilder('flutter', ['pub', 'get']);
      await runAsBuilder('flutter', [
        'build',
        'apk',
        '--release',
        '--split-per-abi',
        '--target-platform',
        _targetPlatforms,
        '--obfuscate',
        '--split-debug-info=${sandbox.symbolsOutput}',
        '--dart-define=API_BASE_URL=${_config.apiBaseUrlOf(stand)}',
      ]);

      // Nothing of the build may still run while root reads its outputs
      await _stopBuilderProcesses(sandbox);
      final artifacts = _collectOutputs(
        sandbox: sandbox,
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
      await _stopBuilderProcesses(sandbox);
      for (final file in stagedKey) {
        if (file.existsSync()) file.deleteSync();
      }
      // The work tree holds a copy of key.properties; the next build starts from scratch anyway
      _deleteEntity(sandbox.sourceDir);
      await sink.close();
    }
  }

  /// Root-owned [BuildSandbox.root] and staging; a builder-owned cache, filled by the builder.
  Future<void> _prepareSandbox(BuildSandbox sandbox) async {
    for (final dir in [sandbox.root, sandbox.stagingDir]) {
      Directory(dir).createSync(recursive: true);
      await _root('chmod', [_modeTraverseOnly, dir]);
    }

    // Created by root inside a root-owned dir, so it cannot be a link planted by a builder
    Directory(sandbox.cacheDir).createSync();
    await _root('chown', ['${sandbox.user}:${sandbox.user}', sandbox.cacheDir]);
    await _root('chmod', [_modeOwnerOnly, sandbox.cacheDir]);

    // Kotlin compiles inside the Gradle process: a separate Kotlin daemon would take as much
    // memory again and push the build past the container limit
    final gradleProperties = File(p.join(sandbox.stagingDir, _gradlePropertiesName))
      ..writeAsStringSync(
        'org.gradle.jvmargs=${_config.gradleJvmArgs} -Djava.io.tmpdir=${sandbox.tmpDir}\n'
        'org.gradle.daemon=false\n'
        'kotlin.compiler.execution.strategy=in-process\n',
      );
    await _root('chmod', [_modeReadableFile, gradleProperties.path]);

    await _asBuilder(sandbox, 'mkdir', ['-p', ...sandbox.cacheDirs]);
    await _asBuilder(sandbox, 'cp', [gradleProperties.path, p.join(sandbox.gradleHome, _gradlePropertiesName)]);
  }

  /// The commit's files (no `.git`), unpacked by the builder into a fresh work tree.
  Future<void> _recreateSource(
    BuildSandbox sandbox,
    String sha,
    Future<void> Function(String executable, List<String> args) runAsBuilder,
  ) async {
    final archive = p.join(sandbox.stagingDir, _sourceArchiveName);
    await _git.archive(sha, archive);
    await _root('chmod', [_modeReadableFile, archive]);

    _deleteEntity(sandbox.sourceDir);
    Directory(sandbox.sourceDir).createSync();
    await _root('chown', ['${sandbox.user}:${sandbox.user}', sandbox.sourceDir]);
    await _root('chmod', [_modeOwnerOnly, sandbox.sourceDir]);

    try {
      await runAsBuilder('tar', ['-xf', archive, '-C', sandbox.sourceDir]);
    } finally {
      File(archive).deleteSync();
    }
  }

  /// Copies the stand's keystore and its `key.properties` into staging, readable by the
  /// stand's builder only. Returns `[key.properties, keystore]`; both are deleted after the build.
  Future<List<File>> _stageSigningKey(BuildSandbox sandbox) async {
    final signingDir = _config.signingDirOf(sandbox.stand);
    final original = File(p.join(signingDir, _keyPropertiesName)).readAsStringSync();
    final properties = parseProperties(original);
    for (final key in [keyStorePassword, keyKeyPassword]) {
      _redactor.add(properties[key] ?? '');
    }

    final storeName = keystoreFileName(original);
    final keystore = File(p.join(signingDir, storeName)).copySync(p.join(sandbox.stagingDir, storeName));
    final keyProperties = File(p.join(sandbox.stagingDir, _keyPropertiesName))
      ..writeAsStringSync(rewriteKeyProperties(original, secretsDir: sandbox.stagingDir));

    for (final file in [keyProperties, keystore]) {
      await _root('chown', ['${sandbox.user}:${sandbox.user}', file.path]);
      await _root('chmod', [_modeOwnerFile, file.path]);
    }
    return [keyProperties, keystore];
  }

  /// The dev stand's own key, generated once: dev builds never touch the release key, and
  /// the dev app (`uz.oxo.mobile.dev`) cannot update the prod one.
  Future<void> _ensureDevKey() async {
    final dir = _config.signingDirOf(Stand.dev);
    final keyProperties = File(p.join(dir, _keyPropertiesName));
    if (keyProperties.existsSync()) return;

    Directory(dir).createSync(recursive: true);
    await _root('chmod', [_modeOwnerOnly, dir]);

    final keystore = File(p.join(dir, _devKeystoreName));
    if (keystore.existsSync()) keystore.deleteSync();

    final random = Random.secure();
    final password =
        List.generate(_devKeyPasswordBytes, (_) => random.nextInt(256).toRadixString(16).padLeft(2, '0')).join();
    _redactor.add(password);

    final javaHome = Platform.environment['JAVA_HOME'];
    await captureProcess(
      javaHome == null ? 'keytool' : p.join(javaHome, 'bin', 'keytool'),
      [
        '-genkeypair',
        '-noprompt',
        '-keystore',
        keystore.path,
        '-storetype',
        'PKCS12',
        '-alias',
        _devKeyAlias,
        '-keyalg',
        'RSA',
        '-keysize',
        '2048',
        '-validity',
        _devKeyValidityDays,
        '-dname',
        _devKeyDistinguishedName,
        // From the environment, not the command line, where any process could read it
        '-storepass:env',
        _devKeyPasswordVariable,
        '-keypass:env',
        _devKeyPasswordVariable,
      ],
      redactor: _redactor,
      environment: {_devKeyPasswordVariable: password},
    );
    await _root('chmod', [_modeOwnerFile, keystore.path]);

    keyProperties.writeAsStringSync(
      formatKeyProperties(storeFile: _devKeystoreName, alias: _devKeyAlias, password: password),
    );
    await _root('chmod', [_modeOwnerFile, keyProperties.path]);
    _logger.log('Dev signing key created: ${keystore.path}');
  }

  /// Kills every process of the stand's builder (`kill -1` from its own uid). A build could
  /// leave one behind to swap an output for a link while root copies it, or to race a later build.
  Future<void> _stopBuilderProcesses(BuildSandbox sandbox) async {
    // Exits by its own signal too, so the exit code means nothing
    await Process.run(
      'setpriv',
      sandbox.runAsArguments('sh', ['-c', 'kill -9 -1']),
      environment: const {'PATH': '/usr/bin:/bin'},
      includeParentEnvironment: false,
    );
  }

  Future<void> _asBuilder(BuildSandbox sandbox, String executable, List<String> args) => captureProcess(
        'setpriv',
        sandbox.runAsArguments(executable, args),
        redactor: _redactor,
        environment: sandbox.environment(Platform.environment),
        includeParentEnvironment: false,
      );

  Future<void> _root(String executable, List<String> args) =>
      captureProcess(executable, args, redactor: _redactor);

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
    required BuildSandbox sandbox,
    required Directory releaseDir,
    required Directory symbolsDir,
    required String fileStem,
  }) {
    final sourceRoot = Directory(sandbox.sourceDir).resolveSymbolicLinksSync();

    File output(String relative) => _regularFileInside(sourceRoot, p.join(sandbox.sourceDir, relative));
    File copy(String source, String suffix) =>
        output(p.join(_apkOutputDir, source)).copySync(p.join(releaseDir.path, '$fileStem-$suffix.apk'));

    final arm64 = copy(_arm64Source, 'arm64');
    final arm32 = copy(_arm32Source, 'arm32');

    output(_mappingFile).copySync(p.join(symbolsDir.path, 'mapping.txt'));
    for (final entity in Directory(sandbox.symbolsOutput).listSync(followLinks: false)) {
      if (entity is! File) continue;
      _regularFileInside(sourceRoot, entity.path).copySync(p.join(symbolsDir.path, p.basename(entity.path)));
    }

    return BuildArtifacts(arm64: arm64, arm32: arm32, symbolsDir: symbolsDir);
  }

  /// [path] as a regular file inside [resolvedRoot]: the work tree belongs to the builder, and
  /// root must not copy `/secrets` or `/data` through a link the build left there.
  File _regularFileInside(String resolvedRoot, String path) {
    if (FileSystemEntity.typeSync(path, followLinks: false) != FileSystemEntityType.file) {
      throw StateError('Build output is not a regular file: $path');
    }

    final resolved = File(path).resolveSymbolicLinksSync();
    if (!isInsideDir(resolvedRoot, resolved)) {
      throw StateError('Build output points outside the work tree: $path');
    }
    return File(resolved);
  }

  /// Deletes a file, link or directory tree without following links.
  void _deleteEntity(String path) {
    switch (FileSystemEntity.typeSync(path, followLinks: false)) {
      case FileSystemEntityType.notFound:
        return;
      case FileSystemEntityType.directory:
        Directory(path).deleteSync(recursive: true);
      case FileSystemEntityType.link:
        Link(path).deleteSync();
      default:
        File(path).deleteSync();
    }
  }
}
