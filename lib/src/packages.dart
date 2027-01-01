import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:yaml/yaml.dart';

import 'dart_lexer.dart';
import 'dart_strings.dart';
import 'inventory.dart';
import 'model.dart';
import 'project.dart';
import 'source_files.dart';

/// Packages of the Flutter SDK. None of them loads an app's assets by name.
const _sdkPackages = {
  'flutter',
  'flutter_driver',
  'flutter_gen',
  'flutter_goldens',
  'flutter_localizations',
  'flutter_test',
  'flutter_web_plugins',
  'fuchsia_remote_debug_protocol',
  'integration_test',
  'sky_engine',
};

/// Finds the assets that packages from elsewhere load by a name of their own,
/// such as a translation package that reads `assets/flutter_i18n/`.
///
/// Packages are only searched for complete paths and folders. They say nothing
/// about the app's own code, so unlike there a file name is not enough.
class PackageSearch {
  /// Creates a search in the packages that [project] has resolved.
  PackageSearch(this.project, Iterable<Candidate> candidates)
    : _paths = {
        for (final candidate in candidates)
          for (final file in candidate.files)
            file.path.toLowerCase(): candidate,
        for (final candidate in candidates)
          candidate.path.toLowerCase(): candidate,
      };

  /// The project whose dependencies are searched.
  final Project project;

  final Map<String, Candidate> _paths;

  /// What was found, with the first place that names each asset.
  final Map<Candidate, Evidence> found = {};

  /// Set if the packages could not be searched.
  String? note;

  /// Searches every package outside of [localRoots].
  void run(List<String> localRoots) {
    if (_paths.isEmpty || !_hasExternalDependencies) return;
    final packages = _resolvedPackages();
    if (packages == null) {
      note =
          'The packages this project depends on were not searched, because '
          'they have not been downloaded. Run "flutter pub get" first.';
      return;
    }
    final missing = <String>[];
    packages.forEach((name, root) {
      if (_sdkPackages.contains(name) || name == project.name) return;
      if (localRoots.any((r) => r == root || p.isWithin(r, root))) return;
      final library = Directory(p.join(root, 'lib'));
      if (!Directory(root).existsSync()) {
        missing.add(name);
      } else if (library.existsSync()) {
        _searchPackage(name, root, library);
      }
    });
    if (missing.isNotEmpty) {
      note =
          'These packages were not searched, because they are not on this '
          'computer: ${missing.join(', ')}. Run "flutter pub get" first.';
    }
  }

  bool get _hasExternalDependencies {
    for (final section in ['dependencies', 'dev_dependencies']) {
      final dependencies = project.pubspec[section];
      if (dependencies is! YamlMap) continue;
      final isExternal = dependencies.values.any(
        (value) =>
            value is! YamlMap ||
            !(value.containsKey('path') || value.containsKey('sdk')),
      );
      if (isExternal) return true;
    }
    return false;
  }

  /// The directories of all packages by name, as `pub get` left them.
  Map<String, String>? _resolvedPackages() {
    for (final root in {project.root, ?project.workspaceRoot}) {
      final file = File(p.join(root, '.dart_tool', 'package_config.json'));
      if (!file.existsSync()) continue;
      try {
        final config = jsonDecode(file.readAsStringSync());
        if (config case {'packages': final List<Object?> packages}) {
          return {
            for (final package in packages)
              if (package case {
                'name': final String name,
                'rootUri': final String uri,
              })
                name: p.normalize(p.fromUri(file.uri.resolve(uri))),
          };
        }
      } on FormatException {
        continue;
      } on FileSystemException {
        continue;
      }
    }
    return null;
  }

  void _searchPackage(String name, String root, Directory library) {
    final List<FileSystemEntity> entities;
    try {
      entities = library.listSync(recursive: true, followLinks: false);
    } on FileSystemException {
      return;
    }
    for (final entity in entities) {
      if (entity is! File || p.extension(entity.path) != '.dart') continue;
      final String? text;
      try {
        text = readText(entity.path);
      } on FileSystemException {
        continue;
      }
      if (text == null || !_mayNameAsset(text)) continue;
      for (final sequence in tokenizeDart(text).sequences) {
        for (final literal in literalsIn(sequence)) {
          final matches = _match(root, literal);
          if (matches.isEmpty) continue;
          final line = '\n'
              .allMatches(text.substring(0, literal.offset))
              .length;
          final evidence = Evidence(
            'named by a package the project depends on',
            file: 'package:$name/${toRelativePosix(entity.path, library.path)}',
            line: line + 1,
            source: literal.source,
          );
          for (final candidate in matches) {
            found.putIfAbsent(candidate, () => evidence);
          }
        }
      }
    }
  }

  /// The start of every asset path: `assets/`, or the name of a file that is
  /// not in a folder. Most files contain none of them and can be skipped.
  late final RegExp _start = RegExp(
    {
      for (final path in _paths.keys)
        RegExp.escape(
          path.contains('/') ? path.substring(0, path.indexOf('/') + 1) : path,
        ),
    }.join('|'),
    caseSensitive: false,
  );

  bool _mayNameAsset(String text) => _start.hasMatch(text);

  static final _leading = RegExp(r'^(?:\./|/)');

  /// Whether the package in [root] has a file or folder of its own at [path].
  static bool _has(String root, String path) {
    try {
      final type = FileSystemEntity.typeSync(
        p.joinAll([root, ...path.split('/')]),
      );
      return type != FileSystemEntityType.notFound;
    } on ArgumentError {
      return false;
    } on FileSystemException {
      // Not every string is a valid path on Windows.
      return false;
    }
  }

  Iterable<Candidate> _match(String root, DartLiteral literal) {
    final parts = [
      for (final part in literal.parts) part is TextPart ? part.text : null,
    ];
    final scope = 'packages/${project.name}/';
    var head = parts.takeWhile((part) => part != null).join();
    final isComplete = !parts.contains(null);
    final prefix = head.startsWith(scope)
        ? scope.length
        : _leading.firstMatch(head)?.end ?? 0;
    head = head.substring(prefix);
    if (head.isEmpty) return const [];
    final slash = head.lastIndexOf('/');
    // Code that deals with any asset, such as `'assets/$name'`, does not have
    // one of its own in mind.
    final known = parts.nonNulls.join().substring(prefix);
    if (known.indexOf('/') == known.length - 1) return const [];

    // The package means its own files.
    final own = isComplete || slash < 0 ? head : head.substring(0, slash);
    if (_has(root, own)) return const [];

    final lower = head.toLowerCase();
    if (isComplete) {
      if (_paths[lower] case final candidate?) return [candidate];
      if (slash < 0) return const [];
      final folder = lower.endsWith('/') ? lower : '$lower/';
      return [
        for (final MapEntry(key: path, value: candidate) in _paths.entries)
          if (path.startsWith(folder)) candidate,
      ];
    }
    if (slash < 0) return const [];
    final pieces = [
      lower,
      for (final part in parts.skipWhile((part) => part != null))
        part?.toLowerCase(),
    ];
    final expression = RegExp(
      '^${pieces.map((part) => part == null ? '.*' : RegExp.escape(part)).join()}',
      dotAll: true,
    );
    return [
      for (final MapEntry(key: path, value: candidate) in _paths.entries)
        if (expression.hasMatch(path)) candidate,
    ];
  }
}
