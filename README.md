# Global Memory Assistant

Standalone macOS prototype for a screenshot-only global memory assistant.

## Build

```bash
cd "/Users/enther/Documents/New project/global-memory-assistant"
bash scripts/build-app.sh
open "dist/Global Memory Assistant Latest.app"
```

No Bridge, Cueboard backend, VM, login, or third-party Swift packages are required.

Each build increments the app version (`0.0.N`) while keeping the app name and
bundle identifier stable, then launches the freshly built app once so macOS can
reuse the same Privacy & Security permission entry across rebuilds.

## Hotkey

- `Fn + Control` short press: captures display screenshots, independent window screenshots, and 15 live frames at 5 FPS.
- `Fn + Control` hold for more than 1 second: captures frames at 5 FPS until release and records a microphone clip if permission is granted.

## AI Key

OpenAI API key is stored in the macOS Keychain. If `OPENAI_API_KEY` is present when launching from Terminal, the app can import it from the Settings sheet.

The AI enrichment flow sends the full-screen screenshot plus representative live
frames to the OpenAI Responses API as base64 data URLs, then renders the result
as a Markdown memory summary.
