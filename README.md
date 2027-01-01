# delete_un_used_assets

[![pub package](https://img.shields.io/pub/v/delete_un_used_assets.svg)](https://pub.dev/packages/delete_un_used_assets)
[![CI](https://github.com/mohamedalwhaidi/delete_unused_assets/actions/workflows/ci.yml/badge.svg)](https://github.com/mohamedalwhaidi/delete_unused_assets/actions/workflows/ci.yml)

Finds the assets your Flutter project no longer uses, and moves them out of the
way.

- **Reports first.** Nothing is moved until you add `--apply`.
- **Does not guess.** If an asset might be loaded by a path like
  `'assets/flags/$code.png'`, it is left alone, and you are told why.
- **Can be undone.** Files are moved, not deleted. `--restore` puts them back.

## Quick start

In the root of your Flutter project:

```sh
dart pub add dev:delete_un_used_assets
dart run delete_un_used_assets
```

```
demo_app: 9 assets, 32 source files searched

Unused: 4 (420 B)
  assets/icons/fax.png             70 B
  assets/images/old_banner.png    210 B  + 2 variants
  assets/images/promo_2019.png     70 B
  assets/splash.png                70 B

Not sure: 3 (will not be touched)
  may be loaded by a path that is built at run time
    lib/main.dart:15  assets/flags/$country.png
      assets/flags/fr.png
      assets/flags/us.png
  looks like a translation
      assets/i18n/en.json

4 unused, 3 not sure, 2 used

Nothing was changed. Run again with --apply to move the unused assets to deleted_assets/.
```

Happy with the list? Move the files:

```sh
dart run delete_un_used_assets --apply
```

```
Move 6 files to deleted_assets/? [y/N] y
Moved 6 files to deleted_assets/2027-01-01_033553/
To undo this, run again with --restore 2027-01-01_033553

Now remove these entries from pubspec.yaml:
  line 64: assets/splash.png
```

Build and test your app, then delete `deleted_assets/`. Or change your mind:

```sh
dart run delete_un_used_assets --restore latest
```

To use it in any project without adding a dependency, activate it once:

```sh
dart pub global activate delete_un_used_assets
delete_unused_assets
```

## Options

| Option | |
| --- | --- |
| `--apply` | Move unused assets to `deleted_assets/`, after asking. |
| `-y`, `--yes` | Do not ask. |
| `-n`, `--dry-run` | Only report. This is the default. |
| `--check` | Only report, and exit with 1 if there are unused assets. |
| `--restore <run>` | Put back what an earlier run moved. Takes a folder name or `latest`. |
| `-p`, `--project <dir>` | The Flutter project. Defaults to the current directory. |
| `--keep <glob>` | Never remove these assets. |
| `--ignore-dynamic <glob>` | Source files whose computed strings are not asset paths. |
| `--json` | Print the report as JSON. |
| `-v`, `--verbose` | Also list the assets that are used, and where. |

Add files or folders to look at just those: `dart run delete_un_used_assets
assets/icons`.

`--keep` and `--ignore-dynamic` can be repeated, and can be set for the whole
team in `pubspec.yaml`:

```yaml
delete_un_used_assets:
  keep:
    - assets/legal/
    - assets/seasonal/*.png
  ignore_dynamic:
    - lib/upload/photo_uploader.dart
```

`ignore_dynamic` is for code such as `'$id.png'` that names an upload and not an
asset. Without it, every PNG would be listed as "not sure".

### If a server decides which assets are shown

For code such as `Image.asset(item.icon)`, where `icon` comes from JSON, the tool
cannot know the paths, so it lists every image as "not sure". To get a definite
answer:

1. Save a response that contains all the paths anywhere in the project, for
   example as `test/fixtures/icons.json`. Assets named in it count as used.
2. Add the Dart file that loads them to `ignore_dynamic`.

### Exit codes

| Code | Meaning |
| --- | --- |
| 0 | Success. |
| 1 | `--check` found unused assets. |
| 2 | The arguments or the project are not valid. |
| 3 | A file is missing or could not be read, so nothing was moved. |
| 4 | Some files could not be moved. |

### In CI

```yaml
- run: flutter pub get
- run: dart run build_runner build # if you generate code
- run: dart run delete_un_used_assets --check
```

## How it decides

The candidates are the files Flutter would bundle: everything under
`flutter: assets:` in `pubspec.yaml`. An image and its `2.0x/`, `3.0x/` variants
are one asset.

Every text file in the project is then searched: Dart code, tests, native code,
HTML, JSON and configuration such as `flutter_launcher_icons`. In a pub
workspace or Melos repository, the other packages are searched too, and so are
local path dependencies. Packages from pub.dev and Git are searched for the
paths of your assets, once `flutter pub get` has downloaded them.

| An asset is | if |
| --- | --- |
| **used** | its name appears in a string or in a file that is not Dart. Comments in Dart do not count. |
| **not sure** | it matches a string that is built at run time, it is the kind of file that is loaded by a path from JSON or other data, a package you depend on names it, its folder is named in the code, a symbolic link points to it, the code reads `AssetManifest`, or it is a font, a translation or a hidden file, which are often loaded without naming them. |
| **unused** | none of this is true. |

Generated code such as [FlutterGen](https://pub.dev/packages/flutter_gen)'s
lists every asset, so a path in it does not count. What counts is whether your
code reads `Assets.images.logo`. Run your code generator first if you do not
commit its output: the tool refuses to go on if the code imports files that do
not exist.

If a package has no `main()`, other apps may use its assets, so nothing in it is
reported as unused. Private packages in a workspace are the exception.

## Limitations

This tool reads code; it does not run it. Look at the list before you apply it.

It can **miss a use**, and report an asset that is needed, if a path comes from
data in a way it cannot follow. It recognizes lookups such as `json['icon']`,
`prefs.getString('icon')` and `await`, and follows them by name through models,
widgets and variables, but it does not know types. It also does not read the
native code of packages. Use `keep` for assets like that.

It can **miss an unused asset** if something only looks like a use. For example,
`static const logo = 'assets/logo.png'` counts even if nobody reads `logo`,
unless the file is generated.

It never changes `pubspec.yaml`, never looks at files that are not listed there,
and never removes fonts.

## Use it from Dart

```dart
import 'package:delete_un_used_assets/delete_un_used_assets.dart';

void main() {
  final report = scanProject('path/to/app');
  for (final asset in report.withStatus(AssetStatus.unused)) {
    print('${asset.path}: ${asset.size} bytes');
  }
}
```

## Upgrading from 1.x

Version 1 moved files right away. Version 2 needs `--apply`, and the command no
longer ends in `:start`. See the
[changelog](https://github.com/mohamedalwhaidi/delete_unused_assets/blob/main/CHANGELOG.md)
for everything that changed.

## Contributing

Bug reports are welcome, above all if an asset that is in use is reported as
unused: please include the line of code that loads it.

```sh
dart pub get
dart format . && dart analyze && dart test
```

## License

[MIT](https://github.com/mohamedalwhaidi/delete_unused_assets/blob/main/LICENSE)
