# Practice Explain 3

An unofficial, personal Android build of Lichess Mobile. Open **Practice with computer**, play
a move and wait for the computer to reply. Tap **Explain** beside Hint.

- Pick **You** for the last graded move, **Computer** for its reply, or **Best here** for the
  current recommendation when the engine has a line. Names include move numbers and notation.
- You can add a question such as “Why can’t I push the e-pawn?” before sending. The local
  continuation is shown separately from the AI answer. A follow-up includes the last answer.
- Choose **ChatGPT plan → Continue with ChatGPT**. A system browser tab opens over the
  app when supported. Approve plan usage on the same phone. Close the tab when it says
  **Return to Practice Explain 3**. The app accepts the OAuth reply on a temporary IPv4
  loopback port even if the confirmation page fails to load.
- If approval spins, close the tab, tap **Cancel** in Explain and run **Check browser
  connection**. This local check opens a separate temporary port without contacting OpenAI.
  It tests browser access to the app, independently of the consent page and token exchange.
  If it fails, try another default browser. Never share the browser URL or sign-in codes.
- **Explain with ChatGPT** uses the first visible model in that account's catalog and the
  account’s ChatGPT allowance or available credits. The app never switches billing routes
  on its own. Use **Manage usage** to set a limit or see activity. If a session expires,
  tap the saved account to reconnect. You can switch accounts or sign out. Sign-out
  attempts revocation and clears the selected session while retaining its registration.
- **API key** is optional, separately billed, and uses GPT-5 mini. Remembering this key is
  optional. ChatGPT sessions are encrypted in device storage to support automatic renewal.
- Both modes send only the selected board, move history, available engine analysis, optional
  question and previous answer to OpenAI when you tap Send. The app requests no response
  storage. No Lichess cookies, account names, or game IDs are attached to these requests.
  AI explanations can be wrong.
- The OAuth client follows [OpenAI's open-source integration guide](https://developers.openai.com/siwc/token-sharing-open-source).
  The tests use a loopback server and temporary test identity. The live browser consent
  step and subscription eligibility need to be checked on the phone.
- This build is intended for personal computer practice. No coach is added to online games.
  For a multi-user service, keep provider credentials on a server with authentication and quotas.

## Build and install

The **Practice Explain APK** workflow runs on a push to the practice-explain branch. It uses
the Flutter version from pubspec.yaml and JDK 21, generates sources, analyzes the changed
areas, runs tests, builds a release APK and verifies the signature and ARM64 package.
Download the PracticeExplain3-arm64 artifact, extract it, and open PracticeExplain3.apk on
a 64-bit ARM Android phone. Allow installation for the file manager if Android prompts you.
The package org.lichess.mobileV2.explain3 installs alongside the Play Store app and earlier
Practice Explain 1 and 2 installs, with separate data. Each automated build uses a disposable
signing key. Replacing one version 3 build with another requires uninstalling the old version 3
build, which removes only that installation's local data.
The build uses upstream development server defaults. Use the official app for login, online
games, links and notifications.

On Linux with Flutter and the Android SDK configured, start from a clean checkout and run

    flutter pub get
    dart run build_runner build
    flutter test test/model/offline_computer
    dart tool/check_openai_coach.dart
    dart tool/check_plan_requests.dart
    dart tool/check_chatgpt_signin.dart
    bash scripts/build-explain.sh

The script makes temporary changes under android/ and restores them on exit. Do not run
concurrently with another Android build. No OpenAI credential is required for builds or tests.

Changes authored with OpenAI Codex, including the Dart code, tests, build workflow and this
documentation. Based on lichess-org/mobile at 272c59a58284cb3646a6259669f8724af4ec3f67.
See LICENSE and COPYING.md for upstream licensing and notices.
