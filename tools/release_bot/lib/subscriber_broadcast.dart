import 'logger.dart';
import 'state.dart';
import 'telegram.dart';

/// Keeps the broadcast at ~15 messages per second (3 per user), under Telegram's 30/s limit.
const defaultBroadcastPause = Duration(milliseconds: 200);

/// Sends a prod release privately to everyone who pressed `/start`.
class SubscriberBroadcast {
  SubscriberBroadcast({
    required StateStore store,
    required TelegramClient telegram,
    required Logger logger,
    Duration pause = defaultBroadcastPause,
  })  : _store = store,
        _telegram = telegram,
        _logger = logger,
        _pause = pause;

  final StateStore _store;
  final TelegramClient _telegram;
  final Logger _logger;
  final Duration _pause;

  /// One failing user never blocks the others. Users who blocked the bot (403) are dropped
  /// from the list; after any other error the user stays for the next release.
  Future<void> send(String html, List<String> fileIds) async {
    final subscribers = [..._store.state.subscribers];
    final blocked = <int>{};
    var delivered = 0;

    for (final id in subscribers) {
      try {
        await _telegram.sendMessage(id, html);
        for (final fileId in fileIds) {
          await _telegram.sendDocumentById(id, fileId);
        }
        delivered++;
      } on TelegramException catch (error) {
        if (error.code == forbiddenCode) {
          blocked.add(id);
        } else {
          _logger.log('Cannot send the release to $id: $error');
        }
      } on Object catch (error) {
        _logger.log('Cannot send the release to $id: $error');
      }
      await Future<void>.delayed(_pause);
    }

    if (blocked.isNotEmpty) {
      _store.state.subscribers.removeWhere(blocked.contains);
      _store.save();
    }
    _logger.log('Release sent to $delivered of ${subscribers.length} subscribers, ${blocked.length} blocked the bot');
  }
}
