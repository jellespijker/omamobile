# Swipe (glide) typing on the on-screen keyboard: what exists

**Status (2026-12-06):** TuxOSK is packaged (`packages/tuxosk`, with the seat-listener and landscape fixes found on the S22) and is a third choice in Setup > Keyboard from `omamobile-shell` 0.2.168 (`omamobile-osk use tuxosk`); no hand edits are needed any more. Used daily on the S22. The research below is from before.

Research only, 2026-12-04. Nothing was installed or changed on the phone or in any repository. The phone side today is Hyprland 0.57, squeekboard 1.43.1, the shell shows and hides the keyboard through `sm.puri.OSK0` (`packages/omamobile-shell/bin/omamobile-osk-watch`, `plugins/omamobile.keyboard/`), `hypr/phone.lua` matches the keyboard's layer by namespace `^osk$` (above the lock) and its virtual keyboard by name (`hl-virtual-keyboard-squeekboard`, `hl-virtual-keyboard-tactus`).

Hyprland's binary (`strings /usr/bin/Hyprland`, 0.57.2 on the laptop) offers `zwp_input_method_manager_v2`, `zwp_virtual_keyboard_manager_v1`, `zwp_text_input_manager_v1` and `_v3`. It has **no input-method-v1** and **no `zphoc_device_state_v1`**. That rules out every KWin-path keyboard (Maliit, plasma-keyboard, fcitx5's KWin mode) and means upstream Stevia needs a patch to start.

## Recommendation, ranked

