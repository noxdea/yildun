---
layout: guide
title: Interactive usage
description: Run a shell, use tabs, and scroll and search the history.
---

The `yildun` command opens an interactive terminal. It sends your input to the shell in the current tab and redraws that tab's screen.

## Start a shell or a command

Use the configured default profile:

```sh
yildun
```

Or launch a command instead of that profile:

```sh
yildun --command 'sh'
```

Or start another configured profile:

```sh
yildun --profile work
```

`--command` creates a temporary command profile with no profile environment overrides and uses the directory from which you launched Yildun. It replaces the selected profile's command, environment overrides, and working directory; other settings, such as the scrollback limit, still load.

For a source checkout, run `bundle install` and use `bundle exec exe/yildun` from the repository directory.

## Type and navigate

Yildun forwards the bytes from your outer terminal to the session. Editing behavior, history, completion, and interrupt handling depend on the shell or program running inside it.

| Input | Usual shell behavior |
| --- | --- |
| Enter | Submit the current command. |
| Backspace | Edit the current input. |
| Up / Down | Browse shell history, if supported by the shell. |
| Tab | Complete a command or filename, if supported by the shell. |
| Ctrl+C | Interrupt the foreground command. |
| Ctrl+D on an empty prompt | Send end-of-input; many shells exit. |
| `exit`, then Enter | Exit the shell and close its tab. Yildun ends with the last tab. |

These are shell controls. If the outer terminal intercepts a key combination, Yildun does not receive it.

Pasting uses the input sent by your outer terminal. Resize the outer terminal to resize the session; `--columns` and `--rows` set its initial size, but interactive rendering then follows the real terminal dimensions.

## Use tabs

Press the prefix key, Ctrl+], and then one more key. The last row lists the keys while Yildun waits for the second one.

| After Ctrl+] | Action |
| --- | --- |
| `c` | Open a tab with the default profile in the current tab's directory. |
| `n` / `p` | Go to the next or previous tab. |
| `1` to `9` | Go to that tab. |
| `x` | Close the tab and end its program. |
| `[` | Scroll through the history. |
| `/` | Search the history. |
| Ctrl+] | Send Ctrl+] to the program. |

The last row shows the tabs when there is more than one. A tab uses the title that its program sets, or else the profile name. A `*` marks a tab with new output, and a `!` one that rang the bell. A new tab starts in the current tab's directory only if the shell reports it, which is what [Tarazed's shell integration](https://github.com/noxdea/tarazed#shell-integration) does. Otherwise it starts where the current tab started.

To use another prefix key, see [Configuration](configuration.md#settings-that-affect-the-console).

## Scroll and search the history

| Key | Action |
| --- | --- |
| Up / Down, `k` / `j` | Move one line. |
| Page Up / Page Down, `b` / `f` | Move one page. |
| Home / End, `g` / `G` | Go to the oldest or newest line. |
| `/`, text, Enter | Search. Lowercase text ignores case. |
| `n` / `N` | Go to the next older or newer match. |
| `{` / `}` | Go to the previous or next command. The last row shows it, and its exit status if it failed. |
| `o` | Select the output of the current command, or of the last one in view. |
| `v` | Select lines, starting with the match or the last line in view. Move to select more. |
| `y` | Copy the selected lines and return to the program. |
| `q`, Escape | Return to the program. Escape first ends a selection. |

`{`, `}`, and `o` need a shell that marks its commands, which [Tarazed's shell integration](https://github.com/noxdea/tarazed#shell-integration) does.

Yildun copies through the outer terminal, with an OSC 52 sequence. Some terminals ignore it or ask first. Programs in any tab can copy the same way, but cannot read the clipboard.

The search starts at the newest match in view or above it. Programs keep running while you scroll, and the view stays on its text. The `scrollback_limit` setting controls how many lines are kept.

## Read output

The console draws the current screen with its colors, text styles, and cursor, and passes hyperlinks and the bell on to the outer terminal. Colors that a program changes with OSC 4, 10, 11, and 12 apply to its own tab.

When a program asks for application cursor keys, mouse reporting, focus events, bracketed paste, a cursor style, or unambiguous keys (the Kitty keyboard protocol), the console requests the same from the outer terminal. What works depends on what that terminal supports.

The console uses the outer terminal's alternate screen. When the child process ends, Yildun restores terminal input mode and the screen you started from. Add `--exit-status` to exit with the status of the last tab's program. Use [headless mode](headless.md) to keep a plain-text screen snapshot in a file.

## Panes, links, and saved sessions

The Ruby library also has pane state, link lookup, and session-state helpers. The console does not provide a pane layout or restore sessions.

The default `keymap` setting contains entries such as `cmd+t`, `cmd+d`, and `cmd+f` for applications that embed Yildun. The console does not use them.

See [Configuration](configuration.md) to choose the shell and environment that the console starts with.
