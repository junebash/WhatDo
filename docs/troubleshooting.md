# Troubleshooting

## Build fails: "No Account for Team A9CHM3ED66" + "No profiles for 'com.junebash.WhatDo'"

Historical entry — root-caused and fixed 2026-07-12; kept because the failure
mode is instructive and the string `A9CHM3ED66` is easy to re-introduce.

Symptom (from `tuist run WhatDo`, `tuist build`, or raw `xcodebuild`):

```
error: No Account for Team "A9CHM3ED66". Add a new account in Accounts settings…
error: No profiles for 'com.junebash.WhatDo' were found… Automatic signing is
disabled and unable to generate a profile.
```

**Root cause:** `DEVELOPMENT_TEAM` was set to `A9CHM3ED66`, which is **not a
team ID** — it is the *name suffix* of the development certificates
("Apple Development: June Bash (A9CHM3ED66)"). The parenthetical in an
`Apple Development:` cert name identifies the certificate, not the team; the
team ID is the cert's **OU** field. The real teams on this machine:

| Team ID | Team | Evidence |
| --- | --- | --- |
| `22X3GA956P` | **June Bash (personal — use this)** | `OU=22X3GA956P, O=June Bash` in every "…(A9CHM3ED66)" dev cert |
| `8WK25CU37Q` | Verifract, LLC (day job) | `OU=8WK25CU37Q, O=Verifract, LLC` in the "…(5XYBAKHRQ4)" cert |

So "No Account for Team A9CHM3ED66" was literally true: no such team exists.

**Why it kept coming back:** selecting the Team by hand in Xcode's
Signing & Capabilities tab "fixed" it by patching the *generated*
`project.pbxproj` — which the next `tuist generate` overwrote from the bad
manifest value. Any fix that doesn't land in `Project.swift` is temporary by
design. (This is Tuist working correctly, not a Tuist problem.)

**The fix:** `DEVELOPMENT_TEAM: "22X3GA956P"` in `Project.swift` (landed
2026-07-12). With that, the Xcode-managed "Mac Team Provisioning Profile: \*"
(minted once, valid ~1 year, lives in
`~/Library/Developer/Xcode/UserData/Provisioning Profiles/`) resolves for
plain CLI builds — no Xcode GUI, no `-allowProvisioningUpdates` needed.

Related facts worth keeping:

- `CODE_SIGN_IDENTITY: "Apple Development"` in `Project.swift` is required:
  Tuist's generated default is ad-hoc (`-`), which can't carry the App-Group
  entitlement (DO-90).
- If the managed profile ever genuinely expires or is deleted, mint a new one
  once with:
  `xcodebuild build -workspace WhatDo.xcworkspace -scheme WhatDo -destination 'platform=macOS,arch=arm64' -allowProvisioningUpdates`
  (needs a signed-in Xcode account session; `just build`/`tuist run` can't
  pass the flag). For a fully headless alternative, xcodebuild accepts App
  Store Connect API keys (`-authenticationKeyPath/-authenticationKeyID/
  -authenticationKeyIssuerID`) — the PapancaTimer repo uses that pattern.
- To find a team ID from certs, read the OU, never the CN suffix:
  `security find-certificate -a -c "Apple Development" -p | openssl x509 -noout -subject`
- SPM (`swift build` / `swift test`) never touches signing, which is why the
  test suite stays green while the app target refuses to build.
