// おまかせ編集の AI カット(POST /v1/autoedit/cut。src/index.js の autoEditCut と src/aiCut.js)のテスト。
// D1 の代わりに Node の SQLite、OpenAI の代わりに fetch の差し替えを使う。
//   実行: cd server && node --test test/*.test.mjs
import { test, afterEach } from "node:test";
import assert from "node:assert/strict";
import { DatabaseSync } from "node:sqlite";
import { readFileSync } from "node:fs";
import worker from "../src/index.js";
import { cutCostPoints, cutReservePoints, parseCutRequest, sanitizeCut } from "../src/aiCut.js";

const SESSION_SECRET = "test-session-secret";
const realFetch = globalThis.fetch;
const TESTFLIGHT = { "x-vm-test-build": "1" };

afterEach(() => {
  globalThis.fetch = realFetch;
});

function d1() {
  const db = new DatabaseSync(":memory:");
  db.exec(readFileSync(new URL("../schema.sql", import.meta.url), "utf8"));
  const statement = (sql, args = []) => ({
    bind: (...values) => statement(sql, values),
    run: async () => ({ meta: { changes: Number(db.prepare(sql).run(...args).changes) } }),
    first: async () => db.prepare(sql).get(...args) ?? null,
    all: async () => ({ results: db.prepare(sql).all(...args) }),
  });
  return { raw: db, prepare: (sql) => statement(sql), batch: async (list) => Promise.all(list.map((s) => s.run())) };
}

function setup(startPoints = 2000, extra = {}) {
  const DB = d1();
  DB.raw.prepare("INSERT INTO users (id, points, created_at) VALUES (?, ?, ?)").run("apple:a", startPoints, "2026-06-01");
  return { DB, SESSION_SECRET, APPLE_AUDIENCE: "com.yuyaogawa6960.videomania", OPENAI_API_KEY: "sk-test", AI_CUT: "test", ...extra };
}

async function sessionToken(userID) {
  const body = Buffer.from(JSON.stringify({ sub: userID, exp: Math.floor(Date.now() / 1000) + 3600 })).toString("base64url");
  const key = await crypto.subtle.importKey("raw", new TextEncoder().encode(SESSION_SECRET), { name: "HMAC", hash: "SHA-256" }, false, ["sign"]);
  const signature = await crypto.subtle.sign("HMAC", key, new TextEncoder().encode(body));
  return "vm1." + body + "." + Buffer.from(signature).toString("base64url");
}

async function cut(env, body, headers = TESTFLIGHT) {
  const response = await worker.fetch(
    new Request("https://videomania.test/v1/autoedit/cut", {
      method: "POST",
      headers: { authorization: "Bearer " + (await sessionToken("apple:a")), "content-type": "application/json", ...headers },
      body: typeof body === "string" ? body : JSON.stringify(body),
    }),
    env
  );
  const text = await response.text();
  let json = null;
  try {
    json = JSON.parse(text);
  } catch (_) {}
  return { status: response.status, body: json, headers: response.headers };
}

const points = (env) => env.DB.raw.prepare("SELECT points FROM users WHERE id = ?").get("apple:a").points;

/** OpenAI(moderation と Responses API)の代わり */
function mockOpenAI(calls, answer, { status = 200, usage = { input_tokens: 3000, output_tokens: 2000 } } = {}) {
  globalThis.fetch = async (url, init) => {
    const target = String(url);
    const body = JSON.parse(init.body);
    if (target.endsWith("/v1/moderations")) return new Response(JSON.stringify({ results: [{ flagged: false }] }), { status: 200 });
    assert.match(target, /\/v1\/responses$/);
    calls.push(body);
    if (status !== 200) return new Response(JSON.stringify({ error: { message: "overloaded" } }), { status });
    const text = typeof answer === "string" ? answer : JSON.stringify(answer);
    return new Response(JSON.stringify({
      output: [{ type: "reasoning", summary: [] }, { type: "message", content: [{ type: "output_text", text }] }],
      usage,
    }), { status: 200 });
  };
}

const IMAGE = Buffer.from("fake-jpeg").toString("base64");
const REQUEST = {
  seconds: 30,
  language: "ja",
  clips: [
    { start: 0, end: 40, lines: [{ start: 2, end: 5, text: "今日は海に来ました" }, { start: 6, end: 8, text: "えーと、今日は海に" }] },
    { start: 1, end: 20, still: false, lines: [] },
  ],
  frames: [
    { clip: 0, t: 1, image: IMAGE },
    { clip: 0, t: 3.5, image: IMAGE },
    { clip: 1, t: 5, image: IMAGE },
    { clip: 7, t: 5, image: IMAGE },
    { clip: 1, t: 6, image: "not base64!" },
  ],
};
const ANSWER = {
  parts: [{ part: "intro", title: "海に到着" }, { part: "ending", title: "夕日で締め" }],
  keep: [
    { clip: 0, start: 1.5, end: 5.2, part: "intro", reason: "あいさつ" },
    { clip: 0, start: 4, end: 9, part: "intro", reason: "重なる所" },
    { clip: 1, start: 18, end: 25, part: "ending", reason: "夕日" },
    { clip: 3, start: 0, end: 4, part: "climax", reason: "無いクリップ" },
    { clip: 1, start: 10, end: 10.2, part: "climax", reason: "短すぎる" },
  ],
  notes: "言い直しを削りました",
};

