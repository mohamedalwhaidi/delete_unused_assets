import 'dart:io';
import 'dart:math' as math;

import 'package:glob/glob.dart';
import 'package:path/path.dart' as p;
import 'package:yaml/yaml.dart';

import 'dart_lexer.dart';
import 'dart_strings.dart';
import 'inventory.dart';
import 'matcher.dart';
import 'model.dart';
import 'packages.dart';
import 'project.dart';
import 'runtime_paths.dart';
import 'source_files.dart';

/// Finds out which assets of the Flutter project in [directory] are used.
///
/// This only reads files. [keep] and [ignoreDynamic] are glob patterns that
/// are added to the ones in the project's `pubspec.yaml`. With [only], just
/// the assets in those files or directories are reported.
///
/// Throws a [ToolException] if [directory] is not a Flutter project.
ScanReport scanProject(
  String directory, {
  Iterable<String> keep = const [],
  Iterable<String> ignoreDynamic = const [],
  Iterable<String> only = const [],
}) {
  final project = Project.load(directory);
  return _Scanner(
    project,
    keep: [...project.keep, ...keep.map(parseGlob)],
    ignoreDynamic: [...project.ignoreDynamic, ...ignoreDynamic.map(parseGlob)],
    only: [for (final path in only) _filter(project, path)],
  ).run();
}

/// Checks a path given by the user and makes it relative to the project.
String _filter(Project project, String path) {
  final absolute = p.normalize(p.join(project.root, path));
  if (!p.isWithin(project.root, absolute)) {
    throw ToolException('$path is not inside ${project.root}.');
  }
  if (FileSystemEntity.typeSync(absolute) == FileSystemEntityType.notFound) {
    throw ToolException('$path does not exist in ${project.root}.');
  }
  return toRelativePosix(absolute, project.root);
}

/// Documentation may name an asset, but it does not load folders.
const _documentation = {'.adoc', '.markdown', '.md', '.rst', '.txt'};

const _testDirectories = {'integration_test', 'test', 'test_driver'};

class _Scanner {
  _Scanner(
    this.project, {
    required this.keep,
    required this.ignoreDynamic,
    required this.only,
  });

  final Project project;
  final List<Glob> keep;
  final List<Glob> ignoreDynamic;
  final List<String> only;

  late final Inventory inventory = takeInventory(project);
  late final AssetMatcher matcher = AssetMatcher(inventory.candidates.values);

  final Map<Candidate, Evidence> _used = {};
  final Map<Candidate, Evidence> _possible = {};

  /// Evidence that concerns every asset.
  Evidence? _everything;

  final List<_DartFile> _dartFiles = [];
  final StringConstants _constants = StringConstants();
  final List<_GeneratedIndex> _indexes = [];

  /// Identifiers by the files they occur in.
  final Map<String, Set<String>> _identifiers = {};

  /// Variables that are edited somewhere, as in `template.replaceAll(...)`.
  final Set<String> _transformed = {};

  /// The code of each Dart file, for [_findEscape].
  final Map<String, List<List<DartToken>>> _code = {};

  final RuntimePaths _runtimePaths = RuntimePaths();

  /// Evidence that concerns every asset with one of the extensions, or every
  /// asset at all if they are null.
  final List<(Set<String>? extensions, Evidence)> _fromData = [];

  bool _isApp = false;

  /// The directories of the local packages, by name.
  final Map<String, String> _packages = {};

  /// The files that the project's library code refers to, with the first place
  /// that does.
  final Map<Uri, String> _imports = {};

