#!/usr/bin/env node
/**
 * browser-cdp-safe-mcp.mjs (v1.2.0)
 * Zero-dependency MCP server (Node 22+ native fetch & WebSocket) for Chromium-based browsers via raw CDP.
 *
 * Design principles:
 *   - Browser-agnostic: automatically detects the user's Windows default browser from the Registry.
 *   - Zero tab waking: listing, activating, and closing tabs use pure HTTP (/json/*).
 *   - Ephemeral single-tab WebSockets: every page action connects ONLY to the target tab and closes
 *     immediately in `finally`, so browser tab snoozers and RAM limiters keep working normally.
 */

import { execFileSync } from "node:child_process";
import fs from "node:fs";
import os from "node:os";
import path from "node:path";
import readline from "node:readline";

const CDP_HOST = process.env.BROWSER_CDP_URL || process.env.CDP_URL || "http://127.0.0.1:9222";
const SERVER_INFO = { name: "browser-cdp-safe", version: "1.2.0" };

// ---------- Default Browser Auto-Detection (Windows Registry) ----------

function detectDefaultBrowser() {
  if (process.platform !== "win32") {
    return { name: "Unknown", progId: null, executable: null, chromiumLikely: true };
  }
  try {
    const progOut = execFileSync(
      "reg.exe",
      [
        "query",
        "HKCU\\Software\\Microsoft\\Windows\\Shell\\Associations\\UrlAssociations\\https\\UserChoice",
        "/v",
        "ProgId",
      ],
      { encoding: "utf8", timeout: 2000, stdio: ["ignore", "pipe", "ignore"] }
    );
    const progMatch = progOut.match(/ProgId\s+REG_SZ\s+(.+)/i);
    const progId = progMatch ? progMatch[1].trim() : null;
    if (!progId) {
      return { name: "Unknown", progId: null, executable: null, chromiumLikely: true };
    }

    let executable = null;
    try {
      const cmdOut = execFileSync(
        "reg.exe",
        ["query", `HKCR\\${progId}\\shell\\open\\command`, "/ve"],
        { encoding: "utf8", timeout: 2000, stdio: ["ignore", "pipe", "ignore"] }
      );
      const cmdMatch = cmdOut.match(/REG_SZ\s+(.+)/i);
      if (cmdMatch) {
        const raw = cmdMatch[1].trim();
        const quoted = raw.match(/^"([^"]+\.exe)"/i);
        const unquoted = raw.match(/^(\S+\.exe)/i);
        executable = quoted ? quoted[1] : unquoted ? unquoted[1] : null;
      }
    } catch {
      // ignore command lookup failure
    }

    const lower = `${progId} ${executable || ""}`.toLowerCase();
    const nonChromium = lower.includes("firefox") || lower.includes("librewolf") || lower.includes("waterfox");
    let name = progId;
    if (lower.includes("opera gx")) name = "Opera GX";
    else if (lower.includes("opera")) name = "Opera";
    else if (lower.includes("chrome")) name = "Google Chrome";
    else if (lower.includes("msedge") || lower.includes("edge")) name = "Microsoft Edge";
    else if (lower.includes("brave")) name = "Brave";
    else if (lower.includes("vivaldi")) name = "Vivaldi";
    else if (lower.includes("arc")) name = "Arc";
    else if (nonChromium) name = "Firefox-based";

    return { name, progId, executable, chromiumLikely: !nonChromium };
  } catch {
    return { name: "Unknown", progId: null, executable: null, chromiumLikely: true };
  }
}

const DEFAULT_BROWSER = detectDefaultBrowser();

// ---------- Pure HTTP CDP helpers (wakes 0 tabs) ----------

