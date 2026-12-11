import 'dart:convert';

import 'package:release_bot/build_sandbox.dart';
import 'package:release_bot/config.dart';
import 'package:release_bot/key_properties.dart';
import 'package:release_bot/stand.dart';
import 'package:test/test.dart';

void main() {
  final config = Config.fromEnv({
    'TELEGRAM_BOT_TOKEN': 'tg-secret',
    'PR_BOT_TOKEN': 'pr-secret',
    'APK_CHAT_ID': '-100',
    'OWNER_IDS': '1',
    'GITHUB_TOKEN': 'gh-secret',
  });

  group('Config.sandboxOf', () {
    test('gives every stand its own user, Flutter copy and work dir', () {
      final prod = config.sandboxOf(Stand.prod);
      final dev = config.sandboxOf(Stand.dev);

      expect(prod.user, 'builder-prod');
      expect(dev.user, 'builder-dev');
      expect(prod.flutterRoot, '/opt/flutter-prod');
      expect(dev.flutterRoot, '/opt/flutter-dev');
      expect(prod.root, '/work/prod');
      expect(dev.root, '/work/dev');
      expect(dev.gradleHome, '/work/dev/cache/gradle');
      expect(dev.sourceDir, '/work/dev/src');
      expect(dev.stagingDir, '/work/dev/staging');
    });

    test('signs dev with its own key, never the mounted release key', () {
      expect(config.signingDirOf(Stand.prod), '/secrets');
      expect(config.signingDirOf(Stand.dev), '/data/dev-signing');
    });
  });

  group('BuildSandbox.environment', () {
    final parent = {
      'TELEGRAM_BOT_TOKEN': 'tg-secret',
      'PR_BOT_TOKEN': 'pr-secret',
      'GITHUB_TOKEN': 'gh-secret',
      'GIT_CONFIG_VALUE_0': 'AUTHORIZATION: basic x',
      'JAVA_HOME': '/usr/lib/jvm/java-17',
      'ANDROID_HOME': '/opt/android-sdk',
      'PATH': '/root/bin:/usr/bin',
    };

    test('passes SDK locations only, none of the bot secrets', () {
      final env = config.sandboxOf(Stand.dev).environment(parent);

      expect(env.values.join('\n'), isNot(contains('secret')));
      expect(env.keys, isNot(contains('GIT_CONFIG_VALUE_0')));
      expect(env['JAVA_HOME'], '/usr/lib/jvm/java-17');
      expect(env['ANDROID_HOME'], '/opt/android-sdk');
      expect(env.containsKey('ANDROID_SDK_ROOT'), isFalse);
    });

    test('uses the stand Flutter, caches and stand name', () {
      final env = config.sandboxOf(Stand.dev).environment(parent);

      expect(env['PATH'], '/opt/flutter-dev/bin:/usr/lib/jvm/java-17/bin:/usr/local/bin:/usr/bin:/bin');
      expect(env['HOME'], '/work/dev/cache/home');
      expect(env['TMPDIR'], '/work/dev/cache/tmp');
      expect(env['GRADLE_USER_HOME'], '/work/dev/cache/gradle');
      expect(env['PUB_CACHE'], '/work/dev/cache/pub-cache');
      expect(env['OXO_STAND'], 'dev');
    });
  });

  test('runAsArguments drops to the stand user without new privileges', () {
    final args = config.sandboxOf(Stand.prod).runAsArguments('flutter', ['pub', 'get']);

    expect(args, [
      '--reuid=builder-prod',
      '--regid=builder-prod',
      '--clear-groups',
      '--no-new-privs',
      '--',
      'flutter',
      'pub',
      'get',
    ]);
  });

  group('isInsideDir', () {
    test('accepts files under the root', () {
      expect(isInsideDir('/work/dev/src', '/work/dev/src/build/app.apk'), isTrue);
    });

    test('rejects paths outside the root, including the root itself and look-alikes', () {
      expect(isInsideDir('/work/dev/src', '/secrets/upload.jks'), isFalse);
      expect(isInsideDir('/work/dev/src', '/work/dev/src'), isFalse);
      expect(isInsideDir('/work/dev/src', '/work/dev/src-other/a'), isFalse);
      expect(isInsideDir('/work/dev/src', '/work/dev/src/../../prod/staging/key.jks'), isFalse);
    });
  });

  group('git credentials', () {
    test('stay out of the remote URL', () {
      expect(config.repoRemoteUrl, 'https://github.com/Saidolimxoja/OXO-mobile.git');
      expect(config.repoRemoteUrl, isNot(contains('gh-secret')));
    });

    test('go to git through the environment as a GitHub auth header', () {
      final env = config.gitAuthEnvironment;

      expect(env['GIT_CONFIG_COUNT'], '1');
      expect(env['GIT_CONFIG_KEY_0'], 'http.https://github.com/.extraheader');
      expect(
        env['GIT_CONFIG_VALUE_0'],
        'AUTHORIZATION: basic ${base64.encode(utf8.encode('x-access-token:gh-secret'))}',
      );
    });
  });

  group('key properties', () {
    test('keystoreFileName takes the basename of a Windows or posix storeFile', () {
      expect(keystoreFileName('storeFile=C:\\keys\\upload.jks'), 'upload.jks');
      expect(keystoreFileName('storeFile=../keys/upload.jks'), 'upload.jks');
      expect(() => keystoreFileName('keyAlias=a'), throwsFormatException);
    });

    test('formatKeyProperties round-trips through parseProperties', () {
      final parsed = parseProperties(formatKeyProperties(storeFile: 'dev.jks', alias: 'dev', password: 'pw'));

      expect(parsed, {'storePassword': 'pw', 'keyPassword': 'pw', 'keyAlias': 'dev', 'storeFile': 'dev.jks'});
    });
  });
}
