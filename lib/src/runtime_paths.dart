/// Finds places where an asset is loaded by a path that the code does not
/// know, such as `Image.asset(item.icon)` where `icon` was read from JSON.
///
/// There is no type information, so this follows names: from the argument of
/// a call that loads an asset, back through parameters, fields and local
/// variables, to a value that was looked up in decoded data.
library;

import 'dart_lexer.dart';

/// A call that loads an asset by a path that comes from data.
class RuntimePath {
  /// Creates a description of the call.
  const RuntimePath(this.file, this.offset, this.source, this.extensions);

  /// The file the path is passed on in.
  final String file;

  /// Where in the file that is.
  final int offset;

  /// The expression for the path.
  final String source;

  /// The sort of files the call can load. Null if it could be anything.
  final Set<String>? extensions;
}

const _images = {
  '.avif', '.bmp', '.gif', '.heic', '.jpeg', '.jpg', '.png', '.wbmp', //
  '.webp',
};
const _vectors = {'.svg', '.vec'};
const _animations = {'.json', '.lottie', '.zip'};

/// Constructors whose first argument is an asset.
const _constructors = <String, Set<String>?>{
  'AssetImage': _images,
  'ExactAssetImage': _images,
  'AssetLottie': _animations,
  'AssetSource': null,
  'SvgAssetLoader': _vectors,
  'AssetBytesLoader': _vectors,
};

/// What `X.asset(...)` loads. Null for any other X.
const _namedConstructors = <String, Set<String>?>{
  'Image': _images,
  'Lottie': _animations,
  'SvgPicture': _vectors,
};

const _bundleMethods = {
  'load',
  'loadBuffer',
  'loadString',
  'loadStructuredBinaryData',
  'loadStructuredData',
};

/// Calls that return their receiver, more or less.
const _passThrough = {'toLowerCase', 'toString', 'trim'};

/// Names for decoded data, which is also read as in `json[Keys.icon]`.
const _dataNames = {'data', 'doc', 'json', 'map', 'row'};

final _capitalized = RegExp('^_*[A-Z]');

final _getter = RegExp(r'^get(?:String|Value|Str)?$');

/// Something that loads the asset it is given: a method or constructor called
/// [callee], in the argument [label] or at [position].
typedef _Sink = ({
  String callee,
  String? label,
  int position,
  Set<String>? extensions,
});

/// Follows asset paths through the code of a project.
class RuntimePaths {
  final List<_File> _files = [];

  /// The classes with a field that is filled from data, by field. Null stands
  /// for a class that could not be identified.
  final Map<String, Set<String?>> _dataFields = {};

  /// The fields that each class declares.
  final Map<String, Set<String>> _classFields = {};

  /// The parameters of each constructor, by class.
  final Map<String, List<_Function>> _constructorsOf = {};

  /// Adds the code of a file. Calls in an [isIgnored] file are not reported.
  void addFile(String name, List<DartToken> tokens, {required bool isIgnored}) {
    final file = _File(name, tokens, isIgnored: isIgnored);
    _files.add(file);
    for (final type in file.classes) {
      (_classFields[type.name] ??= {}).addAll(type.fields);
    }
    for (final function in file.functions) {
      if (file.classAt(function.start)?.name == function.name) {
        (_constructorsOf[function.name] ??= []).add(function);
      }
    }
  }

  /// The files that each name occurs in.
  late final Map<String, List<_File>> _filesWith = () {
    final files = <String, List<_File>>{};
    for (final file in _files) {
      for (final name in file.names) {
        (files[name] ??= []).add(file);
      }
    }
    return files;
  }();

