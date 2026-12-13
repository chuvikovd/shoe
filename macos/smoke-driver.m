/*
 * The smoke test's driver (macos/smoke-test.py): loaded into foot with
 * DYLD_INSERT_LIBRARIES, it runs the menu actions the test asks for,
 * on the first terminal window. No keystrokes, and no window needs to
 * be key: what the test does doesn't depend on what the user does
 * meanwhile.
 *
 * The test writes an action's selector (e.g. "splitRight:") to
 * $FOOT_SMOKE_DIR/action; it's removed once performed. Actions go to
 * the first terminal window that's shown (its selected tab, or its first
 * pane). "windows" (not a selector) writes the terminal windows that are
 * shown to $FOOT_SMOKE_DIR/windows instead, as JSON, each tab a window:
 * their tabs, and how many panes each has; the tabs' numbers, left to
 * right ("order"), and the selected one's ("selected").
 * "dragSelection" drags a selection in the first pane, beyond its top
 * and bottom edges and back, again and again (the events are the
 * view's only, not the system's), and creates $FOOT_SMOKE_DIR/dragged
 * when it's done. "palette TEXT" opens the command palette (View >
 * Command Palette), types TEXT there, and presses Return. "optionClick
 * PERCENT" clicks in the first pane's first row, that far from the left,
 * with Option; "commandClick PERCENT" with Command.
 *
 * Menus that pop up (e.g. Shell > Open Port of's) would wait for the
 * mouse: they aren't shown here. Their items' titles are written to
 * $FOOT_SMOKE_DIR/menu instead (JSON), and "menu TITLE" chooses one of
 * the last one's. "sheet" writes the window's sheet to
 * $FOOT_SMOKE_DIR/sheet: its "texts" and its "buttons" titles (none:
 * an empty object); "sheetText TEXT" fills in its text field, and
 * "sheetButton TITLE" presses a button. "modal" and "modalButton TITLE"
 * are that for the application's modal window (an alert that isn't a
 * sheet), in $FOOT_SMOKE_DIR/modal.
 */

#import <AppKit/AppKit.h>

#include <objc/runtime.h>
#include <stdio.h>
#include <stdlib.h>

static NSString *action_path;

/* The menu that would have popped up last */
static NSMenu *shown_menu;

/* A drag's information, as far as a pane asks it: what's dragged */
@interface SmokeDrop : NSObject
@property NSPasteboard *draggingPasteboard;
@end

@implementation SmokeDrop
@end

/* (At once: the test may read the file at any time) */
static void
write_json(NSString *name, id object)
{
    NSData *json = [NSJSONSerialization dataWithJSONObject:object options:0 error:nil];
    NSString *dir = action_path.stringByDeletingLastPathComponent;
    NSString *tmp = [dir stringByAppendingPathComponent:[name stringByAppendingString:@".tmp"]];
    [json writeToFile:tmp atomically:NO];
    rename(tmp.fileSystemRepresentation,
           [dir stringByAppendingPathComponent:name].fileSystemRepresentation);
}

/* What a sheet has: its labels' texts, its buttons, and its text field (to type in) */
static void
sheet_parts(NSView *view, NSMutableArray<NSString *> *texts, NSMutableArray<NSButton *> *buttons,
            NSTextField **field)
{
    if ([view isKindOfClass:[NSButton class]]) {
        [buttons addObject:(NSButton *)view];
        return;
    }
    if ([view isKindOfClass:[NSTextField class]]) {
        NSTextField *text = (NSTextField *)view;
        if (text.editable)
            *field = text;
        else if (text.stringValue.length > 0)
            [texts addObject:text.stringValue];
        return;
    }

    for (NSView *subview in view.subviews)
        sheet_parts(subview, texts, buttons, field);
}

