# SideStore startup recovery (v9)

The user confirmed SideStore, rather than LiveContainer, for the December 14
launch crash. Its main image UUID matches the pinned input. The signed bundle ID
is `co.amo.ios.location.2CLB9J3SQB`.

The reported main-thread trap is at image offset `0x198c04`. Static inspection
shows the initializer calling `BuildInfo`'s optional App Group URL getter through
metadata slot `0xe8`, testing for nil, and branching to this exact `brk #1`.
The getter at `0x100c18338` loads the App Group configuration at instance offset
`0x38` and calls `containerURLForSecurityApplicationGroupIdentifier:`.
The normalized offsets and code hashes are in
`evidence/sidestore-startup-crash.json`.

The v8 initializer accepted the original exact bundle ID and the custom delivery
ID with an optional ten-character signing-team suffix. It did **not** accept the
original ID plus that suffix. Consequently, it skipped the missing-group URL
fallback for the exact ID in this crash. v9 accepts both known base IDs with a
strict uppercase-alphanumeric ten-character team suffix. Other apps, malformed
suffixes and other executable versions remain rejected. A failed startup guard
now also prevents the debug UI from installing. No location hooks or automatic
replay start at launch.

SideStore packaging is separate from LiveContainer guest packaging:

```sh
python bump-debug/scripts/package_ipa.py ORIGINAL.ipa BumpLocationDebug.dylib SIDESTORE.ipa --mode sidestore --team-id 2CLB9J3SQB
python bump-debug/scripts/verify_livecontainer_ipa.py ORIGINAL.ipa SIDESTORE.ipa BumpLocationDebug.dylib --mode sidestore --team-id 2CLB9J3SQB
```

This is input for SideStore to sign, not a valid pre-signed installation. It
keeps the original signature load command and unchanged embedded entitlement
blob so the installer can extract the requested permissions before replacing
the invalidated signature. The injected load command invalidates that original
signature. Stale provisioning profiles and CodeResources files are removed.

All bundle IDs, URL schemes and native executable instructions stay original.
Only each Bump bundle's `KEYCHAIN_SHARED_GROUP` configuration is changed to the
specified team's `co.amo.shared-group`. The team comes from the user's crash;
this package is not a universal configuration for other teams. The independent
verifier checks the original entitlement declaration, its retained bytes, every
native payload byte, and each permitted configuration change. The App Group
fallback retains the existing app-private directory; it neither deletes data
nor grants cross-extension sharing.

Upstream sources used to verify re-signing behavior:

* [SideStore ResignAppOperation](https://github.com/SideStore/SideStore/blob/613382511840fe3a8bcbb604eeb16edee492ce8e/SideStore/Core/Operations/PipelineOperations/ResignAppOperation.swift):
  rewrites bundle IDs but does not rewrite the custom `KEYCHAIN_SHARED_GROUP` key.
* [SideSign CodeSignerAPI](https://github.com/SideStore/SideSign/blob/752d1ef602aa792a432ffa1e71646dc1ecf7363c/Sources/CodeSigning/CodeSignerAPI.swift):
  extracts app entitlements and replaces keychain group team prefixes using the
  provisioning profile's team ID.

Diagnostics identify `v9-sidestore-startup` and include the actual main bundle ID
and support decision, without input field contents or credentials. CPU/native
fixture and simulator tests do not execute the proprietary Bump app or reproduce
the user's physical iPad. Successful real-device onboarding and background
execution still require device verification. Existing apps and data should be
kept during this update.
