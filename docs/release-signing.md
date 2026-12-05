# Release signing (Android)

Release builds are signed with the key described in `android/key.properties`.
If that file is missing, Gradle prints a warning and signs with the **debug**
key instead, so local `flutter run --release` still works.

## Setting it up

1. Create a keystore (once, and back it up — losing it means you can never
   ship an update under the same app id):
   ```
   keytool -genkey -v -keystore ~/keys/dayforge-upload.jks \
     -keyalg RSA -keysize 2048 -validity 10000 -alias upload
   ```
2. Create `android/key.properties` (git-ignored, as are `*.jks`/`*.keystore`):
   ```
   storeFile=/home/<you>/keys/dayforge-upload.jks
   storePassword=...
   keyAlias=upload
   keyPassword=...
   ```
3. `make apk` now produces a release-signed APK.

## Migrating existing installs

Installs made from APKs signed with the old debug key **cannot be upgraded in
place** by an APK signed with the new key — Android refuses it as a signature
mismatch. Users must uninstall first (their data is in Firestore, so it syncs
back after signing in; unsynced offline edits are lost). Until you add
`key.properties`, nothing changes: builds keep using the debug key and keep
upgrading over each other.
