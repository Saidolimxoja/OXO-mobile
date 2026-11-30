import 'config.dart';
import 'git_repo.dart';
import 'html.dart';
import 'release_notes.dart';
import 'release_service.dart';
import 'stand.dart';
import 'state.dart';
import 'telegram.dart';

const _noValue = '—';
const _apkRequestCooldown = Duration(minutes: 1);
const _buildUsage = 'Işlatiş: /build — prod (main), /build dev — test versiya';

/// Telegram commands. Only owners may use them, except `/start`, which subscribes anyone
/// to prod releases and sends the latest one, in a private chat. Commands from anyone
/// else are ignored silently.
class CommandHandler {
  /// [onlyCommands] limits the handler to these commands (the PR bot manages only its
  /// recipient list); null — every command.
  CommandHandler({
    required Config config,
    required StateStore store,
    required ReleaseService release,
    required TelegramClient telegram,
    Set<String>? onlyCommands,
  })  : _config = config,
        _store = store,
        _release = release,
        _telegram = telegram,
        _onlyCommands = onlyCommands;

  /// Commands the PR bot answers: its recipient list only.
  static const recipientCommands = {'/add', '/remove', '/list'};

  final Config _config;
  final StateStore _store;
  final ReleaseService _release;
  final TelegramClient _telegram;
  final Set<String>? _onlyCommands;
  final Map<int, DateTime> _lastApkRequest = {};

  Future<void> handle(TelegramUpdate update) async {
    final text = update.text?.trim();
    if (text == null || !text.startsWith('/')) return;

    final parts = text.split(RegExp(r'\s+'));
    final command = parts.first.split('@').first.toLowerCase();
    final argument = parts.length > 1 ? parts[1] : null;

    if (update.fromId == null) return;
    if (_onlyCommands != null && !_onlyCommands.contains(command)) return;

    // Open to anyone, but only in a private chat with the bot
    if (command == '/start') {
      if (!update.isPrivateChat) return;

      _subscribe(update.fromId!);
      await _sendLatestRelease(update);
      return;
    }

    if (!_config.ownerIds.contains(update.fromId)) return;

    if (command == '/apk') {
      await _sendLatestRelease(update);
      return;
    }

    final reply = switch (command) {
      '/build' => await _build(argument),
      '/status' => _status(),
      '/add' => _add(argument),
      '/remove' => _remove(argument),
      '/list' => _list(),
      _ => null,
    };
    if (reply != null) await _reply(update, reply);
  }

  Future<void> _reply(TelegramUpdate update, String html) => _telegram.sendMessage(update.chatId, html);

  void _subscribe(int userId) {
    final subscribers = _store.state.subscribers;
    if (subscribers.contains(userId)) return;

    subscribers.add(userId);
    _store.save();
  }

  /// The last published APKs, re-sent by `file_id` (no upload). One request per user per
  /// cooldown, so repeated taps do not flood the chat.
  Future<void> _sendLatestRelease(TelegramUpdate update) async {
    final now = DateTime.now();
    final last = _lastApkRequest[update.fromId!];
    if (last != null && now.difference(last) < _apkRequestCooldown) return;
    _lastApkRequest[update.fromId!] = now;

    final state = _store.state;
    if (state.lastReleaseFileIds.isEmpty) {
      await _reply(update, noReleaseReply);
      return;
    }

    await _reply(update, buildLatestReleaseReply(state.lastReleasedVersion ?? _noValue));
    for (final fileId in state.lastReleaseFileIds) {
      await _telegram.sendDocumentById(update.chatId, fileId);
    }
  }

  Future<String> _build(String? argument) async {
    final stand = Stand.fromArgument(argument);
    return stand == null ? _buildUsage : _release.forceBuild(stand);
  }

  String _status() {
    final state = _store.state;

    String value(String? raw) => escapeHtml(raw ?? _noValue);
    String sha(String? raw) => raw == null ? _noValue : '<code>${shortSha(raw)}</code>';

    return [
      '🚀 <b>Prod</b> (${escapeHtml(_config.branchOf(Stand.prod))})',
      'Versiya: ${value(state.lastReleasedVersion)} · ${sha(state.lastReleasedSha)}',
      'Yiğilgan: ${value(state.lastBuildAt)}',
      '',
      '🧪 <b>Test</b> (${escapeHtml(_config.branchOf(Stand.dev))})',
      'Commit: ${sha(state.lastDevSha)}',
      'Yiğilgan: ${value(state.lastDevBuildAt)}',
      '',
      '⚙️ Yiğiş davom etmoqda: ${_release.isBuilding ? 'ha' : 'yöq'}',
      '👥 Obunaçilar (/start): ${state.subscribers.length}',
      '🔔 PR xabarlari oluvçilar: ${state.recipients.length}',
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
