---
title: Accessibility
description: Native VoiceOver screen reading, Reduce Motion support, CoreText typography, high-contrast themes, and keyboard-first terminal workflows on macOS.
section: Features
order: 5
---

Shoe is built on native macOS AppKit windows, menus, tabs, and splits, with first-class support for VoiceOver, low-vision display preferences, and keyboard-only navigation.

## VoiceOver

Every terminal pane in Shoe implements Apple's `NSAccessibility` text area protocol (`AXTextArea`) directly on top of the terminal grid rather than exposing an opaque canvas:

- **Screen reading & cursor tracking:** VoiceOver reads the visible terminal screen line by line and character by character, tracks the active caret position, and maps character ranges to exact screen coordinates.
- **Active selection:** Selecting text in the terminal updates `accessibilitySelectedText` and `accessibilitySelectedTextRange` (for linear selections within the visible screen) so screen readers and assistive tools know both what is selected and where it sits on screen.
- **Throttled updates:** Fast command output is coalesced (at most one notification every 100 ms) so noisy builds and log streams do not overwhelm speech output.
- **Pane titles with live status:** Each pane's accessibility label combines its title with active [Program Status](status.md) states (`waiting for input`, `working`, `done`, `error`) and messages, and notifies VoiceOver when status changes.
- **Spoken announcements:** Opening, filtering, or stepping through the **Command Palette** (<kbd>⇧⌘P</kbd>) and **Switch Terminal** (<kbd>⌘P</kbd>) announces the highlighted item and match count while focus stays in the search field.

## Readable Chrome & Status Indicators

Because Shoe uses AppKit controls instead of custom-drawn cross-platform UI chrome, macOS assistive technologies work across the application:

- **Native windows, menus & dialogs:** Windows, menu bar items, sheets, and SSH login prompts follow standard macOS accessibility roles and keyboard navigation.
- **Readable status badges:** Custom tab status indicators and the titlebar **Switch Terminal** button expose plain-language accessibility values and labels (such as `Waiting for input: Approve deploy?, ⌘2` or `Switch Terminal, 1 waiting`) instead of raw Unicode geometric shapes.

## Reduced Motion & Calm UI

Shoe respects macOS **System Settings › Accessibility › Display › Reduce Motion**:

- Split resize/close animations and Quake terminal slide transitions turn off automatically when Reduce Motion is enabled.
- You can also disable split animations explicitly in `shoe.ini` with `macos-split-animations=no`.
- Status indicators in tabs and the titlebar never use spinning or pulsing animations, and cursor blinking is off by default (`blink=no` under `[cursor]`).

## Low Vision, Contrast & Typography

- **Native CoreText rendering:** Text uses macOS CoreText with configurable font smoothing (`macos-font-smoothing=yes`), matching the crispness and weight of system apps.
- **Instant font scaling:** Resize text on the fly with <kbd>⌘+</kbd>, <kbd>⌘-</kbd>, and <kbd>⌘0</kbd>, or pick any preset under **Shoe › Settings › Font Size** (written cleanly back to `shoe.ini`).
- **86 bundled themes:** Switch between dark, light, and WCAG AAA high-contrast themes (including `modus-operandi` and `modus-vivendi`) from **View › Theme** or the Command Palette, or sync light and dark themes automatically with macOS appearance (`macos-follow-appearance=yes`).

## Keyboard-First Workflows

Most daily workflows in Shoe work entirely from the keyboard:

- **Command Palette (<kbd>⇧⌘P</kbd>):** Fuzzy-search and run any menu command, setting, theme, or SSH remote action.
- **Switch Terminal (<kbd>⌘P</kbd>) & Jump to Waiting (<kbd>⇧⌘U</kbd>):** Jump straight to any window, tab, split, or waiting terminal by keyboard.
- **URL & Hint overlays (<kbd>⇧⌘O</kbd>):** Open URLs and file paths or copy paths, git hashes, IP addresses, lines, and words from **View › Hints** without reaching for the pointer.
- **Prompt navigation & scrollback pager:** Step between shell prompts with <kbd>⌘↑</kbd> / <kbd>⌘↓</kbd>, or inspect full scrollback (<kbd>⌃⇧H</kbd>) and the last command's output (<kbd>⌃⇧G</kbd>) in your preferred pager or editor.
- **Customizable shortcuts:** Rebind any menu command in **Shoe › Change a Shortcut…** (see [Shortcuts](shortcuts.md)).

## Feedback

Accessibility matters deeply to Shoe. If you use VoiceOver, Zoom, Braille displays, or keyboard-only navigation and run into anything that reads awkwardly or gets in your way, please [open an issue on GitHub](https://github.com/gobijan/shoe/issues).
