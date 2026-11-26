# Security and privacy

## Local credentials and software signing

- The source includes no personal API keys, team credentials, provisioning profiles or Firebase project configuration. Create your own client configuration and sign with your own team.
- The app saves the OpenAI key in its private iOS Keychain. Allowing keyboard access creates a separate device-only Keychain item in the authorized shared group. Revoking access removes that shared copy. The app never needs you to write the key into source, a build-setting file or an issue.
- Client-side keys are for restricted, personal development use. If distributing to others, protect service credentials on a backend instead of bundling or sharing a key. [OpenAI key safety](https://help.openai.com/en/articles/5112595-best-practices-for-api-key-safety)
- The Firebase client plist connects each target to the project you configured. It is separate from an API provider secret. Never attach DeviceCheck private keys or App Check debug tokens to source, binaries or a public report. Revoke debug tokens after testing. [Firebase App Check](https://firebase.google.com/docs/ai-logic/app-check)

## What leaves the device

- Ordinary keyboard input, Pinyin, candidate learning and email-domain suggestions run locally. The keyboard reads clipboard text after a paste or receive action and may show an iOS authorization prompt.
- Apple local translation uses the installed on-device language packs. Preparing language packs can require a download.
- A cloud request sends the text you explicitly submit and the applicable translation instructions to the selected provider, OpenAI or Gemini via Google Firebase. The app does not switch to another cloud provider on failure. OpenAI requests set `store: false`. That request flag does not change the provider’s terms, platform abuse-monitoring controls or other data handling. Review both providers’ policies before translating private text. [OpenAI API data controls](https://developers.openai.com/api/docs/guides/your-data) · [Firebase privacy and security](https://firebase.google.com/support/privacy)
- Drafts, settings and limited operational data may be held in private or shared local app storage. Diagnostic exports may include operational metadata such as provider and model, timing, usage, HTTP status, and request identifiers. Review any export before sharing.

## Report a vulnerability

Use the repository’s **Security → Advisories → Report a vulnerability** option if private reporting is available. Otherwise contact the maintainer privately and ask for a secure channel. Keep exploitable details, credentials, private configurations and personal message content out of public issues. Include affected version, steps using public test text, expected and observed behavior, and the impact. [GitHub private vulnerability reporting](https://docs.github.com/en/code-security/how-tos/report-and-fix-vulnerabilities/report-privately)

## If a credential is exposed

Revoke and rotate it immediately on the issuing platform. Removing a copy from the phone or deleting a commit does not invalidate a leaked key. Replace the app’s OpenAI key, reauthorize the keyboard only if wanted, review usage and audit access, and delete the old local copy. For an exposed Firebase App Check debug token, revoke it for the affected app registration. For Apple signing or DeviceCheck credentials, contact your team administrator and rotate the affected material via Apple and Firebase.
