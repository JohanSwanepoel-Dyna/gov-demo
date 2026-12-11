// Presenter control panel at /demo-control. Applies the named scenarios from scenarios.yaml to the toggle APIs of the
// other services and switches the Locust load profile, the same steps as scenarios/run_scenario.py.
// The control token never leaves this process: the browser only holds a signed presenter cookie.
import express from "express";
import crypto from "node:crypto";
import fs from "node:fs";
import path from "node:path";
import { fileURLToPath } from "node:url";
import yaml from "js-yaml";

const here = path.dirname(fileURLToPath(import.meta.url));
const TOKEN = process.env.CONTROL_TOKEN || "";
const PASSCODE = process.env.PANEL_PASSCODE || "";
const SCENARIOS_FILE = process.env.SCENARIOS_FILE || "/scenarios/scenarios.yaml";
const COOKIE = "demo_panel";
const COOKIE_MAX_AGE_S = 8 * 3600;
const TIMEOUT_MS = 8000;
// The legacy stub control port (8301) keeps answering when its request threads are saturated.
const SERVICES = {
  "legacy-stub": process.env.LEGACY_STUB_CONTROL_URL || "http://legacy-stub:8301",
  "claims-api": process.env.CLAIMS_API_URL || "http://claims-api:8000",
  "llm-gateway": process.env.LLM_GATEWAY_URL || "http://llm-gateway:8100",
  "payment-worker": process.env.PAYMENT_WORKER_URL || "http://payment-worker:8200",
};
const LOCUST_URL = process.env.LOCUST_URL || "http://locust:8089";
const LOAD_TO_PROFILE = { browser: "baseline" };  // browser load runs separately, Locust stays at baseline

const enabled = Boolean(TOKEN && PASSCODE);
const sign = () => crypto.createHmac("sha256", TOKEN).update("demo-panel:" + PASSCODE).digest("hex");
const same = (a, b) => {
  const x = Buffer.from(String(a)), y = Buffer.from(String(b));
  return x.length === y.length && crypto.timingSafeEqual(x, y);
};

function readCookie(req, name) {
  for (const part of (req.headers.cookie || "").split(";")) {
    const [k, ...v] = part.trim().split("=");
    if (k === name) return v.join("=");
  }
  return "";
}

function loadConfig() {
  return yaml.load(fs.readFileSync(SCENARIOS_FILE, "utf8"));
}

// YAML booleans (unquoted on and off) become the strings the toggle APIs use.
const norm = (v) => (typeof v === "boolean" ? (v ? "on" : "off") : v);

function desired(config, name) {
  const scenario = config.scenarios[name];
  const merged = {};
  for (const [svc, values] of Object.entries(config.defaults)) merged[svc] = { ...values };
  for (const [svc, values] of Object.entries(scenario.toggles || {})) Object.assign(merged[svc], values);
  for (const svc of Object.keys(merged)) for (const k of Object.keys(merged[svc])) merged[svc][k] = norm(merged[svc][k]);
  const load = scenario.load || "none";
  return { toggles: merged, profile: LOAD_TO_PROFILE[load] || load, scenario };
}

async function call(url, method, body) {
  const res = await fetch(url, {
    method,
    headers: { "X-Demo-Control": TOKEN, ...(body ? { "Content-Type": "application/json" } : {}) },
    body: body ? JSON.stringify(body) : undefined,
    signal: AbortSignal.timeout(TIMEOUT_MS),
  });
  if (!res.ok) throw new Error(`${method} ${new URL(url).host} returned ${res.status}`);
  return res.json();
}

// Current state of every service. A service that cannot be reached is reported as null, never guessed.
async function readState() {
  const entries = await Promise.all([
    ...Object.entries(SERVICES).map(async ([svc, base]) => {
      try { return [svc, await call(base + "/control/toggles", "GET")]; } catch { return [svc, null]; }
    }),
    (async () => {
      try { return ["locust", (await call(LOCUST_URL + "/control/profile", "GET")).profile]; } catch { return ["locust", null]; }
    })(),
  ]);
  return Object.fromEntries(entries);
}

function matches(want, state) {
  if (state.locust !== want.profile) return false;
  return Object.entries(want.toggles).every(([svc, values]) =>
    state[svc] && Object.entries(values).every(([k, v]) => String(state[svc][k]) === String(v)));
}

async function applyScenario(name) {
  const config = loadConfig();
  const want = desired(config, name);
  const results = {};
  for (const [svc, values] of Object.entries(want.toggles)) {
    try {
      await call(SERVICES[svc] + "/control/toggles", "PUT", values);
      const actual = await call(SERVICES[svc] + "/control/toggles", "GET");
      const wrong = Object.entries(values).filter(([k, v]) => String(actual[k]) !== String(v)).map(([k]) => k);
      results[svc] = wrong.length ? { ok: false, error: "not applied: " + wrong.join(", ") } : { ok: true };
    } catch (err) {
      results[svc] = { ok: false, error: err.message };
    }
  }
  try {
    const reported = (await call(LOCUST_URL + "/control/profile", "PUT", { profile: want.profile })).profile;
    results.locust = reported === want.profile ? { ok: true } : { ok: false, error: "profile is " + reported };
  } catch (err) {
    results.locust = { ok: false, error: err.message };
  }
  return results;
}

const failures = new Map();  // ip -> { count, until }
const router = express.Router();

router.get("/", (req, res) => res.sendFile(path.join(here, "panel", "index.html")));

router.use("/api", (req, res, next) => {
  res.set("Cache-Control", "no-store");
  if (!enabled) return res.status(503).json({ detail: "panel disabled: set CONTROL_TOKEN and PANEL_PASSCODE" });
  next();
});

router.post("/api/login", express.json({ limit: "1kb" }), (req, res) => {
  const ip = req.ip;
  const f = failures.get(ip);
  if (f && f.count >= 5 && Date.now() < f.until) return res.status(429).json({ detail: "too many attempts, wait a minute" });
  if (!same((req.body || {}).passcode || "", PASSCODE)) {
    failures.set(ip, { count: (f && Date.now() < f.until ? f.count : 0) + 1, until: Date.now() + 60000 });
    return res.status(401).json({ detail: "wrong passcode" });
  }
  failures.delete(ip);
  res.set("Set-Cookie", `${COOKIE}=${sign()}; Path=/demo-control; HttpOnly; SameSite=Strict; Max-Age=${COOKIE_MAX_AGE_S}`);
  res.json({ ok: true });
});

router.use("/api", (req, res, next) =>
  same(readCookie(req, COOKIE), sign()) ? next() : res.status(401).json({ detail: "sign in required" }));

router.post("/api/logout", (req, res) => {
  res.set("Set-Cookie", `${COOKIE}=; Path=/demo-control; HttpOnly; SameSite=Strict; Max-Age=0`);
  res.json({ ok: true });
});

router.get("/api/state", async (req, res) => {
  const config = loadConfig();
  const state = await readState();
  const scenarios = Object.entries(config.scenarios).map(([name, sc]) => ({ name, description: sc.description, load: sc.load || "none" }));
  const active = scenarios.find((s) => matches(desired(config, s.name), state));
  res.json({ scenarios, active: active ? active.name : null, state });
});

router.post("/api/scenario", express.json({ limit: "1kb" }), async (req, res) => {
  const name = (req.body || {}).name;
  const config = loadConfig();
  if (!Object.hasOwn(config.scenarios, name)) return res.status(422).json({ detail: "unknown scenario" });
  const results = await applyScenario(name);
  res.json({ name, results, ok: Object.values(results).every((r) => r.ok) });
});

export default router;
