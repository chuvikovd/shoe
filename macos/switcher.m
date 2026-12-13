#import "app.h"
#import "split-view.h"

#import <Carbon/Carbon.h>

#include <libproc.h>
#include <stdlib.h>
#include <string.h>

#include "session.h"
#include "status.h"
#include "terminal.h"

/*
 * Window > Switch Terminal (Cmd+P): fuzzy switcher across all open
 * terminals (windows, tabs, splits, remote SSH sessions, and the Quake
 * terminal), showing live Program Status, host, folder, and foreground
 * program.
 *
 * When empty, the current terminal goes last; unfocused waiting terminals
 * (blocked, error, done) appear first, followed by other terminals in
 * most-recently-used order (so Cmd+P + Return toggles back to your
 * previous terminal unless another terminal needs attention).
 *
 * Typing matches across title, host, program (substring + fuzzy
 * subsequence), shortened folder and status message (substring), and
 * status keywords / "quake" (exact/prefix word match).
 */

#define WIDTH 620
#define HEADER 51
#define MARGIN 6
#define ROW_HEIGHT 44
#define MAX_ROWS 10

/* Borderless windows don't become key */
@interface FootSwitcherPanel : NSPanel
@property (nonatomic, copy) BOOL (^onKey)(NSEvent *event);
@end

@implementation FootSwitcherPanel
- (BOOL)canBecomeKeyWindow
{
    return YES;
}

- (BOOL)performKeyEquivalent:(NSEvent *)event
{
    if (self.onKey != nil && self.onKey(event))
        return YES;
    return [super performKeyEquivalent:event];
}
@end

@interface FootTerminalEntry : NSObject
@property (nonatomic) struct terminal *term;
@property (nonatomic) struct wl_window *win;
@property (nonatomic) uint64_t switcherId;

@property (nonatomic, copy) NSString *title;
@property (nonatomic, copy) NSString *subtitle;
@property (nonatomic, copy) NSString *shortCwd;
@property (nonatomic, copy) NSString *program;
@property (nonatomic, copy) NSString *host;
@property (nonatomic, copy) NSString *hostTitle;
@property (nonatomic, copy) NSString *hostBadge;

@property (nonatomic) enum status_state status;
@property (nonatomic) int progress;
@property (nonatomic, copy) NSString *statusText;
@property (nonatomic, copy) NSString *statusApp;
@property (nonatomic, copy) NSString *statusLabel;
@property (nonatomic, copy) NSArray<NSString *> *statusTokens;

@property (nonatomic) BOOL quake;
@property (nonatomic) BOOL current;
@property (nonatomic) uint64_t focusSerial;
@property (nonatomic) int score;
@end

@implementation FootTerminalEntry
@end

static bool switcher_switching;
static uint64_t next_switcher_id;

static uint64_t
switcher_id_of(struct wl_window *win)
{
    if (win->switcher_id == 0)
        win->switcher_id = ++next_switcher_id;
    return win->switcher_id;
}

static NSString *
safe_string(const char *s)
{
    if (s == NULL || s[0] == '\0')
        return @"";
    NSString *str = [NSString stringWithUTF8String:s];
    return str != nil ? str : @"";
}

static NSString *
shorten_home(NSString *path)
{
    if (path.length == 0)
        return @"";
    static NSString *home;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        const char *h = getenv("HOME");
        home = (h != NULL && h[0] == '/') ? [NSString stringWithUTF8String:h] : nil;
    });
    if (home.length > 1) {
        if ([path isEqualToString:home])
            return @"~";
        NSString *prefix = [home stringByAppendingString:@"/"];
        if ([path hasPrefix:prefix])
            return [@"~/" stringByAppendingString:[path substringFromIndex:prefix.length]];
    }
    return path;
}

static NSString *
program_of(const struct terminal *term, bool is_remote)
{
    /* On remote machines, PIDs belong to the remote host, not this Mac */
    if (is_remote)
        return @"";

    const pid_t pids[] = {terminal_foreground_pgrp(term), terminal_pid(term)};
    for (size_t i = 0; i < sizeof(pids) / sizeof(pids[0]); i++) {
        char name[2 * MAXCOMLEN + 1];
        if (pids[i] > 0 && proc_name(pids[i], name, sizeof(name)) > 0)
            return safe_string(name);
    }
    return @"";
}

static int
status_urgency(enum status_state state)
{
    switch (state) {
    case STATUS_BLOCKED: return 4;
    case STATUS_ERROR:   return 3;
    case STATUS_DONE:    return 2;
    case STATUS_WORKING: return 1;
    case STATUS_IDLE:
    case STATUS_NONE:
    default:
        return 0;
    }
}

static NSString *
status_glyph(enum status_state state, int progress)
{
    switch (state) {
    case STATUS_BLOCKED: return @"●";
    case STATUS_ERROR:   return @"✕";
    case STATUS_DONE:    return @"✓";
    case STATUS_WORKING:
        return progress < 0 ? @"◌" : progress < 25 ? @"○" : progress < 50 ? @"◔"
             : progress < 75 ? @"◑" : progress < 100 ? @"◕" : @"●";
    case STATUS_IDLE:
    case STATUS_NONE:
    default:
        return @"";
    }
}

static NSColor *
status_color(enum status_state state)
{
    switch (state) {
    case STATUS_BLOCKED: return NSColor.systemOrangeColor;
    case STATUS_ERROR:   return NSColor.systemRedColor;
    case STATUS_DONE:    return NSColor.systemGreenColor;
    case STATUS_WORKING:
    case STATUS_IDLE:
    case STATUS_NONE:
    default:
        return NSColor.secondaryLabelColor;
    }
}

