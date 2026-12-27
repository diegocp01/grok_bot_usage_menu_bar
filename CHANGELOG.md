# Changelog

All notable changes to this project will be documented here.

## 0.1.0 - Unreleased

- Add the native universal macOS menu-bar app.
- Show weekly Grok Bot usage as a battery or percentage.
- Show a live countdown or reset clock time, or hide the time for a more compact menu-bar item.
- Add configurable refresh intervals and enable Launch at Login by default.
- Add Check for Updates with confirmation, rebuild, and restart from GitHub `main`.
- Read the existing Cursor sign-in locally and fail closed on unavailable data.
- Fall back to the Grok Bot app's last saved usage when the Cursor login has expired.
- Read the file format Grok Bot 1.15 saves usage in, and show an old reading marked with its age instead of `--:--`.
- Start Grok Bot briefly in the background for a new number when the saved one is over an hour old.
