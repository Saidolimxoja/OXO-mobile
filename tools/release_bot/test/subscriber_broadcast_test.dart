import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:release_bot/logger.dart';
import 'package:release_bot/redactor.dart';
import 'package:release_bot/state.dart';
import 'package:release_bot/subscriber_broadcast.dart';
import 'package:test/test.dart';

import 'fakes.dart';

const _fileIds = ['file-arm64', 'file-arm32'];

void main() {
  late Directory dir;
  late StateStore store;

  setUp(() {
    dir = Directory.systemTemp.createTempSync('release_bot_broadcast');
    store = StateStore.load(p.join(dir.path, 'state.json'), initialRecipients: []);
    store.state.subscribers.addAll([1, 2, 3]);
  });

  tearDown(() => dir.deleteSync(recursive: true));

  SubscriberBroadcast broadcast(FakeTelegram telegram) =>
      SubscriberBroadcast(store: store, telegram: telegram, logger: Logger(Redactor()), pause: Duration.zero);

  test('sends the message and both APKs to every subscriber', () async {
    final telegram = FakeTelegram();

    await broadcast(telegram).send('release', _fileIds);

    for (final id in [1, 2, 3]) {
      expect(telegram.textsTo(id), ['release']);
      expect(telegram.documentsTo(id), _fileIds);
    }
  });

  test('drops users who blocked the bot and still reaches the rest', () async {
    final telegram = FakeTelegram(blocked: {2});

    await broadcast(telegram).send('release', _fileIds);

    expect(telegram.documentsTo(3), _fileIds);
    expect(store.state.subscribers, [1, 3]);
    expect(StateStore.load(p.join(dir.path, 'state.json'), initialRecipients: []).state.subscribers, [1, 3]);
  });
}
