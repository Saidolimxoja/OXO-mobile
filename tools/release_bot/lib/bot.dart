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
    required this.prBot,
  });

  factory ReleaseBot.create(Config config) {
    final redactor = Redactor()
      ..add(config.telegramBotToken)
      ..add(config.prBotToken)
      ..add(config.githubToken)
      ..add(config.gitAuthHeader);
    final logger = Logger(redactor);

    final telegram = TelegramClient(config.telegramBotToken);
    final github = GithubClient(token: config.githubToken, owner: config.githubOwner);
    final store = StateStore.load(config.stateFile, initialRecipients: config.ownerIds);
    final notifier = Notifier(telegram, logger, ownerIds: config.ownerIds);
    final git = GitRepo(config, redactor);
    final builder = ApkBuilder(config, git, redactor, logger);

    // PR notices come from a separate bot (the Dokploy one). Dokploy only sends with its
    // token and never reads updates, so this service may read them: the owners manage the
    // PR recipient list right in the bot the notices come from
    final prTelegram = TelegramClient(config.prBotToken);
    final prNotifier = Notifier(prTelegram, logger, ownerIds: config.ownerIds);

    final release = ReleaseService(
      config: config,
      store: store,
      git: git,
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
      prBot: config.prBotToken == config.telegramBotToken
          ? null
          : (
              telegram: prTelegram,
              commands: CommandHandler(
                config: config,
                store: store,
                release: release,
                telegram: prTelegram,
                onlyCommands: CommandHandler.recipientCommands,
              ),
            ),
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

  /// The PR bot's own commands; null when PR notices go through the main bot.
  final ({TelegramClient telegram, CommandHandler commands})? prBot;

  Future<void> run() async {
    await builder.prepareEnvironment();
    logger.log('Release bot started');

    final pr = prBot;
    await Future.wait([
      _telegramLoop('APK bot', telegram, commands),
      if (pr != null) _telegramLoop('PR bot', pr.telegram, pr.commands),
      _pollLoop('release check', release.checkForRelease),
      _pollLoop('PR notices', prNotices.checkAll),
    ]);
  }

  Future<void> _telegramLoop(String name, TelegramClient client, CommandHandler handler) async {
    var offset = 0;
    while (true) {
      try {
        for (final update in await client.getUpdates(offset: offset)) {
          offset = update.updateId + 1;
          await _handle(name, handler, update);
        }
      } on Object catch (error) {
        logger.log('$name polling failed: $error');
        await Future<void>.delayed(_telegramRetryDelay);
      }
    }
  }

  Future<void> _handle(String name, CommandHandler handler, TelegramUpdate update) async {
    try {
      await handler.handle(update);
    } on Object catch (error) {
      logger.log('$name command failed: $error');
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