  ScanReport run() {
    final sources = SourceFiles();
    project.sourceRoots.forEach(sources.addAll);
    final problems = [...inventory.problems, ...sources.problems];

    for (final path in sources.files) {
      final String? text;
      try {
        text = readText(path);
      } on FileSystemException catch (e) {
        problems.add('Could not read $path: ${e.osError ?? e.message}');
        continue;
      }
      if (text == null) continue;
      if (p.extension(path) == '.dart') {
        if (!_readDart(path, text)) {
          problems.add(
            'Could not parse ${_display(path)}: a string or comment never '
            'ends.',
          );
        }
      } else if (p.basename(path) == 'pubspec.yaml') {
        try {
          _scanPubspec(path, text);
        } on FormatException catch (e) {
          problems.add('Could not parse ${_display(path)}: ${e.message}');
        }
      } else {
        _scanText(path, text);
      }
    }
    if (_describeMissingImports() case final problem?) problems.add(problem);
    _protectLinkTargets(sources.linkTargets);
    _dartFiles.forEach(_scanDart);
    _indexes.forEach(_resolveIndex);
    _findRuntimePaths();
    final packages = PackageSearch(project, inventory.candidates.values)
      ..run(project.sourceRoots);
    packages.found.forEach(
      (candidate, evidence) => _possible.putIfAbsent(candidate, () => evidence),
    );

    final isLibrary =
        !_isApp && (project.isPublishable || project.workspaceRoot == null);
    if (isLibrary) {
      _everything ??= const Evidence(
        'this is a package without a main(), so other apps may use its assets',
      );
    }

    final assets = [
      for (final candidate in inventory.candidates.values)
        if (_isSelected(candidate.path)) _classify(candidate),
    ]..sort((a, b) => a.path.compareTo(b.path));
    return ScanReport(
      projectName: project.name,
      projectPath: project.root,
      assets: assets,
      sourceCount: sources.files.length,
      notes: [...inventory.notes, ?packages.note],
      problems: problems,
    );
  }

  /// Generated code is often not committed. Without it, there is no telling
  /// what `Assets.images.logo` refers to.
  String? _describeMissingImports() {
    final missing = <String>[];
    _imports.forEach((uri, location) {
      final String path;
      if (uri.isScheme('package')) {
        final package = _packages[uri.pathSegments.first];
        if (package == null) return;
        path = p.joinAll([package, 'lib', ...uri.pathSegments.skip(1)]);
      } else {
        path = uri.toFilePath();
      }
      if (!File(path).existsSync()) {
        missing.add('${_display(path)} (imported by $location)');
      }
    });
    if (missing.isEmpty) return null;
    final more = missing.length - 1;
    return 'The code imports files that do not exist: ${missing.first}'
        '${more > 0 ? ' and $more more' : ''}. If they are generated, generate '
        'them first, for example with: dart run build_runner build';
  }

  void _collectImports(String path, List<DartToken> tokens, _Lines lines) {
    if (!p.isWithin(p.join(project.root, 'lib'), path)) return;
    for (var i = 0; i + 1 < tokens.length; i++) {
      if (!const {'import', 'export', 'part'}.contains(tokens[i].text)) {
        continue;
      }
      if (tokens[i + 1].parts case [TextPart(:final text)]) {
        final uri = Uri.tryParse(text);
        if (uri == null || (uri.hasScheme && !uri.isScheme('package'))) {
          continue;
        }
        if (uri.isScheme('package') && uri.pathSegments.length < 2) continue;
        _imports.putIfAbsent(
          p.toUri(path).resolveUri(uri),
          () => '${_display(path)}:${lines.at(tokens[i].offset)}',
        );
      }
    }
  }

  /// Moving the target of a link would break the link.
  void _protectLinkTargets(Set<String> targets) {
    for (final target in targets) {
      // A link to a whole project is a way to reach its code.
      if (File(p.join(target, 'pubspec.yaml')).existsSync()) continue;
      if (!p.isWithin(project.root, target)) continue;
      final path = toRelativePosix(target, project.root).toLowerCase();
      for (final candidate in inventory.candidates.values) {
        final isTarget = candidate.files.any((file) {
          final own = file.path.toLowerCase();
          return own == path || p.posix.isWithin(path, own);
        });
        if (isTarget) {
          candidate.protection ??= const Evidence(
            'a symbolic link points to it',
          );
        }
      }
    }
  }

  bool _isSelected(String path) =>
      only.isEmpty ||
      only.any((filter) => path == filter || p.posix.isWithin(filter, path));

  Asset _classify(Candidate candidate) {
    AssetStatus status;
    Evidence? evidence;
    final paths = [
      candidate.path,
      for (final file in candidate.files) file.path,
    ];
    if (keep.any((glob) => paths.any(glob.matches))) {
      status = AssetStatus.kept;
      evidence = const Evidence('matches a keep pattern');
    } else if (_used[candidate] case final found?) {
      status = AssetStatus.used;
      evidence = found;
    } else if (candidate.protection ??
            _possible[candidate] ??
            _everything ??
            _dataFor(candidate)
        case final found?) {
      status = AssetStatus.uncertain;
      evidence = found;
    } else {
      status = AssetStatus.unused;
    }
    return Asset(
      path: candidate.path,
      files: candidate.files,
      status: status,
      evidence: evidence,
      pubspecEntries: candidate.pubspecEntries,
    );
  }

