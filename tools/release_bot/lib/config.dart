import 'dart:convert';

import 'package:path/path.dart' as p;

import 'build_sandbox.dart';
import 'stand.dart';

class ConfigException implements Exception {
  ConfigException(this.problems);

  final List<String> problems;

  @override
  String toString() => 'Invalid configuration:\n${problems.map((e) => '  - $e').join('\n')}';
}

/// All settings come from environment variables; nothing is read anywhere else.
class Config {
  Config({
    required this.telegramBotToken,
    required this.prBotToken,
    required this.apkChatId,
    required this.ownerIds,
    required this.githubToken,
    required this.githubOwner,
    required this.mobileRepo,
    required this.releaseBranch,
    required this.prRepos,
    required this.prBaseBranch,
    required this.prodApiBaseUrl,
    required this.devBranch,
    required this.devApiBaseUrl,
    required this.pollInterval,
    required this.dataDir,
    required this.secretsDir,
    required this.workDir,
    required this.gradleJvmArgs,
  });

  static const defaultGithubOwner = 'Saidolimxoja';
  static const defaultMobileRepo = 'OXO-mobile';
  static const defaultReleaseBranch = 'main';
  static const defaultPrRepos = 'OXO-mobile,OXO-backend,OXO-Front';
  static const defaultPrBaseBranch = 'dev';
  static const defaultProdApiBaseUrl = 'https://oxo-api.saidolimxoja.uz';
  static const defaultDevBranch = 'dev';
  static const defaultDevApiBaseUrl = 'https://oxo-dev-api.saidolimxoja.uz';
  static const defaultPollIntervalSeconds = 300;
  static const defaultDataDir = '/data';
  static const defaultSecretsDir = '/secrets';
  static const defaultWorkDir = '/work';
  static const defaultGradleJvmArgs = '-Xmx3g -XX:MaxMetaspaceSize=1g';

  final String telegramBotToken;

  /// Bot that sends PR notices; the main bot when not set.
  final String prBotToken;
  final String apkChatId;
  final List<int> ownerIds;
  final String githubToken;
  final String githubOwner;
  final String mobileRepo;
  final String releaseBranch;
  final List<String> prRepos;
  final String prBaseBranch;
  final String prodApiBaseUrl;
  final String devBranch;
  final String devApiBaseUrl;
  final Duration pollInterval;
  final String dataDir;
  final String secretsDir;

  /// Build sandboxes of both stands (see [BuildSandbox]); a separate mount, because
  /// [dataDir] is root-only.
  final String workDir;
  final String gradleJvmArgs;

  factory Config.fromEnv(Map<String, String> env) {
    final problems = <String>[];

    String required(String key) {
      final value = env[key]?.trim() ?? '';
      if (value.isEmpty) problems.add('$key is required');
      return value;
    }

    String optional(String key, String fallback) {
      final value = env[key]?.trim() ?? '';
      return value.isEmpty ? fallback : value;
    }

    final ownerIds = <int>[];
    for (final raw in required('OWNER_IDS').split(',')) {
      final token = raw.trim();
      if (token.isEmpty) continue;
      final id = int.tryParse(token);
      if (id == null) {
        problems.add('OWNER_IDS contains a non-numeric id');
      } else {
        ownerIds.add(id);
      }
    }

    final pollSeconds = int.tryParse(
      optional('POLL_INTERVAL_SECONDS', '$defaultPollIntervalSeconds'),
    );
    if (pollSeconds == null || pollSeconds <= 0) {
      problems.add('POLL_INTERVAL_SECONDS must be a positive integer');
    }

    final telegramBotToken = required('TELEGRAM_BOT_TOKEN');

    final config = Config(
      telegramBotToken: telegramBotToken,
      prBotToken: optional('PR_BOT_TOKEN', telegramBotToken),
      apkChatId: required('APK_CHAT_ID'),
      ownerIds: ownerIds,
      githubToken: required('GITHUB_TOKEN'),
      githubOwner: optional('GITHUB_OWNER', defaultGithubOwner),
      mobileRepo: optional('MOBILE_REPO', defaultMobileRepo),
      releaseBranch: optional('RELEASE_BRANCH', defaultReleaseBranch),
      prRepos: optional('PR_REPOS', defaultPrRepos)
          .split(',')
          .map((e) => e.trim())
          .where((e) => e.isNotEmpty)
          .toList(),
      prBaseBranch: optional('PR_BASE_BRANCH', defaultPrBaseBranch),
      prodApiBaseUrl: optional('PROD_API_BASE_URL', defaultProdApiBaseUrl),
      devBranch: optional('DEV_BRANCH', defaultDevBranch),
      devApiBaseUrl: optional('DEV_API_BASE_URL', defaultDevApiBaseUrl),
      pollInterval: Duration(seconds: pollSeconds ?? defaultPollIntervalSeconds),
      dataDir: optional('DATA_DIR', defaultDataDir),
      secretsDir: optional('SECRETS_DIR', defaultSecretsDir),
      workDir: optional('WORK_DIR', defaultWorkDir),
      gradleJvmArgs: optional('GRADLE_JVM_ARGS', defaultGradleJvmArgs),
    );

    if (problems.isNotEmpty) throw ConfigException(problems);
    return config;
  }

  String branchOf(Stand stand) => switch (stand) {
        Stand.prod => releaseBranch,
        Stand.dev => devBranch,
      };

  String apiBaseUrlOf(Stand stand) => switch (stand) {
        Stand.prod => prodApiBaseUrl,
        Stand.dev => devApiBaseUrl,
      };

  String get stateFile => p.join(dataDir, 'state.json');
  String get repoDir => p.join(dataDir, 'repo');
  String get logsDir => p.join(dataDir, 'logs');
  String get symbolsRoot => p.join(dataDir, 'symbols');
  String get releasesDir => p.join(dataDir, 'releases');

  /// Where the stand's signing key comes from: prod uses the mounted release key, dev a key
  /// the bot generates once, so a dev build never gets the prod one.
  String signingDirOf(Stand stand) => switch (stand) {
        Stand.prod => secretsDir,
        Stand.dev => p.join(dataDir, 'dev-signing'),
      };

  /// Users and SDK copies are created in the Dockerfile under these names.
  BuildSandbox sandboxOf(Stand stand) => BuildSandbox(
        stand: stand,
        user: 'builder-${stand.name}',
        flutterRoot: '/opt/flutter-${stand.name}',
        root: p.join(workDir, stand.name),
      );

  /// No credentials in the URL: they would be stored in the clone's `.git/config`.
  String get repoRemoteUrl => 'https://github.com/$githubOwner/$mobileRepo.git';

  /// Value of the auth header git sends to GitHub (see [gitAuthEnvironment]).
  String get gitAuthHeader => 'AUTHORIZATION: basic ${base64.encode(utf8.encode('x-access-token:$githubToken'))}';

  /// Gives the token to the bot's own git commands through the environment (git >= 2.31),
  /// so it is never written to disk or shown in a process list.
  Map<String, String> get gitAuthEnvironment => {
        'GIT_CONFIG_COUNT': '1',
        'GIT_CONFIG_KEY_0': 'http.https://github.com/.extraheader',
        'GIT_CONFIG_VALUE_0': gitAuthHeader,
      };
}
