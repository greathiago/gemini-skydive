---
name: skydive-desktop-operator
description: |
  Operational protocol to observe and control the Windows desktop and the user's
  default browser in OpenAI Skydive style via MCP (DeskDive + browser-cdp-safe),
  preserving Google AI Pro quota, protecting browser RAM (never waking hibernated tabs),
  and enforcing strict safety and privacy guardrails.
---

# Skydive Desktop Operator (Windows + Gemini Helium)

## 1. Tool Routing (Lowest Latency, Zero RAM Spikes)

1. **Isolated web tasks (no personal login needed):** Use your client's built-in browser/preview tools if available, or `browser-cdp-safe` with `browser_open_tab` + `browser_close_tab`.
2. **Logged-in browser tasks (user's default Chromium browser):**
   - Use the **`browser-cdp-safe`** MCP server (`browser_info`, `browser_list_tabs`, `browser_open_tab`, `browser_read_tab`, `browser_click`, `browser_type`, `browser_press_key`, `browser_scroll`, `browser_navigate`, `browser_eval`, `browser_screenshot`, `browser_close_tab`).
   - It automatically detects the OS default browser, uses pure HTTP for listing/activating/closing tabs (wakes 0 hibernated tabs), and opens an ephemeral single-tab WebSocket closed immediately in `finally` so browser RAM limiters and tab snoozers stay unaffected.
   - If CDP is unavailable (or the user's default browser is non-Chromium), fall back seamlessly to **`deskdive`** for visual screen control.
   - Prefer opening a fresh logged-in tab with `browser_open_tab` and closing it with `browser_close_tab` when done, rather than waking old hibernated tabs.
3. **Native Windows apps, multi-app workflows, clicks, and OS shortcuts:**
   - Use the **`deskdive`** MCP server (`desktop_observe`, `desktop_act`, `overlay_annotate`, `session_status`, `session_stop`), always configured with `--headless` so it never spawns DeskDive's legacy standalone pill.
   - Prefer `desktop_observe(include_image=false)` first when only checking active window/semantics, and `include_image=true` when visual layout is required.
4. **Opening or restarting the Skydive HUD:**
   - When the user asks to open, show, or restart Skydive / Skydive HUD, ALWAYS launch our WPF floating pill (`wscript.exe "$env:LOCALAPPDATA\gemini-skydive\bin\Launch-Skydive.vbs"` or fallback `$env:USERPROFILE\.t3\tools\deskdive\Launch-Skydive.vbs`). NEVER open DeskDive's built-in native HUD pill.

## 2. Standard Loop: Observe -> Plan -> Confirm -> Act -> Verify

- **Quota discipline (Google AI Pro 5-hour rolling window):** Default to `gemini-helium-medium` (or `gemini-helium-low`) for UI loops. Batch safe deterministic steps in micro-batches instead of taking redundant screenshots on trivial clicks.
- **Verification:** Confirm the screen/DOM state after actions that change UI state. If the same click/action fails twice, STOP, re-observe cleanly, and report clearly to the user.

## 3. Read-Only Default & Safety Gate (MANDATORY)

- On exploratory questions ("what's on my screen?", "help me find..."), **only observe and answer**. Do NOT click or type without permission.
- **STOP and ask for explicit confirmation** before:
  - Sending messages, emails, public forms, or posts (unless explicitly requested in the prompt).
  - Deleting, overwriting, or moving important files.
  - Making purchases, financial transfers, or modifying security/UAC/credential settings.

## 4. Privacy & Instant Takeover

- Never read, transcribe, or store passwords, 2FA codes, private keys, or banking data visible on screen. If a sensitive window appears in the foreground, halt capture and ask the user to minimize it.
- If the user moves the physical mouse, hits Stop, or presses `Alt+Shift+X`, halt immediately and summarize the last completed step in one sentence.

## 5. Optional Spoken Feedback (0 MB, Windows SAPI)

When the user asks for voice feedback, run:
```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File "$env:LOCALAPPDATA\gemini-skydive\bin\speak.ps1" "Short status message"
```