  Evidence? _dataFor(Candidate candidate) {
    final extension = p.posix.extension(candidate.path).toLowerCase();
    for (final (extensions, evidence) in _fromData) {
      if (extensions == null || extensions.contains(extension)) return evidence;
    }
    return null;
  }

  void _findRuntimePaths() {
    final lines = {for (final file in _dartFiles) file.display: file.lines};
    for (final path in _runtimePaths.find()) {
      _fromData.add((
        path.extensions,
        Evidence(
          'may be named by data that is read at run time, such as JSON from a '
          'server',
          file: path.file,
          line: lines[path.file]!.at(path.offset),
          source: path.source,
        ),
      ));
    }
  }

  String _display(String path) => toRelativePosix(path, project.root);

  void _record(Iterable<AssetMatch> matches, Evidence Function(AssetMatch) of) {
    for (final match in matches) {
      final target = match.strength == MatchStrength.definite
          ? _used
          : _possible;
      target.putIfAbsent(match.candidate, () => of(match));
    }
  }

  /// A file never counts as a reference to itself.
  List<AssetMatch> _withoutSelf(String path, List<AssetMatch> matches) {
    final display = _display(path);
    return [
      for (final match in matches)
        if (!match.candidate.files.any((file) => file.path == display)) match,
    ];
  }

  void _scanText(String path, String text) {
    final display = _display(path);
    final isHidden = p.posix
        .split(display)
        .any((segment) => segment.startsWith('.') && segment != '..');
    final matches = _withoutSelf(
      path,
      matcher.matchText(
        text,
        folders:
            !isHidden &&
            !_documentation.contains(p.extension(path).toLowerCase()),
      ),
    );
    if (matches.isEmpty) return;
    final lines = _Lines(text);
    _record(
      matches,
      (match) => Evidence(
        match.reason,
        file: display,
        line: lines.at(match.offset ?? 0),
        source: lines.textAt(match.offset ?? 0),
      ),
    );
  }

  /// Scans everything in a pubspec except the list of assets itself, which
  /// says what is bundled and not what is used.
  void _scanPubspec(String path, String text) {
    final display = _display(path);

    void visit(YamlNode node, List<Object?> keys) {
      switch (node) {
        case YamlMap():
          for (final MapEntry(:key, :value) in node.nodes.entries) {
            final name = (key as YamlNode).value;
            if (keys.isEmpty && name == toolName) continue;
            if (keys.length == 1 &&
                keys.single == 'flutter' &&
                name == 'assets') {
              _visitTransformers(value, visit);
              continue;
            }
            visit(value, [...keys, name]);
          }
        case YamlList():
          for (final item in node.nodes) {
            visit(item, [...keys, null]);
          }
        case YamlScalar(:final String value):
          _record(
            matcher.matchLiteral([value]),
            (match) => Evidence(
              match.strength == MatchStrength.definite
                  ? 'named in the code'
                  : match.reason,
              file: display,
              line: node.span.start.line + 1,
              source: value,
            ),
          );
        default:
          break;
      }
    }

    final yaml = loadYamlNode(text, sourceUrl: Uri.file(path));
    if (yaml case {'name': final String name}) {
      _packages.putIfAbsent(name, () => p.dirname(path));
    }
    visit(yaml, const []);
  }

  /// The arguments of an asset transformer may name other assets.
  void _visitTransformers(
    YamlNode assets,
    void Function(YamlNode, List<Object?>) visit,
  ) {
    if (assets is! YamlList) return;
    for (final entry in assets.nodes) {
      if (entry is! YamlMap) continue;
      final transformers = entry.nodes['transformers'];
      if (transformers != null) visit(transformers, const ['transformers']);
    }
  }