  /// Finds every call that loads an asset by a path from data.
  List<RuntimePath> find() {
    _files.forEach(_collectDataFields);
    final found = <RuntimePath>[];
    final pending = <_Sink>[];
    final known = <(String, String?, int, Set<String>?)>{};

    void add(_Sink sink) {
      final position = sink.label == null ? sink.position : -1;
      if (known.add((sink.callee, sink.label, position, sink.extensions))) {
        pending.add(sink);
      }
    }

    void inspect(
      _File file,
      int open,
      String? label,
      int position,
      Set<String>? extensions,
    ) {
      final argument = file.argument(open, label: label, position: position);
      if (argument == null) return;
      final (start, end) = argument;
      if (_isData(file, start, end, {})) {
        if (!file.isIgnored) {
          found.add(
            RuntimePath(
              file.name,
              file.tokens[start].offset,
              file.describe(start, end),
              extensions,
            ),
          );
        }
        return;
      }
      _parametersIn(file, start, end, extensions).forEach(add);
    }

    for (final file in _files) {
      for (final (open, extensions) in file.assetCalls) {
        inspect(file, open, null, 0, extensions);
      }
    }
    while (pending.isNotEmpty) {
      final sink = pending.removeLast();
      for (final file in _filesWith[sink.callee] ?? const <_File>[]) {
        for (final open in file.callsOf(sink.callee)) {
          inspect(file, open, sink.label, sink.position, sink.extensions);
        }
      }
    }
    return found;
  }

  /// The parameters of enclosing functions and classes that are passed on by
  /// the expression from [start] to [end]. Whoever calls those decides.
  Iterable<_Sink> _parametersIn(
    _File file,
    int start,
    int end,
    Set<String>? extensions,
  ) sync* {
    for (final chain in file.chains(start, end)) {
      final name = chain.names.last;
      final isOwn =
          chain.names.length == 1 ||
          (chain.names.length == 2 &&
              const {'this', 'widget'}.contains(chain.names.first));
      if (!isOwn) continue;
      if (chain.names.length == 1) {
        final function = file.functionWith(name, chain.index);
        if (function != null) {
          if (function.name.isEmpty) continue;
          yield _sinkFor(function, name, extensions);
          continue;
        }
      }
      final owner = file.ownerAt(chain.index);
      if (owner == null) continue;
      for (final constructor in _constructorsOf[owner] ?? const <_Function>[]) {
        // `_path = path` in the initializers renames a field.
        final parameter = constructor.parameters.containsKey(name)
            ? name
            : constructor.initializers[name];
        if (constructor.parameters.containsKey(parameter)) {
          yield _sinkFor(constructor, parameter!, extensions);
        }
      }
    }
  }

  static _Sink _sinkFor(
    _Function function,
    String parameter,
    Set<String>? extensions,
  ) {
    final position = function.parameters[parameter];
    return (
      callee: function.name,
      label: position == null ? parameter : null,
      position: position ?? 0,
      extensions: extensions,
    );
  }

  void _collectDataFields(_File file) {
    void addLookup(int index) {
      if (file.targetOf(index, _constructorsOf) case (
        final String? owner,
        final String field,
      )) {
        (_dataFields[field] ??= {}).add(owner);
      }
    }

    if (file.lookups.isEmpty) return;
    file.lookups.forEach(addLookup);
    // `final icon = json['icon']; return Item(icon: icon);`
    for (var i = 0; i < file.tokens.length; i++) {
      final token = file.tokens[i];
      if (!token.isIdentifier || file.isMember(i) || file.isLabel(i)) continue;
      final next = file.at(i + 1);
      if (next == null || !const {',', ')', '?', '!'}.contains(next.text)) {
        continue;
      }
      if (file.localValues(token.text, i).any((v) => file.hasLookup(v))) {
        addLookup(i);
      }
    }
  }

  bool _isData(_File file, int start, int end, Set<(String, int)> visited) {
    // `'assets/' + icon` is a pattern, which is matched elsewhere.
    for (final i in file.topLevel(start, end)) {
      if (file.tokens[i].isSymbol('+')) return false;
    }
    if (file.tokens[start].text == 'await') return true;
    for (final chain in file.chains(start, end)) {
      if (chain.isLookup) return true;
      final name = chain.names.last;
      if (chain.names.length == 1) {
        if (file.functionWith(name, chain.index) != null) {
          // A parameter. Its callers are inspected one by one.
          if (file.functionWith(name, chain.index)!.name.isNotEmpty) continue;
        }
        if (!visited.add((name, chain.index))) continue;
        final values = file.localValues(name, chain.index);
        if (values.any((v) => _isData(file, v.$1, v.$2, visited))) return true;
        if (values.isNotEmpty) continue;
        final list = file.listOf(name, chain.index);
        if (list != null && _isData(file, list.$1, list.$2, visited)) {
          return true;
        }
        if (file.isBoundByPattern(name, chain.index)) return true;
        final owner = file.ownerAt(chain.index);
        if (owner != null && (_dataFields[name]?.contains(owner) ?? false)) {
          return true;
        }
        continue;
      }
      final receiver = chain.names[chain.names.length - 2];
      if (const {'this', 'widget'}.contains(receiver)) {
        final owner = file.ownerAt(chain.index);
        // Data that is passed to a constructor is found at the call.
        if (owner != null &&
            (_dataFields[name]?.contains(owner) ?? false) &&
            !(_constructorsOf[owner]?.any(
                  (c) =>
                      c.parameters.containsKey(name) &&
                      file.callsOf(owner).isNotEmpty,
                ) ??
                false)) {
          return true;
        }
        continue;
      }
      if (name == 'data' && receiver.toLowerCase().contains('snap')) {
        return true;
      }
      if (_isDataField(file, receiver, name)) return true;
    }
    return false;
  }