static BOOL
is_boundary_cp(uint32_t cp)
{
    return cp == ' ' || cp == '/' || cp == '-' || cp == '_' || cp == ':' || cp == '.' || cp == '~';
}

/* Convert an NSString into an array of UTF-32 code points (surrogate-safe) */
static size_t
to_utf32(NSString *s, uint32_t **out)
{
    *out = NULL;
    if (s.length == 0)
        return 0;
    NSData *data = [s dataUsingEncoding:NSUTF32LittleEndianStringEncoding];
    if (data == nil || data.length == 0)
        return 0;
    const size_t n = data.length / sizeof(uint32_t);
    uint32_t *buf = malloc(n * sizeof(uint32_t));
    if (buf == NULL)
        return 0;
    memcpy(buf, data.bytes, n * sizeof(uint32_t));
    *out = buf;
    return n;
}

static int
substring_word_score(NSString *word, NSString *field)
{
    if (word.length == 0 || field.length == 0)
        return 0;

    const NSStringCompareOptions opts = NSCaseInsensitiveSearch | NSDiacriticInsensitiveSearch;
    const NSRange sub = [field rangeOfString:word options:opts];
    if (sub.location == NSNotFound)
        return 0;

    /* Substring matches always score >= 70 (higher than any subsequence fuzzy match) */
    int score = 100;
    if (sub.location == 0)
        score += 45;
    else if (is_boundary_cp([field characterAtIndex:sub.location - 1]))
        score += 30;
    if (sub.length == field.length)
        score += 20;
    score -= (int)MIN(sub.location, (NSUInteger)30);
    return MAX(score, 70);
}

/*
 * Score a single query word against a high-signal field (title, host, program).
 * Prefers exact prefix / word-boundary substring matches, then UTF-32
 * subsequence fuzzy matches with consecutive-character and boundary bonuses.
 */
static int
fuzzy_word_score(NSString *word, NSString *field)
{
    const int sub = substring_word_score(word, field);
    if (sub > 0)
        return sub;

    if (word.length == 0 || field.length == 0)
        return 0;

    const NSStringCompareOptions opts = NSCaseInsensitiveSearch | NSDiacriticInsensitiveSearch;
    NSString *w_fold = [word stringByFoldingWithOptions:opts locale:nil];
    NSString *f_fold = [field stringByFoldingWithOptions:opts locale:nil];

    uint32_t *wcp = NULL, *fcp = NULL;
    const size_t wlen = to_utf32(w_fold, &wcp);
    const size_t flen = to_utf32(f_fold, &fcp);
    if (wlen == 0 || wlen > flen) {
        free(wcp);
        free(fcp);
        return 0;
    }

    /* Original code points for CamelCase detection only when lengths align */
    uint32_t *orig = NULL;
    const size_t olen = to_utf32(field, &orig);
    NSCharacterSet *upper = NSCharacterSet.uppercaseLetterCharacterSet;

    int score = 20;
    size_t wi = 0;
    size_t prev = SIZE_MAX;

    for (size_t fi = 0; fi < flen && wi < wlen; fi++) {
        if (fcp[fi] != wcp[wi])
            continue;

        score += 10;
        if (fi == 0)
            score += 18;
        else if (prev != SIZE_MAX && fi == prev + 1)
            score += 15;
        else if (is_boundary_cp(fcp[fi - 1]))
            score += 12;
        else if (olen == flen &&
                 [upper longCharacterIsMember:orig[fi]] &&
                 ![upper longCharacterIsMember:orig[fi - 1]])
        {
            score += 10;
        }

        prev = fi;
        wi++;
    }

    free(wcp);
    free(fcp);
    free(orig);

    if (wi < wlen)
        return 0;

    /* Scale subsequence score into 1..69 so true substring matches (>= 70) always win */
    score -= (int)MIN(flen - wlen, (size_t)25);
    if (score < 1)
        return 1;
    const int capped = 1 + ((score * 68) / (int)(wlen * 28 + 20));
    return MIN(MAX(capped, 1), 69);
}

/* Exact or prefix match for status keywords (so "error" never fuzzy-matches unrelated paths) */
static int
token_prefix_score(NSString *word, NSArray<NSString *> *tokens)
{
    if (word.length == 0 || tokens.count == 0)
        return 0;

    const NSStringCompareOptions opts =
        NSCaseInsensitiveSearch | NSDiacriticInsensitiveSearch | NSAnchoredSearch;
    int best = 0;
    for (NSString *tok in tokens) {
        if (tok.length < word.length)
            continue;
        if ([tok rangeOfString:word options:opts].location == 0) {
            const int s = (tok.length == word.length) ? 160 : 130;
            if (s > best)
                best = s;
        }
    }
    return best;
}