async function cdpHttp(endpoint, method = "GET") {
  let res;
  try {
    res = await fetch(`${CDP_HOST}${endpoint}`, { method });
  } catch (err) {
    const hint = DEFAULT_BROWSER.chromiumLikely
      ? `Detected default browser: ${DEFAULT_BROWSER.name}. Launch it with --remote-debugging-port=9222 (or run launch-browser-cdp.ps1 -CloseFirst), or use the deskdive MCP for visual control.`
      : `Detected default browser: ${DEFAULT_BROWSER.name} (non-Chromium, CDP unavailable). Use the deskdive MCP for visual control or launch a Chromium browser with --remote-debugging-port=9222.`;
    throw new Error(`Could not reach browser CDP at ${CDP_HOST} (${err.message}). ${hint}`);
  }
  if (!res.ok) {
    throw new Error(`CDP HTTP ${method} ${endpoint} failed: ${res.status} ${res.statusText}`);
  }
  const text = await res.text();
  try {
    return JSON.parse(text);
  } catch {
    return text;
  }
}

async function getPageTargets() {
  const list = await cdpHttp("/json/list");
  return list.filter((t) => t.type === "page");
}

async function resolveTabWs(tabId) {
  const pages = await getPageTargets();
  const tab = pages.find((p) => p.id === tabId);
  if (!tab) {
    throw new Error(`Tab not found: ${tabId}. Call browser_list_tabs first.`);
  }
  if (!tab.webSocketDebuggerUrl) {
    throw new Error(`Tab ${tabId} has no webSocketDebuggerUrl.`);
  }
  return tab;
}

// ---------- Ephemeral WebSocket RPC helpers ----------

async function withWsCdp(wsUrl, fn, timeoutMs = 15000) {
  const ws = new WebSocket(wsUrl);
  let nextId = 1;
  const pending = new Map();

  const openPromise = new Promise((resolve, reject) => {
    const timer = setTimeout(() => reject(new Error("CDP WebSocket connect timeout")), timeoutMs);
    ws.addEventListener("open", () => {
      clearTimeout(timer);
      resolve();
    });
    ws.addEventListener("error", (err) => {
      clearTimeout(timer);
      reject(new Error(`CDP WebSocket error: ${err.message || "connection failed"}`));
    });
  });

  ws.addEventListener("message", (event) => {
    let msg;
    try {
      msg = JSON.parse(typeof event.data === "string" ? event.data : event.data.toString());
    } catch {
      return;
    }
    if (msg.id && pending.has(msg.id)) {
      const { resolve, reject, timer } = pending.get(msg.id);
      pending.delete(msg.id);
      clearTimeout(timer);
      if (msg.error) {
        reject(new Error(`CDP ${msg.error.code}: ${msg.error.message}`));
      } else {
        resolve(msg.result);
      }
    }
  });

  const send = (method, params = {}) =>
    new Promise((resolve, reject) => {
      const id = nextId++;
      const timer = setTimeout(() => {
        pending.delete(id);
        reject(new Error(`CDP call timeout: ${method}`));
      }, timeoutMs);
      pending.set(id, { resolve, reject, timer });
      ws.send(JSON.stringify({ id, method, params }));
    });

  try {
    await openPromise;
    return await fn(send);
  } finally {
    for (const { reject, timer } of pending.values()) {
      clearTimeout(timer);
      reject(new Error("CDP WebSocket closed"));
    }
    pending.clear();
    try {
      ws.close();
    } catch {
      // ignore
    }
  }
}

async function withBrowserCdp(fn, timeoutMs = 10000) {
  const ver = await cdpHttp("/json/version");
  if (!ver?.webSocketDebuggerUrl) {
    throw new Error("Browser webSocketDebuggerUrl not found at /json/version.");
  }
  return await withWsCdp(ver.webSocketDebuggerUrl, fn, timeoutMs);
}

async function withSingleTabCdp(tabId, fn, timeoutMs = 15000) {
  const tab = await resolveTabWs(tabId);
  return await withWsCdp(tab.webSocketDebuggerUrl, (send) => fn(send, tab), timeoutMs);
}