  /// Whether `receiver.field` may have been read from data.
  bool _isDataField(_File file, String receiver, String field) {
    final owners = _dataFields[field];
    if (owners == null) return false;
    // `Assets.icon` is a constant, unless it was filled from data.
    if (_capitalized.hasMatch(receiver)) return owners.contains(receiver);
    final types = {
      for (final type in file.typesOf(receiver))
        if (_classFields[type]?.contains(field) ?? false) type,
    };
    return types.isEmpty || types.any(owners.contains);
  }
}

/// A chain of names, such as `widget.item.icon`.
class _Chain {
  const _Chain(this.names, this.index, {required this.isLookup});

  final List<String> names;

  /// The position of the first name.
  final int index;

  /// Whether the chain ends in `['key']` or `.getString('key')`.
  final bool isLookup;
}

class _Class {
  _Class(this.name, this.start, this.end, this.stateOf);

  final String name;
  final int start;
  final int end;

  /// The widget, if this is a `State<Widget>`.
  final String? stateOf;
  final Set<String> fields = {};
}

class _Function {
  _Function(this.name, this.nameIndex, this.start, this.end);

  /// Empty for a closure.
  final String name;
  final int nameIndex;
  final int start;
  final int end;

  /// The position of each parameter, or null if it is passed by name.
  final Map<String, int?> parameters = {};

  /// The function around this one.
  _Function? parent;

  /// `{'_path': 'path'}` for `: _path = path`.
  final Map<String, String> initializers = {};
}

/// The structure of a file, as far as it can be told from its tokens.
class _File {
  _File(this.name, this.tokens, {required this.isIgnored}) {
    _matchBrackets();
    _findClasses();
    _findFunctions();
    _findLookups();
  }

  final String name;
  final List<DartToken> tokens;
  final bool isIgnored;

  final List<_Class> classes = [];
  final List<_Function> functions = [];

  /// Where values are looked up in data: the position of the key.
  final Set<int> lookups = {};

  /// The other end of each bracket.
  final Map<int, int> _pairs = {};

  /// The opening bracket around each token, or -1.
  late final List<int> _parents = List.filled(tokens.length, -1);

  late final Map<String, List<int>> _positions = () {
    final positions = <String, List<int>>{};
    for (var i = 0; i < tokens.length; i++) {
      if (tokens[i].isIdentifier) (positions[tokens[i].text] ??= []).add(i);
    }
    return positions;
  }();

  /// Every identifier in the file.
  Iterable<String> get names => _positions.keys;

  DartToken? at(int index) =>
      index >= 0 && index < tokens.length ? tokens[index] : null;

  bool _is(int index, String symbol) => at(index)?.isSymbol(symbol) ?? false;

  /// Whether the token at [index] follows a dot.
  bool isMember(int index) => _is(index - 1, '.');

  /// Whether the token at [index] names an argument or a map key.
  bool isLabel(int index) =>
      _is(index + 1, ':') && (_is(index - 1, '(') || _is(index - 1, ','));

  void _matchBrackets() {
    final open = <int>[];
    for (var i = 0; i < tokens.length; i++) {
      final text = tokens[i].text;
      if (const {')', ']', '}'}.contains(text) && open.isNotEmpty) {
        final start = open.removeLast();
        _pairs[start] = i;
        _pairs[i] = start;
      }
      _parents[i] = open.isEmpty ? -1 : open.last;
      if (const {'(', '[', '{'}.contains(text)) open.add(i);
    }
  }

