/// Whether an asset can be removed.
enum AssetStatus {
  /// Something refers to the asset.
  used,

  /// The asset matches a `keep` pattern.
  kept,

  /// The asset may be in use, but the source code cannot prove it. Never
  /// removed.
  uncertain,

  /// Nothing refers to the asset.
  unused,
}

/// Why an asset was given its [AssetStatus].
class Evidence {
  /// Creates a piece of evidence.
  const Evidence(this.reason, {this.file, this.line, this.source});

  /// A short explanation in plain English.
  final String reason;

  /// The file the evidence was found in, relative to the project.
  final String? file;

  /// The 1-based line the evidence was found at.
  final int? line;

  /// The text that was found.
  final String? source;

  /// The evidence as `file:line`, or null if it does not come from a file.
  String? get location => file == null
      ? null
      : line == null
      ? file
      : '$file:$line';

  /// A JSON representation.
  Map<String, Object?> toJson() => {
    'reason': reason,
    if (file != null) 'file': file,
    if (line != null) 'line': line,
    if (source != null) 'source': source,
  };
}

/// One file on disk that belongs to an [Asset].
class AssetFile {
  /// Creates a file.
  const AssetFile(this.path, {required this.size, required this.modified});

  /// The path relative to the project, always with forward slashes.
  final String path;

  /// The size in bytes when the project was scanned.
  final int size;

  /// When the file was last changed before the project was scanned.
  final DateTime modified;
}

/// An asset as Flutter sees it: one key, plus its resolution variants.
class Asset {
  /// Creates an asset.
  const Asset({
    required this.path,
    required this.files,
    required this.status,
    this.evidence,
    this.pubspecEntries = const {},
  });

  /// The key used to load the asset, such as `assets/logo.png`.
  final String path;

  /// The main file and its variants, such as `assets/2.0x/logo.png`.
  final List<AssetFile> files;

  /// The verdict.
  final AssetStatus status;

  /// Why the asset has this [status]. Null for unused assets.
  final Evidence? evidence;

  /// The entries of `pubspec.yaml` that list this asset by name, by line.
  final Map<int, String> pubspecEntries;

  /// The combined size of all [files] in bytes.
  int get size => files.fold(0, (sum, file) => sum + file.size);

  /// A JSON representation.
  Map<String, Object?> toJson() => {
    'path': path,
    'status': status.name,
    'size': size,
    'files': [for (final file in files) file.path],
    if (evidence != null) 'evidence': evidence!.toJson(),
    if (pubspecEntries.isNotEmpty)
      'pubspec': [
        for (final MapEntry(key: line, value: entry) in pubspecEntries.entries)
          {'line': line, 'entry': entry},
      ],
  };
}

/// Everything a scan found out about a project.
class ScanReport {
  /// Creates a report.
  const ScanReport({
    required this.projectName,
    required this.projectPath,
    required this.assets,
    required this.sourceCount,
    required this.notes,
    required this.problems,
  });

  /// The `name` in `pubspec.yaml`.
  final String projectName;

  /// The absolute, canonical path of the project.
  final String projectPath;

  /// Every asset declared by the project, sorted by path.
  final List<Asset> assets;

  /// How many files were searched for references.
  final int sourceCount;

  /// Things worth knowing that do not affect the result.
  final List<String> notes;

  /// Reasons the scan is incomplete. Nothing may be removed if there are any.
  final List<String> problems;

  /// Whether everything that had to be read was read.
  bool get isComplete => problems.isEmpty;

  /// The assets with the given [status].
  List<Asset> withStatus(AssetStatus status) => [
    for (final asset in assets)
      if (asset.status == status) asset,
  ];

  /// A JSON representation.
  Map<String, Object?> toJson() => {
    'project': projectName,
    'path': projectPath,
    'sourceFiles': sourceCount,
    'complete': isComplete,
    'summary': {
      for (final status in AssetStatus.values)
        status.name: withStatus(status).length,
      'unusedBytes': withStatus(
        AssetStatus.unused,
      ).fold(0, (sum, asset) => sum + asset.size),
    },
    'assets': [for (final asset in assets) asset.toJson()],
    'notes': notes,
    'problems': problems,
  };
}

/// An error that is explained to the user without a stack trace.
class ToolException implements Exception {
  /// Creates an exception.
  const ToolException(this.message);

  /// What went wrong, and what to do about it.
  final String message;

  @override
  String toString() => message;
}