async function evalInTab(send, expression) {
  const res = await send("Runtime.evaluate", {
    expression,
    returnByValue: true,
    awaitPromise: true,
  });
  if (res.exceptionDetails) {
    const desc =
      res.exceptionDetails.exception?.description ||
      res.exceptionDetails.text ||
      "Evaluation exception";
    throw new Error(desc);
  }
  return res.result?.value;
}

const KEY_MAP = {
  Enter: { key: "Enter", code: "Enter", keyCode: 13, text: "\r" },
  Escape: { key: "Escape", code: "Escape", keyCode: 27 },
  Tab: { key: "Tab", code: "Tab", keyCode: 9 },
  Backspace: { key: "Backspace", code: "Backspace", keyCode: 8 },
  Delete: { key: "Delete", code: "Delete", keyCode: 46 },
  ArrowUp: { key: "ArrowUp", code: "ArrowUp", keyCode: 38 },
  ArrowDown: { key: "ArrowDown", code: "ArrowDown", keyCode: 40 },
  ArrowLeft: { key: "ArrowLeft", code: "ArrowLeft", keyCode: 37 },
  ArrowRight: { key: "ArrowRight", code: "ArrowRight", keyCode: 39 },
  Space: { key: " ", code: "Space", keyCode: 32, text: " " },
  PageDown: { key: "PageDown", code: "PageDown", keyCode: 34 },
  PageUp: { key: "PageUp", code: "PageUp", keyCode: 33 },
  Home: { key: "Home", code: "Home", keyCode: 36 },
  End: { key: "End", code: "End", keyCode: 35 },
};

// ---------- MCP Tool Definitions ----------