static void
sheet(NSWindow *window, NSString *action)
{
    NSMutableArray<NSString *> *texts = [NSMutableArray array];
    NSMutableArray<NSButton *> *buttons = [NSMutableArray array];
    NSTextField *field = nil;

    NSWindow *sheet = window.attachedSheet;
    if (sheet != nil)
        sheet_parts(sheet.contentView, texts, buttons, &field);

    if ([action isEqualToString:@"sheet"]) {
        NSMutableArray<NSString *> *titles = [NSMutableArray array];
        for (NSButton *button in buttons)
            [titles addObject:button.title];
        write_json(@"sheet", sheet != nil ? @{@"texts": texts, @"buttons": titles} : @{});
        return;
    }

    if ([action hasPrefix:@"sheetText "] && field != nil) {
        field.stringValue = [action substringFromIndex:10];
        return;
    }

    if ([action hasPrefix:@"sheetButton "]) {
        for (NSButton *button in buttons) {
            if ([button.title isEqualToString:[action substringFromIndex:12]]) {
                [button performClick:nil];
                return;
            }
        }
    }

    fprintf(stderr, "smoke-driver: %s: not with this sheet\n", action.UTF8String);
}

/* An alert that isn't a window's sheet: the application's modal window */
static void
modal(NSString *action)
{
    NSMutableArray<NSString *> *texts = [NSMutableArray array];
    NSMutableArray<NSButton *> *buttons = [NSMutableArray array];
    NSTextField *field = nil;

    NSWindow *window = NSApp.modalWindow;
    if (window != nil)
        sheet_parts(window.contentView, texts, buttons, &field);

    if ([action isEqualToString:@"modal"]) {
        NSMutableArray<NSString *> *titles = [NSMutableArray array];
        for (NSButton *button in buttons)
            [titles addObject:button.title];
        write_json(@"modal", window != nil ? @{@"texts": texts, @"buttons": titles} : @{});
        return;
    }

    if ([action hasPrefix:@"modalButton "]) {
        for (NSButton *button in buttons) {
            if ([button.title isEqualToString:[action substringFromIndex:12]]) {
                [button performClick:nil];
                return;
            }
        }
    }

    fprintf(stderr, "smoke-driver: %s: not with this modal window\n", action.UTF8String);
}

static NSEvent *
mouse_event_with(NSView *view, NSEventType type, NSPoint p, NSEventModifierFlags flags)
{
    return [NSEvent mouseEventWithType:type
                              location:[view convertPoint:p toView:nil]
                         modifierFlags:flags
                             timestamp:NSProcessInfo.processInfo.systemUptime
                          windowNumber:view.window.windowNumber
                               context:nil
                           eventNumber:1
                            clickCount:1
                              pressure:1];
}

static NSEvent *
mouse_event(NSView *view, NSEventType type, NSPoint p)
{
    return mouse_event_with(view, type, p, 0);
}

/* In the first row (below the padding), 'percent' of the width from the left */
static void
click(NSView *view, int percent, NSEventModifierFlags flags)
{
    const NSRect b = view.bounds;
    const NSPoint p = NSMakePoint(
        NSMinX(b) + b.size.width * percent / 100, view.isFlipped ? NSMinY(b) + 16 : NSMaxY(b) - 16);

    [view mouseDown:mouse_event_with(view, NSEventTypeLeftMouseDown, p, flags)];
    [view mouseUp:mouse_event_with(view, NSEventTypeLeftMouseUp, p, flags)];
}

/*
 * Beyond an edge, the selection scrolls, on a timer; each move sets it
 * again, and back inside stops it. The run loop runs in between.
 */