  void _findClasses() {
    for (var i = 0; i + 1 < tokens.length; i++) {
      if (!const {'class', 'enum', 'mixin'}.contains(tokens[i].text)) continue;
      if (!tokens[i + 1].isIdentifier || tokens[i + 1].text == 'class') {
        continue;
      }
      var open = i + 2;
      while (open < tokens.length &&
          !const {'{', ';'}.contains(at(open)!.text)) {
        open++;
      }
      final end = _pairs[open];
      if (end == null || !_is(open, '{')) continue;
      String? stateOf;
      for (var j = i + 2; j + 2 < open; j++) {
        if (tokens[j].isIdentifier &&
            tokens[j].text.endsWith('State') &&
            tokens[j + 1].isSymbol('<') &&
            tokens[j + 2].isIdentifier) {
          stateOf = tokens[j + 2].text;
          break;
        }
      }
      final type = _Class(tokens[i + 1].text, open, end, stateOf);
      for (var j = open + 1; j < end; j++) {
        if (_parents[j] == open &&
            tokens[j].isIdentifier &&
            (_is(j + 1, ';') || _is(j + 1, '=') || _is(j + 1, ','))) {
          type.fields.add(tokens[j].text);
        }
        // Freezed classes only have constructor parameters.
        if (tokens[j].text == 'factory') {
          var open = j + 1;
          while (open < end && !_is(open, '(')) {
            open++;
          }
          final close = _pairs[open] ?? open;
          for (var k = open + 1; k < close; k++) {
            if (tokens[k].isIdentifier && (_is(k + 1, ',') || k + 1 == close)) {
              type.fields.add(tokens[k].text);
            }
          }
        }
      }
      classes.add(type);
    }
  }

  void _findFunctions() {
    const keywords = {'assert', 'catch', 'for', 'if', 'switch', 'while'};
    for (var open = 0; open < tokens.length; open++) {
      if (!_is(open, '(')) continue;
      final close = _pairs[open];
      if (close == null) continue;
      var name = open - 1;
      // `T load<T>(...)`
      if (_is(name, '>')) {
        while (name > 0 && !_is(name, '<')) {
          name--;
        }
        name--;
      }
      final before = at(name);
      if (before != null && keywords.contains(before.text)) continue;
      final isNamed = before?.isIdentifier ?? false;

      var body = close + 1;
      while (const {'async', 'sync', '*'}.contains(at(body)?.text)) {
        body++;
      }
      final start = body;
      final int end;
      // The initializers of a constructor.
      final type = classAt(open);
      var constructor = isNamed ? tokens[name].text : '';
      if (type != null &&
          _is(name - 1, '.') &&
          at(name - 2)?.text == type.name) {
        constructor = type.name;
      }
      final isConstructor =
          type != null &&
          constructor == type.name &&
          _parents[open] == type.start;
      if (isConstructor) {
        while (body < tokens.length &&
            !const {'{', ';'}.contains(tokens[body].text)) {
          body = (_pairs[body] ?? body) > body ? _pairs[body]! + 1 : body + 1;
        }
        end = _is(body, '{') ? _pairs[body] ?? body : body;
      } else if (_is(body, '{')) {
        end = _pairs[body] ?? body;
      } else if (_is(body, '=') && _is(body + 1, '>')) {
        end = _endOfExpression(body + 2);
      } else {
        continue;
      }
      if (isNamed && !isConstructor && _is(name - 1, '.')) continue;

      final function = _Function(constructor, name, open, end);
      _readParameters(function, open, close);
      if (isConstructor) {
        for (var i = start; i < end; i++) {
          if (_is(i + 1, '=') &&
              tokens[i].isIdentifier &&
              (at(i + 2)?.isIdentifier ?? false)) {
            function.initializers[tokens[i].text] = tokens[i + 2].text;
          }
        }
      }
      functions.add(function);
    }
  }