test("AI カット: TestFlight 版では Astra に静止画と言葉を送り、確かめた残す所を返し、使った分だけ引く", async () => {
  const env = setup();
  const calls = [];
  mockOpenAI(calls, ANSWER);
  const result = await cut(env, REQUEST);
  assert.equal(result.status, 200);
  // 3000 × $8/M + 2000 × $40/M = $0.104 → × 2040 = 212.16 → 213pt
  assert.equal(result.body.spent, 213);
  assert.equal(points(env), 2000 - 213);
  assert.equal(result.body.points, 2000 - 213);
  assert.equal(result.headers.get("x-vm-model"), "gpt-6.3-astra");
  assert.deepEqual(result.body.keep, [
    { clip: 0, start: 1.5, end: 9, part: "intro", reason: "あいさつ" },
    { clip: 1, start: 18, end: 20, part: "ending", reason: "夕日" },
  ]);
  assert.deepEqual(result.body.parts, ANSWER.parts);
  assert.equal(result.body.notes, "言い直しを削りました");
  // AI に渡した本文: Astra・答えの形・考える量・静止画は使えるものだけ(3 枚)
  assert.equal(calls.length, 1);
  assert.equal(calls[0].model, "gpt-6.3-astra");
  assert.equal(calls[0].store, false);
  assert.equal(calls[0].text.format.type, "json_schema");
  const content = calls[0].input[1].content;
  assert.equal(content.filter((c) => c.type === "input_image").length, 3);
  const texts = content.filter((c) => c.type === "input_text").map((c) => c.text).join("\n");
  assert.match(texts, /about 30 seconds/);
  assert.match(texts, /\[2–5\] 今日は海に来ました/);
  assert.match(texts, /clip 1 t=5/);
});

test("AI カット: App Store 版・設定なしでは使えず、ポイントも引かない", async () => {
  const calls = [];
  mockOpenAI(calls, ANSWER);
  const env = setup();
  const store = await cut(env, REQUEST, {});
  assert.equal(store.status, 403);
  assert.equal(store.body.error.code, "ai_cut_unavailable");
  const off = setup(2000, { AI_CUT: undefined });
  assert.equal((await cut(off, REQUEST)).status, 403);
  assert.equal(points(env), 2000);
  assert.equal(calls.length, 0);
});

test("AI カット: 上限のポイントが無ければ 402、AI の失敗・読めない答えは全部戻す", async () => {
  const calls = [];
  mockOpenAI(calls, ANSWER);
  const poor = setup(50);
  const short = await cut(poor, REQUEST);
  assert.equal(short.status, 402);
  assert.equal(points(poor), 50);

  const env = setup();
  mockOpenAI(calls, ANSWER, { status: 500 });
  assert.equal((await cut(env, REQUEST)).status, 502);
  assert.equal(points(env), 2000);
  mockOpenAI(calls, "not json");
  assert.equal((await cut(env, REQUEST)).status, 502);
  assert.equal(points(env), 2000);
  mockOpenAI(calls, { parts: [], keep: [{ clip: 9, start: 0, end: 3, part: "intro", reason: "" }], notes: "" });
  assert.equal((await cut(env, REQUEST)).status, 502);
  assert.equal(points(env), 2000);
});

test("AI カット: 形の違う本文は 400", async () => {
  const env = setup();
  mockOpenAI([], ANSWER);
  assert.equal((await cut(env, { clips: [], frames: [] })).status, 400);
  assert.equal((await cut(env, { clips: [{ start: 5, end: 1 }], frames: [{ clip: 0, t: 1, image: IMAGE }] })).status, 400);
  assert.equal((await cut(env, "{")).status, 400);
  assert.equal(points(env), 2000);
});

test("AI カット: 値段の計算(上限と実際)", () => {
  const parsed = parseCutRequest(REQUEST);
  assert.equal(parsed.frames.length, 3);
  assert.equal(parsed.seconds, 30);
  const reserve = cutReservePoints(parsed, 2040);
  // 答えの上限 8000 × $40/M = $0.32 だけで 653pt。入力の分が足される
  assert.ok(reserve > 653 && reserve < 720, String(reserve));
  assert.equal(cutCostPoints({ input_tokens: 3000, output_tokens: 2000 }, 2040), 213);
  // キャッシュされた入力は 5% の値段
  assert.equal(cutCostPoints({ input_tokens: 3000, output_tokens: 0, input_tokens_details: { cached_tokens: 3000 } }, 2040), 3);
  assert.equal(cutCostPoints(null, 2040), null);
  assert.equal(sanitizeCut({ keep: [] }, parsed), null);
});