static void
drag_selection(NSView *view)
{
    const int steps = 150;
    __block int step = 0;

    const NSRect b = view.bounds;
    const NSPoint center = NSMakePoint(NSMidX(b), NSMidY(b));
    [view mouseDown:mouse_event(view, NSEventTypeLeftMouseDown, center)];

    NSTimer *timer = [NSTimer timerWithTimeInterval:.03 repeats:YES block:^(NSTimer *t) {
        if (view.window == nil || step == steps) {
            [t invalidate];
            if (view.window != nil)
                [view mouseUp:mouse_event(view, NSEventTypeLeftMouseUp, center)];

            NSString *done = [action_path.stringByDeletingLastPathComponent
                stringByAppendingPathComponent:@"dragged"];
            [[NSFileManager defaultManager] createFileAtPath:done contents:nil attributes:nil];
            return;
        }

        CGFloat y;
        switch (step++ % 4) {
        case 0:  y = NSMinY(b) - 5 - arc4random_uniform(200); break;
        case 2:  y = NSMaxY(b) + 5 + arc4random_uniform(200); break;
        default: y = NSMinY(b) + arc4random_uniform((uint32_t)NSHeight(b)); break;
        }

        const int moves = 1 + (int)arc4random_uniform(4);
        for (int i = 0; i < moves; i++) {
            const NSPoint p = NSMakePoint(NSMinX(b) + arc4random_uniform((uint32_t)NSWidth(b)), y + i);
            [view mouseDragged:mouse_event(view, NSEventTypeLeftMouseDragged, p)];
        }
    }];
    [[NSRunLoop mainRunLoop] addTimer:timer forMode:NSRunLoopCommonModes];
}

/* 'open': View > Command Palette first; else it's open (e.g. to choose a command for a shortcut) */
static void
palette(NSString *text, BOOL open)
{
    if (open)
        [NSApp tryToPerform:NSSelectorFromString(@"showCommandPalette:") with:nil];

    for (NSWindow *window in NSApp.windows) {
        if (![NSStringFromClass([window class]) isEqualToString:@"FootPalettePanel"])
            continue;

        for (NSView *view in window.contentView.subviews) {
            if (![view isKindOfClass:[NSTextField class]])
                continue;

            NSTextField *field = (NSTextField *)view;
            id<NSTextFieldDelegate> delegate = field.delegate;
            field.stringValue = text;
            [delegate controlTextDidChange:
                [NSNotification notificationWithName:NSControlTextDidChangeNotification object:field]];
            [delegate control:field textView:(NSTextView *)field.currentEditor
                doCommandBySelector:@selector(insertNewline:)];
            return;
        }
    }

    fprintf(stderr, "smoke-driver: no command palette\n");
}

static void
switcher(NSString *text)
{
    [NSApp tryToPerform:NSSelectorFromString(@"showTerminalSwitcher:") with:nil];

    for (NSWindow *window in NSApp.windows) {
        if (!window.isVisible ||
            ![NSStringFromClass([window class]) isEqualToString:@"FootSwitcherPanel"])
        {
            continue;
        }

        for (NSView *view in window.contentView.subviews) {
            if (![view isKindOfClass:[NSTextField class]])
                continue;

            NSTextField *field = (NSTextField *)view;
            id<NSTextFieldDelegate> delegate = field.delegate;
            field.stringValue = text;
            [delegate controlTextDidChange:
                [NSNotification notificationWithName:NSControlTextDidChangeNotification object:field]];
            [delegate control:field textView:(NSTextView *)field.currentEditor
                doCommandBySelector:@selector(insertNewline:)];
            return;
        }
    }

    fprintf(stderr, "smoke-driver: no terminal switcher\n");
}

static NSView *
find_class_view(NSView *view, NSString *name)
{
    if ([NSStringFromClass([view class]) isEqualToString:name])
        return view;
    for (NSView *sub in view.subviews) {
        NSView *found = find_class_view(sub, name);
        if (found != nil)
            return found;
    }
    return nil;
}

static NSWindow *
visible_switcher_panel(void)
{
    for (NSWindow *window in NSApp.windows) {
        if (window.isVisible &&
            [NSStringFromClass([window class]) isEqualToString:@"FootSwitcherPanel"])
        {
            return window;
        }
    }
    return nil;
}

