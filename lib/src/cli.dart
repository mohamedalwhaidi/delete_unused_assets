import 'dart:convert';
import 'dart:io';

import 'package:args/args.dart';

import 'inventory.dart';
import 'model.dart';
import 'project.dart';
import 'report.dart';
import 'scanner.dart';
import 'trash.dart';
import 'version.dart';

/// The exit codes of the command-line tool.
abstract final class ExitStatus {
  /// Everything went well.
  static const success = 0;

  /// `--check` found unused assets.
  static const unusedAssets = 1;

  /// The arguments or the project are not valid.
  static const usage = 2;

  /// Something could not be read, so nothing may be removed.
  static const incompleteScan = 3;

  /// Some files could not be moved.
  static const moveFailed = 4;
}

/// How the tool talks to the outside world. Replaced in tests.
class Terminal {
  /// Creates a terminal.
  Terminal({
    required this.out,
    required this.err,
    required this.isInteractive,
    required this.supportsColor,
    required this.readLine,
  });

  /// The terminal of the current process.
  factory Terminal.system() => Terminal(
    out: stdout,
    err: stderr,
    isInteractive: stdin.hasTerminal && stdout.hasTerminal,
    supportsColor:
        stdout.hasTerminal &&
        stdout.supportsAnsiEscapes &&
        (Platform.environment['NO_COLOR'] ?? '').isEmpty,
    readLine: stdin.readLineSync,
  );

  /// Receives results.
  final StringSink out;

  /// Receives errors.
  final StringSink err;

  /// Whether someone is there to answer a question.
  final bool isInteractive;

  /// Whether to use colors unless told otherwise.
  final bool supportsColor;

  /// Reads an answer.
  final String? Function() readLine;
}

ArgParser _buildParser() => ArgParser(usageLineLength: 80)
  ..addSeparator('What to do (the default is to report and change nothing):')
  ..addFlag(
    'apply',
    negatable: false,
    help: 'Move unused assets to $trashDirectory/, after asking.',
  )
  ..addFlag(
    'dry-run',
    abbr: 'n',
    negatable: false,
    help: 'Only report. This is the default.',
  )
  ..addFlag(
    'check',
    negatable: false,
    help: 'Only report, and exit with 1 if there are unused assets. For CI.',
  )
  ..addOption(
    'restore',
    valueHelp: 'run',
    help:
        'Put back what an earlier --apply moved. Takes the name of a '
        'directory in $trashDirectory/, or "latest".',
  )
  ..addSeparator('Options:')
  ..addOption(
    'project',
    abbr: 'p',
    valueHelp: 'dir',
    defaultsTo: '.',
    help: 'The Flutter project.',
  )
  ..addFlag('yes', abbr: 'y', negatable: false, help: 'Do not ask.')
  ..addMultiOption(
    'keep',
    valueHelp: 'glob',
    splitCommas: false,
    help: 'Never remove these assets. Can be repeated.',
  )
  ..addMultiOption(
    'ignore-dynamic',
    valueHelp: 'glob',
    splitCommas: false,
    help:
        'Source files whose computed strings are not asset paths. '
        'Can be repeated.',
  )
  ..addFlag('json', negatable: false, help: 'Print the report as JSON.')
  ..addFlag(
    'verbose',
    abbr: 'v',
    negatable: false,
    help: 'Also list the assets that are used, and where.',
  )
  ..addFlag('color', defaultsTo: null, help: 'Use colors.')
  ..addFlag('version', negatable: false, help: 'Print the version.')
  ..addFlag('help', abbr: 'h', negatable: false, help: 'Print this help.');

/// Runs the tool and returns its exit code. See [ExitStatus].
int runCli(List<String> arguments, {Terminal? terminal}) {
  final io = terminal ?? Terminal.system();
  final parser = _buildParser();
  final ArgResults options;
  try {
    options = parser.parse(arguments);
    _checkCombinations(options);
  } on FormatException catch (e) {
    io.err
      ..writeln(e.message)
      ..writeln('Run with --help to see the options.');
    return ExitStatus.usage;
  }

  if (options.flag('help')) {
    io.out
      ..writeln('Find the assets a Flutter project no longer uses.')
      ..writeln()
      ..writeln('Usage: delete_unused_assets [options] [<asset or folder>...]')
      ..writeln()
      ..writeln(parser.usage);
    return ExitStatus.success;
  }
  if (options.flag('version')) {
    io.out.writeln('$toolName $packageVersion');
    return ExitStatus.success;
  }

  final style = Style(
    enabled: options.wasParsed('color')
        ? options.flag('color')
        : io.supportsColor,
  );
  try {
    return options.option('restore') == null
        ? _scan(options, io, style)
        : _restore(options, io, style);
  } on ToolException catch (e) {
    io.err.writeln(e.message);
    return ExitStatus.usage;
  } on FileSystemException catch (e) {
    io.err.writeln('${e.message}: ${e.path ?? ''} ${e.osError ?? ''}'.trim());
    return ExitStatus.incompleteScan;
  }
}

