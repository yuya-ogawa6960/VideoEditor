// おまかせ編集の AI カット(POST /v1/autoedit/cut。src/index.js の autoEditCut と src/aiCut.js)のテスト。
// D1 の代わりに Node の SQLite、OpenAI の代わりに fetch の差し替えを使う。
//   実行: cd server && node --test test/*.test.mjs
import { test, afterEach } from "node:test";
import assert from "node:assert/strict";
import { DatabaseSync } from "node:sqlite";
import { readFileSync } from "node:fs";
import worker from "../src/index.js";
import { cutCostPoints, cutPayload, cutReservePoints, parseCutRequest, quickCutPoints, sanitizeCut } from "../src/aiCut.js";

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
    runSync: () => ({ meta: { changes: Number(db.prepare(sql).run(...args).changes) } }),
    run: async () => ({ meta: { changes: Number(db.prepare(sql).run(...args).changes) } }),
    first: async () => db.prepare(sql).get(...args) ?? null,
    all: async () => ({ results: db.prepare(sql).all(...args) }),
  });
  return { raw: db, prepare: (sql) => statement(sql), batch: async (list) => {
      // D1 の batch と同じ: 順番に実行し、1 つでも失敗したら全部なかったことにする
      db.exec("BEGIN");
      try {
        const results = list.map((s) => s.runSync());
        db.exec("COMMIT");
        return results;
      } catch (e) {
        db.exec("ROLLBACK");
        throw e;
      }
    } };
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

test("AI カット: 注文・必ず残す場面・言葉を AI に渡し、削った理由と注文への答えを返す", async () => {
  const env = setup();
  const calls = [];
  mockOpenAI(calls, {
    ...ANSWER,
    removed: [
      { clip: 0, start: 20, end: 60, reason: "同じ話の繰り返し" },
      { clip: 9, start: 0, end: 5, reason: "無いクリップ" },
      { clip: 1, start: 3, end: 3, reason: "長さなし" },
    ],
    requests: [
      { request: "海の場面を多めに", result: "done", note: "3 か所" },
      { request: "BGM を明るく", result: "not_mine", note: "" },
      { request: "変な答え", result: "maybe", note: "" },
    ],
  });
  const body = {
    ...REQUEST, seconds: 0, length: "auto", order: "海の場面を多めに。\nBGM を明るく", must: ["新商品", ""], avoid: ["最安値"],
    clips: [{ ...REQUEST.clips[0], keep: [[10, 14], [39, 90], ["x", 2]] }, REQUEST.clips[1]],
  };
  const result = await cut(env, body);
  assert.equal(result.status, 200);
  assert.deepEqual(result.body.removed, [{ clip: 0, start: 20, end: 40, reason: "同じ話の繰り返し" }]);
  assert.deepEqual(result.body.requests.map((r) => r.result), ["done", "not_mine"]);
  const texts = calls[0].input[1].content.filter((c) => c.type === "input_text").map((c) => c.text).join("\n");
  assert.match(texts, /海の場面を多めに。 BGM を明るく/);
  assert.match(texts, /MUST KEEP: 10–14, 39–40/);
  assert.match(texts, /新商品/);
  assert.match(texts, /最安値/);
  assert.match(texts, /most worth watching/);
  // 注文が無ければ、注文への答えは返さない
  assert.deepEqual(sanitizeCut({ ...ANSWER, requests: [{ request: "a", result: "done", note: "" }] }, parseCutRequest(REQUEST)).requests, []);
});

test("AI カット: いまのプランで書き出せる長さより長くしないように、少し短めに頼む", () => {
  const ask = (change) => cutPayload(parseCutRequest({ ...REQUEST, ...change })).input[1].content[0].text;
  assert.match(ask({ seconds: 0, length: "auto", longest: 300 }), /never be longer than 285 seconds in total/);
  assert.match(ask({ seconds: 120, longest: 300 }), /never be longer than 285 seconds in total/);
  // 上限と同じ長さを頼まれたときは、それより短くは言わない
  assert.match(ask({ seconds: 300, longest: 300 }), /never be longer than 300 seconds in total/);
  // 全部使うとき・決まりが無いとき・おかしな値のとき
  for (const change of [{ seconds: 0, longest: 300 }, { seconds: 120 }, { seconds: 120, longest: "x" }, { seconds: 120, longest: -5 }]) {
    assert.doesNotMatch(ask(change), /never be longer than/);
  }
});

