import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'redactor.dart';

class CommandFailure implements Exception {
  CommandFailure(this.command, this.exitCode, [this.output = '']);

  final String command;
  final int exitCode;
  final String output;

  @override
  String toString() => '`$command` exited with code $exitCode${output.isEmpty ? '' : '\n$output'}';
}

const _utf8 = Utf8Codec(allowMalformed: true);

/// Runs a command and feeds every output line (stdout and stderr) to [onLine].
/// With [includeParentEnvironment] false the command sees only [environment].
Future<int> streamProcess(
  String executable,
  List<String> args, {
  required void Function(String line) onLine,
  String? workingDirectory,
  Map<String, String>? environment,
  bool includeParentEnvironment = true,
}) async {
  final process = await Process.start(
    executable,
    args,
    workingDirectory: workingDirectory,
    environment: environment,
    includeParentEnvironment: includeParentEnvironment,
  );

  final readers = [process.stdout, process.stderr].map(
    (stream) => stream.transform(_utf8.decoder).transform(const LineSplitter()).forEach(onLine),
  );
  await Future.wait(readers);
  return process.exitCode;
}

/// Runs a command and returns stdout; failures carry redacted output.
Future<String> captureProcess(
  String executable,
  List<String> args, {
  required Redactor redactor,
  String? workingDirectory,
  Map<String, String>? environment,
  bool includeParentEnvironment = true,
}) async {
  final result = await Process.run(
    executable,
    args,
    workingDirectory: workingDirectory,
    environment: environment,
    includeParentEnvironment: includeParentEnvironment,
    stdoutEncoding: _utf8,
    stderrEncoding: _utf8,
  );

  if (result.exitCode != 0) {
    throw CommandFailure(
      redactor.redact('$executable ${args.join(' ')}'),
      result.exitCode,
      redactor.redact('${result.stderr}'.trim()),
    );
  }
  return '${result.stdout}';
}
