import 'dart:io';

import 'redactor.dart';

/// Writes timestamped lines to stdout; every line passes through the [Redactor].
class Logger {
  Logger(this._redactor);

  final Redactor _redactor;

  void log(String message) {
    stdout.writeln('${DateTime.now().toUtc().toIso8601String()} ${_redactor.redact(message)}');
  }
}