test("AI カット: 詰めずに残す間は、残す所の中にある分だけを元素材の秒で返す", async () => {
  const parsed = parseCutRequest({
    clips: [{ start: 100, end: 160 }, { start: 0, end: 30 }], mode: "video",
    frames: [{ clip: 0, t: 101, image: "AAAA" }, { clip: 1, t: 1, image: "AAAA" }],
  });
  const answer = {
    ...ANSWER,
    keep: [{ clip: 0, start: 10, end: 20, part: "intro", reason: "" }, { clip: 1, start: 5, end: 29, part: "ending", reason: "" }],
    pauses: [
      { clip: 0, start: 12, end: 14.5 }, { clip: 0, start: 19, end: 25 }, { clip: 0, start: 30, end: 33 },
      { clip: 1, start: 28, end: 6 }, { clip: 1, start: 8, end: 8.1 }, { clip: 7, start: 1, end: 3 }, { clip: 0, start: "x", end: 3 }, null,
    ],
  };
  // クリップ 0 は動画で見せた(答えはファイルの先頭からの秒)
  assert.deepEqual(sanitizeCut(answer, parsed, new Set([0])).pauses, [
    { clip: 0, start: 112, end: 114.5 }, { clip: 0, start: 119, end: 120 }, { clip: 1, start: 6, end: 26 },
  ]);
  // 前の版の答え(欄が無い)でも作れる。多すぎる分は捨てる
  assert.deepEqual(sanitizeCut({ ...ANSWER, pauses: undefined }, parseCutRequest(REQUEST)).pauses, []);
  const many = Array.from({ length: 30 }, () => ({ clip: 0, start: 12, end: 14 }));
  assert.equal(sanitizeCut({ ...answer, pauses: many }, parsed, new Set([0])).pauses.length, 12);

  // 送り直しでも同じ間を返す(控えには時刻だけ)
  const env = setup();
  const calls = [];
  const kept = ANSWER.keep[0];
  mockOpenAI(calls, { ...ANSWER, pauses: [{ clip: kept.clip, start: kept.start, end: kept.start + 1 }] });
  const headers = { ...TESTFLIGHT, "x-vm-request-id": "11111111-2222-3333-4444-777777777777" };
  const first = await cut(env, REQUEST, headers);
  assert.equal(first.status, 200);
  assert.equal(first.body.pauses.length, 1);
  assert.deepEqual((await cut(env, REQUEST, headers)).body.pauses, first.body.pauses);
  assert.equal(calls.length, 1);
  // AI には、アプリが間を詰めることと、残す間の書き方を伝える
  assert.match(calls[0].input[0].content[0].text, /"pauses"/);
  assert.ok(calls[0].text.format.schema.required.includes("pauses"));
});