const TOOLS = [
  {
    name: "browser_info",
    description:
      "Return the detected OS default browser and live CDP connection status without waking any tabs.",
    inputSchema: { type: "object", properties: {} },
  },
  {
    name: "browser_list_tabs",
    description:
      "List open browser page tabs via pure HTTP (/json/list). Wakes ZERO hibernated tabs.",
    inputSchema: {
      type: "object",
      properties: {
        filter: {
          type: "string",
          description: "Optional case-insensitive substring filter matched against title or URL.",
        },
        limit: {
          type: "integer",
          description: "Max tabs to return (default 30, max 100).",
          default: 30,
        },
      },
    },
  },
  {
    name: "browser_open_tab",
    description:
      "Open a new tab in the logged-in browser profile using Target.createTarget (NO setAutoAttach). Inherits sessions and wakes ZERO other tabs.",
    inputSchema: {
      type: "object",
      properties: {
        url: { type: "string", description: "URL to open (e.g. https://example.com)." },
      },
      required: ["url"],
    },
  },
  {
    name: "browser_activate_tab",
    description: "Bring a specific browser tab to focus via pure HTTP.",
    inputSchema: {
      type: "object",
      properties: { tabId: { type: "string" } },
      required: ["tabId"],
    },
  },
  {
    name: "browser_close_tab",
    description: "Close a specific browser tab via pure HTTP.",
    inputSchema: {
      type: "object",
      properties: { tabId: { type: "string" } },
      required: ["tabId"],
    },
  },
  {
    name: "browser_read_tab",
    description:
      "Connect ephemerally to ONE tab, read its title, URL, visible text, and interactive elements, then disconnect immediately.",
    inputSchema: {
      type: "object",
      properties: {
        tabId: { type: "string" },
        selector: {
          type: "string",
          description: "Optional CSS selector to scope text extraction.",
        },
        maxChars: {
          type: "integer",
          description: "Max text characters to return (default 8000).",
          default: 8000,
        },
      },
      required: ["tabId"],
    },
  },
  {
    name: "browser_navigate",
    description: "Navigate ONE specific tab to a URL and disconnect immediately.",
    inputSchema: {
      type: "object",
      properties: {
        tabId: { type: "string" },
        url: { type: "string" },
      },
      required: ["tabId", "url"],
    },
  },
  {
    name: "browser_click",
    description:
      "Click an element in ONE tab by CSS selector OR visible text/aria-label, then disconnect immediately.",
    inputSchema: {
      type: "object",
      properties: {
        tabId: { type: "string" },
        selector: { type: "string", description: "CSS selector to click." },
        text: {
          type: "string",
          description: "Case-insensitive visible text or aria-label to match if selector is omitted.",
        },
      },
      required: ["tabId"],
    },
  },
  {
    name: "browser_type",
    description:
      "Type text into an input/textarea/contenteditable matching CSS selector in ONE tab and disconnect immediately.",
    inputSchema: {
      type: "object",
      properties: {
        tabId: { type: "string" },
        selector: { type: "string" },
        text: { type: "string" },
        clear: { type: "boolean", default: true },
        pressEnter: { type: "boolean", default: false },
      },
      required: ["tabId", "selector", "text"],
    },
  },
  {
    name: "browser_press_key",
    description:
      "Send a real CDP keyboard press (Enter, Escape, Tab, ArrowDown, etc., with optional modifiers) to ONE tab and disconnect immediately.",
    inputSchema: {
      type: "object",
      properties: {
        tabId: { type: "string" },
        key: { type: "string", description: "Key name (e.g. Enter, Escape, Tab, ArrowDown, a)." },
        modifiers: {
          type: "array",
          items: { type: "string", enum: ["Alt", "Control", "Meta", "Shift"] },
          description: "Optional modifier keys.",
        },
      },
      required: ["tabId", "key"],
    },
  },
  {
    name: "browser_scroll",
    description:
      "Scroll ONE tab (or a scrollable container matching selector) by deltaY/deltaX pixels and disconnect immediately.",
    inputSchema: {
      type: "object",
      properties: {
        tabId: { type: "string" },
        deltaY: { type: "integer", description: "Vertical scroll pixels (positive = down).", default: 600 },
        deltaX: { type: "integer", description: "Horizontal scroll pixels.", default: 0 },
        selector: { type: "string", description: "Optional CSS selector of a scrollable container." },
      },
      required: ["tabId"],
    },
  },
  {
    name: "browser_eval",
    description:
      "Evaluate a JavaScript expression in ONE tab (supports async/await) and disconnect immediately.",
    inputSchema: {
      type: "object",
      properties: {
        tabId: { type: "string" },
        expression: { type: "string" },
      },
      required: ["tabId", "expression"],
    },
  },
  {
    name: "browser_screenshot",
    description:
      "Capture a PNG screenshot of ONE tab, save it to disk, and disconnect immediately.",
    inputSchema: {
      type: "object",
      properties: {
        tabId: { type: "string" },
        savePath: {
          type: "string",
          description: "Optional output PNG path (defaults to temp folder).",
        },
      },
      required: ["tabId"],
    },
  },
];

// ---------- Tool Handlers ----------

