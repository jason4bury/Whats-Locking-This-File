# Changelog

All notable changes to this project are documented here. The format follows
[Keep a Changelog](https://keepachangelog.com/en/1.1.0/), with versions numbered
`<major>.<minor>` and a two-digit minor (v1.00, v1.01 ... v1.10) to match the release folder names.

## [Unreleased]

## [1.00] - 2026-12-15
First release.

### Added
- Finds every program that has a file open (or any file in a folder, up to 20,000, plus programs running from it), using Windows' Restart Manager.
- Close it (asks the program to close), Force close after asking, Stop service, Restart Explorer; parts of Windows are shown but never closed.
- Look as admin, for programs started as admin or by another account.
- Recycle it, Move it... and Open its folder once nothing is using it.
- Drag and drop, and an optional "What's locking this?" right-click menu entry for files and folders (per user, no admin).
- Help, About, and Light, Dark or the same as Windows.