void _checkCombinations(ArgResults options) {
  final actions = [
    for (final name in ['apply', 'dry-run', 'check', 'restore'])
      if (options.wasParsed(name)) '--$name',
  ];
  if (actions.length > 1) {
    throw FormatException('${actions.join(' and ')} cannot be combined.');
  }
  if (options.flag('json') &&
      (actions.any({'--apply', '--restore'}.contains))) {
    throw FormatException('--json cannot be combined with ${actions.single}.');
  }
  if (options.option('restore') != null && options.rest.isNotEmpty) {
    throw const FormatException('--restore does not take a list of assets.');
  }
}

int _scan(ArgResults options, Terminal io, Style style) {
  final report = scanProject(
    options.option('project')!,
    keep: options.multiOption('keep'),
    ignoreDynamic: options.multiOption('ignore-dynamic'),
    only: options.rest,
  );
  final unused = report.withStatus(AssetStatus.unused);

  if (options.flag('json')) {
    io.out.writeln(const JsonEncoder.withIndent('  ').convert(report.toJson()));
  } else if (report.assets.isEmpty && report.isComplete) {
    io.out.writeln(
      options.rest.isEmpty
          ? 'pubspec.yaml does not list any assets. Nothing to do.'
          : 'pubspec.yaml does not list any assets there. Nothing to do.',
    );
    for (final note in report.notes) {
      io.out.writeln('${style.yellow('Note:')} $note');
    }
  } else {
    io.out.write(
      formatReport(report, style: style, verbose: options.flag('verbose')),
    );
  }

  if (!report.isComplete) {
    io.err.writeln(
      'The scan is incomplete, so this result cannot be trusted. '
      'Nothing was changed.',
    );
    return ExitStatus.incompleteScan;
  }
  if (options.flag('check')) {
    return unused.isEmpty ? ExitStatus.success : ExitStatus.unusedAssets;
  }
  if (options.flag('apply')) {
    return unused.isEmpty
        ? ExitStatus.success
        : _apply(report, unused, options, io, style);
  }
  if (unused.isNotEmpty && !options.flag('json')) {
    io.out
      ..writeln()
      ..writeln(
        'Nothing was changed. Run again with --apply to move the unused '
        'assets to $trashDirectory/.',
      );
  }
  return ExitStatus.success;
}

int _apply(
  ScanReport report,
  List<Asset> unused,
  ArgResults options,
  Terminal io,
  Style style,
) {
  final files = unused.fold(0, (sum, asset) => sum + asset.files.length);
  io.out.writeln();
  if (!options.flag('yes')) {
    if (!io.isInteractive) {
      io.err.writeln(
        'Nothing was changed: there is no terminal to ask for confirmation. '
        'Add --yes to go ahead.',
      );
      return ExitStatus.usage;
    }
    io.out.write('Move ${count(files, 'file')} to $trashDirectory/? [y/N] ');
    final answer = io.readLine()?.trim().toLowerCase();
    if (answer != 'y' && answer != 'yes') {
      io.out.writeln('Nothing was changed.');
      return ExitStatus.success;
    }
  }

  final result = Trash(report.projectPath).remove(unused);
  if (result.moved.isNotEmpty) {
    io.out
      ..writeln(
        style.green(
          'Moved ${count(result.moved.length, 'file')} to '
          '$trashDirectory/${result.runId}/',
        ),
      )
      ..writeln('To undo this, run again with --restore ${result.runId}');
    _printPubspecAdvice(report, unused, result, io);
  }
  return _printFailures(result, io);
}

/// Flutter cannot build if `pubspec.yaml` lists something that does not exist.
void _printPubspecAdvice(
  ScanReport report,
  List<Asset> unused,
  MoveResult result,
  Terminal io,
) {
  final moved = result.moved.toSet();
  final entries = [
    for (final asset in unused)
      if (asset.files.every((file) => moved.contains(file.path)))
        for (final MapEntry(key: line, value: entry)
            in asset.pubspecEntries.entries)
          (line, entry),
    // Git does not store empty directories, so they are gone in a new clone.
    for (final (line, directory) in emptyDirectories(report.projectPath))
      if (moved.any((file) => file.startsWith('$directory/')))
        (line, '$directory/ (now empty)'),
  ]..sort((a, b) => a.$1.compareTo(b.$1));
  if (entries.isEmpty) return;
  io.out
    ..writeln()
    ..writeln('Now remove these entries from pubspec.yaml:');
  for (final (line, path) in entries) {
    io.out.writeln('  line $line: $path');
  }
}

int _restore(ArgResults options, Terminal io, Style style) {
  final project = Project.load(options.option('project')!);
  final trash = Trash(project.root);
  var runId = options.option('restore')!;
  if (runId == 'latest') {
    final runs = trash.runs;
    if (runs.isEmpty) {
      throw const ToolException('There is nothing in $trashDirectory/.');
    }
    runId = runs.last;
  }
  final result = trash.restore(runId);
  if (result.moved.isNotEmpty) {
    io.out.writeln(
      style.green(
        'Restored ${count(result.moved.length, 'file')} from '
        '$trashDirectory/$runId/',
      ),
    );
  }
  return _printFailures(result, io);
}

int _printFailures(MoveResult result, Terminal io) {
  if (result.failures.isEmpty) return ExitStatus.success;
  for (final failure in result.failures) {
    io.err.writeln('Left alone: $failure');
  }
  return ExitStatus.moveFailed;
}
