import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:release_bot/config.dart';
import 'package:release_bot/telegram.dart';

const ownerId = 111;
const devApiBaseUrl = 'https://dev.example.uz';
const prodApiBaseUrl = 'https://prod.example.uz';
const apkChatId = '-100';

Config testConfig(String dataDir, {List<int> ownerIds = const [ownerId]}) => Config(
      telegramBotToken: 'token',
      prBotToken: 'token',
      apkChatId: apkChatId,
      ownerIds: ownerIds,
      githubToken: 'gh',
      githubOwner: Config.defaultGithubOwner,
      mobileRepo: Config.defaultMobileRepo,
      releaseBranch: Config.defaultReleaseBranch,
      prRepos: [Config.defaultMobileRepo],
      prBaseBranch: Config.defaultPrBaseBranch,
      prodApiBaseUrl: prodApiBaseUrl,
      devBranch: Config.defaultDevBranch,
      devApiBaseUrl: devApiBaseUrl,
      pollInterval: const Duration(seconds: Config.defaultPollIntervalSeconds),
      dataDir: dataDir,
      secretsDir: Config.defaultSecretsDir,
      workDir: Config.defaultWorkDir,
      gradleJvmArgs: Config.defaultGradleJvmArgs,
    );

/// Records what was sent where; chats in [blocked] answer 403 like a user who blocked the bot.
class FakeTelegram implements TelegramClient {
  FakeTelegram({this.blocked = const {}});

  final Set<Object> blocked;
  final messages = <(Object, String)>[];

  /// Uploaded file names and re-sent `file_id`s, in order.
  final documents = <(Object, String)>[];
  var _uploads = 0;

  List<String> textsTo(Object chatId) => [
        for (final (chat, text) in messages)
          if (chat == chatId) text,
      ];

  List<String> documentsTo(Object chatId) => [
        for (final (chat, document) in documents)
          if (chat == chatId) document,
      ];

  void _failIfBlocked(Object chatId) {
    if (blocked.contains(chatId)) throw TelegramException(forbiddenCode, 'Forbidden: bot was blocked by the user');
  }

  @override
  Future<void> sendMessage(Object chatId, String html) async {
    _failIfBlocked(chatId);
    messages.add((chatId, html));
  }

  @override
  Future<String> sendDocument(Object chatId, File file) async {
    _failIfBlocked(chatId);
    documents.add((chatId, p.basename(file.path)));
    return 'uploaded-${++_uploads}';
  }

  @override
  Future<void> sendDocumentById(Object chatId, String fileId) async {
    _failIfBlocked(chatId);
    documents.add((chatId, fileId));
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