/*
 * Clicks the titlebar Switch Terminal button 4 times (open, close, open, close).
 * On click 2 (i == 1), simulates macOS resigning key on the panel during the
 * same mouse-down event (before the button handles mouseDown:); on click 4
 * (i == 3), tests clicking while the panel is still open on mouseDown:.
 */
static void
switcher_button(NSWindow *window)
{
    NSView *frame = window.contentView;
    while (frame.superview != nil)
        frame = frame.superview;
    NSView *btn = frame != nil ? find_class_view(frame, @"FootSwitcherButton") : nil;
    if (btn == nil) {
        write_json(@"switcher_button", @{@"error": @"no FootSwitcherButton"});
        return;
    }

    const NSPoint center = [btn convertPoint:NSMakePoint(NSMidX(btn.bounds), NSMidY(btn.bounds))
                                      toView:nil];
    NSMutableArray<NSNumber *> *states = [NSMutableArray array];
    const NSTimeInterval base = NSProcessInfo.processInfo.systemUptime;

    for (NSInteger i = 0; i < 4; i++) {
        const NSTimeInterval ts = base + i;
        NSEvent *down = [NSEvent mouseEventWithType:NSEventTypeLeftMouseDown
                                           location:center
                                      modifierFlags:0
                                          timestamp:ts
                                       windowNumber:window.windowNumber
                                            context:nil
                                        eventNumber:100 + i
                                         clickCount:1
                                           pressure:1.0];
        NSEvent *up = [NSEvent mouseEventWithType:NSEventTypeLeftMouseUp
                                         location:center
                                    modifierFlags:0
                                        timestamp:ts + 0.02
                                     windowNumber:window.windowNumber
                                          context:nil
                                      eventNumber:100 + i
                                       clickCount:1
                                         pressure:0.0];

        /*
         * Simulate the real active-app event sequence on click 2: the panel
         * resigns key inside NSLeftMouseDown (while NSApp.currentEvent == down)
         * right before FootSwitcherButton receives mouseDown:.
         */
        id monitor = nil;
        if (i == 1) {
            monitor = [NSEvent addLocalMonitorForEventsMatchingMask:NSEventMaskLeftMouseDown
                                                            handler:^NSEvent *(NSEvent *ev) {
                NSWindow *panel = visible_switcher_panel();
                if (panel != nil && [panel.delegate respondsToSelector:@selector(windowDidResignKey:)]) {
                    [panel.delegate windowDidResignKey:
                        [NSNotification notificationWithName:NSWindowDidResignKeyNotification
                                                      object:panel]];
                }
                return ev;
            }];
        }

        [NSApp postEvent:down atStart:NO];
        [NSApp postEvent:up atStart:NO];
        NSEvent *ev = [NSApp nextEventMatchingMask:NSEventMaskLeftMouseDown
                                         untilDate:[NSDate dateWithTimeIntervalSinceNow:0.5]
                                            inMode:NSDefaultRunLoopMode
                                           dequeue:YES];
        if (ev != nil)
            [NSApp sendEvent:ev];
        if (monitor != nil)
            [NSEvent removeMonitor:monitor];

        /* Drain any unmatched mouse-up left in the queue */
        [NSApp nextEventMatchingMask:NSEventMaskLeftMouseUp
                           untilDate:nil
                              inMode:NSEventTrackingRunLoopMode
                             dequeue:YES];

        [states addObject:@(visible_switcher_panel() != nil)];
    }

    write_json(@"switcher_button", states);
}

/*
 * A key is pressed, e.g. "cmd+shift+y", "delete", "escape": an event of
 * this application's only (nothing is posted to the system). The key is
 * the one that types the character in the keyboard layout there is.
 * It goes to 'pane' (nil: to the menus only, as without a window), as
 * AppKit would send it if its window were the key window (with nobody
 * at the Mac, none is); while a new shortcut is asked for, to the
 * application.
 */
