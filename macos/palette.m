#import "app.h"
#import "picker.h"

#include <ctype.h>

/*
 * View > Command Palette (Cmd+Shift+P, as Ghostty's and Sublime Text's):
 * what the menus have, found by typing. That's the other machines too
 * (Shell > New Window on, New Tab on), the color themes (View > Theme),
 * the settings (foot > Settings) and the windows (Window): nothing is
 * listed here, so what the menus get, the palette has. What has a
 * check mark in the menus has one here. The settings come last: the
 * list starts with the commands.
 *
 * A command is its menu item, with the target it has while the
 * terminal's window is still key (the palette's panel is, while it's
 * open).
 */

#define WIDTH 480
#define MIN_WIDTH 280
#define MAX_ROWS 12

@implementation FootCommand
@end

/* Distinct panel class name kept for smoke-driver.m and capture-driver.m */
@interface FootPalettePanel : FootPickerPanel
@end

@implementation FootPalettePanel
@end

NSString *
palette_shortcut(NSMenuItem *item)
{
    NSString *key = item.keyEquivalent;
    if (key.length == 0)
        return @"";

    NSEventModifierFlags mods = item.keyEquivalentModifierMask;
    const unichar c = [key characterAtIndex:0];
    if (c < 0x80 && isupper(c))
        mods |= NSEventModifierFlagShift;

    NSString *name;
    switch (c) {
    case '\r': name = @"↩"; break;
    case '\t': name = @"⇥"; break;
    case ' ': name = @"Space"; break;
    case 0x1b: name = @"⎋"; break;
    case '\b': case 0x7f: name = @"⌫"; break;
    case NSUpArrowFunctionKey: name = @"↑"; break;
    case NSDownArrowFunctionKey: name = @"↓"; break;
    case NSLeftArrowFunctionKey: name = @"←"; break;
    case NSRightArrowFunctionKey: name = @"→"; break;
    default:
        name = c >= NSF1FunctionKey && c <= NSF35FunctionKey
            ? [NSString stringWithFormat:@"F%d", c - NSF1FunctionKey + 1]
            : key.uppercaseString;
        break;
    }

    return [NSString stringWithFormat:@"%@%@%@%@%@",
            mods & NSEventModifierFlagControl ? @"⌃" : @"",
            mods & NSEventModifierFlagOption ? @"⌥" : @"",
            mods & NSEventModifierFlagShift ? @"⇧" : @"",
            mods & NSEventModifierFlagCommand ? @"⌘" : @"", name];
}

NSString *
palette_title(NSMenuItem *item)
{
    /* The submenus it's in, from the menu bar's menu down: as collect() goes */
    NSMutableArray<NSMenuItem *> *parents = [NSMutableArray array];
    for (NSMenu *menu = item.menu;
         menu.supermenu != nil && menu.supermenu != NSApp.mainMenu;
         menu = menu.supermenu)
    {
        const NSInteger index = [menu.supermenu indexOfItemWithSubmenu:menu];
        if (index < 0)
            break;
        [parents insertObject:[menu.supermenu itemAtIndex:index] atIndex:0];
    }

    NSString *prefix = nil;
    BOOL path = NO;
    for (NSMenuItem *parent in parents) {
        prefix = prefix == nil ? parent.title
            : path ? [NSString stringWithFormat:@"%@: %@", prefix, parent.title] : prefix;
        path = path || parent.tag == MENU_TAG_PATH || parent.tag == MENU_TAG_TITLES;
    }

    return prefix != nil && ![item.title hasPrefix:prefix]
        ? [NSString stringWithFormat:@"%@: %@", prefix, item.title] : item.title;
}

/*
 * The menu's items that can be chosen now, and its submenus'. Those of
 * a submenu have its title first (e.g. "New Window on: This Mac");
 * 'prefix' is the outermost one's (nil: 'menu' is one of the menu
 * bar's). With 'path',
 * the submenus' in between as well (MENU_TAG_PATH, whose go to 'last',
 * and MENU_TAG_TITLES).
 */
/*
 * As NSApp's targetForAction:to:from: finds it, in 'first's responder
 * chain instead of the key window's: and whether it can be chosen there
 */
