# Lang

A modern multilingual language learning tool with dictionary lookup and word saving features, built with Flutter.

## Features

- **Japanese Dictionary Search**: Look up Japanese words, kanji, and phrases
- **Automatic Kana Conversion**: Convert romaji to kana while typing
- **Word Saving**: Save words for later review
- **Clipboard Monitoring**: Automatically search for text copied to clipboard
- **Customizable Settings**: Configure display options, language preferences, and more
- **Dark Mode Support**: Comfortable viewing in any lighting condition

## Screenshots

*Screenshots will be added after initial implementation*

## Getting Started

### Prerequisites

- Flutter SDK (latest stable version)
- Android Studio or VS Code with Flutter plugins
- An Android or iOS device/emulator

### Installation

1. Clone the repository:
   ```
   git clone https://github.com/yourusername/yomitan-search.git
   ```

2. Navigate to the project directory:
   ```
   cd yomitan-search
   ```

3. Install dependencies:
   ```
   flutter pub get
   ```

4. Run the app:
   ```
   flutter run
   ```

## Build, install, CLI and IPC

One script handles every workflow:

```bash
scripts/lang.sh build linux -o /tmp/lang-bundle   # validated bundle + CLI
scripts/lang.sh build apk                         # split release APKs
scripts/lang.sh ci                                # analyze + test + build
scripts/lang.sh install --prefix ~/.local          # desktop app + CLI
scripts/lang.sh ipc ping                          # talk to the running app
scripts/lang.sh ipc lookup 猫 --lang=ja            # dictionary lookup in-app
scripts/lang.sh ipc navigate srs --action=add-card # open a screen for testing
scripts/lang.sh ipc screenshot /tmp/study.png --kind=fullscreen
```

The script fingerprints sources and skips unchanged builds, validates
bundle structure (executable, data, assets, libraries), and copies
artifacts to `-o DIR` when given. Every Linux build, including a plain
`flutter build linux`, packages the bundle as
`dist/appimage/Lang-<arch>.AppImage` and
`dist/flatpak/lang-<arch>.flatpak`; CI uploads both. `install` installs `lang` (GUI),
`lang-cli`, a `.desktop` entry and an icon into the chosen prefix
(`~/.local` by default, `/usr/local` with `--prefix /usr/local`).

Linux bundles do not ship glibc, libgcc or dangling system-library links.
They use the runner's C runtime, so newer glibc hosts do not fail with
`GLIBC_2.43 not found`.

Run packaged artifacts:

```bash
./dist/appimage/Lang-x86_64.AppImage
flatpak install --user dist/flatpak/lang-x86_64.flatpak
flatpak run dev.lang.Lang
```

`flatpak run` takes an installed application id, not a bundle path.

The `ipc` commands use a private Unix socket per user. They require
the desktop app to be running; without it they print a clear error.

## Architecture

The app follows a clean architecture approach with:

- **Models**: Data structures representing dictionary entries and app state
- **Services**: Business logic for dictionary lookups, storage, and utilities
- **Screens**: UI components for different app sections
- **Widgets**: Reusable UI components
- **Utils**: Helper functions and utilities

## Acknowledgements

This app is inspired by the Yomitan browser extension for Japanese language learning.
