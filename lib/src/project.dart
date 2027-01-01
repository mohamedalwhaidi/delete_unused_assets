import 'dart:io';

import 'package:glob/glob.dart';
import 'package:path/path.dart' as p;
import 'package:yaml/yaml.dart';

import 'model.dart';

/// The name of this package, and of its section in a project's pubspec.
const toolName = 'delete_un_used_assets';

/// The directory that removed assets are moved to.
const trashDirectory = 'deleted_assets';

/// A Flutter project on disk.
class Project {
  Project._(this.root, this.pubspec, this.keep, this.ignoreDynamic);

  /// Loads the project in [directory].
  ///
  /// Throws a [ToolException] if it is not a Flutter project.
  factory Project.load(String directory) {
    final pubspecFile = File(p.join(directory, 'pubspec.yaml'));
    if (!pubspecFile.existsSync()) {
      throw ToolException(
        'No pubspec.yaml in ${p.normalize(p.absolute(directory))}.\n'
        'Run this in the root of a Flutter project, or pass --project <dir>.',
      );
    }
    final YamlMap pubspec;
    try {
      pubspec = readYamlMap(pubspecFile);
    } on FormatException catch (e) {
      throw ToolException('Could not parse pubspec.yaml: ${e.message}');
    } on FileSystemException catch (e) {
      throw ToolException('Could not read pubspec.yaml: ${e.message}');
    }

    final config = pubspec[toolName];
    if (config != null && config is! YamlMap) {
      throw const ToolException('"$toolName" in pubspec.yaml must be a map.');
    }
    final options = config is YamlMap ? config : YamlMap();
    for (final key in options.keys) {
      if (key != 'keep' && key != 'ignore_dynamic') {
        throw ToolException(
          'Unknown option "$key" under "$toolName" in '
          'pubspec.yaml. Use "keep" or "ignore_dynamic".',
        );
      }
    }
    return Project._(
      Directory(directory).resolveSymbolicLinksSync(),
      pubspec,
      _globs(options, 'keep'),
      _globs(options, 'ignore_dynamic'),
    );
  }

  /// The canonical absolute path of the project.
  final String root;

  /// The parsed `pubspec.yaml`.
  final YamlMap pubspec;

  /// Assets that must never be removed.
  final List<Glob> keep;

  /// Source files whose computed strings are not asset paths.
  final List<Glob> ignoreDynamic;

  /// The name of the package.
  String get name => pubspec['name']?.toString() ?? p.basename(root);

  /// Whether the package can be published, and so used by unknown apps.
  bool get isPublishable => pubspec['publish_to'] != 'none';

  /// The `flutter: assets:` list, or null if there is none.
  ///
  /// Throws a [ToolException] if it is something else.
  YamlList? get assetEntries {
    final flutter = pubspec['flutter'];
    if (flutter is! YamlMap) return null;
    final assets = flutter['assets'];
    if (assets == null) return null;
    if (assets is YamlList) return assets;
    throw const ToolException(
      '"assets" under "flutter" in pubspec.yaml must be a list.',
    );
  }

  /// The closest enclosing pub workspace or Melos repository, if any.
  late final String? workspaceRoot = _findWorkspaceRoot();

  String? _findWorkspaceRoot() {
    if (_isWorkspace(root)) return root;
    var directory = root;
    while (!_isRepositoryRoot(directory)) {
      final parent = p.dirname(directory);
      if (parent == directory) return null;
      directory = parent;
      if (_isWorkspace(directory)) return directory;
    }
    return null;
  }

  static bool _isRepositoryRoot(String directory) =>
      FileSystemEntity.typeSync(p.join(directory, '.git')) !=
      FileSystemEntityType.notFound;

  static bool _isWorkspace(String directory) {
    if (File(p.join(directory, 'melos.yaml')).existsSync()) return true;
    final pubspec = File(p.join(directory, 'pubspec.yaml'));
    if (!pubspec.existsSync()) return false;
    try {
      return readYamlMap(pubspec).containsKey('workspace');
    } on FormatException {
      return false;
    } on FileSystemException {
      return false;
    }
  }

  /// The directories that may refer to this project's assets: the project,
  /// the workspace around it, and local packages it depends on.
  late final List<String> sourceRoots = _findSourceRoots();

  List<String> _findSourceRoots() {
    final roots = <String>[workspaceRoot ?? root];
    final visited = <String>{};

    void addDependenciesOf(String directory) {
      if (!visited.add(directory)) return;
      for (final name in ['pubspec.yaml', 'pubspec_overrides.yaml']) {
        final file = File(p.join(directory, name));
        if (!file.existsSync()) continue;
        final YamlMap pubspec;
        try {
          pubspec = readYamlMap(file);
        } on FormatException {
          continue;
        } on FileSystemException {
          continue;
        }
        for (final section in [
          'dependencies',
          'dev_dependencies',
          'dependency_overrides',
        ]) {
          final dependencies = pubspec[section];
          if (dependencies is! YamlMap) continue;
          for (final dependency in dependencies.values) {
            if (dependency is! YamlMap || dependency['path'] is! String) {
              continue;
            }
            final target = Directory(
              p.join(directory, dependency['path'] as String),
            );
            if (!target.existsSync()) continue;
            final path = target.resolveSymbolicLinksSync();
            if (!roots.any((r) => r == path || p.isWithin(r, path))) {
              roots.add(path);
            }
            addDependenciesOf(path);
          }
        }
      }
    }

    addDependenciesOf(root);
    return roots;
  }

  static List<Glob> _globs(YamlMap options, String key) {
    final value = options[key];
    if (value == null) return const [];
    if (value is! YamlList || value.any((item) => item is! String)) {
      throw ToolException(
        '"$key" under "$toolName" in pubspec.yaml must be a list of strings.',
      );
    }
    return [for (final pattern in value) parseGlob(pattern as String)];
  }
}

/// Parses [pattern], which is matched against paths with forward slashes.
///
/// A pattern that ends with a slash matches everything in that directory.
Glob parseGlob(String pattern) {
  try {
    final normalized = pattern.startsWith('./')
        ? pattern.substring(2)
        : pattern;
    return Glob(
      normalized.endsWith('/') ? '$normalized**' : normalized,
      context: p.posix,
    );
  } on FormatException catch (e) {
    throw ToolException('Invalid pattern "$pattern": ${e.message}');
  }
}

/// Reads a YAML file whose top level is a map.
YamlMap readYamlMap(File file) {
  final yaml = loadYamlNode(file.readAsStringSync());
  if (yaml is YamlMap) return yaml;
  if (yaml.value == null) return YamlMap();
  throw const FormatException('expected a map at the top level');
}

/// [path] relative to [root], with forward slashes.
String toRelativePosix(String path, String root) =>
    p.posix.joinAll(p.split(p.relative(path, from: root)));
