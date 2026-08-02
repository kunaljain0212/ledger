# iOS mic widget — Xcode setup (one-time, manual)

The WidgetKit extension must be added as a target inside `Runner.xcodeproj`; it
can't be created reliably from the CLI. The widget source already exists at
`ios/MicWidget/MicWidget.swift`.

1. Open `ios/Runner.xcworkspace` in Xcode.
2. **File → New → Target… → Widget Extension**. Product Name: **MicWidget**.
   Uncheck "Include Live Activity" and "Include Configuration Intent". Finish.
   When asked to activate the scheme, click **Activate**.
3. Xcode created a `MicWidget` group with a generated `MicWidget.swift`.
   **Delete that generated file** (Move to Trash) and instead **drag
   `ios/MicWidget/MicWidget.swift` (this repo's version) into the MicWidget
   target** — check "MicWidget" under Target Membership.
4. Select the **MicWidget** target → General → set **Minimum Deployments** to
   iOS 14.0+ (match the app if higher).
5. Build & run on a device. Long-press the home screen → **+** → search
   "Ledger" → add the **Add by voice** widget.

## How the tap reaches the app
The widget's `widgetURL` is `homeWidget://voice`. Tapping opens the app; the
`home_widget` plugin delivers that Uri to Flutter via `HomeWidget.widgetClicked`
(wired in `lib/app.dart`), which pushes `/voice` (auto-records). No custom URL
scheme registration is needed — the widget belongs to this app.

## Note
No App Group is required for this launcher (it shares no data — it only opens a
route). If you later add widgets that display app data, create an App Group and
set it via `HomeWidget.setAppGroupId(...)`.
