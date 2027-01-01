import 'dart:math' as math;

import 'package:path/path.dart' as p;

import 'inventory.dart';

/// How strongly a piece of text points at an asset.
enum MatchStrength {
  /// The text names the asset.
  definite,

  /// The text may name the asset once the program runs.
  possible,
}

/// A piece of text that points at a [candidate].
class AssetMatch {
  /// Creates a match.
  const AssetMatch(this.candidate, this.strength, this.reason, [this.offset]);

  /// The asset.
  final Candidate candidate;

  /// How certain the match is.
  final MatchStrength strength;

  /// A short explanation.
  final String reason;

  /// Where in the text the match was found, if the text is a whole file.
  final int? offset;
}

/// Interpolated values are replaced by this character, which cannot occur in
/// a path.
const _hole = '\x00';

/// Explains a [MatchStrength.possible] match with a computed string.
const builtAtRuntime = 'may be loaded by a path that is built at run time';

const _folderNamed = 'its folder or the start of its path is named in the code';

const _missing =
    'the code names a file in this folder that does not exist, which may be a '
    'template';

const _sameName = 'a file with the same name is used from another folder';

/// Finds asset paths in text.
///
/// All comparisons ignore case. Every rule errs on the side of matching: a
/// false match only keeps a file that could have been removed.
class AssetMatcher {
  /// Creates a matcher for [candidates].
  AssetMatcher(Iterable<Candidate> candidates)
    : _entries = [for (final candidate in candidates) _Entry(candidate)] {
    final extensions = <String>{};
    for (final entry in _entries) {
      for (final name in entry.names) {
        final extension = p.posix.extension(name);
        if (extension.length < 2) {
          _withoutExtension.add(entry);
          continue;
        }
        extensions.add(extension);
        _byName.putIfAbsent(name, () => []).add(entry);
        _nameLengths.putIfAbsent(extension, () => {}).add(name.length);
      }
      for (
        var directory = p.posix.dirname(entry.path);
        directory != '.';
        directory = p.posix.dirname(directory)
      ) {
        _directories.add(directory);
      }
    }
    _extension = extensions.isEmpty
        ? null
        : RegExp('(?:${extensions.map(RegExp.escape).join('|')})(?![a-z0-9_])');
  }

  final List<_Entry> _entries;
  final List<_Entry> _withoutExtension = [];
  final Map<String, List<_Entry>> _byName = {};
  final Map<String, Set<int>> _nameLengths = {};
  final Set<String> _directories = {};
  final Map<String, List<_Entry>> _patternCache = {};
  late final RegExp? _extension;

  /// Finds the assets that a Dart string literal may refer to.
  ///
  /// In [parts], null stands for a value that is only known at run time. Set
  /// [isTransformed] if the string is changed before it is used, and
  /// [isMissing] if it is the path of a file that should exist but does not.
  /// With [staticOnly], no guesses are made about computed strings.
  List<AssetMatch> matchLiteral(
    List<String?> parts, {
    bool isTransformed = false,
    bool isMissing = false,
    bool staticOnly = false,
  }) {
    final text = parts.map((part) => part ?? _hole).join().toLowerCase();
    final matches = _matchNames(text);
    if (staticOnly) return matches;

    void addPossible(Iterable<_Entry> entries, String reason) {
      for (final entry in entries) {
        matches.add(
          AssetMatch(entry.candidate, MatchStrength.possible, reason),
        );
      }
    }

    final isUrl = text.startsWith('http://') || text.startsWith('https://');
    if (isUrl) return matches;

    if (isTransformed && text.contains('/')) {
      final directory = text.substring(0, text.lastIndexOf('/') + 1);
      addPossible(_matchPattern('$directory$_hole'), builtAtRuntime);
    }
    if (isMissing && matches.isEmpty) {
      addPossible(_matchSiblings(text), _missing);
    }
    final pattern = text.replaceAll(_placeholder, _hole);
    if (pattern.contains(_hole)) {
      addPossible(_matchPattern(pattern), builtAtRuntime);
    } else {
      addPossible(_matchPrefix(text), _folderNamed);
    }
    return matches;
  }

  /// Finds the assets mentioned anywhere in [text], the contents of a file
  /// that is not Dart. With [folders], also finds mentions of their folders.
  List<AssetMatch> matchText(String text, {required bool folders}) {
    final lower = text.toLowerCase();
    return [..._matchNames(lower), if (folders) ..._matchFolders(lower)];
  }

