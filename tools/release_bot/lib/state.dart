import 'dart:convert';
import 'dart:io';

class BotState {
  BotState({
    this.lastReleasedVersion,
    this.lastReleasedSha,
    this.lastBuildAt,
    List<String>? lastReleaseFileIds,
    List<int>? recipients,
    Map<String, String>? prSeenMergedAt,
  })  : lastReleaseFileIds = lastReleaseFileIds ?? [],
        recipients = recipients ?? [],
        prSeenMergedAt = prSeenMergedAt ?? {};

  String? lastReleasedVersion;
  String? lastReleasedSha;
  String? lastBuildAt;

  /// Telegram `file_id`s of the last published APKs: anyone who asks the bot gets them.
  List<String> lastReleaseFileIds;
  final List<int> recipients;
  final Map<String, String> prSeenMergedAt;

  factory BotState.fromJson(Map<String, dynamic> json) => BotState(
        lastReleasedVersion: json['lastReleasedVersion'] as String?,
        lastReleasedSha: json['lastReleasedSha'] as String?,
        lastBuildAt: json['lastBuildAt'] as String?,
        lastReleaseFileIds: (json['lastReleaseFileIds'] as List? ?? []).cast<String>().toList(),
        recipients: (json['recipients'] as List? ?? []).cast<int>().toList(),
        prSeenMergedAt: (json['prSeenMergedAt'] as Map? ?? {}).cast<String, String>().map(MapEntry.new),
      );

  Map<String, dynamic> toJson() => {
        'lastReleasedVersion': lastReleasedVersion,
        'lastReleasedSha': lastReleasedSha,
        'lastBuildAt': lastBuildAt,
        'lastReleaseFileIds': lastReleaseFileIds,
        'recipients': recipients,
        'prSeenMergedAt': prSeenMergedAt,
      };
}

/// Keeps [BotState] in memory and persists it atomically (tmp file + rename).
/// Writes are synchronous, so concurrent async loops never interleave a save.
class StateStore {
  StateStore._(this._file, this.state);

  final File _file;
  final BotState state;

  /// Loads the state file; on first start creates it with [initialRecipients].
  factory StateStore.load(String path, {required List<int> initialRecipients}) {
    final file = File(path);
    final store = file.existsSync()
        ? StateStore._(file, BotState.fromJson(jsonDecode(file.readAsStringSync()) as Map<String, dynamic>))
        : StateStore._(file, BotState(recipients: [...initialRecipients]));
    store.save();
    return store;
  }

  void save() {
    _file.parent.createSync(recursive: true);
    final tmp = File('${_file.path}.tmp');
    tmp.writeAsStringSync(const JsonEncoder.withIndent('  ').convert(state.toJson()), flush: true);
    tmp.renameSync(_file.path);
  }
}
