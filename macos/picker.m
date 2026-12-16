#import "picker.h"
#import "app.h"
#import "split-view.h"

#import <Carbon/Carbon.h>

#include "terminal.h"

#define HEADER 52
#define MARGIN 6
#define SEPARATOR_HEIGHT 9

@interface FootPicker (Navigation)
- (void)selectFirst;
- (void)selectLast;
@end

/*
 * Prefer ASCII/function characters (so QWERTZ/AZERTY/Dvorak layouts match
 * their logical keys), falling back to ANSI keyCode for non-Latin layouts
 * (Cyrillic, Greek, Hebrew, etc.) where charactersIgnoringModifiers is non-ASCII.
 */
static unichar
edit_key(NSEvent *event)
{
    NSString *ch = event.charactersIgnoringModifiers.lowercaseString;
    const unichar c = ch.length > 0 ? [ch characterAtIndex:0] : 0;
    if (c < 0x80 || c >= 0xF700)
        return c;
    switch (event.keyCode) {
    case kVK_ANSI_A: return 'a';
    case kVK_ANSI_X: return 'x';
    case kVK_ANSI_C: return 'c';
    case kVK_ANSI_V: return 'v';
    case kVK_ANSI_Z: return 'z';
    default:         return c;
    }
}

@implementation FootPickerPanel

- (BOOL)canBecomeKeyWindow
{
    return YES;
}

- (BOOL)performKeyEquivalent:(NSEvent *)event
{
    if (self.onKey != nil && self.onKey(event))
        return YES;

    /*
     * Shoe's Edit menu intentionally omits Select All / Cut / Undo (Cmd+Z is
     * Undo Close) for terminals, so handle standard macOS text-field editing
     * shortcuts directly while a picker's search field editor has focus.
     */
    if (event.type == NSEventTypeKeyDown &&
        [self.firstResponder isKindOfClass:[NSTextView class]])
    {
        NSTextView *editor = (NSTextView *)self.firstResponder;
        if (!editor.hasMarkedText) {
            const NSEventModifierFlags mods = event.modifierFlags &
                (NSEventModifierFlagCommand | NSEventModifierFlagShift |
                 NSEventModifierFlagOption | NSEventModifierFlagControl);
            const unichar key = edit_key(event);

            if (mods == NSEventModifierFlagCommand) {
                switch (key) {
                case 'a':
                    [editor selectAll:self];
                    return YES;
                case 'x':
                    [editor cut:self];
                    return YES;
                case 'c':
                    [editor copy:self];
                    return YES;
                case 'v':
                    [editor paste:self];
                    return YES;
                case 'z':
                    /* Always consume Cmd+Z while open so Edit > Undo Close never fires */
                    if (editor.undoManager.canUndo)
                        [editor.undoManager undo];
                    return YES;
                case NSBackspaceCharacter:
                case NSDeleteCharacter:
                    [editor deleteToBeginningOfLine:self];
                    return YES;
                case NSDeleteFunctionKey:
                    [editor deleteToEndOfLine:self];
                    return YES;
                case NSLeftArrowFunctionKey:
                    [editor moveToLeftEndOfLine:self];
                    return YES;
                case NSRightArrowFunctionKey:
                    [editor moveToRightEndOfLine:self];
                    return YES;
                case NSUpArrowFunctionKey:
                    if ([self.delegate isKindOfClass:[FootPicker class]])
                        [(FootPicker *)self.delegate selectFirst];
                    return YES;
                case NSDownArrowFunctionKey:
                    if ([self.delegate isKindOfClass:[FootPicker class]])
                        [(FootPicker *)self.delegate selectLast];
                    return YES;
                default:
                    break;
                }
            } else if (mods == (NSEventModifierFlagCommand | NSEventModifierFlagShift)) {
                switch (key) {
                case 'z':
                    if (editor.undoManager.canRedo)
                        [editor.undoManager redo];
                    return YES;
                case NSLeftArrowFunctionKey:
                    [editor moveToLeftEndOfLineAndModifySelection:self];
                    return YES;
                case NSRightArrowFunctionKey:
                    [editor moveToRightEndOfLineAndModifySelection:self];
                    return YES;
                default:
                    break;
                }
            }
        }
    }

    return [super performKeyEquivalent:event];
}