  /// Values that are filled in later, such as `{name}`, `%s` or `<name>`.
  static final _placeholder = RegExp(r'\{[^{}]*\}|%\d*[sd]|<\w+>|\*+');

  static bool _isWordCharacter(int c) =>
      (c >= 0x61 && c <= 0x7A) ||
      (c >= 0x30 && c <= 0x39) ||
      c == 0x5F ||
      c == 0x2D ||
      c > 0x7F;

  static bool _isPathDelimiter(int c) =>
      c <= 0x20 || '"\'`<>()[]{}|,;=*?:\$'.codeUnits.contains(c);

  List<AssetMatch> _matchNames(String text) {
    final matches = <AssetMatch>[];
    final extension = _extension;
    if (extension != null) {
      for (final match in extension.allMatches(text)) {
        for (final length in _nameLengths[match[0]]!) {
          final start = match.end - length;
          if (start < 0) continue;
          final entries = _byName[text.substring(start, match.end)];
          if (entries == null) continue;
          if (start > 0 && _isWordCharacter(text.codeUnitAt(start - 1))) {
            continue;
          }
          _addNameMatches(matches, entries, text, start, match.end);
        }
      }
    }
    for (final entry in _withoutExtension) {
      for (final name in entry.names) {
        var start = text.indexOf(name);
        while (start >= 0) {
          final end = start + name.length;
          final isWhole =
              (start == 0 || !_isWordCharacter(text.codeUnitAt(start - 1))) &&
              (end == text.length || !_isWordCharacter(text.codeUnitAt(end)));
          if (isWhole) _addNameMatches(matches, [entry], text, start, end);
          start = text.indexOf(name, end);
        }
      }
    }
    return matches;
  }

  void _addNameMatches(
    List<AssetMatch> matches,
    List<_Entry> entries,
    String text,
    int nameStart,
    int end,
  ) {
    var start = nameStart;
    while (start > 0 && !_isPathDelimiter(text.codeUnitAt(start - 1))) {
      start--;
    }
    final mentioned = _normalize(text.substring(start, end));
    for (final entry in entries) {
      final isSame = entry.paths.any(
        (path) =>
            path == mentioned ||
            path.endsWith('/$mentioned') ||
            // The path may have been cut off at a space.
            path.endsWith(' $mentioned') ||
            mentioned.endsWith('/$path'),
      );
      matches.add(
        AssetMatch(
          entry.candidate,
          isSame ? MatchStrength.definite : MatchStrength.possible,
          isSame ? 'named in the code' : _sameName,
          nameStart,
        ),
      );
    }
  }

  static final _packagePrefix = RegExp(r'^packages/[^/\x00]+/');
  static final _relativePrefix = RegExp(r'^(?:\.\.?/)+');
  static final _scheme = RegExp(r'^[a-z][a-z0-9+.-]*:/*');