test("AI カット: 残した見どころは、残す所に入っている分だけを、利用者の言葉で返す", async () => {
  const parsed = parseCutRequest({ ...REQUEST, clips: [{ index: 0, start: 10, end: 70, lines: [] }], frames: REQUEST.frames.filter((f) => f.clip === 0) });
  assert.ok(parsed && !parsed.error);
  const answer = {
    ...ANSWER,
    keep: [{ clip: 0, start: 0, end: 20, part: "intro", reason: "" }, { clip: 0, start: 40, end: 50, part: "ending", reason: "" }],
    moments: [
      { clip: 0, start: 2, end: 8, words: "  ひと口目の表情を\n残しました " },
      { clip: 0, start: 18, end: 24, words: "半分より少ないので出さない" },
      { clip: 0, start: 25, end: 30, words: "切った所なので出さない" },
      { clip: 0, start: 52, end: 45, words: "最後のオチを残しました" },
      { clip: 0, start: 45, end: 50, words: "最後のオチを残しました" },
      { clip: 3, start: 0, end: 5, words: "無いクリップ" },
      { clip: 0, start: 0, end: 5, words: " " },
    ],
  };
  // 動画で見せたクリップは、ファイルの秒を元素材の秒に直す
  assert.deepEqual(sanitizeCut(answer, parsed, new Set([0])).moments, [
    { clip: 0, start: 12, end: 18, words: "ひと口目の表情を 残しました" },
    { clip: 0, start: 55, end: 60, words: "最後のオチを残しました" },
  ]);
  // 古い答えの控えなど、見どころが無くても動く
  assert.deepEqual(sanitizeCut({ ...ANSWER, moments: undefined }, parseCutRequest(REQUEST)).moments, []);
  const many = Array.from({ length: 9 }, (_, i) => ({ clip: 0, start: i, end: i + 2, words: `その${i}` }));
  assert.equal(sanitizeCut({ ...answer, moments: many }, parsed, new Set([0])).moments.length, 4);
  const payload = cutPayload(parsed);
  assert.match(payload.input[0].content[0].text, /"moments"/);
  assert.ok(payload.text.format.schema.required.includes("moments"));
});

test("AI の編集が使えるかは、サインインしていなくても聞ける", async () => {
  const ask = async (mode, headers = {}) => {
    const response = await worker.fetch(new Request("https://api.test/v1/config", { headers }), { AI_CUT: mode }, {});
    assert.equal(response.status, 200);
    return await response.json();
  };
  assert.deepEqual(await ask("test"), { aiCut: false });
  assert.deepEqual(await ask("test", { "x-vm-test-build": "1" }), { aiCut: true });
  assert.deepEqual(await ask("1"), { aiCut: true });
  assert.deepEqual(await ask(undefined), { aiCut: false });
});

test("AI カット: 応答が届かずに送り直しても、AI に二度聞かず、二度引かず、同じ残す所を返す", async () => {
  const env = setup();
  const calls = [];
  mockOpenAI(calls, ANSWER);
  const headers = { ...TESTFLIGHT, "x-vm-request-id": "11111111-2222-3333-4444-555555555555" };
  const first = await cut(env, REQUEST, headers);
  const again = await cut(env, REQUEST, headers);
  assert.equal(again.status, 200);
  assert.equal(calls.length, 1);
  assert.equal(points(env), 2000 - 213);
  assert.deepEqual(again.body.keep.map((k) => [k.clip, k.start, k.end]), first.body.keep.map((k) => [k.clip, k.start, k.end]));
  // 控えに話の内容は残さない
  const row = env.DB.raw.prepare("SELECT result FROM cut_results").get();
  assert.ok(!row.result.includes("あいさつ") && !row.result.includes("言い直し"));
});

test("AI カット: 答えの控えがあれば、何度送り直しても、ポイントが足りなくなっていても、引かずに返す", async () => {
  const env = setup(60);
  const calls = [];
  mockOpenAI(calls, ANSWER);
  const headers = { ...TESTFLIGHT, "x-vm-request-id": "11111111-2222-3333-4444-bbbbbbbbbbbb" };
  const body = { ...REQUEST, plan: "quick", price: 50 };
  const first = await cut(env, body, headers);
  assert.equal(first.status, 200);
  assert.equal(points(env), 10);
  const entries = () => env.DB.raw.prepare("SELECT COUNT(*) AS n FROM ledger").get().n;
  const written = entries();
  for (let i = 0; i < 5; i++) {
    const again = await cut(env, body, headers);
    assert.equal(again.status, 200);
    assert.deepEqual(again.body.keep.map((k) => [k.clip, k.start, k.end]), first.body.keep.map((k) => [k.clip, k.start, k.end]));
    assert.equal(again.body.points, 10);
  }
  assert.equal(calls.length, 1);
  assert.equal(points(env), 10);
  assert.equal(entries(), written);
  // 印が違えば、新しい依頼(足りないので断る)
  assert.equal((await cut(env, body, { ...headers, "x-vm-request-id": "11111111-2222-3333-4444-cccccccccccc" })).status, 402);
});

