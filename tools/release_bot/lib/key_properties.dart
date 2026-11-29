import 'package:path/path.dart' as p;

const keyStoreFile = 'storeFile';
const keyStorePassword = 'storePassword';
const keyKeyPassword = 'keyPassword';

/// Parses `key=value` lines (comments and blank lines are skipped).
Map<String, String> parseProperties(String content) {
  final result = <String, String>{};
  for (final line in content.split('\n')) {
    final trimmed = line.trim();
    if (trimmed.isEmpty || trimmed.startsWith('#')) continue;

    final separator = trimmed.indexOf('=');
    if (separator <= 0) continue;
    result[trimmed.substring(0, separator).trim()] = trimmed.substring(separator + 1).trim();
  }
  return result;
}

/// Returns [original] with `storeFile` pointing at the keystore inside [secretsDir].
/// Only the basename of the original `storeFile` is used (it may be a Windows path).
String rewriteKeyProperties(String original, {required String secretsDir}) {
  final storeFile = parseProperties(original)[keyStoreFile];
  if (storeFile == null || storeFile.isEmpty) {
    throw const FormatException('key.properties has no storeFile');
  }

  final baseName = storeFile.split(RegExp(r'[/\\]')).last;
  final absolute = p.posix.join(secretsDir, baseName);

  final lines = original.split('\n').map((line) {
    final trimmed = line.trim();
    final isStoreFile = !trimmed.startsWith('#') &&
        trimmed.startsWith(keyStoreFile) &&
        trimmed.substring(keyStoreFile.length).trimLeft().startsWith('=');
    return isStoreFile ? '$keyStoreFile=$absolute' : line;
  });

  return lines.join('\n');
}