@end

@implementation FootPickerRowView

- (BOOL)isEmphasized
{
    return YES;
}

- (void)drawRect:(NSRect)dirtyRect
{
    [super drawRect:dirtyRect];

    if (self.separator) {
        const CGFloat native = self.window.backingScaleFactor > 0
            ? self.window.backingScaleFactor : 2.0;
        const CGFloat scale = app_backing_scale(native);
        const CGFloat px = 1.0 / scale;
        const CGFloat y = floor(NSMidY(self.bounds) * scale) / scale;
        const CGFloat inset = 17.0;
        const CGFloat width = NSWidth(self.bounds) - 2.0 * inset;
        if (width > 0) {
            [NSColor.separatorColor setFill];
            NSRectFillUsingOperation(NSMakeRect(inset, y, width, px),
                                     NSCompositingOperationSourceOver);
        }
        return;
    }

    if (self.splitPos == FootPickerSplitNone)
        return;

    const CGFloat w = 2.0;
    const CGFloat r = w / 2.0;
    const CGFloat x = 5.0;
    const CGFloat h = NSHeight(self.bounds);
    const CGFloat cap = 6.0;
    CGFloat top = 0.0;
    CGFloat bottom = h;
    BOOL round_top = NO;
    BOOL round_bottom = NO;

    switch (self.splitPos) {
    case FootPickerSplitTop:
        top = cap;
        round_top = YES;
        break;
    case FootPickerSplitMiddle:
        break;
    case FootPickerSplitBottom:
        bottom = h - cap;
        round_bottom = YES;
        break;
    case FootPickerSplitNone:
        return;
    }

    if (bottom <= top)
        return;

    if (!self.isFlipped) {
        const CGFloat orig_top = top;
        top = h - bottom;
        bottom = h - orig_top;
        const BOOL tmp = round_top;
        round_top = round_bottom;
        round_bottom = tmp;
    }

    [NSGraphicsContext saveGraphicsState];
    [NSBezierPath clipRect:self.bounds];

    /* Extend unrounded ends past bounds so clipping makes them seamlessly flat */
    const CGFloat rect_top = round_top ? top : top - r;
    const CGFloat rect_bottom = round_bottom ? bottom : bottom + r;
    NSBezierPath *path = [NSBezierPath bezierPathWithRoundedRect:
        NSMakeRect(x, rect_top, w, rect_bottom - rect_top) xRadius:r yRadius:r];

    [[NSColor.secondaryLabelColor colorWithAlphaComponent:0.42] setFill];
    [path fill];
    [NSGraphicsContext restoreGraphicsState];
}

@end

static NSTableCellView *
separator_cell(NSTableView *table)
{
    NSTableCellView *cell = [table makeViewWithIdentifier:@"sep" owner:nil];
    if (cell != nil)
        return cell;

    cell = [[NSTableCellView alloc] init];
    cell.identifier = @"sep";
    [cell setAccessibilityElement:NO];
    return cell;
}

static __weak FootPicker *active_picker;

@interface FootPicker () <NSTableViewDataSource, NSTableViewDelegate,
                          NSTextFieldDelegate, NSWindowDelegate>
@property (nonatomic, weak) id<FootPickerDelegate> delegate;
@property (nonatomic) Class panelClass;
@property (nonatomic) CGFloat preferredWidth;
@property (nonatomic) CGFloat minWidth;
@property (nonatomic) NSUInteger maxRows;
@property (nonatomic) CGFloat defaultRowHeight;