static int
entry_match_score(FootTerminalEntry *e, NSArray<NSString *> *words)
{
    int total = 0;
    for (NSString *word in words) {
        if (word.length == 0)
            continue;

        int best = 0;
        int s;

        /* High-signal fields: substring + fuzzy subsequence */
        s = (fuzzy_word_score(word, e.title) * 135) / 100;
        if (s > best) best = s;

        s = (fuzzy_word_score(word, e.hostTitle) * 120) / 100;
        if (s > best) best = s;

        s = (fuzzy_word_score(word, e.host) * 115) / 100;
        if (s > best) best = s;

        s = (fuzzy_word_score(word, e.program) * 115) / 100;
        if (s > best) best = s;

        /* Status keywords & "quake": exact or prefix word match only */
        s = (token_prefix_score(word, e.statusTokens) * 115) / 100;
        if (s > best) best = s;

        if (e.quake) {
            s = (token_prefix_score(word, @[@"quake"]) * 115) / 100;
            if (s > best) best = s;
        }

        /* Shortened cwd and status message: substring only (no noisy subsequence hits) */
        s = substring_word_score(word, e.statusText);
        if (s > best) best = s;

        s = substring_word_score(word, e.shortCwd);
        if (s > best) best = s;

        if (best == 0)
            return 0;
        total += best;
    }
    return total;
}

static struct terminal *
focused_in_window(struct wayland *wayl, NSWindow *window)
{
    if (window == nil)
        return NULL;

    tll_foreach(wayl->terms, it) {
        struct wl_window *win = it->item->window;
        if (win == NULL || win->nswindow != (__bridge void *)window ||
            it->item->shutdown.in_progress)
        {
            continue;
        }
        if (((__bridge FootSplitView *)win->splits).focused == win)
            return it->item;
    }
    return NULL;
}

static struct terminal *
active_terminal(void)
{
    const struct seat *seat = app_seat();
    if (seat != NULL && seat->kbd_focus != NULL &&
        seat->kbd_focus->window != NULL && !seat->kbd_focus->shutdown.in_progress)
    {
        return seat->kbd_focus;
    }

    struct wayland *wayl = app_wayland();
    if (wayl == NULL)
        return NULL;

    struct terminal *term = focused_in_window(wayl, NSApp.keyWindow);
    if (term == NULL)
        term = focused_in_window(wayl, NSApp.mainWindow);

    /* Shoe isn't in front: use its frontmost terminal window (as control.m) */
    for (NSWindow *window in NSApp.orderedWindows) {
        if (term != NULL)
            break;
        term = focused_in_window(wayl, window);
    }
    return term;
}

static NSArray<FootTerminalEntry *> *
collect_entries(void)
{
    struct wayland *wayl = app_wayland();
    if (wayl == NULL)
        return @[];

    const struct terminal *current = active_terminal();
    NSMutableArray<FootTerminalEntry *> *entries = [NSMutableArray array];

    tll_foreach(wayl->terms, it) {
        struct terminal *term = it->item;
        struct wl_window *win = term->window;
        if (win == NULL || win->nswindow == NULL || term->shutdown.in_progress)
            continue;

        const char *host = term->session != NULL ? session_link_host(term->session) : NULL;
        const bool is_remote = host != NULL && host[0] != '\0';

        FootTerminalEntry *e = [[FootTerminalEntry alloc] init];
        e.term = term;
        e.win = win;
        e.switcherId = switcher_id_of(win);
        e.quake = win->quake;
        e.current = (term == current);
        e.focusSerial = win->focus_serial;

        NSString *cwd = safe_string(term->cwd);
        NSString *short_cwd = shorten_home(cwd);
        NSString *program = program_of(term, is_remote);
        NSString *raw_title = safe_string(win->fixed_title != NULL
                                          ? win->fixed_title : term->window_title);

        if (raw_title.length > 0)
            e.title = raw_title;
        else if (program.length > 0)
            e.title = program;
        else if (short_cwd.length > 0)
            e.title = short_cwd;
        else
            e.title = @"Shoe";

        e.shortCwd = short_cwd;
        e.program = program;

        if (is_remote) {
            e.host = safe_string(host);
            e.hostTitle = connections_title(e.host);
            e.hostBadge = connections_badge(e.host);
        } else {
            e.host = @"";
            e.hostTitle = @"";
            e.hostBadge = @"";
        }

        struct status_record status;
        if (status_get(term, &status)) {
            e.status = status.state;
            e.progress = status.progress;
            e.statusText = safe_string(status.msg != NULL ? status.msg : status.title);
            e.statusApp = safe_string(status.app);

            switch (status.state) {
            case STATUS_BLOCKED:
                e.statusLabel = status.kind == STATUS_KIND_PERMISSION ? @"permission"
                    : status.kind == STATUS_KIND_AUTH ? @"auth"
                    : status.kind == STATUS_KIND_QUESTION ? @"question" : @"waiting";
                break;
            case STATUS_ERROR:
                e.statusLabel = @"error";
                break;
            case STATUS_DONE:
                e.statusLabel = @"done";
                break;
            case STATUS_WORKING:
                e.statusLabel = status.progress >= 0
                    ? [NSString stringWithFormat:@"%d%%", status.progress] : @"working";
                break;
            case STATUS_IDLE:
            case STATUS_NONE:
            default:
                e.statusLabel = @"";
                break;
            }

            NSMutableArray<NSString *> *tokens = [NSMutableArray array];
            const char *sname = status_state_name(status.state);
            if (sname != NULL)
                [tokens addObject:@(sname)];
            if (status.state == STATUS_BLOCKED)
                [tokens addObject:@"waiting"];
            if (e.statusLabel.length > 0)
                [tokens addObject:e.statusLabel];
            if (e.statusApp.length > 0)
                [tokens addObject:e.statusApp];
            e.statusTokens = tokens;
        } else {
            e.status = STATUS_NONE;
            e.progress = -1;
            e.statusText = @"";
            e.statusApp = @"";
            e.statusLabel = @"";
            e.statusTokens = @[];
        }

        /* Subtitle: status text (if any), shortened folder, and foreground program */
        NSMutableArray<NSString *> *sub = [NSMutableArray array];
        if (e.statusText.length > 0)
            [sub addObject:e.statusText];
        if (short_cwd.length > 0 && ![short_cwd isEqualToString:e.title])
            [sub addObject:short_cwd];
        if (program.length > 0 &&
            [e.title rangeOfString:program options:NSCaseInsensitiveSearch].location == NSNotFound)
        {
            [sub addObject:program];
        }
        e.subtitle = [sub componentsJoinedByString:@" · "];

        [entries addObject:e];
    }

    return entries;
}