  /// Reads the strings and identifiers of a Dart file.
  ///
  /// Returns false if the file is not valid Dart.
  bool _readDart(String path, String text) {
    final tokens = tokenizeDart(text);
    final display = _display(path);
    final lines = _Lines(text);
    final staticOnly = ignoreDynamic.any((glob) => glob.matches(display));
    final literals = [
      for (final sequence in tokens.sequences) ...literalsIn(sequence),
    ];
    _dartFiles.add((
      display: display,
      lines: lines,
      staticOnly: staticOnly,
      isInProject: p.isWithin(project.root, path),
      literals: literals,
      index: _isGenerated(path, text)
          ? _GeneratedIndex(display, tokens.sequences)
          : null,
    ));
    _collectImports(path, tokens.sequences.first, lines);
    _constants.addFile(display, tokens, literals);
    _code[display] = tokens.sequences;
    // A test that reads the manifest does not use what is in it.
    final isTest = p.posix.split(display).any(_testDirectories.contains);
    if (!isTest) {
      _runtimePaths.addFile(
        display,
        tokens.sequences.first,
        isIgnored: staticOnly,
      );
    }
    _collectIdentifiers(
      path,
      display,
      tokens,
      lines,
      ignoreManifest: staticOnly || isTest,
    );
    return tokens.isComplete;
  }

  /// Whether [parts] is the complete path of a file that is not there.
  bool _isMissing(List<String?> parts) {
    if (parts.contains(null)) return false;
    final path = parts.join();
    final own = 'packages/${project.name}/';
    if (path.startsWith('packages/') && !path.startsWith(own)) return false;
    final relative = path.startsWith(own) ? path.substring(own.length) : path;
    try {
      return !File(p.join(project.root, relative)).existsSync();
    } on ArgumentError {
      return false;
    } on FileSystemException {
      return false;
    }
  }

  void _scanDart(_DartFile file) {
    final found = <(DartLiteral, List<AssetMatch>)>[];
    for (final literal in file.literals) {
      if (_constants.isInlined(file.display, literal)) continue;
      final parts = _constants.resolve(file.display, literal.parts);
      final matches = matcher.matchLiteral(
        parts,
        isTransformed:
            literal.isTransformed || _transformed.contains(literal.variable),
        isMissing: file.isInProject && _isMissing(parts),
        // `json['assets']` does not name a folder.
        staticOnly:
            file.staticOnly || (literal.isKey && !parts.join().contains('/')),
      );
      if (matches.isNotEmpty) found.add((literal, matches));
    }
    if (found.isEmpty) return;

    Evidence evidence(DartLiteral literal, AssetMatch match) => Evidence(
      match.reason,
      file: file.display,
      line: file.lines.at(literal.offset),
      source: literal.source,
    );

    final index = file.index;
    if (index == null) {
      for (final (literal, matches) in found) {
        _record(matches, (match) => evidence(literal, match));
      }
      return;
    }
    for (final (literal, matches) in found) {
      final member = index.memberAt(literal.offset);
      for (final match in matches) {
        if (member == null) {
          _possible.putIfAbsent(
            match.candidate,
            () => evidence(literal, match),
          );
        } else {
          index.assets.putIfAbsent(member, () => []).add((
            match.candidate,
            match.strength,
          ));
        }
      }
    }
    _indexes.add(index);
  }

  void _collectIdentifiers(
    String path,
    String display,
    DartTokens tokens,
    _Lines lines, {
    required bool ignoreManifest,
  }) {
    for (final sequence in tokens.sequences) {
      for (var i = 0; i < sequence.length; i++) {
        final token = sequence[i];
        if (!token.isIdentifier) continue;
        (_identifiers[token.text] ??= {}).add(display);
        if (i + 2 < sequence.length &&
            sequence[i + 1].isSymbol('.') &&
            sequence[i + 2].text.startsWith('replace')) {
          _transformed.add(token.text);
        }
        if (token.text == 'AssetManifest' && !ignoreManifest) {
          _everything ??= Evidence(
            'the app lists its own assets at run time',
            file: display,
            line: lines.at(token.offset),
            source: 'AssetManifest',
          );
        }
      }
    }
    if (p.isWithin(p.join(project.root, 'lib'), path) &&
        _declaresMain(tokens.sequences.first)) {
      _isApp = true;
    }
    final mentionsManifest = tokens.sequences.any(
      (sequence) => sequence.any(
        (token) =>
            token.isString &&
            token.parts.any(
              (part) => part is TextPart && part.text.contains('AssetManifest'),
            ),
      ),
    );
    if (mentionsManifest && !ignoreManifest) {
      _everything ??= Evidence(
        'the app lists its own assets at run time',
        file: display,
        source: 'AssetManifest',
      );
    }
  }