  void _readParameters(_Function function, int open, int close) {
    var position = 0;
    int? last;
    void finish({required bool isNamed}) {
      if (last == null) return;
      function.parameters[tokens[last!].text] = isNamed ? null : position;
      position++;
      last = null;
    }

    void read(int from, int to, {required bool isNamed}) {
      var hasValue = false;
      for (var i = from; i < to; i++) {
        if (_is(i, ',')) {
          finish(isNamed: isNamed);
          hasValue = false;
        } else if (_is(i, '=')) {
          hasValue = true;
        } else if (!hasValue && tokens[i].isIdentifier) {
          last = i;
        } else if (const {'(', '[', '{'}.contains(tokens[i].text)) {
          final end = _pairs[i] ?? i;
          if (i > from && !_is(i - 1, ',')) {
            // A function type or a default value.
          } else if (!_is(i, '(')) {
            read(i + 1, end, isNamed: _is(i, '{'));
          }
          i = end;
        }
      }
      finish(isNamed: isNamed);
    }

    read(open + 1, close, isNamed: false);
  }

  void _findLookups() {
    for (var i = 1; i + 1 < tokens.length; i++) {
      if (_isLookupKey(i)) lookups.add(i);
    }
  }

  bool _isLookupKey(int i) {
    final before = at(i - 2);
    if (_is(i - 1, '[') && before != null) {
      final isIndex =
          (before.isIdentifier &&
              !const {'return', 'in', 'case'}.contains(before.text)) ||
          const {')', ']', '?', '!'}.contains(before.text);
      if (!isIndex) return false;
      if (tokens[i].isString) return _is(i + 1, ']') && !_isKnownMap(i - 2, i);
      return tokens[i].isIdentifier && _dataNames.contains(before.text);
    }
    if (_is(i - 1, '(') && tokens[i].isString && before != null) {
      if (before.text == r'$checkedConvert') return true;
      // `get<String>('icon')`
      var name = i - 2;
      if (_is(name, '>')) {
        while (name > 0 && !_is(name, '<')) {
          name--;
        }
        name--;
      }
      return _is(i + 1, ')') &&
          isMember(name) &&
          _getter.hasMatch(tokens[name].text);
    }
    return false;
  }

  /// Whether the map that ends at [end] is written out in this file, so that
  /// its values are known.
  bool _isKnownMap(int end, int key) {
    var start = end;
    while (start > 0) {
      if (const {')', ']'}.contains(tokens[start].text)) {
        start = (_pairs[start] ?? start) - 1;
      } else if (const {'?', '!', '.'}.contains(tokens[start].text) ||
          isMember(start)) {
        start--;
      } else {
        break;
      }
    }
    for (final i in _positions[at(start)?.text] ?? const <int>[]) {
      if (!_is(i + 1, '=') || _is(i + 2, '=') || _is(i + 2, '>')) continue;
      var value = i + 2;
      if (at(value)?.text == 'const') value++;
      if (_is(value, '<')) {
        while (value < tokens.length && !_is(value, '{') && !_is(value, '[')) {
          if (_is(value, ';')) break;
          value++;
        }
      }
      if (_is(value, '{') || _is(value, '[')) return true;
    }
    return _knownKeys.contains(_textOf(tokens[key]));
  }

  /// The keys in maps like `{'icon': 'assets/home.png'}`.
  late final Set<String> _knownKeys = {
    for (var i = 0; i + 2 < tokens.length; i++)
      if (tokens[i].isString &&
          tokens[i + 1].isSymbol(':') &&
          tokens[i + 2].isString &&
          _textOf(tokens[i + 2]).contains('/'))
        _textOf(tokens[i]),
  };

  static String _textOf(DartToken token) => [
    for (final part in token.parts)
      if (part is TextPart) part.text,
  ].join();

  /// The class around each token.
  late final List<_Class?> _classAt = () {
    final around = List<_Class?>.filled(tokens.length, null);
    for (final type in classes) {
      around.fillRange(type.start + 1, type.end, type);
    }
    return around;
  }();

  /// The innermost function around each token.
  late final List<_Function?> _functionAt = () {
    final around = List<_Function?>.filled(tokens.length, null);
    var next = 0;
    _Function? current;
    // The functions are in the order of their start.
    for (var i = 0; i < tokens.length; i++) {
      while (current != null && i >= current.end) {
        current = current.parent;
      }
      around[i] = current;
      if (next < functions.length && functions[next].start == i) {
        current = functions[next++]..parent = current;
      }
    }
    return around;
  }();

  late final Set<int> _declarations = {
    for (final function in functions) function.nameIndex,
  };

  _Class? classAt(int index) => _classAt[index];

