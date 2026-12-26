// おまかせ編集の AI のオーダー読み取り(POST /v1/autoedit/plan。src/index.js の autoEditPlan と src/autoEditPlan.js)のテスト。
// D1 の代わりに Node の SQLite、OpenAI の代わりに fetch の差し替えを使う。
//   実行: cd server && node --test test/*.test.mjs
import { test, beforeEach, afterEach } from "node:test";
import assert from "node:assert/strict";
import { DatabaseSync } from "node:sqlite";
import { readFileSync } from "node:fs";
import worker from "../src/index.js";
import { parsePlanRequest, planMessages, sanitizePlan, parsePlanContent } from "../src/autoEditPlan.js";

const SESSION_SECRET = "test-session-secret";
const realFetch = globalThis.fetch;
const realNow = Date.now;
const TESTFLIGHT = { "x-vm-test-build": "1" };
// 終了日の前(2026-12-01)の時計で動かす(gpt-4o-mini の読み替えがテストの日付で変わらないように)
const CLOCK_OFFSET = Date.UTC(2026, 11, 1) - realNow();

beforeEach(() => {
  Date.now = () => realNow() + CLOCK_OFFSET;
});

afterEach(() => {
  globalThis.fetch = realFetch;
  Date.now = realNow;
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

test("質問の記録は24時間未満だけ再利用し、期限後は作り直す", async () => {
  const env = setup();
  const start = Date.now();
  let now = start;
  Date.now = () => now;
  const body = {
    ...ORDER,
    askAssets: ["12345678-1234-1234-1234-123456789abc"],
  };
  const ask = () => plan(env, body, TESTFLIGHT, "ask");
  mockOpenAI([], {
    questions: [{
      question: "残す?",
      choices: [{ label: "はい" }, { label: "いいえ" }],
    }],
  });

  assert.equal((await ask()).body.spent, 20);

  const first = env.DB.raw.prepare(
    "SELECT created_at FROM ask_receipts"
  ).get();
  assert.equal(first.created_at, start);

  now = start + 86400000 - 1;
  assert.equal((await ask()).body.spent, 0);
  assert.equal(points(env), 80);

  now = start + 86400000;
  assert.equal((await ask()).body.spent, 20);
  assert.equal(points(env), 60);

  const rows = env.DB.raw.prepare(
    "SELECT created_at FROM ask_receipts"
  ).all();
  assert.equal(rows.length, 1);
  assert.equal(rows[0].created_at, now);
  assert.equal((await ask()).body.spent, 0);
});

test("定期処理は24時間以上経過した質問の記録だけを消す", async () => {
  const env = setup();
  const now = Date.now();
  Date.now = () => now;

  mockOpenAI([], {
    questions: [{
      question: "残す?",
      choices: [{ label: "はい" }, { label: "いいえ" }],
    }],
  });
  const body = {
    ...ORDER,
    askAssets: ["12345678-1234-1234-1234-123456789abc"],
  };
  assert.equal(
    (await plan(env, body, TESTFLIGHT, "ask")).body.spent,
    20
  );

  const insert = env.DB.raw.prepare(
    "INSERT INTO ask_receipts(uid,k,token,answer,created_at) VALUES(?,?,?,?,?)"
  );
  insert.run("apple:a", "expired", "t1", "{}", now - 86400001);
  insert.run("apple:a", "boundary", "t2", "{}", now - 86400000);
  insert.run("apple:a", "valid", "t3", "{}", now - 86399999);

  const jobs = [];
  await worker.scheduled({}, env, {
    waitUntil(job) { jobs.push(job); },
  });
  await Promise.all(jobs);

  const keys = env.DB.raw.prepare(
    "SELECT k FROM ask_receipts"
  ).all().map(row => row.k);
  assert.equal(keys.length, 2);
  assert.ok(keys.includes("valid"));
  assert.ok(!keys.includes("expired"));
  assert.ok(!keys.includes("boundary"));
  assert.equal(points(env), 80);
});

function setup(extra = {}) {
  const DB = d1();
  DB.raw.prepare("INSERT INTO users (id, points, created_at) VALUES (?, ?, ?)").run("apple:a", 100, "2026-06-01");
  return {
    DB, SESSION_SECRET, APPLE_AUDIENCE: "com.yuyaogawa6960.videomania", OPENAI_API_KEY: "sk-test",
    AUTO_EDIT_PLANNER: "test", OPENAI_SUCCESSORS: "0", ...extra,
  };
}

async function sessionToken(userID) {
  const body = Buffer.from(JSON.stringify({ sub: userID, exp: Math.floor(Date.now() / 1000) + 3600 })).toString("base64url");
  const key = await crypto.subtle.importKey("raw", new TextEncoder().encode(SESSION_SECRET), { name: "HMAC", hash: "SHA-256" }, false, ["sign"]);
  const signature = await crypto.subtle.sign("HMAC", key, new TextEncoder().encode(body));
  return "vm1." + body + "." + Buffer.from(signature).toString("base64url");
}

async function plan(env, body, headers = TESTFLIGHT, path = "plan") {
  const response = await worker.fetch(
    new Request("https://videomania.test/v1/autoedit/" + path, {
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

/** OpenAI(moderation とチャット)の代わり。チャットに渡した本文を calls に残し、answer(オブジェクトか文字列)を返す */
function mockOpenAI(calls, answer, { status = 200, flagged = false } = {}) {
  globalThis.fetch = async (url, init) => {
    const target = String(url);
    const body = JSON.parse(init.body);
    if (target.endsWith("/v1/moderations")) return new Response(JSON.stringify({ results: [{ flagged }] }), { status: 200 });
    assert.match(target, /\/v1\/chat\/completions$/);
    calls.push(body);
    if (status !== 200) return new Response(JSON.stringify({ error: { message: "overloaded" } }), { status });
    const content = typeof answer === "string" ? answer : JSON.stringify(answer);
    return new Response(JSON.stringify({ choices: [{ message: { role: "assistant", content } }] }), { status: 200 });
  };
}

const SHOTS = [
  { id: "s0", clip: 0, start: 0, end: 4.2, score: 0.4, labels: ["people", "smile"], recorded: "2026-08-01T10:00:00Z" },
  { id: "s1", clip: 0, start: 10, end: 15, score: 0.9, labels: ["beach", "ocean"], speech: "うわー、海きれい!" },
  { id: "s2", clip: 1, start: 2, end: 6, score: 0.3, labels: ["shaky", "road"] },
  { id: "s3", clip: 2, start: 0, end: 5, score: 0.7, labels: "sunset, sky", recorded: 1785600000 },
];
const ORDER = { order: "最後は夕日。海の場面を多めに。手ブレは使わないで。明るい曲で", seconds: 30, style: "vlog", language: "ja", shots: SHOTS };

test("オーダー読み取り: TestFlight 版では 20pt で AI が読み、id を確かめた計画を返す", async () => {
  const env = setup();
  const calls = [];
  mockOpenAI(calls, {
    style: "vlog", seconds: 30, pace: "fast", music: { wanted: true, mood: "bright" },
    shotOrder: ["s0", "s1", "s2", "s3", "s9"], mustInclude: ["s1", "s1"], exclude: ["s2"],
    openingShot: "s1", endingShot: "s3", notes: "最後は夕日、海を多め、手ブレなし、明るい曲",
  });
  const result = await plan(env, ORDER);
  assert.equal(result.status, 200);
  assert.deepEqual(result.body, {
    style: "vlog", seconds: 30, pace: "fast", music: { wanted: true, mood: "bright" },
    shotOrder: ["s0", "s1", "s3"], mustInclude: ["s1"], exclude: ["s2"], openingShot: "s1", endingShot: "s3",
    notes: "最後は夕日、海を多め、手ブレなし、明るい曲", points: 80, spent: 20,
  });
  assert.equal(result.headers.get("x-vm-points"), "80");
  assert.equal(result.headers.get("x-vm-model"), "gpt-4o-mini");
  assert.equal(points(env), 80);
  // AI に渡した本文: チャットと同じモデル・JSON の答え。場面の一覧に写っているもの・言葉・撮った時刻が入る
  assert.equal(calls.length, 1);
  assert.equal(calls[0].model, "gpt-4o-mini");
  assert.deepEqual(calls[0].response_format, { type: "json_object" });
  const user = calls[0].messages[1].content;
  assert.match(user, /^Request: 最後は夕日/);
  assert.match(user, /s1 \| clip 1 \| 10\.0-15\.0s \| score 0\.90 \| recorded \? \| seen: beach, ocean \| says: "うわー、海きれい!"/);
  assert.match(user, /s3 \| clip 3 \| 0\.0-5\.0s \| score 0\.70 \| recorded 2026-08-0\d \d\d:\d\d \| seen: sunset, sky/);
  assert.match(user, /target length 30 s, style vlog/);
});

test("オーダー読み取り: App Store 版(test の設定)と、設定が無いサーバーでは使えず、ポイントも引かない", async () => {
  const calls = [];
  mockOpenAI(calls, {});
  const env = setup();
  const store = await plan(env, ORDER, {});
  assert.equal(store.status, 403);
  assert.equal(store.body.error.code, "planner_unavailable");
  const off = setup({ AUTO_EDIT_PLANNER: undefined });
  assert.equal((await plan(off, ORDER)).status, 403);
  const all = setup({ AUTO_EDIT_PLANNER: "1" });
  mockOpenAI(calls, { notes: "ok" });
  assert.equal((await plan(all, ORDER, {})).status, 200);
  assert.equal(points(env), 100);
  assert.equal(points(off), 100);
  assert.equal(points(all), 80);
});

test("オーダー読み取り: AI が失敗した・答えを読めないときはポイントを戻す", async () => {
  for (const [answer, options, code] of [
    [{}, { status: 500 }, "upstream_error"],
    ["ごめんなさい、わかりません", {}, "bad_ai_response"],
  ]) {
    const env = setup();
    const calls = [];
    mockOpenAI(calls, answer, options);
    const result = await plan(env, ORDER);
    assert.equal(result.status, 502);
    assert.equal(result.body.error.code, code);
    assert.equal(points(env), 100);
  }
  const env = setup();
  globalThis.fetch = async (url) => {
    if (String(url).endsWith("/v1/moderations")) return new Response(JSON.stringify({ results: [{ flagged: false }] }), { status: 200 });
    throw new Error("network down");
  };
  const unreachable = await plan(env, ORDER);
  assert.equal(unreachable.status, 502);
  assert.equal(unreachable.body.error.code, "upstream_unreachable");
  assert.equal(points(env), 100);
});

test("オーダー読み取り: ポイント不足・形の違う本文・大きすぎる本文・不適切な内容", async () => {
  const calls = [];
  mockOpenAI(calls, { notes: "ok" });
  const poor = setup();
  poor.DB.raw.prepare("UPDATE users SET points = 5 WHERE id = ?").run("apple:a");
  const insufficient = await plan(poor, ORDER);
  assert.equal(insufficient.status, 402);
  assert.equal(insufficient.body.error.code, "insufficient_points");

  const env = setup();
  for (const body of [
    { ...ORDER, order: "   " },
    { ...ORDER, shots: [] },
    { ...ORDER, shots: [{ id: "bad id!", start: 0, end: 1 }, { id: "x", start: 5, end: 2 }] },
    "not json",
  ]) {
    const result = await plan(env, body);
    assert.equal(result.status, 400, JSON.stringify(body));
  }
  const huge = await plan(env, { ...ORDER, pad: "x".repeat(70 * 1024) });
  assert.equal(huge.status, 413);

  mockOpenAI(calls, { notes: "ok" }, { flagged: true });
  const blocked = await plan(env, ORDER);
  assert.equal(blocked.status, 400);
  assert.equal(blocked.body.error.code, "content_blocked");
  assert.equal(points(env), 100);
  assert.equal(calls.length, 0);
});

test("オーダー読み取り: 同じ送り直しの印・同じ本文なら 2 回目は引かない。1 時間に 30 回まで", async () => {
  const env = setup();
  const calls = [];
  mockOpenAI(calls, { notes: "ok" });
  const resend = { ...TESTFLIGHT, "x-vm-request-id": "planner-0123456789abcdef" };
  assert.equal((await plan(env, ORDER, resend)).body.spent, 20);
  const second = await plan(env, ORDER, resend);
  assert.equal(second.status, 200);
  assert.equal(second.body.spent, 0);
  assert.equal(points(env), 80);

  const busy = setup();
  busy.DB.raw.prepare("UPDATE users SET points = 10000 WHERE id = ?").run("apple:a");
  let last = null;
  for (let i = 0; i < 31; i++) last = await plan(busy, ORDER);
  assert.equal(last.status, 429);
  assert.equal(last.body.error.code, "rate_limited");
  assert.equal(points(busy), 10000 - 30 * 20);
});

test("/v1/me: autoEditPlanner と値段(prices.autoEditPlan)を返す", async () => {
  const env = setup();
  const me = async (headers) => {
    const response = await worker.fetch(
      new Request("https://videomania.test/v1/me", { headers: { authorization: "Bearer " + (await sessionToken("apple:a")), ...headers } }),
      env
    );
    return response.json();
  };
  const testflight = await me(TESTFLIGHT);
  assert.equal(testflight.autoEditPlanner, true);
  assert.equal(testflight.prices.autoEditPlan, 20);
  assert.equal((await me({})).autoEditPlanner, false);
});

test("parsePlanRequest: 値を確かめて切り詰める", () => {
  const many = Array.from({ length: 200 }, (_, i) => ({ id: "s" + i, start: i, end: i + 1 }));
  const parsed = parsePlanRequest({
    order: "a".repeat(800) + "\n",
    seconds: 2, style: "VLOG", language: "ja-JP",
    shots: [
      { id: 7, clip: 1.6, start: "1.04", end: 3, score: 3, labels: ["beach", "beach", "a".repeat(50), "b", "c", "d", "e", "f"], speech: "x".repeat(300), recorded: "1999-01-01" },
      { id: 7, start: 0, end: 1 },
      ...many,
    ],
  });
  assert.equal(parsed.order.length, 500);
  assert.equal(parsed.seconds, 5);
  assert.equal(parsed.style, "vlog");
  assert.equal(parsed.language, "ja-JP");
  assert.equal(parsed.shots.length, 149); // 150 件まで読み、同じ id の 2 件目は外す
  assert.deepEqual(parsed.shots[0], {
    id: "7", clip: 2, start: 1, end: 3, score: 1, labels: ["beach", "a".repeat(30), "b", "c", "d", "e"],
    speech: "x".repeat(120), recorded: "",
  });
  assert.equal(parsePlanRequest({ order: "x", shots: [{ id: "a", start: 0, end: 1 }], seconds: 0 }).seconds, 0);
  assert.equal(parsePlanRequest({ order: "x", shots: [{ id: "a", start: 0, end: 1 }], style: "anime" }).style, null);
  assert.equal(planMessages(parsePlanRequest({ order: "x", shots: [{ id: "a", start: 0, end: 1 }] })).length, 2);
});

test("sanitizePlan: 知らない id・範囲外の値・全部外す答え・同じ最初と最後", () => {
  const ids = ["a", "b", "c", "1"];
  assert.deepEqual(sanitizePlan({ exclude: ["a", "b", "c", "1"], shotOrder: ["c", "a"], seconds: -3, pace: "turbo", style: "x" }, ids), {
    shotOrder: ["c", "a"], seconds: 0,
  });
  assert.deepEqual(sanitizePlan({ openingShot: "a", endingShot: "a", seconds: 99999, music: { wanted: false, mood: "sad" }, mustInclude: [1, "zz"] }, ids), {
    openingShot: "a", seconds: 3600, music: { wanted: false }, mustInclude: ["1"],
  });
  assert.deepEqual(sanitizePlan({ exclude: ["b"], openingShot: "b", endingShot: "c", music: { wanted: "yes" } }, ids), {
    exclude: ["b"], endingShot: "c",
  });
  // 曲の雰囲気はアプリの BGMMood にあるものだけ
  assert.deepEqual(sanitizePlan({ music: { wanted: true, mood: "Epic" } }, ids), { music: { wanted: true } });
  assert.deepEqual(sanitizePlan({ music: { wanted: true, mood: "Calm" } }, ids), { music: { wanted: true, mood: "calm" } });
  assert.deepEqual(sanitizePlan(null, ids), {});
  assert.deepEqual(parsePlanContent('前置き {"notes":"ok"} 後ろ'), { notes: "ok" });
  assert.equal(parsePlanContent("[1,2]"), null);
});

test("会話の質問: 20pt で AI が質問を作り、場面の id・答えの形を確かめて 2 つまで返す", async () => {
  const env = setup();
  const calls = [];
  const choice = (label, shots = [], effect = "none") => ({ label, shots, effect });
  mockOpenAI(calls, { questions: [
    { question: "オチは「うわー、海きれい!」の所?", shot: "s1", choices: [choice("そこ", ["s1", "s9", "s1"], "keep"), choice("ちがう"), choice("ちがう")] },
    { question: "選べない質問", shot: null, choices: [choice("1 つだけ")] },
    { question: "道の場面は?", shot: "s77", choices: [choice("切る", ["s2"], "drop"), choice("残す", ["s99"], "keep")] },
    { question: "3 つ目", shot: null, choices: [choice("a"), choice("b")] },
  ] });
  const result = await plan(env, ORDER, TESTFLIGHT, "ask");
  assert.equal(result.status, 200);
  assert.deepEqual(result.body, {
    questions: [
      { question: "オチは「うわー、海きれい!」の所?", shot: "s1", choices: [choice("そこ", ["s1"], "keep"), choice("ちがう")] },
      { question: "道の場面は?", shot: null, choices: [choice("切る", ["s2"], "drop"), choice("残す")] },
    ],
    points: 80, spent: 20,
  });
  assert.match(calls[0].messages[0].content, /Never ask about the length/);
  assert.match(calls[0].messages[1].content, /s1 \| clip 1 \| 10\.0-15\.0s/);
  assert.equal((await plan(env, ORDER, {}, "ask")).status, 403);
});

test("同じ質問の同時送信と再送", async () => {
        const env = setup();
        const a = {...ORDER,askAssets:["12345678-1234-1234-1234-123456789abc"]};
        const ask = body => plan(env,body,TESTFLIGHT,"ask");
        mockOpenAI([], {questions:[{question:"残す？",choices:[{label:"はい"},{label:"いいえ"}]}]});
        const both = await Promise.all([ask(a),ask(a)]);
        assert.equal(both[0].body.spent + both[1].body.spent,20);
        assert.equal((await ask({...a,order:"別の希望"})).body.spent,20);
        assert.equal((await ask(a)).body.spent,0);
        assert.equal((await ask({...a,askAssets:[]})).status,400);
        mockOpenAI([], {questions:[]});
        assert.equal((await ask({...a,order:"質問なし"})).body.spent,0);
        assert.equal(points(env),60);
    });

test("会話の質問: 聞くことが無い・AI の答えが読めないときは、ポイントを戻す", async () => {
  const env = setup();
  mockOpenAI([], { questions: [] });
  const none = await plan(env, ORDER, TESTFLIGHT, "ask");
  assert.deepEqual(none.body, { questions: [], points: 100, spent: 0 });
  mockOpenAI([], { hello: 1 });
  const bad = await plan(env, ORDER, TESTFLIGHT, "ask");
  assert.equal(bad.status, 502);
  assert.equal(bad.body.error.code, "bad_ai_response");
  assert.equal(points(env), 100);
});

const proposalRequest = {
  ...ORDER, wantsProposal: true, askAssets: ["12345678-1234-1234-1234-123456789abc"],
  shots: [{ ...SHOTS[0], speech: "海に来ました" }, ...SHOTS.slice(1)],
};
const proposalAnswer = {
  proposal: { approach: "reaction", style: "vlog", scenes: [{ action: "keep", shots: ["s1"], quote: "海きれい" }] },
  questions: [{ question: "どちらを残す？", choices: [
    { label: "海に来ました", shots: ["s0"], effect: "keep" },
    { label: "海きれい", shots: ["s1"], effect: "keep" },
  ] }],
};

test("提案を同じ一回で生成。質問なしなら従来どおり無料", async () => {
  for (const askAssets of [undefined, proposalRequest.askAssets]) {
    const env = setup();
    const calls = [];
    mockOpenAI(calls, { ...proposalAnswer, questions: [] });
    const r = await plan(env, { ...proposalRequest, askAssets }, TESTFLIGHT, "ask");
    assert.equal(r.status, 200);
    assert.equal(r.body.proposal.scenes[0].quote, "海きれい");
    assert.equal(r.body.spent, 0);
    assert.equal(points(env), 100);
    assert.equal(calls.length, 1);
  }
});

test("新旧の有料回答は同じ記録を再利用。表示切り替えで再課金しない", async () => {
  for (const first of [true, false]) {
    const env = setup();
    const calls = [];
    mockOpenAI(calls, proposalAnswer);
    const ask = wantsProposal => plan(env, { ...proposalRequest, wantsProposal }, TESTFLIGHT, "ask");
    const a = await ask(first);
    assert.equal(a.body.spent, 20);
    assert.equal("proposal" in a.body, first);
    const b = await ask(!first);
    assert.equal(b.body.spent, 0);
    assert.equal("proposal" in b.body, false);
    assert.equal((await ask(first)).body.spent, 0);
    assert.equal(calls.length, 1);
    assert.equal(points(env), 80);
  }
});

test("提案あり・なしの同時リクエストでも 1 回分だけ消費", async () => {
  const env = setup();
  mockOpenAI([], proposalAnswer);
  const both = await Promise.all([true, false].map(wantsProposal =>
    plan(env, { ...proposalRequest, wantsProposal }, TESTFLIGHT, "ask")));
  assert.equal(both[0].body.spent + both[1].body.spent, 20);
  assert.equal("proposal" in both[1].body, false);
  assert.equal(points(env), 80);
});
