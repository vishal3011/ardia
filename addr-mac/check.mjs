import { execFileSync, spawnSync } from "node:child_process";
import { copyFileSync, existsSync, mkdirSync, mkdtempSync, readdirSync, readFileSync, rmSync, statSync, writeFileSync } from "node:fs";
import { homedir } from "node:os";
import { join, resolve } from "node:path";
import { INJECTION_ENTITLEMENTS, prepareApp } from "../scripts/lib/app-copy.mjs";
import { SOCKET_NAME, seedSession, tryConnectUnix } from "../scripts/linux/smoke-gpui.mjs";

if (process.env.GITHUB_ACTIONS !== "true") throw new Error("this only runs on a CI machine");
const [version, dmg, out] = [process.argv[2], resolve(process.argv[3]), resolve(process.argv[4])];
const here = import.meta.dirname;
const wait = (seconds) => new Promise((done) => setTimeout(done, seconds * 1000));
const sh = (command, ...args) => execFileSync(command, args, { encoding: "utf8" });
mkdirSync(out, { recursive: true });
const work = mkdtempSync(join(homedir(), "addr-"));
const mount = join(work, "dmg");
sh("hdiutil", "attach", "-nobrowse", "-readonly", "-mountpoint", mount, dmg);
const unpacked = join(work, "Ardia.app");
sh("cp", "-R", join(mount, "Ardia.app"), unpacked);
sh("hdiutil", "detach", mount);
console.log(version, "signature", spawnSync("codesign", ["--verify", "--deep", "--strict", unpacked]).status);
const app = prepareApp(unpacked, join(work, "copy"), { adhoc: true, entitlements: INJECTION_ENTITLEMENTS });
const look = join(work, "look");
sh("swiftc", "-O", join(here, "look.swift"), "-o", look);

const files = (folder, name) => readdirSync(folder, { recursive: true }).filter((file) => file.split("/").pop() === name && !file.includes("Guest")).map((file) => join(folder, file)).filter((file) => statSync(file).isFile());
const FULL = ["Ada Lovelace", "", "12 Analytical Way", "", "Pune", "MH", "411001", "IN", "+91 20 5550 1234", "ada@example.com"];
const only = (index, text) => FULL.map((_, at) => (at === index ? text : ""));

