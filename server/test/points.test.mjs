// ポイントの精算(src/index.js)のテスト。D1 の代わりに Node の SQLite(node:sqlite)、OpenAI・Apple の代わりに fetch の差し替えを使う。
//   - 無料プランの試用(50pt): trialID で 1 回だけ返せる(プランの分はプランの分に戻る)・ほかの人の試用は返せない・時間切れ
//   - クラウド文字起こし: 秒で数えて端数を持ち越す(6 秒 × 10 本 = 10pt)・OpenAI に渡す項目はサーバーで作り直す・
//     長さが返らなければ確保した分をそのまま使う・本文だけのモデル(gpt-4o-transcribe など)は受け付けない
//   - 送り直しの印(x-vm-request-id): 同じ印・同じ本文の送り直しは 2 回までポイントを引かない(文字起こし・チャット)
//   - チャット: 許可した項目だけを渡す(n=1・max_tokens の上限)・すべてのロールの文を確かめる・失敗で返すときはプランの分に戻す
//   - 終了するモデルの読み替え(MODEL_SUCCESSORS): 後継を先に試し、使えなければ元のモデルで 1 回やり直す。ポイントは 1 回分だけ。
//     時刻が要る文字起こし(whisper-1・diarize)と読み上げ(gpt-4o-mini-tts)は、OpenAI の別のモデルには読み替えない
//     (Cloudflare・Google への替え先は backends.test.mjs。ここの setup には env.AI も Google のキーも無いので、今までどおり OpenAI に送る)
//   - はじめてのボーナス: アカウントを削除して作り直しても 2 回目は付かない(同じ日の毎日ボーナスも)
//   - /v1/me: 期限が近いセッションは新しいトークンを返す・リワード広告の ID・期限切れのプランのポイントを消す
//   - 使い方の統計: TikTok・カメラのイベントを受け付ける・送信の回数の上限(端末ごと・IP ごと。1 時間)
//   - 読み上げ: ポイントを確保してから読みの確認(有料の AI)と声を呼ぶ。足りなければ呼ばない・作れなければ戻す
//   実行: cd server && node --test test/*.test.mjs
import { test, beforeEach, afterEach } from "node:test";
import assert from "node:assert/strict";
import { DatabaseSync } from "node:sqlite";
import { readFileSync } from "node:fs";
import { generateKeyPairSync, sign } from "node:crypto";
import worker from "../src/index.js";

const SESSION_SECRET = "test-session-secret";
const BUNDLE_ID = "com.yuyaogawa6960.videomania";
const realFetch = globalThis.fetch;
const realNow = Date.now;
// 時計は OpenAI のモデルの終了日より前(2026-12-01)から始める(本当の日付が終了日を過ぎても、
// 「終了日の前」のテストが落ちてデプロイを止めないように)。終了日の後を確かめるテストは、自分で Date.now を差し替える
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

function setup({ points = 100, subPoints = 0, activePlan = subPoints > 0 } = {}) {
  const DB = d1();
  DB.raw.prepare("INSERT INTO users (id, points, sub_points, created_at) VALUES (?, ?, ?, ?)").run("apple:a", points, subPoints, "2026-06-01");
  DB.raw.prepare("INSERT INTO users (id, points, created_at) VALUES (?, ?, ?)").run("apple:b", 100, "2026-06-01");
  if (activePlan) addPlan(DB, Date.now() + 86400000);
  return { DB, SESSION_SECRET, APPLE_AUDIENCE: BUNDLE_ID, OPENAI_API_KEY: "sk-test" };
}

function addPlan(DB, expiresAt) {
  DB.raw.prepare(
    "INSERT INTO subscriptions (original_transaction_id, user_id, product_id, plan, expires_at, environment, revoked, updated_at) VALUES (?, ?, ?, ?, ?, ?, 0, ?)"
  ).run("t1", "apple:a", "com.yuyaogawa6960.videomania.standard.month", "standard", expiresAt, "Production", "2026-06-01");
}

/** index.js と同じ形のセッショントークン(vm1.<中身>.<HMAC-SHA256>) */
async function sessionToken(userID, seconds = 3600) {
  const body = Buffer.from(JSON.stringify({ sub: userID, exp: Math.floor(Date.now() / 1000) + seconds })).toString("base64url");
  const key = await crypto.subtle.importKey("raw", new TextEncoder().encode(SESSION_SECRET), { name: "HMAC", hash: "SHA-256" }, false, ["sign"]);
  const signature = await crypto.subtle.sign("HMAC", key, new TextEncoder().encode(body));
  return "vm1." + body + "." + Buffer.from(signature).toString("base64url");
}

async function call(env, method, path, { body, user = "apple:a", token, extraHeaders } = {}) {
  const headers = { authorization: "Bearer " + (token || (await sessionToken(user))), ...(extraHeaders || {}) };
  let payload;
  if (body instanceof FormData) {
    payload = body;
  } else if (body !== undefined) {
    headers["content-type"] = "application/json";
    payload = JSON.stringify(body);
  }
  const response = await worker.fetch(new Request("https://videomania.test" + path, { method, headers, body: payload }), env);
  const text = await response.text();
  let json = null;
  try {
    json = JSON.parse(text);
  } catch (_) {}
  return { status: response.status, body: json, headers: response.headers };
}

function row(env, id = "apple:a") {
  return { ...env.DB.raw.prepare("SELECT points, sub_points, transcribe_carry FROM users WHERE id = ?").get(id) };
}

// ---------------------------------------------------------------------
// 試用の返金
// ---------------------------------------------------------------------

test("試用は trialID を返し、1 回だけ返せる(プランの分はプランの分に戻る)", async () => {
  const env = setup({ points: 100, subPoints: 30 });
  const spent = await call(env, "POST", "/v1/points/feature", { body: { feature: "ai.fillerCut" } });
  assert.equal(spent.status, 200);
  assert.equal(spent.body.points, 50);
  assert.equal(typeof spent.body.trialID, "string");
  assert.deepEqual({ points: row(env).points, sub: row(env).sub_points }, { points: 50, sub: 0 });

  // ほかの人は返せない
  const other = await call(env, "POST", "/v1/points/feature/refund", { body: { trialID: spent.body.trialID }, user: "apple:b" });
  assert.equal(other.status, 404);

  const back = await call(env, "POST", "/v1/points/feature/refund", { body: { trialID: spent.body.trialID } });
  assert.equal(back.status, 200);
  assert.equal(back.body.refunded, 50);
  assert.deepEqual({ points: row(env).points, sub: row(env).sub_points }, { points: 100, sub: 30 });

  const again = await call(env, "POST", "/v1/points/feature/refund", { body: { trialID: spent.body.trialID } });
  assert.equal(again.body.refunded, 0);
  assert.equal(row(env).points, 100);
});

