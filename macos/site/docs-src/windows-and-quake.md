---
title: Tabs, Splits & Quake Terminal
description: Native macOS titlebar tabs, animated splits, input broadcast, keyboard hints, scrollback pager, and the global Quake drop-down terminal.
section: Features
order: 4
---

Shoe uses native AppKit windows, tabs, and split containers so scrolling, trackpad gestures, window management, [VoiceOver & Accessibility](accessibility.md), and Secure Keyboard Entry behave like a first-class Mac app.

## Tabs

- Create a tab in the current working directory with <kbd>⌘T</kbd>.
- Switch tabs with <kbd>⌘{</kbd> and <kbd>⌘}</kbd>, or reorder them with <kbd>⌥⌘{</kbd> and <kbd>⌥⌘}</kbd>.
- On macOS 26+, Shoe defaults to compact **titlebar tabs** (`macos-titlebar-style=tabs`). Switch to standard separate tab bars via **Shoe › Settings › Tabs in the Titlebar (New Windows)** or `macos-titlebar-style=native`.

## Splits

Divide any tab into horizontal and vertical splits, locally or across [SSH Remotes](ssh.md):

- **Create splits:** <kbd>⌘D</kbd> (Split Right), <kbd>⇧⌘D</kbd> (Split Down), plus **Split Left** and **Split Up** in the **Shell** menu and Command Palette.
- **Navigate:** <kbd>⌥⌘</kbd> + Arrow keys move focus directionally; <kbd>⌘[</kbd> and <kbd>⌘]</kbd> cycle through splits. Optional hover focus is available via `macos-focus-follows-mouse=yes`.
- **Rearrange & resize:** <kbd>⇧⌥⌘</kbd> + Arrow moves the focused pane; <kbd>⌃⌘J</kbd> toggles split orientation; <kbd>⌃⌘</kbd> + Arrow moves the divider; <kbd>⌃⌘=</kbd> equalizes all splits.
- **Zoom:** <kbd>⇧⌘↩</kbd> maximizes the focused split to fill the tab and toggles back.
- **Broadcast input:** **Window › Send Input to All Splits** sends keystrokes simultaneously to every pane in the current tab.
- **Undo Close:** <kbd>⌘Z</kbd> reopens a closed split or tab with its running process intact (see [Persistent Sessions](sessions.md#undo-close)).

Split animations are enabled by default and can be toggled with `macos-split-animations=no`.

![Three native Shoe splits running Helix, GitUI, and the Shoe banner](../../splits.webp)

## Switch Terminal

Press <kbd>⌘P</kbd> (**Window › Switch Terminal**) to fuzzy-search and jump to any open window, tab, split, SSH Remote session, or the Quake terminal.

- **Matches everything at once:** Type part of a title, working directory, remote host name, running program, or status (`blocked`, `waiting`, `working`, `done`, `error`). Multi-word and fuzzy queries like `build claude` or `gmml` select the best match immediately.
- **Stable order & muscle memory:** With an empty search field, terminals stay in a fixed structural order (windows in creation order, tabs left-to-right, splits in visual order, with Quake last) so <kbd>⌘1</kbd>–<kbd>⌘9</kbd> and <kbd>⌘0</kbd> never jump around as you switch or as statuses change.
- **Instant orientation & quiet visual hierarchy:** Opening <kbd>⌘P</kbd> highlights your current terminal in place inside a native macOS Liquid Glass popover (with wrap-around <kbd>↑</kbd>/<kbd>↓</kbd> navigation and subtle row dividers). Clean program and AI-agent icons pair with monochrome inline status pills (`Waiting`, `Error`, `Done`, or progress) and rounded <kbd>⌘1</kbd>–<kbd>⌘0</kbd> shortcut badges; multi-split tabs are grouped with a subtle vertical rail, separate OS windows are divided by a hairline, and minimal icons distinguish a same-tab split refocus from switching to another window.

![Fuzzy Terminal Switcher (Cmd+P) with waiting and error tabs and the titlebar counter pill](../../switcher.webp)

## Command Palette

Press <kbd>⇧⌘P</kbd> to open the Command Palette. Every menu item in Shoe is indexed automatically with no duplicates:

- Window, tab, split, and view actions
- Every option in **Shoe › Settings** (for example `Settings: Cursor: Beam` or `Settings: Font Size: 15 pt`)
- All 86 bundled light and dark themes (`Theme: Dark: nord`)
- Remote SSH hosts (`New Tab on: build-1`)

Every command in the palette can also be triggered from scripts via `shoe @ run <title>`.

## Hints, URLs & Pager

- **Open URL or Path (<kbd>⇧⌘O</kbd>):** Highlights visible URLs and file paths with jump labels so you can open them from the keyboard. You can also <kbd>⌘</kbd>-click any URL or `file:line` path directly.
- **Hints (View › Hints):** Keyboard-driven copy overlays for **Paths**, **Git Hashes**, **IP Addresses**, **Lines**, and **Words** (also available from the Command Palette).
- **Prompt navigation:** With shell integration enabled, jump between previous and next shell prompts using <kbd>⌘↑</kbd> and <kbd>⌘↓</kbd>.
- **Pager inspection:** Open the entire scrollback in your pager with <kbd>⌃⇧H</kbd>, or just the last command's output with <kbd>⌃⇧G</kbd>. Configure a custom pager via `macos-pager` in [shoe.ini](configuration.md).

## Global Quake Terminal

Shoe includes a built-in system-wide drop-down terminal that slides in over any app or full-screen Space when you press <kbd>⌥`</kbd> (Option + Backtick).

Key features:
- Works globally from any application.
- Slides in from `top`, `bottom`, `left`, `right`, or `center`.
- Auto-hides when it loses focus (configurable).
- Supports translucent background (`macos-quake-alpha`), background dimming (`macos-quake-dim`), custom dimensions (`macos-quake-size`), custom screen area (`macos-quake-area`), and custom hotkey (`macos-quake-hotkey`).

Example configuration in `~/.config/shoe/shoe.ini`:

```ini
[main]
macos-quake-position=top
macos-quake-size=80x45
macos-quake-alpha=0.92
macos-quake-dim=0.4
macos-quake-auto-hide=yes
macos-quake-animation-duration=0.25,0.15
macos-quake-hotkey=Option+grave
```

See [Configuration](configuration.md#quake-terminal-settings) for every Quake option and its default value.
