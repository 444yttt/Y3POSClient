#import <UIKit/UIKit.h>

NS_ASSUME_NONNULL_BEGIN
FOUNDATION_EXPORT void BLDRefreshOnboardingControls(UIWindow * _Nullable window, BOOL panelPresented);
FOUNDATION_EXPORT BOOL BLDHasNativeContent(UIWindow *window);
FOUNDATION_EXPORT void BLDObserveStartupScreen(UIWindow *window, BOOL hasContent, BOOL onboarding);
FOUNDATION_EXPORT NSArray<NSString *> *BLDOnboardingDiagnostics(void);
NS_ASSUME_NONNULL_END