@property (nonatomic, readwrite) FootPickerPanel *panel;
@property (nonatomic, readwrite) NSTextField *field;
@property (nonatomic) NSBox *line;
@property (nonatomic) NSScrollView *scroll;
@property (nonatomic) NSLayoutConstraint *scrollBottom;
@property (nonatomic) NSLayoutConstraint *scrollZeroHeight;
@property (nonatomic, readwrite) NSTableView *table;
@property (nonatomic) id sourceCloseObserver;

@property (nonatomic, readwrite) BOOL open;
@property (nonatomic) NSRect anchorFrame;
@property (nonatomic) NSRect visibleBounds;
@property (nonatomic, readwrite, weak) NSWindow *sourceWindow;

@property (nonatomic) BOOL hasDismissEvent;
@property (nonatomic) NSInteger dismissEventNumber;
@property (nonatomic) NSTimeInterval dismissEventTimestamp;
@property (nonatomic) NSTimeInterval dismissTime;
@end

@implementation FootPicker

- (instancetype)initWithDelegate:(id<FootPickerDelegate>)delegate
                      panelClass:(Class)panelClass
                           width:(CGFloat)width
                        minWidth:(CGFloat)minWidth
                         maxRows:(NSUInteger)maxRows
{
    self = [super init];
    if (self == nil)
        return nil;

    _delegate = delegate;
    _panelClass = (panelClass != Nil && [panelClass isSubclassOfClass:[FootPickerPanel class]])
        ? panelClass : [FootPickerPanel class];
    _preferredWidth = width;
    _minWidth = minWidth;
    _maxRows = maxRows;
    _defaultRowHeight = 32;
    return self;
}

- (void)createPanel
{
    if (self.panel != nil)
        return;

    FootPickerPanel *panel = [[self.panelClass alloc]
        initWithContentRect:NSMakeRect(0, 0, self.preferredWidth, HEADER - 1)
                  styleMask:NSWindowStyleMaskBorderless
                    backing:NSBackingStoreBuffered
                      defer:YES];
    panel.releasedWhenClosed = NO;
    panel.hidesOnDeactivate = NO;
    panel.opaque = NO;
    panel.backgroundColor = NSColor.clearColor;
    panel.hasShadow = YES;
    panel.collectionBehavior = NSWindowCollectionBehaviorFullScreenAuxiliary |
        NSWindowCollectionBehaviorTransient;
    panel.delegate = self;
    if (self.accessibilityTitle.length > 0)
        panel.accessibilityTitle = self.accessibilityTitle;

    __weak FootPicker *weak_self = self;
    panel.onKey = ^BOOL(NSEvent *event) {
        FootPicker *strong = weak_self;
        if (strong == nil || !strong.open)
            return NO;
        id<FootPickerDelegate> d = strong.delegate;
        if ([d respondsToSelector:@selector(picker:handleKeyEquivalent:)])
            return [d picker:strong handleKeyEquivalent:event];
        return NO;
    };
    self.panel = panel;

    NSVisualEffectView *content = [[NSVisualEffectView alloc] init];
    content.material = NSVisualEffectMaterialMenu;
    content.state = NSVisualEffectStateActive;
    content.wantsLayer = YES;
    content.layer.cornerRadius = 12;
    content.layer.masksToBounds = YES;
    panel.contentView = content;

    NSTextField *field = [[NSTextField alloc] init];
    field.font = [NSFont systemFontOfSize:18];
    field.bordered = NO;
    field.drawsBackground = NO;
    field.focusRingType = NSFocusRingTypeNone;
    field.usesSingleLineMode = YES;
    field.cell.scrollable = YES;
    field.cell.wraps = NO;
    field.delegate = self;
    field.translatesAutoresizingMaskIntoConstraints = NO;
    if (self.placeholderString.length > 0)
        field.placeholderString = self.placeholderString;
    if (self.fieldAccessibilityLabel.length > 0)
        field.accessibilityLabel = self.fieldAccessibilityLabel;
    self.field = field;

    NSBox *line = [[NSBox alloc] init];
    line.boxType = NSBoxSeparator;
    line.translatesAutoresizingMaskIntoConstraints = NO;
    self.line = line;

    NSTableView *table = [[NSTableView alloc] init];
    table.headerView = nil;
    table.style = NSTableViewStyleInset;
    table.rowHeight = self.defaultRowHeight;
    table.backgroundColor = NSColor.clearColor;
    table.allowsEmptySelection = NO;
    table.refusesFirstResponder = YES;  /* Keep keyboard focus in the search field */
    [self.delegate picker:self configureTable:table];
    self.defaultRowHeight = table.rowHeight;
    table.dataSource = self;
    table.delegate = self;
    table.target = self;
    table.action = @selector(clicked:);
    self.table = table;

    NSScrollView *scroll = [[NSScrollView alloc] init];
    scroll.documentView = table;
    scroll.hasVerticalScroller = YES;
    scroll.drawsBackground = NO;
    scroll.translatesAutoresizingMaskIntoConstraints = NO;
    self.scroll = scroll;

    for (NSView *view in @[field, line, scroll])
        [content addSubview:view];

    self.scrollBottom = [scroll.bottomAnchor
        constraintEqualToAnchor:content.bottomAnchor constant:-MARGIN];
    self.scrollZeroHeight = [scroll.heightAnchor constraintEqualToConstant:0];
    line.hidden = YES;
    scroll.hidden = YES;

    [NSLayoutConstraint activateConstraints:@[
        [field.centerYAnchor constraintEqualToAnchor:content.topAnchor constant:(HEADER - 1) / 2.0],
        [field.leadingAnchor constraintEqualToAnchor:content.leadingAnchor constant:18],
        [field.trailingAnchor constraintEqualToAnchor:content.trailingAnchor constant:-18],

        [line.topAnchor constraintEqualToAnchor:content.topAnchor constant:HEADER - 1],
        [line.leadingAnchor constraintEqualToAnchor:content.leadingAnchor],
        [line.trailingAnchor constraintEqualToAnchor:content.trailingAnchor],
        [line.heightAnchor constraintEqualToConstant:1],

        [scroll.topAnchor constraintEqualToAnchor:line.bottomAnchor constant:MARGIN],
        [scroll.leadingAnchor constraintEqualToAnchor:content.leadingAnchor],
        [scroll.trailingAnchor constraintEqualToAnchor:content.trailingAnchor],
        self.scrollZeroHeight,
    ]];
}

