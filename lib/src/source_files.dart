import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:path/path.dart' as p;

import 'project.dart';

/// Directories that never contain anything the developer wrote.
const _ignoredDirectories = {
  '.dart_tool',
  '.fvm',
  '.git',
  '.gradle',
  '.hg',
  '.idea',
  '.plugin_symlinks',
  '.pub-cache',
  '.svn',
  '.symlinks',
  'node_modules',
};

/// A `build` directory holds build output if it is next to one of these.
const _buildFiles = [
  'pubspec.yaml',
  'build.gradle',
  'build.gradle.kts',
  'CMakeLists.txt',
  'Podfile',
  'package.json',
];

const _binaryExtensions = {
  '.7z', '.aac', '.aar', '.apk', '.avif', '.bin', '.bmp', '.bz2', '.db', //
  '.dll', '.dylib', '.eot', '.exe', '.flac', '.flr', '.gif', '.glb', '.gz',
  '.heic', '.icns', '.ico', '.jar', '.jks', '.jpeg', '.jpg', '.keystore',
  '.ktx', '.m4a', '.m4v', '.mkv', '.mov', '.mp3', '.mp4', '.ogg', '.onnx',
  '.opus', '.otf', '.pdf', '.png', '.psd', '.riv', '.so', '.sqlite', '.tflite',
  '.tif', '.tiff', '.ttc', '.ttf', '.wasm', '.wav', '.webm', '.webp', '.woff',
  '.woff2', '.xcf', '.zip',
};

/// Lists the files that may contain references to assets.
class SourceFiles {
  final Set<String> _visited = {};

  /// Absolute paths, in a stable order.
  final Set<String> files = {};

  /// The canonical paths that symbolic links point to.
  final Set<String> linkTargets = {};

  /// Things that could not be read.
  final List<String> problems = [];

  /// Adds every source file below [directory].
  ///
  /// Symbolic links are followed, because the code behind them is part of the
  /// app. Nothing is ever removed through them.
  void addAll(String directory) {
    final String resolved;
    final List<FileSystemEntity> entities;
    try {
      resolved = Directory(directory).resolveSymbolicLinksSync();
      if (!_visited.add(resolved)) return;
      entities = Directory(directory).listSync(followLinks: false)
        ..sort((a, b) => a.path.compareTo(b.path));
    } on FileSystemException catch (e) {
      problems.add('Could not list $directory: ${e.osError ?? e.message}');
      return;
    }

    final names = {for (final entity in entities) p.basename(entity.path)};
    for (final entity in entities) {
      final name = p.basename(entity.path);
      if (entity is Link) _addLinkTarget(entity);
      switch (FileSystemEntity.typeSync(entity.path)) {
        case FileSystemEntityType.directory:
          if (_ignoredDirectories.contains(name)) continue;
          if (name == 'build' && _buildFiles.any(names.contains)) continue;
          if (name == 'ephemeral' &&
              p.basename(directory).toLowerCase() == 'flutter') {
            continue;
          }
          if (name == 'Pods' && names.contains('Podfile')) continue;
          if (name == trashDirectory && names.contains('pubspec.yaml')) {
            continue;
          }
          addAll(entity.path);
        case FileSystemEntityType.file:
          final extension = p.extension(name).toLowerCase();
          if (!_binaryExtensions.contains(extension)) files.add(entity.path);
        default:
          // A broken link, a socket or a pipe.
          break;
      }
    }
  }

  void _addLinkTarget(Link link) {
    try {
      linkTargets.add(link.resolveSymbolicLinksSync());
    } on FileSystemException {
      // A broken link points to nothing that could be removed.
    }
  }
}

/// Reads [path], or returns null if it is not a text file.
String? readText(String path) {
  final Uint8List bytes = File(path).readAsBytesSync();
  final length = bytes.length;
  if (length >= 2) {
    final isLittleEndian = bytes[0] == 0xFF && bytes[1] == 0xFE;
    final isBigEndian = bytes[0] == 0xFE && bytes[1] == 0xFF;
    if (isLittleEndian || isBigEndian) {
      final endian = isLittleEndian ? Endian.little : Endian.big;
      final data = ByteData.sublistView(bytes);
      return String.fromCharCodes([
        for (var i = 2; i + 1 < length; i += 2) data.getUint16(i, endian),
      ]);
    }
  }
  final head = length < 8192 ? length : 8192;
  for (var i = 0; i < head; i++) {
    if (bytes[i] == 0) return null;
  }
  return utf8.decode(bytes, allowMalformed: true);
}