  /// Whether there is a top-level `main() {`, `main() =>` or `main() async`.
  static bool _declaresMain(List<DartToken> tokens) {
    var depth = 0;
    for (var i = 0; i < tokens.length; i++) {
      final text = tokens[i].text;
      if (const {'(', '[', '{'}.contains(text)) depth++;
      if (const {')', ']', '}'}.contains(text)) depth--;
      if (depth != 0 || text != 'main') continue;
      if (i + 1 >= tokens.length || !tokens[i + 1].isSymbol('(')) continue;
      var end = i + 1;
      var parentheses = 0;
      do {
        if (tokens[end].isSymbol('(')) parentheses++;
        if (tokens[end].isSymbol(')')) parentheses--;
        end++;
      } while (parentheses > 0 && end < tokens.length);
      if (end < tokens.length &&
          const {'{', '=', 'async'}.contains(tokens[end].text)) {
        return true;
      }
    }
    return false;
  }

  static final _generatedComment = RegExp(
    r'^\s*(?://|/?\*).*(?:generated\s+(?:code|by|file|from|with)|'
    r'(?:auto|automatically)[- ]?generated|do not (?:modify|edit))',
    caseSensitive: false,
    multiLine: true,
  );

  static bool _isGenerated(String path, String text) =>
      path.endsWith('.gen.dart') ||
      _generatedComment.hasMatch(
        text.substring(0, math.min(text.length, 1024)),
      );

  /// Generated code such as FlutterGen's lists every asset, so a path in it
  /// proves nothing. What counts is whether anyone reads the member that the
  /// path belongs to.
  void _resolveIndex(_GeneratedIndex index) {
    Evidence? readOf(String member) {
      final file = index.readInternally.contains(member)
          ? index.file
          : _identifiers[member]
                ?.where((file) => file != index.file)
                .firstOrNull;
      if (file == null) return null;
      return Evidence(
        'read through generated code',
        file: file,
        source: member,
      );
    }

    final visited = <String>{};
    void markRead(String member, Evidence evidence) {
      if (!visited.add(member)) return;
      for (final (candidate, strength)
          in index.assets[member] ?? const <(Candidate, MatchStrength)>[]) {
        (strength == MatchStrength.definite ? _used : _possible).putIfAbsent(
          candidate,
          () => evidence,
        );
      }
      for (final other in index.members[member] ?? const <String>{}) {
        if (index.members.containsKey(other)) markRead(other, evidence);
      }
    }

    for (final member in index.members.keys) {
      // `values` is also a member of every enum and map. See below.
      if (member == 'values') continue;
      if (readOf(member) case final evidence?) markRead(member, evidence);
    }

    final escape = _findEscape(index);
    if (escape == null) return;
    for (final assets in index.assets.values) {
      for (final (candidate, _) in assets) {
        _possible.putIfAbsent(candidate, () => escape);
      }
    }
  }

  /// Finds code that may read all assets of a generated class at once.
  ///
  /// `Assets.images.logo` reads one asset. Anything else, such as
  /// `Assets.images.values` or `show(Assets.images)`, may read any of them.
  Evidence? _findEscape(_GeneratedIndex index) {
    final containers = index.containers;
    for (final name in containers) {
      for (final file in _identifiers[name] ?? const <String>{}) {
        if (file == index.file) continue;
        for (final tokens in _code[file]!) {
          for (var i = 0; i < tokens.length; i++) {
            if (tokens[i].text != name || _isInDirective(tokens, i)) continue;
            var end = i + 1;
            String? member;
            while (end + 1 < tokens.length &&
                tokens[end].isSymbol('.') &&
                tokens[end + 1].isIdentifier) {
              member = tokens[end + 1].text;
              end += 2;
              if (!index.isContainerMember(member)) break;
            }
            final readsOne =
                member != null &&
                member != 'values' &&
                index.members.containsKey(member) &&
                !index.isContainerMember(member);
            if (readsOne) continue;
            return Evidence(
              'may be read as part of a generated list',
              file: file,
              source: [
                for (final token in tokens.sublist(i, end)) token.text,
              ].join(),
            );
          }
        }
      }
    }
    return null;
  }

  /// Whether the token at [index] belongs to an `import` or `export`.
  static bool _isInDirective(List<DartToken> tokens, int index) {
    for (var i = index - 1; i >= 0; i--) {
      if (const {';', '{', '}', '(', '='}.contains(tokens[i].text)) break;
      if (const {'import', 'export'}.contains(tokens[i].text)) return true;
    }
    return false;
  }
}

