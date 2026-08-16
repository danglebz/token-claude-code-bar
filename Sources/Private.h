// Declarations only — these are real AppKit methods that Apple never made
// public. Declaring them here lets Swift emit an ordinary objc_msgSend; the
// implementations already live in AppKit at runtime, so nothing extra links.
//
// Verified present on macOS 26.6.1 (Tahoe) via -[NSObject respondsToSelector:].

#import <AppKit/AppKit.h>

@interface NSTouchBarItem (TokenBarPrivate)
+ (void)addSystemTrayItem:(NSTouchBarItem *)item;
+ (void)removeSystemTrayItem:(NSTouchBarItem *)item;
@end

@interface NSTouchBar (TokenBarPrivate)
+ (void)presentSystemModalTouchBar:(NSTouchBar *)touchBar
                         placement:(long long)placement
          systemTrayItemIdentifier:(NSTouchBarItemIdentifier)identifier;
+ (void)dismissSystemModalTouchBar:(NSTouchBar *)touchBar;
+ (void)minimizeSystemModalTouchBar:(NSTouchBar *)touchBar;
@end
