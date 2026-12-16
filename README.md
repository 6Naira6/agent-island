# Agent Island

**Website:** [6naira6.github.io/agent-island](https://6naira6.github.io/agent-island/)

<p align="center">
  <img src="Icon/AppIcon.png" alt="Agent Island app icon" width="180">
</p>

Agent Island is a lightweight macOS menu-bar app that places a Dynamic Island-style panel around a MacBook notch. It can display live replies from supported coding-agent tools, let you switch between recent chats, send a prompt with voice input, and summarize local usage data.

The app is designed for Apple-silicon Macs with a built-in notch. It can also run on other supported Macs, though the panel will not surround a notch.

## Features

- Live response view with Markdown, tables, and copyable code blocks
- Recent-chat picker and automatic following of the latest active chat
- Optional voice input and follow-up prompts
- Local usage summaries
- Optional hiding from screen sharing
- Menu-bar controls for selecting a view, expanding the panel, and quitting

## Requirements

- macOS 13 or later
- Apple-silicon Mac for the provided build configuration
- Xcode Command Line Tools
- The coding-agent tools whose local sessions you want to view

Install the command-line tools if needed:

```bash
xcode-select --install
```

## Build and install

Clone this repository and build the app:

```bash
git clone https://github.com/6Naira6/agent-island.git
cd agent-island
./build.sh
```

The build creates `Agent Island.app` in the repository directory. Open it with:

```bash
open "Agent Island.app"
```

To install or replace the copy in `/Applications` and launch it:

```bash
./build.sh install
```

The install command stops an existing Agent Island process and replaces `/Applications/Agent Island.app`. To install manually, drag the built app into the Applications folder. The app is ad-hoc signed; macOS may require you to approve opening it in Privacy & Security.

## Permissions and local data

Agent Island reads local conversation and usage records created by the supported tools. When you send a prompt, it resumes the selected chat through its installed command-line tool or a local service. It does not need a separate service account or API key.

Voice input requires Microphone and Speech Recognition permissions. macOS requests these permissions the first time you use the microphone. Speech recognition is handled by macOS and follows its privacy settings.

The panel is hidden from screen sharing and screenshots by default where the capture method respects macOS window-sharing settings. Use the menu-bar menu to change this behavior.

## Controls

- Click the panel to expand or collapse it.
- Use the menu-bar icon to switch views, show or hide the panel, or quit.
- Select a chat from the chat picker; choose the follow-latest option to return to automatic selection.
- Use the microphone button to dictate a prompt, then send it to the selected chat.

## Build details

The app is implemented in Swift using AppKit and SwiftUI. `build.sh` compiles the files in `Sources/`, packages the icon, and creates the macOS application bundle. No third-party package manager is required.

The repository includes source code, the app icon, and an optional status-line integration script. It does not include conversation data, usage records, or a prebuilt application bundle.
