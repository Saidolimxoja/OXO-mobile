import 'config.dart';
import 'html.dart';
import 'release_service.dart';
import 'state.dart';
import 'telegram.dart';

const _shortShaLength = 7;
const _noValue = '—';
const _apkRequestCooldown = Duration(minutes: 1);

/// Telegram commands. Only owners may use them, except `/start`, which sends anyone the
/// latest release in a private chat. Commands from anyone else are ignored silently.
class CommandHandler {
  CommandHandler({
    required Config config,
    required StateStore store,
    required ReleaseService release,
    required TelegramClient telegram,
  })  : _config = config,
        _store = store,
        _release = release,
        _telegram = telegram;

  final Config _config;
  final StateStore _store;
  final ReleaseService _release;
  final TelegramClient _telegram;
  final Map<int, DateTime> _lastApkRequest = {};

  Future<void> handle(TelegramUpdate update) async {
    final text = update.text?.trim();
    if (text == null || !text.startsWith('/')) return;

    final parts = text.split(RegExp(r'\s+'));
    final command = parts.first.split('@').first.toLowerCase();
    final argument = parts.length > 1 ? parts[1] : null;

    if (update.fromId == null) return;

    // Open to anyone, but only in a private chat with the bot
    if (command == '/start') {
      if (update.isPrivateChat) await _sendLatestRelease(update);
      return;
    }

    if (!_config.ownerIds.contains(update.fromId)) return;

    if (command == '/apk') {
      await _sendLatestRelease(update);
      return;
    }

    final reply = switch (command) {
      '/build' => await _release.forceBuild(),
      '/status' => _status(),
      '/add' => _add(argument),
      '/remove' => _remove(argument),
      '/list' => _list(),
      _ => null,
    };
    if (reply != null) await _reply(update, reply);
  }

  Future<void> _reply(TelegramUpdate update, String html) => _telegram.sendMessage(update.chatId, html);

  /// The last published APKs, re-sent by `file_id` (no upload). One request per user per
  /// cooldown, so repeated taps do not flood the chat.
  Future<void> _sendLatestRelease(TelegramUpdate update) async {
    final now = DateTime.now();
    final last = _lastApkRequest[update.fromId!];
    if (last != null && now.difference(last) < _apkRequestCooldown) return;
    _lastApkRequest[update.fromId!] = now;

    final state = _store.state;
    if (state.lastReleaseFileIds.isEmpty) {
      await _reply(update, 'Hozirça reliz yöq.');
      return;
    }

    await _reply(
      update,
      'Sönggi versiya: ${escapeHtml(state.lastReleasedVersion ?? _noValue)}\n'
      'Uni yuklab olib örnating, aks holda yangi funksiyalar bölmaydi.\n'
      'arm64 — deyarli barça telefonlar uçun, arm32 — eski 32-bitli telefonlar uçun.',
    );
    for (final fileId in state.lastReleaseFileIds) {
      await _telegram.sendDocumentById(update.chatId, fileId);
    }
  }

  String _status() {
    final state = _store.state;
    final sha = state.lastReleasedSha;
    final shortSha = sha == null ? _noValue : sha.substring(0, sha.length < _shortShaLength ? sha.length : _shortShaLength);

    return [
      'Versiya: ${escapeHtml(state.lastReleasedVersion ?? _noValue)}',
      'Commit: $shortSha',
      'Yiğiş vaqti: ${escapeHtml(state.lastBuildAt ?? _noValue)}',
      'Yiğiş davom etmoqda: ${_release.isBuilding ? 'ha' : 'yöq'}',
      'Qabul qiluvçilar: ${state.recipients.length}',
    ].join('\n');
  }

  String _add(String? argument) {
    final id = int.tryParse(argument ?? '');
    if (id == null) return 'Işlatiş: /add &lt;id&gt;';

    final recipients = _store.state.recipients;
    if (recipients.contains(id)) return 'Allaqaçon röyxatda: $id';

    recipients.add(id);
    _store.save();
    return 'Qöşildi: $id';
  }

  String _remove(String? argument) {
    final id = int.tryParse(argument ?? '');
    if (id == null) return 'Işlatiş: /remove &lt;id&gt;';

    if (!_store.state.recipients.remove(id)) return 'Röyxatda yöq: $id';

    _store.save();
    return 'Öçirildi: $id';
  }

  String _list() {
    final recipients = _store.state.recipients;
    return recipients.isEmpty ? 'Röyxat böş.' : recipients.join('\n');
  }
}
