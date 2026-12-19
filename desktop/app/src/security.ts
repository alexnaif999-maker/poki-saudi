/**
 * Security & privacy hardening utilities for Poki Setup:
 * - Strict QR SVG sanitization (prevents DOM XSS via dangerouslySetInnerHTML)
 * - External URL scheme & credential validation
 * - Remote Anisette HTTPS enforcement
 * - Real-time secret, Bearer token, API key, and passcode redaction in device logs
 */

const ALLOWED_SVG_TAGS = new Set(["svg", "g", "path", "rect", "circle", "polygon", "defs", "clippath"]);
const ALLOWED_SVG_ATTRS = new Set([
  "xmlns", "viewbox", "width", "height", "fill", "fill-rule", "clip-rule",
  "stroke", "stroke-width", "d", "x", "y", "rx", "ry", "cx", "cy", "r",
  "points", "transform", "shape-rendering", "opacity", "id", "clip-path",
]);

/**
 * Sanitizes an SVG string so only geometric QR shapes render, stripping any scripts,
 * event handlers (`on*`), `<foreignObject>`, external `<image>`/`<use>`, or `javascript:` URIs.
 */
export function sanitizeQrSvg(raw: string): string {
  if (!raw || typeof raw !== "string") return "";
  const trimmed = raw.trim();
  if (!trimmed.toLowerCase().includes("<svg")) return "";

  if (typeof DOMParser === "undefined") {
    // Node/headless test fallback: strip dangerous tags and event attributes strictly
    if (/<\s*(?:script|foreignobject|iframe|object|embed|image|use|a)\b/i.test(trimmed)) return "";
    if (/\bon[a-z]+\s*=|javascript:|data:text\/html/i.test(trimmed)) return "";
    return trimmed;
  }

  const parser = new DOMParser();
  const doc = parser.parseFromString(trimmed, "image/svg+xml");
  const root = doc.documentElement;
  if (!root || root.nodeName.toLowerCase() !== "svg" || doc.querySelector("parsererror")) {
    return "";
  }

  const cleanNode = (el: Element): boolean => {
    const tag = el.tagName.toLowerCase();
    if (!ALLOWED_SVG_TAGS.has(tag)) {
      el.remove();
      return false;
    }
    for (const attr of Array.from(el.attributes)) {
      const name = attr.name.toLowerCase();
      const val = attr.value.trim();
      if (!ALLOWED_SVG_ATTRS.has(name) || /^(?:javascript|data|vbscript):/i.test(val) || /url\(\s*['"]?(?:https?:|\/\/)/i.test(val)) {
        el.removeAttribute(attr.name);
      }
    }
    for (const child of Array.from(el.children)) {
      cleanNode(child);
    }
    return true;
  };

  if (!cleanNode(root)) return "";
  return new XMLSerializer().serializeToString(root);
}

const PINNED_MS_STORE_URL = "ms-windows-store://pdp/?productid=9NP83LWLPZ9K";

/**
 * Allows only clean `https://` URLs without embedded credentials (plus the pinned Microsoft Store driver link).
 */
export function isSafeExternalUrl(raw: string): boolean {
  if (!raw || typeof raw !== "string") return false;
  const trimmed = raw.trim();
  if (trimmed === PINNED_MS_STORE_URL) return true;
  try {
    const u = new URL(trimmed);
    if (u.protocol !== "https:") return false;
    if (u.username || u.password) return false;
    if (!u.hostname) return false;
    return true;
  } catch {
    return false;
  }
}

export async function openSafeUrl(raw: string): Promise<void> {
  if (!isSafeExternalUrl(raw)) {
    throw new Error("Blocked unsafe external link.");
  }
  try {
    const { openUrl } = await import("@tauri-apps/plugin-opener");
    await openUrl(raw);
  } catch {
    window.open(raw, "_blank", "noopener,noreferrer");
  }
}

/**
 * Validates an Anisette server address:
 * - Remote servers MUST use `https://` with no embedded credentials.
 * - `http://` is permitted ONLY for local loopback (`127.0.0.1`, `localhost`, `[::1]`).
 */
export function validateAnisetteUrl(raw: string): { ok: true; normalized: string } | { ok: false; error: string } {
  const trimmed = (raw ?? "").trim();
  if (!trimmed) {
    return { ok: false, error: "Enter a valid HTTPS Anisette server address." };
  }
  try {
    const u = new URL(trimmed);
    if (u.username || u.password) {
      return { ok: false, error: "Anisette server URL must not contain credentials." };
    }
    const isLoopback = ["127.0.0.1", "localhost", "[::1]"].includes(u.hostname.toLowerCase());
    if (u.protocol === "https:") {
      return { ok: true, normalized: u.toString().replace(/\/$/, "") };
    }
    if (u.protocol === "http:" && isLoopback) {
      return { ok: true, normalized: u.toString().replace(/\/$/, "") };
    }
    return { ok: false, error: "Remote Anisette servers must use HTTPS (https://)." };
  } catch {
    return { ok: false, error: "Enter a valid HTTPS Anisette server address." };
  }
}

/**
 * Scrubs sensitive tokens, API keys, JWTs, OAuth codes, and passcodes from live device logs.
 */
export function redactLogLine(line: string): string {
  if (!line) return line;
  return line
    .replace(/(Bearer\s+)[A-Za-z0-9._~+/=-]{12,}/gi, "$1[redacted]")
    .replace(/\bsk-ant-[A-Za-z0-9_-]{10,}\b/g, "[redacted-claude-token]")
    .replace(/\bsk-(?:proj-|or-v1-|live-)?[A-Za-z0-9_-]{16,}\b/g, "[redacted-key]")
    .replace(/\bAIza[0-9A-Za-z_-]{20,}\b/g, "[redacted-google-key]")
    .replace(/\bya29\.[0-9A-Za-z._-]{16,}\b/g, "[redacted-google-oauth]")
    .replace(/\b1\/\/[0-9A-Za-z._-]{16,}\b/g, "[redacted-refresh-token]")
    .replace(/\b(?:ghp|gho|ghu|ghs|github_pat)_[A-Za-z0-9_]{16,}\b/g, "[redacted-github-token]")
    .replace(/\beyJ[A-Za-z0-9_-]{10,}\.[A-Za-z0-9_-]{10,}\.[A-Za-z0-9_-]{10,}\b/g, "[redacted-jwt]")
    .replace(/((?:access_token|refresh_token|id_token|client_secret|api_key|passcode|password|code)\s*[=:]\s*"?)[^"&,\s\r\n]{6,}/gi, "$1[redacted]");
}
