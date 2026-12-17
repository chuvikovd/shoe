#import "app.h"
#import "session-layout.h"
#import "split-view.h"

#define LOG_MODULE "tabs"
#define LOG_ENABLE_DBG 0
#include "log.h"
#include "status.h"
#include "terminal.h"

/*
 * Terminal windows (FootWindow), and their tabs:
 *
 * - Each tab shows the shortcut that selects it (Cmd+1 to Cmd+8, and
 *   Cmd+9 the last one; view.m), as Ghostty's.
 *
 * - Before it, what its terminals' programs say about themselves
 *   (status.h): a dot if one waits for the user, a check mark if one is
 *   done, a cross if one failed, and how far one is that works (a
 *   circle that fills). Nothing of it moves: no animation runs while
 *   foot is idle.
 *
 * - With macos-titlebar-style=tabs (the default), the tab bar is in the
 *   titlebar, next to the window's buttons, and the titlebar has the
 *   terminal's background color, as Ghostty's titlebar tabs; with native,
 *   it's macOS' own, below the titlebar. There's no API for
 *   that: like Ghostty (TitlebarTabsTahoeTerminalWindow.swift), this
 *   moves AppKit's own (private) views of the titlebar, found by their
 *   class names. macOS 26 and later; before, the tab bar stays below the
 *   titlebar. Should a macOS update change those views, the tab bar may
 *   end up below the titlebar again; nothing else depends on it.
 */

@interface FootWindow : NSWindow <NSToolbarDelegate>
- (instancetype)initWithContentRect:(NSRect)rect titlebarTabs:(BOOL)titlebar_tabs;
- (void)relabel;
- (void)setStatus:(enum status_state)state progress:(int)progress toolTip:(NSString *)tip;
- (void)setWaitingState:(enum status_state)state count:(NSUInteger)count detail:(NSString *)detail;
- (void)setTitlebarColor:(NSColor *)color;
@end

static NSToolbarItemIdentifier const title_item = @"io.github.gobijan.shoe.title";
static NSUserInterfaceItemIdentifier const tab_bar_identifier = @"io.github.gobijan.shoe.tab-bar";

/* The window buttons' width, left of the tabs */
#define WINDOW_BUTTONS_WIDTH 70

static void
perform_soon(void (^block)(void))
{
    CFRunLoopPerformBlock(CFRunLoopGetMain(), kCFRunLoopCommonModes, block);
    CFRunLoopWakeUp(CFRunLoopGetMain());
}

/*
 * Shortcuts
 */

static void
relabel(void)
{
    for (NSWindow *window in NSApp.windows) {
        if ([window isKindOfClass:[FootWindow class]])
            [(FootWindow *)window relabel];
    }
}

/* Once back in the run loop, once (e.g. while the tab bar is laid out) */
static void
relabel_soon(void)
{
    static bool pending;
    if (pending)
        return;

    pending = true;
    perform_soon(^{
        pending = false;
        relabel();
    });
}

/*
 * AppKit's views: the first one of class 'name' in 'view' (itself
 * included), or around it
 */

static NSView *
find_view(NSView *view, NSString *name)
{
    if ([NSStringFromClass([view class]) isEqualToString:name])
        return view;

    for (NSView *subview in view.subviews) {
        NSView *found = find_view(subview, name);
        if (found != nil)
            return found;
    }
    return nil;
}

static NSView *
find_superview(NSView *view, NSString *name)
{
    for (NSView *it = view.superview; it != nil; it = it.superview) {
        if ([NSStringFromClass([it class]) isEqualToString:name])
            return it;
    }
    return nil;
}

/* The window's title without tabs (in the toolbar, or titlebar in full screen): it takes no clicks */
@interface FootTitleLabel : NSTextField
@end

@implementation FootTitleLabel

- (NSView *)hitTest:(NSPoint)point
{
    return nil;
}

@end

static FootTitleLabel *
make_title_label(void)
{
    FootTitleLabel *label = [FootTitleLabel labelWithString:@"Shoe"];
    label.font = [NSFont titleBarFontOfSize:0];
    label.alignment = NSTextAlignmentCenter;
    label.lineBreakMode = NSLineBreakByTruncatingTail;
    label.accessibilityElement = NO;
    [label setContentCompressionResistancePriority:NSLayoutPriorityDefaultLow
                                    forOrientation:NSLayoutConstraintOrientationHorizontal];
    return label;
}

/* Tab accessory label: speaks plain-language status to VoiceOver instead of geometric glyphs */
@interface FootTabLabel : NSTextField
@property (nonatomic, copy) NSString *spokenValue;
@end

@implementation FootTabLabel

- (id)accessibilityValue
{
    return self.spokenValue != nil ? self.spokenValue : [super accessibilityValue];
}

@end

/* Quiet titlebar button for Switch Terminal (fixed size + subtle corner status dot) */
@interface FootSwitcherButton : NSButton
@property (nonatomic) BOOL hovered;
@property (nonatomic) NSColor *dotColor;
@property (nonatomic) NSColor *cutoutColor;
@end

@implementation FootSwitcherButton {
    NSTrackingArea *_tracking;
    CALayer *_dot;
}

