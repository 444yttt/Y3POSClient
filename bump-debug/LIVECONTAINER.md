# LiveContainer package with the native identity preserved

The v8 device diagnostic shows `feedEnabled=0`, `installedHooks=0` and an
attached native navigation controller with `children=0` before the debug panel
opens. This excludes an active synthetic location feed or the presented debug
panel as the immediate explanation for that blank screen. It does not establish
why native navigation has no content, or prove the navigation stack is empty.

The standalone signed package changes the bundle/keychain IDs and applies a
12-byte GalaxyApps lookup-key patch. Those changes were intended for standalone
signing. The LiveContainer variant removes that additional difference:

* Preserve every original Info.plist, including bundle identifiers, keychain
  group, App Group and URL schemes.
* Preserve all original main-executable bytes outside the load-command area.
  Do not apply the 12-byte app-recognition patch.
* Add the SafeStartup dylib loader, remove stale signing metadata, and leave
  guest signing to LiveContainer. No Apple-account resource changes are needed.
* Keep manual Start/Resume. No location hooks or saved feed start at boot.

Build with the exact pinned user-supplied decrypted input:

```sh
python bump-debug/scripts/package_ipa.py ORIGINAL.ipa BumpLocationDebug.dylib GUEST.ipa --mode livecontainer
python bump-debug/scripts/verify_livecontainer_ipa.py ORIGINAL.ipa GUEST.ipa BumpLocationDebug.dylib
```

The independent verifier compares every retained archive entry with the original,
and every executable payload byte with the original or the tested dylib input.
It does not certify a valid signature; this package is for LiveContainer, which
patches and signs guests according to its installation and signing mode.

Upstream source examined at
[`5c4900e1`](https://github.com/LiveContainer/LiveContainer/tree/5c4900e1f20d802c043646f55c93c66dcd131db0):

* `LiveContainerSwiftUI/Models/LCAppInfo.m`, `patchExecAndSignIfNeed`: patches
  guest executable and extensions, then signs the app bundle when its signing
  mode requires it.
* `LiveContainer/LCBootstrap.m`: installs guest defaults, keychain and file-manager
  hooks before guest library initializers.
* `LiveContainer/Tweaks/SecItem.m`: remaps keychain access groups. Depending on
  LiveContainer settings, different data containers may share a keychain group.
* `LiveContainer/Tweaks/NSFileManager+GuestHooks.m`: maps app groups into guest
  or shared storage. A separate data container alone does not guarantee isolated
  App Group data.

Do not delete existing data or keychain entries to test this build. Actual Bump
startup/onboarding and this variant in the user's LiveContainer remain untested
on a physical device. If the unchanged original also has the same black screen,
the investigation must include LiveContainer compatibility and retained native
state rather than assuming this identity change is the fix.