test("試用を返せるのは決まった時間のうちだけ", async () => {
  const env = setup();
  const spent = await call(env, "POST", "/v1/points/feature", { body: { feature: "motion.bgRemoval" } });
  env.DB.raw.prepare("UPDATE feature_trials SET created_at = ? WHERE id = ?").run(new Date(Date.now() - 7 * 3600 * 1000).toISOString(), spent.body.trialID);
  const late = await call(env, "POST", "/v1/points/feature/refund", { body: { trialID: spent.body.trialID } });
  assert.equal(late.status, 409);
  assert.equal(row(env).points, 50);
});

// ---------------------------------------------------------------------
// クラウド文字起こし
// ---------------------------------------------------------------------

/** moov → mvhd(version 0)に長さを書いた m4a のような中身 */
function fakeM4A(seconds, padding = 2000) {
  const timescale = 1000;
  const mvhd = Buffer.alloc(8 + 100);
  mvhd.writeUInt32BE(mvhd.length, 0);
  mvhd.write("mvhd", 4, "latin1");
  mvhd.writeUInt32BE(timescale, 8 + 12);
  mvhd.writeUInt32BE(Math.round(seconds * timescale), 8 + 16);
  const moov = Buffer.concat([Buffer.alloc(8), mvhd]);
  moov.writeUInt32BE(moov.length, 0);
  moov.write("moov", 4, "latin1");
  const ftyp = Buffer.alloc(16);
  ftyp.writeUInt32BE(16, 0);
  ftyp.write("ftypM4A ", 4, "latin1");
  const mdat = Buffer.alloc(8 + padding);
  mdat.writeUInt32BE(mdat.length, 0);
  mdat.write("mdat", 4, "latin1");
  return Buffer.concat([ftyp, mdat, moov]);
}

function transcribeForm(seconds, extra = {}) {
  const form = new FormData();
  form.append("model", "whisper-1");
  form.append("language", "ja");
  form.append("response_format", "text");
  form.append("timestamp_granularities[]", "word");
  form.append("n", "5");
  for (const [k, v] of Object.entries(extra)) form.append(k, v);
  form.append("file", new File([fakeM4A(seconds)], "audio.m4a", { type: "audio/m4a" }));
  return form;
}

/** OpenAI の文字起こしの代わり。返す duration は音声の長さどおり。送られた本文を sent に残す */
function mockTranscriptions(sent, { duration } = {}) {
  globalThis.fetch = async (url, init) => {
    assert.match(String(url), /\/v1\/audio\/transcriptions$/);
    const form = init.body;
    sent.push(form);
    const file = form.get("file");
    const bytes = new Uint8Array(await file.arrayBuffer());
    const view = new DataView(bytes.buffer, bytes.byteOffset, bytes.byteLength);
    // fakeM4A の mvhd の位置から長さを読む
    const seconds = duration ?? view.getUint32(bytes.length - 100 + 16) / 1000;
    return new Response(JSON.stringify({ text: "こんにちは", duration: seconds }), { status: 200, headers: { "content-type": "application/json" } });
  };
}

test("文字起こしは秒で数え、6 秒 × 10 本でも 1 分ぶん(10pt)だけ引く", async () => {
  const env = setup({ points: 100 });
  const sent = [];
  mockTranscriptions(sent);
  for (let i = 0; i < 10; i++) {
    const result = await call(env, "POST", "/v1/audio/transcriptions", { body: transcribeForm(6) });
    assert.equal(result.status, 200);
  }
  assert.equal(row(env).points, 90);
  assert.equal(row(env).transcribe_carry, 0);
});

test("4 秒 × 10 本(40 秒)は 6pt で、余りの 4 秒は次に持ち越す", async () => {
  const env = setup({ points: 100 });
  const sent = [];
  mockTranscriptions(sent);
  for (let i = 0; i < 10; i++) await call(env, "POST", "/v1/audio/transcriptions", { body: transcribeForm(4) });
  assert.equal(row(env).points, 94);
  assert.equal(row(env).transcribe_carry, 4);
});

test("OpenAI に渡す文字起こしの項目はサーバーで決める(whisper-1 は verbose_json、知らない項目は捨てる)", async () => {
  const env = setup({ points: 100 });
  const sent = [];
  mockTranscriptions(sent);
  await call(env, "POST", "/v1/audio/transcriptions", { body: transcribeForm(30, { temperature: "0" }) });
  const form = sent[0];
  assert.equal(form.get("response_format"), "verbose_json");
  assert.equal(form.get("model"), "whisper-1");
  assert.equal(form.get("language"), "ja");
  assert.equal(form.get("n"), null);
  assert.deepEqual(form.getAll("timestamp_granularities[]"), ["word"]);
  assert.equal(row(env).points, 95);
});

test("長さが返らなかったら、確保した分をそのまま使う(音声ファイルに書かれた長さ・アプリが伝える秒数では精算しない)", async () => {
  const env = setup({ points: 100 });
  globalThis.fetch = async () => new Response(JSON.stringify({ text: "hello" }), { status: 200 });
  // 4 秒 × 3 本: 長さが返れば 12 秒 = 2pt。返らないので、1 本ごとに確保した 1pt をそのまま使う(端数も持ち越さない)
  for (let i = 0; i < 3; i++) {
    const result = await call(env, "POST", "/v1/audio/transcriptions", { body: transcribeForm(4) });
    assert.equal(result.status, 200);
  }
  assert.deepEqual({ points: row(env).points, carry: row(env).transcribe_carry }, { points: 97, carry: 0 });

  // 2 分の音声は、確保した 20pt のまま(戻さない)
  const long = await call(env, "POST", "/v1/audio/transcriptions", { body: transcribeForm(120) });
  assert.equal(long.status, 200);
  assert.deepEqual({ points: row(env).points, carry: row(env).transcribe_carry }, { points: 77, carry: 0 });
});

test("duration が無くても、usage に秒数(type: duration)があればその長さで精算する", async () => {
  const env = setup({ points: 100 });
  globalThis.fetch = async () => new Response(JSON.stringify({ text: "hello", usage: { type: "duration", seconds: 30 } }), { status: 200 });
  const result = await call(env, "POST", "/v1/audio/transcriptions", { body: transcribeForm(120) });
  assert.equal(result.status, 200);
  assert.equal(row(env).points, 95); // 20pt を確保して、30 秒 = 5pt で精算
});

/** language と prompt だけを付けた送信内容(モデルを選んで送る) */
function plainTranscribeForm(model, seconds) {
  const form = new FormData();
  form.append("model", model);
  form.append("language", "ja");
  form.append("prompt", "こんにちは。");
  form.append("file", new File([fakeM4A(seconds)], "audio.m4a", { type: "audio/m4a" }));
  return form;
}

