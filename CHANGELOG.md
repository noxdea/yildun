# Changelog

## Unreleased

- Tell programs in the console the colors of the outer terminal, so that Neovim, bat, and others choose a light or dark scheme, and follow when it changes.
- Draw the colors that programs change, such as the background that some Neovim schemes set, in the tab of the program.
- Leave the next prompt out of `Terminal#command_output`, which also returned it for a command without output.
- Start the console in terminals that report no size, such as serial lines, with 80 columns and 24 rows.
- Show the next tab as soon as a program ends without a word. The console kept the screen of the closed tab until the next key or output.
- Count the lines of the history from the last one in a terminal with a single row.

## 0.1.2 - 2026-12-28

- Add tabs, scrollback browsing, and scrollback search to the console. They start with Ctrl+], which the `console.prefix` setting changes or turns off. Press it twice to send it to the program.
- Select and copy lines of the scrollback with `v` and `y`, and pass on what programs copy with OSC 52.
- Go from command to command in the scrollback with `{` and `}`, and select the output of one with `o`.
- Fix command records and command output on Ruby 3.1, where Yildun's stand-in for `Data` broke Tarazed's.
- Mark background tabs that wrote output or rang the bell.
- Pass the bell, the cursor style, and the Kitty keyboard protocol on to the outer terminal.
- Wait for programs that redraw their screen in one piece, and show large amounts of output about 1.7 times as fast.

## 0.1.1 - 2026-12-24

- Security: Require Tarazed 0.2.8, which fixes command injection through terminal replies.
- Draw colors, text styles, hyperlinks, and the application cursor in the interactive console, and write only the rows that changed.
- Pass the input modes a program requests on to the outer terminal, so application cursor keys, mouse reporting, focus events, and bracketed paste work inside the console.
- Use the outer terminal's alternate screen, which restores its previous contents on exit, and stop scrolling the first row out of view.
- Add `--exit-status` to exit with the command's status, and `--profile` to start a named profile.
- Capture all output of a command that exits before headless mode has read it.
- Report usage, settings, and startup errors in one line with a failing status, including interactive mode without a TTY.
- Read command output from the right rows after older ones leave the scrollback, find file links under any of their columns, and reap the process that opens a link.
- Accept a byte order mark in the settings file, and reject one that is not a JSON object.

## 0.1.0 - 2026-09-21

- Initial release.
