import 'dart:io';

import 'package:delete_un_used_assets/delete_un_used_assets.dart';
import 'package:delete_un_used_assets/src/cli.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

/// Creates files below a new temporary directory and returns its path.
String createFiles(Map<String, String> files) {
  final temporary = Directory.systemTemp.createTempSync('unused_assets_');
  addTearDown(() => temporary.deleteSync(recursive: true));
  final root = temporary.resolveSymbolicLinksSync();
  files.forEach((path, content) => writeFile(root, path, content));
  return root;
}

/// Writes one file, and the directories it needs.
void writeFile(String root, String path, String content) {
  File(p.join(root, p.joinAll(p.posix.split(path))))
    ..createSync(recursive: true)
    ..writeAsStringSync(content);
}

/// A pubspec that lists [assets].
String pubspec(List<String> assets, {String name = 'app', String extra = ''}) =>
    '''
name: $name
publish_to: none
$extra
flutter:
  uses-material-design: true
  assets:
${assets.map((asset) => '    - $asset').join('\n')}
''';

/// Creates an app that lists `assets/`, has the given [assets] on disk, and
/// whose `lib/main.dart` contains [code].
String createApp({
  required List<String> assets,
  String code = '',
  List<String> entries = const ['assets/'],
  Map<String, String> files = const {},
  String extra = '',
}) => createFiles({
  'pubspec.yaml': pubspec(entries, extra: extra),
  'lib/main.dart': 'void main() {}\n$code',
  for (final asset in assets) asset: 'content of $asset',
  ...files,
});

/// The paths of the assets with [status].
List<String> pathsOf(ScanReport report, AssetStatus status) => [
  for (final asset in report.withStatus(status)) asset.path,
];

/// The status of each asset by its path.
Map<String, AssetStatus> statusesOf(ScanReport report) => {
  for (final asset in report.assets) asset.path: asset.status,
};

/// The content of every file below [root].
Map<String, String> snapshot(String root) => {
  for (final entity in Directory(
    root,
  ).listSync(recursive: true, followLinks: false))
    if (entity is File)
      p.posix.joinAll(p.split(p.relative(entity.path, from: root))): entity
          .readAsStringSync(),
};

/// The result of running the command-line tool.
typedef CliResult = ({int exitCode, String out, String err});

/// Runs the tool on the project in [root].
///
/// With an [answer], the tool believes that it runs in a terminal.
CliResult run(String root, List<String> arguments, {String? answer}) {
  final out = StringBuffer();
  final err = StringBuffer();
  final exitCode = runCli(
    ['--project', root, ...arguments],
    terminal: Terminal(
      out: out,
      err: err,
      isInteractive: answer != null,
      supportsColor: false,
      readLine: () => answer,
    ),
  );
  return (exitCode: exitCode, out: '$out', err: '$err');
}
