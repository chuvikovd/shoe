#import "app.h"

#include <stdlib.h>

#include <tllist.h>

#define LOG_MODULE "themes"
#define LOG_ENABLE_DBG 0
#include "log.h"
#include "config.h"
#include "terminal.h"
#include "windows.h"

/*
 * View > Theme: foot's color themes (themes/, bundled in foot.app).
 *
 * Selecting a theme rewrites the theme include= in foot.ini, and
 * leaves everything else in the file as it is. Then, all windows take
 * the colors of the re-loaded configuration (new windows load it
 * anyway).
 *
 * Theme includes are the include= of files in a directory named
 * 'themes' (like /usr/share/foot/themes/). A new theme goes after the
 * last of them. Without macos-follow-appearance, there is one theme:
 * the new one replaces all others. With it, there's a dark and a light
 * one: themes are removed once later ones cover all of their colors
 * (e.g. a dark and a light theme replace one with both). A theme that
 * isn't for the system's appearance as it is now turns
 * macos-follow-appearance off: what's chosen is what's seen.
 */

@interface FootTheme : NSObject
@property (nonatomic, copy) NSString *name;
@property (nonatomic) BOOL dark;   /* Has [colors-dark] */
@property (nonatomic) BOOL light;  /* Has [colors-light] */
@end

@implementation FootTheme
@end

/* foot.ini, line by line (settings.m), and what the menu needs to know about it */
@interface FootThemeSettings : NSObject
@property (nonatomic) FootIni *ini;
@property (nonatomic, readonly) NSMutableArray<NSString *> *lines;

/* In [main] */
@property (nonatomic) NSMutableIndexSet *theme_lines;
@property (nonatomic) NSMutableDictionary<NSNumber *, NSString *> *theme_paths;  /* By line */
@property (nonatomic) NSMutableSet<NSString *> *selected;  /* Theme names */
@property (nonatomic) NSInteger last_include;              /* Line, or -1 */
@property (nonatomic) NSInteger initial_theme_line;        /* Line, or -1 */
@property (nonatomic) NSInteger follow_line;               /* Line, or -1 */
@property (nonatomic) BOOL follow;
@end

@implementation FootThemeSettings
- (NSMutableArray<NSString *> *)lines
{
    return self.ini.lines;
}
@end

@interface FootThemesMenu : NSObject <NSMenuDelegate>
@end

/* The bundled themes; or, in the build directory, the bundle's */
static NSString *
themes_dir(void)
{
    NSBundle *bundle = [NSBundle mainBundle];
    NSFileManager *fm = [[NSFileManager alloc] init];
    NSMutableArray<NSString *> *candidates = [NSMutableArray array];
    if (bundle.resourcePath != nil)
        [candidates addObject:[bundle.resourcePath stringByAppendingPathComponent:@"themes"]];
    NSString *exe_dir = bundle.executablePath.stringByDeletingLastPathComponent;
    if (exe_dir != nil) {
        [candidates addObject:
            [exe_dir stringByAppendingPathComponent:@"Shoe.app/Contents/Resources/themes"]];
    }

    for (NSString *dir in candidates) {
        BOOL is_dir = NO;
        if ([fm fileExistsAtPath:dir isDirectory:&is_dir] && is_dir)
            return dir;
    }

    return nil;
}

static NSString *
trim(NSString *s)
{
    return [s stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
}

/* Which appearances a theme is for; NO if it can't be read */
static BOOL
theme_sections(NSString *path, BOOL *dark, BOOL *light)
{
    NSString *text = [NSString stringWithContentsOfFile:path encoding:NSUTF8StringEncoding error:nil];
    if (text == nil)
        return NO;

    *dark = *light = NO;
    for (NSString *line in [text componentsSeparatedByString:@"\n"]) {
        NSString *l = trim(line);
        if ([l isEqualToString:@"[colors-dark]"])
            *dark = YES;
        else if ([l isEqualToString:@"[colors-light]"])
            *light = YES;
    }
    return YES;
}

static NSArray<FootTheme *> *
bundled_themes(void)
{
    static NSArray<FootTheme *> *themes = nil;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        NSString *dir = themes_dir();
        NSFileManager *fm = [[NSFileManager alloc] init];
        NSArray<NSString *> *names = dir != nil
            ? [fm contentsOfDirectoryAtPath:dir error:nil]
            : nil;

        NSMutableArray<FootTheme *> *list = [NSMutableArray array];
        for (NSString *name in [names sortedArrayUsingSelector:@selector(localizedStandardCompare:)]) {
            BOOL dark, light;
            if ([name hasPrefix:@"."] ||
                !theme_sections([dir stringByAppendingPathComponent:name], &dark, &light) ||
                (!dark && !light))
            {
                continue;
            }

            FootTheme *theme = [[FootTheme alloc] init];
            theme.name = name;
            theme.dark = dark;
            theme.light = light;
            [list addObject:theme];
        }

        themes = list;
    });
    return themes;
}