test("AI カット: 答えを待つ間に通信が切れて止まっても、送り直しで 1 回分だけに精算する", async () => {
  const env = setup(2000, { CUT_WAIT_MS: 1 });
  const calls = [];
  mockOpenAI(calls, ANSWER);
  const headers = { ...TESTFLIGHT, "x-vm-request-id": "11111111-2222-3333-4444-666666666666" };
  const answering = globalThis.fetch;
  // 1 回目: AI の答えが返らないまま止まる
  let asked;
  const reached = new Promise((resolve) => (asked = resolve));
  globalThis.fetch = (target, init) => {
    if (!String(target).includes("/v1/responses")) return answering(target, init);
    asked();
    return new Promise(() => {});
  };
  cut(env, REQUEST, headers);
  await reached;
  const held = 2000 - points(env);
  assert.ok(held > 213, "上限を確保している");
  globalThis.fetch = answering;
  const again = await cut(env, REQUEST, headers);
  assert.equal(again.status, 200);
  assert.equal(again.body.spent, 213);
  assert.equal(points(env), 2000 - 213);
  // もう一度送っても控えを返すだけ
  await cut(env, REQUEST, headers);
  assert.equal(points(env), 2000 - 213);
});

test("AI カット: 前の回が遅れて答えたら、送り直しはその控えを返し、二重に戻さない", async () => {
  const env = setup(2000, { CUT_WAIT_MS: 20 });
  const calls = [];
  mockOpenAI(calls, ANSWER);
  const headers = { ...TESTFLIGHT, "x-vm-request-id": "11111111-2222-3333-4444-777777777777" };
  const answering = globalThis.fetch;
  let asked;
  const reached = new Promise((resolve) => (asked = resolve));
  let open;
  const gate = new Promise((resolve) => (open = resolve));
  let count = 0;
  globalThis.fetch = async (target, init) => {
    if (String(target).includes("/v1/responses")) {
      count += 1;
      asked();
      await gate;
    }
    return answering(target, init);
  };
  const first = cut(env, REQUEST, headers);
  await reached;
  const second = cut(env, REQUEST, headers);
  await new Promise((resolve) => setTimeout(resolve, 30));
  open();
  assert.equal((await first).status, 200);
  assert.equal((await second).status, 200);
  assert.equal(count, 1);
  assert.equal(points(env), 2000 - 213);
});

/** Responses API への送信を 1 回ずつ止めて、決めた答えで進める */
function gatedAI() {
  const answering = globalThis.fetch;
  const asks = [];
  const waiters = [];
  globalThis.fetch = (target, init) => {
    if (!String(target).includes("/v1/responses")) return answering(target, init);
    return new Promise((resolve) => {
      asks.push({ answer: () => resolve(answering(target, init)), fail: () => resolve(new Response("{}", { status: 500 })) });
      waiters.splice(0).forEach((w) => w());
    });
  };
  return { asks, until: async (n) => { while (asks.length < n) await new Promise((resolve) => waiters.push(resolve)); } };
}

test("AI カット: 送り直しが引きついだあとに前の回が答えても、1 回分だけに精算する", async () => {
  const env = setup(2000, { CUT_WAIT_MS: 1 });
  mockOpenAI([], ANSWER);
  const ai = gatedAI();
  const headers = { ...TESTFLIGHT, "x-vm-request-id": "11111111-2222-3333-4444-888888888888" };
  const first = cut(env, REQUEST, headers);
  await ai.until(1);
  const second = cut(env, REQUEST, headers);
  await ai.until(2);
  ai.asks[0].answer();
  assert.equal((await first).status, 200);
  ai.asks[1].answer();
  assert.equal((await second).status, 200);
  assert.equal(points(env), 2000 - 213);
});