- (void)dealloc
{
    if (_sourceCloseObserver != nil)
        [NSNotificationCenter.defaultCenter removeObserver:_sourceCloseObserver];
}

- (void)warmUp
{
    [self createPanel];
    [self.panel.contentView layoutSubtreeIfNeeded];
}

- (void)setAccessibilityTitle:(NSString *)accessibilityTitle
{
    _accessibilityTitle = [accessibilityTitle copy];
    if (self.panel != nil && accessibilityTitle != nil)
        self.panel.accessibilityTitle = accessibilityTitle;
}

- (void)setFieldAccessibilityLabel:(NSString *)fieldAccessibilityLabel
{
    _fieldAccessibilityLabel = [fieldAccessibilityLabel copy];
    if (self.field != nil && fieldAccessibilityLabel != nil)
        self.field.accessibilityLabel = fieldAccessibilityLabel;
}

- (void)setPlaceholderString:(NSString *)placeholderString
{
    _placeholderString = [placeholderString copy];
    if (self.field != nil && placeholderString != nil)
        self.field.placeholderString = placeholderString;
}

- (BOOL)isSeparatorRow:(NSInteger)row
{
    id<FootPickerDelegate> d = self.delegate;
    if ([d respondsToSelector:@selector(picker:isSeparatorRow:)])
        return [d picker:self isSeparatorRow:row];
    return NO;
}