/* The include= path of a theme include, or nil */
static NSString *
theme_include(NSString *key, NSString *value)
{
    if (![key isEqualToString:@"include"])
        return nil;

    NSString *path = value.stringByExpandingTildeInPath;
    return [path.stringByDeletingLastPathComponent.lastPathComponent isEqualToString:@"themes"]
        ? path : nil;
}

static BOOL
str_to_bool(NSString *value)
{
    for (NSString *yes in @[@"on", @"true", @"yes", @"1"]) {
        if ([value caseInsensitiveCompare:yes] == NSOrderedSame)
            return YES;
    }
    return NO;
}

/* 'create': create foot.ini (from the documented defaults) if it doesn't exist */
static FootThemeSettings *
load_settings(BOOL create)
{
    FootIni *ini = [FootIni load:create];
    if (ini == nil)
        return nil;

    FootThemeSettings *s = [[FootThemeSettings alloc] init];
    s.ini = ini;
    s.theme_lines = [NSMutableIndexSet indexSet];
    s.theme_paths = [NSMutableDictionary dictionary];
    s.selected = [NSMutableSet set];
    s.last_include = s.initial_theme_line = s.follow_line = -1;
    s.follow = YES;  /* The default */

    /* As parse_config_file() */
    BOOL in_main = YES;
    for (NSUInteger i = 0; i < s.lines.count; i++) {
        NSString *line = trim(s.lines[i]);
        if (line.length == 0 || [line hasPrefix:@"#"])
            continue;

        if ([line hasPrefix:@"["]) {
            in_main = [line isEqualToString:@"[main]"];
            continue;
        }

        if (!in_main)
            continue;

        /* A trailing comment is separated by a blank */
        NSRange comment = [line rangeOfString:@"[ \t]#" options:NSRegularExpressionSearch];
        if (comment.location != NSNotFound)
            line = [line substringToIndex:comment.location];

        NSRange eq = [line rangeOfString:@"="];
        if (eq.location == NSNotFound)
            continue;

        NSString *key = trim([line substringToIndex:eq.location]);
        NSString *value = trim([line substringFromIndex:NSMaxRange(eq)]);

        if ([key isEqualToString:@"include"])
            s.last_include = i;

        NSString *theme = theme_include(key, value);
        if (theme != nil) {
            [s.theme_lines addIndex:i];
            s.theme_paths[@(i)] = theme;
            [s.selected addObject:theme.lastPathComponent];
        } else if ([key isEqualToString:@"initial-color-theme"])
            s.initial_theme_line = i;
        else if ([key isEqualToString:@"macos-follow-appearance"]) {
            s.follow_line = i;
            s.follow = str_to_bool(value);
        }
    }

    return s;
}

static BOOL
save_settings(FootThemeSettings *s)
{
    if (![s.ini save])
        return NO;

    LOG_INFO("%s: updated the color theme", s.ini.path.UTF8String);
    return YES;
}

/* All windows take the colors of the (re-loaded) configuration */
static void
apply_settings(void)
{
    struct config conf;
    if (!windows_load_config(&conf)) {
        config_free(&conf);
        return;
    }

    tll_foreach(app_wayland()->terms, it) {
        struct terminal *term = it->item;

        /* Not const objects (see app_apply_color_theme()) */
        struct config *term_conf = (struct config *)term->conf;
        term_conf->colors_dark = conf.colors_dark;
        term_conf->colors_light = conf.colors_light;
        term_conf->initial_color_theme = conf.initial_color_theme;
        term_conf->macos.follow_appearance = conf.macos.follow_appearance;

        if (term->window != NULL && term->window->quake)
            quake_theme_changed();

        app_apply_color_theme(term, true);
    }

    config_free(&conf);
    app_run_hooks();
}

