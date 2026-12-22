# Changelog

Release notes for each version are on the [GitHub releases page](https://github.com/SH1FT-W/agentbar/releases). Changes not released yet are listed under *Unreleased*.

## Unreleased

### Fixed
- Cost: the API value of tokens uses the current list prices. Cache reads were counted at 10 % of the input price for every model, but cost 5 % on Opus and Sonnet 5.5 and 5.6 and 2.5 % on Fable 5.1 and 5.2; writes to the 1-hour cache were counted at 125 % instead of 200 %; Opus 5.6, Fable 5.2 and Haiku 5.5 had the price of an older model. Days that are already in the statistics keep their value.
- First use: when AgentBar was already running before Claude Code (or Xcode's assistant or Cowork) was used for the first time, sessions showed up only after up to 5 minutes and then updated once a minute until the next launch. The new log folder is now noticed within seconds and watched like the others.
- VoiceOver: the sliders for the usage warnings and the office opacity and the fields for the pairing code and the weather location have names, and the warning sliders read the percentage you set.
- Clicking the notification about a new version did nothing; it now opens Settings, where the notes and the update button are.
- Update notes that were edited on github.com lost their bullets and headings in the update window.

## 26.12.5

### Fixed
- Settings: notices from the actions in Settings now show at the top of the Settings window as well, not only in the menu. Before, a failed *Set Up* of precise detection (for example a broken `~/.claude/settings.json`) or a failed *Launch at login* left the Settings window unchanged.

### Changed
- Settings: *Holiday decorations* names every occasion it covers (Valentine's Day, Easter, Halloween, Advent to New Year's Eve), and the greyed out *Real weather behind the glass* says it needs a weather location.
- Docs: the README says that the usage warnings at 80 % and 95 % are defaults you can change, and the version line on the project page is current again.

## 26.12.4

### Added
- Settings: quiet hours start and end at any minute (for example 22:30 to 6:45), not only on the full hour. Quiet hours you set before keep their hours and start on the full hour as before.

### Changed
- Tests: the self tests render the settings with quiet hours switched on, and CI runs them in German and in English.

## 26.12.3

### Fixed
- Usage: in the last minute before a reset the menu said "Resets in 0 min" and the notification "Fresh window in 0 min". They now say "Resets in < 1 min" and "A fresh window starts any moment".
- VoiceOver: the two hour pop-ups of the quiet hours have names, and a session row says when its context is almost full (the small bar is hidden from VoiceOver).

### Changed
- Settings: quiet hours with the same start and end hour have no effect; the settings now say so instead of staying silent.

## 26.12.2

### Fixed
- Office: the window stayed black on the first open after launch and only showed the office after closing and opening it again. A new window already has an empty content view, and the office view was only put in when there was none.
- Office: lower CPU use while the office is visible. The wall display resolved, measured and drew all its texts in every frame although its content changes at most once a minute; it is now drawn only when what it shows changes (#1).

## 26.12.1

### Fixed
- Office: while an agent was waiting, its pulsing hand badge drew the symbol at a new size in every frame. macOS keeps every symbol size it has drawn, so the app grew by hundreds of MB over days. The badge now pulses as a whole with one fixed symbol size, and symbols are drawn from a small cache (#1).

## 26.11.3

### Changed
- Office: a walking figure's name tag turns faint while it covers the face of someone seated behind it.
- Office: the middle sofa tag sits one row lower, so all three sofa tags show readable names instead of a few letters.
- Settings header and the empty menu show Clawd instead of a generic sparkles symbol.

## 26.11.2

### Changed
- Much lighter while agents work: timestamps are parsed about a thousand times faster, the stats file is saved every 2 minutes instead of every 20 seconds, the session list is read at most every 2 seconds, the closed Office no longer redraws in the background, and the menu bar icon only redraws when its numbers change.
- Settings: both menu bar options are in the *Menu Bar* section; greyed out usage options say they need *Fetch usage*; *Fetch usage* mentions the keychain prompt; the fixed shortcut says it is fixed.
- A new pairing code asks first, because your other Macs lose the connection until they get it. Copying the code shows a check mark.
- Session rows keep the file name whole when the line is tight; the helper count shrinks to an icon.
- In the Office, waiting name tags stay orange under the pointer, and the tooltip explains the orange battery (context almost full).
- *Try Again* after a failed update installs again instead of only checking.

### Fixed
- With ~/.claude shared between Macs, a Mac could drop the tokens of its own sessions from the stats when the other Mac reported them too. Sessions whose process runs on this Mac now always count here.
- Writing ~/.claude/settings.json (hooks) never leaves the file readable by other users, not even for a moment, and a change Claude Code makes at the same time is no longer overwritten.
- Other Macs: idle connections from the local network can no longer block the sync, and recorded messages are not accepted again after a Mac went quiet.
- Release notes in the menu and in Settings no longer show raw Markdown.
- German texts: "Sek." used consistently, "Edits OK"; VoiceOver reads the Office shortcut in German.

## 26.11.1

### Added
- "Agent is waiting" notifications wait for a delay you choose (20 seconds by default, or immediately; permission prompts after 10 seconds at most, since the agent is blocked) and notify only once per waiting state, so short pauses and status flicker stay quiet.
- Clicking a notification brings the exact tab to the front in Terminal and iTerm2 (matched by tty) and in Ghostty (matched by folder, only when exactly one tab is there).
- The terminal of a session is now also found without hooks, from the Claude process (tty and app).
- Usage warnings at two thresholds (80 % and 95 % by default) for both the 5-hour and the weekly window, once per threshold and window, remembered across restarts.

### Changed
- No notification while the session's terminal app is in front (unless "Even when in front" is on); a new notification for a session replaces its previous one.
- Keep awake no longer polls every 5 seconds; only "While agents work" follows the agents.
