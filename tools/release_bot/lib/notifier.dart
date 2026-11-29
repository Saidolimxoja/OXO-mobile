import 'logger.dart';
import 'telegram.dart';

/// Private messages to Telegram users; one failing user never blocks the others.
class Notifier {
  Notifier(this._telegram, this._logger, {required this.ownerIds});

  final TelegramClient _telegram;
  final Logger _logger;
  final List<int> ownerIds;

  Future<void> toOwners(String html) => toUsers(ownerIds, html);

  /// A 403 means the user never pressed Start: logged and skipped.
  /// Any other error (network, API) is rethrown so the caller can retry later.
  Future<void> toUsers(Iterable<int> userIds, String html) async {
    for (final id in userIds) {
      try {
        await _telegram.sendMessage(id, html);
      } on TelegramException catch (error) {
        if (error.code != forbiddenCode) rethrow;
        _logger.log('Cannot message user $id (they have not started the bot): ${error.description}');
      }
    }
  }
}
