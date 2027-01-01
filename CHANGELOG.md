## 2.1.0

- The license is now MIT. Earlier versions remain under AGPL-3.0.
- Assets that are loaded by a path from decoded data, such as
  `Image.asset(item.icon)` where `icon` was read from a server's JSON, are now
  listed as "not sure" instead of "unused". The path is followed through models,
  widgets, functions and variables.
- Packages from pub.dev and Git are now searched too. If one of them loads an
  asset or a folder by a name of its own, those assets are "not sure".
- A note tells you if packages could not be searched because `flutter pub get`
  has not been run.

## 2.0.0

A rewrite. Version 1 moved every file it could not find by name, without
asking. Version 2 reports first, and leaves alone what it cannot be sure about.

### Breaking changes

- The command is now `dart run delete_un_used_assets`, or
  `delete_unused_assets` if it is activated globally.
  `delete_un_used_assets:start` still works, but is deprecated.
- Nothing is moved by default. Add `--apply` to move unused assets, and `--yes`
  to skip the question.
- Only files listed under `flutter: assets:` in `pubspec.yaml` are considered.
  Version 1 considered every file in the folder it was given.
- Files are moved to `deleted_assets/<date and time>/`, and keep their path
  below the project.
- Requires Dart 3.8.

### Added

- `--restore` puts back what an earlier run moved.
- `--check` for CI, `--json` for scripts, and exit codes that mean something.
- `--keep` and `--ignore-dynamic`, which can also be set in `pubspec.yaml`.
- Assets that may be loaded by a path that is built at run time are listed as
  "not sure", with the line of code that is responsible.
- Support for resolution variants, flavors, generated code such as FlutterGen's,
  pub workspaces, Melos and local path dependencies.
- The tool stops if it cannot read a file, or if the code imports generated files
  that do not exist yet.
- A library with the same functionality: `scanProject`.

### Fixed

- Two assets, or two source files, with the same name in different folders are
  no longer mistaken for one another. Version 1 could miss the only reference to
  an asset because of this.
- References in `android/`, `ios/`, `web/` and any folder called `assets` are no
  longer ignored.
- Assets that are only mentioned in comments or in generated code no longer
  count as used.
- A second run no longer overwrites the files of the first.
- Files outside of the project, or behind a symbolic link, are never moved.

## 1.0.1

- Fix the path of `deleted_assets`.

## 1.0.0

- Initial version.
