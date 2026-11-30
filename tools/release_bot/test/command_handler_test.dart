import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:release_bot/command_handler.dart';
import 'package:release_bot/release_service.dart';
import 'package:release_bot/stand.dart';
import 'package:release_bot/state.dart';
import 'package:release_bot/telegram.dart';
import 'package:test/test.dart';

import 'fakes.dart';

const _strangerId = 1456770853;
const _version = '1.2.3+6';
const _fileIds = ['file-arm64', 'file-arm32'];
const _buildReply = 'build started';

class _FakeRelease implements ReleaseService {
  final builds = <Stand>[];

  @override
  bool get isBuilding => false;

  @override
  Future<String> forceBuild(Stand stand) async {
    builds.add(stand);
    return _buildReply;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// In a private chat the chat id is the user's id.
TelegramUpdate _message(String text, {required int fromId, String chatType = 'private'}) =>
    TelegramUpdate(updateId: 1, chatId: fromId, chatType: chatType, fromId: fromId, text: text);

void main() {
  late Directory dir;
  late StateStore store;
  late FakeTelegram telegram;
  late _FakeRelease release;
  late CommandHandler handler;

  setUp(() {
    dir = Directory.systemTemp.createTempSync('release_bot_commands');
    store = StateStore.load(p.join(dir.path, 'state.json'), initialRecipients: [ownerId]);
    store.state
      ..lastReleasedVersion = _version
      ..lastReleaseFileIds = [..._fileIds];

    telegram = FakeTelegram();
    release = _FakeRelease();
    handler = CommandHandler(config: testConfig(dir.path), store: store, release: release, telegram: telegram);
  });

  tearDown(() => dir.deleteSync(recursive: true));

  group('non-owner', () {
    test('cannot start a build of either stand', () async {
      await handler.handle(_message('/build', fromId: _strangerId));
      await handler.handle(_message('/build dev', fromId: _strangerId));

      expect(release.builds, isEmpty);
      expect(telegram.messages, isEmpty);
    });

    test('is ignored for every owner command', () async {
      for (final command in ['/apk', '/status', '/add $_strangerId', '/remove $ownerId', '/list']) {
        await handler.handle(_message(command, fromId: _strangerId));
      }

      expect(telegram.messages, isEmpty);
      expect(telegram.documents, isEmpty);
      expect(store.state.recipients, [ownerId]);
    });

    test('gets the latest release on /start without being shown their id', () async {
      await handler.handle(_message('/start', fromId: _strangerId));

      final texts = telegram.textsTo(_strangerId);
      expect(texts, hasLength(1));
      expect(texts.single, contains(_version));
      expect(texts.single, isNot(contains('$_strangerId')));
      expect(telegram.documentsTo(_strangerId), _fileIds);
    });

    test('is subscribed to prod releases by /start, once', () async {
      await handler.handle(_message('/start', fromId: _strangerId));
      await handler.handle(_message('/start', fromId: _strangerId));

      expect(store.state.subscribers, [_strangerId]);
    });
  });

  test('/start is ignored outside a private chat', () async {
    await handler.handle(_message('/start', fromId: _strangerId, chatType: 'group'));

    expect(telegram.messages, isEmpty);
    expect(store.state.subscribers, isEmpty);
  });

  group('owner', () {
    test('builds prod by default and dev on request', () async {
      await handler.handle(_message('/build', fromId: ownerId));
      await handler.handle(_message('/build dev', fromId: ownerId));

      expect(release.builds, [Stand.prod, Stand.dev]);
      expect(telegram.textsTo(ownerId), [_buildReply, _buildReply]);
    });

    test('gets the usage for an unknown stand instead of a build', () async {
      await handler.handle(_message('/build beta', fromId: ownerId));

      expect(release.builds, isEmpty);
      expect(telegram.textsTo(ownerId).single, contains('/build dev'));
    });

    test('gets the latest release on /apk', () async {
      await handler.handle(_message('/apk', fromId: ownerId));

      expect(telegram.documentsTo(ownerId), _fileIds);
    });

    test('sees both stands and the subscriber count in /status', () async {
      store.state
        ..lastDevSha = 'abcdef1234567890'
        ..subscribers.addAll([1, 2]);

      await handler.handle(_message('/status', fromId: ownerId));

      final status = telegram.textsTo(ownerId).single;
      expect(status, contains(_version));
      expect(status, contains('<code>abcdef1</code>'));
      expect(status, contains('Obunaçilar (/start): 2'));
    });
  });

  group('PR bot (recipient commands only)', () {
    late CommandHandler prHandler;
    const groupId = -1003270036299;

    setUp(() {
      prHandler = CommandHandler(
        config: testConfig(dir.path),
        store: store,
        release: release,
        telegram: telegram,
        onlyCommands: CommandHandler.recipientCommands,
      );
    });

    test('owner manages the recipient list, a group id included', () async {
      await prHandler.handle(_message('/add $groupId', fromId: ownerId));
      await prHandler.handle(_message('/list', fromId: ownerId));

      expect(store.state.recipients, [ownerId, groupId]);
      expect(telegram.textsTo(ownerId).last, contains('$groupId'));
    });

    test('ignores builds, releases and /start', () async {
      await prHandler.handle(_message('/build', fromId: ownerId));
      await prHandler.handle(_message('/apk', fromId: ownerId));
      await prHandler.handle(_message('/start', fromId: _strangerId));

      expect(release.builds, isEmpty);
      expect(telegram.messages, isEmpty);
      expect(telegram.documents, isEmpty);
      expect(store.state.subscribers, isEmpty);
    });

    test('ignores recipient commands from a non-owner', () async {
      await prHandler.handle(_message('/add $_strangerId', fromId: _strangerId));

      expect(store.state.recipients, [ownerId]);
      expect(telegram.messages, isEmpty);
    });
  });
}
