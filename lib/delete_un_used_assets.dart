/// Finds the assets a Flutter project no longer uses.
///
/// Most people want the command-line tool. This library is for scripts that
/// need the same answer:
///
/// ```dart
/// final report = scanProject('path/to/app');
/// for (final asset in report.withStatus(AssetStatus.unused)) {
///   print('${asset.path} (${asset.size} bytes)');
/// }
/// ```
library;

export 'src/model.dart';
export 'src/scanner.dart' show scanProject;