test("本文だけの文字起こしのモデル(gpt-4o-transcribe・gpt-4o-mini-transcribe・gpt-transcribe)は受け付けない", async () => {
  for (const model of ["gpt-4o-transcribe", "gpt-4o-mini-transcribe", "gpt-transcribe"]) {
    const env = setup({ points: 100 });
    let called = false;
    globalThis.fetch = async () => {
      called = true;
      return new Response(JSON.stringify({ text: "hello" }), { status: 200 });
    };
    const result = await call(env, "POST", "/v1/audio/transcriptions", { body: plainTranscribeForm(model, 120) });
    assert.equal(result.status, 400, model);
    assert.equal(result.body.error.code, "bad_model", model);
    assert.equal(called, false, model);
    assert.equal(row(env).points, 100, model);
  }
});

test("時刻が要るモデル(whisper-1・gpt-4o-transcribe-diarize)は読み替えない", async () => {
  for (const [model, format] of [["whisper-1", "verbose_json"], ["gpt-4o-transcribe-diarize", "diarized_json"]]) {
    const env = setup({ points: 100 });
    const sent = [];
    globalThis.fetch = async (url, init) => {
      sent.push(init.body);
      return new Response(JSON.stringify({ error: { message: "boom" } }), { status: 404 });
    };
    const result = await call(env, "POST", "/v1/audio/transcriptions", { body: plainTranscribeForm(model, 60) });
    assert.equal(result.status, 404);
    assert.deepEqual(sent.map((f) => f.get("model")), [model]);
    assert.equal(sent[0].get("response_format"), format);
    assert.equal(row(env).points, 100);
  }
});

test("ポイントが足りなければ 402 で、OpenAI には送らない", async () => {
  const env = setup({ points: 5 });
  let called = false;
  globalThis.fetch = async () => {
    called = true;
    return new Response("{}", { status: 200 });
  };
  const result = await call(env, "POST", "/v1/audio/transcriptions", { body: transcribeForm(120) });
  assert.equal(result.status, 402);
  assert.equal(called, false);
  assert.equal(row(env).points, 5);
});

// ---------------------------------------------------------------------
// 送り直しの印(x-vm-request-id)
// ---------------------------------------------------------------------

const REQUEST_ID = "0123456789abcdef0123456789abcdef";

/** アプリと同じように、決まった boundary で multipart を組み立てる(FormData は要求ごとに boundary が変わり、同じ本文にならない)。
 *  アプリは boundary の中の ID を x-vm-request-id に使う(CloudTranscriber.makeUploadRequest) */
function rawPiece(seconds, id = REQUEST_ID) {
  const boundary = "VideoManiaBoundary" + id;
  const head =
    `--${boundary}\r\nContent-Disposition: form-data; name="model"\r\n\r\nwhisper-1\r\n` +
    `--${boundary}\r\nContent-Disposition: form-data; name="file"; filename="audio.m4a"\r\nContent-Type: audio/m4a\r\n\r\n`;
  const data = Buffer.concat([Buffer.from(head, "utf8"), fakeM4A(seconds), Buffer.from(`\r\n--${boundary}--\r\n`, "utf8")]);
  return { id, contentType: "multipart/form-data; boundary=" + boundary, data };
}

/** ピースを送る(id が null なら印を付けない = 古いアプリ)。返すのは HTTP の状態 */
async function sendPiece(env, piece, { user = "apple:a", id = piece.id } = {}) {
  const headers = { authorization: "Bearer " + (await sessionToken(user)), "content-type": piece.contentType };
  if (id) headers["x-vm-request-id"] = id;
  const response = await worker.fetch(
    new Request("https://videomania.test/v1/audio/transcriptions", { method: "POST", headers, body: piece.data }),
    env
  );
  await response.text();
  return response.status;
}

test("文字起こしの送り直し(同じ印・同じ本文)は 2 回までポイントを引かず、3 回目からは今までどおり引く", async () => {
  const env = setup({ points: 100 });
  const sent = [];
  mockTranscriptions(sent);
  const piece = rawPiece(60);
  assert.equal(await sendPiece(env, piece), 200);
  assert.equal(row(env).points, 90);
  // 応答が届かなかったアプリが送り直す: 2 回までは引かない(文字起こしはして、結果を返す)
  assert.equal(await sendPiece(env, piece), 200);
  assert.equal(await sendPiece(env, piece), 200);
  assert.equal(sent.length, 3);
  assert.deepEqual({ points: row(env).points, carry: row(env).transcribe_carry }, { points: 90, carry: 0 });
  // 3 回目の送り直しからは引く(何度も送り直して使えない)
  assert.equal(await sendPiece(env, piece), 200);
  assert.equal(row(env).points, 80);
  assert.equal(await sendPiece(env, piece), 200);
  assert.equal(row(env).points, 70);
});

test("印が無い要求・本文が違う要求・ほかの利用者の要求は、今までどおり引く", async () => {
  const env = setup({ points: 100 });
  const sent = [];
  mockTranscriptions(sent);
  const piece = rawPiece(60);
  // 印が無い(古いアプリ): 毎回引く
  assert.equal(await sendPiece(env, piece, { id: null }), 200);
  assert.equal(await sendPiece(env, piece, { id: null }), 200);
  assert.equal(row(env).points, 80);
  // 印を付けた 1 回目は引く(印の無い要求は覚えていない)
  assert.equal(await sendPiece(env, piece), 200);
  assert.equal(row(env).points, 70);
  // 同じ印でも本文が違えば、別の要求として引く
  assert.equal(await sendPiece(env, rawPiece(30)), 200);
  assert.equal(row(env).points, 65);
  // ほかの利用者が同じ印・同じ本文を送っても、その人の分は引く
  assert.equal(await sendPiece(env, piece, { user: "apple:b" }), 200);
  assert.equal(row(env, "apple:b").points, 90);
  assert.equal(row(env).points, 65);
  // 形の合わない印(短すぎる・記号入り)は無いものとして扱う
  assert.equal(await sendPiece(env, piece, { id: "short" }), 200);
  assert.equal(await sendPiece(env, piece, { id: "bad id; DROP TABLE users" }), 200);
  assert.equal(row(env).points, 45);
});

test("失敗してポイントを戻した要求の送り直しは、もう一度引く。引いていない送り直しが失敗しても、ポイントは戻さない", async () => {
  const env = setup({ points: 100 });
  let fail = true;
  globalThis.fetch = async () =>
    fail
      ? new Response(JSON.stringify({ error: { message: "boom" } }), { status: 500 })
      : new Response(JSON.stringify({ text: "こんにちは", duration: 60 }), { status: 200 });
  const piece = rawPiece(60);
  // 1 回目は OpenAI の失敗: 確保した分をすべて戻す(印も消す)
  assert.equal(await sendPiece(env, piece), 500);
  assert.equal(row(env).points, 100);
  // 送り直しはもう一度確保する(戻したのに無料にはならない)
  fail = false;
  assert.equal(await sendPiece(env, piece), 200);
  assert.equal(row(env).points, 90);
  // 次の送り直し(引かない)が失敗しても、戻すポイントは無い(増えない)
  fail = true;
  assert.equal(await sendPiece(env, piece), 500);
  assert.equal(row(env).points, 90);
  fail = false;
  assert.equal(await sendPiece(env, piece), 200);
  assert.equal(row(env).points, 90);
});

