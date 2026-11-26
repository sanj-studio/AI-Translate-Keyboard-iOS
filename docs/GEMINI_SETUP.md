# Set up Gemini through your own Firebase project

[Installation](INSTALLATION.md) · [Troubleshooting](TROUBLESHOOTING.md)

This project uses **Firebase AI Logic with the Gemini Developer API**. It requests `gemini-3.5-flash-lite`. You need your own Firebase project and a client configuration file for each installed target. Firebase authorizes the backend access to Gemini; no direct Gemini API key belongs in this app, its Xcode settings, or Git. You can leave Gemini unconfigured and still use ordinary keyboard input and an independently configured OpenAI key. [Firebase AI Logic setup](https://firebase.google.com/docs/ai-logic/get-started) · [Firebase AI Logic FAQ](https://firebase.google.com/docs/ai-logic/faq-and-troubleshooting)

## 1. Create a project and register both iOS bundle IDs

1. Sign in to the [Firebase Console](https://console.firebase.google.com/) and choose **Create a project**. Use a name and project ID you own. Analytics is optional for this app.
2. In **Project settings → General → Your apps**, choose **Add app → iOS**. Enter the final **AIChatTranslator** bundle ID shown in Xcode after you configure your own identifiers. Download `GoogleService-Info.plist` for this registration.
3. Add a second iOS app to the **same Firebase project** using the final **AITranslateKeyboard** bundle ID. It should be your main bundle ID plus `.keyboard`. Download this registration’s own `GoogleService-Info.plist`. Firebase bundle ID matching is exact; register your actual IDs, including capitalization.
4. Keep the files separate. They may have the same filename, but their Firebase app IDs and bundle IDs differ.

## 2. Enable the correct backend, billing and usage controls

1. In your Firebase project, open **AI Services → AI Logic → Get started** and choose **Gemini Developer API**. Continue the guided setup. This code selects Firebase’s `.googleAI()` backend.
2. Confirm that **Firebase AI Logic API** (`firebasevertexai.googleapis.com`) and **Gemini Developer API** (`generativelanguage.googleapis.com`) are enabled for the correct Google Cloud project. The guided setup configures them and the necessary managed access. Do not paste a Gemini Developer API key into the app.
3. Check whether your account, location and selected model are eligible for a free quota, and whether billing is needed. Rates and quotas are model- and project-specific. Do not assume either unlimited free use or a need to upgrade to Blaze just because the APIs are enabled. If you enable billing, review quotas, model pricing, and your Google Cloud budget and alert settings first. Console budgets can alert you about spending; review their scope and behavior in your billing account. [Firebase AI Logic pricing](https://firebase.google.com/docs/ai-logic/pricing) · [Gemini rate limits](https://ai.google.dev/gemini-api/docs/rate-limits) · [Regions](https://ai.google.dev/gemini-api/docs/available-regions)

## 3. Configure Firebase App Check

Firebase automatically began enforcing App Check for AI Logic on **November 2, 2026**. Projects that had arranged a delay have a temporary exception window ending **January 21, 2027**. New setups should issue valid tokens for all Gemini callers. In **Security → App Check → APIs → Firebase AI Logic**, verify that **Baseline protection** is **Enforced**. If you configure a project specifically for this build, use baseline enforcement with replay protection disabled. This build does not request limited-use tokens, so it cannot use an AI Logic endpoint that requires those tokens. If your project already requires replay protection for another client, use a separate project for this build or extend the client before connecting it. [Firebase App Check enforcement and errors](https://firebase.google.com/docs/ai-logic/app-check)

### Development only: Debug Provider

1. In Xcode under **PROJECT → AIChatTranslator → Build Settings → All → User-Defined**, set `AICT_FIREBASE_USE_DEBUG_PROVIDER` to `YES` for **Debug**. Leave Release at the default `NO`. This switch is supported only in Debug builds.
2. Install the debug build. Try a single Gemini request from the main app. If the console does not show the Firebase debug token, follow Firebase’s instructions to enable local debug logging temporarily and check that process’s log. For the keyboard, trigger a request from an editable field in Notes and inspect the keyboard extension’s process logs. A scheme environment variable for the main process should not be assumed to reach a separately launched extension.
3. In **Security → App Check → Apps**, open the correct app registration’s menu, choose **Manage debug tokens**, and add that process’s token. Repeat for the keyboard’s own registration and token. Retry the public test only after registration. Keep the tokens and debug logs private. Never commit the tokens, place them in a build setting or plist, include them in exported schemes, or distribute a Debug build with this mode enabled.
4. Disable Debug mode when testing production attestation. Revoke the debug tokens from the console when they are no longer needed. [Firebase App Check Debug Provider](https://firebase.google.com/docs/app-check/ios/debug-provider)

### Real-device use: DeviceCheck and App Attest

The checked-in default uses **DeviceCheck** for both the main app and the keyboard. In your own Apple Developer account, create a DeviceCheck key for the relevant team. In **Firebase Console → Security → App Check → Apps**, register each of the two app records with **DeviceCheck** and provide the Apple-issued key and identifiers requested by Firebase. Upload the private key only via Firebase’s secure server-side setup. If your team cannot issue a DeviceCheck key, the default production-style Gemini setup is unavailable to that team; use the Debug Provider for local development, or use another configured translation provider. Verify the real-device requests from both processes before relying on DeviceCheck.

**App Attest** is an option for a separately configured supported host app that has the Apple capability. The current project uses DeviceCheck for both targets and does not switch the host to App Attest. Do not select App Attest for the keyboard. Apple says key generation from an iOS app extension fails even if `isSupported` happens to return true. [Firebase DeviceCheck setup](https://firebase.google.com/docs/app-check/ios/devicecheck-provider) · [Firebase App Attest setup](https://firebase.google.com/docs/app-check/ios/app-attest-provider) · [Apple’s app-extension restriction](https://developer.apple.com/documentation/devicecheck/dcappattestservice/issupported)

## 4. Bundle the matching configuration in each target

Create these local paths after you register both IDs:

| File | Xcode target that owns it |
| --- | --- |
| `Config/Firebase/App/GoogleService-Info.plist` | `AIChatTranslator` only |
| `Config/Firebase/Keyboard/GoogleService-Info.plist` | `AITranslateKeyboard` only |

1. Store each download at the corresponding path with the exact filename shown.
2. In Xcode, use **File → Add Files to “AIChatTranslator”…** and add each file as its own file reference. Use the **File inspector → Target Membership** at the right of Xcode to verify the app file is only in `AIChatTranslator` and the keyboard file is only in `AITranslateKeyboard`. Add them individually because their basenames match. Keep both references to their local project paths.
3. Select each target’s **Build Phases → Copy Bundle Resources**. Check there is exactly one `GoogleService-Info.plist` in each list, from the correct folder and registration. Do not add either file to a test target.
4. Rebuild and run. Firebase initializes only when Gemini is used, and each process reads `GoogleService-Info.plist` from its own bundle. A missing or mismatched bundle ID leaves the provider unconfigured.
5. Keep your plists and local Xcode project edits private. Before publishing changes, check both Git’s tracked file list and the project diff. Firebase’s iOS client plist contains app identifiers and a Firebase client API key; it is not an OpenAI secret or a private Gemini Developer API credential, but your own project configuration should stay outside this public repository.

## 5. Verify in the app and the keyboard

1. On your own phone, open **设置中心 → AI 翻译 → 翻译引擎 → Gemini AI（Flash-Lite）**.
2. In the app’s **发送翻译** tab, enter a public phrase, such as `你好`, and tap **翻译**. Confirm the requested target language and the Gemini provider label.
3. In Notes, use **AI翻译键盘** with **Allow Full Access** enabled. Type a public phrase and tap **发送翻译**. Then copy `Good morning` and try **接收翻译**. A main app request alone does not test extension configuration or attestation.
4. Check Firebase **App Check → APIs → Firebase AI Logic** for valid vs. rejected requests. In Google Cloud’s API metrics and your billing dashboard, select the same project and check request volume and applicable billing. Monitoring can take time to update.

## 6. Diagnose failures

| Symptom | What to check |
| --- | --- |
| Firebase configuration missing or invalid | Verify the downloaded basename, expected folder, matching bundle ID inside the plist, and exactly one entry per target’s Copy Bundle Resources. |
| App works, keyboard fails | Check keyboard target membership, its distinct Firebase registration and App Check provider or Debug token, shared iOS settings and Full Access. |
| App Check 401/403 | Check the correct app registrations, the Debug/DeviceCheck selection, Console metrics and Firebase AI Logic enforcement or replay settings. Ensure the DeviceCheck key belongs to the signing team. Keep App Check enabled while diagnosing. |
| HTTP 403 permission denied | Check that both required APIs and authorized managed access are correctly configured, that your Firebase client key has the supported API restrictions, and that the project is eligible. Read the exact error before changing quotas or billing. |
| HTTP 404 | Check model availability in your region and project. |
| HTTP 429 | A request/token limit or a project quota may have been reached. Check current use and wait for the applicable reset. Billing eligibility is a separate check. |

[Firebase AI Logic troubleshooting](https://firebase.google.com/docs/ai-logic/faq-and-troubleshooting)