async function handleToolCall(name, args = {}) {
  switch (name) {
    case "browser_info": {
      let cdpConnected = false;
      let cdpBrowser = null;
      try {
        const ver = await cdpHttp("/json/version");
        cdpConnected = true;
        cdpBrowser = ver?.Browser || null;
      } catch {
        cdpConnected = false;
      }
      return {
        content: [
          {
            type: "text",
            text: JSON.stringify(
              {
                cdpEndpoint: CDP_HOST,
                cdpConnected,
                cdpBrowser,
                detectedDefaultBrowser: DEFAULT_BROWSER,
              },
              null,
              2
            ),
          },
        ],
      };
    }

    case "browser_list_tabs": {
      const pages = await getPageTargets();
      const filter = (args.filter || "").trim().toLowerCase();
      const limit = Math.min(Math.max(Number(args.limit) || 30, 1), 100);
      const filtered = filter
        ? pages.filter(
            (p) =>
              (p.title || "").toLowerCase().includes(filter) ||
              (p.url || "").toLowerCase().includes(filter)
          )
        : pages;
      const sliced = filtered.slice(0, limit).map((p) => ({
        id: p.id,
        title: p.title,
        url: p.url,
      }));
      return {
        content: [
          {
            type: "text",
            text: JSON.stringify(
              {
                totalPages: pages.length,
                matched: filtered.length,
                returned: sliced.length,
                tabs: sliced,
              },
              null,
              2
            ),
          },
        ],
      };
    }

    case "browser_open_tab": {
      const created = await withBrowserCdp((send) =>
        send("Target.createTarget", { url: args.url })
      );
      return {
        content: [
          {
            type: "text",
            text: JSON.stringify({ id: created.targetId, url: args.url }, null, 2),
          },
        ],
      };
    }

    case "browser_activate_tab": {
      const res = await cdpHttp(`/json/activate/${args.tabId}`, "GET");
      return { content: [{ type: "text", text: String(res) }] };
    }

    case "browser_close_tab": {
      const res = await cdpHttp(`/json/close/${args.tabId}`, "GET");
      return { content: [{ type: "text", text: String(res) }] };
    }

    case "browser_read_tab": {
      const maxChars = Math.min(Math.max(Number(args.maxChars) || 8000, 200), 50000);
      const selectorJson = JSON.stringify(args.selector || null);
      const data = await withSingleTabCdp(args.tabId, async (send) => {
        return await evalInTab(
          send,
          `(() => {
            const root = ${selectorJson} ? document.querySelector(${selectorJson}) : document.body;
            const text = (root ? root.innerText : "").slice(0, ${maxChars});
            const interactives = Array.from(
              (root || document).querySelectorAll('a[href], button, input, textarea, select, [role="button"], [contenteditable="true"]')
            ).slice(0, 60).map((el, idx) => {
              const id = el.id ? '#' + CSS.escape(el.id) : '';
              const name = el.getAttribute('name') ? '[name="' + el.getAttribute('name') + '"]' : '';
              const aria = el.getAttribute('aria-label') || '';
              const label = (el.innerText || el.value || el.placeholder || aria || '').trim().slice(0, 80);
              return {
                index: idx,
                tag: el.tagName.toLowerCase(),
                type: el.getAttribute('type') || undefined,
                selectorHint: id || (aria ? '[aria-label="' + aria.replace(/"/g, '\\"') + '"]' : (el.tagName.toLowerCase() + name)),
                label,
                href: el.tagName === 'A' ? el.href : undefined
              };
            }).filter(x => x.label || x.href || x.tag === 'input' || x.tag === 'textarea');
            return { title: document.title, url: location.href, text, interactives };
          })()`
        );
      });
      return { content: [{ type: "text", text: JSON.stringify(data, null, 2) }] };
    }

    case "browser_navigate": {
      const result = await withSingleTabCdp(args.tabId, async (send) => {
        await send("Page.enable");
        const nav = await send("Page.navigate", { url: args.url });
        await new Promise((r) => setTimeout(r, 800));
        return nav;
      });
      return { content: [{ type: "text", text: JSON.stringify(result, null, 2) }] };
    }

    case "browser_click": {
      if (!args.selector && !args.text) {
        throw new Error("Provide either `selector` or `text` to browser_click.");
      }
      const sel = JSON.stringify(args.selector || null);
      const txt = JSON.stringify((args.text || "").trim().toLowerCase());
      const result = await withSingleTabCdp(args.tabId, async (send) => {
        return await evalInTab(
          send,
          `(() => {
            let el = ${sel} ? document.querySelector(${sel}) : null;
            if (!el && ${txt}) {
              const needle = ${txt};
              const candidates = Array.from(document.querySelectorAll('button, a, [role="button"], input[type="submit"], input[type="button"], [tabindex]'));
              el = candidates.find(c => {
                const rect = c.getBoundingClientRect();
                if (rect.width === 0 || rect.height === 0) return false;
                const label = (c.innerText || c.value || c.getAttribute('aria-label') || '').trim().toLowerCase();
                return label === needle || label.includes(needle);
              });
            }
            if (!el) throw new Error('Element not found for selector=' + ${sel} + ' text=' + ${txt});
            el.scrollIntoView({ block: 'center', inline: 'center' });
            el.click();
            return { clicked: true, tag: el.tagName.toLowerCase(), text: (el.innerText || el.getAttribute('aria-label') || '').trim().slice(0, 80) };
          })()`
        );
      });
      return { content: [{ type: "text", text: JSON.stringify(result, null, 2) }] };
    }

    case "browser_type": {
      const sel = JSON.stringify(args.selector);
      const txt = JSON.stringify(args.text);
      const clear = args.clear !== false;
      const pressEnter = args.pressEnter === true;
      const result = await withSingleTabCdp(args.tabId, async (send) => {
        const res = await evalInTab(
          send,
          `(() => {
            const el = document.querySelector(${sel});
            if (!el) throw new Error('Element not found for selector: ' + ${sel});
            el.scrollIntoView({ block: 'center', inline: 'center' });
            el.focus();
            if (el.isContentEditable) {
              if (${clear}) el.textContent = '';
              el.textContent += ${txt};
            } else {
              const proto = el.tagName === 'TEXTAREA' ? HTMLTextAreaElement.prototype : HTMLInputElement.prototype;
              const setter = Object.getOwnPropertyDescriptor(proto, 'value')?.set;
              const nextVal = ${clear} ? ${txt} : (el.value || '') + ${txt};
              if (setter) setter.call(el, nextVal); else el.value = nextVal;
            }
            el.dispatchEvent(new Event('input', { bubbles: true }));
            el.dispatchEvent(new Event('change', { bubbles: true }));
            return { typed: true, selector: ${sel} };
          })()`
        );
        if (pressEnter) {
          await send("Input.dispatchKeyEvent", {
            type: "rawKeyDown",
            key: "Enter",
            code: "Enter",
            windowsVirtualKeyCode: 13,
            nativeVirtualKeyCode: 13,
          });
          await send("Input.dispatchKeyEvent", { type: "char", text: "\r" });
          await send("Input.dispatchKeyEvent", {
            type: "keyUp",
            key: "Enter",
            code: "Enter",
            windowsVirtualKeyCode: 13,
            nativeVirtualKeyCode: 13,
          });
        }
        return res;
      });
      return { content: [{ type: "text", text: JSON.stringify(result, null, 2) }] };
    }

    case "browser_press_key": {
      const modList = Array.isArray(args.modifiers) ? args.modifiers : [];
      let modifiers = 0;
      if (modList.includes("Alt")) modifiers |= 1;
      if (modList.includes("Control")) modifiers |= 2;
      if (modList.includes("Meta")) modifiers |= 4;
      if (modList.includes("Shift")) modifiers |= 8;

      const mapped = KEY_MAP[args.key] || {
        key: args.key,
        code: args.key.length === 1 ? `Key${args.key.toUpperCase()}` : args.key,
        keyCode: args.key.length === 1 ? args.key.toUpperCase().charCodeAt(0) : 0,
        text: args.key.length === 1 ? args.key : undefined,
      };

      await withSingleTabCdp(args.tabId, async (send) => {
        await send("Input.dispatchKeyEvent", {
          type: "rawKeyDown",
          modifiers,
          key: mapped.key,
          code: mapped.code,
          windowsVirtualKeyCode: mapped.keyCode,
          nativeVirtualKeyCode: mapped.keyCode,
        });
        if (mapped.text && !(modifiers & 2) && !(modifiers & 1) && !(modifiers & 4)) {
          await send("Input.dispatchKeyEvent", { type: "char", modifiers, text: mapped.text });
        }
        await send("Input.dispatchKeyEvent", {
          type: "keyUp",
          modifiers,
          key: mapped.key,
          code: mapped.code,
          windowsVirtualKeyCode: mapped.keyCode,
          nativeVirtualKeyCode: mapped.keyCode,
        });
      });
      return {
        content: [{ type: "text", text: JSON.stringify({ pressed: args.key, modifiers: modList }) }],
      };
    }

    case "browser_scroll": {
      const dx = Number(args.deltaX) || 0;
      const dy = args.deltaY === undefined ? 600 : Number(args.deltaY);
      const sel = JSON.stringify(args.selector || null);
      const result = await withSingleTabCdp(args.tabId, async (send) => {
        return await evalInTab(
          send,
          `(() => {
            const target = ${sel} ? document.querySelector(${sel}) : null;
            if (${sel} && !target) throw new Error('Scroll container not found: ' + ${sel});
            if (target) {
              target.scrollBy({ left: ${dx}, top: ${dy}, behavior: 'instant' });
              return { scrolled: 'element', scrollTop: target.scrollTop, scrollLeft: target.scrollLeft };
            }
            window.scrollBy({ left: ${dx}, top: ${dy}, behavior: 'instant' });
            return { scrolled: 'window', scrollY: window.scrollY, scrollX: window.scrollX };
          })()`
        );
      });
      return { content: [{ type: "text", text: JSON.stringify(result, null, 2) }] };
    }

    case "browser_eval": {
      const value = await withSingleTabCdp(args.tabId, async (send) => {
        return await evalInTab(send, args.expression);
      });
      return {
        content: [
          {
            type: "text",
            text: typeof value === "string" ? value : JSON.stringify(value, null, 2) ?? "undefined",
          },
        ],
      };
    }

    case "browser_screenshot": {
      const outPath =
        args.savePath || path.join(os.tmpdir(), `browser-tab-${args.tabId.slice(0, 8)}.png`);
      const b64 = await withSingleTabCdp(args.tabId, async (send) => {
        const res = await send("Page.captureScreenshot", { format: "png" });
        return res.data;
      });
      fs.writeFileSync(outPath, Buffer.from(b64, "base64"));
      return {
        content: [
          { type: "text", text: `Screenshot saved to ${outPath}` },
          { type: "image", data: b64, mimeType: "image/png" },
        ],
      };
    }

    default:
      throw new Error(`Unknown tool: ${name}`);
  }
}

