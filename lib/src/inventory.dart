import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:yaml/yaml.dart';

import 'model.dart';
import 'project.dart';

/// An asset that has not been classified yet.
class Candidate {
  /// Creates a candidate.
  Candidate(this.path);

  /// The key used to load the asset.
  final String path;

  /// The main file and its variants.
  final List<AssetFile> files = [];

  /// The entries of `pubspec.yaml` that list this asset by name, by line.
  final Map<int, String> pubspecEntries = {};

  /// Set if the asset must be left alone whatever the source code says.
  Evidence? protection;
}

/// The assets a project declares.
class Inventory {
  /// Every declared asset by its key.
  final Map<String, Candidate> candidates = {};

  /// Declared directories by the line of `pubspec.yaml` they are on.
  final Map<String, int> directories = {};

  /// Things worth knowing.
  final List<String> notes = [];

  /// Things that could not be read.
  final List<String> problems = [];
}

/// A directory such as `2x`, `2.0x` or `1.5x`. The same rule as Flutter's.
final _variantDirectory = RegExp(r'^\d+(\.\d*)?x$');

/// Files the operating system or git leaves behind. Never worth reporting.
const _clutter = {'.ds_store', '.gitkeep', '.keep', 'thumbs.db', '.gitignore'};

const _fontExtensions = {'.ttf', '.otf', '.ttc', '.woff', '.woff2'};

const _platformDirectories = {
  'android',
  'ios',
  'linux',
  'macos',
  'web',
  'windows',
};

const _translationExtensions = {
  '.arb',
  '.csv',
  '.ftl',
  '.json',
  '.po',
  '.toml',
  '.xml',
  '.yaml',
  '.yml',
};

const _translationDirectories = {
  'i18n',
  'intl',
  'l10n',
  'lang',
  'langs',
  'language',
  'languages',
  'locale',
  'locales',
  'translation',
  'translations',
};

/// A name that is, or ends with, something shaped like a locale.
final _localeName = RegExp(
  r'^(?:.*[_-])?([a-z]{2}|fil)(?:[_-][a-z]{4})?(?:[_-](?:[a-z]{2}|\d{3}))?$',
);

/// ISO 639-1 language codes.
final _languages = {
  'fil',
  ...('aa ab ae af ak am an ar as av ay az ba be bg bh bi bm bn bo br bs ca ce '
          'ch co cr cs cu cv cy da de dv dz ee el en eo es et eu fa ff fi fj '
          'fo fr fy ga gd gl gn gu gv ha he hi ho hr ht hu hy hz ia id ie ig '
          'ii ik in io is it iu iw ja jv ka kg ki kj kk kl km kn ko kr ks ku '
          'kv kw ky la lb lg li ln lo lt lu lv mg mh mi mk ml mn mr ms mt my '
          'na nb nd ne ng nl nn no nr nv ny oc oj om or os pa pi pl ps pt qu '
          'rm rn ro ru rw sa sc sd se sg si sk sl sm sn so sq sr ss st su sv '
          'sw ta te tg th ti tk tl tn to tr ts tt tw ty ug uk ur uz ve vi vo '
          'wa wo xh yi yo za zh zu')
      .split(' '),
};

bool _isLocale(String name) =>
    _languages.contains(_localeName.firstMatch(name)?.group(1));

/// Lists the files that Flutter would bundle for [project].
Inventory takeInventory(Project project) {
  final inventory = Inventory();
  final entries = project.assetEntries;
  if (entries == null) return inventory;

  for (final node in entries.nodes) {
    final line = node.span.start.line + 1;
    final declared = _declaredPath(node);
    if (declared == null) {
      inventory.problems.add('pubspec.yaml:$line is not a valid asset entry.');
      continue;
    }
    _addEntry(project, inventory, declared, line);
  }

  for (final candidate in inventory.candidates.values) {
    candidate.files.sort((a, b) => a.path.compareTo(b.path));
    candidate.protection ??= _protectionFor(candidate.path);
  }
  return inventory;
}

String? _declaredPath(YamlNode node) {
  final value = node.value;
  final path = value is YamlMap ? value['path'] : value;
  return path is String && path.trim().isNotEmpty ? path : null;
}

void _addEntry(
  Project project,
  Inventory inventory,
  String declared,
  int line,
) {
  final path = _existingPath(project.root, declared);
  if (path == null) {
    // `packages/other/...` is bundled from another package, not from here.
    if (!declared.startsWith('packages/')) {
      inventory.notes.add(
        'pubspec.yaml:$line lists $declared, which does not exist.',
      );
    }
    return;
  }
  if (path == '.' || p.posix.isAbsolute(path) || path.startsWith('..')) {
    inventory.notes.add(
      'pubspec.yaml:$line lists $declared, which is not a directory inside '
      'the project. Its files were not checked.',
    );
    return;
  }

  final absolute = p.joinAll([project.root, ...p.posix.split(path)]);
  final List<String> mainFiles;
  if (FileSystemEntity.isDirectorySync(absolute)) {
    inventory.directories[path] = line;
    mainFiles = [
      for (final file in _filesIn(absolute, inventory)) '$path/$file',
    ];
  } else {
    mainFiles = [path];
  }

  final directory = p.posix.dirname(path);
  final parent = FileSystemEntity.isDirectorySync(absolute) ? path : directory;
  final variantDirectories = _variantDirectoriesIn(
    p.joinAll([project.root, ...p.posix.split(parent)]),
    inventory,
  );

  for (final main in mainFiles) {
    final name = p.posix.basename(main);
    if (_clutter.contains(name.toLowerCase())) continue;
    final key = _keyOf(main);
    final candidate = inventory.candidates.putIfAbsent(
      key,
      () => Candidate(key),
    );
    if (main == path) candidate.pubspecEntries[line] = declared;
    _addFile(project, inventory, candidate, main);
    for (final variant in variantDirectories) {
      _addFile(
        project,
        inventory,
        candidate,
        p.posix.normalize('$parent/$variant/$name'),
      );
    }
  }
}