- (void)layoutPanel
{
    const NSInteger total = [self.delegate numberOfRowsInPicker:self];
    NSUInteger entry_rows = 0;
    NSInteger last_row = -1;
    for (NSInteger r = 0; r < total; r++) {
        if (![self isSeparatorRow:r]) {
            entry_rows++;
            last_row = r;
            if (entry_rows >= self.maxRows)
                break;
        }
    }

    const CGFloat list = last_row >= 0
        ? NSMaxY([self.table rectOfRow:last_row]) + NSMinY([self.table rectOfRow:0]) : 0;
    CGFloat height = entry_rows > 0 ? HEADER + 2 * MARGIN + list : HEADER - 1;

    self.line.hidden = entry_rows == 0;
    self.scroll.hidden = entry_rows == 0;

    /* Clamp to the active screen's visible frame (borderless panels aren't clamped by AppKit) */
    const NSRect bounds = self.visibleBounds;
    if (!NSIsEmptyRect(bounds) && height > NSHeight(bounds))
        height = NSHeight(bounds);

    NSRect frame = self.anchorFrame;
    frame.origin.y = NSMaxY(frame) - height;
    frame.size.height = height;

    if (!NSIsEmptyRect(bounds)) {
        if (NSMinX(frame) < NSMinX(bounds))
            frame.origin.x = NSMinX(bounds);
        if (NSMaxX(frame) > NSMaxX(bounds))
            frame.origin.x = NSMaxX(bounds) - NSWidth(frame);
        if (NSMaxY(frame) > NSMaxY(bounds))
            frame.origin.y = NSMaxY(bounds) - NSHeight(frame);
        if (NSMinY(frame) < NSMinY(bounds))
            frame.origin.y = NSMinY(bounds);
    }

    if (entry_rows == 0) {
        self.scrollBottom.active = NO;
        self.scrollZeroHeight.active = YES;
    } else {
        self.scrollZeroHeight.active = NO;
    }

    [self.panel setFrame:frame display:YES];

    if (entry_rows > 0)
        self.scrollBottom.active = YES;

    [self.panel invalidateShadow];
}

- (void)openOverWindow:(NSWindow *)window
{
    FootPicker *other = active_picker;
    if (other != nil && other != self && other.open)
        [other close];

    if (window == nil) {
        for (NSWindow *w in NSApp.orderedWindows) {
            if (w.isVisible && [w.contentView isKindOfClass:[FootSplitView class]]) {
                window = w.tabGroup.selectedWindow != nil ? w.tabGroup.selectedWindow : w;
                break;
            }
        }
    }

    [self createPanel];
    if (self.sourceCloseObserver != nil) {
        [NSNotificationCenter.defaultCenter removeObserver:self.sourceCloseObserver];
        self.sourceCloseObserver = nil;
    }
    self.sourceWindow = window;
    if (window != nil) {
        __weak FootPicker *weak_self = self;
        self.sourceCloseObserver = [NSNotificationCenter.defaultCenter
            addObserverForName:NSWindowWillCloseNotification
                        object:window
                         queue:NSOperationQueue.mainQueue
                    usingBlock:^(NSNotification *n) {
            [weak_self closeRestoringFocus:NO];
        }];
    }

    NSScreen *screen = (window != nil && window.screen != nil)
        ? window.screen : NSScreen.mainScreen;
    const NSRect vis = screen != nil ? screen.visibleFrame : NSZeroRect;
    self.visibleBounds = vis;

    NSRect frame;
    if (window != nil) {
        const NSRect w = window.frame;
        frame.size.width = MAX(MIN(self.preferredWidth, NSWidth(w) - 40), self.minWidth);
        frame.origin.x = round(NSMidX(w) - NSWidth(frame) / 2);
        frame.origin.y = NSMaxY(w) - MIN(80, NSHeight(w) / 4);
    } else {
        frame.size.width = self.preferredWidth;
        frame.origin.x = round(NSMidX(vis) - self.preferredWidth / 2);
        frame.origin.y = NSMaxY(vis) - round(NSHeight(vis) / 5);
    }
    frame.size.height = 0;
    self.anchorFrame = frame;

    /* Sit above both the source window and any visible Quake terminal */
    NSWindowLevel level = window != nil
        ? MAX(window.level, NSNormalWindowLevel) : NSNormalWindowLevel;
    struct terminal *qterm = quake_terminal();
    if (qterm != NULL && qterm->window != NULL && qterm->window->nswindow != NULL) {
        NSWindow *qwin = (__bridge NSWindow *)qterm->window->nswindow;
        if (qwin.isVisible)
            level = MAX(level, qwin.level + 1);
    }
    self.panel.level = level;

    self.open = YES;
    active_picker = self;
    self.hasDismissEvent = NO;
    self.dismissTime = 0;

    /* End any prior edit session and wipe stale undo history before resetting the field */
    [self.panel makeFirstResponder:nil];
    self.field.stringValue = @"";
    [self.panel.undoManager removeAllActions];
    [self.delegate picker:self queryDidChange:@""];
    [self.panel makeKeyAndOrderFront:nil];
    [self.panel makeFirstResponder:self.field];
    [self scheduleAnnouncement];
}

