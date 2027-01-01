import 'dart:io';

import 'package:delete_un_used_assets/delete_un_used_assets.dart';

/// Prints the unused assets of a Flutter project.
///
/// The command-line tool does the same and more:
///
/// ```sh
/// dart run delete_un_used_assets
/// ```
void main(List<String> arguments) {
  final ScanReport report;
  try {
    report = scanProject(arguments.isEmpty ? '.' : arguments.first);
  } on ToolException catch (e) {
    stderr.writeln(e.message);
    exitCode = 1;
    return;
  }

  for (final asset in report.withStatus(AssetStatus.unused)) {
    print('${asset.path}: ${asset.size} bytes');
  }
  for (final asset in report.withStatus(AssetStatus.uncertain)) {
    print('${asset.path}: not sure, ${asset.evidence!.reason}');
  }
}