static id
target_from(NSResponder *first, NSMenuItem *item)
{
    id target = item.target;

    if (target == nil) {
        for (NSResponder *r = first; r != nil && target == nil; r = r.nextResponder) {
            if ([r respondsToSelector:item.action])
                target = r;
        }

        NSWindow *window = [first isKindOfClass:NSView.class] ? ((NSView *)first).window : nil;
        const id candidates[] = {window.delegate, NSApp, NSApp.delegate};
        for (size_t i = 0; i < sizeof(candidates) / sizeof(candidates[0]); i++) {
            if (target == nil && [candidates[i] respondsToSelector:item.action])
                target = candidates[i];
        }
    }

    if (target == nil || ![target respondsToSelector:item.action])
        return nil;

    if ([target respondsToSelector:@selector(validateMenuItem:)])
        return [target validateMenuItem:item] ? target : nil;
    if ([target respondsToSelector:@selector(validateUserInterfaceItem:)])
        return [target validateUserInterfaceItem:item] ? target : nil;
    return target;
}

/*
 * 'first': the terminal's view (foot @, control.m); nil: the key
 * window's. 'all': those that can't be chosen now too (without a target)
 */
static void
collect(NSMenu *menu, NSString *prefix, BOOL path, NSResponder *first, BOOL all,
        NSMutableArray<FootCommand *> *commands, NSMutableArray<FootCommand *> *last)
{
    /* Some are filled when they're opened */
    id<NSMenuDelegate> delegate = menu.delegate;
    if ([delegate respondsToSelector:@selector(menuNeedsUpdate:)])
        [delegate menuNeedsUpdate:menu];
    [menu update];

    /* (Their keys, if foot.ini has some: they're new items each time) */
    shortcuts_menu_filled(menu);

    for (NSMenuItem *item in menu.itemArray) {
        if (item.separatorItem || item.hidden || item.alternate)
            continue;

        if (item.submenu != nil) {
            if (item.submenu != NSApp.servicesMenu) {
                NSString *title = prefix == nil ? item.title
                    : path ? [NSString stringWithFormat:@"%@: %@", prefix, item.title] : prefix;
                const BOOL tagged = item.tag == MENU_TAG_PATH;
                collect(item.submenu, title, path || tagged || item.tag == MENU_TAG_TITLES, first,
                        all, tagged ? last : commands, last);
            }
            continue;
        }

        if (item.action == NULL || (!all && item.action == @selector(showCommandPalette:)))
            continue;

        /* (The menu enables its items for the key window) */
        id target;
        if (all)
            target = nil;
        else if (first != nil)
            target = target_from(first, item);
        else
            target = item.enabled ? [NSApp targetForAction:item.action to:item.target from:item] : nil;
        if (target == nil && !all)
            continue;

        FootCommand *command = [[FootCommand alloc] init];
        command.title = prefix != nil && ![item.title hasPrefix:prefix]
            ? [NSString stringWithFormat:@"%@: %@", prefix, item.title] : item.title;
        command.shortcut = palette_shortcut(item);
        command.checked = item.state == NSControlStateValueOn;
        command.item = item;
        command.target = target;
        [commands addObject:command];
    }
}

static NSTableCellView *
cell_view(NSTableView *table, NSString *identifier, NSTextAlignment alignment)
{
    NSTableCellView *cell = [table makeViewWithIdentifier:identifier owner:nil];
    if (cell != nil)
        return cell;

    cell = [[NSTableCellView alloc] init];
    cell.identifier = identifier;

    const BOOL right = (alignment == NSTextAlignmentRight);
    NSTextField *label = [NSTextField labelWithString:@""];
    label.alignment = alignment;
    label.font = right
        ? [NSFont monospacedDigitSystemFontOfSize:11.5 weight:NSFontWeightRegular]
        : [NSFont systemFontOfSize:13 weight:NSFontWeightRegular];
    label.lineBreakMode = NSLineBreakByTruncatingTail;
    label.translatesAutoresizingMaskIntoConstraints = NO;
    [cell addSubview:label];
    cell.textField = label;

    [NSLayoutConstraint activateConstraints:@[
        [label.leadingAnchor constraintEqualToAnchor:cell.leadingAnchor constant:right ? 4 : 18],
        [label.trailingAnchor constraintEqualToAnchor:cell.trailingAnchor constant:right ? -18 : -8],
        [label.centerYAnchor constraintEqualToAnchor:cell.centerYAnchor],
    ]];
    return cell;
}

