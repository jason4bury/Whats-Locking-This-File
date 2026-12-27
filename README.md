<p align="center">
  <img src="assets/Whats-Locking-This-File.png" alt="What's Locking This File icon" width="128">
</p>

# What's Locking This File?

Find out which program is stopping a file being deleted or moved, and close it.

![Version](https://img.shields.io/badge/version-v1.02-blue) ![Platform](https://img.shields.io/badge/platform-Windows-0078D6) ![PowerShell](https://img.shields.io/badge/PowerShell-5.1-5391FE) ![Licence](https://img.shields.io/badge/licence-MIT-green) ![Last commit](https://img.shields.io/github/last-commit/jason4bury/Whats-Locking-This-File)

## ✨ Features

What's Locking This File? is a PowerShell/WPF tool for when Windows says a file "is open in another program" and won't let you delete, move or rename it. It finds the program that has the file open and lets you close it.

- **Drop a file or folder on it**, choose one, or use **What's locking this?** on File Explorer's right-click menu.
- **Every program using it**, with its icon, window title, process number and when it started. It asks Windows' own Restart Manager, the same thing Windows Update and installers use.
- **Folders too**: checks every file inside (up to 20,000), plus programs running from the folder.
- **Close it** asks the program to close, the same as pressing its X, so you can still save your work. **Force close** (after asking) if it won't. Windows services can be stopped and File Explorer restarted. Parts of Windows are shown but never closed.
- **Look as admin** finds and closes programs started as admin or by another account (Windows asks first).
- **When nothing is using it**: **Recycle it**, **Move it...** or **Open its folder** straight from the app.
- **Light or dark**: Light, Dark or the same as Windows.

## 🖼️ Screenshots

![What's Locking This File?, light look](docs/screenshots/main-window.png)

![What's Locking This File?, dark look](docs/screenshots/dark.png)

## 📋 Requirements

- Windows 10 or 11.
- Windows PowerShell 5.1 (built into Windows) with .NET Framework 4.7.2 or later.
- Admin rights only to close programs that run as admin, or to stop Windows services (Windows asks each time).
## 📦 Installation

1. Download `Whats-Locking-This-File-v1.01.zip` from the [latest release](../../releases/latest) and unzip it wherever you like to keep it.
2. Double-click **What's Locking This File.cmd** in the unzipped folder. It makes a **What's Locking This File** shortcut there and in the Start menu, and starts the tool. From then on, use the shortcut, the Start menu or a pinned taskbar button.

Nothing is installed and no Windows settings are changed. The shortcut runs the script with PowerShell's execution policy bypassed for that run only.

**From the repo:** clone it and double-click **Start What's Locking This File.cmd**.

### Why no exe

Home tools used to ship as PS2EXE exes, and antivirus programs (ESET among them) kept flagging those exes as generic trojans by mistake. A plain script and a shortcut give the same one-click start without the false alarms, and you can read exactly what runs.

### Build a release

Double-click **Build.cmd** in the repo folder. It reads `build.json`, checks every script for syntax errors and that `$script:AppVersion` matches the newest `CHANGELOG.md` entry (if the version lives in a file of its own, add `"VersionFile": "src\\<file>.ps1"` to `build.json`; that file can call it `$script:<Name>Version`), runs PSScriptAnalyzer if it's installed, copies the release files into `..\Builds\What's Locking This File v<version>\`, zips that folder for the GitHub release, refreshes `..\Builds\What's Locking This File.lnk` (what the Home Launcher starts) and scans the result with ESET's command-line scanner if it's installed.

## 🚀 Usage

1. Start What's Locking This File (the shortcut, the Start menu, or **What's Locking This File.cmd**).
2. Drag the stuck file or folder onto the window (or press **Choose a file...** or **Choose a folder...**, or paste its path and press **Look**).
3. Press **Close it** on the program using it. If it has no window or won't close, the app offers **Force close**.
4. When it says **Nothing is using it now**, delete, move or rename it as usual, or use **Recycle it** or **Move it...**
5. **F5** looks again; **F1** opens Help.

## ⚙️ Configuration

At the bottom of the window: **Add to the right-click menu** (adds "What's locking this?" for files and folders, just for you, no admin; in Windows 11 it's under **Show more options**) and **Look**.

**Where settings live:** `%APPDATA%\What's Locking This File\` holds `settings.json` (the look) and a log of what was closed. The right-click menu entry is in `HKEY_CURRENT_USER\Software\Classes\*\shell\WhatsLockingThis` and `...\Directory\shell\WhatsLockingThis`, and unticking the box removes both. Nothing is ever kept inside the repo or the `Builds\` folder, and nothing is sent anywhere.

## 📝 Changelog

See [CHANGELOG.md](CHANGELOG.md).

## 📄 Licence

[MIT](LICENSE). Copyright (c) 2026 Jason Rhodes.

Created by Jason Rhodes, built with Claude (Anthropic).