@interface FootSwitcherCell : NSTableCellView
@property (nonatomic) NSTextField *primary;
@property (nonatomic) NSTextField *secondary;
@end

@implementation FootSwitcherCell
@end

static FootSwitcherCell *
two_line_cell(NSTableView *table, NSString *identifier, NSTextAlignment alignment)
{
    FootSwitcherCell *cell = [table makeViewWithIdentifier:identifier owner:nil];
    if (cell != nil)
        return cell;

    cell = [[FootSwitcherCell alloc] init];
    cell.identifier = identifier;

    NSTextField *primary = [NSTextField labelWithString:@""];
    primary.alignment = alignment;
    primary.lineBreakMode = NSLineBreakByTruncatingTail;
    primary.translatesAutoresizingMaskIntoConstraints = NO;
    [cell addSubview:primary];
    cell.primary = primary;
    cell.textField = primary;

    NSTextField *secondary = [NSTextField labelWithString:@""];
    secondary.alignment = alignment;
    secondary.lineBreakMode = NSLineBreakByTruncatingTail;
    secondary.translatesAutoresizingMaskIntoConstraints = NO;
    [cell addSubview:secondary];
    cell.secondary = secondary;

    [NSLayoutConstraint activateConstraints:@[
        [primary.leadingAnchor constraintEqualToAnchor:cell.leadingAnchor],
        [primary.trailingAnchor constraintEqualToAnchor:cell.trailingAnchor],
        [primary.topAnchor constraintEqualToAnchor:cell.topAnchor constant:5],

        [secondary.leadingAnchor constraintEqualToAnchor:cell.leadingAnchor],
        [secondary.trailingAnchor constraintEqualToAnchor:cell.trailingAnchor],
        [secondary.bottomAnchor constraintEqualToAnchor:cell.bottomAnchor constant:-5],
    ]];
    return cell;
}

static NSTableCellView *
glyph_cell(NSTableView *table)
{
    NSTableCellView *cell = [table makeViewWithIdentifier:@"status" owner:nil];
    if (cell != nil)
        return cell;

    cell = [[NSTableCellView alloc] init];
    cell.identifier = @"status";

    NSTextField *label = [NSTextField labelWithString:@""];
    label.alignment = NSTextAlignmentCenter;
    label.font = [NSFont systemFontOfSize:13 weight:NSFontWeightMedium];
    label.translatesAutoresizingMaskIntoConstraints = NO;
    [cell addSubview:label];
    cell.textField = label;

    [NSLayoutConstraint activateConstraints:@[
        [label.leadingAnchor constraintEqualToAnchor:cell.leadingAnchor],
        [label.trailingAnchor constraintEqualToAnchor:cell.trailingAnchor],
        [label.centerYAnchor constraintEqualToAnchor:cell.centerYAnchor],
    ]];
    return cell;
}

@interface FootSwitcher : NSObject <NSTableViewDataSource, NSTableViewDelegate,
                                    NSTextFieldDelegate, NSWindowDelegate>
@property (nonatomic) FootSwitcherPanel *panel;
@property (nonatomic) NSTextField *field;
@property (nonatomic) NSBox *line;
@property (nonatomic) NSTableView *table;
@property (nonatomic) NSTableColumn *statusCol;
@property (nonatomic) BOOL open;
@property (nonatomic) NSRect frame;
@property (nonatomic) NSRect visibleBounds;
@property (nonatomic, weak) NSWindow *window;
@property (nonatomic) struct wl_window *sourceWin;
@property (nonatomic) uint64_t sourceId;
@property (nonatomic) NSArray<FootTerminalEntry *> *entries;
@property (nonatomic) NSArray<FootTerminalEntry *> *shown;
@property (nonatomic) BOOL hasDismissEvent;
@property (nonatomic) NSInteger dismissEventNumber;
@property (nonatomic) NSTimeInterval dismissEventTimestamp;
@property (nonatomic) NSTimeInterval dismissTime;
@end

@implementation FootSwitcher