static BOOL
apply_theme(FootTheme *theme)
{
    FootThemeSettings *s = load_settings(YES);
    if (s == nil)
        return NO;

    /*
     * A dark theme while the system is light (or the other way round)
     * wouldn't be seen, as if nothing had been chosen: it's the one
     * theme then, and the appearance is no longer followed
     */
    const BOOL unseen = s.follow && theme.dark != theme.light &&
        theme.dark != app_appearance_is_dark();
    if (unseen) {
        s.follow = NO;
        if (s.follow_line >= 0)
            s.lines[s.follow_line] = @"macos-follow-appearance=no";
    }

    /* With one theme (not following the appearance), it decides
     * whether the dark or the light colors are used */
    if (!s.follow && theme.dark != theme.light && s.initial_theme_line >= 0) {
        s.lines[s.initial_theme_line] = theme.dark
            ? @"initial-color-theme=dark" : @"initial-color-theme=light";
    }

    /* The themes covered by later ones (the new one included) */
    NSMutableIndexSet *remove = [NSMutableIndexSet indexSet];
    __block BOOL covered_dark = theme.dark, covered_light = theme.light;

    [s.theme_lines enumerateIndexesWithOptions:NSEnumerationReverse
                                    usingBlock:^(NSUInteger i, BOOL *stop) {
        BOOL dark = NO, light = NO;
        theme_sections(s.theme_paths[@(i)], &dark, &light);  /* Unreadable: removed */

        if (!s.follow || ((!dark || covered_dark) && (!light || covered_light)))
            [remove addIndex:i];

        covered_dark |= dark;
        covered_light |= light;
    }];

    NSUInteger at = s.theme_lines.count > 0 ? s.theme_lines.lastIndex + 1
                  : s.last_include >= 0 ? (NSUInteger)s.last_include + 1
                  : [s.ini top];

    NSString *path = [themes_dir() stringByAppendingPathComponent:theme.name];
    [s.lines insertObject:[@"include=" stringByAppendingString:path] atIndex:at];

    /* All before the inserted line */
    [s.lines removeObjectsAtIndexes:remove];

    if (unseen && s.follow_line < 0)
        [s.lines insertObject:@"macos-follow-appearance=no" atIndex:[s.ini top]];

    if (!save_settings(s))
        return NO;
    apply_settings();
    return YES;
}

@implementation FootThemesMenu

- (void)selectTheme:(NSMenuItem *)item
{
    apply_theme(item.representedObject);
}

- (void)defaultColors:(NSMenuItem *)item
{
    FootThemeSettings *s = load_settings(YES);
    if (s == nil || s.theme_lines.count == 0)
        return;

    [s.lines removeObjectsAtIndexes:s.theme_lines];

    if (save_settings(s))
        apply_settings();
}

- (void)followAppearance:(NSMenuItem *)item
{
    FootThemeSettings *s = load_settings(YES);
    if (s == nil)
        return;

    NSString *line = s.follow
        ? @"macos-follow-appearance=no" : @"macos-follow-appearance=yes";

    if (s.follow_line >= 0)
        s.lines[s.follow_line] = line;
    else
        [s.lines insertObject:line atIndex:[s.ini top]];

    if (save_settings(s))
        apply_settings();
}

static NSMenuItem *
submenu_item(NSString *title, NSMenu *submenu)
{
    NSMenuItem *item = [[NSMenuItem alloc] initWithTitle:title action:nil keyEquivalent:@""];
    item.submenu = submenu;

    for (NSMenuItem *it in submenu.itemArray) {
        if (it.state == NSControlStateValueOn)
            item.state = NSControlStateValueOn;
    }
    return item;
}

/* Re-built whenever it's opened, from foot.ini */
- (void)menuNeedsUpdate:(NSMenu *)menu
{
    [menu removeAllItems];

    NSArray<FootTheme *> *themes = bundled_themes();
    if (themes.count == 0) {
        [menu addItemWithTitle:@"No Themes Found" action:nil keyEquivalent:@""];
        return;
    }

    FootThemeSettings *s = load_settings(NO);

    NSMenu *dark = [[NSMenu alloc] initWithTitle:@"Dark"];
    NSMenu *light = [[NSMenu alloc] initWithTitle:@"Light"];
    NSMenu *both = [[NSMenu alloc] initWithTitle:@"Dark and Light"];

    for (FootTheme *theme in themes) {
        NSMenuItem *item = [[NSMenuItem alloc]
            initWithTitle:theme.name action:@selector(selectTheme:) keyEquivalent:@""];
        item.target = self;
        item.representedObject = theme;
        item.state = [s.selected containsObject:theme.name]
            ? NSControlStateValueOn : NSControlStateValueOff;

        [(theme.dark && theme.light ? both : theme.dark ? dark : light) addItem:item];
    }

    [menu addItem:submenu_item(@"Dark", dark)];
    [menu addItem:submenu_item(@"Light", light)];
    [menu addItem:submenu_item(@"Dark and Light", both)];
    [menu addItem:[NSMenuItem separatorItem]];

    NSMenuItem *follow = [[NSMenuItem alloc]
        initWithTitle:@"Follow System Appearance" action:@selector(followAppearance:) keyEquivalent:@""];
    follow.target = self;
    follow.state = s.follow ? NSControlStateValueOn : NSControlStateValueOff;
    [menu addItem:follow];

    NSMenuItem *none = [[NSMenuItem alloc]
        initWithTitle:@"Default Colors" action:@selector(defaultColors:) keyEquivalent:@""];
    none.target = self;
    none.state = s != nil && s.theme_lines.count == 0
        ? NSControlStateValueOn : NSControlStateValueOff;
    [menu addItem:none];

    shortcuts_menu_filled(menu);
}