static void
press(NSString *keys, NSView *pane)
{
    NSArray<NSString *> *parts = [keys componentsSeparatedByString:@"+"];
    NSString *name = parts.lastObject;

    CGEventFlags flags = 0;
    for (NSUInteger i = 0; i + 1 < parts.count; i++) {
        flags |= [parts[i] isEqualToString:@"cmd"] ? kCGEventFlagMaskCommand
            : [parts[i] isEqualToString:@"shift"] ? kCGEventFlagMaskShift
            : [parts[i] isEqualToString:@"ctrl"] ? kCGEventFlagMaskControl
            : [parts[i] isEqualToString:@"option"] ? kCGEventFlagMaskAlternate : 0;
    }

    int keycode = [name isEqualToString:@"delete"] ? 51
        : [name isEqualToString:@"escape"] ? 53
        : [name isEqualToString:@"return"] ? 36 : -1;

    for (int code = 0; keycode < 0 && code < 128; code++) {
        CGEventRef probe = CGEventCreateKeyboardEvent(NULL, (CGKeyCode)code, true);
        NSEvent *event = probe != NULL ? [NSEvent eventWithCGEvent:probe] : nil;
        if ([[event charactersByApplyingModifiers:0] isEqualToString:name])
            keycode = code;
        if (probe != NULL)
            CFRelease(probe);
    }

    if (keycode < 0) {
        fprintf(stderr, "smoke-driver: press %s: no such key\n", keys.UTF8String);
        return;
    }

    CGEventRef down = CGEventCreateKeyboardEvent(NULL, (CGKeyCode)keycode, true);
    CGEventSetFlags(down, flags);
    NSEvent *event = [NSEvent eventWithCGEvent:down];
    CFRelease(down);

    for (NSWindow *window in NSApp.windows) {
        if (window.isVisible &&
            [NSStringFromClass([window class]) isEqualToString:@"FootShortcutPanel"])
        {
            [NSApp postEvent:event atStart:NO];
            return;
        }
    }

    if (![pane performKeyEquivalent:event] && ![NSApp.mainMenu performKeyEquivalent:event])
        fprintf(stderr, "smoke-driver: press %s: nobody's key\n", keys.UTF8String);
}