- (void)reloadSelectingRow:(NSInteger)targetRow
{
    [self.table reloadData];
    const NSInteger total = [self.delegate numberOfRowsInPicker:self];
    NSInteger sel = -1;
    if (targetRow >= 0 && targetRow < total && ![self isSeparatorRow:targetRow]) {
        sel = targetRow;
    } else {
        for (NSInteger r = 0; r < total; r++) {
            if (![self isSeparatorRow:r]) {
                sel = r;
                break;
            }
        }
    }

    if (sel >= 0) {
        [self.table selectRowIndexes:[NSIndexSet indexSetWithIndex:(NSUInteger)sel]
                byExtendingSelection:NO];
    }
    [self layoutPanel];
    if (sel >= 0)
        [self.table scrollRowToVisible:sel];
}

- (void)closeRestoringFocus:(BOOL)restore
{
    if (!self.open)
        return;

    [NSObject cancelPreviousPerformRequestsWithTarget:self
                                             selector:@selector(announceFiltered)
                                               object:nil];
    self.open = NO;
    if (active_picker == self)
        active_picker = nil;
    if (self.sourceCloseObserver != nil) {
        [NSNotificationCenter.defaultCenter removeObserver:self.sourceCloseObserver];
        self.sourceCloseObserver = nil;
    }

    /* Discard any in-progress IME composition and clear undo history cleanly */
    NSText *ed = self.field.currentEditor;
    if ([ed isKindOfClass:[NSTextView class]])
        [((NSTextView *)ed).inputContext discardMarkedText];
    [self.panel makeFirstResponder:nil];
    [self.panel.undoManager removeAllActions];

    /* Clear the table while open == NO BEFORE the delegate releases its backing model */
    [self.table reloadData];
    id<FootPickerDelegate> d = self.delegate;
    if ([d respondsToSelector:@selector(pickerDidClose:)])
        [d pickerDidClose:self];

    const BOOL was_key = self.panel.keyWindow;
    NSWindow *src = self.sourceWindow;
    [self.panel orderOut:nil];
    if (restore && was_key && src != nil && src.isVisible && !src.miniaturized)
        [src makeKeyWindow];
    self.sourceWindow = nil;
}

- (void)close
{
    [self closeRestoringFocus:YES];
}

- (BOOL)dismissedByEvent:(NSEvent *)event
{
    if (event == nil)
        return NO;

    BOOL matched = NO;
    if (self.hasDismissEvent) {
        matched = event.eventNumber == self.dismissEventNumber &&
                  event.timestamp == self.dismissEventTimestamp;
    } else if (self.dismissTime > 0) {
        matched = NSProcessInfo.processInfo.systemUptime - self.dismissTime < 0.08;
    }

    if (matched) {
        self.hasDismissEvent = NO;
        self.dismissTime = 0;
    }
    return matched;
}

