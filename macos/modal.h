#pragma once

#import <AppKit/AppKit.h>

/*
 * Shared translucent modal surface and primitives for Shoe's macOS UI
 * (About, Sparkle updater, Agents setup, First-run onboarding).
 *
 * Follows the same concentric continuous-corner grammar as picker.m:
 * 18pt outer panel radius, 0.5pt adaptive hairline borders, monochrome
 * warm-neutral surfaces, SF Pro / SF Mono typography, and a quiet
 * warm-cream ambient glow (#fbf1c7) echoing Shoe's app icon.
 */

#define FOOT_MODAL_RADIUS 24.0
#define FOOT_MODAL_CARD_RADIUS 14.0
#define FOOT_MODAL_BUTTON_RADIUS 12.0

typedef NS_ENUM(NSInteger, FootModalButtonStyle) {
    FootModalButtonPrimary = 0,
    FootModalButtonSecondary,
    FootModalButtonGhost,
};

BOOL modal_is_dark(NSAppearance *appearance);

@interface FootModalSurfaceView : NSVisualEffectView
@end

@interface FootAmbientBackdrop : NSView
@property (nonatomic) BOOL particlesEnabled;
- (void)startAnimating;
- (void)stopAnimating;
@end

@interface FootModalButton : NSButton
+ (instancetype)buttonWithTitle:(NSString *)title
                          style:(FootModalButtonStyle)style
                         target:(id)target
                         action:(SEL)action;
@property (nonatomic) FootModalButtonStyle buttonStyle;
- (void)refreshAppearance;
@end

@interface FootModalCloseButton : NSButton
+ (instancetype)closeButtonWithTarget:(id)target action:(SEL)action;
@end

@interface FootModalCardView : NSView
@end

@interface FootModalPillButton : NSButton
+ (instancetype)pillWithTitle:(NSString *)title target:(id)target action:(SEL)action;
@end

@interface FootModalPanel : NSPanel
@property (nonatomic, readonly) NSView *surface;
@property (nonatomic, copy) void (^onCancel)(void);
@property (nonatomic, readonly) BOOL runningModal;

- (instancetype)initWithWidth:(CGFloat)width;
- (void)centerOverWindow:(NSWindow *)window;
- (void)fitToContent;
- (NSModalResponse)runModalOverWindow:(NSWindow *)window;
- (void)dismissWithResponse:(NSModalResponse)response;
@end

NSView *modal_hairline(void);
NSImageView *modal_icon_view(CGFloat size);
NSStackView *modal_button_row(NSArray<FootModalButton *> *buttons);