  /// The functions around [index], from the inside out.
  Iterable<_Function> _functionsAround(int index) sync* {
    for (var f = _functionAt[index]; f != null; f = f.parent) {
      yield f;
    }
  }

  /// The class whose fields are in scope, which for a state is its widget.
  String? ownerAt(int index) {
    final type = classAt(index);
    return type?.stateOf ?? type?.name;
  }

  /// The innermost function around [index] with a parameter called [name].
  _Function? functionWith(String name, int index) => _functionsAround(
    index,
  ).where((function) => function.parameters.containsKey(name)).firstOrNull;

  /// The opening parentheses of the calls that load assets.
  Iterable<(int, Set<String>?)> get assetCalls sync* {
    for (var i = 0; i + 1 < tokens.length; i++) {
      if (!tokens[i].isIdentifier || !_is(i + 1, '(')) continue;
      if (_isDeclaration(i)) continue;
      final text = tokens[i].text;
      if (_constructors.containsKey(text)) {
        yield (i + 1, _constructors[text]);
      } else if (!isMember(i)) {
        continue;
      } else if (text == 'asset') {
        yield (i + 1, _namedConstructors[at(i - 2)?.text]);
      } else if (text == 'setAsset') {
        yield (i + 1, null);
      } else if (_bundleMethods.contains(text) && _isBundle(i - 2)) {
        yield (i + 1, null);
      }
    }
  }

  bool _isBundle(int end) {
    if (at(end)?.text.toLowerCase().endsWith('bundle') ?? false) return true;
    // `DefaultAssetBundle.of(context).loadString(path)`
    final open = _pairs[end];
    return open != null && at(open - 3)?.text == 'DefaultAssetBundle';
  }

  bool _isDeclaration(int index) => _declarations.contains(index);

  /// The opening parentheses of the calls of [callee] or `callee.named`.
  Iterable<int> callsOf(String callee) sync* {
    for (final i in _positions[callee] ?? const <int>[]) {
      if (_isDeclaration(i)) continue;
      if (_is(i + 1, '(')) yield i + 1;
      if (_is(i + 1, '.') && _is(i + 3, '(') && !_isDeclaration(i + 2)) {
        yield i + 3;
      }
    }
  }

  /// The range of an argument of the call that opens at [open].
  (int, int)? argument(int open, {String? label, required int position}) {
    final close = _pairs[open];
    if (close == null) return null;
    var start = open + 1;
    var index = 0;
    for (var i = start; i <= close; i++) {
      if (i < close && !(_is(i, ',') && _parents[i] == open)) continue;
      if (start < i) {
        final isNamed = tokens[start].isIdentifier && _is(start + 1, ':');
        if (isNamed) {
          if (label == tokens[start].text && start + 2 < i) {
            return (start + 2, i);
          }
        } else {
          if (label == null && index == position) return (start, i);
          index++;
        }
      }
      start = i + 1;
    }
    return null;
  }

  /// The positions from [start] to [end] that are not inside of brackets.
  Iterable<int> topLevel(int start, int end) sync* {
    for (var i = start; i < end; i++) {
      yield i;
      final pair = _pairs[i];
      if (pair != null && pair > i) i = pair;
    }
  }