  static String _normalize(String path) => path
      .replaceAll(r'\', '/')
      .replaceFirst(_scheme, '')
      .replaceFirst(_relativePrefix, '')
      .replaceFirst(RegExp('^/+'), '')
      .replaceFirst(_packagePrefix, '');

  static int _wordCharacters(String text) =>
      text.codeUnits.where((c) => _isWordCharacter(c) && c != 0x2D).length;

  /// Matches a complete literal that names a folder or the start of a path:
  /// `'assets/icons'`, `'assets/icons/ic_'` or `'assets/icons/home'`.
  Iterable<_Entry> _matchPrefix(String text) {
    if (!text.contains('/')) {
      return _directories.contains(text)
          ? _entries.where((entry) => entry.isInside(text))
          : const [];
    }
    final isAbsolute = text.startsWith('/');
    final prefix = _normalize(text);
    if (_wordCharacters(prefix) < 2) return const [];
    return _entries.where(
      (entry) => entry.paths.any(
        (path) =>
            path.startsWith(prefix) ||
            // '/home' is far more likely to be a route than a folder.
            (!isAbsolute && path.contains('/$prefix')),
      ),
    );
  }

  /// Matches the folder of a path to a file that does not exist. It may be a
  /// template like `assets/icon_XX.png` that is completed somewhere else.
  Iterable<_Entry> _matchSiblings(String text) {
    final path = _normalize(text);
    final extension = p.posix.extension(path);
    if (!path.contains('/') || !_nameLengths.containsKey(extension)) {
      return const [];
    }
    final directory = p.posix.dirname(path);
    return _entries.where((entry) {
      final own = p.posix.dirname(entry.path);
      return own == directory || own.endsWith('/$directory');
    });
  }

  List<_Entry> _matchPattern(String pattern) =>
      _patternCache.putIfAbsent(pattern, () {
        final expression = _compile(pattern);
        if (expression == null) return const [];
        return [
          for (final entry in _entries)
            if (entry.paths.any((path) => expression.hasMatch('/$path'))) entry,
        ];
      });

  static final _endsWithExtension = RegExp(r'\.[a-z0-9]{2,}$');

  /// Turns a string with holes into an expression that is matched against
  /// `/path/to/asset.png`, or null if it says too little to mean anything.
  static RegExp? _compile(String pattern) {
    var text = pattern.replaceAll(r'\', '/');
    if (!text.startsWith(_hole)) {
      text = text
          .replaceFirst(_scheme, '')
          .replaceFirst(_relativePrefix, '')
          .replaceFirst(_packagePrefix, '')
          .replaceFirst(RegExp('^packages/$_hole/'), '$_hole/');
    }
    final literals = text.split(_hole);
    final known = literals.join();
    final hasFolder = literals.any(
      (part) => part.contains('/') && _wordCharacters(known) >= 2,
    );
    final hasExtension = _endsWithExtension.hasMatch(literals.last);
    if (!hasFolder && !hasExtension && _wordCharacters(known) < 3) return null;

    final expression = StringBuffer('^');
    final first = literals.first;
    if (first.isNotEmpty) {
      // Without a leading slash the path may be relative to any folder.
      if (!first.startsWith('/')) expression.write('(?:.*)/');
    }
    expression.write(literals.map(RegExp.escape).join('.*'));
    if (literals.last.contains('/') && !hasExtension) {
      // The rest of the path may be added somewhere else, ...
      expression.write('.*');
    } else if (literals.last.isNotEmpty && !hasExtension) {
      // ... or just the extension.
      expression.write(r'(?:\.[a-z0-9.]+)?');
    }
    expression.write(r'$');
    return RegExp(expression.toString(), dotAll: true);
  }

  /// The end of a path into a folder with an extension, which is a format of
  /// its own: `AppIcon.icon/`.
  static final _bundle = RegExp(r'\w\.[a-z]\w*/$');

  /// Finds `assets/icons/` and `assets/icons/ic_` outside of Dart.
  Iterable<AssetMatch> _matchFolders(String text) sync* {
    for (final directory in _directories) {
      var start = text.indexOf(directory);
      while (start >= 0) {
        var end = start + directory.length;
        final startsPath =
            start == 0 ||
            (!_isWordCharacter(text.codeUnitAt(start - 1)) &&
                !_bundle.hasMatch(
                  text.substring(math.max(0, start - 40), start),
                ));
        final hasSlash = end < text.length && text[end] == '/';
        if (startsPath && (hasSlash || directory.contains('/'))) {
          if (hasSlash) end++;
          final rest = end;
          while (end < text.length && _isWordCharacter(text.codeUnitAt(end))) {
            end++;
          }
          // Anything else is a longer path, which is handled by itself.
          final isComplete = end == text.length || !'/.'.contains(text[end]);
          if (isComplete && (hasSlash || end == rest)) {
            final prefix =
                '$directory/${hasSlash ? text.substring(rest, end) : ''}';
            for (final entry in _entries) {
              if (entry.paths.any((path) => path.startsWith(prefix))) {
                yield AssetMatch(
                  entry.candidate,
                  MatchStrength.possible,
                  _folderNamed,
                  start,
                );
              }
            }
          }
        }
        start = text.indexOf(directory, start + directory.length);
      }
    }
  }
}

class _Entry {
  _Entry(this.candidate) : path = candidate.path.toLowerCase() {
    final all = {
      path,
      for (final file in candidate.files) file.path.toLowerCase(),
    };
    paths = {
      ...all,
      for (final path in all) Uri.encodeFull(path).toLowerCase(),
    }.toList();
    names = {for (final path in paths) p.posix.basename(path)};
  }

  final Candidate candidate;
  final String path;
  late final List<String> paths;
  late final Set<String> names;

  bool isInside(String directory) => path.startsWith('$directory/');
}
