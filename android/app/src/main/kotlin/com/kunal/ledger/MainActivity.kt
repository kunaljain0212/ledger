package com.kunal.ledger

import io.flutter.embedding.android.FlutterFragmentActivity

// FlutterFragmentActivity (not FlutterActivity) is required by local_auth so
// the Android BiometricPrompt can attach to a FragmentActivity.
class MainActivity : FlutterFragmentActivity()
