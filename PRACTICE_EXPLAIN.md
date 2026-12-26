# Practice Explain

An unofficial, personal Android build of Lichess Mobile. Open **Practice with computer**, play
a move and wait for the computer to reply. Tap **Explain** beside Hint.

- Pick **You** for the last graded move, **Computer** for its reply, or **Best here** for the
  current recommendation when the engine has a line. Names include move numbers and notation.
- You can add a question such as “Why can’t I push the e-pawn?” before sending. The local
  continuation is shown separately from the AI answer. A follow-up includes the last answer.
- Use an OpenAI Platform project API key with Responses access and billing. A ChatGPT plan
  does not include API usage. Paste it only into the app. You can choose encrypted device
  storage, or leave that off to discard it when you close the sheet. **Remove saved API key**
  deletes the local copy. Revoke a lost key in your OpenAI account.
- Tapping **Explain with OpenAI** or **Ask follow-up** sends the selected board and history,
  available evaluations and legal principal variations, and any question and prior answer
  directly to OpenAI with storage disabled in the Responses request. No Lichess login, names,
  cookies or game identifiers are included. Internet access and API charges apply. Each answer
  may contain errors. Positions restored from disk can lack engine lines.
- This build is intended for personal computer practice. No coach is added to online games.
  For a multi-user service, keep provider credentials on a server with authentication and quotas.

## Build and install

The **Practice Explain APK** workflow runs on a push to the practice-explain branch. It uses
the Flutter version from pubspec.yaml and JDK 21, generates sources, analyzes the changed
areas, runs tests, builds a release APK and verifies the signature and ARM64 package.
Download the PracticeExplain-arm64 artifact, extract it, and open PracticeExplain.apk on
a 64-bit ARM Android phone. Allow installation for the file manager if Android prompts you.
The package org.lichess.mobileV2.explain is separate from the Play Store app. Each automated
build uses a disposable signing key, so uninstall an earlier Practice Explain build if you
install a new one. This removes the fork's local data. The official app stays installed.
The build uses upstream development server defaults. Use the official app for login, online
games, links and notifications.

On Linux with Flutter and the Android SDK configured, start from a clean checkout and run

    flutter pub get
    dart run build_runner build
    flutter test test/model/offline_computer
    dart tool/check_openai_coach.dart
    bash scripts/build-explain.sh

The script makes temporary changes under android/ and restores them on exit. Do not run
concurrently with another Android build. No OpenAI credential is required for builds or tests.

Changes authored with OpenAI Codex, including the Dart code, tests, build workflow and this
documentation. Based on lichess-org/mobile at 272c59a58284cb3646a6259669f8724af4ec3f67.
See LICENSE and COPYING.md for upstream licensing and notices.