- (void)updateTrackingAreas
{
    [super updateTrackingAreas];
    if (_tracking != nil)
        [self removeTrackingArea:_tracking];
    _tracking = [[NSTrackingArea alloc]
        initWithRect:self.bounds
             options:(NSTrackingMouseEnteredAndExited | NSTrackingActiveInActiveApp |
                      NSTrackingInVisibleRect)
               owner:self
            userInfo:nil];
    [self addTrackingArea:_tracking];
}

- (void)layout
{
    [super layout];
    if (_dot != nil)
        _dot.frame = [self backingAlignedRect:NSMakeRect(NSWidth(self.bounds) - 9.0, 2.0, 7.0, 7.0)
                                      options:NSAlignAllEdgesNearest];
}

- (void)viewDidChangeEffectiveAppearance
{
    [super viewDidChangeEffectiveAppearance];
    [self refreshAppearance];
}

- (void)viewDidChangeBackingProperties
{
    [super viewDidChangeBackingProperties];
    self.needsLayout = YES;
    [self refreshAppearance];
}

- (void)refreshAppearance
{
    [self.effectiveAppearance performAsCurrentDrawingAppearance:^{
        self.layer.backgroundColor = self.hovered
            ? [NSColor.labelColor colorWithAlphaComponent:0.09].CGColor
            : NSColor.clearColor.CGColor;
        self.contentTintColor = self.hovered ? NSColor.labelColor : NSColor.secondaryLabelColor;

        if (self.dotColor != nil) {
            if (_dot == nil) {
                _dot = [CALayer layer];
                _dot.borderWidth = 1.25;
                _dot.zPosition = 10;
                [self.layer addSublayer:_dot];
            }
            const NSRect r = [self backingAlignedRect:NSMakeRect(NSWidth(self.bounds) - 9.0, 2.0, 7.0, 7.0)
                                              options:NSAlignAllEdgesNearest];
            _dot.frame = r;
            _dot.cornerRadius = NSHeight(r) / 2.0;
            const CGFloat native = self.window.backingScaleFactor > 0
                ? self.window.backingScaleFactor : 2.0;
            _dot.contentsScale = app_backing_scale(native);
            _dot.backgroundColor = self.dotColor.CGColor;
            _dot.borderColor = (self.cutoutColor != nil
                                ? self.cutoutColor : NSColor.windowBackgroundColor).CGColor;
            _dot.hidden = NO;
        } else if (_dot != nil) {
            _dot.hidden = YES;
        }
    }];
}

- (BOOL)acceptsFirstMouse:(NSEvent *)event
{
    return YES;
}

- (BOOL)mouseDownCanMoveWindow
{
    return NO;
}

- (void)mouseDown:(NSEvent *)event
{
    if (switcher_is_open()) {
        NSWindow *target = [self.target isKindOfClass:[NSWindow class]]
            ? (NSWindow *)self.target : self.window;
        [target makeKeyAndOrderFront:nil];
        switcher_close();
        return;
    }
    if (switcher_dismissed_by_event(event))
        return;
    [super mouseDown:event];
}

- (void)mouseEntered:(NSEvent *)event
{
    self.hovered = YES;
    [self refreshAppearance];
}

- (void)mouseExited:(NSEvent *)event
{
    self.hovered = NO;
    [self refreshAppearance];
}

@end

@implementation FootWindow {
    FootTabLabel *_shortcut;
    id _shortcutObserver;

    /* What its terminals' programs say (the most urgent of it) */
    enum status_state _status;
    int _progress;

    /* macos-titlebar-style=tabs */
    BOOL _titlebarTabs;
    FootTitleLabel *_titleLabel;
    FootTitleLabel *_fullScreenTitleLabel;
    NSColor *_titlebarColor;
    id _tabBarObserver;
    BOOL _hasTabBar;

    /* AppKit's views of the tab bar, as moved (they're put back once it's gone) */
    __weak NSView *_tabBarClip;
    __weak NSView *_tabBarAccessory;
    NSArray<NSLayoutConstraint *> *_tabBarConstraints;
    NSLayoutConstraint *_tabBarLeft;
    NSArray<id> *_fullScreenObservers;

    /* Titlebar Switch Terminal button (fixed icon + subtle corner status dot) */
    enum status_state _waitingState;
    NSUInteger _waitingCount;
    NSString *_waitingDetail;
    FootSwitcherButton *_waitingButton;
    NSTitlebarAccessoryViewController *_waitingAccessory;
    BOOL _waitingReady;
}