1. **Add a swipe decoder to Tactus.** Tactus is the opt-in Stevia-based keyboard in open PR [derekross/omamobile#888](https://github.com/derekross/omamobile/pull/888). It has no swipe today, but it is the only candidate already wired into omamobile: `sm.puri.OSK0`, namespace `osk`, `hl-virtual-keyboard-tactus` in `phone.lua`, Setup > Keyboard, the Chromium text-input-v3 workaround and the Omarchy theme. It also already has autocorrect and a word-frequency list.
   - What to add: a geometric (SHARK2-style) decoder. TuxOSK's is 135 lines of MIT C++ (`src/swipe.cpp`/`.h`) and uses the **same** hermitdave FrequencyWords en_50k list Tactus ships. It would be ported to C or linked in.
   - Where it fits: Stevia's `key-drag` feature already delivers the finger path across keys. The path has to reach the decoder as coordinates, not letters. Tactus's `0004-osk-widget-own-keys-and-where-a-tap-landed.patch` already records where taps land, so the plumbing is partly there.
   - What is missing: Tactus has no suggestion row, so a swipe would commit the top word and give alternatives only through Backspace-undo, unless a strip is added.
   - Effort: about 2 to 5 days for English, plus tuning on the phone. Licences fit: MIT into GPL-3.0-or-later.
2. **Try TuxOSK as is**, as a quick look at what swipe feels like on the phone ([github.com/Mandrusian/tuxosk](https://github.com/Mandrusian/tuxosk), MIT).
   - It does real swipe today, with a SHARK2 decoder, a suggestion strip and autocorrect. It uses input-method-v2, virtual-keyboard-v1 and layer-shell, and it owns `sm.puri.OSK0`.
   - Against it: the repo is 12 days old, has 4 commits, no stars and no package, and it is written for phosh. Its layer namespace is `tuxosk`, not `osk`, so the above-lock rule in `phone.lua` would not match it. It has never been tried on Hyprland.
   - Using it would mean a third name in `omamobile-osk` and `phone.lua`'s `osk_devices`. Effort to try: under a day (cmake build on the phone).
3. **Stock Stevia + swipeGuess through the `pipe` completer.** Documented upstream, but crude: it matches the sequence of letters crossed, not the shape, and the user picks the word from the completion bar.
   - Stock Stevia also does not start on Hyprland: it needs phoc's device-state protocol (Tactus patch 0001 exists for this reason).
   - Arch's `stevia` package conflicts with `squeekboard`.
   - Only worth it as a quick prototype inside Tactus: turn the pipe completer back on, with `osk-features ['key-drag']`.
4. **futo-osk.** This has the best swipe accuracy of anything found, but its licence is non-free.
   - Accuracy: FUTO's neural decoder gets 92% of words right first time, against 76% for the AOSP fallback.
   - Licence: it links FUTO Keyboard under the FUTO Source First License (non-commercial, not OSI). The decoder helper is GPL-3.0 and the models are under the FUTO Model Weights License. Fine for personal use, but not something omamobile can ship as part of its own packages.
   - Packaging: Alpine/postmarketOS only, GTK4, about 75 MB of data, and ExecuTorch to build.
5. **Not viable for swipe here:** squeekboard (no swipe, no work in progress), wvkbd (no D-Bus, a shell-pipe swipe), Maliit and plasma-keyboard (input-method-v1 only), fcitx5 virtual keyboards (no swipe, KWin or Weston targets), slatekbd (no swipe).

## Per candidate

| Keyboard | Swipe today? | Maturity | Protocols / Hyprland | Arch / ALARM aarch64 | Licence | Show/hide |
|---|---|---|---|---|---|---|
| Tactus 0.1.5 | **No.** Autocorrect on word end, no suggestion row | Open PR, one developer's daily keyboard since 2026-11-17 (Pixel 9a) | Stevia's: im-v2, vk-v1, layer-shell (`osk`). Runs on Hyprland with patch 0001 | Built in omamobile (`packages/tactus`, `arch=(aarch64)`), not merged | GPL-3.0-or-later (+ CC-BY-SA-4.0 word list) | `sm.puri.OSK0` (from Stevia) |
| Stevia 0.59.0 | **Letters only.** `key-drag` + `pipe` completer (swipeGuess). Completion: hunspell, presage, pipe, fzf, varnam, uim | Mature, Phosh's default | im-v2, vk-v1, layer-shell, **requires `zphoc_device_state_v1`** → unpatched it doesn't come up on Hyprland | `extra/stevia` 0.59.0 aarch64 on ALARM, **conflicts squeekboard** | GPL-3.0-or-later | `sm.puri.OSK0` |
| squeekboard 1.43.1 | **No** | Last tag v1.43.1 2024-11-24, last commit 2026-03-31 | im-v2, vk-v1, layer-shell | `extra/squeekboard` aarch64 | GPL-3.0-or-later | `sm.puri.OSK0` |
| TuxOSK | **Yes**, SHARK2 shape match + suggestions + autocorrect | Created 2026-11-22, 4 commits, 0 stars, English only | im-v2 (+keyboard grab), vk-v1, layer-shell (namespace `tuxosk`). Hyprland untried | None (build with cmake) | MIT (word list CC-BY-SA-4.0) | `sm.puri.OSK0` (SetVisible + Visible) and auto on im-v2 activate |
| futo-osk v0.2.0 | **Yes**, neural (FUTO Swipe) or AOSP fallback, prediction | Created 2026-11-18, 10 commits, tested on Pixel 6a postmarketOS | im-v2, vk-v1, gtk4-layer-shell `osk`. Hyprland untried | None (Alpine APKBUILDs) | FUTO Source First 1.1 (non-free); decoder GPL-3.0; models FUTO Model Weights | `sm.puri.OSK0` |
| wvkbd 0.21 | **Letters only**: `-O` prints keys crossed, pipe to swipeGuess and a typing script | Mature, sxmo's keyboard | im-v2 (for `--auto`), vk-v1, layer-shell. Works on wlroots-type compositors | AUR `wvkbd` (aarch64 listed), not on ALARM | GPL-3.0 | Signals (USR1 hide, USR2 show, RTMIN toggle), **no D-Bus** |
| Maliit keyboard 2.3.1 | No (swipe = cursor move) | Last release 2022-07 | Wayland via input-method-v1 → **not on Hyprland** | AUR (x86_64 only) | LGPL-3 / BSD | maliit-server |
| plasma-keyboard 6.8 | No (swipe only for alternate keys) | Active, KDE | input-method-v1 only, "Cannot run standalone", KWin launches it → **not on Hyprland** | `extra/plasma-keyboard` aarch64 | GPL-2.0-or-later | KWin |
| fcitx5-virtualkeyboard-ui | No | Active, targets Weston | fcitx5 addon | AUR `-git` | (no SPDX on GitHub) | fcitx5 |
| slatekbd | No (PC-style tablet keyboard) | 2 commits, 2026-10 | im-v2, vk-v1, layer-shell, Hyprland-first | AUR `slatekbd` | MIT | CLI and signals |

### Sources and details

- **Tactus.** It is not in this checkout: `git log --all -- packages/tactus` is empty, because the clone has 1 commit. The package is on PR [#888](https://github.com/derekross/omamobile/pull/888), branch `W4HO-ham/omarchy-mobile:tactus-keyboard`, still open. The shell side (`omamobile-osk`, Setup > Keyboard) was merged in [#896](https://github.com/derekross/omamobile/pull/896).
  - What the PR says: "builds from Stevia 0.59.0 ... six patches to Stevia's files", "Stevia's own word completion is off", "English only ... no row of suggestions".
  - Patch `0001-run-without-the-device-state-protocol.patch`: "on a compositor without it the keyboard never becomes ready. Hyprland doesn't have it."
  - The shell README says `omamobile-osk-watch` reads "sm.puri.OSK0, squeekboard's or Tactus's".
- **Stevia.** Repo: <https://gitlab.gnome.org/World/Phosh/stevia> (HEAD 2026-12-04, 0.59.0 released Nov 2026, adds vosk speech input).
  - NEWS 0.28.0 (May 2023): "Add a mode that allows to input characters without lifting the finger. With this swipeGuess can sensibly be used as pipe based completer". NEWS 0.27.0 added the pipe completer.
  - `doc/phosh-osk-stevia.rst`, EXAMPLES, gives the recipe: `gsettings set mobi.phosh.osk.Completers default pipe`; `...Completers.Pipe command "swipeGuess .../words-qwerty-en"`; `gsettings set mobi.phosh.osk osk-features "['key-drag']"`.
  - Searching its issues and MRs for swipe, gesture or glide finds only swipe-to-hide and layout swipes. There is no gesture-typing work.
  - Arch PKGBUILD: <https://gitlab.archlinux.org/archlinux/packaging/packages/stevia> (`conflicts=(squeekboard)`). ALARM: <https://archlinuxarm.org/packages/aarch64/stevia>.
- **squeekboard.** Issue [#52 "Swipe input"](https://gitlab.gnome.org/World/Phosh/squeekboard/-/issues/52) has been open since 2019. [#289](https://gitlab.gnome.org/World/Phosh/squeekboard/-/issues/289) was closed and points at FlorisBoard, AnySoftKeyboard PR 1870 and okboard as engines to borrow. No MR matches swipe, gesture or glide. Tags: <https://gitlab.gnome.org/World/Phosh/squeekboard/-/tags>.
- **TuxOSK.** <https://github.com/Mandrusian/tuxosk>. README: "Swipe typing (SHARK2-style decoder), word suggestions, autocorrect ... Replaces the stock phosh keyboard". `src/main.cpp` owns `sm.puri.OSK0` and gets its layer surface with namespace `"tuxosk"`.
- **futo-osk.** <https://github.com/fallaciousreasoning/futo-osk>. README sections "How it fits together", "Licence" and `swipe-decoder/README.md`. FUTO Keyboard: <https://github.com/futo-org/android-keyboard>. FUTO's licence: <https://github.com/futo-org/android-keyboard/blob/master/LICENSE.md>.
- **wvkbd.** <https://github.com/jjsullivan5196/wvkbd> (also <https://git.sr.ht/~proycon/wvkbd>). AUR: <https://aur.archlinux.org/packages/wvkbd>.
- **Maliit.** <https://github.com/maliit/keyboard> (last commit 2024-09, release 2.3.1 2022-07-21). <https://github.com/maliit/framework> has a Wayland connection through input-method-v1.
- **plasma-keyboard.** <https://invent.kde.org/plasma/plasma-keyboard>. README: "uses the input-method-v1 Wayland protocol". ALARM: <https://archlinuxarm.org/packages/aarch64/plasma-keyboard>.
- **fcitx5-virtualkeyboard-ui.** <https://github.com/clear-code/fcitx5-virtualkeyboard-ui> ("main target environment ... Weston").
- **slatekbd.** <https://github.com/maxDTM/slatekbd>.
- Also found, for KDE, X11 or uinput only and not worth it here: [thumbpad](https://github.com/krysded/thumbpad) (input-method-v1), [touchkbd](https://github.com/mikana30/touchkbd) (Python, uinput, SHARK2), [vboard](https://github.com/archisman-panigrahi/vboard).

## Swipe decoders that could go into Tactus, Stevia or squeekboard

| Decoder | Method | Language / licence | Fit, effort |
|---|---|---|---|
| TuxOSK `SwipeDecoder` ([swipe.h](https://github.com/Mandrusian/tuxosk/blob/master/src/swipe.h)) | SHARK2-style: resample the path to 32 points, match it against the ideal polyline through the key centres of each word, weighted by key coverage and frequency. API: `setLayout(26 key centres, keyW, keyH)`, `decode(path, n)` → ranked words | C++, about 135 + 210 lines (with lexicon), **MIT** | Best fit for Tactus or Stevia (C). Port in about a day, the integration into the keyboard in a few more |
| swipeGuess (<https://git.sr.ht/~earboxer/swipeGuess>) | Reads the letters crossed on stdin and prints the first wordlist entry that is a subsequence with the same first and last letter. No geometry | C, **AGPL-3.0**, last commit 2026-02 | Works with Stevia's `pipe` today (hours). Poor accuracy, and the word order in the list matters a lot (`mapScore`) |
| FlorisBoard `StatisticalGlideTypingClassifier.kt` ([florisboard](https://github.com/florisboard/florisboard)) | Statistical shape and location matching with pruning | Kotlin, **Apache-2.0** | Mature algorithm. Has to be rewritten in C or Rust: about 1 to 2 weeks |
| AnySoftKeyboard `GestureTypingDetector.java` ([ASK](https://github.com/AnySoftKeyboard/AnySoftKeyboard)) | Corner detection + path distance, design notes in its PR 1870 | Java, **Apache-2.0** | Same as FlorisBoard: a rewrite of about 1 to 2 weeks |
| CleverKeys ([tribixbite/CleverKeys](https://github.com/tribixbite/CleverKeys)) | "in-house swipe engine" (neural, ONNX) | Kotlin, GPL-3.0 | Interesting but Android-bound. A port is weeks |
| FUTO swipe-library + models ([gitlab.futo.org/keyboard/swipe-library](https://gitlab.futo.org/keyboard/swipe-library)) | Neural (ExecuTorch), 92% top-1 per futo-osk | C++, library GPL-3.0, models under FUTO Model Weights License ("powered by FUTO Swipe" attribution) | Highest accuracy. Usable from a GPL keyboard as a pipe helper (futo-osk's `futo-swipe-decoder` speaks a line protocol on stdin/stdout). The cost is ExecuTorch on aarch64 and the model download: about 1 to 2 weeks |
| okboard / okb-engine (git.tuxfamily.org/okboard) | Curve matching, SailfishOS | C++/Python | Inactive. Only a reference |

HeliBoard and OpenBoard get gesture typing only from Google's proprietary `libjni_latinimegoogle.so`, so there is nothing open to reuse from them.

**Suggested path:**
1. Prototype in Tactus: re-enable Stevia's `pipe` completer with `key-drag` and swipeGuess. This needs no code and settles whether swiping works under Hyprland at all.
2. Replace swipeGuess with a port of TuxOSK's MIT SHARK2 decoder, fed with coordinates, using Tactus's existing FrequencyWords list and autocorrect.
3. Optionally add the FUTO neural decoder later as a pipe helper.

## TuxOSK on the S22: first run, findings and fix (2026-12-06)

The first run on the S22 (Hyprland 0.57, `tuxosk-0.1.0.r4.g446955d-1`) found two faults. Both were analysed and fixed on the laptop: `pkgrel=2`, patches in `swipe/tuxosk-pkg/`, runbook in `swipe/INSTALL.md`. The fixed package has not been run on the phone yet.

### 1. The keyboard came up but took no touch

- **Symptom.** It started and owned `sm.puri.OSK0`, came up on a focused field, and typing did nothing. The journal had no error.
- **Cause.** tuxosk binds `wl_seat` in its registry handler, but adds the seat listener only after a second `wl_display_roundtrip()`. Hyprland sends `wl_seat.capabilities` once, right after the bind (`CWLSeatResource` constructor). It sends it again only when the set of capabilities changes (`CWLSeatProtocol::updateCapabilities` returns early on an unchanged set). libwayland drops an event that arrives for a proxy with no listener. So tuxosk never called `wl_seat_get_touch` or `wl_seat_get_pointer`. It drew its surface and never got a single touch or click. Nothing failed, so nothing was logged.
- **Why it works on phosh.** wlroots sends the capabilities again whenever an input device is added, and tuxosk's own virtual keyboard is one. That resend reaches the late listener.
- **Proof on the laptop.** The laptop runs Hyprland 0.57.2. A 30-line client that binds the seat the same way, with no surface and no input method, gets: "listener after 2nd roundtrip (upstream): capabilities NEVER received". With the listener added at the bind, it gets "received (7)".
- **Candidates ruled out:**
  - (a) Touch is not missing: tuxosk has a full `wl_touch` path (down, motion and up feed the same `Ui::touchDown`, `touchMotion` and `touchUp` as the mouse, swipe paths included). It was never bound.
  - (b) The input method was not lost. An unavailable input method prints "input method unavailable" and retries every second, and the journal had no such line. Hyprland also ignores the commit serial.
  - (c) The keymap is uploaded (`setupKeymap`, the US layout).
  - (d) Keyboard interactivity is NONE, as it should be for a keyboard, and there is no input region (the whole surface takes input), the same as squeekboard.
- **Fix:** `0002-seat-listener-at-bind.patch`. The listener goes on the seat in the registry handler, right after the bind. It also adds null-UI guards and destroys an unavailable input method before asking again. With `tuxosk -v`, the log now has a "seat capabilities 7 (touch 1, pointer 1)" line.

### 2. Landscape: taller than the screen

- **Cause.** Rows are 12% of the width, so the height is 52 + 0.6 × width × scale. At 780 logical px wide that is 520 or more, on a 360 px high screen.
- **Fix:** `0003-landscape-height-cap.patch`, with a new setting `max_height_fraction` in `~/.config/tuxosk/config`.
  - Default 0.45. 0 turns the cap off, otherwise the range is 0.2 to 1.
  - In landscape, the rows shrink so that the keyboard is at most that share of the screen's height. On the S22 that is 162 px (rows of 22 px). Key labels shrink with them.
  - Portrait is never capped, so `height_scale` keeps working there.
  - How it detects landscape: the keyboard is in landscape when its width is nearer the output's long side. The sides come from xdg-output's logical size (bound at version 2, which Hyprland re-sends on each layout change). Without xdg-output, they come from the wl_output mode over its scale.
  - If 0.45 is too cramped, 0.5 to 0.55 gives rows of 26 to 29 px.

### Verdict

TuxOSK is not unsuitable for Hyprland. It needs nothing that is specific to phosh: layer-shell, input-method-v2 and virtual-keyboard-v1 are all there. The fault was an ordering bug that only wlroots hides. This is worth reporting upstream (Mandrusian/tuxosk) with patch 0002. Whether swipe works well on the phone is still to be tested. If TuxOSK fails again for a new reason, the fallback stays recommendation 1 above: the decoder in Tactus.