test("送り直しでポイントを引かないのは 1 時間のうちだけ。過ぎたら引いて、そこから数え直す", async () => {
  const env = setup({ points: 100 });
  const sent = [];
  mockTranscriptions(sent);
  const piece = rawPiece(60);
  assert.equal(await sendPiece(env, piece), 200);
  assert.equal(row(env).points, 90);
  const earlier = Date.now;
  Date.now = () => earlier() + 61 * 60 * 1000;
  assert.equal(await sendPiece(env, piece), 200);
  assert.equal(row(env).points, 80);
  assert.equal(await sendPiece(env, piece), 200);
  assert.equal(row(env).points, 80);
});

test("送り直しの記録(charged_requests)を使えなくても、文字起こしは止めない(今までどおり引く)", async () => {
  const env = setup({ points: 100 });
  const sent = [];
  mockTranscriptions(sent);
  env.DB.raw.exec("DROP TABLE charged_requests");
  const piece = rawPiece(60);
  assert.equal(await sendPiece(env, piece), 200);
  assert.equal(row(env).points, 90);
  assert.equal(await sendPiece(env, piece), 200);
  // 表を作り直せたら(この isolate で最初の要求)引かず、作り直せなければ今までどおり引く
  assert.ok([80, 90].includes(row(env).points));
});

// ---------------------------------------------------------------------
// チャット
// ---------------------------------------------------------------------

test("チャットは許可した項目だけを渡し、すべてのロールの文を確かめる", async () => {
  const env = setup({ points: 100 });
  let moderated = null;
  let payload = null;
  globalThis.fetch = async (url, init) => {
    const body = JSON.parse(init.body);
    if (String(url).endsWith("/v1/moderations")) {
      moderated = body.input;
      return new Response(JSON.stringify({ results: [{ flagged: false }] }), { status: 200 });
    }
    payload = body;
    return new Response(JSON.stringify({ choices: [{ message: { content: "{}" } }] }), { status: 200 });
  };
  const result = await call(env, "POST", "/v1/chat/completions", {
    body: {
      model: "gpt-4o", n: 128, max_tokens: "abc", tools: [{ type: "function" }], logprobs: true,
      temperature: 0.2, response_format: { type: "json_object" },
      messages: [{ role: "system", content: "SYSTEM-TEXT" }, { role: "user", content: [{ type: "text", text: "USER-TEXT" }] }],
    },
  });
  assert.equal(result.status, 200);
  // まず後継のモデル(gpt-6-luna)に、そのモデルの項目で送る(system → developer、max_completion_tokens、reasoning_effort: none)
  assert.deepEqual(Object.keys(payload).sort(), ["max_completion_tokens", "messages", "model", "reasoning_effort", "response_format", "stream", "temperature"]);
  assert.equal(payload.model, "gpt-6-luna");
  assert.equal(payload.reasoning_effort, "none");
  assert.equal(payload.max_completion_tokens, 4000);
  assert.equal(payload.temperature, 0.2);
  assert.deepEqual(payload.response_format, { type: "json_object" });
  assert.deepEqual(payload.messages, [{ role: "developer", content: "SYSTEM-TEXT" }, { role: "user", content: "USER-TEXT" }]);
  assert.equal(result.headers.get("x-vm-model"), "gpt-6-luna");
  assert.ok(moderated.join("\n").includes("SYSTEM-TEXT"));
  assert.ok(moderated.join("\n").includes("USER-TEXT"));
  assert.equal(row(env).points, 80);
});

/** OpenAI のチャットの代わり。モデルごとの応答(respond(model) → Response)を返し、送られた本文を sent に残す */
function mockChat(sent, respond) {
  globalThis.fetch = async (url, init) => {
    if (String(url).endsWith("/v1/moderations")) return new Response(JSON.stringify({ results: [{ flagged: false }] }), { status: 200 });
    assert.match(String(url), /\/v1\/chat\/completions$/);
    const body = JSON.parse(init.body);
    sent.push(body);
    return respond(body.model);
  };
}

const chatOK = (content = "{}") => new Response(JSON.stringify({ choices: [{ message: { content } }] }), { status: 200 });
const chatError = (status) => new Response(JSON.stringify({ error: { message: "boom", code: "x" } }), { status });
const chatBody = {
  temperature: 0.2, response_format: { type: "json_object" },
  messages: [{ role: "system", content: "SYSTEM-TEXT" }, { role: "user", content: "USER-TEXT" }],
};

test("後継のモデルがエラーなら元のモデル(gpt-4o-mini)で 1 回やり直し、ポイントは 1 回分だけ引く", async () => {
  const env = setup({ points: 100 });
  const sent = [];
  mockChat(sent, (model) => (model === "gpt-6-luna" ? chatError(400) : chatOK('{"items":[]}')));
  const result = await call(env, "POST", "/v1/chat/completions", { body: chatBody });
  assert.equal(result.status, 200);
  assert.deepEqual(sent.map((p) => p.model), ["gpt-6-luna", "gpt-4o-mini"]);
  // 元のモデルには、今までと同じ項目で送る
  assert.deepEqual(Object.keys(sent[1]).sort(), ["max_tokens", "messages", "model", "n", "response_format", "stream", "temperature"]);
  assert.equal(sent[1].n, 1);
  assert.equal(sent[1].max_tokens, 4000);
  assert.deepEqual(sent[1].messages, [{ role: "system", content: "SYSTEM-TEXT" }, { role: "user", content: "USER-TEXT" }]);
  assert.equal(result.body.choices[0].message.content, '{"items":[]}');
  assert.equal(result.headers.get("x-vm-model"), "gpt-4o-mini");
  assert.equal(row(env).points, 80);
  const ledger = env.DB.raw.prepare("SELECT COUNT(*) AS n FROM ledger WHERE user_id = ?").get("apple:a");
  assert.equal(ledger.n, 1);
});

test("後継のモデルの応答が使えない(空・JSON でない)ときも、元のモデルでやり直す", async () => {
  for (const bad of ["", "これは JSON ではありません"]) {
    const env = setup({ points: 100 });
    const sent = [];
    mockChat(sent, (model) => (model === "gpt-6-luna" ? chatOK(bad) : chatOK('{"ok":true}')));
    const result = await call(env, "POST", "/v1/chat/completions", { body: chatBody });
    assert.equal(result.status, 200);
    assert.deepEqual(sent.map((p) => p.model), ["gpt-6-luna", "gpt-4o-mini"]);
    assert.equal(result.body.choices[0].message.content, '{"ok":true}');
    assert.equal(row(env).points, 80);
  }
});