  /// The values that the expression from [start] to [end] may return.
  ///
  /// Conditions and the arguments of calls are left out: `iconFor(item.type)`
  /// does not return the type.
  Iterable<_Chain> chains(int start, int end) sync* {
    var i = start;
    // `a ? b : c`
    for (final j in topLevel(start, end)) {
      if (_is(j, '?') &&
          !_is(j + 1, '?') &&
          !_is(j - 1, '?') &&
          !_is(j + 1, '.')) {
        if (topLevel(j, end).any((k) => _is(k, ':'))) i = j + 1;
        break;
      }
    }
    while (i < end) {
      if (_is(i, '(') || _is(i, '{')) {
        final close = _pairs[i] ?? end;
        yield* chains(i + 1, close);
        i = close + 1;
        // `(json['icon'] as String).trim()`
        while (i < end && (_is(i, '.') || (at(i)?.isIdentifier ?? false))) {
          i++;
        }
        continue;
      }
      if (!tokens[i].isIdentifier) {
        i++;
        continue;
      }
      if (tokens[i].text == 'as') {
        i += 2;
        continue;
      }
      final first = i;
      final names = <String>[];
      var isLookup = false;
      var isCall = false;
      while (i < end) {
        if (tokens[i].isIdentifier && (names.isEmpty || isMember(i))) {
          names.add(tokens[i].text);
          i++;
        } else if (_is(i, '.') || _is(i, '!')) {
          i++;
        } else if (_is(i, '?') && (_is(i + 1, '.') || _is(i + 1, '['))) {
          i++;
        } else if (_is(i, '[')) {
          isLookup = lookups.contains(i + 1);
          i = (_pairs[i] ?? i) + 1;
        } else if (_is(i, '<') && _isTypeArgument(i)) {
          while (!_is(i, '>')) {
            i++;
          }
          i++;
        } else if (_is(i, '(')) {
          if (lookups.contains(i + 1)) {
            isLookup = true;
          } else if (names.length > 1 && _passThrough.contains(names.last)) {
            names.removeLast();
          } else {
            isCall = true;
          }
          i = (_pairs[i] ?? i) + 1;
        } else {
          break;
        }
      }
      final isPattern = _is(i, '=') && _is(i + 1, '>');
      if (names.isEmpty || isPattern) continue;
      if (isLookup || !isCall) {
        yield _Chain(names, first, isLookup: isLookup);
      }
    }
  }

  bool _isTypeArgument(int index) {
    for (var i = index + 1; i < tokens.length; i++) {
      if (_is(i, '>')) return _is(i + 1, '(');
      if (!tokens[i].isIdentifier && !_is(i, ',') && !_is(i, '?')) return false;
    }
    return false;
  }

  int _endOfExpression(int start) {
    for (var i = start; i < tokens.length; i++) {
      if (const {',', ';', ')', ']', '}'}.contains(tokens[i].text)) return i;
      final pair = _pairs[i];
      if (pair != null && pair > i) i = pair;
    }
    return tokens.length;
  }

  /// What is assigned to the variable [name] in the function around [index].
  List<(int, int)> localValues(String name, int index) {
    final around = _functionsAround(index).toList();
    final values = <(int, int)>[];
    for (final i in _positions[name] ?? const <int>[]) {
      // `for (final icon in item.icons)`
      final list = _parents[i];
      final listEnd = _pairs[list] ?? tokens.length;
      if (at(i + 1)?.text == 'in' && _is(list, '(') && i + 2 < listEnd) {
        if (around.any((f) => i > f.start && i < f.end)) {
          values.add((i + 2, listEnd));
        }
        continue;
      }
      if (isMember(i) || !_is(i + 1, '=')) continue;
      if (_is(i + 2, '=') || _is(i + 2, '>')) continue;
      if (!around.any((f) => i > f.start && i < f.end)) {
        // A field of the same class is as good.
        final type = classAt(index);
        if (type == null || _parents[i] != type.start) continue;
      }
      values.add((i + 2, _endOfExpression(i + 2)));
    }
    return values;
  }

  /// `item.icons` if [name] is the parameter of `item.icons.map((name) ...)`.
  (int, int)? listOf(String name, int index) {
    final closure = functionWith(name, index);
    if (closure == null || closure.name.isNotEmpty) return null;
    final call = closure.start - 1;
    if (!_is(call, '(') || !isMember(call - 1)) return null;
    final end = call - 2;
    var start = end;
    while (start > 0) {
      final previous = at(start - 1)!;
      if (const {')', ']'}.contains(previous.text)) {
        start = _pairs[start - 1] ?? start - 1;
      } else if (previous.isIdentifier && (start == end || _is(start, '.')) ||
          const {'.', '?', '!'}.contains(previous.text) ||
          previous.isIdentifier && const {'[', '('}.contains(at(start)?.text)) {
        start--;
      } else {
        break;
      }
    }
    return start < end ? (start, end) : null;
  }

  /// Whether the expression in [range] is looked up in data.
  bool hasLookup((int, int) range) =>
      chains(range.$1, range.$2).any((chain) => chain.isLookup);