- (instancetype)initWithContentRect:(NSRect)rect titlebarTabs:(BOOL)titlebar_tabs
{
    self = [super initWithContentRect:rect
                            styleMask:(NSWindowStyleMaskTitled |
                                       NSWindowStyleMaskClosable |
                                       NSWindowStyleMaskMiniaturizable |
                                       NSWindowStyleMaskResizable)
                              backing:NSBackingStoreBuffered
                                defer:NO];
    if (self == nil)
        return nil;

    _shortcut = [FootTabLabel labelWithString:@""];
    _shortcut.font = [NSFont systemFontOfSize:NSFont.smallSystemFontSize];
    [_shortcut setContentCompressionResistancePriority:NSLayoutPriorityWindowSizeStayPut
                                        forOrientation:NSLayoutConstraintOrientationHorizontal];
    self.tab.accessoryView = _shortcut;

    /*
     * Tabs moved with the mouse: nothing tells, but the tab bar lays its
     * tabs out again (as in Ghostty)
     */
    _shortcut.postsFrameChangedNotifications = YES;
    _shortcutObserver = [NSNotificationCenter.defaultCenter
        addObserverForName:NSViewFrameDidChangeNotification
                    object:_shortcut
                     queue:nil
                usingBlock:^(NSNotification *notification) {
                    relabel_soon();
                }];

    if (@available(macOS 26, *)) {
        if (titlebar_tabs)
            [self setUpTitlebarTabs];
    }

    if (!_titlebarTabs)
        [self updateWaitingIndicator];

    return self;
}

- (void)dealloc
{
    [NSNotificationCenter.defaultCenter removeObserver:_shortcutObserver];
    if (_tabBarObserver != nil)
        [NSNotificationCenter.defaultCenter removeObserver:_tabBarObserver];
    for (id observer in _fullScreenObservers)
        [NSNotificationCenter.defaultCenter removeObserver:observer];
}

/* Its shortcut, if it's a tab: Cmd+1 to Cmd+8, and Cmd+9 for the last one */
- (void)relabel
{
    NSArray<NSWindow *> *tabs = self.tabbedWindows;
    const NSUInteger index = tabs.count > 1 ? [tabs indexOfObjectIdenticalTo:self] : NSNotFound;

    NSString *text = @"";
    if (index != NSNotFound) {
        if (index < 8)
            text = [NSString stringWithFormat:@"⌘%lu", (unsigned long)index + 1];
        else if (index == tabs.count - 1)
            text = @"⌘9";
    }

    NSColor *color = self.isKeyWindow ? NSColor.labelColor : NSColor.secondaryLabelColor;

    /* The status, before it (tabs only: a window alone has no place for it) */
    NSString *sign = nil;
    NSString *sign_label = nil;
    NSColor *sign_color = color;
    if (tabs.count > 1) {
        switch (_status) {
        case STATUS_BLOCKED:
            sign = @"●";
            sign_label = @"Waiting for input";
            sign_color = NSColor.systemOrangeColor;
            break;
        case STATUS_ERROR:
            sign = @"✕";
            sign_label = @"Error";
            sign_color = NSColor.systemRedColor;
            break;
        case STATUS_DONE:
            sign = @"✓";
            sign_label = @"Done";
            sign_color = NSColor.systemGreenColor;
            break;
        case STATUS_WORKING:
            sign = _progress < 0 ? @"◌" : _progress < 25 ? @"○" : _progress < 50 ? @"◔"
                 : _progress < 75 ? @"◑" : _progress < 100 ? @"◕" : @"●";
            sign_label = _progress >= 0
                ? [NSString stringWithFormat:@"Working %d%%", _progress] : @"Working";
            break;
        case STATUS_IDLE:
        case STATUS_NONE:
            break;
        }
    }

    NSMutableAttributedString *label = [[NSMutableAttributedString alloc] init];
    NSFont *font = [NSFont systemFontOfSize:NSFont.smallSystemFontSize];
    if (sign != nil) {
        [label appendAttributedString:[[NSAttributedString alloc]
            initWithString:text.length > 0 ? [sign stringByAppendingString:@" "] : sign
                attributes:@{NSForegroundColorAttributeName: sign_color,
                             NSFontAttributeName: font}]];
    }
    [label appendAttributedString:[[NSAttributedString alloc]
        initWithString:text
            attributes:@{NSForegroundColorAttributeName: color, NSFontAttributeName: font}]];

    if (![_shortcut.attributedStringValue isEqualToAttributedString:label])
        _shortcut.attributedStringValue = label;

    /* Readable spoken value so VoiceOver does not read raw geometric shapes */
    NSMutableArray<NSString *> *ax = [NSMutableArray array];
    if (sign_label != nil) {
        [ax addObject:_shortcut.toolTip.length > 0
            ? [NSString stringWithFormat:@"%@: %@", sign_label, _shortcut.toolTip] : sign_label];
    }
    if (text.length > 0)
        [ax addObject:text];
    NSString *spoken = ax.count > 0 ? [ax componentsJoinedByString:@", "] : nil;
    _shortcut.spokenValue = spoken;
    _shortcut.accessibilityLabel = spoken;
}

- (void)setStatus:(enum status_state)state progress:(int)progress toolTip:(NSString *)tip
{
    const BOOL tip_changed = !(tip == _shortcut.toolTip || [tip isEqualToString:_shortcut.toolTip]);
    if (tip_changed)
        _shortcut.toolTip = tip;

    if (state == _status && progress == _progress && !tip_changed)
        return;

    _status = state;
    _progress = progress;
    [self relabel];
}

- (void)becomeKeyWindow
{
    [super becomeKeyWindow];
    relabel_soon();
}

