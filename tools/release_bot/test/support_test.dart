import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:release_bot/config.dart';
import 'package:release_bot/key_properties.dart';
import 'package:release_bot/redactor.dart';
import 'package:release_bot/state.dart';
import 'package:test/test.dart';

void main() {
  group('rewriteKeyProperties', () {
    test('points storeFile at the keystore in the secrets dir', () {
      const original = 'storePassword=pw1\nkeyPassword=pw2\nkeyAlias=upload\nstoreFile=C:\\keys\\upload-keystore.jks\n';
      final result = rewriteKeyProperties(original, secretsDir: '/secrets');
      final parsed = parseProperties(result);

      expect(parsed['storeFile'], '/secrets/upload-keystore.jks');
      expect(parsed['storePassword'], 'pw1');
      expect(parsed['keyPassword'], 'pw2');
      expect(parsed['keyAlias'], 'upload');
    });

    test('handles posix paths and keeps comments', () {
      final result = rewriteKeyProperties('# keys\nstoreFile=../upload.jks\n', secretsDir: '/secrets/');
      expect(result, '# keys\nstoreFile=/secrets/upload.jks\n');
    });

    test('fails without storeFile', () {
      expect(() => rewriteKeyProperties('keyAlias=a', secretsDir: '/s'), throwsFormatException);
    });
  });

  group('Redactor', () {
    test('masks registered secrets, remote url credentials and bot token paths', () {
      final redactor = Redactor()..add('s3cret');
      final text = 'pw s3cret url https://x-access-token:ghp_abc@github.com/o/r.git '
          'GET https://api.telegram.org/bot123456:AAE-xyz_1/getUpdates';
      final result = redactor.redact(text);

      expect(result, isNot(contains('s3cret')));
      expect(result, isNot(contains('ghp_abc')));
      expect(result, isNot(contains('AAE-xyz_1')));
      expect(result, contains('x-access-token:***@github.com'));
    });
  });

  group('Config', () {
    final minimal = {
      'TELEGRAM_BOT_TOKEN': 't',
      'APK_CHAT_ID': '-100',
      'OWNER_IDS': '1, 2',
      'GITHUB_TOKEN': 'g',
    };

    test('applies defaults', () {
      final config = Config.fromEnv(minimal);
      expect(config.ownerIds, [1, 2]);
      expect(config.prBotToken, 't');
      expect(config.prRepos, ['OXO-mobile', 'OXO-backend', 'OXO-Front']);
      expect(config.pollInterval, const Duration(seconds: 300));
      expect(config.gradleJvmArgs, Config.defaultGradleJvmArgs);
    });

    test('uses a separate bot for PR notices when PR_BOT_TOKEN is set', () {
      final config = Config.fromEnv({...minimal, 'PR_BOT_TOKEN': 'pr'});
      expect(config.prBotToken, 'pr');
      expect(config.telegramBotToken, 't');
    });

    test('lists every missing variable', () {
      expect(
        () => Config.fromEnv({}),
        throwsA(isA<ConfigException>().having(
          (e) => e.problems.length,
          'problems',
          4,
        )),
      );
    });
  });

  test('StateStore persists atomically and reloads', () {
    final dir = Directory.systemTemp.createTempSync('release_bot_state');
    addTearDown(() => dir.deleteSync(recursive: true));
    final path = p.join(dir.path, 'state.json');

    final store = StateStore.load(path, initialRecipients: [5]);
    store.state
      ..lastReleasedVersion = '1.2.4+7'
      ..lastReleaseFileIds = ['arm64-id', 'arm32-id']
      ..prSeenMergedAt['OXO-backend'] = '2026-01-01T00:00:00.000Z';
    store.save();

    final reloaded = StateStore.load(path, initialRecipients: [9]).state;
    expect(reloaded.recipients, [5]);
    expect(reloaded.lastReleasedVersion, '1.2.4+7');
    expect(reloaded.lastReleaseFileIds, ['arm64-id', 'arm32-id']);
    expect(reloaded.prSeenMergedAt['OXO-backend'], '2026-01-01T00:00:00.000Z');
    expect(File('$path.tmp').existsSync(), isFalse);
  });
}