/* Only those foot.ini gave one ([macos-shortcuts]); the menu isn't re-built on every key press */
- (BOOL)menuHasKeyEquivalent:(NSMenu *)menu forEvent:(NSEvent *)event
                      target:(id *)target action:(SEL *)action
{
    return shortcuts_menu_key(menu, event, target, action);
}

@end

NSMenuItem *
themes_menu_item(void)
{
    /* NSMenu's delegate is a weak reference */
    static FootThemesMenu *delegate = nil;
    delegate = [[FootThemesMenu alloc] init];

    NSMenu *menu = [[NSMenu alloc] initWithTitle:@"Theme"];
    menu.delegate = delegate;

    NSMenuItem *item = [[NSMenuItem alloc] initWithTitle:@"Theme" action:nil keyEquivalent:@""];
    item.submenu = menu;
    item.tag = MENU_TAG_TITLES;  /* The palette says which are dark ("Theme: Dark: nord") */
    return item;
}

void
themes_warmup(void)
{
    (void)bundled_themes();
}

BOOL
themes_apply_name(NSString *name)
{
    for (FootTheme *theme in bundled_themes()) {
        if ([theme.name isEqualToString:name])
            return apply_theme(theme);
    }
    return NO;
}

BOOL
themes_set_appearance_mode(NSString *mode)
{
    FootIni *ini = [FootIni load:YES];
    if (ini == nil)
        return NO;

    if ([mode isEqualToString:@"auto"]) {
        [ini set:@"macos-follow-appearance" in:@"main" to:@"yes"];
    } else if ([mode isEqualToString:@"dark"]) {
        [ini set:@"macos-follow-appearance" in:@"main" to:@"no"];
        [ini set:@"initial-color-theme" in:@"main" to:@"dark"];
    } else if ([mode isEqualToString:@"light"]) {
        [ini set:@"macos-follow-appearance" in:@"main" to:@"no"];
        [ini set:@"initial-color-theme" in:@"main" to:@"light"];
    } else {
        return NO;
    }

    if (![ini save])
        return NO;
    apply_settings();
    return YES;
}

NSString *
themes_current_name(void)
{
    FootThemeSettings *s = load_settings(NO);
    if (s == nil || s.selected.count == 0)
        return nil;
    return s.selected.anyObject;
}

NSDictionary<NSString *, NSString *> *
themes_read_colors(NSString *name)
{
    NSString *dir = themes_dir();
    if (dir == nil || name.length == 0)
        return nil;

    NSString *path = [dir stringByAppendingPathComponent:name];
    NSString *text = [NSString stringWithContentsOfFile:path encoding:NSUTF8StringEncoding error:nil];
    if (text == nil)
        return nil;

    NSMutableDictionary<NSString *, NSString *> *colors = [NSMutableDictionary dictionary];
    NSString *section = @"";
    BOOL hasDark = NO, hasLight = NO;

    for (NSString *raw in [text componentsSeparatedByString:@"\n"]) {
        NSString *line = trim(raw);
        if (line.length == 0 || [line hasPrefix:@"#"])
            continue;
        if ([line hasPrefix:@"["]) {
            section = line;
            if ([section isEqualToString:@"[colors-dark]"])
                hasDark = YES;
            else if ([section isEqualToString:@"[colors-light]"])
                hasLight = YES;
            continue;
        }
        if (![section isEqualToString:@"[colors-dark]"] &&
            ![section isEqualToString:@"[colors-light]"] &&
            ![section isEqualToString:@"[colors]"])
            continue;

        const NSRange eq = [line rangeOfString:@"="];
        if (eq.location == NSNotFound)
            continue;
        NSString *key = trim([line substringToIndex:eq.location]);
        NSString *val = trim([line substringFromIndex:eq.location + 1]);
        const NSRange hash = [val rangeOfString:@"#"];
        if (hash.location != NSNotFound)
            val = trim([val substringToIndex:hash.location]);
        if (val.length == 6 && colors[key] == nil)
            colors[key] = val;
    }

    if (colors[@"background"] == nil || colors[@"foreground"] == nil)
        return nil;
    colors[@"_dark"] = hasDark ? @"1" : @"0";
    colors[@"_light"] = hasLight ? @"1" : @"0";
    return colors;
}
