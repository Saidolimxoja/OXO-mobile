/// The server an APK talks to. Names and file labels match the stands of `build-apk.ps1`.
///
/// prod: built when the version on the release branch grows; goes to the APK group and
/// to everyone who pressed `/start`.
/// dev: built on every new commit of the dev branch against the test API; goes only to
/// the owners, who check it on their phones before a prod release.
enum Stand {
  prod,
  dev;

  String get label => name.toUpperCase();

  /// `/build` argument: none means prod.
  static Stand? fromArgument(String? argument) {
    if (argument == null) return prod;

    for (final stand in values) {
      if (stand.name == argument.toLowerCase()) return stand;
    }
    return null;
  }
}
