# Native age confirmation and navigation diagnostics (v10)

The user's v9 diagnostic identifies the actual native controller as
`OnboardingLib.AgeViewController`, with a two-character enabled number-pad field,
no first responder, and location hooks/feed disabled. A separate blank-state
diagnostic has no child in the native navigation controller. The age screen is
therefore distinct from the empty native stack; neither diagnostic proves a
backend or navigation root cause.

Static inspection of the pinned executable found:

* `OnboardingAPI.AgeView` stores a callback, question label and age field. It
  has no stored continuation button.
* Its Objective-C `textFieldDidChange` thunk at `0x100537ba8` calls Swift code
  at `0x100537b28`, which checks for text length two and tail-calls `0x10053783c`.
* Its Objective-C `tapButton` action at `0x100537af4` calls that same native
  `0x10053783c` routine. The routine parses the field and calls its existing
  callback. Original native validation and core-service work follow it.
* The AgeViewController field list contains coreService, haptic, disposeBag,
  birthdayView and two meme-specific flags. Its callback forwards the age to
  native validation; the later native handler can complete the age step.

v10 adds an explicitly operated **年齢を確定** button only when both the exact
native AgeViewController and AgeView are attached to the active app window.
The action verifies the Objective-C ABI, retains the original text, ends editing,
and invokes the original `tapButton` implementation. It does not manufacture a
success result, mark onboarding complete, replace the root, or select a native
route. Refreshes never submit. Invalid/secure/disabled fields and detached or
replaced native screens cannot submit; rapid duplicates are suppressed.

This provides a manual retry for a screen whose original design is automatic.
It is **not** proof that the underlying reason for the failed automatic advance
or subsequent empty navigation has been fixed.

Passive observers forward the original native age-edit and root-navigation
methods without modifying their arguments. The journal stores only class names,
input lengths, operation names, uptime and Bump code offsets. No age, phone,
credentials, text contents or location values are recorded. Up to 16 bounded
events persist in a private cache file on a serial writer; native defaults and
their change notifications are not used. A blank navigation stack no longer
sets the debug replay-readiness flag to true.

The UIKit fixture models the exact runtime names and native action ABI. It
checks explicit invocation, input preservation, cooldown, unrelated-screen
exclusion, stale-input rejection, keyboard dismissal, compatibility-surface
layout, panel/route teardown and empty-stack readiness. It does not execute
Bump's core service, real age validation or backend, and cannot certify successful
onboarding on the user's iPad.

Packaging retains the SideStore v9 settings and signing behavior. No user data
is reset. Real-device continuation and the blank-screen root cause still require
the native outcome/transition trace from the user's device.