- (void)announceWithCount:(BOOL)withCount priority:(NSAccessibilityPriorityLevel)priority
{
    if (!self.open || !NSWorkspace.sharedWorkspace.isVoiceOverEnabled)
        return;
    NSString *msg = [self.delegate picker:self announcementWithCount:withCount];
    if (msg.length > 0)
        accessibility_announce(msg, priority);
}

- (void)announceFiltered
{
    [self announceWithCount:YES priority:NSAccessibilityPriorityMedium];
}

- (void)scheduleAnnouncement
{
    [NSObject cancelPreviousPerformRequestsWithTarget:self
                                             selector:@selector(announceFiltered)
                                               object:nil];
    if (NSWorkspace.sharedWorkspace.isVoiceOverEnabled) {
        [self performSelector:@selector(announceFiltered)
                   withObject:nil
                   afterDelay:0.15];
    }
}

- (void)selectRow:(NSInteger)row
{
    [NSObject cancelPreviousPerformRequestsWithTarget:self
                                             selector:@selector(announceFiltered)
                                               object:nil];
    [self.table selectRowIndexes:[NSIndexSet indexSetWithIndex:(NSUInteger)row]
            byExtendingSelection:NO];
    [self.table scrollRowToVisible:row];
    [self announceWithCount:NO priority:NSAccessibilityPriorityHigh];
}

- (void)moveSelectionBy:(NSInteger)delta wrap:(BOOL)wrap
{
    const NSInteger total = [self.delegate numberOfRowsInPicker:self];
    if (total <= 0)
        return;

    NSMutableArray<NSNumber *> *selectable = [NSMutableArray arrayWithCapacity:(NSUInteger)total];
    const NSInteger cur_row = self.table.selectedRow;
    NSInteger cur_pos = -1;
    for (NSInteger r = 0; r < total; r++) {
        if (![self isSeparatorRow:r]) {
            if (r == cur_row)
                cur_pos = (NSInteger)selectable.count;
            [selectable addObject:@(r)];
        }
    }

    const NSInteger count = (NSInteger)selectable.count;
    if (count == 0)
        return;

    NSInteger next_pos;
    if (cur_pos < 0) {
        next_pos = delta >= 0 ? 0 : count - 1;
    } else if (wrap) {
        next_pos = (((cur_pos + delta) % count) + count) % count;
    } else {
        next_pos = MAX(0, MIN(cur_pos + delta, count - 1));
    }

    [self selectRow:selectable[(NSUInteger)next_pos].integerValue];
}

- (void)selectFirst
{
    const NSInteger total = [self.delegate numberOfRowsInPicker:self];
    for (NSInteger r = 0; r < total; r++) {
        if (![self isSeparatorRow:r]) {
            [self selectRow:r];
            return;
        }
    }
}

- (void)selectLast
{
    const NSInteger total = [self.delegate numberOfRowsInPicker:self];
    for (NSInteger r = total - 1; r >= 0; r--) {
        if (![self isSeparatorRow:r]) {
            [self selectRow:r];
            return;
        }
    }
}

- (void)clicked:(id)sender
{
    const NSInteger row = self.table.clickedRow;
    const NSInteger total = [self.delegate numberOfRowsInPicker:self];
    if (row >= 0 && row < total && ![self isSeparatorRow:row])
        [self.delegate picker:self didConfirmRow:row];
}

- (void)controlTextDidChange:(NSNotification *)notification
{
    NSCharacterSet *space = NSCharacterSet.whitespaceAndNewlineCharacterSet;
    NSString *typed = [self.field.stringValue stringByTrimmingCharactersInSet:space];
    [self.delegate picker:self queryDidChange:typed];
    [self scheduleAnnouncement];
}

