import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:release_bot/apk_builder.dart';
import 'package:release_bot/git_repo.dart';
import 'package:release_bot/github.dart';
import 'package:release_bot/logger.dart';
import 'package:release_bot/notifier.dart';
import 'package:release_bot/redactor.dart';
import 'package:release_bot/release_service.dart';
import 'package:release_bot/stand.dart';
import 'package:release_bot/state.dart';
import 'package:release_bot/subscriber_broadcast.dart';
import 'package:release_bot/version.dart';
import 'package:test/test.dart';

import 'fakes.dart';

const _secondOwnerId = 222;
const _subscriberId = 333;
const _released = AppVersion(1, 2, 3, 6);
const _bumped = AppVersion(1, 2, 4, 7);

class _FakeGit implements GitRepo {
  final heads = <String, ReleaseHead>{};
  var changed = ['lib/main.dart'];

  @override
  Future<void> sync() async {}

  @override
  Future<List<String>> changedPaths(String from, String to) async => changed;

  @override
  Future<ReleaseHead> readHead(String branch) async => heads[branch]!;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FakeGithub implements GithubClient {
  @override
  Future<List<String>> compareCommitMessages(String repo, String base, String head) async => [];

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FakeBuilder implements ApkBuilder {
  _FakeBuilder(this._dir);

  final Directory _dir;
  final builds = <(Stand, String)>[];

  @override
  Future<BuildArtifacts> build({required String sha, required AppVersion version, required Stand stand}) async {
    builds.add((stand, sha));
    File apk(String abi) => File(p.join(_dir.path, '${stand.label}-$abi.apk'))..writeAsStringSync('apk');

    return BuildArtifacts(arm64: apk('arm64'), arm32: apk('arm32'), symbolsDir: _dir);
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  late Directory dir;
  late StateStore store;
  late FakeTelegram telegram;
  late _FakeGit git;
  late _FakeBuilder builder;

  ReleaseService service({Set<Object> blocked = const {}}) {
    final config = testConfig(dir.path, ownerIds: [ownerId, _secondOwnerId]);
    final logger = Logger(Redactor());
    telegram = FakeTelegram(blocked: blocked);

    return ReleaseService(
      config: config,
      store: store,
      git: git,
      github: _FakeGithub(),
      builder: builder,
      telegram: telegram,
      notifier: Notifier(telegram, logger, ownerIds: config.ownerIds),
      broadcast: SubscriberBroadcast(store: store, telegram: telegram, logger: logger, pause: Duration.zero),
      logger: logger,
    );
  }

  void heads({required AppVersion mainVersion, String mainSha = 'main-1', String devSha = 'dev-1'}) {
    git.heads
      ..['main'] = ReleaseHead(sha: mainSha, version: mainVersion)
      ..['dev'] = ReleaseHead(sha: devSha, version: _released);
  }

  setUp(() {
    dir = Directory.systemTemp.createTempSync('release_bot_service');
    store = StateStore.load(p.join(dir.path, 'state.json'), initialRecipients: [ownerId]);
    store.state
      ..lastReleasedVersion = '$_released'
      ..lastReleasedSha = 'main-1'
      ..lastDevSha = 'dev-1'
      ..subscribers.add(_subscriberId);
    git = _FakeGit();
    builder = _FakeBuilder(dir);
  });

  tearDown(() => dir.deleteSync(recursive: true));

  test('first start sets both baselines without building', () async {
    store.state
      ..lastReleasedVersion = null
      ..lastReleasedSha = null
      ..lastDevSha = null;
    heads(mainVersion: _bumped, mainSha: 'main-2', devSha: 'dev-2');

    await service().checkForRelease();

    expect(builder.builds, isEmpty);
    expect(store.state.lastReleasedVersion, '$_bumped');
    expect(store.state.lastDevSha, 'dev-2');
  });

  test('a new main commit without a version bump builds nothing', () async {
    heads(mainVersion: _released, mainSha: 'main-2');

    await service().checkForRelease();

    expect(builder.builds, isEmpty);
  });

  test('a version bump on main publishes prod to the group and every subscriber', () async {
    heads(mainVersion: _bumped, mainSha: 'main-2');

    await service().checkForRelease();

    expect(builder.builds, [(Stand.prod, 'main-2')]);
    expect(telegram.documentsTo(apkChatId), ['PROD-arm64.apk', 'PROD-arm32.apk']);
    expect(telegram.textsTo(_subscriberId).single, contains('1.2.3 → <b>1.2.4</b>'));
    expect(telegram.documentsTo(_subscriberId), ['uploaded-1', 'uploaded-2']);
    expect(store.state.lastReleasedVersion, '$_bumped');
    expect(store.state.lastReleaseFileIds, ['uploaded-1', 'uploaded-2']);
  });

  test('a new dev commit goes to the owners only, uploaded once', () async {
    heads(mainVersion: _released, devSha: 'dev-2');

    await service().checkForRelease();

    expect(builder.builds, [(Stand.dev, 'dev-2')]);
    expect(telegram.textsTo(ownerId).single, contains(devApiBaseUrl));
    expect(telegram.documentsTo(ownerId), ['DEV-arm64.apk', 'DEV-arm32.apk']);
    expect(telegram.documentsTo(_secondOwnerId), ['uploaded-1', 'uploaded-2']);
    expect(telegram.messages.where((m) => m.$1 == apkChatId || m.$1 == _subscriberId), isEmpty);
    expect(store.state.lastDevSha, 'dev-2');
  });

  test('a dev commit that changes only tools/ is skipped without a build', () async {
    heads(mainVersion: _released, devSha: 'dev-2');
    git.changed = ['tools/release_bot/lib/bot.dart'];

    await service().checkForRelease();

    expect(builder.builds, isEmpty);
    expect(telegram.messages, isEmpty);
    expect(store.state.lastDevSha, 'dev-2');
  });

  test('an owner who blocked the bot does not stop the dev build reaching the others', () async {
    heads(mainVersion: _released, devSha: 'dev-2');

    await service(blocked: {ownerId}).checkForRelease();

    expect(telegram.documentsTo(_secondOwnerId), ['DEV-arm64.apk', 'DEV-arm32.apk']);
    expect(store.state.lastDevSha, 'dev-2');
  });

  test('prod goes first when both stands have something new; dev follows on the next tick', () async {
    heads(mainVersion: _bumped, mainSha: 'main-2', devSha: 'dev-2');
    final release = service();

    await release.checkForRelease();
    expect(builder.builds, [(Stand.prod, 'main-2')]);

    await release.checkForRelease();
    expect(builder.builds, [(Stand.prod, 'main-2'), (Stand.dev, 'dev-2')]);
  });
}