test("AI カット: 同じ送信が同時に 2 つ来ても、引くのは 1 回分だけ", async () => {
  const env = setup(5000, { CUT_WAIT_MS: 20 });
  mockOpenAI([], ANSWER);
  const ai = gatedAI();
  const headers = { ...TESTFLIGHT, "x-vm-request-id": "11111111-2222-3333-4444-999999999999" };
  const both = [cut(env, REQUEST, headers), cut(env, REQUEST, headers)];
  await ai.until(1);
  await new Promise((resolve) => setTimeout(resolve, 40));
  assert.equal(ai.asks.length, 1);
  ai.asks[0].answer();
  for (const result of await Promise.all(both)) assert.equal(result.status, 200);
  assert.equal(points(env), 5000 - 213);
});

test("AI カット: 前の回が失敗して全部戻したら、待っていた送り直しはポイントを確保してから聞く", async () => {
  const env = setup(2000, { CUT_WAIT_MS: 20 });
  mockOpenAI([], ANSWER);
  const ai = gatedAI();
  const headers = { ...TESTFLIGHT, "x-vm-request-id": "11111111-2222-3333-4444-aaaaaaaaaaaa" };
  const first = cut(env, REQUEST, headers);
  await ai.until(1);
  const second = cut(env, REQUEST, headers);
  await new Promise((resolve) => setTimeout(resolve, 30));
  ai.asks[0].fail();
  assert.equal((await first).status, 502);
  await ai.until(2);
  assert.ok(points(env) < 2000 - 213, "確保してから聞いている");
  ai.asks[1].answer();
  assert.equal((await second).status, 200);
  assert.equal(points(env), 2000 - 213);
});