test("後継も元のモデルも失敗したら、返すポイントは 1 回分だけ(元のモデルの応答を返す)", async () => {
  const env = setup({ points: 100, subPoints: 50 });
  const sent = [];
  mockChat(sent, (model) => chatError(model === "gpt-6-luna" ? 400 : 503));
  const result = await call(env, "POST", "/v1/chat/completions", { body: chatBody });
  assert.equal(result.status, 503);
  assert.equal(sent.length, 2);
  assert.deepEqual({ points: row(env).points, sub: row(env).sub_points }, { points: 100, sub: 50 });
});

test("サーバーのキーの問題(401)は、元のモデルでやり直さない", async () => {
  const env = setup({ points: 100 });
  const sent = [];
  mockChat(sent, () => chatError(401));
  const result = await call(env, "POST", "/v1/chat/completions", { body: chatBody });
  assert.equal(result.status, 502);
  assert.equal(result.body.error.code, "upstream_auth");
  assert.equal(sent.length, 1);
  assert.equal(row(env).points, 100);
});

test("OPENAI_SUCCESSORS が 0 なら、元のモデルだけを今までどおり使う", async () => {
  const env = { ...setup({ points: 100 }), OPENAI_SUCCESSORS: "0" };
  const sent = [];
  mockChat(sent, () => chatOK());
  const result = await call(env, "POST", "/v1/chat/completions", { body: chatBody });
  assert.equal(result.status, 200);
  assert.deepEqual(sent.map((p) => p.model), ["gpt-4o-mini"]);
  assert.deepEqual(Object.keys(sent[0]).sort(), ["max_tokens", "messages", "model", "n", "response_format", "stream", "temperature"]);
  assert.equal(result.headers.get("x-vm-model"), "gpt-4o-mini");
});

test("OPENAI_SUCCESSORS が test なら、TestFlight 版の要求(x-vm-test-build: 1)だけ後継を先に試す", async () => {
  // App Store 版(印なし): 元のモデルだけを今までどおり使う
  {
    const env = { ...setup({ points: 100 }), OPENAI_SUCCESSORS: "test" };
    const sent = [];
    mockChat(sent, () => chatOK());
    const result = await call(env, "POST", "/v1/chat/completions", { body: chatBody });
    assert.equal(result.status, 200);
    assert.deepEqual(sent.map((p) => p.model), ["gpt-4o-mini"]);
    assert.equal(result.headers.get("x-vm-model"), "gpt-4o-mini");
  }
  // TestFlight 版(印あり): 後継を先に試し、使えなければ元のモデルでやり直す
  {
    const env = { ...setup({ points: 100 }), OPENAI_SUCCESSORS: "test" };
    const sent = [];
    mockChat(sent, (model) => (model === "gpt-6-luna" ? chatError(400) : chatOK('{"ok":true}')));
    const result = await call(env, "POST", "/v1/chat/completions", { body: chatBody, extraHeaders: { "x-vm-test-build": "1" } });
    assert.equal(result.status, 200);
    assert.deepEqual(sent.map((p) => p.model), ["gpt-6-luna", "gpt-4o-mini"]);
    assert.equal(row(env).points, 80);
  }
  {
    const env = { ...setup({ points: 100 }), OPENAI_SUCCESSORS: "test" };
    const sent = [];
    mockChat(sent, () => chatOK('{"ok":true}'));
    const result = await call(env, "POST", "/v1/chat/completions", { body: chatBody, extraHeaders: { "x-vm-test-build": "1" } });
    assert.equal(result.status, 200);
    assert.deepEqual(sent.map((p) => p.model), ["gpt-6-luna"]);
    assert.equal(result.headers.get("x-vm-model"), "gpt-6-luna");
  }
});

test("元のモデルの終了日(2027-01-14)の後は後継だけを使い、やり直さない", async () => {
  Date.now = () => Date.UTC(2027, 0, 20);
  // 終了日の後は、読み替えを止める設定(0)でも後継を使う(元のモデルはもう無い)
  for (const flag of ["1", "0"]) {
    const env = { ...setup({ points: 100 }), OPENAI_SUCCESSORS: flag };
    const sent = [];
    mockChat(sent, () => chatError(500));
    const result = await call(env, "POST", "/v1/chat/completions", { body: chatBody });
    assert.equal(result.status, 500);
    assert.deepEqual(sent.map((p) => p.model), ["gpt-6-luna"]);
    assert.equal(row(env).points, 100);
  }
});

test("読み上げ: 読みの確認は後継 → 元のモデルの順に試し、声は今までどおり gpt-4o-mini-tts で作る", async () => {
  const env = setup({ points: 100 });
  const chatModels = [];
  let speechPayload = null;
  globalThis.fetch = async (url, init) => {
    const body = JSON.parse(init.body);
    if (String(url).endsWith("/v1/moderations")) return new Response(JSON.stringify({ results: [{ flagged: false }] }), { status: 200 });
    if (String(url).endsWith("/v1/chat/completions")) {
      chatModels.push(body.model);
      if (body.model === "gpt-6-luna") return chatError(500);
      return chatOK(JSON.stringify({ words: [{ word: "家系", reading: "いえけい" }] }));
    }
    assert.match(String(url), /\/v1\/audio\/speech$/);
    speechPayload = body;
    return new Response(new Uint8Array(200), { status: 200 });
  };
  const result = await call(env, "POST", "/v1/audio/speech", { body: { input: "家系ラーメンを食べた", voice: "alloy" } });
  assert.equal(result.status, 200);
  assert.deepEqual(chatModels, ["gpt-6-luna", "gpt-4o-mini"]);
  assert.equal(speechPayload.model, "gpt-4o-mini-tts");
  assert.equal(speechPayload.input, "いえけいラーメンを食べた");
  assert.equal(row(env).points, 99); // 10 文字 = 1pt(読みの確認は追加のポイントなし)
});

test("画像や知らないロールは受け付けず、ポイントも引かない", async () => {
  const env = setup({ points: 100 });
  globalThis.fetch = async () => new Response(JSON.stringify({ results: [] }), { status: 200 });
  for (const messages of [
    [{ role: "user", content: [{ type: "image_url", image_url: { url: "https://example.com/a.png" } }] }],
    [{ role: "tool", content: "x" }],
    [],
    [{ role: "user", content: "x".repeat(60001) }],
  ]) {
    const result = await call(env, "POST", "/v1/chat/completions", { body: { messages } });
    assert.equal(result.status, 400);
  }
  assert.equal(row(env).points, 100);
});