static NSArray<FootCommand *> *
commands_of(NSResponder *first, BOOL all)
{
    NSMutableArray<FootCommand *> *commands = [NSMutableArray array];
    NSMutableArray<FootCommand *> *last = [NSMutableArray array];

    app_menus_for(first);
    for (NSMenuItem *item in NSApp.mainMenu.itemArray) {
        if (item.submenu != nil)
            collect(item.submenu, nil, NO, first, all, commands, last);
    }
    app_menus_for(nil);

    /* The settings: many, and below what one does more often */
    [commands addObjectsFromArray:last];
    return commands;
}

NSArray<FootCommand *> *
palette_commands(NSResponder *first)
{
    return commands_of(first, NO);
}

bool
palette_run_item(NSResponder *first, NSMenuItem *item)
{
    id target = first != nil ? target_from(first, item)
        : item.enabled ? [NSApp targetForAction:item.action to:item.target from:item] : nil;
    if (target == nil)
        return false;

    [NSApp sendAction:item.action to:target from:item];
    return true;
}

void
palette_run(FootCommand *command)
{
    /* The item's menu may be filled anew meanwhile: the item itself is the sender */
    [NSApp sendAction:command.item.action to:command.target from:command.item];
}

@interface FootPalette : NSObject <FootPickerDelegate>
@property (nonatomic) FootPicker *picker;
@property (nonatomic) NSArray<FootCommand *> *commands;
@property (nonatomic) NSArray<FootCommand *> *shown;    /* Those matching what's typed */

/* A command is chosen for something else than running it: all there are; and what the field says */
@property (nonatomic, copy) void (^pick)(FootCommand *command);
@property (nonatomic, copy) NSString *prompt;
@end

@implementation FootPalette

- (instancetype)init
{
    self = [super init];
    if (self == nil)
        return nil;

    _picker = [[FootPicker alloc] initWithDelegate:self
                                        panelClass:[FootPalettePanel class]
                                             width:WIDTH
                                          minWidth:MIN_WIDTH
                                           maxRows:MAX_ROWS];
    _picker.accessibilityTitle = @"Command Palette";
    _picker.fieldAccessibilityLabel = @"Filter commands";
    _picker.placeholderString = @"Search commands…";
    return self;
}

- (void)picker:(FootPicker *)picker configureTable:(NSTableView *)table
{
    NSTableColumn *title = [[NSTableColumn alloc] initWithIdentifier:@"title"];
    title.resizingMask = NSTableColumnAutoresizingMask;
    [table addTableColumn:title];

    NSTableColumn *keys = [[NSTableColumn alloc] initWithIdentifier:@"shortcut"];
    keys.width = keys.minWidth = keys.maxWidth = 96;
    keys.resizingMask = NSTableColumnNoResizing;
    [table addTableColumn:keys];

    table.rowHeight = 30;
    table.intercellSpacing = NSZeroSize;
    table.columnAutoresizingStyle = NSTableViewFirstColumnOnlyAutoresizingStyle;
    table.accessibilityLabel = @"Commands";
}

/*
 * Those with all the words typed, in the menus' order; first those
 * starting with what's typed.
 */
- (void)picker:(FootPicker *)picker queryDidChange:(NSString *)typed
{
    const NSStringCompareOptions options = NSCaseInsensitiveSearch | NSDiacriticInsensitiveSearch;
    NSCharacterSet *space = NSCharacterSet.whitespaceAndNewlineCharacterSet;
    NSArray<NSString *> *words = [typed componentsSeparatedByCharactersInSet:space];

    NSMutableArray<FootCommand *> *first = [NSMutableArray array];
    NSMutableArray<FootCommand *> *others = [NSMutableArray array];

    for (FootCommand *command in self.commands) {
        BOOL matches = YES;
        for (NSString *word in words) {
            if (word.length > 0 &&
                [command.title rangeOfString:word options:options].location == NSNotFound)
            {
                matches = NO;
                break;
            }
        }
        if (!matches)
            continue;

        const BOOL starts = typed.length > 0 &&
            [command.title rangeOfString:typed options:options | NSAnchoredSearch].location == 0;
        [(starts ? first : others) addObject:command];
    }

    [first addObjectsFromArray:others];
    self.shown = first;
    [picker reloadSelectingRow:first.count > 0 ? 0 : -1];
}

