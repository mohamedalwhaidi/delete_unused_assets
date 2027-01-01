import 'dart:io';

import 'package:delete_un_used_assets/src/cli.dart';

/// The command of version 1. Kept so that existing scripts get an explanation
/// instead of an error.
void main(List<String> arguments) {
  stderr.writeln(
    'delete_un_used_assets:start is deprecated. '
    'Use: dart run delete_un_used_assets\n'
    'Since version 2 it only reports. Add --apply to move unused assets.\n',
  );
  exitCode = runCli(arguments);
}
