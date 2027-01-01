import 'dart:convert';
import 'dart:io';

import 'package:delete_un_used_assets/src/version.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';
import 'package:yaml/yaml.dart';

import 'fixture.dart';

void main() {
  late String root;

  setUp(() {
    root = createApp(
      assets: [
        'assets/used.png',
        'assets/2.0x/used.png',
        'assets/old.png',
        'assets/2.0x/old.png',
        'assets/flags/fr.svg',
        'single/banner.png',
      ],
      entries: ['assets/', 'assets/flags/', 'single/banner.png'],
      code: r"var a = ['assets/used.png', 'assets/flags/$code.svg'];",
    );
  });

  const removed = [
    'assets/2.0x/old.png',
    'assets/old.png',
    'single/banner.png',
  ];

  group('changes nothing', () {
    for (final arguments in [
      <String>[],
      ['--dry-run'],
      ['-n', '--yes'],
      ['--check'],
      ['--json'],
      ['--verbose'],
      ['assets'],
    ]) {
      test('with ${arguments.isEmpty ? 'no options' : arguments}', () {
        final before = snapshot(root);
        final result = run(root, arguments, answer: 'y');
        expect(result.exitCode, arguments.contains('--check') ? 1 : 0);
        expect(snapshot(root), before);
      });
    }

    test('if the answer is no, empty or missing', () {
      final before = snapshot(root);
      for (final answer in ['n', '', 'maybe']) {
        final result = run(root, ['--apply'], answer: answer);
        expect(result.out, contains('Nothing was changed.'));
      }
      expect(snapshot(root), before);
    });

    test('without a terminal to ask', () {
      final before = snapshot(root);
      final result = run(root, ['--apply']);
      expect(result.exitCode, 2);
      expect(result.err, contains('--yes'));
      expect(snapshot(root), before);
    });

    test('if the scan is incomplete', () {
      writeFile(root, 'lib/broken.dart', '/* ');
      final before = snapshot(root);
      final result = run(root, ['--apply', '--yes']);
      expect(result.exitCode, 3);
      expect(result.err, contains('Nothing was changed'));
      expect(snapshot(root), before);
    });
  });

  test('explains the result', () {
    final result = run(root, []);
    expect(result.out, '''
app: 4 assets, 3 source files searched

Unused: 2 (83 B)
  assets/old.png        55 B  + 1 variant
  single/banner.png     28 B

Not sure: 1 (will not be touched)
  may be loaded by a path that is built at run time
    lib/main.dart:2  assets/flags/\$code.svg
      assets/flags/fr.svg

2 unused, 1 not sure, 1 used

Nothing was changed. Run again with --apply to move the unused assets to deleted_assets/.
''');
  });

  test('--apply moves exactly the unused assets', () {
    final before = snapshot(root);
    final result = run(root, ['--apply'], answer: 'y');
    expect(result.exitCode, 0);
    expect(result.out, contains('Move 3 files to deleted_assets/? [y/N]'));
    expect(result.out, contains('line 9: single/banner.png'));

    final runId = Directory(
      p.join(root, 'deleted_assets'),
    ).listSync().map((entity) => p.basename(entity.path)).single;
    expect(snapshot(root), {
      for (final MapEntry(:key, :value) in before.entries)
        removed.contains(key) ? 'deleted_assets/$runId/$key' : key: value,
    });

    // There is nothing left to do.
    final again = run(root, ['--check']);
    expect(again.exitCode, 0);
  });

  test('--restore undoes --apply', () {
    final before = snapshot(root);
    run(root, ['--apply', '--yes']);
    expect(snapshot(root), isNot(before));
    final result = run(root, ['--restore', 'latest']);
    expect(result.exitCode, 0);
    expect(result.out, contains('Restored 3 files'));
    expect(snapshot(root), before);
    expect(Directory(p.join(root, 'deleted_assets')).existsSync(), isFalse);
  });

  test('--restore ignores files that version 1 moved', () {
    writeFile(root, 'deleted_assets/images/banner.png', '');
    final before = snapshot(root);
    expect(run(root, ['--restore', 'latest']).exitCode, 2);
    expect(run(root, ['--restore', 'images']).exitCode, 2);
    run(root, ['--apply', '--yes']);
    expect(run(root, ['--restore', 'latest']).exitCode, 0);
    expect(snapshot(root), before);
  });

  test('--restore does not overwrite files', () {
    run(root, ['--apply', '--yes']);
    writeFile(root, 'assets/old.png', 'new');
    final result = run(root, ['--restore', 'latest']);
    expect(result.exitCode, 4);
    expect(result.err, contains('assets/old.png already exists'));
    final files = snapshot(root);
    expect(files['assets/old.png'], 'new');
    expect(files['single/banner.png'], isNotNull);
    expect(files.values, contains('content of assets/old.png'));
  });

  test('--restore rejects unknown runs', () {
    expect(run(root, ['--restore', 'latest']).exitCode, 2);
    expect(run(root, ['--restore', '..']).exitCode, 2);
    expect(run(root, ['--restore', '']).exitCode, 2);
  });

  test('two runs do not get in each other\'s way', () {
    run(root, ['--apply', '--yes']);
    writeFile(root, 'assets/old.png', 'second');
    run(root, ['--apply', '--yes']);
    final trash = Directory(p.join(root, 'deleted_assets'));
    expect(trash.listSync(), hasLength(2));
    expect(snapshot(root).values, contains('second'));
    expect(snapshot(root).values, contains('content of assets/old.png'));
  });

  test('refuses a trash that is a link', () {
    final outside = createFiles({'keep.txt': ''});
    Link(p.join(root, 'deleted_assets')).createSync(outside);
    final before = snapshot(root);
    final result = run(root, ['--apply', '--yes']);
    expect(result.exitCode, 2);
    expect(snapshot(root), before);
    expect(snapshot(outside), {'keep.txt': ''});
  }, testOn: '!windows');

  test('names folders that are empty afterwards', () {
    final root = createApp(
      assets: ['assets/icons/a.png', 'assets/icons/2.0x/a.png'],
      entries: ['assets/icons/'],
    );
    final result = run(root, ['--apply', '--yes']);
    expect(result.out, contains('line 7: assets/icons/ (now empty)'));
  });

  test('--json prints a valid document', () {
    final json = jsonDecode(run(root, ['--json']).out) as Map<String, dynamic>;
    expect(json['project'], 'app');
    expect(json['complete'], isTrue);
    expect(json['summary'], {
      'used': 1,
      'kept': 0,
      'uncertain': 1,
      'unused': 2,
      'unusedBytes': 83,
    });
    expect(json['assets'], hasLength(4));
  });

  test('--verbose says where assets are used', () {
    expect(
      run(root, ['--verbose']).out,
      contains('assets/used.png  lib/main.dart:2'),
    );
  });

  test('--color and --no-color', () {
    expect(run(root, ['--color']).out, contains('\x1B['));
    expect(run(root, ['--no-color']).out, isNot(contains('\x1B[')));
  });

  for (final arguments in [
    ['--wrong'],
    ['--apply', '--check'],
    ['--apply', '--dry-run'],
    ['--apply', '--json'],
    ['--restore', 'latest', 'assets'],
    ['missing'],
    ['.'],
    ['..'],
    ['../other'],
    ['--keep', '['],
  ]) {
    test('rejects $arguments', () {
      final result = run(root, arguments);
      expect(result.exitCode, 2);
      expect(result.err, isNotEmpty);
      expect(result.out, isEmpty);
    });
  }

  test('rejects a directory that is not a project', () {
    final result = run(createFiles({'a.txt': ''}), []);
    expect(result.exitCode, 2);
    expect(result.err, contains('No pubspec.yaml'));
  });

  test('rejects a pubspec.yaml that is not valid', () {
    final result = run(createFiles({'pubspec.yaml': 'a: [b'}), []);
    expect(result.exitCode, 2);
    expect(result.err, contains('Could not parse pubspec.yaml'));
  });

  test('is fine with a project without assets', () {
    final root = createFiles({'pubspec.yaml': 'name: app'});
    final result = run(root, ['--check']);
    expect(result.exitCode, 0);
    expect(result.out, contains('does not list any assets'));
  });

  test('--version matches pubspec.yaml', () {
    final pubspec =
        loadYaml(File('pubspec.yaml').readAsStringSync()) as YamlMap;
    expect(packageVersion, pubspec['version']);
    expect(run(root, ['--version']).out, contains(packageVersion));
  });

  group('the executable', () {
    ProcessResult execute(String script, List<String> arguments) =>
        Process.runSync(Platform.resolvedExecutable, [
          'run',
          p.absolute('bin', script),
          ...arguments,
        ]);

    test('prints help', () {
      final result = execute('delete_un_used_assets.dart', ['--help']);
      expect(result.exitCode, 0);
      expect(result.stdout, contains('--apply'));
    });

    test('passes on the exit code', () {
      final result = execute('delete_un_used_assets.dart', [
        '--check',
        '--project',
        root,
      ]);
      expect(result.exitCode, 1);
    });

    test('of version 1 still works, but moves nothing', () {
      final before = snapshot(root);
      final result = execute('start.dart', ['--project', root, 'assets']);
      expect(result.exitCode, 0);
      expect(result.stderr, contains('deprecated'));
      expect(snapshot(root), before);
    });
  });
}