- (NSString *)picker:(FootPicker *)picker announcementWithCount:(BOOL)withCount
{
    const NSUInteger count = self.shown.count;
    if (count == 0)
        return @"No matching commands";

    const NSInteger row = picker.table.selectedRow;
    if (row < 0 || (NSUInteger)row >= count)
        return nil;

    FootCommand *cmd = self.shown[(NSUInteger)row];
    NSMutableArray<NSString *> *parts = [NSMutableArray arrayWithObject:cmd.title];
    if (cmd.shortcut.length > 0)
        [parts addObject:cmd.shortcut];
    else if (cmd.checked)
        [parts addObject:@"checked"];
    if (withCount) {
        [parts addObject:[NSString stringWithFormat:@"%lu %@",
                          (unsigned long)count, count == 1 ? @"match" : @"matches"]];
    }
    return [parts componentsJoinedByString:@", "];
}

- (void)show
{
    /* Close any other open picker before reading the key window's menu items */
    picker_close_active();

    NSWindow *window = NSApp.keyWindow != nil ? NSApp.keyWindow : NSApp.mainWindow;
    self.commands = commands_of(nil, self.pick != nil);

    NSString *prompt = self.pick != nil && self.prompt.length > 0 ? self.prompt : nil;
    self.picker.accessibilityTitle = prompt != nil ? prompt : @"Command Palette";
    self.picker.fieldAccessibilityLabel = prompt != nil ? prompt : @"Filter commands";
    self.picker.placeholderString = prompt != nil
        ? prompt : @"Search commands…";

    [self.picker openOverWindow:window];
}

- (void)close
{
    [self.picker close];
}

- (void)pickerDidClose:(FootPicker *)picker
{
    self.pick = nil;
    self.commands = self.shown = nil;
}

- (void)picker:(FootPicker *)picker didConfirmRow:(NSInteger)row
{
    if (row < 0 || (NSUInteger)row >= self.shown.count)
        return;

    FootCommand *command = self.shown[(NSUInteger)row];
    void (^pick)(FootCommand *) = self.pick;
    [picker close];

    if (pick != nil)
        pick(command);
    else
        palette_run(command);
}

- (NSInteger)numberOfRowsInPicker:(FootPicker *)picker
{
    return (NSInteger)self.shown.count;
}

- (NSView *)picker:(FootPicker *)picker
viewForTableColumn:(NSTableColumn *)column
               row:(NSInteger)row
{
    FootCommand *command = self.shown[(NSUInteger)row];

    if ([column.identifier isEqualToString:@"title"]) {
        NSTableCellView *cell = cell_view(picker.table, @"title", NSTextAlignmentNatural);
        cell.textField.stringValue = command.title;
        return cell;
    }

    NSTableCellView *cell = cell_view(picker.table, @"shortcut", NSTextAlignmentRight);
    cell.textField.stringValue = command.shortcut.length == 0 && command.checked
        ? @"✓" : command.shortcut;
    cell.textField.textColor = NSColor.secondaryLabelColor;
    return cell;
}

@end

static FootPalette *palette;

void
palette_warmup(void)
{
    if (palette == nil)
        palette = [[FootPalette alloc] init];
    [palette.picker warmUp];
}

void
palette_toggle(void)
{
    if (palette == nil)
        palette = [[FootPalette alloc] init];

    if (palette.picker.open)
        [palette close];
    else
        [palette show];
}

void
palette_pick(NSString *prompt, void (^picked)(FootCommand *command))
{
    if (palette == nil)
        palette = [[FootPalette alloc] init];

    picker_close_active();
    palette.pick = picked;
    palette.prompt = prompt;
    [palette show];
}

void
palette_close(void)
{
    if (palette != nil && palette.picker.open)
        [palette close];
}

bool
palette_is_open(void)
{
    return palette != nil && palette.picker.open;
}