test("AI カット: 止まったまま送り直されなかった分は、毎日の片づけで全部戻す", async () => {
  const env = setup(1500);
  const old = Date.now() - 2 * 3600 * 1000;
  const insert = env.DB.raw.prepare("INSERT INTO cut_results (user_id, request_id, body_hash, result, created_at) VALUES (?, ?, ?, ?, ?)");
  insert.run("apple:a", "r1", "h", JSON.stringify({ pending: true, owner: "x", reserved: 500, fromPlan: 0 }), old);
  insert.run("apple:a", "r2", "h", JSON.stringify({ keep: [], spent: 10 }), old);
  const jobs = [];
  await worker.scheduled({}, env, { waitUntil: (job) => jobs.push(job) });
  await Promise.allSettled(jobs);
  assert.equal(points(env), 2000);
  assert.equal(env.DB.raw.prepare("SELECT COUNT(*) AS n FROM cut_results").get().n, 0);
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

// ---------------------------------------------------------------------
// 動画で見せる: 預け入れ(/v1/autoedit/video)→ AI カット(mode video)→ 使った動画を消す
// ---------------------------------------------------------------------

async function uploadVideo(env, bytes, headers = TESTFLIGHT, userID = "apple:a") {
  const response = await worker.fetch(
    new Request("https://videomania.test/v1/autoedit/video", {
      method: "POST",
      headers: { authorization: "Bearer " + (await sessionToken(userID)), "content-type": "video/mp4", "content-length": String(bytes.byteLength), ...headers },
      body: bytes,
    }),
    env
  );
  return { status: response.status, body: await response.json().catch(() => null) };
}

function mockOpenAIVideo(log, answer, usage = { input_tokens: 60000, output_tokens: 3000 }) {
  globalThis.fetch = async (url, init) => {
    const target = String(url);
    if (target.endsWith("/v1/moderations")) return new Response(JSON.stringify({ results: [{ flagged: false }] }), { status: 200 });
    if (target.endsWith("/v1/files") && init.method === "POST") {
      const text = Buffer.from(init.body).toString("latin1");
      log.push({ upload: text });
      return new Response(JSON.stringify({ id: "file-abc" + log.length + "xyz", object: "file" }), { status: 200 });
    }
    if (/\/v1\/files\/file-/.test(target) && init.method === "DELETE") {
      log.push({ deleted: target.split("/").pop() });
      return new Response(JSON.stringify({ deleted: true }), { status: 200 });
    }
    assert.match(target, /\/v1\/responses$/);
    log.push({ responses: JSON.parse(init.body) });
    return new Response(JSON.stringify({
      output: [{ type: "video_read_call", status: "completed" }, { type: "message", content: [{ type: "output_text", text: JSON.stringify(answer) }] }],
      usage,
    }), { status: 200 });
  };
}

async function deleteVideos(env, videos, userID = "apple:a") {
  const response = await worker.fetch(
    new Request("https://videomania.test/v1/autoedit/video/delete", {
      method: "POST",
      headers: { authorization: "Bearer " + (await sessionToken(userID)), "content-type": "application/json" },
      body: JSON.stringify({ videos }),
    }),
    env
  );
  return { status: response.status, body: await response.json().catch(() => null) };
}

test("AI カット(動画): 使わずに終わった動画は、預けた本人だけがすぐ消せる", async () => {
  const env = setup(5000);
  env.DB.raw.prepare("INSERT INTO users (id, points, created_at) VALUES (?, ?, ?)").run("apple:b", 0, "2026-06-01");
  const log = [];
  mockOpenAIVideo(log, { parts: [], keep: [], notes: "" });
  const first = await uploadVideo(env, new Uint8Array(4096).fill(7));
  const second = await uploadVideo(env, new Uint8Array(4096).fill(8));
  const deleted = () => log.filter((l) => l.deleted).map((l) => l.deleted);

  // ほかの人の印・作り物の印では消えない
  assert.equal((await deleteVideos(env, [first.body.video], "apple:b")).status, 200);
  assert.equal((await deleteVideos(env, ["file-abc1xyz." + "0".repeat(32), "file-abc1xyz", 5, null])).status, 200);
  assert.deepEqual(deleted(), []);

  // 本人なら消える(同じ印が 2 つあっても 1 回だけ)。ポイントは動かない
  const result = await deleteVideos(env, [first.body.video, second.body.video, first.body.video]);
  assert.equal(result.status, 200);
  assert.deepEqual(deleted().sort(), ["file-abc1xyz", "file-abc2xyz"]);
  assert.equal(points(env), 5000);

  // 形がちがうものは断る。サインインしていなければ使えない
  assert.equal((await deleteVideos(env, [])).status, 400);
  assert.equal((await deleteVideos(env, "file-abc1xyz")).status, 400);
  const anonymous = await worker.fetch(new Request("https://videomania.test/v1/autoedit/video/delete", {
    method: "POST", headers: { "content-type": "application/json" }, body: JSON.stringify({ videos: [second.body.video] }),
  }), env);
  assert.equal(anonymous.status, 401);
});

test("AI カット(動画): 預けた動画を video_read で見せ、ファイルの秒を元素材の秒に直し、使った動画は消す", async () => {
  const env = setup(5000);
  const log = [];
  mockOpenAIVideo(log, {
    parts: [{ part: "climax", title: "見せ場" }],
    keep: [{ clip: 0, start: 2, end: 6, part: "intro", reason: "あいさつ" }, { clip: 1, start: 0, end: 3, part: "ending", reason: "写真" }],
    notes: "",
  });
  const uploaded = await uploadVideo(env, new Uint8Array(4096).fill(7));
  assert.equal(uploaded.status, 200);
  assert.match(uploaded.body.video, /^file-abc1xyz\.[0-9a-f]{32}$/);
  // 預け入れ: user_data・1 時間で消える・本文はそのまま
  assert.match(log[0].upload, /name="purpose"\r\n\r\nuser_data/);
  assert.match(log[0].upload, /name="expires_after\[seconds\]"\r\n\r\n3600/);
  assert.equal(points(env), 5000, "預け入れではポイントを引かない");

  const request = {
    mode: "video", seconds: 0, language: "ja",
    clips: [
      { start: 10, end: 70, video: uploaded.body.video, lines: [{ start: 12, end: 15, text: "こんにちは" }] },
      { start: 0, end: 3, still: true, lines: [] },
    ],
    frames: [{ clip: 0, t: 11, image: IMAGE }, { clip: 1, t: 0, image: IMAGE }],
  };
  const result = await cut(env, request);
  assert.equal(result.status, 200);
  // 動画のクリップはファイルの 2〜6 秒 → 元素材の 12〜16 秒
  assert.deepEqual(result.body.keep[0], { clip: 0, start: 12, end: 16, part: "intro", reason: "あいさつ" });
  assert.deepEqual(result.body.keep[1], { clip: 1, start: 0, end: 3, part: "ending", reason: "写真" });
  // 実際は 60000 × 8 + 3000 × 40 = $0.6 → 1224pt だが、先に確保した上限(60 秒の動画の見積もり)より多くは引かない
  assert.equal(result.body.spent, 1021);
  assert.equal(points(env), 5000 - 1021);
  const sent = log.find((l) => l.responses).responses;
  assert.deepEqual(sent.tools, [{ type: "video_read", execution: "server" }]);
  assert.equal(sent.max_tool_calls, 30);
  const content = sent.input[1].content;
  assert.deepEqual(content.find((c) => c.type === "input_video_reference"), { type: "input_video_reference", execution: "server", file_id: "file-abc1xyz" });
  // 動画のクリップの静止画は送らない(写真の 1 枚だけ)
  assert.equal(content.filter((c) => c.type === "input_image").length, 1);
  assert.match(content.map((c) => c.text || "").join("\n"), /\[2–5\] こんにちは/);
  assert.deepEqual(log.filter((l) => l.deleted).map((l) => l.deleted), ["file-abc1xyz"]);
});

test("AI カット(動画): ほかの人の動画の印・書き換えた印は使えない", async () => {
  const env = setup(5000);
  env.DB.raw.prepare("INSERT INTO users (id, points, created_at) VALUES (?, ?, ?)").run("apple:b", 5000, "2026-06-01");
  const log = [];
  mockOpenAIVideo(log, { parts: [], keep: [{ clip: 0, start: 0, end: 3, part: "intro", reason: "" }], notes: "" });
  const other = await uploadVideo(env, new Uint8Array(2048), TESTFLIGHT, "apple:b");
  assert.equal(other.status, 200);
  const request = { mode: "video", clips: [{ start: 0, end: 30, video: other.body.video, lines: [] }], frames: [] };
  const stolen = await cut(env, request);
  assert.equal(stolen.status, 400);
  assert.equal(stolen.body.error.code, "bad_video");
  assert.equal(points(env), 5000);
  // App Store 版は預けられない・大きすぎる・動画でない
  assert.equal((await uploadVideo(env, new Uint8Array(2048), {})).status, 403);
  assert.equal((await uploadVideo(env, new Uint8Array(100))).status, 400);
});

// ---------------------------------------------------------------------
// ふつうの作り方(plan "quick"): 安いモデル・写真と言葉だけ・ボタンに出ている数のまま引く
// ---------------------------------------------------------------------

/** 長さ(秒)だけを決めたクリップ 1 つ */
const footage = (seconds, extra = {}) => ({
  ...REQUEST, plan: "quick", clips: [{ start: 0, end: seconds, lines: [] }], frames: [{ clip: 0, t: 1, image: IMAGE }], ...extra,
});

test("AI で作る(ふつう): 値段は素材の長さだけで決まる", () => {
  const price = (seconds) => quickCutPoints(parseCutRequest(footage(seconds)), 30, 20);
  assert.deepEqual([20, 60, 61, 62, 180, 300, 600, 1800].map(price), [50, 50, 50, 70, 90, 130, 230, 630]);
  // 写真のクリップは長さに数えない
  const photos = parseCutRequest({ ...footage(5), clips: [{ start: 0, end: 5, still: true }, { start: 0, end: 300, still: true }] });
  assert.equal(quickCutPoints(photos, 30, 20), 50);
});

test("AI で作る(ふつう): 安いモデルに写真と言葉だけを渡し、ボタンに出ていた数のまま引く", async () => {
  const env = setup();
  const calls = [];
  // たくさん考えて費用がかさんでも、引く数は変わらない
  mockOpenAI(calls, ANSWER, { usage: { input_tokens: 90000, output_tokens: 8000 } });
  const result = await cut(env, { ...REQUEST, plan: "quick", mode: "video", price: 50, heard: true });
  assert.equal(result.status, 200);
  assert.equal(result.body.spent, 50);
  assert.equal(points(env), 1950);
  assert.equal(result.headers.get("x-vm-model"), "gpt-6.2-sol");
  assert.equal(calls[0].model, "gpt-6.2-sol");
  assert.equal(calls[0].tools, undefined);
  const content = calls[0].input[1].content;
  assert.deepEqual([...new Set(content.filter((c) => c.type === "input_image").map((c) => c.detail))], ["low"]);
  assert.match(content[0].text, /recognised by a machine/);
  assert.doesNotMatch(content[0].text, /already has this cut/);
  // 費用の記録は数だけ(/stats で、値段が見合っているかを確かめる)
  const log = env.DB.raw.prepare("SELECT name, detail FROM ai_backend_log WHERE name = 'autoedit:cut:quick'").get();
  assert.equal(log.detail, "price 50pt, cost at 30% = 531pt");
});

test("AI で作る(ふつう): 見せていた数より多くは引かず、大きく違えば出し直してもらう", async () => {
  const calls = [];
  mockOpenAI(calls, ANSWER);
  // 1 分の境目: アプリは 50、サーバーの数え方では 70 → 50 のまま
  const env = setup();
  const near = await cut(env, footage(61.6, { price: 50 }));
  assert.equal(near.status, 200);
  assert.equal(points(env), 1950);
  // アプリの数のほうが多いときは、決まった値段のまま
  const more = setup();
  assert.equal((await cut(more, footage(30, { price: 900 }))).body.spent, 50);
  // 10 分の素材に 50 と出ていたら、引かずに断る
  const far = setup();
  const refused = await cut(far, footage(600, { price: 50 }));
  assert.equal(refused.status, 409);
  assert.equal(refused.body.error.code, "price_changed");
  assert.equal(points(far), 2000);
  assert.equal(calls.length, 2);
});

test("AI で作る(ふつう): ポイントが足りなければ聞かず、失敗したら全部戻し、送り直しでも 1 回分だけ引く", async () => {
  const calls = [];
  mockOpenAI(calls, ANSWER);
  const poor = setup(49);
  assert.equal((await cut(poor, footage(30))).status, 402);
  assert.equal(points(poor), 49);
  assert.equal(calls.length, 0);

  const env = setup();
  mockOpenAI(calls, "not json");
  assert.equal((await cut(env, footage(30))).status, 502);
  assert.equal(points(env), 2000);

  mockOpenAI(calls, ANSWER);
  const headers = { ...TESTFLIGHT, "x-vm-request-id": "11111111-2222-3333-4444-888888888888" };
  const first = await cut(env, footage(30), headers);
  const again = await cut(env, footage(30), headers);
  assert.equal(again.status, 200);
  assert.equal(again.headers.get("x-vm-model"), "gpt-6.2-sol");
  assert.deepEqual(again.body.keep.map((k) => [k.start, k.end]), first.body.keep.map((k) => [k.start, k.end]));
  assert.equal(points(env), 1950);
});

test("AI で作る: 直しのときは今の動画の並びを渡し、言われたこと以外を変えないように頼む", () => {
  const parsed = parseCutRequest({
    ...REQUEST, plan: "quick", order: "最初は海から",
    current: [[1, 5, 9.04], [0, -3, 4], [0, 30, 90], [9, 0, 3], [0, 5], "x", [0, 8, 8]],
  });
  assert.deepEqual(parsed.current, [{ clip: 1, start: 5, end: 9 }, { clip: 0, start: 0, end: 4 }, { clip: 0, start: 30, end: 40 }]);
  const text = cutPayload(parsed).input[1].content[0].text;
  assert.match(text, /already has this cut, in playing order \(clip: start–end\): 1: 5–9, 0: 0–4, 0: 30–40/);
  assert.match(text, /Change only what it asks for/);
  // 前の版のアプリ(plan なし)は、これまでどおり Astra
  assert.equal(cutPayload(parseCutRequest(REQUEST)).model, "gpt-6.3-astra");
});