- (void)resignKeyWindow
{
    [super resignKeyWindow];
    relabel_soon();
}

- (void)close
{
    [super close];
    relabel_soon();
}

- (void)mergeAllWindows:(id)sender
{
    [super mergeAllWindows:sender];
    relabel_soon();
}

/*
 * Move Tab Left and Right (Window menu, Cmd+Option+Shift+[ and ]): the
 * tab changes places with its neighbor; not past the ends. Taken out of
 * the group first: inserted as it is, the tab bar would keep its old
 * place's title and shortcut. AppKit selects the neighbor meanwhile: the
 * tab is selected again.
 */
- (void)moveTabBy:(NSInteger)offset
{
    NSWindowTabGroup *group = self.tabGroup;
    NSArray<NSWindow *> *tabs = self.tabbedWindows;
    const NSUInteger index = [tabs indexOfObjectIdenticalTo:self];
    const NSInteger to = (NSInteger)index + offset;

    if (group == nil || index == NSNotFound || to < 0 || to >= (NSInteger)tabs.count) {
        NSBeep();
        return;
    }

    const BOOL key = self.isKeyWindow;
    [group removeWindow:self];
    [group insertWindow:self atIndex:to];
    group.selectedWindow = self;
    if (key)
        [self makeKeyWindow];

    relabel_soon();
    session_layout_changed();
    app_run_hooks();
}

- (void)moveTabLeft:(id)sender   { [self moveTabBy:-1]; }
- (void)moveTabRight:(id)sender  { [self moveTabBy:1]; }

/* Without tabs, programs get the keys */
- (BOOL)validateMenuItem:(NSMenuItem *)item
{
    if (item.action == @selector(moveTabLeft:) || item.action == @selector(moveTabRight:))
        return self.tabbedWindows.count > 1;
    return [super validateMenuItem:item];
}

/*
 * AppKit asks each window that's shown, whenever one is ordered out
 * (a menu that closes, too). With tabs in a state it doesn't expect (a
 * tab bar without a selected tab), that's an exception: nothing catches
 * it where a menu is closed for foot (e.g. another application is
 * activated), and foot would be gone.
 */
- (BOOL)isOnActiveSpace
{
    @try {
        return [super isOnActiveSpace];
    } @catch (NSException *exception) {
        LOG_WARN("AppKit's tabs: %s", exception.reason.UTF8String);
        return YES;
    }
}

/*
 * macos-titlebar-style=tabs
 */

- (void)setUpTitlebarTabs API_AVAILABLE(macos(26))
{
    _titlebarTabs = YES;

    /*
     * The tabs have the titles. Without tabs, the toolbar has it (or our
     * titlebar label in full screen, when the toolbar is hidden): in the
     * middle, as usual (a window's own title would be on the left, over
     * the Switch Terminal button)
     */
    self.titleVisibility = NSWindowTitleHidden;

    _titleLabel = make_title_label();
    _fullScreenTitleLabel = make_title_label();
    _fullScreenTitleLabel.translatesAutoresizingMaskIntoConstraints = NO;
    _fullScreenTitleLabel.hidden = YES;

    /*
     * Its own: AppKit keeps toolbars with the same identifier alike (e.g.
     * shown or not), and this one isn't shown in full screen without tabs
     */
    NSToolbar *toolbar = [[NSToolbar alloc] initWithIdentifier:
        [@"io.github.gobijan.shoe.toolbar." stringByAppendingString:NSUUID.UUID.UUIDString]];
    toolbar.delegate = self;
    toolbar.centeredItemIdentifiers = [NSSet setWithObject:title_item];
    toolbar.allowsUserCustomization = NO;
    self.toolbar = toolbar;
    self.toolbarStyle = NSWindowToolbarStyleUnifiedCompact;

    /* The titlebar and the terminal are one (same color) */
    self.titlebarSeparatorStyle = NSTitlebarSeparatorStyleNone;

    /* Before the window changes, so that it doesn't change twice */
    __weak FootWindow *weak_self = self;
    NSNotificationCenter *center = NSNotificationCenter.defaultCenter;
    _fullScreenObservers = @[
        [center addObserverForName:NSWindowWillEnterFullScreenNotification
                            object:self queue:nil usingBlock:^(NSNotification *n) {
                                [weak_self updateToolbarInFullScreen:YES];
                            }],
        [center addObserverForName:NSWindowDidEnterFullScreenNotification
                            object:self queue:nil usingBlock:^(NSNotification *n) {
                                [weak_self updateToolbar];
                                [weak_self updateTitlebar];
                                [weak_self updateWaitingIndicator];
                            }],
        [center addObserverForName:NSWindowWillExitFullScreenNotification
                            object:self queue:nil usingBlock:^(NSNotification *n) {
                                [weak_self updateToolbarInFullScreen:NO];
                            }],
        [center addObserverForName:NSWindowDidExitFullScreenNotification
                            object:self queue:nil usingBlock:^(NSNotification *n) {
                                [weak_self updateToolbar];
                                [weak_self updateTitlebar];
                                [weak_self updateWaitingIndicator];
                            }],
    ];
}

