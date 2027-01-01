import 'dart:io';

import 'package:path/path.dart' as p;

import 'inventory.dart';
import 'model.dart';
import 'project.dart';

/// The outcome of moving files.
class MoveResult {
  /// Creates a result.
  const MoveResult(this.runId, this.moved, this.failures);

  /// The name of the directory below [trashDirectory] that was used.
  final String runId;

  /// The files that were moved, relative to the project.
  final List<String> moved;

  /// What went wrong, in full sentences.
  final List<String> failures;
}

/// Moves unused assets into `deleted_assets/<run>/`, and back again.
///
/// A file keeps its path relative to the project, so the directory of a run
/// is all there is to know about it.
class Trash {
  /// Creates a trash for the project in [projectPath], a canonical path.
  const Trash(this.projectPath);

  /// The canonical path of the project.
  final String projectPath;

  /// The absolute path of the trash.
  String get path => p.join(projectPath, trashDirectory);

  /// What [_createRun] calls a directory. Version 1 put files right into
  /// [trashDirectory], which are not a run.
  static final _runId = RegExp(r'^\d{4}-\d{2}-\d{2}_\d{6}(?:_\d+)?$');

  /// The runs that can be restored, oldest first.
  List<String> get runs {
    _checkTrash();
    final directory = Directory(path);
    if (!directory.existsSync()) return const [];
    return [
      for (final entity in directory.listSync(followLinks: false))
        if (entity is Directory && _runId.hasMatch(p.basename(entity.path)))
          p.basename(entity.path),
    ]..sort();
  }

  /// Moves the files of [assets] out of the way.
  ///
  /// A file that changed since the scan is left alone.
  MoveResult remove(Iterable<Asset> assets, {DateTime? now}) {
    _checkTrash();
    final runId = _createRun(now ?? DateTime.now());
    final moved = <String>[];
    final failures = <String>[];
    for (final file in assets.expand((asset) => asset.files)) {
      try {
        _checkUnchanged(file);
        _move(file.path, '$trashDirectory/$runId/${file.path}');
        moved.add(file.path);
      } on ToolException catch (e) {
        failures.add(e.message);
      } on FileSystemException catch (e) {
        failures.add('Could not move ${file.path}: ${e.osError ?? e.message}');
      }
    }
    if (moved.isEmpty) _deleteEmptyDirectories(Directory(p.join(path, runId)));
    return MoveResult(runId, moved, failures);
  }

  /// Puts the files of a run back. Never overwrites a file.
  MoveResult restore(String runId) {
    if (!runs.contains(runId)) {
      throw ToolException('There is no $trashDirectory/$runId to restore.');
    }
    final run = Directory(p.join(path, runId));
    final moved = <String>[];
    final failures = <String>[];
    final files = [
      for (final entity in run.listSync(recursive: true, followLinks: false))
        if (entity is File) toRelativePosix(entity.path, run.path),
    ]..sort();
    for (final file in files) {
      try {
        _move('$trashDirectory/$runId/$file', file);
        moved.add(file);
      } on ToolException catch (e) {
        failures.add(e.message);
      } on FileSystemException catch (e) {
        failures.add('Could not restore $file: ${e.osError ?? e.message}');
      }
    }
    _deleteEmptyDirectories(run);
    return MoveResult(runId, moved, failures);
  }

  String _absolute(String path) =>
      p.joinAll([projectPath, ...p.posix.split(path)]);

  void _checkTrash() {
    final type = FileSystemEntity.typeSync(path, followLinks: false);
    if (type != FileSystemEntityType.notFound &&
        type != FileSystemEntityType.directory) {
      throw const ToolException('$trashDirectory is not a directory.');
    }
  }

  String _createRun(DateTime now) {
    String two(int value) => '$value'.padLeft(2, '0');
    final base =
        '${now.year}-${two(now.month)}-${two(now.day)}_'
        '${two(now.hour)}${two(now.minute)}${two(now.second)}';
    Directory(path).createSync();
    for (var attempt = 1; ; attempt++) {
      final runId = attempt == 1 ? base : '${base}_$attempt';
      final directory = Directory(p.join(path, runId));
      if (directory.existsSync()) continue;
      directory.createSync();
      return runId;
    }
  }

  void _checkUnchanged(AssetFile file) {
    if (!isRealPath(projectPath, file.path)) {
      throw ToolException(
        '${file.path} is gone or is no longer inside the project.',
      );
    }
    final stat = FileStat.statSync(_absolute(file.path));
    if (stat.size != file.size || stat.modified != file.modified) {
      throw ToolException('${file.path} changed since the scan.');
    }
  }

  /// Renames [from] to [to]. Both are relative to the project.
  ///
  /// There is no fallback to copy and delete: if a file cannot be renamed
  /// within the project, leaving it in place is the safe outcome.
  void _move(String from, String to) {
    final target = _absolute(to);
    if (FileSystemEntity.typeSync(target, followLinks: false) !=
        FileSystemEntityType.notFound) {
      throw ToolException('$to already exists.');
    }
    if (!isRealPath(projectPath, from)) {
      throw ToolException('$from is not a regular file inside the project.');
    }
    final directory = Directory(p.dirname(target));
    // Check the part that exists before creating the rest of it.
    var existing = directory;
    while (!existing.existsSync()) {
      existing = existing.parent;
    }
    final resolved = existing.resolveSymbolicLinksSync();
    if (resolved.toLowerCase() != existing.path.toLowerCase()) {
      throw ToolException('$to is reached through a symbolic link.');
    }
    directory.createSync(recursive: true);
    File(_absolute(from)).renameSync(target);
  }

  void _deleteEmptyDirectories(Directory directory) {
    for (final entity in directory.listSync(followLinks: false)) {
      if (entity is Directory) _deleteEmptyDirectories(entity);
    }
    if (directory.listSync(followLinks: false).isEmpty) directory.deleteSync();
    final trash = Directory(path);
    if (directory.parent.path == path &&
        trash.existsSync() &&
        trash.listSync(followLinks: false).isEmpty) {
      trash.deleteSync();
    }
  }
}