async function scenario(name, { keeper = false, off = false } = {}, steps) {
  const data = mkdtempSync(join(homedir(), "ad-"));
  seedSession(data);
  writeFileSync(join(data, "onboarding.json"), '{"version":1,"completedAt":1}');
  writeFileSync(join(data, "telemetry.json"), '{"sharing":false,"installId":null,"decidedAt":1,"askDoneAt":1}');
  const extension = keeper ? [`--load-extension=${join(here, "keeper")}`, "--disable-features=DisableLoadExtensionCommandLineSwitch,MediaRouter"] : ["--disable-features=MediaRouter"];
  const log = join(out, `${version}-${name}.log`);
  let client = null;
  const start = async () => {
    client = null;
    sh("open", "-n", "--env", "ARDIA_TEST_INPUT=1", "--env", `ARDIA_DATA_DIR=${data}`, "--stdout", log, "--stderr", log, app, "--args", "--no-onboarding", "--use-mock-keychain", ...extension);
    for (let tries = 0; !client && tries < 240; tries += 1) {
      await wait(0.5);
      if (existsSync(join(data, SOCKET_NAME))) client = await tryConnectUnix(join(data, SOCKET_NAME)).catch(() => null);
    }
    if (!client) throw new Error(`${name}: no control socket`);
  };
  await start();
  let id = 0;
  const ask = (method, params = {}) => client.request(++id, method, params);
  const settle = async () => {
    await ask("hello", { protocol: 4 }).catch(() => null);
    for (let tries = 0; tries < 120 && !(await ask("status").catch(() => ({}))).started; tries += 1) await wait(0.5);
    await wait(5);
  };
  await settle();
  if (off) {
    await ask("quit").catch(() => null);
    client.close();
    await wait(6);
    spawnSync("pkill", ["-KILL", "-f", `${app}/`]);
    await wait(2);
    rmSync(join(data, SOCKET_NAME), { force: true });
    const [file] = files(data, "Preferences");
    const all = JSON.parse(readFileSync(file, "utf8"));
    all.autofill = { ...all.autofill, profile_enabled: false, credit_card_enabled: false };
    writeFileSync(file, JSON.stringify(all));
    await start();
    await settle();
  }
  const pid = sh("pgrep", "-f", `${app}/Contents/MacOS/`).trim().split("\n").map(Number).sort((a, b) => a - b)[0];
  let shots = 0;
  const see = (label) => {
    const picture = join(out, `${version}-${name}-${String(++shots).padStart(2, "0")}-${label.replaceAll(/[^a-z0-9]+/gi, "-")}.png`);
    const frame = JSON.parse(sh(look, String(pid), picture));
    if (!frame.width) return { lines: [], width: 0, height: 0 };
    const big = join(work, "big.png");
    const wide = 2700;
    sh("sips", "--resampleWidth", String(wide), picture, "--out", big);
    const groups = new Map();
    for (const row of sh("tesseract", big, "-", "--psm", "11", "tsv").split("\n").slice(1)) {
      const cell = row.split("\t");
      if (cell.length < 12 || !cell[11].trim()) continue;
      const key = cell.slice(1, 5).join("-");
      const [x, y, w, h] = cell.slice(6, 10).map((value) => (Number(value) * frame.width) / wide);
      const line = groups.get(key) ?? { words: [], left: x, right: 0, y: y + h / 2 };
      line.words.push(cell[11].trim());
      line.left = Math.min(line.left, x);
      line.right = Math.max(line.right, x + w);
      groups.set(key, line);
    }
    return { ...frame, lines: [...groups.values()].map((line) => ({ text: line.words.join(" "), x: (line.left + line.right) / 2, y: line.y })) };
  };
  const act = (...actions) => ask("input", { window: "settings", actions });
  const find = async (text, label) => {
    let seen;
    for (let tries = 0; tries < 8; tries += 1) {
      seen = see(label ?? text);
      const hits = seen.lines.filter((line) => line.text.replaceAll(/[.…]+$/g, "").trim() === text);
      if (hits.length) return { ...hits.reduce((low, hit) => (hit.y > low.y ? hit : low)), width: seen.width };
      await wait(0.7);
    }
    throw new Error(`${text} isn't on screen: ${seen.lines.map((line) => line.text).join(" | ").slice(0, 700)}`);
  };
  const click = async (text) => { const at = await find(text); await act({ type: "click", x: at.x, y: at.y }); await wait(1.2); };
  const page = async (at) => { await ask("open_url", { url: `ardia://settings/${at}` }); await wait(2); };
  const stored = () => files(data, "Web Data").map((file) => {
    const copy = join(work, "copy.db");
    copyFileSync(file, copy);
    const rows = (sql) => spawnSync("sqlite3", [copy, sql], { encoding: "utf8" }).stdout.trim().split("\n").filter(Boolean);
    return { addresses: rows("select count(*) from addresses")[0], cards: rows("select count(*) from credit_cards")[0], values: rows("select distinct value from address_type_tokens where value != '' limit 12") };
  });
  const prefs = () => [...files(data, "Preferences"), ...files(data, "Secure Preferences")].map((file) => { const all = JSON.parse(readFileSync(file, "utf8")); return { user: all.autofill ?? null, extension: Object.values(all.extensions?.settings ?? {}).map((e) => e.preferences).filter((p) => p && Object.keys(p).length) }; });
  const tell = async (label) => {
    const seen = see(label);
    console.log(`${version} ${name} | ${label} | STORED ${JSON.stringify(stored())}`);
    console.log(`    READS ${seen.lines.map((line) => line.text).join(" | ").slice(-420)}`);
  };
  const kit = {
    page, click, tell, prefs: () => console.log(`${version} ${name} | PREFS ${JSON.stringify(prefs())}`),
    async address(values, label) {
      await page("addresses");
      await click("Add Address");
      for (const [index, value] of values.entries()) {
        if (value) await act({ type: "text", text: value });
        if (index < values.length - 1) await act({ type: "key", key: "tab" });
        await wait(0.25);
      }
      await wait(0.5);
      see(`filled ${label}`);
      await act({ type: "key", key: "enter" });
      await wait(3);
      await tell(label);
    },
    async card(number, label) {
      await page("cards");
      await click("Add Card");
      await act({ type: "text", text: number });
      await wait(0.5);
      await act({ type: "key", key: "enter" });
      await wait(3);
      await tell(label);
    },
    async escape() { await act({ type: "key", key: "escape" }); await wait(1); },
    async enter() { await act({ type: "key", key: "enter" }); await wait(3); },
    async type(text) { await act({ type: "text", text }); await wait(0.5); },
  };
  try { await steps(kit); } catch (error) { console.log(`${version} ${name} | FAILED ${error.message}`); }
  await ask("quit").catch(() => null);
  client.close();
  await wait(4);
  try { kit.prefs(); } catch (error) { console.log(`${version} ${name} | PREFS ${error.message}`); }
  spawnSync("pkill", ["-KILL", "-f", `${app}/`]);
  await wait(2);
}

await scenario("switch-on", {}, async (k) => {
  await k.address(FULL, "a complete address");
  await k.address(FULL, "the same address again"); await k.escape();
  await k.address(only(0, "Grace Hopper"), "only a name"); await k.escape();
  await k.address(only(7, "IN"), "only a country code"); await k.escape();
  await k.address(only(7, "India"), "only a country name"); await k.escape();
  await k.address(FULL.with(7, "India").with(0, "Alan Turing"), "complete with a country name"); await k.escape();
  await k.card("4111111111111111", "a card");
});
await scenario("switch-off", { off: true }, async (k) => {
  await k.address(FULL, "a complete address"); await k.escape();
  await k.card("4111111111111111", "a card");
});
await scenario("keeper", { keeper: true }, async (k) => {
  await k.address(FULL, "a complete address"); await k.escape();
  await k.card("4111111111111111", "a card");
});
