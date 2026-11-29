import 'dart:async';

import 'apk_builder.dart';
import 'command_handler.dart';
import 'config.dart';
import 'git_repo.dart';
import 'github.dart';
import 'logger.dart';
import 'notifier.dart';
import 'pr_notice_service.dart';
import 'redactor.dart';
import 'release_service.dart';
import 'state.dart';
import 'subscriber_broadcast.dart';
import 'telegram.dart';

const _telegramRetryDelay = Duration(seconds: 5);
const _errorBackoff = Duration(seconds: 60);

/// Wires the services together and runs the three loops forever.
class ReleaseBot {
  ReleaseBot._({
    required this.config,
    required this.logger,
    required this.builder,
    required this.telegram,
    required this.store,
    required this.release,
    required this.prNotices,
    required this.commands,
  });

  factory ReleaseBot.create(Config config) {
    final redactor = Redactor()
      ..add(config.telegramBotToken)
      ..add(config.prBotToken)
      ..add(config.githubToken);
    final logger = Logger(redactor);

    final telegram = TelegramClient(config.telegramBotToken);
    final github = GithubClient(token: config.githubToken, owner: config.githubOwner);
    final store = StateStore.load(config.stateFile, initialRecipients: config.ownerIds);
    final notifier = Notifier(telegram, logger, ownerIds: config.ownerIds);
    final builder = ApkBuilder(config, redactor, logger);

    // PR notices come from a separate bot (the Dokploy one): it only sends, never polls,
    // so sharing its token with Dokploy is safe
    final prNotifier = Notifier(TelegramClient(config.prBotToken), logger, ownerIds: config.ownerIds);

    final release = ReleaseService(
      config: config,
      store: store,
      git: GitRepo(config, redactor),
      github: github,
      builder: builder,
      telegram: telegram,
      notifier: notifier,
      broadcast: SubscriberBroadcast(store: store, telegram: telegram, logger: logger),
      logger: logger,
    );

    return ReleaseBot._(
      config: config,
      logger: logger,
      builder: builder,
      telegram: telegram,
      store: store,
      release: release,
      prNotices: PrNoticeService(
        config: config,
        store: store,
        github: github,
        notifier: prNotifier,
        logger: logger,
      ),
      commands: CommandHandler(config: config, store: store, release: release, telegram: telegram),
    );
  }

  final Config config;
  final Logger logger;
  final ApkBuilder builder;
  final TelegramClient telegram;
  final StateStore store;
  final ReleaseService release;
  final PrNoticeService prNotices;
  final CommandHandler commands;

  Future<void> run() async {
    builder.prepareEnvironment();
    logger.log('Release bot started');

    await Future.wait([
      _telegramLoop(),
      _pollLoop('release check', release.checkForRelease),
      _pollLoop('PR notices', prNotices.checkAll),
    ]);
  }

  Future<void> _telegramLoop() async {
    var offset = 0;
    while (true) {
      try {
        for (final update in await telegram.getUpdates(offset: offset)) {
          offset = update.updateId + 1;
          await _handle(update);
        }
      } on Object catch (error) {
        logger.log('Telegram polling failed: $error');
        await Future<void>.delayed(_telegramRetryDelay);
      }
    }
  }

  Future<void> _handle(TelegramUpdate update) async {
    try {
      await commands.handle(update);
    } on Object catch (error) {
      logger.log('Command failed: $error');
    }
  }

  Future<void> _pollLoop(String name, Future<void> Function() tick) async {
    while (true) {
      var delay = config.pollInterval;
      try {
        await tick();
      } on Object catch (error) {
        logger.log('$name failed: $error');
        delay = _errorBackoff > delay ? delay : _errorBackoff;
      }
      await Future<void>.delayed(delay);
    }
  }
}
