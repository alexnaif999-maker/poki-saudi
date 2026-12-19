import assert from "node:assert/strict";
import { readFile } from "node:fs/promises";
import test from "node:test";
import { certificateWarning } from "../src/certificate.ts";
import { progressLine, setLang, t } from "../src/i18n.ts";
import { isSafeExternalUrl, redactLogLine, sanitizeQrSvg, validateAnisetteUrl } from "../src/security.ts";

test("sanitizeQrSvg blocks script/XSS vectors while preserving valid QR geometry", () => {
  const clean = `<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 10 10"><rect width="10" height="10" fill="#fff"/><path d="M1 1h2v2H1z" fill="#000"/></svg>`;
  assert.equal(sanitizeQrSvg(clean), clean);
  assert.equal(sanitizeQrSvg(`<svg><script>alert(1)</script></svg>`), "");
  assert.equal(sanitizeQrSvg(`<svg onload="alert(1)"><rect width="1" height="1"/></svg>`), "");
  assert.equal(sanitizeQrSvg(`<svg><foreignObject><iframe></iframe></foreignObject></svg>`), "");
  assert.equal(sanitizeQrSvg(`<svg><a href="javascript:alert(1)"><rect width="1" height="1"/></a></svg>`), "");
});

test("validateAnisetteUrl enforces HTTPS for remote servers and blocks embedded credentials", () => {
  assert.deepEqual(validateAnisetteUrl("https://ani.sidestore.io/"), {
    ok: true,
    normalized: "https://ani.sidestore.io",
  });
  assert.deepEqual(validateAnisetteUrl("http://127.0.0.1:6969"), {
    ok: true,
    normalized: "http://127.0.0.1:6969",
  });
  assert.equal(validateAnisetteUrl("http://ani.sidestore.io").ok, false);
  assert.equal(validateAnisetteUrl("https://user:secret@ani.sidestore.io").ok, false);
  assert.equal(validateAnisetteUrl("javascript:alert(1)").ok, false);
});

test("isSafeExternalUrl allows clean HTTPS and pinned Microsoft Store driver URI only", () => {
  assert.equal(isSafeExternalUrl("https://gemini.google.com"), true);
  assert.equal(isSafeExternalUrl("https://chatgpt.com"), true);
  assert.equal(isSafeExternalUrl("https://claude.ai"), true);
  assert.equal(isSafeExternalUrl("ms-windows-store://pdp/?productid=9NP83LWLPZ9K"), true);
  assert.equal(isSafeExternalUrl("http://gemini.google.com"), false);
  assert.equal(isSafeExternalUrl("file:///etc/passwd"), false);
  assert.equal(isSafeExternalUrl("https://token@evil.example.com"), false);
});

test("redactLogLine scrubs Gemini, ChatGPT, Claude, GitHub, JWT, and Bearer secrets", () => {
  const sample = [
    "Authorization: Bearer ya29.a0AfB_byC1234567890abcdefGHIJKL",
    "claude=sk-ant-oat01-secretClaudeToken123456789",
    "openai=sk-proj-superSecretOpenAIToken1234567890",
    "gkey=AIzaSyD1234567890abcdefghijklmnopqrstuv",
    "gh=github_pat_11ABCDEFG0123456789abcdef",
    "refresh_token=1//0g SecretRefresh_1234567890abcdef".replace(" ", ""),
  ].join(" | ");
  const scrubbed = redactLogLine(sample);
  assert.doesNotMatch(scrubbed, /ya29\.a0AfB/);
  assert.doesNotMatch(scrubbed, /sk-ant-oat01/);
  assert.doesNotMatch(scrubbed, /sk-proj-superSecret/);
  assert.doesNotMatch(scrubbed, /AIzaSyD12345/);
  assert.doesNotMatch(scrubbed, /github_pat_11ABCDEFG/);
  assert.doesNotMatch(scrubbed, /1\/\/0gSecretRefresh/);
});

test("Saudi Colloquial Arabic (ar-SA) switches document to RTL and localizes AI Accounts & Rust progress", async () => {
  const docStub = { documentElement: { dataset: {} as Record<string, string>, lang: "", dir: "" } };
  Object.defineProperty(globalThis, "document", { configurable: true, value: docStub });

  setLang("ar-SA");
  assert.equal(docStub.documentElement.dir, "rtl");
  assert.equal(docStub.documentElement.lang, "ar-SA");
  assert.equal(t("AI Accounts"), "حسابات الذكاء الاصطناعي");
  assert.equal(t("No API"), "بدون API");

  const warning = certificateWarning(
    { name: "My Mac", serial: "7A11", machine: "Jeddah MacBook", days_left: 5 },
    t,
  );
  assert.match(warning, /حساب Apple حقك وصل للحد الأقصى/);
  assert.match(warning, /Jeddah MacBook/);
  assert.match(warning, /5 أيام/);

  for (const file of ["setup.rs", "device/pairing.rs", "device/devmode.rs", "device/ddi.rs", "device/install.rs"]) {
    const source = await readFile(new URL(`../../core/src/${file}`, import.meta.url), "utf8");
    const production = source.split("#[cfg(all(test,")[0];
    for (const [, title] of production.matchAll(/reporter\.step\("[^"]+", "([^"]+)"\)/g)) {
      assert.notEqual(progressLine(title), title, `Missing ar-SA step localization in ${file}: ${title}`);
    }
  }

  setLang("en");
  assert.equal(docStub.documentElement.dir, "rtl");
  assert.equal(docStub.documentElement.lang, "ar-SA");
});
