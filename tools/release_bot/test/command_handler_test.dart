import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:release_bot/command_handler.dart';
import 'package:release_bot/config.dart';
import 'package:release_bot/release_service.dart';
import 'package:release_bot/state.dart';
import 'package:release_bot/telegram.dart';
import 'package:test/test.dart';

const _ownerId = 111;
const _strangerId = 1456770853;
const _chatId = 100;
const _version = '1.2.3+6';
const _fileIds = ['file-arm64', 'file-arm32'];
const _buildReply = 'build started';

class _FakeTelegram implements TelegramClient {
  final messages = <String>[];
  final documents = <String>[];

  @override
  Future<void> sendMessage(Object chatId, String html) async => messages.add(html);

  @override
  Future<void> sendDocumentById(Object chatId, String fileId) async => documents.add(fileId);

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FakeRelease implements ReleaseService {
  var forceBuildCalls = 0;

  @override
  bool get isBuilding => false;

  @override
  Future<String> forceBuild() async {
    forceBuildCalls++;
    return _buildReply;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

Config _config(String dataDir) => Config(
      telegramBotToken: 'token',
      prBotToken: 'token',
      apkChatId: '-1',
      ownerIds: [_ownerId],
      githubToken: 'gh',
      githubOwner: Config.defaultGithubOwner,
      mobileRepo: Config.defaultMobileRepo,
      releaseBranch: Config.defaultReleaseBranch,
      prRepos: [Config.defaultMobileRepo],
      prBaseBranch: Config.defaultPrBaseBranch,
      prodApiBaseUrl: Config.defaultProdApiBaseUrl,
      pollInterval: const Duration(seconds: Config.defaultPollIntervalSeconds),
      dataDir: dataDir,
      secretsDir: Config.defaultSecretsDir,
      gradleJvmArgs: Config.defaultGradleJvmArgs,
    );

TelegramUpdate _message(String text, {required int fromId, String chatType = 'private'}) =>
    TelegramUpdate(updateId: 1, chatId: _chatId, chatType: chatType, fromId: fromId, text: text);

void main() {
  late Directory dir;
  late StateStore store;
  late _FakeTelegram telegram;
  late _FakeRelease release;
  late CommandHandler handler;

  setUp(() {
    dir = Directory.systemTemp.createTempSync('release_bot_commands');
    store = StateStore.load(p.join(dir.path, 'state.json'), initialRecipients: [_ownerId]);
    store.state
      ..lastReleasedVersion = _version
      ..lastReleaseFileIds = [..._fileIds];

    telegram = _FakeTelegram();
    release = _FakeRelease();
    handler = CommandHandler(config: _config(dir.path), store: store, release: release, telegram: telegram);
  });

  tearDown(() => dir.deleteSync(recursive: true));

  group('non-owner', () {
    test('cannot start a build', () async {
      await handler.handle(_message('/build', fromId: _strangerId));

      expect(release.forceBuildCalls, 0);
      expect(telegram.messages, isEmpty);
    });

    test('is ignored for every owner command', () async {
      for (final command in ['/apk', '/status', '/add $_strangerId', '/remove $_ownerId', '/list']) {
        await handler.handle(_message(command, fromId: _strangerId));
      }

      expect(telegram.messages, isEmpty);
      expect(telegram.documents, isEmpty);
      expect(store.state.recipients, [_ownerId]);
    });

    test('gets the latest release on /start without being shown their id', () async {
      await handler.handle(_message('/start', fromId: _strangerId));

      expect(telegram.messages, hasLength(1));
      expect(telegram.messages.single, contains(_version));
      expect(telegram.messages.single, isNot(contains('$_strangerId')));
      expect(telegram.documents, _fileIds);
    });
  });

  test('/start is ignored outside a private chat', () async {
    await handler.handle(_message('/start', fromId: _strangerId, chatType: 'group'));

    expect(telegram.messages, isEmpty);
    expect(telegram.documents, isEmpty);
  });

  group('owner', () {
    test('starts a build', () async {
      await handler.handle(_message('/build', fromId: _ownerId));

      expect(release.forceBuildCalls, 1);
      expect(telegram.messages, [_buildReply]);
    });

    test('gets the latest release on /apk', () async {
      await handler.handle(_message('/apk', fromId: _ownerId));

      expect(telegram.documents, _fileIds);
    });
  });
}