/*
 * In full screen, the toolbar is there for the tabs only: without them,
 * it'd be a bar with nothing in it. The titlebar is then as usual in full
 * screen (shown with the menu bar), with our centered title label so it
 * stays clear of the Switch Terminal button next to the window buttons.
 */
- (void)updateToolbar
{
    [self updateToolbarInFullScreen:(self.styleMask & NSWindowStyleMaskFullScreen) != 0];
}

- (void)updateToolbarInFullScreen:(BOOL)full_screen
{
    if (!_titlebarTabs)
        return;

    const BOOL visible = !full_screen || _hasTabBar;

    if (self.toolbar.visible != visible)
        self.toolbar.visible = visible;

    const BOOL custom_title = [self updateFullScreenTitle:full_screen];
    const NSWindowTitleVisibility title = (visible || custom_title)
        ? NSWindowTitleHidden : NSWindowTitleVisible;
    if (self.titleVisibility != title)
        self.titleVisibility = title;
}

- (BOOL)updateFullScreenTitle:(BOOL)full_screen
{
    if (!_titlebarTabs || _fullScreenTitleLabel == nil)
        return NO;

    const BOOL show = full_screen && !_hasTabBar;
    if (!show) {
        _fullScreenTitleLabel.hidden = YES;
        if (_fullScreenTitleLabel.superview != nil)
            [_fullScreenTitleLabel removeFromSuperview];
        return NO;
    }

    NSView *titlebar = [self titlebarView];
    if (titlebar == nil) {
        _fullScreenTitleLabel.hidden = YES;
        return NO;
    }

    if (_fullScreenTitleLabel.superview != titlebar) {
        [_fullScreenTitleLabel removeFromSuperview];
        [titlebar addSubview:_fullScreenTitleLabel];

        NSLayoutConstraint *centerX = [_fullScreenTitleLabel.centerXAnchor
            constraintEqualToAnchor:titlebar.centerXAnchor];
        centerX.priority = NSLayoutPriorityDefaultLow - 1;
        [NSLayoutConstraint activateConstraints:@[
            centerX,
            [_fullScreenTitleLabel.centerYAnchor constraintEqualToAnchor:titlebar.centerYAnchor],
            [_fullScreenTitleLabel.leftAnchor
                constraintGreaterThanOrEqualToAnchor:titlebar.leftAnchor
                                            constant:[self tabBarLeftOffset] + 10],
            [_fullScreenTitleLabel.rightAnchor
                constraintLessThanOrEqualToAnchor:titlebar.rightAnchor
                                         constant:-12],
        ]];
    }
    _fullScreenTitleLabel.appearance = self.appearance;
    _fullScreenTitleLabel.hidden = NO;
    return YES;
}

- (void)setTitle:(NSString *)title
{
    [super setTitle:title];

    /* Not empty: NSToolbar removes items without a size */
    _titleLabel.stringValue = title.length > 0 ? title : @" ";
    _fullScreenTitleLabel.stringValue = title != nil ? title : @"";
}

- (NSArray<NSToolbarItemIdentifier> *)toolbarAllowedItemIdentifiers:(NSToolbar *)toolbar
{
    return @[title_item, NSToolbarFlexibleSpaceItemIdentifier];
}

- (NSArray<NSToolbarItemIdentifier> *)toolbarDefaultItemIdentifiers:(NSToolbar *)toolbar
{
    return @[NSToolbarFlexibleSpaceItemIdentifier, title_item, NSToolbarFlexibleSpaceItemIdentifier];
}

- (NSToolbarItem *)toolbar:(NSToolbar *)toolbar
     itemForItemIdentifier:(NSToolbarItemIdentifier)identifier
 willBeInsertedIntoToolbar:(BOOL)flag
{
    if (![identifier isEqualToString:title_item])
        return nil;

    NSToolbarItem *item = [[NSToolbarItem alloc] initWithItemIdentifier:identifier];
    item.view = _titleLabel;
    item.visibilityPriority = NSToolbarItemVisibilityPriorityUser;
    item.enabled = NO;
    item.bordered = NO;     /* No glass around it */
    return item;
}

- (void)becomeMainWindow
{
    [super becomeMainWindow];
    _titleLabel.textColor = NSColor.labelColor;
    _fullScreenTitleLabel.textColor = NSColor.labelColor;

    /* Only the main window of the tabs has the tab bar */
    if (_titlebarTabs) {
        [self updateToolbar];
        [self setUpTabBar];
        [self updateTitlebar];
        [self updateWaitingIndicator];
    }
}

/* Its titlebar is there once it's shown */
- (void)orderWindow:(NSWindowOrderingMode)place relativeTo:(NSInteger)other
{
    [super orderWindow:place relativeTo:other];

    if (_titlebarTabs && place != NSWindowOut) {
        __weak FootWindow *weak_self = self;
        perform_soon(^{
            [weak_self updateToolbar];
            [weak_self updateTitlebar];
            [weak_self updateWaitingIndicator];
        });
    }
}