static void
poll_action(void)
{
    NSString *action = [NSString stringWithContentsOfFile:action_path
                                                 encoding:NSUTF8StringEncoding
                                                    error:nil];
    if (action == nil)
        return;

    action = [action stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];

    /* (Not a window that's being closed, or isn't shown yet) */
    NSView *splits = nil;
    for (NSWindow *window in NSApp.windows) {
        if (window.isVisible &&
            [NSStringFromClass([window.contentView class]) isEqualToString:@"FootSplitView"])
        {
            splits = (window.tabGroup.selectedWindow ?: window).contentView;
            break;
        }
    }

    /* Not yet */
    if (splits == nil)
        return;

    [[NSFileManager defaultManager] removeItemAtPath:action_path error:nil];

    if ([action isEqualToString:@"accessibility"]) {
        NSView *pane = nil;
        for (NSView *view in splits.subviews) {
            if ([NSStringFromClass([view class]) isEqualToString:@"FootView"]) {
                pane = view;
                break;
            }
        }
        NSMutableDictionary *info = [NSMutableDictionary dictionary];
        if (pane != nil) {
            NSString *val = [pane accessibilityValue] ?: @"";
            const NSRange sel = [pane accessibilitySelectedTextRange];
            const NSRect zero_rect = [pane accessibilityFrameForRange:NSMakeRange(0, 0)];
            const NSRect first_rect = val.length > 0
                ? [pane accessibilityFrameForRange:NSMakeRange(0, 1)] : NSZeroRect;
            info[@"element"] = @([pane isAccessibilityElement]);
            info[@"role"] = [pane accessibilityRole] ?: @"";
            info[@"roleDescription"] = [pane accessibilityRoleDescription] ?: @"";
            info[@"label"] = [pane accessibilityLabel] ?: @"";
            info[@"value"] = val;
            info[@"chars"] = @([pane accessibilityNumberOfCharacters]);
            info[@"selectedText"] = [pane accessibilitySelectedText] ?: @"";
            info[@"selectedLocation"] = @(sel.location);
            info[@"selectedLength"] = @(sel.length);
            info[@"zeroRectW"] = @(zero_rect.size.width);
            info[@"zeroRectH"] = @(zero_rect.size.height);
            info[@"firstRectW"] = @(first_rect.size.width);
            info[@"firstRectH"] = @(first_rect.size.height);
        }
        NSMutableArray *tab_ax = [NSMutableArray array];
        for (NSWindow *tab in splits.window.tabbedWindows ?: @[splits.window]) {
            NSView *acc = tab.tab.accessoryView;
            id axval = [acc accessibilityValue];
            [tab_ax addObject:[axval isKindOfClass:[NSString class]] ? axval : (acc.accessibilityLabel ?: @"")];
        }
        info[@"tabLabels"] = tab_ax;
        write_json(@"accessibility", info);
        return;
    }

    if ([action isEqualToString:@"windows"]) {
        NSMutableArray *windows = [NSMutableArray array];
        for (NSWindow *window in NSApp.orderedWindows) {
            if (!window.isVisible ||
                ![NSStringFromClass([window.contentView class]) isEqualToString:@"FootSplitView"])
            {
                continue;
            }

            /* Panes are FootViews (the dividers are views too) */
            NSUInteger panes = 0;
            for (NSView *view in window.contentView.subviews)
                panes += [NSStringFromClass([view class]) isEqualToString:@"FootView"];

            /* The tabs, and what each one's label says (its shortcut, and its status before it) */
            NSMutableArray *order = [NSMutableArray array];
            NSMutableArray *labels = [NSMutableArray array];
            for (NSWindow *tab in window.tabbedWindows ?: @[window]) {
                [order addObject:@(tab.windowNumber)];

                NSView *label = tab.tab.accessoryView;
                [labels addObject:[label isKindOfClass:[NSTextField class]]
                    ? ((NSTextField *)label).stringValue : @""];
            }

            [windows addObject:@{
                @"tabs": @(MAX(window.tabbedWindows.count, 1)),
                @"panes": @(panes),
                @"order": order,
                @"labels": labels,
                @"selected": @((window.tabGroup.selectedWindow ?: window).windowNumber),
                @"badge": NSApp.dockTile.badgeLabel ?: @"",
            }];
        }

        write_json(@"windows", windows);
        return;
    }

    /*
     * The selected tab's window is the key window, as far as foot is told:
     * what AppKit says when it is. (For a test that runs while nobody is at
     * the Mac: with the screen locked, no window becomes key.)
     */
    if ([action isEqualToString:@"key"]) {
        for (NSWindow *window in NSApp.windows) {
            if (window != splits.window &&
                [NSStringFromClass([window.contentView class]) isEqualToString:@"FootSplitView"])
            {
                [NSNotificationCenter.defaultCenter
                    postNotificationName:NSWindowDidResignKeyNotification object:window];
            }
        }
        [NSNotificationCenter.defaultCenter
            postNotificationName:NSWindowDidBecomeKeyNotification object:splits.window];
        return;
    }

    /*
     * "drop WINDOW PATH...": files (one in a line) are dropped on the first
     * pane of the window with that number; "PNG": a picture that isn't a
     * file instead (a few bytes that say they're one)
     */
    if ([action hasPrefix:@"drop "]) {
        NSArray<NSString *> *lines = [[action substringFromIndex:5]
            componentsSeparatedByCharactersInSet:NSCharacterSet.newlineCharacterSet];
        NSArray<NSString *> *first = [lines[0] componentsSeparatedByString:@" "];
        const NSInteger number = first[0].integerValue;

        NSPasteboard *pasteboard = [NSPasteboard pasteboardWithUniqueName];
        [pasteboard clearContents];
        if (first.count > 1 && [first[1] isEqualToString:@"PNG"]) {
            static const char png[] = "\x89PNG, for a test";
            [pasteboard setData:[NSData dataWithBytes:png length:sizeof(png) - 1]
                        forType:NSPasteboardTypePNG];
        } else {
            /* By reference (file:///.file/id=...), as the Finder gives them */
            NSMutableArray<NSString *> *paths = [lines mutableCopy];
            paths[0] = [lines[0] substringFromIndex:first[0].length + 1];
            NSMutableArray<NSURL *> *urls = [NSMutableArray array];
            for (NSString *path in paths) {
                NSURL *url = [NSURL fileURLWithPath:path];
                NSURL *reference = url.fileReferenceURL;
                [urls addObject:reference != nil ? reference : url];
            }
            [pasteboard writeObjects:urls];
        }

        SmokeDrop *drop = [[SmokeDrop alloc] init];
        drop.draggingPasteboard = pasteboard;
        for (NSWindow *window in NSApp.windows) {
            if (window.windowNumber != number)
                continue;
            for (NSView *view in window.contentView.subviews) {
                if ([NSStringFromClass([view class]) isEqualToString:@"FootView"]) {
                    [(id<NSDraggingDestination>)view performDragOperation:(id<NSDraggingInfo>)drop];
                    break;
                }
            }
        }
        [pasteboard releaseGlobally];
        return;
    }

    if ([action hasPrefix:@"sheet"]) {
        sheet(splits.window, action);
        return;
    }

    if ([action hasPrefix:@"modal"]) {
        modal(action);
        return;
    }

    if ([action hasPrefix:@"menu "]) {
        for (NSMenuItem *item in shown_menu.itemArray) {
            if ([item.title isEqualToString:[action substringFromIndex:5]]) {
                [NSApp sendAction:item.action to:item.target from:item];
                return;
            }
        }
        fprintf(stderr, "smoke-driver: %s: no such item\n", action.UTF8String);
        return;
    }

    if ([action hasPrefix:@"selectRange "]) {
        NSArray<NSString *> *parts = [[action substringFromIndex:12] componentsSeparatedByString:@" "];
        if (parts.count == 2) {
            const NSUInteger loc = (NSUInteger)MAX(0, parts[0].integerValue);
            const NSUInteger len = (NSUInteger)MAX(1, parts[1].integerValue);
            for (NSView *view in splits.subviews) {
                if ([NSStringFromClass([view class]) isEqualToString:@"FootView"]) {
                    NSString *val = [view accessibilityValue] ?: @"";
                    if (loc + len <= val.length) {
                        const NSRect s0 = [view accessibilityFrameForRange:NSMakeRange(loc, 1)];
                        const NSRect s1 = [view accessibilityFrameForRange:NSMakeRange(loc + len - 1, 1)];
                        if (!NSIsEmptyRect(s0) && !NSIsEmptyRect(s1)) {
                            const NSRect r0 = [view convertRect:[view.window convertRectFromScreen:s0]
                                                       fromView:nil];
                            const NSRect r1 = [view convertRect:[view.window convertRectFromScreen:s1]
                                                       fromView:nil];
                            const NSPoint from = NSMakePoint(NSMidX(r0), NSMidY(r0));
                            const NSPoint to = NSMakePoint(NSMidX(r1), NSMidY(r1));
                            [view mouseDown:mouse_event(view, NSEventTypeLeftMouseDown, from)];
                            [view mouseDragged:mouse_event(view, NSEventTypeLeftMouseDragged, to)];
                            [view mouseUp:mouse_event(view, NSEventTypeLeftMouseUp, to)];
                        }
                    }
                    break;
                }
            }
        }
        return;
    }

    if ([action isEqualToString:@"dragSelection"]) {
        for (NSView *view in splits.subviews) {
            if ([NSStringFromClass([view class]) isEqualToString:@"FootView"]) {
                drag_selection(view);
                break;
            }
        }
        return;
    }

    const BOOL command = [action hasPrefix:@"commandClick "];
    if (command || [action hasPrefix:@"optionClick "]) {
        const int percent = [action componentsSeparatedByString:@" "].lastObject.intValue;
        for (NSView *view in splits.subviews) {
            if ([NSStringFromClass([view class]) isEqualToString:@"FootView"]) {
                click(view, percent,
                      command ? NSEventModifierFlagCommand : NSEventModifierFlagOption);
                break;
            }
        }
        return;
    }

    if ([action hasPrefix:@"palette "]) {
        palette([action substringFromIndex:8], YES);
        return;
    }

    if ([action hasPrefix:@"paletteType "]) {
        palette([action substringFromIndex:12], NO);
        return;
    }

    if ([action isEqualToString:@"switcherButton"]) {
        switcher_button(splits.window);
        return;
    }

    if ([action isEqualToString:@"switcher"]) {
        switcher(@"");
        return;
    }

    if ([action hasPrefix:@"switcher "]) {
        switcher([action substringFromIndex:9]);
        return;
    }

    const BOOL in_menus = [action hasPrefix:@"pressInMenus "];
    if (in_menus || [action hasPrefix:@"press "]) {
        NSView *pane = nil;
        for (NSView *view in splits.subviews) {
            if (!in_menus && pane == nil &&
                [NSStringFromClass([view class]) isEqualToString:@"FootView"])
            {
                pane = view;
            }
        }
        press([action substringFromIndex:in_menus ? 13 : 6], pane);
        return;
    }

    /* The window's, its first pane's, or the application's (e.g. terminate:, Cmd+Q) */
    const SEL selector = NSSelectorFromString(action);
    NSView *pane = nil;
    for (NSView *view in splits.subviews) {
        if ([NSStringFromClass([view class]) isEqualToString:@"FootView"]) {
            pane = view;
            break;
        }
    }

    if (![splits tryToPerform:selector with:nil] && ![pane tryToPerform:selector with:nil] &&
        ![NSApp tryToPerform:selector with:nil])
    {
        fprintf(stderr, "smoke-driver: %s: not performed\n", action.UTF8String);
    }
}

