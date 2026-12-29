# Gemini Skydive

> **"Google was taking way too long, so I built my own."**

A lightweight, ephemeral, open-source alternative to **OpenAI Skydive** for **Windows**, powered by the **Google AI Pro** subscription you already pay for (**Gemini Helium / Neon** via Antigravity CLI). No extra API billing, no $200/mo locked-in tier, no 500 MB Electron wrapper, and no bloated runtimes.

---

## Why I built this

OpenAI shipped Skydive locked inside their own app and high-tier plans. Google already has insanely fast vision/agent models (**Gemini Helium**), yet Windows users on **Google AI Pro** were still waiting around for a real desktop-control experience.

If nobody ships what you need at a price that makes sense, you stop waiting and build it yourself.

The entire stack weighs **~20 MB on disk** and puts a native **Skydive-style floating pill** at the top of your Windows desktop with live streaming status, full screen and app control, browser automation, voice input/output, global hotkeys, and an instant kill switch.

---

## What's inside

| Component | Role | Disk Footprint |
| :--- | :--- | :--- |
| **`bin/skydive-hud.ps1`** | Native Windows WPF floating pill (zero Electron). Live step streaming (`stream-json`), elapsed timer, expandable response drawer, multi-turn conversation memory, command history (`Up`/`Down`), 1-click model switcher (`Fast` / `Helium` / `Neon` / `Neon+`), voice dictation button (`Win+H`), optional TTS toggle, system tray icon, and global hotkeys. | ~20 KB |
| **`DeskDive`** *(downloaded on install)* | Native Rust Win32 desktop engine: sub-6 ms screen capture, mouse/keyboard/shortcuts, click-through visual overlays (`overlay_annotate`), and local confirmation prompts for destructive actions. | ~19.5 MB |
| **`mcp/browser-cdp-safe`** | Zero-dependency Node 22+ raw-CDP MCP server. Auto-detects your Windows default browser, never wakes hibernated tabs, and closes every tab WebSocket immediately so browser RAM limiters keep working normally. | ~16 KB |
| **`bin/speak.ps1`** | Optional spoken replies using built-in Windows SAPI (`System.Speech`). | 0 MB |
| **`skills/skydive-desktop-operator`** | Agent protocol that preserves your 5-hour Google AI Pro quota, routes web vs. desktop actions cleanly, and enforces confirmation gates before risky actions. | ~4 KB |

---

## Architecture

```mermaid
flowchart LR
    U["You (Text / Win+H / Alt+Shift+Space)"] --> HUD["Gemini Skydive HUD (Native WPF)"]
    HUD -- "agy --no-server --output-format stream-json" --> AGY["Gemini Helium / Neon (Google AI Pro)"]
    AGY -- "MCP stdio" --> DD["DeskDive (Rust Win32: Screen, Mouse, Overlays)"]
    AGY -- "MCP stdio" --> CDP["browser-cdp-safe (Node 22: Zero-Wake Default Browser CDP)"]
    DD --> WIN["Windows + Native Apps"]
    CDP --> BRW["Your Default Browser (Logged-In Sessions)"]
    HUD -. "Optional 0 MB TTS" .-> SAPI["Windows SAPI"]
```

---

## Prerequisites

- **Windows 10 / 11**
- **Node.js 22+** (uses native `fetch` and `WebSocket`, zero `npm install` needed)
- **Antigravity CLI (`agy`)** signed in with your **Google AI Pro** account (run `agy` once in a terminal to complete sign-in)

---

## 1-Command Install

```powershell
git clone https://github.com/greathiago/gemini-skydive.git
cd gemini-skydive
powershell -ExecutionPolicy Bypass -File .\install.ps1 -LaunchNow
```

What `install.ps1` does:
1. Copies the HUD scripts and `browser-cdp-safe` into `%LOCALAPPDATA%\gemini-skydive`.
2. Downloads the latest Windows x64 release of [`lymvista/DeskDive`](https://github.com/lymvista/DeskDive) (~8 MB zip) and deletes the archive immediately after extracting.
3. Registers `deskdive` and `browser-cdp-safe` in `%USERPROFILE%\.gemini\config\mcp_config.json` (preserving any existing MCP servers).
4. Installs the `skydive-desktop-operator` skill.
5. Creates **Gemini Skydive** shortcuts on your Desktop and Start Menu (launches silently with no flashing terminal window).

---

## Daily Usage

### HUD Hotkeys & Controls

| Shortcut / Control | Action |
| :--- | :--- |
| **`Alt + Shift + Space`** | Summon and focus the pill from any app (even when minimized to tray) |
| **`Alt + Shift + X`** | **Emergency stop**: kills the entire agent process tree immediately and halts DeskDive |
| **`Enter`** | Send prompt (sending while busy replaces/redirects the active run) |
| **`Up` / `Down`** | Cycle through recent prompt history |
| **`Esc`** | Clear input or collapse the response drawer |
| **Model pill button** | Switch between `Fast` (`gemini-helium-low`), `Helium` (`gemini-helium-medium`), `Neon` (`gemini-4-neon-medium`), and `Neon+` (`gemini-4-neon-high`) |
| **`↺` (New Chat)** | Reset multi-turn conversation context |
| **`🎤` (Mic)** | Focus input and trigger native Windows Voice Typing (`Win + H`) |
| **`🔊` / `🔇` (TTS)** | Toggle spoken replies via Windows SAPI (0 MB) |
| **Status text / `▾`** | Expand full reply, execution duration, Copy button, and Log viewer |

### Optional: Connecting Your Default Browser (`browser-cdp-safe`)

Standard Puppeteer-based MCP servers attach to every open tab at once, waking hundreds of hibernated tabs and spiking RAM. `browser-cdp-safe` automatically detects your Windows default browser from the Registry, lists/activates/closes tabs over pure HTTP (0 tabs woken), and opens an ephemeral WebSocket to only the single tab being used.

To launch your default Chromium browser with localhost-only CDP enabled on port `9222`:

```powershell
powershell -ExecutionPolicy Bypass -File "$env:LOCALAPPDATA\gemini-skydive\bin\launch-browser-cdp.ps1" -CloseFirst
```

*(Also available directly from the right-click menu on the Gemini Skydive system tray icon. If your default browser is non-Chromium, DeskDive still controls it visually on screen.)*

---

## Standalone `browser-cdp-safe` MCP Config

If you only want the zero-wake browser MCP inside another client (Antigravity, T3 Code, Claude Code, Cursor):

```json
{
  "mcpServers": {
    "browser-cdp-safe": {
      "command": "node",
      "args": ["C:/path/to/mcp/browser-cdp-safe/browser-cdp-safe-mcp.mjs"],
      "env": {
        "BROWSER_CDP_URL": "http://127.0.0.1:9222"
      }
    }
  }
}
```

Tools exposed (13): `browser_info`, `browser_list_tabs`, `browser_open_tab`, `browser_activate_tab`, `browser_close_tab`, `browser_read_tab`, `browser_navigate`, `browser_click` (CSS selector or visible text), `browser_type`, `browser_press_key`, `browser_scroll`, `browser_eval`, and `browser_screenshot`.

---

## Clean Uninstall

Want your 20 MB back? One command removes everything cleanly:

```powershell
powershell -ExecutionPolicy Bypass -File .\uninstall.ps1
```

---

## Credits & License

- Desktop automation engine: [`lymvista/DeskDive`](https://github.com/lymvista/DeskDive) (native Rust Win32 MCP).
- Everything in this repo (HUD, `browser-cdp-safe`, installer, scripts, and skill): **MIT License**. Use it, fork it, break it, ship it.