- (void)createPanel
{
    FootSwitcherPanel *panel = [[FootSwitcherPanel alloc]
        initWithContentRect:NSMakeRect(0, 0, WIDTH, HEADER)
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
    panel.accessibilityTitle = @"Switch Terminal";
    __weak FootSwitcher *weak_self = self;
    panel.onKey = ^BOOL(NSEvent *event) {
        return [weak_self handleKeyEquivalent:event];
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
    field.delegate = self;
    field.translatesAutoresizingMaskIntoConstraints = NO;
    field.placeholderString = @"Switch terminal by title, folder, host, program or status";
    field.accessibilityLabel = @"Filter terminals";
    self.field = field;

    NSBox *line = [[NSBox alloc] init];
    line.boxType = NSBoxSeparator;
    line.translatesAutoresizingMaskIntoConstraints = NO;
    self.line = line;

    NSTableView *table = [[NSTableView alloc] init];
    NSTableColumn *statusCol = [[NSTableColumn alloc] initWithIdentifier:@"status"];
    statusCol.width = statusCol.minWidth = statusCol.maxWidth = 22;
    statusCol.resizingMask = NSTableColumnNoResizing;
    [table addTableColumn:statusCol];
    self.statusCol = statusCol;

    NSTableColumn *mainCol = [[NSTableColumn alloc] initWithIdentifier:@"main"];
    mainCol.resizingMask = NSTableColumnAutoresizingMask;
    [table addTableColumn:mainCol];

    NSTableColumn *metaCol = [[NSTableColumn alloc] initWithIdentifier:@"meta"];
    metaCol.width = metaCol.minWidth = metaCol.maxWidth = 148;
    metaCol.resizingMask = NSTableColumnNoResizing;
    [table addTableColumn:metaCol];

    table.headerView = nil;
    table.style = NSTableViewStyleInset;
    table.rowHeight = ROW_HEIGHT;
    table.backgroundColor = NSColor.clearColor;
    table.columnAutoresizingStyle = NSTableViewSequentialColumnAutoresizingStyle;
    table.allowsEmptySelection = NO;
    table.refusesFirstResponder = YES;
    table.dataSource = self;
    table.delegate = self;
    table.target = self;
    table.action = @selector(clicked:);
    table.accessibilityLabel = @"Open terminals";
    self.table = table;

    NSScrollView *scroll = [[NSScrollView alloc] init];
    scroll.documentView = table;
    scroll.hasVerticalScroller = YES;
    scroll.drawsBackground = NO;
    scroll.translatesAutoresizingMaskIntoConstraints = NO;

    for (NSView *view in @[field, line, scroll])
        [content addSubview:view];

    [NSLayoutConstraint activateConstraints:@[
        [field.topAnchor constraintEqualToAnchor:content.topAnchor constant:12],
        [field.leadingAnchor constraintEqualToAnchor:content.leadingAnchor constant:18],
        [field.trailingAnchor constraintEqualToAnchor:content.trailingAnchor constant:-18],
        [field.heightAnchor constraintEqualToConstant:26],

        [line.topAnchor constraintEqualToAnchor:field.bottomAnchor constant:12],
        [line.leadingAnchor constraintEqualToAnchor:content.leadingAnchor],
        [line.trailingAnchor constraintEqualToAnchor:content.trailingAnchor],
        [line.heightAnchor constraintEqualToConstant:1],

        [scroll.topAnchor constraintEqualToAnchor:line.bottomAnchor constant:MARGIN],
        [scroll.leadingAnchor constraintEqualToAnchor:content.leadingAnchor],
        [scroll.trailingAnchor constraintEqualToAnchor:content.trailingAnchor],
        [scroll.bottomAnchor constraintEqualToAnchor:content.bottomAnchor constant:-MARGIN],
    ]];
}

- (void)layout
{
    const NSInteger rows = MIN(self.shown.count, (NSUInteger)MAX_ROWS);
    const CGFloat list = rows > 0
        ? NSMaxY([self.table rectOfRow:rows - 1]) + NSMinY([self.table rectOfRow:0]) : 0;
    const CGFloat height = HEADER + 2 * MARGIN + list;

    self.line.hidden = rows == 0;

    NSRect frame = self.frame;
    frame.origin.y = NSMaxY(frame) - height;
    frame.size.height = height;

    /* Clamp to the active screen's visible frame (borderless panels aren't clamped by AppKit) */
    const NSRect bounds = self.visibleBounds;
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

    [self.panel setFrame:frame display:YES];
    [self.panel invalidateShadow];
}

- (void)filterPreservingId:(uint64_t)keepId
{
    NSCharacterSet *space = NSCharacterSet.whitespaceAndNewlineCharacterSet;
    NSString *typed = [self.field.stringValue stringByTrimmingCharactersInSet:space];
    NSArray<NSString *> *words = typed.length > 0
        ? [typed componentsSeparatedByCharactersInSet:space] : @[];

    NSMutableArray<FootTerminalEntry *> *matched = [NSMutableArray array];
    for (FootTerminalEntry *e in self.entries) {
        if (typed.length == 0) {
            e.score = 0;
            [matched addObject:e];
        } else {
            const int s = entry_match_score(e, words);
            if (s > 0) {
                e.score = s;
                [matched addObject:e];
            }
        }
    }

    [matched sortWithOptions:NSSortStable
             usingComparator:^NSComparisonResult(FootTerminalEntry *a, FootTerminalEntry *b) {
        if (typed.length > 0) {
            if (a.score != b.score)
                return a.score > b.score ? NSOrderedAscending : NSOrderedDescending;

            /* On tie, keep current terminal below other matches */
            if (a.current != b.current)
                return a.current ? NSOrderedDescending : NSOrderedAscending;

            const int ua = status_urgency(a.status);
            const int ub = status_urgency(b.status);
            if (ua != ub)
                return ua > ub ? NSOrderedAscending : NSOrderedDescending;
        } else {
            /* Current terminal always goes last so Cmd+P + Return switches elsewhere */
            if (a.current != b.current)
                return a.current ? NSOrderedDescending : NSOrderedAscending;

            /* Unfocused waiting terminals (blocked, error, done) surface above MRU */
            const int ua = status_urgency(a.status) >= 2 ? status_urgency(a.status) : 0;
            const int ub = status_urgency(b.status) >= 2 ? status_urgency(b.status) : 0;
            if (ua != ub)
                return ua > ub ? NSOrderedAscending : NSOrderedDescending;
        }

        if (a.focusSerial != b.focusSerial)
            return a.focusSerial > b.focusSerial ? NSOrderedAscending : NSOrderedDescending;

        const NSComparisonResult cmp = [a.title localizedCaseInsensitiveCompare:b.title];
        if (cmp != NSOrderedSame)
            return cmp;
        return a.switcherId < b.switcherId ? NSOrderedAscending
            : a.switcherId > b.switcherId ? NSOrderedDescending : NSOrderedSame;
    }];

    self.shown = matched;

    /* Hide status glyph column cleanly when no visible row has an active status */
    BOOL any_status = NO;
    for (FootTerminalEntry *e in matched) {
        if (e.status != STATUS_NONE && e.status != STATUS_IDLE) {
            any_status = YES;
            break;
        }
    }
    if (self.statusCol.hidden != !any_status) {
        self.statusCol.hidden = !any_status;
        [self.table sizeToFit];
    }

    [self.table reloadData];
    if (matched.count > 0) {
        NSUInteger sel = 0;
        if (keepId != 0) {
            for (NSUInteger i = 0; i < matched.count; i++) {
                if (matched[i].switcherId == keepId) {
                    sel = i;
                    break;
                }
            }
        }
        [self.table selectRowIndexes:[NSIndexSet indexSetWithIndex:sel] byExtendingSelection:NO];
        [self.table scrollRowToVisible:sel];
    }
    [self layout];
}

- (void)filter
{
    [self filterPreservingId:0];
}

- (void)refreshLive
{
    if (!self.open)
        return;

    uint64_t selected_id = 0;
    const NSInteger row = self.table.selectedRow;
    if (row >= 0 && (NSUInteger)row < self.shown.count)
        selected_id = self.shown[row].switcherId;

    self.entries = collect_entries();
    if (self.entries.count == 0) {
        [self closeRestoringFocus:YES];
        return;
    }
    [self filterPreservingId:selected_id];
}

- (void)show
{
    /* Never steal focus when triggered by a background shoe @ caller */
    if (app_new_keeps_focus())
        return;

    palette_close();

    if (self.panel == nil)
        [self createPanel];

    NSWindow *window = NSApp.keyWindow != nil ? NSApp.keyWindow : NSApp.mainWindow;
    struct terminal *cur = active_terminal();
    self.sourceWin = cur != NULL ? cur->window : NULL;
    self.sourceId = self.sourceWin != NULL ? switcher_id_of(self.sourceWin) : 0;
    self.entries = collect_entries();
    if (self.entries.count == 0) {
        self.sourceWin = NULL;
        self.sourceId = 0;
        return;
    }

    self.window = window;

    NSScreen *screen = (window != nil && window.screen != nil)
        ? window.screen : NSScreen.mainScreen;
    const NSRect vis = screen != nil ? screen.visibleFrame : NSZeroRect;
    self.visibleBounds = vis;

    NSRect frame;
    if (window != nil) {
        const NSRect w = window.frame;
        frame.size.width = MAX(MIN(WIDTH, NSWidth(w) - 40), 320);
        frame.origin.x = round(NSMidX(w) - NSWidth(frame) / 2);
        frame.origin.y = NSMaxY(w) - MIN(80, NSHeight(w) / 4);
    } else {
        frame.size.width = WIDTH;
        frame.origin.x = round(NSMidX(vis) - WIDTH / 2);
        frame.origin.y = NSMaxY(vis) - round(NSHeight(vis) / 5);
    }
    frame.size.height = 0;
    self.frame = frame;

    /* Sit above both the source window and any visible Quake terminal */
    NSWindowLevel level = window != nil ? MAX(window.level, NSNormalWindowLevel) : NSNormalWindowLevel;
    struct terminal *qterm = quake_terminal();
    if (qterm != NULL && qterm->window != NULL && qterm->window->nswindow != NULL) {
        NSWindow *qwin = (__bridge NSWindow *)qterm->window->nswindow;
        if (qwin.isVisible)
            level = MAX(level, qwin.level + 1);
    }
    self.panel.level = level;

    self.open = YES;
    self.hasDismissEvent = NO;
    self.dismissTime = 0;
    self.field.stringValue = @"";
    [self filter];
    [self.panel makeKeyAndOrderFront:nil];
    [self.panel makeFirstResponder:self.field];
    [self scheduleFilteredAnnouncement];
}

- (void)closeRestoringFocus:(BOOL)restore
{
    if (!self.open)
        return;

    [NSObject cancelPreviousPerformRequestsWithTarget:self
                                             selector:@selector(announceFiltered)
                                               object:nil];
    self.open = NO;
    self.entries = self.shown = nil;
    [self.table reloadData];

    const BOOL was_key = self.panel.keyWindow;
    [self.panel orderOut:nil];
    if (restore && was_key && self.window != nil &&
        self.window.isVisible && !self.window.miniaturized)
    {
        [self.window makeKeyWindow];
    }
    self.window = nil;
    self.sourceWin = NULL;
    self.sourceId = 0;
}

- (void)close
{
    [self closeRestoringFocus:YES];
}

- (void)focusEntry:(FootTerminalEntry *)entry
{
    struct terminal *term = entry.term;
    struct wl_window *win = entry.win;
    const uint64_t target_id = entry.switcherId;
    struct wl_window *source = self.sourceWin;
    const uint64_t source_id = self.sourceId;
    const BOOL is_quake = entry.quake;

    /* Verify both identity and liveness BEFORE touching focus */
    struct wayland *wayl = app_wayland();
    bool alive = false;
    bool source_alive = false;
    if (wayl != NULL) {
        tll_foreach(wayl->terms, it) {
            struct wl_window *w = it->item->window;
            if (it->item == term && w == win && w != NULL && w->switcher_id == target_id &&
                w->nswindow != NULL && !it->item->shutdown.in_progress)
            {
                alive = true;
            }
            if (source != NULL && w == source && w->switcher_id == source_id &&
                !it->item->shutdown.in_progress)
            {
                source_alive = true;
            }
        }
    }
    if (!alive) {
        self.entries = collect_entries();
        if (self.entries.count == 0)
            [self closeRestoringFocus:YES];
        else
            [self filter];
        return;
    }

    NSWindow *window = (__bridge NSWindow *)win->nswindow;

    /* Record the terminal we are leaving right before switching */
    if (source_alive && source != win)
        switcher_note_focus(source);

    /*
     * Switch directly to the destination BEFORE ordering out the panel so
     * AppKit never transiently activates an unrelated main window in between.
     */
    switcher_switching = true;
    if (is_quake) {
        quake_show_pane(win);
        [self closeRestoringFocus:NO];
        switcher_switching = false;
        switcher_note_focus(win);
        status_view_focused(win);
        return;
    }

    quake_leave();

    [(__bridge FootSplitView *)win->splits focusPane:win];
    if (window.miniaturized)
        [window deminiaturize:nil];
    if (!NSApp.active)
        [NSApp activate];
    [window makeKeyAndOrderFront:nil];
    [(__bridge FootSplitView *)win->splits focusPane:win];
    [self closeRestoringFocus:NO];
    switcher_switching = false;

    switcher_note_focus(win);
    status_view_focused(win);
}

static int
row_digit_for_keycode(unsigned short code)
{
    static const unsigned short top[] = {
        kVK_ANSI_1, kVK_ANSI_2, kVK_ANSI_3, kVK_ANSI_4, kVK_ANSI_5,
        kVK_ANSI_6, kVK_ANSI_7, kVK_ANSI_8, kVK_ANSI_9,
    };
    static const unsigned short pad[] = {
        kVK_ANSI_Keypad1, kVK_ANSI_Keypad2, kVK_ANSI_Keypad3,
        kVK_ANSI_Keypad4, kVK_ANSI_Keypad5, kVK_ANSI_Keypad6,
        kVK_ANSI_Keypad7, kVK_ANSI_Keypad8, kVK_ANSI_Keypad9,
    };
    for (int i = 0; i < 9; i++) {
        if (code == top[i] || code == pad[i])
            return i + 1;
    }
    return 0;
}

- (BOOL)handleKeyEquivalent:(NSEvent *)event
{
    if (!self.open)
        return NO;

    /* Mask only Shift/Ctrl/Opt/Cmd so Caps Lock and NumPad work cleanly */
    const NSEventModifierFlags mods = event.modifierFlags &
        (NSEventModifierFlagCommand | NSEventModifierFlagShift |
         NSEventModifierFlagOption | NSEventModifierFlagControl);
    const int digit = row_digit_for_keycode(event.keyCode);
    if (mods != NSEventModifierFlagCommand || digit == 0)
        return NO;

    NSTextView *editor = (NSTextView *)[self.panel fieldEditor:NO forObject:self.field];
    if (editor.hasMarkedText || (NSUInteger)digit > self.shown.count) {
        NSBeep();
        return YES;  /* Never leak Cmd+1..9 through to the menu bar while open */
    }
    [self focusEntry:self.shown[(NSUInteger)(digit - 1)]];
    return YES;
}

- (void)focusSelected
{
    const NSInteger row = self.table.selectedRow;
    if (row >= 0 && (NSUInteger)row < self.shown.count)
        [self focusEntry:self.shown[row]];
}

- (void)clicked:(id)sender
{
    const NSInteger row = self.table.clickedRow;
    if (row >= 0 && (NSUInteger)row < self.shown.count)
        [self focusEntry:self.shown[row]];
}

- (void)announceSelectionWithCount:(BOOL)withCount priority:(NSAccessibilityPriorityLevel)priority
{
    if (!self.open || !NSWorkspace.sharedWorkspace.isVoiceOverEnabled)
        return;

    const NSUInteger count = self.shown.count;
    if (count == 0) {
        accessibility_announce(@"No matching terminals", priority);
        return;
    }

    const NSInteger row = self.table.selectedRow;
    if (row < 0 || (NSUInteger)row >= count)
        return;

    FootTerminalEntry *e = self.shown[(NSUInteger)row];
    NSMutableArray<NSString *> *parts = [NSMutableArray array];
    if (e.title.length > 0)
        [parts addObject:e.title];
    if (e.statusLabel.length > 0)
        [parts addObject:e.statusLabel];
    if (e.hostBadge.length > 0)
        [parts addObject:e.hostBadge];
    else if (e.quake)
        [parts addObject:@"Quake"];
    if (e.subtitle.length > 0)
        [parts addObject:e.subtitle];
    if (e.current)
        [parts addObject:@"current"];
    if (withCount) {
        [parts addObject:[NSString stringWithFormat:@"%lu %@",
                          (unsigned long)count, count == 1 ? @"terminal" : @"terminals"]];
    }
    accessibility_announce([parts componentsJoinedByString:@", "], priority);
}

- (void)announceFiltered
{
    [self announceSelectionWithCount:YES priority:NSAccessibilityPriorityMedium];
}

- (void)scheduleFilteredAnnouncement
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

- (void)select:(NSInteger)row
{
    const NSInteger count = self.shown.count;
    if (count == 0)
        return;

    [NSObject cancelPreviousPerformRequestsWithTarget:self
                                             selector:@selector(announceFiltered)
                                               object:nil];
    row = MAX(0, MIN(row, count - 1));
    [self.table selectRowIndexes:[NSIndexSet indexSetWithIndex:row] byExtendingSelection:NO];
    [self.table scrollRowToVisible:row];
    [self announceSelectionWithCount:NO priority:NSAccessibilityPriorityHigh];
}

- (void)controlTextDidChange:(NSNotification *)notification
{
    [self filter];
    [self scheduleFilteredAnnouncement];
}

- (BOOL)control:(NSControl *)control textView:(NSTextView *)view doCommandBySelector:(SEL)selector
{
    if (selector == @selector(moveUp:))
        [self select:self.table.selectedRow - 1];
    else if (selector == @selector(moveDown:))
        [self select:self.table.selectedRow + 1];
    else if (selector == @selector(scrollPageUp:) || selector == @selector(pageUp:))
        [self select:self.table.selectedRow - MAX_ROWS];
    else if (selector == @selector(scrollPageDown:) || selector == @selector(pageDown:))
        [self select:self.table.selectedRow + MAX_ROWS];
    else if (selector == @selector(insertNewline:) ||
             selector == @selector(insertNewlineIgnoringFieldEditor:))
        [self focusSelected];
    else if (selector == @selector(cancelOperation:))
        [self close];
    else
        return NO;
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
    return self.shown.count;
}

- (NSView *)tableView:(NSTableView *)table viewForTableColumn:(NSTableColumn *)column row:(NSInteger)row
{
    FootTerminalEntry *e = self.shown[row];

    if ([column.identifier isEqualToString:@"status"]) {
        NSTableCellView *cell = glyph_cell(table);
        cell.textField.stringValue = status_glyph(e.status, e.progress);
        cell.textField.textColor = status_color(e.status);
        /* Status text is read in the meta column; hide raw geometric glyph from VoiceOver */
        [cell.textField setAccessibilityElement:NO];
        return cell;
    }

    if ([column.identifier isEqualToString:@"main"]) {
        FootSwitcherCell *cell = two_line_cell(table, @"main", NSTextAlignmentNatural);
        cell.primary.font = [NSFont systemFontOfSize:13 weight:NSFontWeightMedium];
        cell.primary.textColor = NSColor.labelColor;
        cell.primary.stringValue = e.title;

        cell.secondary.font = [NSFont systemFontOfSize:11.5];
        cell.secondary.textColor = NSColor.secondaryLabelColor;
        cell.secondary.stringValue = e.subtitle;
        return cell;
    }

    FootSwitcherCell *cell = two_line_cell(table, @"meta", NSTextAlignmentRight);
    cell.primary.font = [NSFont systemFontOfSize:11.5];
    cell.primary.textColor = NSColor.secondaryLabelColor;

    NSString *row_key = row < 9
        ? [NSString stringWithFormat:@"⌘%ld", (long)(row + 1)] : @"";
    NSString *tag = e.hostBadge.length > 0 ? e.hostBadge : e.quake ? @"Quake" : @"";
    if (tag.length > 0 && row_key.length > 0)
        cell.primary.stringValue = [NSString stringWithFormat:@"%@  %@", tag, row_key];
    else
        cell.primary.stringValue = tag.length > 0 ? tag : row_key;

    cell.secondary.font = [NSFont systemFontOfSize:11];
    if (e.statusLabel.length > 0) {
        cell.secondary.stringValue = e.statusLabel;
        cell.secondary.textColor = status_color(e.status);
    } else if (e.current) {
        cell.secondary.stringValue = @"current";
        cell.secondary.textColor = NSColor.tertiaryLabelColor;
    } else {
        cell.secondary.stringValue = @"";
        cell.secondary.textColor = NSColor.secondaryLabelColor;
    }
    return cell;
}

@end

static FootSwitcher *switcher;
static uint64_t focus_counter;

void
switcher_note_focus(struct wl_window *win)
{
    if (win != NULL && !switcher_switching)
        win->focus_serial = ++focus_counter;
}

void
switcher_toggle(void)
{
    if (switcher == nil)
        switcher = [[FootSwitcher alloc] init];

    if (switcher.open)
        [switcher close];
    else
        [switcher show];
}

void
switcher_close(void)
{
    if (switcher != nil && switcher.open)
        [switcher close];
}

bool
switcher_is_open(void)
{
    return switcher != nil && switcher.open;
}

bool
switcher_dismissed_by_event(NSEvent *event)
{
    if (switcher == nil || event == nil)
        return false;

    bool matched = false;
    if (switcher.hasDismissEvent) {
        matched = event.eventNumber == switcher.dismissEventNumber &&
                  event.timestamp == switcher.dismissEventTimestamp;
    } else if (switcher.dismissTime > 0) {
        matched = NSProcessInfo.processInfo.systemUptime - switcher.dismissTime < 0.08;
    }

    if (matched) {
        switcher.hasDismissEvent = NO;
        switcher.dismissTime = 0;
    }
    return matched;
}

void
switcher_refresh(void)
{
    if (switcher != nil && switcher.open)
        [switcher refreshLive];
}