test("AI の失敗で返すポイントは、引いたときと同じくプランの分に戻る", async () => {
  const env = setup({ points: 100, subPoints: 50 });
  globalThis.fetch = async (url) => {
    if (String(url).endsWith("/v1/moderations")) return new Response(JSON.stringify({ results: [{ flagged: false }] }), { status: 200 });
    return new Response(JSON.stringify({ error: { message: "boom" } }), { status: 500 });
  };
  const result = await call(env, "POST", "/v1/chat/completions", { body: { messages: [{ role: "user", content: "hi" }] } });
  assert.equal(result.status, 500);
  assert.deepEqual({ points: row(env).points, sub: row(env).sub_points }, { points: 100, sub: 50 });
});

test("チャットの送り直し(同じ x-vm-request-id・同じ本文)はポイントを引かない。本文が違う・印が無いときは引く", async () => {
  const env = setup({ points: 100, subPoints: 50 });
  const sent = [];
  let fail = false;
  mockChat(sent, () => (fail ? chatError(500) : chatOK('{"items":[]}')));
  // アプリ(SubtitlePolisher)はバッチごとに UUID を作り、送り直しでは同じ値を付ける
  const marked = { "x-vm-request-id": "8E0F4A52-6C1B-4D39-9A7E-2B5C1D3F4A60" };
  const first = await call(env, "POST", "/v1/chat/completions", { body: chatBody, extraHeaders: marked });
  assert.equal(first.status, 200);
  assert.deepEqual({ points: row(env).points, sub: row(env).sub_points }, { points: 80, sub: 30 });
  // 送り直し: 引かない(答えは作って返す)。失敗しても、戻すポイントは無い
  const again = await call(env, "POST", "/v1/chat/completions", { body: chatBody, extraHeaders: marked });
  assert.equal(again.status, 200);
  fail = true;
  const failed = await call(env, "POST", "/v1/chat/completions", { body: chatBody, extraHeaders: marked });
  assert.equal(failed.status, 500);
  fail = false;
  assert.deepEqual({ points: row(env).points, sub: row(env).sub_points }, { points: 80, sub: 30 });
  // 同じ印でも本文が違えば引く
  const other = await call(env, "POST", "/v1/chat/completions", { body: { ...chatBody, temperature: 0.3 }, extraHeaders: marked });
  assert.equal(other.status, 200);
  assert.equal(row(env).points, 60);
  // 印が無い(今までのアプリ・ほかの機能)ときは毎回引く
  await call(env, "POST", "/v1/chat/completions", { body: chatBody });
  await call(env, "POST", "/v1/chat/completions", { body: chatBody });
  assert.equal(row(env).points, 20);
});

test("チャットが失敗してポイントを戻したら、同じ印の送り直しはもう一度引く(プランの分はプランの分に戻る)", async () => {
  const env = setup({ points: 100, subPoints: 50 });
  const sent = [];
  let fail = true;
  mockChat(sent, () => (fail ? chatError(500) : chatOK('{"items":[]}')));
  const marked = { "x-vm-request-id": "8E0F4A52-6C1B-4D39-9A7E-2B5C1D3F4A60" };
  const failed = await call(env, "POST", "/v1/chat/completions", { body: chatBody, extraHeaders: marked });
  assert.equal(failed.status, 500);
  assert.deepEqual({ points: row(env).points, sub: row(env).sub_points }, { points: 100, sub: 50 });
  fail = false;
  const again = await call(env, "POST", "/v1/chat/completions", { body: chatBody, extraHeaders: marked });
  assert.equal(again.status, 200);
  assert.deepEqual({ points: row(env).points, sub: row(env).sub_points }, { points: 80, sub: 30 });
});

test("チャットの応答が途中で切れて読めないときは、ポイントを戻して印を付ける(プランの分はプランの分に戻る)", async () => {
  for (const cut of ['{"items":[{"i":0,"t":"こんにちは"},{"i":1,"t":"きょう', ""]) {
    const env = setup({ points: 100, subPoints: 50 });
    const sent = [];
    mockChat(sent, () => chatOK(cut));
    const marked = { "x-vm-request-id": "8E0F4A52-6C1B-4D39-9A7E-2B5C1D3F4A60" };
    const result = await call(env, "POST", "/v1/chat/completions", { body: chatBody, extraHeaders: marked });
    // 届いた文はそのまま返す(アプリが、終わりまで書けている行だけを拾う)
    assert.equal(result.status, 200);
    assert.equal(result.body.choices[0].message.content, cut);
    assert.equal(result.headers.get("x-vm-refunded"), "1");
    assert.equal(result.headers.get("x-vm-points"), "100");
    assert.deepEqual({ points: row(env).points, sub: row(env).sub_points }, { points: 100, sub: 50 });
    // 次に読める応答が来たら、いつもどおり 1 回分を引く
    mockChat(sent, () => chatOK('{"items":[{"i":0,"t":"こんにちは"}]}'));
    const again = await call(env, "POST", "/v1/chat/completions", { body: chatBody, extraHeaders: marked });
    assert.equal(again.headers.get("x-vm-refunded"), null);
    assert.deepEqual({ points: row(env).points, sub: row(env).sub_points }, { points: 80, sub: 30 });
  }
});

test("読めない応答のポイントを戻すのは 1 人 1 時間に 20 回まで(その先は今までどおり引く。JSON を頼んでいない文は対象外)", async () => {
  const env = setup({ points: 1000 });
  const sent = [];
  mockChat(sent, () => chatOK("途中で切れた {"));
  for (let i = 0; i < 20; i++) {
    const result = await call(env, "POST", "/v1/chat/completions", { body: chatBody });
    assert.equal(result.headers.get("x-vm-refunded"), "1");
  }
  assert.equal(row(env).points, 1000);
  const over = await call(env, "POST", "/v1/chat/completions", { body: chatBody });
  assert.equal(over.headers.get("x-vm-refunded"), null);
  assert.equal(row(env).points, 980);
  // JSON を頼んでいないときは、JSON でなくても使える応答
  const other = setup({ points: 100 });
  const plain = await call(other, "POST", "/v1/chat/completions", { body: { messages: chatBody.messages } });
  assert.equal(plain.headers.get("x-vm-refunded"), null);
  assert.equal(row(other).points, 80);
});

// ---------------------------------------------------------------------
// プランのポイントの期限切れ
// ---------------------------------------------------------------------

test("期限が切れて猶予も過ぎたプランのポイントは、使う前に消える(無料のポイントは残る)", async () => {
  const env = setup({ points: 130, subPoints: 100, activePlan: false });
  addPlan(env.DB, Date.now() - 29 * 86400000);
  globalThis.fetch = async () => new Response(JSON.stringify({ results: [{ flagged: false }] }), { status: 200 });
  const result = await call(env, "POST", "/v1/points/feature", { body: { feature: "ai.editCheck" } });
  assert.equal(result.status, 402); // 残り 30pt だけ
  assert.deepEqual({ points: row(env).points, sub: row(env).sub_points }, { points: 30, sub: 0 });
});

