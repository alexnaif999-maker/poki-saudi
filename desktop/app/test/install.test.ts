import assert from "node:assert/strict";
import { readFile } from "node:fs/promises";
import { fileURLToPath } from "node:url";
import { after, before, test } from "node:test";
import { createServer } from "vite";

let server, api, i18n;
const globals = {
  localStorage: { getItem: () => "ar-SA", setItem: () => {} },
  document: { documentElement: { dataset: {}, lang: "ar-SA", dir: "rtl" } },
  window: {},
};
const saved = Object.getOwnPropertyDescriptors(globalThis);

before(async () => {
  for (const [key, value] of Object.entries(globals)) {
    Object.defineProperty(globalThis, key, { configurable: true, value });
  }
  server = await createServer({
    configFile: false,
    root: fileURLToPath(new URL("..", import.meta.url)),
    server: { middlewareMode: true, ws: false, watch: null },
    optimizeDeps: { noDiscovery: true },
  });
  api = await server.ssrLoadModule("/src/api.ts");
  i18n = await server.ssrLoadModule("/src/i18n.ts");
});

after(async () => {
  await server?.close();
  for (const key of Object.keys(globals)) {
    if (saved[key]) Object.defineProperty(globalThis, key, saved[key]);
    else Reflect.deleteProperty(globalThis, key);
  }
});

test("Windows resets the install progress before an approved retry, not a decline", async () => {
  for (const approved of [false, true]) {
    const history = [];
    let visibleSteps = ["checking the running app"];
    window.__TAURI_INTERNALS__ = {
      invoke: async (cmd, args) => {
        if (cmd === "dev_state") return { prefs: { close_without_asking: false } };
        if (cmd === "plugin:dialog|message") {
          history.push("asked");
          return args.buttons.OkCancelCustom[approved ? 0 : 1];
        }
        assert.equal(cmd, "install");
        history.push(args.closePoki);
        if (!args.closePoki) throw { kind: "poki_running" };
        assert.deepEqual(visibleSteps, [], "old progress must be gone before the second install starts");
        return { record: { version: "example" } };
      },
    };
    const pending = api.installClosingPoki("fixture", "Example iPhone", false, null, null, () => {
      history.push("reset");
      visibleSteps = [];
    });
    if (approved) {
      assert.equal((await pending).record.version, "example");
      assert.deepEqual(history, [false, "asked", "reset", true]);
    } else {
      await assert.rejects(pending, { kind: "cancelled" });
      assert.deepEqual(history, [false, "asked"]);
    }
  }
});

test("Windows certificate warning keeps the identity and consequence in Saudi Arabic exclusively", () => {
  const certificate = {
    name: "Example Certificate {days}", serial: "5F00", machine: "Example Mac", days_left: 3,
  };
  const error = { kind: "certificate_limit", message: "Fallback", certificate };
  const saudi = api.failureText(error);
  assert.match(saudi, /بيوقف عن الفتح.*لين تعيد تثبيته بشهادة صالحة/);
  assert.match(saudi, /Example Certificate \{days\}.*5F00.*Example Mac/);
  assert.match(saudi, /3 أيام/);

  i18n.setLang("en");
  assert.equal(api.failureText(error), saudi);
  assert.equal(api.failureText({ kind: "certificate_limit", message: "Fallback" }), "Fallback");
});

test("Windows localizes all stock Rust install progress and recovery into Saudi Arabic without losing data", async () => {
  i18n.setLang("ar-SA");
  for (const file of ["setup.rs", "device/pairing.rs", "device/devmode.rs", "device/ddi.rs", "device/install.rs"]) {
    const source = await readFile(new URL(`../../core/src/${file}`, import.meta.url), "utf8");
    const production = source.split("#[cfg(all(test,")[0];
    for (const [, title] of production.matchAll(/reporter\.step\("[^"]+", "([^"]+)"\)/g)) {
      assert.notEqual(i18n.progressLine(title), title, file + ": " + title);
    }
  }
  const cases = [
    ["More than one iPhone is plugged in. Choose one.", /فيه أكثر من آيفون مشبوك/],
    ["No iPhone found. Plug it in with a cable and unlock it.", /ما لقينا آيفون مشبوك/],
    ["The iPhone said Don't Trust. Unplug it, plug it in again and tap Trust.", /عدم الوثوق/],
    ["The iPhone no longer trusts this computer. Plug it in with a cable, unlock it and tap Trust, then try again.", /ما عاد يوثق بهالكمبيوتر/],
    ["The developer disk image is already mounted.", /صورة قرص المطور راكبة وجاهزة/],
    ["R2 download was interrupted. Using GitHub.", /انقطع التحميل من R2، بنكمّل من GitHub/],
    ["The iPhone did not accept the app's signature. Make sure this iPhone is registered on the Apple ID's team and Developer Mode is on, then try again.", /رفض توقيع التطبيق/],
    ["The installed Poki has a different application signing identity. Keep Poki installed to preserve its data, and update it using the original signing identity on the original computer.", /خلّها مثبّتة عشان ما تروح بياناتك/],
    ["Signing Poki for Example Team", /جاري توقيع بوكي لجهاز Example Team/],
    ["Poki 0.5.1 (456) signed for Example Team", /تم توقيع بوكي 0\.5\.1 \(456\) لجهاز Example Team/],
    ["Example Team (free, 7-day signing)", /Example Team \(مجاني — توقيع يتجدد كل 7 أيام\)/],
    ["App ID and profile for PokiWidgets", /تجهيز المعرّف وملف التوقيع لـ PokiWidgets/],
    ["Remote pairing did not finish (lockdown: InvalidHostID (0x42)). Poki can pair on the iPhone instead.", /ما كمل الاقتران عن بُعد \(lockdown: InvalidHostID \(0x42\)\)/],
    ["The iPhone refused a provisioning profile: MobileInstallation (0xe8008001). On a free team the phone must be registered on the Apple ID; sign in again.", /رفض ملف التوقيع: MobileInstallation \(0xe8008001\)/],
    ["The iPhone stopped answering while installing Poki (unlock the iPhone, check it for a prompt, then try again). Unplug it, plug it in again and unlock it, then try again.", /وقف الآيفون عن الاستجابة وقت/],
  ] as const;
  for (const [english, expected] of cases) {
    assert.match(api.failureText({ kind: "device", message: english }), expected);
  }
  const diagnostic = "third-party reply: %s [0x42]";
  assert.equal(i18n.progressLine(diagnostic), diagnostic);
});