/// Finds [declared] on disk. Flutter treats entries as URIs, so a space may
/// have been written as `%20`.
///
/// Returns the path as the file system spells it, so that two entries for one
/// file are recognized even if they differ in case.
String? _existingPath(String root, String declared) {
  String decoded;
  try {
    decoded = Uri.decodeFull(declared);
  } on ArgumentError {
    decoded = declared;
  } on FormatException {
    decoded = declared;
  }
  for (final path in {declared, decoded}) {
    final normalized = p.posix.normalize(path);
    final absolute = p.joinAll([root, ...p.posix.split(normalized)]);
    if (FileSystemEntity.typeSync(absolute) != FileSystemEntityType.notFound) {
      final resolved = File(absolute).resolveSymbolicLinksSync();
      final isSame =
          resolved.toLowerCase() == p.normalize(absolute).toLowerCase();
      return isSame ? toRelativePosix(resolved, root) : normalized;
    }
    // Flutter accepts a file that only exists as a variant.
    final directory = Directory(p.dirname(absolute));
    if (!directory.existsSync() || declared.endsWith('/')) continue;
    final hasVariant = directory
        .listSync(followLinks: false)
        .where((entity) => _variantDirectory.hasMatch(p.basename(entity.path)))
        .any(
          (entity) =>
              File(p.join(entity.path, p.basename(absolute))).existsSync(),
        );
    if (hasVariant) return normalized;
  }
  return null;
}

/// `assets/2.0x/logo.png` is a variant of `assets/logo.png`.
String _keyOf(String path) {
  final directory = p.posix.dirname(path);
  if (!_variantDirectory.hasMatch(p.posix.basename(directory))) return path;
  return p.posix.normalize(
    p.posix.join(p.posix.dirname(directory), p.posix.basename(path)),
  );
}

void _addFile(
  Project project,
  Inventory inventory,
  Candidate candidate,
  String path,
) {
  if (candidate.files.any((file) => file.path == path)) return;
  final absolute = p.joinAll([project.root, ...p.posix.split(path)]);
  final stat = FileStat.statSync(absolute);
  if (stat.type != FileSystemEntityType.file) return;
  candidate.files.add(
    AssetFile(path, size: stat.size, modified: stat.modified),
  );
  if (!isRealPath(project.root, path)) {
    candidate.protection = const Evidence('reached through a symbolic link');
  }
}

/// Whether [path] is inside [root] without any symbolic link on the way.
///
/// The comparison ignores case, because the file system may do so too.
bool isRealPath(String root, String path) {
  final absolute = p.normalize(p.joinAll([root, ...p.posix.split(path)]));
  try {
    final resolved = File(absolute).resolveSymbolicLinksSync();
    return p.isWithin(root, absolute) &&
        resolved.toLowerCase() == absolute.toLowerCase();
  } on FileSystemException {
    return false;
  }
}

List<String> _filesIn(String directory, Inventory inventory) => [
  for (final entity in _list(directory, inventory))
    if (FileSystemEntity.isFileSync(entity.path)) p.basename(entity.path),
];

List<String> _variantDirectoriesIn(String directory, Inventory inventory) => [
  for (final entity in _list(directory, inventory))
    if (_variantDirectory.hasMatch(p.basename(entity.path)) &&
        FileSystemEntity.isDirectorySync(entity.path))
      p.basename(entity.path),
];

List<FileSystemEntity> _list(String directory, Inventory inventory) {
  try {
    return Directory(directory).listSync(followLinks: false);
  } on FileSystemException catch (e) {
    final problem = 'Could not list $directory: ${e.osError ?? e.message}';
    if (!inventory.problems.contains(problem)) inventory.problems.add(problem);
    return const [];
  }
}

/// Files that are commonly loaded without their name appearing in the code.
Evidence? _protectionFor(String path) {
  final segments = p.posix.split(path.toLowerCase());
  final name = segments.last;
  final extension = p.posix.extension(name);

  if (segments.length == 1) {
    return const Evidence('sits in the root of the project');
  }
  if (_platformDirectories.contains(segments.first)) {
    return Evidence('belongs to the ${segments.first} project');
  }
  if (extension == '.dart') return const Evidence('is source code');
  if (name.startsWith('.')) {
    return const Evidence('hidden files are often loaded by a default name');
  }
  if (_fontExtensions.contains(extension)) {
    return const Evidence('fonts are often loaded by family name');
  }
  if (_translationExtensions.contains(extension) &&
      (_isLocale(name.split('.').first) ||
          segments.any(_translationDirectories.contains))) {
    return const Evidence('looks like a translation');
  }
  return null;
}

/// Directories listed in `pubspec.yaml` that do not contain any file, with the
/// line they are listed on.
List<(int line, String directory)> emptyDirectories(String root) {
  final inventory = takeInventory(Project.load(root));
  return [
    for (final MapEntry(key: directory, value: line)
        in inventory.directories.entries)
      if (!Directory(p.joinAll([root, ...p.posix.split(directory)]))
          .listSync(recursive: true, followLinks: false)
          .any((entity) => entity is! Directory))
        (line, directory),
  ];
}