test("請求の猶予期間のうち(期限から 28 日以内)はプランのポイントを残す", async () => {
  const env = setup({ points: 130, subPoints: 100, activePlan: false });
  addPlan(env.DB, Date.now() - 3 * 86400000);
  const me = await call(env, "GET", "/v1/me");
  assert.equal(me.body.points, 130);
});

// ---------------------------------------------------------------------
// /v1/me
// ---------------------------------------------------------------------

test("/v1/me は期限が近いセッションに新しいトークンを返し、リワード広告の ID を返す", async () => {
  const env = setup();
  const near = await call(env, "GET", "/v1/me", { token: await sessionToken("apple:a", 3 * 86400) });
  assert.equal(near.status, 200);
  assert.match(near.body.token, /^vm1\./);
  assert.match(near.body.rewardID, /^[0-9a-f]{32}$/);
  assert.notEqual(near.body.rewardID, near.body.id);
  const mapped = env.DB.raw.prepare("SELECT user_id FROM reward_ids WHERE reward_id = ?").get(near.body.rewardID);
  assert.equal(mapped.user_id, "apple:a");
  // 新しいトークンでも使える
  const renewed = await call(env, "GET", "/v1/me", { token: near.body.token });
  assert.equal(renewed.status, 200);
  assert.equal(renewed.body.token, undefined);
  const far = await call(env, "GET", "/v1/me", { token: await sessionToken("apple:a", 20 * 86400) });
  assert.equal(far.body.token, undefined);
});

// ---------------------------------------------------------------------
// はじめてのボーナス
// ---------------------------------------------------------------------

const appleKeys = generateKeyPairSync("rsa", { modulusLength: 2048 });
const appleJWK = { ...appleKeys.publicKey.export({ format: "jwk" }), kid: "test-kid", alg: "RS256", use: "sig" };

function appleIdentityToken(sub) {
  const encode = (value) => Buffer.from(JSON.stringify(value)).toString("base64url");
  const input = encode({ alg: "RS256", kid: "test-kid" }) + "." +
    encode({ iss: "https://appleid.apple.com", aud: BUNDLE_ID, sub, exp: Math.floor(Date.now() / 1000) + 600 });
  return input + "." + sign("sha256", Buffer.from(input), appleKeys.privateKey).toString("base64url");
}

async function signIn(env, sub) {
  globalThis.fetch = async (url) => {
    assert.equal(String(url), "https://appleid.apple.com/auth/keys");
    return new Response(JSON.stringify({ keys: [appleJWK] }), { status: 200 });
  };
  const response = await worker.fetch(new Request("https://videomania.test/v1/auth/apple", {
    method: "POST", headers: { "content-type": "application/json" }, body: JSON.stringify({ identityToken: appleIdentityToken(sub) }),
  }), env);
  globalThis.fetch = realFetch;
  return { status: response.status, body: await response.json() };
}

test("アカウントを削除して作り直しても、はじめてのボーナスと同じ日の毎日ボーナスはもう一度付かない", async () => {
  const env = { DB: d1(), SESSION_SECRET, APPLE_AUDIENCE: BUNDLE_ID };
  const first = await signIn(env, "001");
  assert.equal(first.status, 200);
  assert.equal(first.body.points, 100);
  assert.equal(first.body.signupBonus, 100);
  const daily = await call(env, "POST", "/v1/points/daily", { body: {}, token: first.body.token });
  assert.equal(daily.body.points, 110);

  const deleted = await call(env, "DELETE", "/v1/me", { token: first.body.token });
  assert.equal(deleted.body.deleted, true);
  assert.equal(env.DB.raw.prepare("SELECT COUNT(*) AS n FROM users").get().n, 0);
  // 残るのは元に戻せない印だけ(Apple の ID そのものは残さない)
  const marks = env.DB.raw.prepare("SELECT sub_hash FROM signup_grants").all();
  assert.equal(marks.length, 1);
  assert.ok(!marks[0].sub_hash.includes("001"));

  const again = await signIn(env, "001");
  assert.equal(again.status, 200);
  assert.equal(again.body.points, 0);
  assert.equal(again.body.signupBonus, 0);
  assert.equal(again.body.dailyAvailable, false);

  // ほかの人は今までどおり
  const other = await signIn(env, "002");
  assert.equal(other.body.points, 100);
});

// ---------------------------------------------------------------------
// 使い方の統計
// ---------------------------------------------------------------------

test("TikTok への投稿とカメラの「使う」を統計に残す", async () => {
  const env = setup();
  const response = await worker.fetch(new Request("https://videomania.test/v1/events", {
    method: "POST", headers: { "content-type": "application/json" },
    body: JSON.stringify({
      install: "0123abcd-0000-4000-8000-000000000000",
      events: [{ name: "tiktok_share_start" }, { name: "tiktok_share_done" }, { name: "camera_record_use" }, { name: "unknown_event" }],
    }),
  }), env);
  assert.equal((await response.json()).accepted, 3);
});

/** 使い方の統計を 1 回送る(ログイン不要)。ip は cf-connecting-ip */
async function postEvents(env, install, ip) {
  const response = await worker.fetch(new Request("https://videomania.test/v1/events", {
    method: "POST", headers: { "content-type": "application/json", "cf-connecting-ip": ip },
    body: JSON.stringify({ install, events: [{ name: "app_open" }] }),
  }), env);
  return { status: response.status, body: await response.json() };
}

const eventRows = (env) => env.DB.raw.prepare("SELECT COUNT(*) AS n FROM events").get().n;

test("使い方の統計: 同じ端末からの送信は 1 時間に 240 回まで(次の 1 時間でまた送れる。ほかの端末は止めない)", async () => {
  const env = setup();
  const install = "0123abcd-0000-4000-8000-000000000001";
  const hour = Math.floor(Date.now() / 3600000);
  // 上限の 1 回前まで送ったことにする
  env.DB.raw.prepare("INSERT INTO event_rate (key, hour, n) VALUES (?, ?, ?)").run("install:" + install, hour, 239);
  const last = await postEvents(env, install, "203.0.113.1");
  assert.equal(last.status, 200);
  assert.equal(last.body.accepted, 1);
  const over = await postEvents(env, install, "203.0.113.1");
  assert.equal(over.status, 429);
  assert.equal(over.body.error.code, "rate_limited");
  assert.equal(eventRows(env), 1);

  // ほかの端末(同じ IP)は送れる
  assert.equal((await postEvents(env, "0123abcd-0000-4000-8000-000000000002", "203.0.113.1")).status, 200);

  // 次の 1 時間になれば、また送れる
  const now = Date.now;
  Date.now = () => now() + 3600000;
  assert.equal((await postEvents(env, install, "203.0.113.1")).status, 200);
  assert.equal(eventRows(env), 3);
});

