#!/usr/bin/env bash
# Run from the repo root after flutter pub get and code generation. Never overwrite signing data.
set -euo pipefail
test -f android/app/build.gradle.kts
if [[ -e android/key.properties || -e android/app/src/release/google-services.json ]]; then
  echo "Use a clean checkout without existing signing or release configuration." >&2
  exit 1
fi
tmp=$(mktemp -d)
cp android/app/build.gradle.kts "$tmp/"
cp android/app/src/main/res/values/strings.xml "$tmp/"
cp android/app/src/main/AndroidManifest.xml "$tmp/"
cleanup() {
  cp "$tmp/build.gradle.kts" android/app/
  cp "$tmp/strings.xml" android/app/src/main/res/values/
  cp "$tmp/AndroidManifest.xml" android/app/src/main/
  rm -f android/key.properties android/app/src/release/google-services.json
  rm -rf "$tmp"
}
trap cleanup EXIT
umask 077
# A different ID keeps the official Android install intact. Keep the Kotlin namespace.
sed -i 's/applicationId = "org.lichess.mobileV2"/applicationId = "org.lichess.mobileV2.explain2"/' android/app/build.gradle.kts
sed -i 's/>Lichess</>Practice Explain 2</' android/app/src/main/res/values/strings.xml
sed -i -e 's/android:scheme="org.lichess.mobile"/android:scheme="org.lichess.mobile.explain2"/' \
  -e '/<application$/a\        android:allowBackup="false"' \
  android/app/src/main/AndroidManifest.xml
sed -i '/android:fullBackupContent=/a\        <meta-data android:name="firebase_crashlytics_collection_enabled" android:value="false" />' android/app/src/main/AndroidManifest.xml
mkdir -p android/app/src/release
sed 's/"package_name": "org.lichess.mobileV2"/"package_name": "org.lichess.mobileV2.explain2"/' android/app/google-services.json > android/app/src/release/google-services.json
pass=$(openssl rand -hex 24)
keytool -genkeypair -keystore "$tmp/practice.jks" -alias practice -keyalg RSA -keysize 3072 \
  -validity 10000 -dname "CN=Personal Practice" -storepass "$pass" -keypass "$pass"
printf 'storeFile=%s\nkeyAlias=practice\nstorePassword=%s\nkeyPassword=%s\n' "$tmp/practice.jks" "$pass" "$pass" > android/key.properties
flutter build apk --release --target-platform android-arm64 --no-pub
cp build/app/outputs/flutter-apk/app-release.apk PracticeExplain2.apk