- (void)resignMainWindow
{
    [super resignMainWindow];
    _titleLabel.textColor = NSColor.secondaryLabelColor;
    _fullScreenTitleLabel.textColor = NSColor.secondaryLabelColor;
}

/* The view in the titlebar (out of the window, in full screen) */
- (NSView *)titlebarView
{
    NSView *frame = self.contentView;
    while (frame.superview != nil)
        frame = frame.superview;

    if (frame == nil || ![frame respondsToSelector:NSSelectorFromString(@"titlebarView")])
        return nil;

    id view = [frame valueForKey:@"titlebarView"];
    return [view isKindOfClass:[NSView class]] ? view : nil;
}

- (BOOL)isTabBar:(NSTitlebarAccessoryViewController *)controller
{
    if (controller.identifier != nil)
        return [controller.identifier isEqualToString:tab_bar_identifier];

    if (find_view(controller.view, @"NSTabBar") != nil)
        return YES;

    /* A new tab's: empty at first, the tab bar comes later */
    return controller.layoutAttribute == NSLayoutAttributeBottom &&
        [NSStringFromClass([controller.view class]) isEqualToString:@"NSView"] &&
        controller.view.subviews.count == 0;
}

/* AppKit adds the tab bar as an accessory, below the titlebar */
- (void)addTitlebarAccessoryViewController:(NSTitlebarAccessoryViewController *)controller
{
    if (!_titlebarTabs || ![self isTabBar:controller]) {
        [super addTitlebarAccessoryViewController:controller];
        return;
    }

    controller.identifier = tab_bar_identifier;
    [self forgetTabBar];

    /* In full screen, the toolbar is back for it */
    _hasTabBar = YES;
    [self updateToolbar];

    /* Before it's added (an exception otherwise) */
    controller.layoutAttribute = NSLayoutAttributeRight;
    [super addTitlebarAccessoryViewController:controller];

    /* Once it's laid out */
    __weak FootWindow *weak_self = self;
    perform_soon(^{
        [weak_self setUpTabBar];
    });
}

- (void)removeTitlebarAccessoryViewControllerAtIndex:(NSInteger)index
{
    NSArray<NSTitlebarAccessoryViewController *> *controllers = self.titlebarAccessoryViewControllers;
    const BOOL tab_bar = _titlebarTabs && index >= 0 && (NSUInteger)index < controllers.count &&
        [self isTabBar:controllers[index]];

    /* AppKit's views as they were (they may stay, e.g. in full screen) */
    if (tab_bar)
        [self restoreTabBarViews];

    [super removeTitlebarAccessoryViewControllerAtIndex:index];

    if (tab_bar) {
        [self forgetTabBar];
        _hasTabBar = NO;
        _titleLabel.alphaValue = 1.;
        [self updateToolbar];
        [self updateTitlebar];
    }
}

- (void)restoreTabBarViews
{
    [NSLayoutConstraint deactivateConstraints:_tabBarConstraints];
    _tabBarConstraints = nil;
    _tabBarLeft = nil;

    _tabBarClip.translatesAutoresizingMaskIntoConstraints = YES;
    _tabBarAccessory.translatesAutoresizingMaskIntoConstraints = YES;
    _tabBarClip = nil;
    _tabBarAccessory = nil;
}

- (void)forgetTabBar
{
    if (_tabBarObserver != nil)
        [NSNotificationCenter.defaultCenter removeObserver:_tabBarObserver];
    _tabBarObserver = nil;
}

#define SWITCHER_BUTTON_WIDTH 26

- (CGFloat)tabBarLeftOffset
{
    return WINDOW_BUTTONS_WIDTH + 14 + SWITCHER_BUTTON_WIDTH + 2;
}

/*
 * The tab bar, moved into the titlebar: its container fills the
 * toolbar, right of the window buttons. Again whenever AppKit lays it
 * out anew (e.g. the appearance changed), which may undo it.
 */
