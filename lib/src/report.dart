import 'model.dart';

/// Adds ANSI colors to text, if they are wanted.
class Style {
  /// Creates a style.
  const Style({required this.enabled});

  /// Whether to add colors.
  final bool enabled;

  String _wrap(String text, int code) =>
      enabled ? '\x1B[${code}m$text\x1B[0m' : text;

  /// Makes [text] stand out.
  String bold(String text) => _wrap(text, 1);

  /// Makes [text] recede.
  String dim(String text) => _wrap(text, 2);

  /// Colors [text] red.
  String red(String text) => _wrap(text, 31);

  /// Colors [text] green.
  String green(String text) => _wrap(text, 32);

  /// Colors [text] yellow.
  String yellow(String text) => _wrap(text, 33);
}

/// Formats [bytes] for people.
String formatSize(int bytes) {
  if (bytes < 1024) return '$bytes B';
  const units = ['KB', 'MB', 'GB', 'TB'];
  var value = bytes / 1024;
  var unit = 0;
  while (value >= 1024 && unit < units.length - 1) {
    value /= 1024;
    unit++;
  }
  return '${value.toStringAsFixed(value < 10 ? 1 : 0)} ${units[unit]}';
}

/// `1 asset`, `2 assets`.
String count(int n, String noun) => '$n $noun${n == 1 ? '' : 's'}';

/// Formats [report] for a terminal.
///
/// Unless [verbose] is set, long lists of assets that are left alone are
/// shortened. The list of unused assets is always complete.
String formatReport(
  ScanReport report, {
  required Style style,
  bool verbose = false,
}) {
  final out = StringBuffer();
  final unused = report.withStatus(AssetStatus.unused);
  final uncertain = report.withStatus(AssetStatus.uncertain);
  final kept = report.withStatus(AssetStatus.kept);
  final used = report.withStatus(AssetStatus.used);

  out
    ..writeln(
      '${style.bold(report.projectName)}: '
      '${count(report.assets.length, 'asset')}, '
      '${count(report.sourceCount, 'source file')} searched',
    )
    ..writeln();

  if (unused.isNotEmpty) {
    final size = unused.fold(0, (sum, asset) => sum + asset.size);
    out.writeln(
      style.red(style.bold('Unused: ${unused.length} (${formatSize(size)})')),
    );
    final width = unused.fold(
      0,
      (width, asset) => asset.path.length > width ? asset.path.length : width,
    );
    for (final asset in unused) {
      final variants = asset.files.length - 1;
      final details = [
        formatSize(asset.size).padLeft(7),
        if (variants > 0) '+ ${count(variants, 'variant')}',
      ].join('  ');
      out.writeln('  ${asset.path.padRight(width)}  ${style.dim(details)}');
    }
    out.writeln();
  }

  if (uncertain.isNotEmpty) {
    out.writeln(
      style.yellow(
        style.bold('Not sure: ${uncertain.length} (will not be touched)'),
      ),
    );
    _writeGroups(out, uncertain, style, limit: verbose ? null : 3);
    out.writeln();
  }

  if (verbose && kept.isNotEmpty) {
    out.writeln(style.bold('Kept: ${kept.length}'));
    for (final asset in kept) {
      out.writeln('  ${asset.path}');
    }
    out.writeln();
  }

  if (verbose && used.isNotEmpty) {
    out.writeln(style.bold('Used: ${used.length}'));
    for (final asset in used) {
      final location = asset.evidence?.location ?? '';
      out.writeln('  ${asset.path}  ${style.dim(location)}');
    }
    out.writeln();
  }

  for (final note in report.notes) {
    out.writeln('${style.yellow('Note:')} $note');
  }
  for (final problem in report.problems) {
    out.writeln('${style.red('Problem:')} $problem');
  }
  if (report.notes.isNotEmpty || report.problems.isNotEmpty) out.writeln();

  out.writeln(
    [
      '${unused.length} unused',
      '${uncertain.length} not sure',
      if (kept.isNotEmpty) '${kept.length} kept',
      '${used.length} used',
    ].join(', '),
  );
  return out.toString();
}

void _writeGroups(
  StringBuffer out,
  List<Asset> assets,
  Style style, {
  int? limit,
}) {
  final groups = <String, List<Asset>>{};
  for (final asset in assets) {
    final evidence = asset.evidence!;
    final location = evidence.location;
    final key = [
      '  ${evidence.reason}',
      if (location != null)
        '    $location${evidence.source == null ? '' : '  ${evidence.source}'}',
    ].join('\n');
    groups.putIfAbsent(key, () => []).add(asset);
  }
  groups.forEach((reason, assets) {
    out.writeln(style.dim(reason));
    final shown = limit == null || assets.length <= limit + 1
        ? assets
        : assets.take(limit);
    for (final asset in shown) {
      out.writeln('      ${asset.path}');
    }
    if (shown.length < assets.length) {
      out.writeln(style.dim('      and ${assets.length - shown.length} more'));
    }
  });
}
