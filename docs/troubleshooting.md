# Troubleshooting

## `just run-app` / `just build` fails: "No Account for Team A9CHM3ED66" + "No profiles for 'com.junebash.WhatDo'"

Symptom (from `tuist run WhatDo`, `tuist build`, or raw `xcodebuild`):

```
error: No Account for Team "A9CHM3ED66". Add a new account in Accounts settings…
error: No profiles for 'com.junebash.WhatDo' were found… Automatic signing is
disabled and unable to generate a profile.
```

This is **not** a missing account and **not** a `Project.swift` problem — the
signing settings there (`DEVELOPMENT_TEAM: A9CHM3ED66`, `CODE_SIGN_STYLE:
Automatic`, `CODE_SIGN_IDENTITY: Apple Development`) are correct and required:
the explicit identity overrides Tuist's ad-hoc (`-`) default, which cannot
carry the App-Group entitlement (DO-90).

The real cause (first diagnosed 2026-07-12 during DO-90, and it recurs):
**Xcode's team-resolution cache goes stale.** The Team dropdown in the WhatDo
target's Signing & Capabilities tab shows `A9CHM3ED66` in red as "Unknown
Name" even though the Apple ID is signed in and healthy.

Fix, in order:

1. Open Xcode → WhatDo target → **Signing & Capabilities** → click the
   **Team** dropdown and re-select "June Bash" (A9CHM3ED66). That alone
   re-resolves the team. If it still shows red: Xcode → Settings →
   **Accounts** → select the Apple ID → re-verify credentials / "Download
   Manual Profiles".
2. Build once with provisioning updates allowed (neither `just build` nor
   `tuist run` can pass this flag):

   ```sh
   xcodebuild build -workspace WhatDo.xcworkspace -scheme WhatDo \
     -destination 'platform=macOS,arch=arm64' -allowProvisioningUpdates
   ```

3. After the "Mac Team Provisioning Profile" exists again, plain
   `just run-app` works.

Notes:

- The keychain holds Development certificates for teams `A9CHM3ED66` and
  `5XYBAKHRQ4`. Team `22X3GA956P` (Verifract, the day-job team) has
  **Distribution certs only** — automatic signing for local builds will
  always fail under it; don't "fix" the team to that one.
- SPM (`swift build` / `swift test`) never touches signing, which is why the
  test suite stays green while the app target refuses to build.