- (void)setUpTabBar
{
    if (!_titlebarTabs || _tabBarObserver != nil)
        return;

    NSView *titlebar = [self titlebarView];
    NSView *tab_bar = titlebar != nil ? find_view(titlebar, @"NSTabBar") : nil;
    if (tab_bar == nil)
        return;

    _titleLabel.alphaValue = 0.;

    /* macOS 26: a clip view; 27: a container view */
    NSView *clip = find_superview(tab_bar, @"NSTitlebarAccessoryClipView");
    if (clip == nil)
        clip = find_superview(tab_bar, @"NSTitlebarAccessoryContainerView");
    NSView *accessory = clip.subviews.firstObject;
    NSView *toolbar = find_view(titlebar, @"NSToolbarView");
    if (clip == nil || accessory == nil || toolbar == nil) {
        LOG_WARN("titlebar tabs: AppKit's titlebar isn't as expected");
        return;
    }

    /* As high as its new tab button (else it's stretched) */
    NSView *new_tab = find_view(titlebar, @"NSTabBarNewTabButton");
    if (new_tab != nil)
        [tab_bar setFrameSize:NSMakeSize(NSWidth(tab_bar.frame), NSWidth(new_tab.frame))];

    [self restoreTabBarViews];

    clip.translatesAutoresizingMaskIntoConstraints = NO;
    accessory.translatesAutoresizingMaskIntoConstraints = NO;
    _tabBarClip = clip;
    _tabBarAccessory = accessory;

    _tabBarLeft = [clip.leftAnchor constraintEqualToAnchor:toolbar.leftAnchor
                                                  constant:[self tabBarLeftOffset]];
    _tabBarConstraints = @[
        _tabBarLeft,
        [clip.rightAnchor constraintEqualToAnchor:toolbar.rightAnchor],
        [clip.topAnchor constraintEqualToAnchor:toolbar.topAnchor constant:2],
        [clip.heightAnchor constraintEqualToAnchor:toolbar.heightAnchor],
        [accessory.leftAnchor constraintEqualToAnchor:clip.leftAnchor],
        [accessory.rightAnchor constraintEqualToAnchor:clip.rightAnchor],
        [accessory.topAnchor constraintEqualToAnchor:clip.topAnchor],
        [accessory.heightAnchor constraintEqualToAnchor:clip.heightAnchor],
    ];
    [NSLayoutConstraint activateConstraints:_tabBarConstraints];

    clip.needsLayout = YES;
    accessory.needsLayout = YES;

    [self updateTitlebar];

    __weak FootWindow *weak_self = self;
    tab_bar.postsFrameChangedNotifications = YES;
    _tabBarObserver = [NSNotificationCenter.defaultCenter
        addObserverForName:NSViewFrameDidChangeNotification
                    object:tab_bar
                     queue:nil
                usingBlock:^(NSNotification *notification) {
                    [weak_self forgetTabBar];
                    perform_soon(^{
                        [weak_self setUpTabBar];
                    });
                }];
}

/* The titlebar has the terminal's background color, and appearance */
- (void)setTitlebarColor:(NSColor *)color
{
    if (!_titlebarTabs || [color isEqual:_titlebarColor])
        return;

    _titlebarColor = color;

    CGFloat r, g, b, a;
    [[color colorUsingColorSpace:NSColorSpace.sRGBColorSpace] getRed:&r green:&g blue:&b alpha:&a];
    const BOOL light = .299 * r + .587 * g + .114 * b > .5;
    self.appearance = [NSAppearance appearanceNamed:
        light ? NSAppearanceNameAqua : NSAppearanceNameDarkAqua];
    _fullScreenTitleLabel.appearance = self.appearance;

    [self updateTitlebar];
    if (_waitingButton != nil) {
        _waitingButton.appearance = self.appearance;
        _waitingButton.cutoutColor = color;
        [_waitingButton refreshAppearance];
    }
}

- (void)updateTitlebar
{
    if (!_titlebarTabs || _titlebarColor == nil)
        return;

    NSView *titlebar = [self titlebarView];
    if (titlebar == nil)
        return;

    titlebar.wantsLayer = YES;
    titlebar.layer.backgroundColor = _titlebarColor.CGColor;

    NSView *container = find_superview(titlebar, @"NSTitlebarContainerView");
    if (container == nil)
        container = titlebar;

    /* It has a color of its own */
    find_view(container, @"NSTitlebarBackgroundView").hidden = YES;

    /* macOS 27: the tab bar's glass is less opaque (AppKit resets it, e.g. with a new tab) */
    if (@available(macOS 27, *)) {
        __weak NSView *weak_container = container;
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 50 * NSEC_PER_MSEC), dispatch_get_main_queue(), ^{
            NSView *glass = find_view(weak_container, @"NSSubduedGlassEffectView");
            glass.subviews.firstObject.alphaValue = .5;
        });
    }
}

- (void)waitingButtonPressed:(id)sender
{
    switcher_toggle();
}

- (void)setWaitingState:(enum status_state)state count:(NSUInteger)count detail:(NSString *)detail
{
    const BOOL same_detail = (_waitingDetail == detail) ||
        (_waitingDetail != nil && [detail isEqualToString:_waitingDetail]);
    if (_waitingReady && _waitingState == state && _waitingCount == count && same_detail)
        return;

    _waitingState = state;
    _waitingCount = count;
    _waitingDetail = [detail copy];
    [self updateWaitingIndicator];
}

