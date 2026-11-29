/// Removes secrets from anything that is logged or sent to Telegram.
class Redactor {
  static const mask = '***';

  static final _remoteUrlCredentials = RegExp(r'x-access-token:[^@\s]+@');
  static final _telegramBotPath = RegExp(r'/bot\d+:[A-Za-z0-9_-]+');

  final Set<String> _secrets = {};

  void add(String secret) {
    if (secret.isNotEmpty) _secrets.add(secret);
  }

  String redact(String text) {
    // Longest first so that a secret containing another one is fully masked.
    final ordered = _secrets.toList()..sort((a, b) => b.length.compareTo(a.length));
    var result = text;
    for (final secret in ordered) {
      result = result.replaceAll(secret, mask);
    }

    return result
        .replaceAll(_remoteUrlCredentials, 'x-access-token:$mask@')
        .replaceAll(_telegramBotPath, '/bot$mask');
  }
}
