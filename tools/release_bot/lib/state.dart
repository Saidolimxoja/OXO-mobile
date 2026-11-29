import 'dart:convert';
import 'dart:io';

class BotState {
  BotState({
    this.lastReleasedVersion,
    this.lastReleasedSha,
    this.lastBuildAt,
    List<String>? lastReleaseFileIds,
    this.lastDevSha,
    this.lastDevBuildAt,
    List<int>? recipients,
    List<int>? subscribers,
    Map<String, String>? prSeenMergedAt,
  })  : lastReleaseFileIds = lastReleaseFileIds ?? [],
        recipients = recipients ?? [],
        subscribers = subscribers ?? [],
        prSeenMergedAt = prSeenMergedAt ?? {};

  String? lastReleasedVersion;
  String? lastReleasedSha;
  String? lastBuildAt;

  /// Telegram `file_id`s of the last published APKs: anyone who asks the bot gets them.
  List<String> lastReleaseFileIds;

  /// Last dev commit built for the owners (or the baseline set on the first start).
  String? lastDevSha;
  String? lastDevBuildAt;

  /// PR-notice recipients, managed by the owners with `/add` and `/remove`.
  final List<int> recipients;

  /// Everyone who pressed `/start`: each prod release is sent to them privately.
  final List<int> subscribers;
  final Map<String, String> prSeenMergedAt;

  factory BotState.fromJson(Map<String, dynamic> json) => BotState(
        lastReleasedVersion: json['lastReleasedVersion'] as String?,
        lastReleasedSha: json['lastReleasedSha'] as String?,
        lastBuildAt: json['lastBuildAt'] as String?,
        lastReleaseFileIds: (json['lastReleaseFileIds'] as List? ?? []).cast<String>().toList(),
        lastDevSha: json['lastDevSha'] as String?,
        lastDevBuildAt: json['lastDevBuildAt'] as String?,
        recipients: (json['recipients'] as List? ?? []).cast<int>().toList(),
        subscribers: (json['subscribers'] as List? ?? []).cast<int>().toList(),
        prSeenMergedAt: (json['prSeenMergedAt'] as Map? ?? {}).cast<String, String>().map(MapEntry.new),
      );

  Map<String, dynamic> toJson() => {
        'lastReleasedVersion': lastReleasedVersion,
        'lastReleasedSha': lastReleasedSha,
        'lastBuildAt': lastBuildAt,
        'lastReleaseFileIds': lastReleaseFileIds,
        'lastDevSha': lastDevSha,
        'lastDevBuildAt': lastDevBuildAt,
        'recipients': recipients,
        'subscribers': subscribers,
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