// ---------- Minimal Stdio JSON-RPC 2.0 MCP Loop ----------

function writeMsg(obj) {
  process.stdout.write(JSON.stringify(obj) + "\n");
}

const rl = readline.createInterface({ input: process.stdin, crlfDelay: Infinity });

rl.on("line", async (line) => {
  const trimmed = line.trim();
  if (!trimmed) return;
  let req;
  try {
    req = JSON.parse(trimmed);
  } catch {
    return;
  }

  const { id, method, params } = req;
  if (id === undefined || id === null) {
    return;
  }

  try {
    if (method === "initialize") {
      writeMsg({
        jsonrpc: "2.0",
        id,
        result: {
          protocolVersion: params?.protocolVersion || "2024-11-05",
          capabilities: { tools: {} },
          serverInfo: SERVER_INFO,
        },
      });
    } else if (method === "ping") {
      writeMsg({ jsonrpc: "2.0", id, result: {} });
    } else if (method === "tools/list") {
      writeMsg({ jsonrpc: "2.0", id, result: { tools: TOOLS } });
    } else if (method === "tools/call") {
      const result = await handleToolCall(params?.name, params?.arguments || {});
      writeMsg({ jsonrpc: "2.0", id, result });
    } else {
      writeMsg({
        jsonrpc: "2.0",
        id,
        error: { code: -32601, message: `Method not found: ${method}` },
      });
    }
  } catch (err) {
    if (method === "tools/call") {
      writeMsg({
        jsonrpc: "2.0",
        id,
        result: {
          isError: true,
          content: [{ type: "text", text: `Error: ${err.message}` }],
        },
      });
    } else {
      writeMsg({
        jsonrpc: "2.0",
        id,
        error: { code: -32000, message: err.message },
      });
    }
  }
});