test("使い方の統計: 同じ IP からの送信は、端末の ID を変えても 1 時間に 2400 回まで(IP そのものは保存しない)", async () => {
  const env = setup();
  assert.equal((await postEvents(env, "0123abcd-0000-4000-8000-000000000001", "203.0.113.7")).status, 200);
  const rows = env.DB.raw.prepare("SELECT key, n FROM event_rate WHERE key LIKE 'ip:%'").all();
  assert.equal(rows.length, 1);
  assert.equal(rows[0].n, 1);
  assert.match(rows[0].key, /^ip:[0-9a-f]{32}$/);
  // 上限まで送ったことにする
  env.DB.raw.prepare("UPDATE event_rate SET n = 2400 WHERE key = ?").run(rows[0].key);
  const over = await postEvents(env, "0123abcd-0000-4000-8000-000000000002", "203.0.113.7");
  assert.equal(over.status, 429);
  assert.equal(eventRows(env), 1);
  // ほかの IP は送れる
  assert.equal((await postEvents(env, "0123abcd-0000-4000-8000-000000000002", "203.0.113.8")).status, 200);
});

test("使い方の統計: 回数の記録の表がまだ無い DB でも受け付ける(表は自分で足す)", async () => {
  const env = setup();
  env.DB.raw.exec("DROP TABLE event_rate");
  assert.equal((await postEvents(env, "0123abcd-0000-4000-8000-000000000001", "203.0.113.9")).status, 200);
  assert.equal((await postEvents(env, "0123abcd-0000-4000-8000-000000000001", "203.0.113.9")).status, 200);
  assert.equal(eventRows(env), 2);
});

// ---------------------------------------------------------------------
// 読み上げ: ポイントを確保してから AI を呼ぶ
// ---------------------------------------------------------------------

/** 読み上げの相手(確認・読みの確認・声)の代わり。呼ばれた先を calls に残す。speechStatus は声を作る先の応答 */
function mockSpeechOrder(calls, speechStatus = 200) {
  globalThis.fetch = async (url) => {
    const target = String(url);
    if (target.endsWith("/v1/moderations")) {
      calls.push("moderation");
      return new Response(JSON.stringify({ results: [{ flagged: false }] }), { status: 200 });
    }
    if (target.endsWith("/v1/chat/completions")) {
      calls.push("readings");
      return chatOK(JSON.stringify({ words: [{ word: "家系", reading: "いえけい" }] }));
    }
    if (target.startsWith("https://texttospeech.googleapis.com/")) {
      calls.push("google");
      if (speechStatus !== 200) return new Response(JSON.stringify({ error: { status: "INTERNAL" } }), { status: speechStatus });
      return new Response(JSON.stringify({ audioContent: Buffer.alloc(300, 1).toString("base64") }), { status: 200 });
    }
    assert.match(target, /\/v1\/audio\/speech$/);
    calls.push("speech");
    if (speechStatus !== 200) return new Response(JSON.stringify({ error: { message: "overloaded" } }), { status: speechStatus });
    return new Response(new Uint8Array(200), { status: 200 });
  };
}

const speechCarry = (env) => env.DB.raw.prepare("SELECT speech_carry FROM users WHERE id = ?").get("apple:a").speech_carry;

test("読み上げ: ポイントが足りないときは、読みの確認(有料の AI)も声も呼ばない", async () => {
  for (const provider of [undefined, "google"]) {
    const env = { ...setup({ points: 0 }), GOOGLE_TTS_API_KEY: "g-test" };
    const calls = [];
    mockSpeechOrder(calls);
    const result = await call(env, "POST", "/v1/audio/speech", { body: { input: "家系ラーメンを食べた", voice: "alloy", provider } });
    assert.equal(result.status, 402);
    assert.deepEqual(calls, ["moderation"]);
    assert.equal(row(env).points, 0);
  }
});

test("読み上げ: ポイントを確保してから読みの確認 → 声の順に呼び、声を作れなければポイントも端数も戻す", async () => {
  for (const [provider, voiceCall] of [[undefined, "speech"], ["google", "google"]]) {
    const env = { ...setup({ points: 100, subPoints: 30 }), GOOGLE_TTS_API_KEY: "g-test" };
    const sentence = "家系ラーメンを食べに行きました。"; // 16 文字 = 1pt + 端数 6
    const calls = [];
    mockSpeechOrder(calls, 500);
    const failed = await call(env, "POST", "/v1/audio/speech", { body: { input: sentence, voice: "alloy", provider } });
    assert.equal(failed.status, 500);
    assert.deepEqual(calls, ["moderation", "readings", voiceCall]);
    // プランの分から引いた 1pt はプランの分に戻る。端数は残さない
    assert.deepEqual({ points: row(env).points, sub: row(env).sub_points, carry: speechCarry(env) }, { points: 100, sub: 30, carry: 0 });

    calls.length = 0;
    mockSpeechOrder(calls);
    const made = await call(env, "POST", "/v1/audio/speech", { body: { input: sentence, voice: "alloy", provider } });
    assert.equal(made.status, 200);
    assert.deepEqual(calls, ["moderation", "readings", voiceCall]);
    assert.deepEqual({ points: row(env).points, sub: row(env).sub_points, carry: speechCarry(env) }, { points: 99, sub: 29, carry: 6 });
  }
});

for (const [title, params, expected] of [
  ["初回の手直しなし", { length:"<10s", style:"0" }, { length:"<10s", style:"0" }],
  ["許可した回数だけ保存", { length:"1-3m", style:"1", cut:"3", text:"4", projectID:"private",
      color:"-1", layout:"caption text", volume:[], music:"1000", retry:"1", restore:"2" },
    { length:"1-3m", style:"1", cut:"3", text:"4", retry:"1", restore:"2" }],
  ["区分が不正なら集計しない", { length:"private", style:"yes" }, null],
]) {
  test("手直し統計: " + title, async () => {
    const env = setup();
    const response = await worker.fetch(new Request("https://videomania.test/v1/events", {
      method:"POST", headers:{"content-type":"application/json"},
      body:JSON.stringify({install:"0123abcd-0000-4000-8000-000000000000",
        events:[{name:"edit_correction_summary",params}]}),
    }), env);
    assert.equal((await response.json()).accepted, expected ? 1 : 0);
    const row = env.DB.raw.prepare("SELECT params FROM events WHERE name='edit_correction_summary'").get();
    assert.deepEqual(row ? JSON.parse(row.params) : null, expected);
  });
}