- (void)updateWaitingIndicator
{
    if (_waitingButton == nil) {
        FootSwitcherButton *btn = [[FootSwitcherButton alloc] init];
        btn.title = @"";
        btn.target = self;
        btn.action = @selector(waitingButtonPressed:);
        btn.bordered = NO;
        btn.wantsLayer = YES;
        btn.layer.cornerRadius = 11;
        btn.layer.masksToBounds = YES;
        btn.refusesFirstResponder = YES;
        btn.translatesAutoresizingMaskIntoConstraints = NO;

        NSImage *img = [NSImage imageWithSystemSymbolName:@"square.stack"
                                 accessibilityDescription:@"Switch Terminal"];
        NSImageSymbolConfiguration *cfg =
            [NSImageSymbolConfiguration configurationWithPointSize:12.5 weight:NSFontWeightMedium];
        btn.image = [img imageWithSymbolConfiguration:cfg];
        btn.imagePosition = NSImageOnly;
        _waitingButton = btn;
    }

    const BOOL waiting = _waitingCount > 0 && _waitingState != STATUS_NONE;
    if (waiting) {
        NSColor *color = NSColor.systemOrangeColor;
        switch (_waitingState) {
        case STATUS_BLOCKED: color = NSColor.systemOrangeColor; break;
        case STATUS_ERROR:   color = NSColor.systemRedColor; break;
        case STATUS_DONE:    color = NSColor.systemGreenColor; break;
        default: break;
        }
        _waitingButton.dotColor = color;
        _waitingButton.toolTip = _waitingDetail.length > 0
            ? [NSString stringWithFormat:@"Switch Terminal (⌘P) · %@", _waitingDetail]
            : @"Switch Terminal (⌘P)";
        _waitingButton.accessibilityLabel = _waitingDetail.length > 0
            ? [NSString stringWithFormat:@"Switch Terminal, %@", _waitingDetail]
            : @"Switch Terminal";
        _waitingButton.accessibilityHelp = @"⌘P";
    } else {
        _waitingButton.dotColor = nil;
        _waitingButton.toolTip = @"Switch Terminal (⌘P)";
        _waitingButton.accessibilityLabel = @"Switch Terminal";
        _waitingButton.accessibilityHelp = @"⌘P";
    }
    _waitingButton.appearance = self.appearance;
    _waitingButton.cutoutColor = _titlebarColor;
    [_waitingButton refreshAppearance];

    if (_titlebarTabs) {
        NSView *titlebar = [self titlebarView];
        if (titlebar == nil)
            return;

        if (_waitingButton.superview != titlebar) {
            [_waitingButton removeFromSuperview];
            [titlebar addSubview:_waitingButton];
            [NSLayoutConstraint activateConstraints:@[
                [_waitingButton.leftAnchor constraintEqualToAnchor:titlebar.leftAnchor
                                                          constant:WINDOW_BUTTONS_WIDTH + 14],
                [_waitingButton.centerYAnchor constraintEqualToAnchor:titlebar.centerYAnchor],
                [_waitingButton.widthAnchor constraintEqualToConstant:SWITCHER_BUTTON_WIDTH],
                [_waitingButton.heightAnchor constraintEqualToConstant:22],
            ]];
        }
        _waitingButton.hidden = NO;
    } else {
        if (_waitingAccessory == nil) {
            NSView *wrap = [[NSView alloc] initWithFrame:NSMakeRect(0, 0, SWITCHER_BUTTON_WIDTH + 12, 28)];
            [_waitingButton removeFromSuperview];
            [wrap addSubview:_waitingButton];
            [NSLayoutConstraint activateConstraints:@[
                [_waitingButton.centerYAnchor constraintEqualToAnchor:wrap.centerYAnchor],
                [_waitingButton.leadingAnchor constraintEqualToAnchor:wrap.leadingAnchor constant:4],
                [_waitingButton.trailingAnchor constraintEqualToAnchor:wrap.trailingAnchor constant:-8],
                [_waitingButton.widthAnchor constraintEqualToConstant:SWITCHER_BUTTON_WIDTH],
                [_waitingButton.heightAnchor constraintEqualToConstant:22],
            ]];

            NSTitlebarAccessoryViewController *acc = [[NSTitlebarAccessoryViewController alloc] init];
            acc.view = wrap;
            acc.layoutAttribute = NSLayoutAttributeRight;
            _waitingAccessory = acc;
            [self addTitlebarAccessoryViewController:acc];
        }
        _waitingButton.hidden = NO;
    }
    _waitingReady = YES;
}

@end

/*
 * Interface (app.h)
 */

NSWindow *
tabs_window_create(NSRect content_rect, bool titlebar_tabs)
{
    return [[FootWindow alloc] initWithContentRect:content_rect titlebarTabs:titlebar_tabs];
}

void
tabs_window_set_status(NSWindow *window, int state, int progress, NSString *tip)
{
    if ([window isKindOfClass:[FootWindow class]])
        [(FootWindow *)window setStatus:state progress:progress toolTip:tip];
}

void
tabs_window_set_waiting(NSWindow *window, int state, NSUInteger count, NSString *detail)
{
    if ([window isKindOfClass:[FootWindow class]])
        [(FootWindow *)window setWaitingState:state count:count detail:detail];
}

void
tabs_window_colors_changed(struct wl_window *win)
{
    NSWindow *window = (__bridge NSWindow *)win->nswindow;
    FootSplitView *splits = (__bridge FootSplitView *)win->splits;
    if (![window isKindOfClass:[FootWindow class]] || splits == nil || splits.focused != win)
        return;

    const struct terminal *term = win->term;
    const uint32_t bg = term->colors.bg;
    const bool transparent = term->colors.alpha < 0xffff && !win->is_fullscreen;

    [(FootWindow *)window setTitlebarColor:[NSColor
        colorWithSRGBRed:((bg >> 16) & 0xff) / 255.
                   green:((bg >> 8) & 0xff) / 255.
                    blue:(bg & 0xff) / 255.
                   alpha:transparent ? term->colors.alpha / 65535. : 1.]];
}