- (BOOL)control:(NSControl *)control textView:(NSTextView *)view doCommandBySelector:(SEL)selector
{
    if (selector == @selector(moveUp:) || selector == @selector(insertBacktab:)) {
        [self moveSelectionBy:-1 wrap:YES];
    } else if (selector == @selector(moveDown:) || selector == @selector(insertTab:)) {
        [self moveSelectionBy:1 wrap:YES];
    } else if (selector == @selector(scrollPageUp:) || selector == @selector(pageUp:)) {
        [self moveSelectionBy:-(NSInteger)self.maxRows wrap:NO];
    } else if (selector == @selector(scrollPageDown:) || selector == @selector(pageDown:)) {
        [self moveSelectionBy:(NSInteger)self.maxRows wrap:NO];
    } else if (selector == @selector(insertNewline:) ||
               selector == @selector(insertNewlineIgnoringFieldEditor:))
    {
        const NSInteger row = self.table.selectedRow;
        const NSInteger total = [self.delegate numberOfRowsInPicker:self];
        if (row >= 0 && row < total && ![self isSeparatorRow:row])
            [self.delegate picker:self didConfirmRow:row];
    } else if (selector == @selector(cancelOperation:)) {
        [self close];
    } else {
        return NO;
    }
    return YES;
}

- (void)windowDidResignKey:(NSNotification *)notification
{
    if (!self.open)
        return;

    NSEvent *event = NSApp.currentEvent;
    if (event != nil && event.type == NSEventTypeLeftMouseDown) {
        self.dismissEventNumber = event.eventNumber;
        self.dismissEventTimestamp = event.timestamp;
        self.hasDismissEvent = YES;
    } else {
        self.hasDismissEvent = NO;
    }
    self.dismissTime = NSProcessInfo.processInfo.systemUptime;
    [self close];
}

- (NSInteger)numberOfRowsInTableView:(NSTableView *)table
{
    if (!self.open)
        return 0;
    return [self.delegate numberOfRowsInPicker:self];
}

- (CGFloat)tableView:(NSTableView *)table heightOfRow:(NSInteger)row
{
    return [self isSeparatorRow:row] ? SEPARATOR_HEIGHT : self.defaultRowHeight;
}

- (BOOL)tableView:(NSTableView *)table shouldSelectRow:(NSInteger)row
{
    const NSInteger total = [self.delegate numberOfRowsInPicker:self];
    return row >= 0 && row < total && ![self isSeparatorRow:row];
}

- (NSTableRowView *)tableView:(NSTableView *)table rowViewForRow:(NSInteger)row
{
    FootPickerRowView *view = [table makeViewWithIdentifier:@"row" owner:nil];
    if (view == nil) {
        view = [[FootPickerRowView alloc] init];
        view.identifier = @"row";
    }

    if ([self isSeparatorRow:row]) {
        view.separator = YES;
        view.splitPos = FootPickerSplitNone;
        view.selectionHighlightStyle = NSTableViewSelectionHighlightStyleNone;
        view.accessibilityElement = NO;
        view.accessibilityHidden = YES;
    } else {
        view.separator = NO;
        id<FootPickerDelegate> d = self.delegate;
        view.splitPos = [d respondsToSelector:@selector(picker:splitPositionForRow:)]
            ? [d picker:self splitPositionForRow:row] : FootPickerSplitNone;
        view.selectionHighlightStyle = NSTableViewSelectionHighlightStyleRegular;
        view.accessibilityElement = YES;
        view.accessibilityHidden = NO;
    }
    [view setNeedsDisplay:YES];
    return view;
}

- (NSView *)tableView:(NSTableView *)table
   viewForTableColumn:(NSTableColumn *)column
                  row:(NSInteger)row
{
    if ([self isSeparatorRow:row])
        return separator_cell(table);
    return [self.delegate picker:self viewForTableColumn:column row:row];
}

@end

bool
picker_is_open(void)
{
    FootPicker *p = active_picker;
    return p != nil && p.open;
}

void
picker_close_active(void)
{
    FootPicker *p = active_picker;
    if (p != nil && p.open)
        [p close];
}

void
picker_warmup_all(void)
{
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
            themes_warmup();
            settings_warmup();
            dispatch_async(dispatch_get_main_queue(), ^{
                if (app_wayland() == NULL)
                    return;
                palette_warmup();
                switcher_warmup();
            });
        });
    });
}