__attribute__((constructor))
static void
init(void)
{
    /* Not for foot's children */
    unsetenv("DYLD_INSERT_LIBRARIES");

    const char *dir = getenv("SHOE_SMOKE_DIR");
    if (dir == NULL)
        return;

    action_path = [@(dir) stringByAppendingPathComponent:@"action"];

    /* A menu that pops up: its items, for the test to choose from */
    Method pop_up = class_getInstanceMethod(
        [NSMenu class], @selector(popUpMenuPositioningItem:atLocation:inView:));
    method_setImplementation(pop_up, imp_implementationWithBlock(
        ^BOOL(NSMenu *menu, NSMenuItem *item, NSPoint at, NSView *view) {
            NSMutableArray<NSString *> *titles = [NSMutableArray array];
            for (NSMenuItem *each in menu.itemArray) {
                if (!each.separatorItem && !each.hidden)
                    [titles addObject:each.title];
            }
            shown_menu = menu;
            write_json(@"menu", titles);
            return NO;
        }));

    dispatch_async(dispatch_get_main_queue(), ^{
        NSTimer *timer = [NSTimer timerWithTimeInterval:.05 repeats:YES block:^(NSTimer *t) {
            poll_action();
        }];
        [[NSRunLoop mainRunLoop] addTimer:timer forMode:NSRunLoopCommonModes];
    });
}