typedef _DartFile = ({
  String display,
  _Lines lines,
  bool staticOnly,
  bool isInProject,
  List<DartLiteral> literals,
  _GeneratedIndex? index,
});

/// A generated Dart file that lists assets, such as `assets.gen.dart`.
class _GeneratedIndex {
  _GeneratedIndex(this.file, List<List<DartToken>> sequences) {
    final tokens = sequences.first;
    var start = 0;
    for (var i = 0; i < tokens.length; i++) {
      if (!const {';', '{', '}'}.contains(tokens[i].text)) continue;
      _addStatement(tokens.sublist(start, i), tokens[i]);
      start = i + 1;
    }
    for (final token in sequences.skip(1).expand((sequence) => sequence)) {
      if (!token.isIdentifier) continue;
      final member = memberAt(token.offset);
      (member == null ? readInternally : members[member]!).add(token.text);
    }
  }

  final String file;

  /// The names of the members, with the identifiers in their value.
  final Map<String, Set<String>> members = {};

  /// Identifiers in the file that are used outside of a simple member.
  final Set<String> readInternally = {};

  /// The assets named in the value of each member.
  final Map<String, List<(Candidate, MatchStrength)>> assets = {};

  /// The members of each class.
  final Map<String, Set<String>> _classes = {};

  final List<(int start, int end, String member)> _ranges = [];

  String? _currentClass;

  /// The classes that contain assets, directly or through other classes.
  late final Set<String> containers = _findContainers();

  Set<String> _findContainers() {
    final found = <String>{};
    while (true) {
      final before = found.length;
      _classes.forEach((name, own) {
        if (own.any(
          (member) =>
              assets.containsKey(member) ||
              members[member]!.any(found.contains),
        )) {
          found.add(name);
        }
      });
      if (found.length == before) return found;
    }
  }

  /// Whether the value of [member] is itself a collection of assets.
  bool isContainerMember(String member) =>
      members[member]?.any(containers.contains) ?? false;

  /// Understands `static const logo = '...';` and `Type get logo => ...;`.
  ///
  /// Anything else is code that runs, so what it mentions counts as read.
  void _addStatement(List<DartToken> tokens, DartToken end) {
    const declarations = {'class', 'enum', 'extension', 'mixin'};
    final declaration = tokens.indexWhere(
      (token) => declarations.contains(token.text),
    );
    if (declaration >= 0) {
      final name = tokens
          .skip(declaration + 1)
          .where((token) => token.isIdentifier && token.text != 'type')
          .firstOrNull;
      if (name != null) _classes[_currentClass = name.text] = {};
      return;
    }

    final equals = tokens.indexWhere((token) => token.isSymbol('='));
    final isMember =
        end.isSymbol(';') &&
        equals > 0 &&
        equals + 1 < tokens.length &&
        tokens[equals - 1].isIdentifier &&
        !tokens[equals + 1].isSymbol('=') &&
        !tokens.take(equals).any((token) => token.isSymbol('('));
    final value = isMember ? tokens.skip(equals + 1) : tokens;
    final identifiers = {
      for (final token in value)
        if (token.isIdentifier) token.text,
    };
    if (isMember) {
      final name = tokens[equals - 1].text;
      (members[name] ??= {}).addAll(identifiers);
      _classes[_currentClass]?.add(name);
      _ranges.add((tokens.first.offset, end.offset, name));
    } else {
      readInternally.addAll(identifiers);
    }
  }

  /// The member whose value contains the source at [offset].
  String? memberAt(int offset) {
    for (final (start, end, member) in _ranges) {
      if (offset >= start && offset < end) return member;
    }
    return null;
  }
}

/// Converts offsets into lines.
class _Lines {
  _Lines(this._text);

  final String _text;

  late final List<int> _starts = [
    0,
    for (var i = 0; i < _text.length; i++)
      if (_text.codeUnitAt(i) == 0x0A) i + 1,
  ];

  int at(int offset) {
    var low = 0;
    var high = _starts.length;
    while (high - low > 1) {
      final middle = (low + high) ~/ 2;
      if (_starts[middle] <= offset) {
        low = middle;
      } else {
        high = middle;
      }
    }
    return low + 1;
  }

  String textAt(int offset) {
    final line = at(offset);
    final start = _starts[line - 1];
    final end = line < _starts.length ? _starts[line] - 1 : _text.length;
    final text = _text.substring(start, end).trim();
    return text.length > 60 ? '${text.substring(0, 59)}…' : text;
  }
}