  /// Whether [name] is set by a pattern such as `{'icon': String icon}`.
  bool isBoundByPattern(String name, int index) {
    for (final i in _positions[name] ?? const <int>[]) {
      if (i == index || !(_is(i + 1, ',') || _is(i + 1, '}'))) continue;
      var type = i - 1;
      if (_is(type, '?')) type--;
      if (at(type)?.isIdentifier ?? false) {
        if (const {'final', 'var'}.contains(at(type - 1)?.text)) type--;
        if (_is(type - 1, ':') && (at(type - 2)?.isString ?? false)) {
          return true;
        }
      }
    }
    return false;
  }

  /// The types that the variable [name] may have: the capitalized names in its
  /// declarations.
  Set<String> typesOf(String name, [Set<String> visited = const {}]) {
    final types = <String>{};
    void add(DartToken token) {
      if (token.isIdentifier && _capitalized.hasMatch(token.text)) {
        types.add(token.text);
      }
    }

    for (final i in _positions[name] ?? const <int>[]) {
      if (isMember(i)) continue;
      // `List<Item> items`
      for (var j = i - 1; j >= 0; j--) {
        final isType =
            tokens[j].isIdentifier ||
            const {'<', '>', '?'}.contains(at(j)!.text);
        if (!isType || tokens[j].text == 'return') break;
        add(tokens[j]);
      }
      // `items = [Item(...)]`
      if (_is(i + 1, '=') && !_is(i + 2, '=')) {
        final end = _endOfExpression(i + 2);
        for (var j = i + 2; j < end; j++) {
          add(tokens[j]);
        }
      }
      // `for (final item in items)`
      if (at(i + 1)?.text == 'in' && (at(i + 2)?.isIdentifier ?? false)) {
        final list = tokens[i + 2].text;
        if (list != name && !visited.contains(list)) {
          types.addAll(typesOf(list, {...visited, name}));
        }
      }
    }
    return types;
  }

  /// The field that the value at [index] ends up in, and its class: `icon` of
  /// `Item` in `Item(icon: json['icon'] as String)`.
  (String?, String)? targetOf(
    int index,
    Map<String, List<_Function>> constructors,
  ) {
    var i = index;
    while (i > 0) {
      final open = _parents[i];
      // The start of the argument or statement.
      var start = i;
      while (start - 1 > open &&
          !const {',', ';', '}'}.contains(tokens[start - 1].text)) {
        final pair = _pairs[start - 1];
        start = pair != null && pair < start - 1 ? pair : start - 1;
      }
      for (var j = start; j < i; j++) {
        if (_parents[j] == open &&
            tokens[j].isIdentifier &&
            _is(j + 1, '=') &&
            !_is(j + 2, '=') &&
            !_is(j + 2, '>')) {
          final owner = classAt(j)?.name;
          return (owner, tokens[j].text);
        }
      }
      if (open < 0) return null;
      if (_is(open, '(')) {
        final callee = _calleeOf(open);
        final isType =
            callee != null && RegExp(r'^_*\$?_*[A-Z]').hasMatch(callee);
        if (tokens[start].isIdentifier && _is(start + 1, ':')) {
          return (isType ? callee : null, tokens[start].text);
        }
        if (isType) {
          for (final constructor
              in constructors[callee] ?? const <_Function>[]) {
            for (final MapEntry(:key, :value)
                in constructor.parameters.entries) {
              if (value != null &&
                  argument(open, position: value)?.$1 == start) {
                return (callee, key);
              }
            }
          }
          return null;
        }
      } else if (_is(open, '{')) {
        return null;
      }
      i = open;
    }
    return null;
  }

  /// `Item` in `Item(` and `Item.named(`.
  String? _calleeOf(int open) {
    final name = at(open - 1);
    if (name == null || !name.isIdentifier) return null;
    if (isMember(open - 1)) {
      final type = at(open - 3);
      if (type != null && _capitalized.hasMatch(type.text)) {
        return type.text;
      }
    }
    return name.text;
  }

  /// The source from [start] to [end], shortened.
  String describe(int start, int end) {
    final out = StringBuffer();
    for (var i = start; i < end; i++) {
      final token = tokens[i];
      final isWord = token.isIdentifier || token.isString;
      if (i > start && isWord && (tokens[i - 1].isIdentifier)) out.write(' ');
      out.write(token.isString ? "'${_textOf(token)}'" : token.text);
      if (token.isSymbol(',')) out.write(' ');
    }
    final text = '$out';
    return text.length > 60 ? '${text.substring(0, 59)}…' : text;
  }
}
