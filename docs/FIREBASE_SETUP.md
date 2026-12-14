# Firebase Setup

The app uses Firebase project **`ledger-app-5541fc`** (set in `.firebaserc`),
already configured: iOS + Android apps are registered and
`lib/firebase_options.dart` is generated. `FirebaseBootstrap.tryInitialize()`
initialises with those options, guarded so a checkout without native config
falls back to in-memory fixtures.

Services used: **Firebase Authentication** (anonymous) and **Cloud Firestore**.
Cloud Storage is intentionally **not** used — the app has no file/receipt uploads.

## Regenerate platform config (only if needed)

```bash
dart pub global activate flutterfire_cli
flutterfire configure --project=ledger-app-5541fc \
  --platforms=ios,android \
  --ios-bundle-id=com.kunal.ledger \
  --android-package-name=com.kunal.ledger \
  --out=lib/firebase_options.dart
```

## Deploy Rules & indexes

```bash
firebase deploy --only firestore:rules,firestore:indexes --project ledger-app-5541fc
```

Cloud Functions (`functions/`) require the **Blaze** plan to deploy:

```bash
firebase deploy --only functions --project ledger-app-5541fc
```

## Local development with the Emulator Suite

```bash
firebase emulators:start
```

Ports: Auth 9099 · Firestore 8080 · Functions 5001 · UI on default.
Point the app at the emulators in debug (add after init):

```dart
FirebaseFirestore.instance.useFirestoreEmulator('localhost', 8080);
await FirebaseAuth.instance.useAuthEmulator('localhost', 9099);
```

## Privacy / observability
Never log transaction titles, amounts, account names, balances, PINs, or tokens.
Use opaque ids and coarse event names only.

## Android Google sign-in

Android uses `google_sign_in` (Credential Manager) to obtain a Google ID token,
then `firebase_auth` to sign in or link it to the existing anonymous user.
The Google Services Gradle plugin reads the web OAuth client (type 3) from
`android/app/google-services.json`; no client ID is hardcoded in Dart.

The Android application ID is `com.kunal.ledger`. Register the SHA-1 of the
signing certificate for that package in Firebase Authentication's Google
provider configuration. Release builds currently use the local Android debug
key for development distribution. Changing that key or using production signing
requires registering its fingerprint and refreshing `google-services.json`.

Build dev-signed release APKs for each ABI with:

```bash
flutter build apk --release --split-per-abi
```

Artifacts are under `build/app/outputs/flutter-apk/`. The main manifest declares
Internet access so release builds can authenticate and sync. Google sign-in
errors display stable diagnostic codes without exposing tokens or SDK payloads.
