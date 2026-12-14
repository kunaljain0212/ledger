import 'package:firebase_auth/firebase_auth.dart';
import 'package:google_sign_in/google_sign_in.dart';

// GoogleSignIn must be initialized exactly once. Android obtains its web
// client ID from the Google Services Gradle plugin's default_web_client_id.
Future<void>? _initialization;

Future<AuthCredential> nativeGoogleCredential() async {
  try {
    final google = GoogleSignIn.instance;
    await (_initialization ??= google.initialize());
    final account = await google.authenticate();
    final token = account.authentication.idToken;
    if (token == null || token.isEmpty) {
      throw FirebaseAuthException(code: 'google-missing-token');
    }
    return GoogleAuthProvider.credential(idToken: token);
  } on GoogleSignInException catch (error) {
    // Preserve a stable, non-sensitive diagnostic code for UI and analytics.
    // Never expose SDK details, account information or tokens in the UI.
    throw FirebaseAuthException(code: googleAuthErrorCode(error.code));
  }
}

String googleAuthErrorCode(GoogleSignInExceptionCode code) => switch (code) {
  GoogleSignInExceptionCode.canceled => 'google-canceled',
  GoogleSignInExceptionCode.clientConfigurationError =>
    'google-client-configuration',
  GoogleSignInExceptionCode.providerConfigurationError =>
    'google-provider-unavailable',
  GoogleSignInExceptionCode.interrupted ||
  GoogleSignInExceptionCode.uiUnavailable => 'google-interrupted',
  _ => 'google-unknown',
};
