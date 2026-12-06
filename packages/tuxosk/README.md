<!-- SPDX-License-Identifier: MIT -->
# tuxosk

[TuxOSK](https://github.com/Mandrusian/tuxosk) (MIT; its English word list is CC-BY-SA-4.0), an on-screen keyboard with swipe typing, a suggestion strip and autocorrect, at a reviewed commit with three patches (see the PKGBUILD header). Opt-in: install it, then choose **Swipe (TuxOSK)** in Setup > Keyboard, or run `omamobile-osk use tuxosk`. `omamobile-osk use squeekboard` goes back.

Settings live in `~/.config/tuxosk/config` and are read when it starts: `height_scale=` (0.5 to 2.5) for bigger keys, `max_height_fraction=` (landscape cap, default 0.45). Learned words go to `~/.local/share/tuxosk/user.txt` in plain text; password and PIN fields and terminals are left out of learning.

What it lacks next to squeekboard: Omamobile's action row (mic, paste, emoji, hide, the language sheet). It ignores the screensaver's `screen-keyboard-enabled` setting. Findings: [device/r0s/SWIPE-KEYBOARD.md](../../device/r0s/SWIPE-KEYBOARD.md).
