import 'package:path/path.dart' as p;

import 'stand.dart';

/// Variables a build may see from the bot's own environment: SDK locations only. Tokens and
/// everything else the bot runs with stay out of the build.
const inheritedBuildVariables = ['JAVA_HOME', 'ANDROID_HOME', 'ANDROID_SDK_ROOT'];

const _systemPath = '/usr/local/bin:/usr/bin:/bin';

/// The unprivileged side of one stand's build.
///
/// Each stand builds as its own user (see the Dockerfile), with its own Flutter SDK copy,
/// caches and work tree. Code from the dev branch therefore can neither read the prod signing
/// key nor leave anything (a patched SDK, a poisoned Gradle or pub cache) that a later prod
/// build would run. The bot itself stays root and never writes into the builder-owned dirs
/// ([cacheDir], [sourceDir]): a symlink planted there would redirect a root write.
class BuildSandbox {
  BuildSandbox({required this.stand, required this.user, required this.flutterRoot, required this.root});

  final Stand stand;

  /// Unix user the build runs as.
  final String user;

  /// The stand's own Flutter SDK, owned by [user].
  final String flutterRoot;

  /// Root-owned dir of the stand: `<WORK_DIR>/<stand>`.
  final String root;

  /// Owned by [user]: Gradle and pub caches, HOME and TMPDIR. Kept between builds.
  String get cacheDir => p.join(root, 'cache');

  /// Owned by [user]: the commit's files, recreated for every build.
  String get sourceDir => p.join(root, 'src');

  /// Root-owned: what the bot hands to the build (archive, gradle.properties, signing key).
  /// Files meant for the build are chowned to [user] one by one.
  String get stagingDir => p.join(root, 'staging');

  String get gradleHome => p.join(cacheDir, 'gradle');
  String get pubCache => p.join(cacheDir, 'pub-cache');
  String get home => p.join(cacheDir, 'home');
  String get tmpDir => p.join(cacheDir, 'tmp');

  /// Dirs the build writes to, created by [user] itself.
  List<String> get cacheDirs => [gradleHome, pubCache, home, tmpDir];

  /// `--split-debug-info` target inside the work tree; the bot copies it out after the build.
  String get symbolsOutput => p.join(sourceDir, 'build', 'symbols');

  /// The whole environment of a build: nothing else is inherited from the bot.
  Map<String, String> environment(Map<String, String> parent) {
    final inherited = {
      for (final name in inheritedBuildVariables)
        if (parent[name]?.isNotEmpty ?? false) name: parent[name]!,
    };
    final javaHome = inherited['JAVA_HOME'];

    return {
      ...inherited,
      'PATH': [p.join(flutterRoot, 'bin'), if (javaHome != null) p.join(javaHome, 'bin'), _systemPath].join(':'),
      'HOME': home,
      'TMPDIR': tmpDir,
      'GRADLE_USER_HOME': gradleHome,
      'GRADLE_OPTS': '-Djava.io.tmpdir=$tmpDir',
      'PUB_CACHE': pubCache,
      'LANG': 'C.UTF-8',
      'CI': 'true',
      'FLUTTER_SUPPRESS_ANALYTICS': 'true',
      // android/app/build.gradle.kts: the dev stand is a separate app (applicationIdSuffix)
      'OXO_STAND': stand.name,
    };
  }

  /// `setpriv` arguments that run [executable] as [user]. `--no-new-privs` keeps setuid
  /// binaries from turning the build back into root.
  List<String> runAsArguments(String executable, List<String> args) => [
        '--reuid=$user',
        '--regid=$user',
        '--clear-groups',
        '--no-new-privs',
        '--',
        executable,
        ...args,
      ];
}

/// Whether [path], with every symlink resolved, still lies inside [root] (also resolved).
/// The bot copies build outputs as root, so an output that is a link to `/secrets` or `/data`
/// must not be followed.
bool isInsideDir(String root, String resolvedPath) {
  final normalizedRoot = p.normalize(root);
  return p.isWithin(normalizedRoot, p.normalize(resolvedPath));
}
