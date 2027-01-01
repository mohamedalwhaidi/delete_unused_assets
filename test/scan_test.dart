import 'dart:io';

import 'package:delete_un_used_assets/delete_un_used_assets.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

import 'fixture.dart';

/// Expects the status of `assets/target.png` in an app with the given [code].
///
/// There is always an asset that is certainly unused next to it, unless
/// [control] says otherwise, to prove that the code protects the target only.
void expectTarget(
  AssetStatus status,
  String code, {
  String target = 'assets/target.png',
  AssetStatus control = AssetStatus.unused,
  Map<String, String> files = const {},
  List<String> entries = const ['assets/', 'other/'],
}) {
  final root = createApp(
    assets: [target, 'other/control.webp'],
    entries: entries,
    code: code,
    files: files,
  );
  final report = scanProject(root);
  expect(report.problems, isEmpty);
  expect(statusesOf(report), {target: status, 'other/control.webp': control});
}

void main() {
  const used = AssetStatus.used;
  const unused = AssetStatus.unused;
  const uncertain = AssetStatus.uncertain;

  group('an asset is unused if', () {
    test('nothing mentions it', () => expectTarget(unused, ''));

    test('only a comment in Dart mentions it', () {
      expectTarget(unused, '''
// Image.asset('assets/target.png')
/// assets/target.png
/* 'assets/target.png' */
''');
    });

    test('only a longer name ends with its name', () {
      expectTarget(unused, "var a = 'my_target.png';");
    });

    test('only pubspec.yaml lists it', () {
      expectTarget(
        unused,
        '',
        entries: ['assets/target.png', 'other/control.webp'],
      );
    });

    test('only strings without a path are built at run time', () {
      expectTarget(unused, r'''
var a = '$b'; var c = '$b/$d'; var e = '$b, $d'; var f = '$b-$d';
var g = '$count items'; var h = '/users/$id'; var i = '€$price';
''');
    });

    test('only a route looks like its folder', () {
      for (final code in ["go('/images');", r"go('/images/$id');"]) {
        expectTarget(
          unused,
          code,
          target: 'assets/images/a.png',
          entries: ['assets/images/', 'other/'],
        );
      }
    });

    test('only a bundle contains a folder like its own', () {
      expectTarget(
        unused,
        '',
        files: {'ios/icon.sh': r'cp "$root/App.icon/Assets/"* out'},
      );
    });

    test('only a URL ends like it', () {
      expectTarget(unused, r"var a = 'https://example.com/$id.png';");
    });

    test('only a JSON key is called like its folder', () {
      expectTarget(unused, "var a = json['assets']; var b = {'assets': 1};");
    });
  });

  group('an asset is used if', () {
    final literals = {
      'a plain string': "'assets/target.png'",
      'double quotes': '"assets/target.png"',
      'a raw string': "r'assets/target.png'",
      'a multi-line string': "'''assets/target.png'''",
      'an escaped string': r"'assets\u002Ftarget.png'",
      'adjacent strings': "'assets/' 'target.png'",
      'joined strings': "'assets/' + 'target' + '.png'",
      'an interpolated folder': r"'$folder/target.png'",
      'just its name': "'target.png'",
      'different case': "'assets/Target.PNG'",
      'a package path': "'packages/app/assets/target.png'",
      'nested interpolation': r"'${dark ? 'assets/target.png' : b}'",
      'a URI': "'asset:///assets/target.png'",
      'a longer text': "'<img src=\"assets/target.png\"/>'",
      'a path join': "join('assets', 'target.png')",
    };
    literals.forEach((name, literal) {
      test('$name names it', () => expectTarget(used, 'var a = $literal;'));
    });

    test('a map key names it', () {
      expectTarget(
        used,
        "const a = {'target.png': 1}; for (final b in a.keys) {}",
      );
    });

    test('the name contains a space', () {
      expectTarget(
        used,
        "var a = 'assets/my target.png';",
        target: 'assets/my target.png',
      );
      expectTarget(
        used,
        "var a = 'assets/my%20target.png';",
        target: 'assets/my target.png',
        entries: ['assets/my%20target.png', 'other/'],
      );
    });

    test('the name is not ASCII', () {
      expectTarget(
        used,
        "var a = 'assets/صورة.png';",
        target: 'assets/صورة.png',
      );
    });

    test('the name has no extension', () {
      expectTarget(used, "var a = 'assets/model';", target: 'assets/model');
    });

    for (final file in [
      'test/a_test.dart',
      'integration_test/a_test.dart',
      'example/lib/main.dart',
      'tool/build.dart',
    ]) {
      test('only $file names it', () {
        expectTarget(used, '', files: {file: "var a = 'assets/target.png';"});
      });
    }

    for (final MapEntry(key: file, value: content) in {
      'assets/data.json': '{"image": "assets/target.png"}',
      'web/index.html': '<img src="assets/target.png">',
      'android/app/src/main/kotlin/Main.kt': 'load("assets/target.png")',
      'ios/Runner/AppDelegate.swift': 'load("assets/target.png")',
      'flutter_launcher_icons.yaml': 'image_path: assets/target.png',
      'flutter_native_splash-dev.yaml': 'image: assets/target.png',
      'README.md': '![Screenshot](assets/target.png)',
      'lib/build/target.dart': "var a = 'assets/target.png';",
    }.entries) {
      test('$file names it', () {
        final root = createApp(
          assets: ['assets/target.png', 'other/control.webp'],
          entries: ['assets/target.png', 'other/'],
          files: {file: content},
        );
        final report = scanProject(root);
        expect(pathsOf(report, used), ['assets/target.png']);
        expect(pathsOf(report, unused), ['other/control.webp']);
      });
    }

    test('another section of pubspec.yaml names it', () {
      final root = createApp(
        assets: ['assets/icon.png', 'assets/splash.png', 'assets/a.frag'],
        extra: '''
flutter_launcher_icons:
  image_path: assets/icon.png
flutter_native_splash:
  image: assets/splash.png
''',
      );
      final report = scanProject(root);
      expect(pathsOf(report, used), ['assets/icon.png', 'assets/splash.png']);
    });

    test('pubspec.yaml lists it as a font, shader or license', () {
      final root = createFiles({
        'pubspec.yaml': '''
name: app
flutter:
  assets:
    - assets/
  shaders:
    - assets/a.frag
  licenses:
    - assets/license.txt
  fonts:
    - family: Demo
      fonts:
        - asset: assets/demo.ttf
''',
        'lib/main.dart': 'void main() {}',
        'assets/a.frag': '',
        'assets/demo.ttf': '',
        'assets/license.txt': '',
      });
      expect(pathsOf(scanProject(root), used), hasLength(3));
    });
  });

  group('an asset is uncertain if', () {
    final code = {
      'its name is interpolated': r"'assets/$name.png'",
      'its name is concatenated': "'assets/' + name + '.png'",
      'part of its name is interpolated': r"'assets/tar$rest.png'",
      'only its extension is known': r"'$path.png'",
      'its extension is unknown': r"'assets/target.$extension'",
      'its extension is added elsewhere': "'assets/target'",
      'its extension is added to an interpolated path': r"'$folder/target'",
      'its folder is named': "'assets'",
      'its folder is named with a slash': "'assets/'",
      'its path starts with a string': "'assets/ta'",
      'its path is appended to': "'assets/' + name",
      'a string is appended to its path': "folder + '/target'",
      'its path is a template': "'assets/{name}.png'",
      'its path is a format': "'assets/%s.png'",
      'its path is edited': "'assets/XX.png'.replaceAll('XX', name)",
      'its package is interpolated': r"'packages/$package/assets/$name.png'",
      'a method builds its name': "'assets/' + names[i].of(a, b) + '.png'",
      'a file in its folder does not exist': "'assets/icon_XX.png'",
      'a file of that name is used elsewhere': "'themes/dark/target.png'",
    };
    code.forEach((name, literal) {
      test(name, () => expectTarget(uncertain, 'var a = $literal;'));
    });

    test('a template is completed somewhere else', () {
      expectTarget(
        uncertain,
        "var t = 'assets/logo_light.png'; f(t.replaceAll('light', 'dark'));",
        files: {'assets/logo_light.png': ''},
        target: 'assets/logo_dark.png',
        entries: ['assets/logo_dark.png', 'other/'],
      );
    });

    test('the start of its path is built from constants', () {
      expectTarget(
        uncertain,
        r"""
const base = 'assets';
final folder = '$base/$theme/icons/';
final a = '$folder$name.$ext';
""",
        target: 'assets/dark/icons/target.png',
        entries: ['assets/dark/icons/', 'other/'],
      );
    });

    test('a string is appended to a variable', () {
      expectTarget(uncertain, "path += 'target'; path += '.png';");
    });

    test('code outside of Dart names its folder', () {
      expectTarget(
        uncertain,
        '',
        files: {'web/index.html': '<script>load("assets/" + name)</script>'},
      );
      expectTarget(
        uncertain,
        '',
        files: {'tool.yaml': 'input_directory: other\noutput: assets/'},
      );
    });

    test('documentation names its folder, then it is unused after all', () {
      expectTarget(unused, '', files: {'README.md': 'Put files in assets/.'});
    });

    test('the app reads the asset manifest', () {
      expectTarget(
        uncertain,
        'AssetManifest.loadFromAssetBundle(rootBundle);',
        control: uncertain,
      );
      expectTarget(
        uncertain,
        "rootBundle.loadString('AssetManifest.json');",
        control: uncertain,
      );
      expectTarget(
        unused,
        '',
        files: {'test/a_test.dart': "mock('AssetManifest.bin');"},
      );
    });

    test('it is usually loaded without naming it', () {
      final paths = [
        'assets/.env',
        'assets/Roboto.ttf',
        'assets/en.json',
        'assets/pt-BR.yaml',
        'assets/strings_ar.i18n.json',
        'assets/zh_Hant_TW.json',
      ];
      final root = createApp(assets: [...paths, 'assets/menu.json']);
      final report = scanProject(root);
      expect(pathsOf(report, uncertain), unorderedEquals(paths));
      expect(pathsOf(report, unused), ['assets/menu.json']);
    });

    test('it is part of the project itself', () {
      final root = createApp(
        assets: ['web/icons/a.png', 'notes.txt'],
        entries: ['web/icons/', 'notes.txt', 'pubspec.yaml', 'lib/'],
      );
      final report = scanProject(root);
      expect(pathsOf(report, unused), isEmpty);
      expect(
        pathsOf(report, uncertain),
        containsAll(['web/icons/a.png', 'notes.txt', 'lib/main.dart']),
      );
    });

    test('the project is a package that other apps may use', () {
      final root = createFiles({
        'pubspec.yaml': pubspec(['assets/']),
        'lib/widgets.dart': '',
        'assets/a.png': '',
      });
      expect(pathsOf(scanProject(root), uncertain), ['assets/a.png']);
    });
  });

  test('a method called main does not make a package an app', () {
    final root = createFiles({
      'pubspec.yaml': pubspec(['assets/']),
      'lib/routes.dart': "class A { static String main() => '/'; }",
      'assets/a.png': '',
    });
    expect(pathsOf(scanProject(root), uncertain), ['assets/a.png']);
  });

  group('constants', () {
    test('are inserted if all their uses are strings', () {
      expectTarget(
        unused,
        r"""
const _icons = 'assets';
const a = '$_icons/home.png';
const b = _icons + '/cart.png';
final c = '${_icons}/$name.svg';
""",
        entries: ['assets/target.png', 'other/'],
        files: {'assets/home.png': '', 'assets/cart.png': ''},
      );
      expectTarget(
        used,
        r"""
class Paths {
  static const assets = 'assets';
  static const icons = '$assets/icons';
}
final a = '${Paths.icons}/target.png';
""",
        target: 'assets/icons/target.png',
        entries: ['assets/icons/', 'other/'],
      );
      expectTarget(uncertain, r"""
const _icons = 'assets';
final c = '$_icons/$name.png';
""");
    });

    test('may have the same private name in several files', () {
      expectTarget(
        unused,
        r"const _path = 'assets'; const a = '$_path/a.svg';",
        files: {
          'lib/b.dart': r"const _path = 'lib'; const a = '$_path/b.svg';",
        },
      );
    });

    final risky = {
      'they are passed on': r"f(folder); final a = '$folder/a.png';",
      'they are assigned twice': r"folder = 'x'; final a = '$folder/a.png';",
      'they are changed': r"folder += name; final a = '$folder/a.png';",
      'they are edited': r"final a = '${folder.trim()}/a.png';",
      'they are overridden': r"get folder => x; final a = '$folder/a.png';",
      'another object has them': r"final a = '${theme.folder}/a.png';",
      'another class has them': r"final a = '${Theme.folder}/a.png';",
      'nothing uses them': '',
    };
    risky.forEach((name, code) {
      test('protect their folder if $name', () {
        expectTarget(uncertain, "const folder = 'assets'; $code");
      });
    });

    test('are not confused with variables', () {
      expectTarget(
        uncertain,
        r"var folder = 'assets'; var a = '$folder/a.png';",
      );
    });

    test('are not confused with members of the same name', () {
      // None of these values is 'x1'.
      for (final code in [
        r"final a = 'assets/${flag.code}.png';",
        r"final a = 'assets/${Flag.code}.png';",
        r"final a = 'assets/' + flag.code + '.png';",
      ]) {
        expectTarget(uncertain, "const code = 'x1'; $code");
      }
      expectTarget(uncertain, r"""
const name = 'x1';
final b = 'Hello $name';
enum Flag { target; String get path => 'assets/$name.png'; }
""");
      expectTarget(
        uncertain,
        r"const code = 'x1'; final b = 'Hello $code';",
        files: {
          'lib/flag.dart': r"""
import 'package:flags/flags.dart';
class MyFlag extends Flag { get path => 'assets/$code.png'; }
""",
        },
      );
    });

    test('that are private are shared between parts', () {
      expectTarget(
        uncertain,
        r"part 'b.dart'; const _path = 'assets'; const a = '$_path/a.png';",
        files: {'lib/b.dart': "part of 'main.dart'; final b = f(_path);"},
      );
    });

    test('that refer to each other do not hang', () {
      expectTarget(
        unused,
        r"const a = '$b/x'; const b = '$a/x'; var c = '$a/other.png';",
      );
    });
  });

  group('inventory', () {
    test('only lists what Flutter bundles', () {
      final root = createApp(
        assets: [
          'assets/a.png',
          'assets/nested/b.png',
          'assets/.DS_Store',
          'drafts/c.psd',
        ],
      );
      expect(statusesOf(scanProject(root)).keys, ['assets/a.png']);
    });

    test('treats resolution variants as one asset', () {
      final root = createApp(
        assets: [
          'assets/a.png',
          'assets/2.0x/a.png',
          'assets/3x/a.png',
          'assets/b.png',
          'assets/1.5x/b.png',
          'assets/2x2/c.png',
        ],
        code: "var a = 'assets/a.png';",
      );
      final report = scanProject(root);
      expect(pathsOf(report, used), ['assets/a.png']);
      expect(pathsOf(report, unused), ['assets/b.png']);
      final files = report.assets.last.files.map((file) => file.path);
      expect(files, ['assets/1.5x/b.png', 'assets/b.png']);
    });

    test('keeps an asset if only a variant is named', () {
      final root = createApp(
        assets: ['assets/a.png', 'assets/2.0x/a.png'],
        code: "var a = 'assets/2.0x/a.png';",
      );
      expect(pathsOf(scanProject(root), used), ['assets/a.png']);
    });

    test('handles a variant without a main file', () {
      final root = createApp(
        assets: ['assets/2.0x/a.png', 'assets/2.0x/b.png'],
        entries: ['assets/2.0x/'],
        code: "var a = 'assets/a.png';",
      );
      final report = scanProject(root);
      expect(pathsOf(report, used), ['assets/a.png']);
      expect(pathsOf(report, unused), ['assets/b.png']);
    });

    test('understands entries with options', () {
      final root = createFiles({
        'pubspec.yaml': '''
name: app
flutter:
  assets:
    - path: assets/free/
      flavors: [free]
    - path: assets/a.svg
      platforms: [web]
      transformers:
        - package: some_transformer
          args: ['--palette=assets/palette.txt']
    - assets/palette.txt
''',
        'lib/main.dart': 'void main() {}',
        'assets/free/b.png': '',
        'assets/a.svg': '',
        'assets/palette.txt': '',
      });
      final report = scanProject(root);
      expect(pathsOf(report, unused), ['assets/a.svg', 'assets/free/b.png']);
      expect(pathsOf(report, used), ['assets/palette.txt']);
      expect(report.assets.first.pubspecEntries, {6: 'assets/a.svg'});
    });

    test('tells files with the same name apart', () {
      final root = createApp(
        assets: ['assets/a/logo.png', 'assets/b/logo.png', 'assets/b/x.png'],
        entries: ['assets/a/', 'assets/b/'],
        code: "var a = 'assets/a/logo.png';",
      );
      expect(statusesOf(scanProject(root)), {
        'assets/a/logo.png': used,
        'assets/b/logo.png': uncertain,
        'assets/b/x.png': unused,
      });
    });

    test('recognizes a file that is listed in different case', () {
      final root = createApp(
        assets: ['assets/a.png'],
        entries: ['assets/', 'Assets/a.png', 'assets/A.png'],
      );
      final report = scanProject(root, keep: ['assets/']);
      // On a file system that respects case, only the first entry exists.
      expect(statusesOf(report), {'assets/a.png': AssetStatus.kept});
    });

    test('finds an asset that only exists as a variant', () {
      final root = createApp(
        assets: ['assets/2.0x/a.png', 'assets/3.0x/b.png'],
        entries: ['assets/a.png', 'assets/3.0x/b.png'],
      );
      final report = scanProject(root);
      expect(pathsOf(report, unused), ['assets/a.png', 'assets/b.png']);
      expect(report.assets.last.pubspecEntries, {8: 'assets/3.0x/b.png'});
    });

    test('survives entries that are not valid', () {
      final root = createApp(assets: [], entries: ['assets/x%FF.png']);
      expect(scanProject(root).notes, hasLength(1));
      final wrong = createFiles({
        'pubspec.yaml': 'name: app\nflutter: {assets: assets/}',
      });
      expect(() => scanProject(wrong), throwsA(isA<ToolException>()));
    });

    test('never looks outside of the project', () {
      final root = createFiles({
        'app/pubspec.yaml': pubspec(['../shared/', '../shared/a.png', './']),
        'app/lib/main.dart': 'void main() {}',
        'shared/a.png': '',
      });
      final report = scanProject(p.join(root, 'app'));
      expect(report.assets, isEmpty);
      expect(report.notes, hasLength(3));
    });

    test('mentions entries that do not exist', () {
      final root = createApp(
        assets: ['assets/a.png'],
        entries: ['assets/', 'assets/gone.png', 'packages/other/b.png'],
      );
      expect(scanProject(root).notes, [
        'pubspec.yaml:8 lists assets/gone.png, which does not exist.',
      ]);
    });
  });

  group('generated code', () {
    const generated = r'''
/// GENERATED CODE - DO NOT MODIFY BY HAND
/// *****************************************************
///  FlutterGen
/// *****************************************************
class $AssetsImagesGen {
  const $AssetsImagesGen();

  /// File path: assets/images/apple.png
  AssetGenImage get apple => const AssetGenImage('assets/images/apple.png');

  /// File path: assets/images/pear.png
  AssetGenImage get pear =>
      const AssetGenImage('assets/images/pear.png', size: Size(1, 2));

  /// List of all assets
  List<AssetGenImage> get values => [apple, pear];
}

class Assets {
  const Assets._();

  static const $AssetsImagesGen images = $AssetsImagesGen();
  static const String data = 'assets/data.bin';
}

class AssetGenImage {
  const AssetGenImage(this._assetName, {this.size});
  final String _assetName;
  final Size? size;
  String get path => _assetName;
}
''';

    ScanReport scan(String code, {String index = generated}) => scanProject(
      createApp(
        assets: [
          'assets/images/apple.png',
          'assets/images/pear.png',
          'assets/data.bin',
        ],
        entries: ['assets/images/', 'assets/data.bin'],
        code: code,
        files: {'lib/gen/assets.gen.dart': index},
      ),
    );

    test('does not use an asset by listing it', () {
      expect(pathsOf(scan(''), unused), hasLength(3));
    });

    test('uses an asset if its member is read', () {
      final report = scan('var a = Assets.images.apple.image();');
      expect(pathsOf(report, used), ['assets/images/apple.png']);
      expect(pathsOf(report, unused), [
        'assets/data.bin',
        'assets/images/pear.png',
      ]);
    });

    test('protects everything if a class is passed on', () {
      for (final code in [
        'final i = Assets.images; var a = i.pear.path;',
        'show(Assets.images);',
        r'void show($AssetsImagesGen images) {}',
      ]) {
        expect(pathsOf(scan(code), unused), isEmpty);
      }
      final report = scan('final i = Assets.images; var a = i.pear.path;');
      expect(pathsOf(report, used), ['assets/images/pear.png']);
    });

    test('protects everything if a list is read through another file', () {
      final root = createApp(
        assets: ['assets/logo.png'],
        code: 'var a = icons.values;',
        files: {
          'lib/alias.dart': 'const icons = Assets.images;',
          'lib/assets.gen.dart': '''
class Images {
  const Images();
  String get logo => 'assets/logo.png';
  List<String> get values => [logo];
}
class Assets { static const images = Images(); }
''',
        },
      );
      expect(pathsOf(scanProject(root), uncertain), ['assets/logo.png']);
    });

    test('does not count an import as use', () {
      final report = scan("import 'gen/assets.gen.dart' show Assets;");
      expect(pathsOf(report, unused), hasLength(3));
    });

    test('follows members inside of strings', () {
      final root = createApp(
        assets: ['assets/logo.png'],
        code: 'var a = Assets.logo;',
        files: {
          'lib/assets.gen.dart': r"""
class Assets {
  static const base = 'assets/logo.png';
  static String get logo => '${base.trim()}';
}
""",
        },
      );
      expect(pathsOf(scanProject(root), unused), isEmpty);
    });

    test('protects everything if the list is read', () {
      final report = scan('for (final a in Assets.images.values) {}');
      expect(pathsOf(report, unused), isEmpty);
      expect(pathsOf(report, uncertain), hasLength(3));
    });

    test('is not confused by other lists of values', () {
      final report = scan('for (final a in Color.values) {}');
      expect(pathsOf(report, unused), hasLength(3));
    });

    test('follows members that refer to other members', () {
      final report = scan(
        'var a = Files.fruits;',
        index: '''
// Generated by a tool. Do not edit.
class Files {
  static const apple = 'assets/images/apple.png';
  static const pear = 'assets/images/pear.png';
  static const data = 'assets/data.bin';
  static const fruits = [apple, pear];
}
''',
      );
      expect(pathsOf(report, used), hasLength(2));
      expect(pathsOf(report, unused), ['assets/data.bin']);
    });

    test('counts code that runs as use', () {
      final report = scan(
        '',
        index: r'''
// GENERATED CODE - DO NOT MODIFY BY HAND
Widget build({String fallback = 'assets/data.bin'}) {
  final path = 'assets/images/apple.png';
  if (x == 'assets/images/pear.png') return y;
  return Image.asset(path);
}
''',
      );
      expect(pathsOf(report, unused), isEmpty);
    });
  });

  group('source files', () {
    test('ignores build output and caches', () {
      const reference = "var a = 'assets/target.png';";
      expectTarget(
        unused,
        '',
        files: {
          'build/a.dart': reference,
          '.dart_tool/a.dart': reference,
          'deleted_assets/run/a.dart': reference,
          'android/build.gradle': '',
          'android/build/a.json': reference,
          'ios/Podfile': '',
          'ios/Pods/a.m': reference,
        },
      );
    });

    test('does not ignore code in folders with common names', () {
      for (final folder in ['ephemeral', 'build', 'deleted_assets']) {
        expectTarget(
          used,
          '',
          files: {'lib/$folder/a.dart': "var a = 'assets/target.png';"},
        );
      }
      expectTarget(
        unused,
        '',
        files: {'linux/flutter/ephemeral/a.txt': 'assets/target.png'},
      );
    });

    test('reads UTF-16 and broken UTF-8', () {
      final root = createApp(
        assets: ['assets/a.png', 'assets/b.png', 'assets/c.png'],
      );
      File(p.join(root, 'utf16.strings')).writeAsBytesSync([
        0xFF,
        0xFE,
        for (final c in 'assets/a.png'.codeUnits) ...[c, 0],
      ]);
      File(
        p.join(root, 'latin1.txt'),
      ).writeAsBytesSync([0xE9, 0x20, ...'assets/b.png'.codeUnits]);
      final report = scanProject(root);
      expect(pathsOf(report, used), ['assets/a.png', 'assets/b.png']);
      expect(pathsOf(report, unused), ['assets/c.png']);
    });

    test('searches the workspace around the project', () {
      final root = createFiles({
        'pubspec.yaml': 'name: _\nworkspace: [app, packages/ui]',
        'app/pubspec.yaml': pubspec(['assets/']),
        'app/lib/main.dart': 'void main() {}',
        'app/assets/a.png': '',
        'packages/ui/pubspec.yaml': pubspec(['assets/'], name: 'ui'),
        'packages/ui/lib/ui.dart': "var a = 'packages/app/assets/a.png';",
        'packages/ui/assets/b.png': '',
        'packages/ui/assets/c.png': '',
        'app/lib/b.dart': "var b = 'packages/ui/assets/b.png';",
      });
      final app = scanProject(p.join(root, 'app'));
      expect(statusesOf(app), {'assets/a.png': used});

      // Private packages in a workspace have no unknown users.
      final ui = scanProject(p.join(root, 'packages', 'ui'));
      expect(statusesOf(ui), {'assets/b.png': used, 'assets/c.png': unused});
    });

    test('searches local packages the project depends on', () {
      final root = createFiles({
        'app/pubspec.yaml': pubspec([
          'assets/',
        ], extra: 'dependencies: {ui: {path: ../ui}}'),
        'app/lib/main.dart': 'void main() {}',
        'app/assets/a.png': '',
        'ui/pubspec.yaml': 'name: ui\ndependencies: {core: {path: ../core}}',
        'core/pubspec.yaml': 'name: core\ndependencies: {ui: {path: ../ui}}',
        'core/lib/core.dart': "var a = 'assets/a.png';",
      });
      final report = scanProject(p.join(root, 'app'));
      expect(statusesOf(report), {'assets/a.png': used});
    });

    test('reports Dart code it cannot read', () {
      final root = createApp(
        assets: ['assets/a.png'],
        files: {'lib/broken.dart': "var a = 'assets/"},
      );
      final report = scanProject(root);
      expect(report.isComplete, isFalse);
      expect(report.problems.single, contains('lib/broken.dart'));
    });

    group('reports code that has not been generated yet:', () {
      ScanReport scan(String code, [Map<String, String> files = const {}]) =>
          scanProject(
            createFiles({
              'pubspec.yaml': pubspec(['assets/']),
              'lib/src/main.dart': '$code\nvoid main() {}',
              'assets/a.png': '',
              ...files,
            }),
          );

      for (final code in [
        "import '../gen/assets.gen.dart';",
        "import 'package:app/gen/assets.gen.dart';",
        "export '../gen/assets.gen.dart' show Assets;",
        "part '../gen/assets.gen.dart';",
      ]) {
        test(code, () {
          final missing = scan(code);
          expect(missing.problems.single, contains('lib/gen/assets.gen.dart'));
          expect(missing.problems.single, contains('lib/src/main.dart:1'));

          final present = scan(code, {'lib/gen/assets.gen.dart': ''});
          expect(present.problems, isEmpty);
        });
      }

      test('not for code outside of the project', () {
        final report = scan(
          '''
import 'dart:io';
import 'package:flutter/material.dart';
import 'a.dart' if (dart.library.js) 'b.dart';
part of 'library.dart';
''',
          {'lib/src/a.dart': ''},
        );
        expect(report.problems, isEmpty);
      });
    });

    test('reports files it is not allowed to read', () {
      final root = createApp(
        assets: ['assets/a.png'],
        files: {'lib/secret.dart': ''},
      );
      final file = p.join(root, 'lib', 'secret.dart');
      Process.runSync('chmod', ['000', file]);
      addTearDown(() => Process.runSync('chmod', ['600', file]));
      final report = scanProject(root);
      expect(report.problems.single, contains('secret.dart'));
    }, testOn: '!windows');

    test('follows links to code but not to assets', () {
      final root = createFiles({
        'app/pubspec.yaml': pubspec(['assets/', 'linked/']),
        'app/lib/main.dart': 'void main() {}',
        'app/assets/a.png': '',
        'app/assets/b.png': '',
        'shared/code/a.dart': "var a = 'assets/a.png';",
        'shared/images/c.png': '',
      });
      final app = p.join(root, 'app');
      Link(
        p.join(app, 'lib', 'shared'),
      ).createSync(p.join(root, 'shared', 'code'));
      Link(p.join(app, 'linked')).createSync(p.join(root, 'shared', 'images'));
      Link(p.join(app, 'lib', 'loop')).createSync(app);
      Link(
        p.join(app, 'assets', 'd.png'),
      ).createSync(p.join(root, 'shared', 'images', 'c.png'));
      expect(statusesOf(scanProject(app)), {
        'assets/a.png': used,
        'assets/b.png': unused,
        'assets/d.png': uncertain,
        'linked/c.png': uncertain,
      });
    }, testOn: '!windows');
  });

  test('protects the target of a symbolic link', () {
    final root = createApp(
      assets: ['assets/a.png', 'assets/b.png', 'assets/c.png', 'icons/d.png'],
      entries: ['assets/', 'icons/'],
      code: "var a = 'assets/current.png';",
      files: {'web/index.html': ''},
    );
    Link(p.join(root, 'assets', 'current.png')).createSync('a.png');
    Link(p.join(root, 'web', 'b.png')).createSync('../assets/b.png');
    Link(p.join(root, 'web', 'icons')).createSync('../icons');
    expect(statusesOf(scanProject(root)), {
      'assets/a.png': uncertain,
      'assets/b.png': uncertain,
      'assets/c.png': unused,
      'assets/current.png': used,
      'icons/d.png': uncertain,
    });
  }, testOn: '!windows');

  group('options', () {
    test('keep protects assets', () {
      final root = createApp(
        assets: ['assets/a.png', 'assets/b.png', 'assets/c.png'],
        extra: 'delete_un_used_assets: {keep: [assets/a.*]}',
      );
      final report = scanProject(root, keep: ['**/b.png']);
      expect(pathsOf(report, AssetStatus.kept), [
        'assets/a.png',
        'assets/b.png',
      ]);
      expect(pathsOf(report, unused), ['assets/c.png']);
    });

    test('keep accepts a folder', () {
      final root = createApp(assets: ['assets/a.png']);
      final report = scanProject(root, keep: ['assets/']);
      expect(pathsOf(report, AssetStatus.kept), ['assets/a.png']);
    });

    test('ignore_dynamic ignores computed strings only', () {
      final root = createApp(
        assets: ['assets/a.png', 'assets/b.png'],
        code: "import 'upload.dart';",
        files: {
          'lib/upload.dart': r"var a = '$id.png'; var b = 'assets/a.png';",
        },
        extra: 'delete_un_used_assets: {ignore_dynamic: [lib/upload.dart]}',
      );
      final report = scanProject(root);
      expect(pathsOf(report, used), ['assets/a.png']);
      expect(pathsOf(report, unused), ['assets/b.png']);
    });

    test('only limits the report', () {
      final root = createApp(
        assets: ['assets/a/1.png', 'assets/b/2.png'],
        entries: ['assets/a/', 'assets/b/'],
      );
      expect(statusesOf(scanProject(root, only: ['assets/a'])).keys, [
        'assets/a/1.png',
      ]);
      expect(
        () => scanProject(root, only: ['../other']),
        throwsA(isA<ToolException>()),
      );
    });

    for (final config in [
      'delete_un_used_assets: [a]',
      'delete_un_used_assets: {kep: [a]}',
      'delete_un_used_assets: {keep: a}',
      "delete_un_used_assets: {keep: ['[']}",
    ]) {
      test('rejects $config', () {
        final root = createApp(assets: [], extra: config);
        expect(() => scanProject(root), throwsA(isA<ToolException>()));
      });
    }
  });
}
