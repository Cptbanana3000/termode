/// Canonical release metadata for the Termode standalone runtime application.
class TermodeVersion {
  TermodeVersion._();

  /// Current engineering milestone identifier.
  static const String milestone = 'v0.99';

  /// Semantic release-candidate version name.
  static const String versionName = '1.0.0-rc.1';

  /// Monotonic Android build number matching `pubspec.yaml`.
  static const int buildNumber = 99;

  /// Short product headline printed in terminal startup banners and diagnostics.
  static const String displayLabel = 'Termode $milestone (v$versionName)';

  /// Subtitle displayed in the Settings About section.
  static const String aboutLabel =
      '$milestone (v$versionName Release Candidate)';

  /// Concise summary of shipped standalone runtimes and subsystems.
  static const String shippedCapabilitiesSummary =
      'Bash 5.2, Git 2.44.0 (Smart-HTTP + SSH), Node.js v24.18.0 + npm, '
      'CPython 3.14.6 + pip, OpenSSH 10.6p2, nano/vim/tmux, FGS WakeLock, '
      'W^X Plugins, Hardening';
}
