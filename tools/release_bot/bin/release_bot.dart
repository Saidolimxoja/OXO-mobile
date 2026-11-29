import 'dart:io';

import 'package:release_bot/bot.dart';
import 'package:release_bot/config.dart';

const _exitConfigError = 78;

Future<void> main() async {
  final Config config;
  try {
    config = Config.fromEnv(Platform.environment);
  } on ConfigException catch (error) {
    stderr.writeln(error);
    exit(_exitConfigError);
  }

  await ReleaseBot.create(config).run();
}
