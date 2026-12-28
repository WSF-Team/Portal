# Apple Account Certificate Management

Portal now manages Apple development certificates for the selected Apple Account developer team directly inside the app. This works for free Personal Teams and paid Apple Developer Program teams. Portal reuses the existing Apple Account Signing stack (`AppleAccountSigningManager`, `AppleDeveloperService`, GrandSlam/anisette authentication, and the Keychain session) and adds a certificate subsystem under `Portal/Backend/AppleAccount/Certificates/`.

## 1. Architecture

| Component | File | Role |
| --- | --- | --- |
| `PACertificateManager` | `Certificates/PACertificateManager.swift` | Main-actor facade for the UI. Lists records, ensures/reuses an identity, creates, revokes, imports/exports, runs renewal, and builds diagnostics. Coalesces concurrent ensure/create calls per team. |
| `PACertificateService` | `Certificates/PACertificateService.swift` | Actor that wraps the developer service. Keeps a 30-second inventory cache, deduplicates in-flight inventory reads, sends each mutation once, and refreshes the inventory to confirm the result. `PADeveloperBackend` is the protocol seam for tests. |
| `PACertificateStore` | `Certificates/PACertificateStore.swift` | Holds inspected local identities, builds `PACertificateRecord` values (server certificate + local key state + signed apps), and resolves reuse. |
| `PACertificateIdentityResolver` | `Certificates/PACertificateIdentityResolver.swift` | Reads private keys (PEM PKCS#1/PKCS#8, `.p12`), computes public-key SHA-256 fingerprints, parses X.509 validity/serial from DER, and verifies a key/certificate pair by signature. |
| `PACertificateRevocationManager` | `Certificates/PACertificateRevocationManager.swift` | Validates the session, confirms the certificate belongs to the selected team with a fresh list, sends one revocation, confirms with a fresh list, then applies local updates. |
| `PACertificateRenewalManager` | `Certificates/PACertificateRenewalManager.swift` | Actor that evaluates certificate and profile expiry separately, reuses identities, respects recent quota answers, supports explicitly authorized revocation, prevents concurrent runs, and recovers from interrupted runs. |
| `PACertificateQuotaManager` | `Certificates/PACertificateQuotaManager.swift` | Remembers Apple's quota answer (code, time, team, inventory fingerprint) for a 15-minute cooldown. A changed inventory lifts the block. |
| `PADeveloperTeamManager` | `Certificates/PADeveloperTeamManager.swift` | Team selection and capability detection (free Personal Team vs paid). |
| `PASigningSessionManager` | `Certificates/PASigningSessionManager.swift` | Thin bridge to the existing `AppleAccountSigningManager` for session validation and developer service creation. |
| `PACertificateErrorHandler` | `Certificates/PACertificateError.swift` | `PACertificateError` enum with a recovery action for every case, Apple answer classification, quota text, and message sanitization. |
| `PACertificateDiagnostics` | `Certificates/PACertificateDiagnostics.swift` | Sanitized persisted state, live snapshot, and redacted plain-text report. |
| `PAOperationCoalescer` | `Certificates/PAOperationCoalescer.swift` | Generic actor that runs one operation per key and shares the result with concurrent callers. |
| `PAPKCS12Writer` | `Certificates/PAPKCS12Writer.swift` | Writes a password-protected PKCS#12 file (encrypted AuthenticatedSafe with certBag + pkcs8ShroudedKeyBag, 3DES/SHA-1 PBE, HMAC-SHA1 MAC). |
| `PACertificateIdentityImportExport` | `Certificates/PACertificateIdentityImportExport.swift` | `.p12` import validation (integrity, key presence, key/cert pairing, expiry, team match via Apple's list, RSA compatibility) and export. |
| `PASecretStore` | `PASecretStore.swift` | Keychain wrapper. The account record with session tokens moved from UserDefaults to the Keychain, with one-time migration from the old key. |

New views:

- `PAManageCertificatesView` (`Portal/Views/Settings/Signing Options/Certificates/`): certificate list, status badges, team/capability header, swipe and context-menu revocation, `.p12` import entry, refresh.
- `PACertificateDetailView`: all certificate fields, local key/profile state, Portal usage, signed apps, per-identity automatic revocation authorization toggle, **Revoke Certificate** with the required confirmation text, `.p12` export sheet (`PACertificateExportView`).
- `PACertificateImportView`: team summary, `.p12` picker, password, validation errors, import.
- `PACertificateDiagnosticsView`: all diagnostics fields and **Copy Diagnostics**.

Existing files changed:

- `Portal/Backend/AppleAccount/AppleDeveloperService.swift`: certificate listing (`listCertificates`), richer certificate creation, revocation with structured errors and a JSON:API delete fallback by certificate ID, and a provisioning profile serial-number check.
- `Portal/Backend/AppleAccount/AppleAccountSigningManager.swift`: Keychain-backed account persistence, current certificate switching, developer service factory, developer session refresh, quota error publishing, certificate creation delegated to `PACertificateManager`, renewal delegated to the renewal manager, and sign-out that never revokes Apple-side certificates.
- `Portal/Backend/AppleAccount/CertificateIdentity.swift` + new `Certificates/PADER.swift`: the minimal DER writer moved to its own file so the certificate subsystem compiles in tests.
- `Portal/Utilities/Handlers/CertificateFileHandler.swift`: copied signing keys and profiles get `FileProtectionType.completeUntilFirstUserAuthentication`.
- `Portal/Views/Settings/Signing Options/AppleAccountSigningView.swift`: **Manage Certificates** row, quota alert with **Manage Certificates / Retry / Cancel**, inline quota recovery, updated footer text, no paid-website redirect for free accounts.
- `Portal/Views/Signing/SigningView.swift`: Apple Account signing now ensures/reuses a certificate, presents the quota alert, and resumes signing after a revocation in Manage Certificates.
- `Portal/Views/Settings/SettingsView.swift`: **Certificate Diagnostics** link.
- `Portal/Utilities/PortalBackgroundRefreshManager.swift`: background refresh runs automatic certificate renewal when the Automatic Certificates setting is on.

## 2. Authentication requirements

Certificate management uses the authenticated Apple Account session that Portal already keeps for Apple Account Signing. It does not collect credentials again and does not duplicate sign-in logic. `PASigningSessionManager` reads the selected team and session from `AppleAccountSigningManager`; `PALiveDeveloperBackend` builds an `AppleDeveloperService` for the selected team, which renews the developer token and adds anisette headers as before.

- The account record (including session tokens) is stored in the Keychain via `PASecretStore` under `portal.appleAccount.account`. Legacy data in UserDefaults under `portal.appleID.account` is migrated once and removed.
- An expired developer token is renewed by the existing service layer. An expired session (`1100`, "session expired", "not signed in") becomes `authenticationExpired` with the **Sign In Again** action.
- Signing out only clears local account state. It never revokes certificates on Apple's servers.

## 3. Free versus paid accounts

Account type comes from the team Apple lists (`PACertificateAccountType.resolve(team:)`):

- `free` / `personal` / `personal team` → Free (Personal Team).
- `individual` → Paid (Individual).
- `company` / `organization` / `org` → Paid (Organization).
- Anything else is `unknown` and is shown as Apple reports it.

Both kinds of account use the same authenticated developer services endpoints for listing, creating, and revoking development certificates and for provisioning profiles. Portal treats free Personal Teams as first class:

- The certificate list, detail, revocation, import/export, quota recovery, and renewal flows are all available in Portal.
- `PACertificateCapabilities` marks `canUseDeveloperWebsite = false` for Personal Teams and shows a limitation note. Portal never sends free users to the Apple Developer website as the primary recovery path.
- Portal does not hardcode certificate quotas. Apple's answer (for example code `7460`) is the only source; the stored quota state is a cooldown based on that answer, not an assumed limit.
- If Apple refuses an operation for a Personal Team (membership or permission message), `PACertificateErrorHandler` returns `unsupportedAccountCapability` with Apple's sanitized message and the recovery action **Manage Certificates**. Portal does not try to bypass Apple's limits.

## 4. Certificate management interface

**Manage Certificates** is available in Settings › Apple Account Signing (with a row under the certificate section) and from the certificate list itself. The list shows each certificate Apple returns for the selected team:

- Name, type, serial number, creation date (from X.509 when available), expiration date, remaining validity, team, status, local private key availability, whether Portal uses it, and the count/link of apps signed with it.
- Status indicators are set only from reliable data: **Active**, **Expired** (from expiration date), **Revoked** (Apple's status or a confirmed local revocation), **Currently in Use** (account points at this identity and its key is usable and it is not expired/revoked), **Private Key Unavailable** (no usable local key, or key with wrong team), **Renewal Required** (within the last 24 hours before expiry).

The detail view shows all fields plus the local profile expiry and the affected signed apps.

## 5. Creation and revocation workflows

Creation (`PACertificateManager.ensureCertificate`):

1. Read the team's certificate list from Apple (fresh read) and inspect local identities.
2. Resolve an existing usable identity (see section 6). If found, set it as the current certificate and return it.
3. If a valid server certificate exists without a usable local key, explain that it cannot be reused, then continue to creation.
4. Generate an RSA key in a temporary Keychain item, create a PKCS#10 CSR, and send one creation request.
5. Fetch a provisioning profile that includes the new certificate.
6. Write the PEM key and profile to a protected temporary directory and add them through the existing `FR.handleCertificateFiles` path (which stores the certificate pair and protects the files).
7. Point the account at the new identity only after it is saved. If the profile or save step fails, Portal revokes only the certificate that this operation just created.

Revocation (`PACertificateManager.revoke` → `PACertificateRevocationManager.revoke`):

1. The UI shows the confirmation dialog: title **Revoke Certificate?**, message "Applications signed using this certificate may stop working and may need to be signed and installed again. This action cannot be undone."
2. Validate the authenticated session. If the session is invalid, nothing is sent.
3. Read a fresh certificate list. Verify the certificate belongs to the selected team (`teamID` and a match by certificate ID or serial). A mismatch stops the operation.
4. If Apple already lists the certificate as revoked, confirm locally without sending another request.
5. Send one revocation request. A "not found" answer is checked against a fresh list.
6. Read a fresh list and require Apple to show the certificate as revoked or removed. If confirmation fails, report `certificateRevocationFailed` and do not change local state.
7. After confirmation, mark the local `CertificatePair.revoked = true`, keep local files, clear the account's current certificate if it pointed at that identity, and return the signed apps that may be affected. The library already shows a revoked state for those apps. Local deletion is never treated as revocation.

Revoking from Manage Certificates during quota recovery calls the recovery context, which retries certificate creation; the signing screen then resumes the original signing operation.

## 6. Certificate reuse

Before creating anything, `PACertificateStore.resolution` requires all of:

- The certificate belongs to the selected team (`identity.teamID == team.teamID`, and `certificate.teamID` is the team).
- The certificate is not revoked or expired and is development-compatible.
- Portal has a usable local private key for that certificate (`hasPrivateKey`, `isValidKeyPair`, not revoked) and the key is paired with the certificate (public-key fingerprint match plus a sign/verify check where the key is available).
- For signing: no minimum remaining validity beyond "not expired". For automatic renewal: more than the 24-hour renewal window must remain.

A server certificate without a local private key is never reused. Portal clearly says that the private key is unavailable, that it cannot recover or recreate a missing key, and offers import of a `.p12` or revocation to free space. Portal never reconstructs or fabricates keys.

## 7. Private key management and secure storage

- Signing keys are generated as RSA keys in the Keychain (`CertificateIdentity`, existing code). Session/account data is in the Keychain via `SecItemAdd`/`SecItemUpdate` with `kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly`.
- Imported and created temporary key/profile files live in a temporary directory with `FileProtectionType.completeUntilFirstUserAuthentication` and are deleted after use. Exported `.p12` files are written to a protected temporary directory and deleted after sharing.
- Private keys, passwords, session tokens, and export passwords are never written to UserDefaults, unencrypted JSON, logs, analytics, crash reports, or diagnostics. Diagnostics store only dates, sanitized outcomes, and Apple result codes.
- Certificate diagnostics: **Copy Diagnostics** copies an allowlist-based report. `PACertificateErrorHandler.sanitize` removes email addresses, `X-Apple-*`/authorization/cookie headers, password fields, and long base64-like blobs, and caps length at 200 characters.

## 8. Certificate import and export

Import (`PACertificateImportView`, `PACertificateIdentityImportExport`):

- Reads a password-protected `.p12` with `SecPKCS12Import` (memory-only on Mac Catalyst 18+).
- Validates: file is a valid PKCS#12, password correct, identity with private key present, RSA key supported by Zsign, certificate present, key/certificate pair verified, certificate not expired, certificate listed for the selected team in Apple's fresh list, certificate not revoked. A short or wrong password produces a clear `importFailed` message.
- The imported `.p12` plus a freshly fetched provisioning profile are added through `FR.handleCertificateFiles`.

Export (`PACertificateExportView`):

- Available only when Portal has the certificate's usable private key and Apple sent the certificate data. Requires an export password of at least 8 characters.
- `SecItemExport` cannot export PKCS#12 on iOS, so `PAPKCS12Writer` writes the PFX itself: version 3, AuthSafe with one encrypted content info (`pbeWithSHAAnd3-KeyTripleDES-CBC`, 2048 iterations), a `certBag` and a `pkcs8ShroudedKeyBag` inside the encrypted SafeContents, and a PKCS#12 SHA-1 KDF / HMAC-SHA1 MacData. The format is verified in tests against both `SecPKCS12Import` and OpenSSL.
- Only the certificate and its private key are exported. Apple Account passwords, session tokens, and other credentials are never included.

## 9. Automatic renewal behavior

`PACertificateRenewalManager` runs from `AppleAccountSigningManager.generateNewFreeCertificate()`, which is called at launch/foreground and from the background refresh task. `BGTaskScheduler` decides when background work runs; Portal checks again when it opens or returns to the foreground. Background execution is not guaranteed.

- Certificate expiry and profile expiry are evaluated independently. If the certificate has more than 24 hours left but the profile is missing or expires within 24 hours, only the provisioning profile is refreshed; no new certificate is requested.
- If the certificate is expired, expiring within 24 hours, or its expiry is unknown, Portal first tries to reuse another usable identity for the team with a full renewal window, then checks whether Apple's recent quota answer still applies to the unchanged inventory, and only then creates a replacement.
- Creation is requested only when needed. If Apple answers with the certificate limit, the outcome is `quotaBlocked` and the quota state is recorded; repeated background/foreground attempts with the same inventory do not send more creation requests.
- Portal never revokes unrelated certificates automatically. If the user has explicitly enabled **Allow Automatic Renewal to Revoke** for one specific local identity (stored per identity UUID), renewal may revoke only that identity after Apple refuses creation for quota, then tries once more. The toggle is per certificate in its detail view and resets after use.
- The current signing identity stays in place until a replacement exists and is stored. A small interruption marker in UserDefaults records an in-progress renewal without secrets; on the next run the marker is cleared and the flow re-reads Apple's list and local identities first so an already stored identity is reused and creation is not blindly repeated.
- Concurrent renewal runs are refused (`.skipped("already in progress")`), and `PAOperationCoalescer` ensures concurrent certificate requests for the same team share one operation.

## 10. Certificate quota recovery

The old quota alert text is gone. A reached certificate limit is shown as:

- Title: **Certificate Limit Reached**
- Message: "Your Apple Account has reached its development certificate limit. Manage your existing certificates to free up space or reuse an available signing identity."
- Actions: **Manage Certificates** (immediately opens `PAManageCertificatesView`), **Retry**, **Cancel**.

The recovery workflow is: detect Apple's quota error (code `7460` or equivalent message) → refresh the team's certificate list → try reuse → if reuse is impossible, revoke a certificate the user selects (with confirmation) → refresh the server inventory → retry the original creation request → fetch provisioning profiles → resume the original signing operation. The user does not need to restart Portal or sign out. Apple's response remains authoritative; Portal never assumes a fixed quota.

## 11. Error recovery

`PACertificateError` covers quota reached, expired certificate, revoked certificate, missing private key, invalid signing identity, expired authentication, authentication challenge required, developer team unavailable, unsupported account capability, network failure, Apple service unavailable, creation failure, revocation failure, and provisioning profile failure. Each case has a title, a message, and a recovery action (`manageCertificates`, `retry`, `signInAgain`, `importIdentity`, `chooseTeam`, `waitAndRetry`, `none`).

`PACertificateErrorHandler.classify` maps Apple Account stack errors, URL errors, HTTP 5xx, network messages, `7460`, `1100`, `7252`, team errors, and permission errors into these cases. Mutations are never retried automatically after an unconfirmed result: creation and revocation each send one request and confirm with a fresh inventory read.

## 12. Testing

`PortalTests/CertificateTests/` contains a macOS unit-test target (`PortalCertificateTests`, scheme of the same name) that compiles the certificate subsystem with small stubs for app types, and drives it with an in-memory `MockDeveloperBackend`. No test contacts Apple or revokes a real certificate.

Run:

```
xcodebuild test -project Portal.xcodeproj -scheme PortalCertificateTests -destination 'platform=macOS' -derivedDataPath /tmp/PortalCertTests CODE_SIGNING_ALLOWED=NO
```

The 16 tests cover the required scenarios:

1. Free account with no existing certificates (capabilities, no reuse, first creation).
2. Free account with an existing reusable signing identity (no creation, up to date).
3. Free account at its certificate quota (exact title/message, actions, quota block, one creation request, quota history).
4. Paid developer account (individual/organization capabilities, creation confirmed).
5. Certificate exists but private key is unavailable (`Private Key Unavailable` status, not in use, explanation, no reuse).
6. Certificate revocation succeeds (session check, team check, one request, confirmed, local impact).
7. Certificate revocation fails (error, no local change).
8. Certificate creation succeeds after revocation (quota block lifted by changed inventory, retry works).
9. Authentication expires during management (no revocation sent; renewal fails with sign-in action).
10. Internet connection interrupted (network failure on list and creation, one request sent).
11. Provisioning profile expires before the certificate (profile refresh only).
12. Automatic renewal meets quota (quota blocked, no automatic revocation, concurrency guard).
13. Multiple simultaneous signing requests coalesce; inventory reads deduplicate.
14. Signed applications affected by revocation (status and app links).
15. Diagnostics redaction (email, password, token, long blob removed; code and team kept).
16. `.p12` export/import round trip with a real RSA key and self-signed certificate: `SecPKCS12Import` accepts the file and finds the identity, wrong password fails, import validation accepts the matching team list and rejects wrong team or wrong password, short export password refused.

The iOS app target builds with:

```
xcodebuild -project Portal.xcodeproj -scheme Portal -configuration Debug -destination 'generic/platform=iOS' -derivedDataPath /tmp/PortalBuild1 CODE_SIGNING_ALLOWED=NO build
```

## 13. Open-source references and license obligations

Inspected before implementation (for behavior and endpoint compatibility only; no code was copied):

- **AltStore** (https://github.com/altstoreio/AltStore) — AGPL-3.0. Repo cloned to a temporary folder for inspection only; not part of Portal.
- **SideStore** (https://github.com/SideStore/SideStore) — AGPL-3.0 (GitHub API license check, 2026-12-28). Fork of AltStore; inspected through public files.
- **AltSign** (https://github.com/altstoreio/AltSign) — public files were read for Apple development service request shapes. The GitHub API returned 404 for the repository on 2026-12-28; license could not be confirmed. No AltSign code is included in Portal.
- **anisette-v3-server** (https://github.com/Dadoum/anisette-v3-server) — GitHub reports no declared license on 2026-12-28. Only the README and Apple anisette header/endpoint behavior were used as reference; no code is included. Portal's anisette handling was already present in its Apple Account stack.

All certificate management code in Portal was written fresh in Swift using Apple frameworks (Foundation, Security, CryptoKit, CommonCrypto). Because no reference code was copied, no new license obligations are introduced. Endpoint and field names were verified against the inspected repositories: `listAllDevelopmentCerts` (certificate ID, serial number, name, machine name, status, expiration date, certificate content, platform, certificate type), `submitDevelopmentCSR`, `revokeDevelopmentCert` by serial, and a JSON:API certificate delete fallback (`DELETE /services/v1/certificates/<id>?teamId=...`). Apple error codes handled include `7460` (certificate limit), `7252` (wrong platform/not found), and `1100` (session expired).

## 14. Known Apple service limitations and remaining limitations

- **Apple decides quotas.** Free Personal Teams are capped by Apple (historically a small number of development certificates at a time; Portal does not assume a number). Any change must come from Apple's answer.
- **Free accounts cannot use the Apple Developer website.** Portal handles certificate listing, creation, revocation, and profiles through the developer services API so free users do not need the website.
- **`certContent` may be missing.** Some Apple responses do not include the certificate DER. Export requires Apple's certificate data and a local private key; without it Portal reports that the certificate cannot be exported. Dates fall back to the X.509 validity when present, then to Apple's `expirationDate`.
- **No `SecItemExport` PKCS#12 on iOS.** Export uses the hand-written PKCS#12 writer. It supports RSA keys and the standard 3DES/SHA-1 PBE. ECDSA identities cannot be used by Zsign and are rejected for import/export.
- **Background execution is not guaranteed.** `BGTaskScheduler` chooses when to run the refresh; the foreground check is the fallback. Certificates that expire while the app never runs may still expire.
- **UI verification.** The project has no iOS simulator runtime installed on this machine (only tvOS), so the new SwiftUI screens were compiled for iOS but not run interactively. The automated tests run on macOS against the real certificate subsystem with a mock Apple backend.
- **Host-app tests.** The macOS test target compiles the certificate subsystem with small stubs instead of hosting the full iOS app, because the app's `LegacyKit` binary framework does not include a Mac Catalyst slice.
