/// App version in the pubspec format `x.y.z+n`.
class AppVersion implements Comparable<AppVersion> {
  const AppVersion(this.major, this.minor, this.patch, this.build);

  static final _pattern = RegExp(r'^(\d+)\.(\d+)\.(\d+)(?:\+(\d+))?$');
  static final _pubspecLine = RegExp(r'^version:\s*(\S+)', multiLine: true);

  final int major;
  final int minor;
  final int patch;
  final int build;

  factory AppVersion.parse(String raw) {
    final match = _pattern.firstMatch(raw.trim());
    if (match == null) throw FormatException('Not a x.y.z+n version', raw);

    return AppVersion(
      int.parse(match.group(1)!),
      int.parse(match.group(2)!),
      int.parse(match.group(3)!),
      int.parse(match.group(4) ?? '0'),
    );
  }

  factory AppVersion.fromPubspec(String pubspecContent) {
    final match = _pubspecLine.firstMatch(pubspecContent);
    if (match == null) throw const FormatException('No version: line in pubspec.yaml');

    return AppVersion.parse(match.group(1)!);
  }

  /// `x.y.z` without the build number: used in file names and release notes.
  String get name => '$major.$minor.$patch';

  @override
  int compareTo(AppVersion other) {
    for (final pair in [
      (major, other.major),
      (minor, other.minor),
      (patch, other.patch),
      (build, other.build),
    ]) {
      if (pair.$1 != pair.$2) return pair.$1.compareTo(pair.$2);
    }
    return 0;
  }

  @override
  bool operator ==(Object other) => other is AppVersion && compareTo(other) == 0;

  @override
  int get hashCode => Object.hash(major, minor, patch, build);

  @override
  String toString() => '$name+$build';
}
