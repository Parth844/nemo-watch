# Nemo

A standalone Apple Watch assistant (watchOS 26+), built with SwiftUI.

- **Ask:** voice questions answered by NVIDIA NIM models, with on-watch speech (WhisperKit) and tools (Health, Calendar, weather, places).
- **Meetings:** record, transcribe and get notes.
- **Browser:** a small web browser for the watch (also as the separate WristBrowser app).
- **Code:** ask for code by voice or keyboard and read it in a terminal-style view, with language choice, history, comment hiding and crown reading. Code can come from the cloud or from Ollama on your Mac, over Wi‑Fi or Bluetooth.
- **Widgets:** complications and controls (NemoWidgets).

## Build

1. Install [XcodeGen](https://github.com/yonaskolb/XcodeGen) and run `xcodegen generate`.
2. Create `MyApp/Secrets.swift` (it's not in git):
   ```swift
   nonisolated enum Secrets {
       static let nvidiaAPIKey = "" // or your NVIDIA API key
       static let macAddress = ""   // your Mac's IP for Code mode, e.g. "192.168.1.20"
       static let macName = ""      // or its Bonjour name, e.g. "My-Mac.local"
   }
   ```
3. Open `Untitled Project.xcodeproj`, choose the **MyApp** scheme and your watch, and run.

## Mac model (optional)

Code mode can use [Ollama](https://ollama.com) on your Mac (default model `qwen2.5-coder:7b`).

- **Wi‑Fi:** set `OLLAMA_HOST=0.0.0.0:11434` for Ollama, and put the Mac's address in Code → Your Mac.
- **Bluetooth:** run `MacBridge/build.sh` to install NemoBridge, a small helper that relays requests to Ollama and starts at login.
