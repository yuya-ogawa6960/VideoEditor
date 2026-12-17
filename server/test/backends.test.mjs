// OpenAI が終了する読み上げ・時刻つきの文字起こしの「替え先」(src/index.js)のテスト。
//   - 読み上げ: OpenAI の声の名前で来た要求を Google の声(Chirp 3 HD)で読む(OPENAI_VOICE_TO_GOOGLE・GOOGLE_FOR_OPENAI_VOICES)
//   - 文字起こし: whisper-1・diarize を Cloudflare の Whisper(env.AI)に替える(CF_TRANSCRIBE_MODEL・CLOUDFLARE_TRANSCRIBE)
//   - どちらも、終了日の前は TestFlight 版の要求だけ("test")。失敗したら今までどおり OpenAI。ポイントは 1 回分だけ
//   - 使った送り先は ai_backend_log に回数だけ残す(/stats)
// D1 の代わりに Node の SQLite、OpenAI・Google の代わりに fetch の差し替え、Workers AI の代わりに env.AI の差し替えを使う。
// 時計は終了日より前(2026-12-01)から始める(本当の日付が終了日を過ぎても、このテストが落ちてデプロイを止めないように)。
//   実行: cd server && node --test test/*.test.mjs
import { test, beforeEach, afterEach } from "node:test";
import assert from "node:assert/strict";
import { DatabaseSync } from "node:sqlite";
import { readFileSync } from "node:fs";
import worker from "../src/index.js";

const SESSION_SECRET = "test-session-secret";
const realFetch = globalThis.fetch;
const realNow = Date.now;
const TESTFLIGHT = { "x-vm-test-build": "1" };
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

function setup(extra = {}) {
  const DB = d1();
  DB.raw.prepare("INSERT INTO users (id, points, created_at) VALUES (?, ?, ?)").run("apple:a", 100, "2026-06-01");
  return { DB, SESSION_SECRET, APPLE_AUDIENCE: "com.yuyaogawa6960.videomania", OPENAI_API_KEY: "sk-test", ...extra };
}

async function sessionToken(userID) {
  const body = Buffer.from(JSON.stringify({ sub: userID, exp: Math.floor(Date.now() / 1000) + 3600 })).toString("base64url");
  const key = await crypto.subtle.importKey("raw", new TextEncoder().encode(SESSION_SECRET), { name: "HMAC", hash: "SHA-256" }, false, ["sign"]);
  const signature = await crypto.subtle.sign("HMAC", key, new TextEncoder().encode(body));
  return "vm1." + body + "." + Buffer.from(signature).toString("base64url");
}

async function call(env, path, { body, headers: extraHeaders } = {}) {
  const headers = { authorization: "Bearer " + (await sessionToken("apple:a")), ...(extraHeaders || {}) };
  let payload = body;
  if (!(body instanceof FormData)) {
    headers["content-type"] = "application/json";
    payload = JSON.stringify(body);
  }
  const response = await worker.fetch(new Request("https://videomania.test" + path, { method: "POST", headers, body: payload }), env);
  const text = await response.text();
  let json = null;
  try {
    json = JSON.parse(text);
  } catch (_) {}
  return { status: response.status, body: json, headers: response.headers };
}

const user = (env) => env.DB.raw.prepare("SELECT points, speech_carry FROM users WHERE id = ?").get("apple:a");
const points = (env) => user(env).points;
const backendLog = (env) =>
  Object.fromEntries(env.DB.raw.prepare("SELECT name, n, detail FROM ai_backend_log ORDER BY name").all().map((r) => [r.name, { n: r.n, detail: r.detail }]));

// ---------------------------------------------------------------------
// 読み上げ
// ---------------------------------------------------------------------

// 20 文字 = 2pt
const JAPANESE = "こんにちは。今日もよろしくお願いします。";

/** OpenAI(確認・読み上げ)と Google(読み上げ)の代わり。呼ばれた先を calls に残す */
function mockSpeech(calls, { google = "ok", openai = "ok" } = {}) {
  globalThis.fetch = async (url, init) => {
    const target = String(url);
    const body = JSON.parse(init.body);
    if (target.endsWith("/v1/moderations")) return new Response(JSON.stringify({ results: [{ flagged: false }] }), { status: 200 });
    if (target.startsWith("https://texttospeech.googleapis.com/")) {
      calls.push({ to: "google", body });
      if (google === "ok") return new Response(JSON.stringify({ audioContent: Buffer.alloc(300, 1).toString("base64") }), { status: 200 });
      return new Response(
        JSON.stringify({ error: { code: 400, message: "Sentence starting with: \"" + body.input.text.slice(0, 8) + "\" is too long.", status: "INVALID_ARGUMENT" } }),
        { status: 400, headers: { "content-type": "application/json" } }
      );
    }
    assert.match(target, /\/v1\/audio\/speech$/);
    calls.push({ to: "openai", body });
    if (openai === "ok") return new Response(new Uint8Array(200), { status: 200 });
    if (openai === "down") return new Response(JSON.stringify({ error: { message: "overloaded" } }), { status: 500 });
    return new Response(JSON.stringify({ error: { message: "The model `gpt-4o-mini-tts` does not exist", code: "model_not_found" } }), { status: 404 });
  };
}

const speak = (env, body, headers) => call(env, "/v1/audio/speech", { body: { fixReadings: false, ...body }, headers });

test("読み上げ: test の設定では、TestFlight 版の要求だけ Google の声で読む(ポイントは今までと同じ)", async () => {
  const env = setup({ GOOGLE_TTS_API_KEY: "g-test", GOOGLE_FOR_OPENAI_VOICES: "test" });
  const calls = [];
  mockSpeech(calls);

  const store = await speak(env, { input: JAPANESE, voice: "alloy" });
  assert.equal(store.status, 200);
  assert.deepEqual(calls.map((c) => c.to), ["openai"]);
  assert.equal(store.headers.get("x-vm-model"), "gpt-4o-mini-tts");
  assert.equal(points(env), 98);

  const testflight = await speak(env, { input: JAPANESE, voice: "alloy", speed: 1.2, instructions: "明るく" }, TESTFLIGHT);
  assert.equal(testflight.status, 200);
  assert.deepEqual(calls.map((c) => c.to), ["openai", "google"]);
  assert.deepEqual(calls[1].body.voice, { languageCode: "ja-JP", name: "ja-JP-Chirp3-HD-Gacrux" });
  assert.deepEqual(calls[1].body.audioConfig, { audioEncoding: "MP3", speakingRate: 1.2 });
  assert.equal(calls[1].body.input.text, JAPANESE);
  assert.equal(testflight.headers.get("x-vm-model"), "google:ja-JP-Chirp3-HD-Gacrux");
  assert.equal(testflight.headers.get("content-type"), "audio/mpeg");
  assert.equal(points(env), 96);
  assert.deepEqual(backendLog(env), { "speech:google-for-openai": { n: 1, detail: null } });
});

test("読み上げ: 声の言語は文章から決める(文字の種類・はっきりした手がかり・端末の言語)", async () => {
  const env = setup({ GOOGLE_TTS_API_KEY: "g-test", GOOGLE_FOR_OPENAI_VOICES: "1" });
  const JA = { "accept-language": "ja-JP;q=1.0, en-US;q=0.9" };
  const EN = { "accept-language": "en-US;q=1.0" };
  const ES = { "accept-language": "es-MX;q=1.0" };
  const cases = [
    ["This is the story of a small town and what we found there.", "onyx", JA, "en-US-Chirp3-HD-Algenib"],
    ["This is the story of a small town and what we found there.", "onyx", ES, "en-US-Chirp3-HD-Algenib"],
    ["Hola, ¿cómo estás? Gracias por ver el video.", "nova", JA, "es-US-Chirp3-HD-Laomedeia"],
    ["Olá, tudo bem? Obrigado por assistir o vídeo.", "coral", EN, "pt-BR-Chirp3-HD-Autonoe"],
    ["東京都", "echo", {}, "ja-JP-Chirp3-HD-Iapetus"],
    ["東京都", "echo", { "accept-language": "zh-Hans-CN;q=1.0" }, "cmn-CN-Chirp3-HD-Iapetus"],
    ["안녕하세요", "ash", EN, "ko-KR-Chirp3-HD-Schedar"],
    ["こんにちは", "no-such-voice", EN, "ja-JP-Chirp3-HD-Gacrux"],
    // 手がかりが無い・1 語だけのときは、端末の言語(ラテン文字の言語でなければ英語)
    ["Hello!", "sage", JA, "en-US-Chirp3-HD-Vindemiatrix"],
    ["Bravo!", "sage", ES, "es-US-Chirp3-HD-Vindemiatrix"],
    ["Merhaba!", "sage", { "accept-language": "tr-TR" }, "tr-TR-Chirp3-HD-Vindemiatrix"],
    // 英語の短い文を、1 語の手がかり(no・do・as・die・come)で別の言語の声にしない
    ["No problem", "alloy", EN, "en-US-Chirp3-HD-Gacrux"],
    ["No, I don't think so", "alloy", JA, "en-US-Chirp3-HD-Gacrux"],
    ["Do or die", "alloy", EN, "en-US-Chirp3-HD-Gacrux"],
    ["Mad as hell", "alloy", EN, "en-US-Chirp3-HD-Gacrux"],
    ["Die hard", "alloy", JA, "en-US-Chirp3-HD-Gacrux"],
    ["Come here", "alloy", EN, "en-US-Chirp3-HD-Gacrux"],
    // 数字・記号だけの文は端末の言語
    ["2024", "alloy", JA, "ja-JP-Chirp3-HD-Gacrux"],
    ["100%", "alloy", {}, "en-US-Chirp3-HD-Gacrux"],
  ];
  for (const [input, voice, headers, expected] of cases) {
    const calls = [];
    mockSpeech(calls);
    const result = await speak(env, { input, voice }, headers);
    assert.equal(result.status, 200, input);
    assert.equal(calls[0].body.voice.name, expected, input);
    assert.equal(calls[0].body.voice.languageCode, expected.split("-Chirp3-HD-")[0], input);
  }
});

test("読み上げ: アプリが言語を送ったら(吹き替え)、ラテン文字の文章はその言語の声で読む。かながあれば日本語", async () => {
  const env = setup({ GOOGLE_TTS_API_KEY: "g-test", GOOGLE_FOR_OPENAI_VOICES: "1" });
  const ES = { "accept-language": "es-MX;q=1.0" };
  const cases = [
    ["No problem", "en", ES, "en-US"],
    ["Hola, gracias por todo", "en-US", ES, "en-US"],
    ["OK", "ja", ES, "ja-JP"],
    ["2024", "en", { "accept-language": "ja-JP" }, "en-US"],
    ["こんにちは", "en", ES, "ja-JP"],
    ["No problem", "xx", ES, "es-US"], // 知らない言語は無いのと同じ(端末の言語)
    ["No problem", 5, { "accept-language": "en-US" }, "en-US"],
  ];
  for (const [input, language, headers, locale] of cases) {
    const calls = [];
    mockSpeech(calls);
    const result = await speak(env, { input, voice: "ash", language }, headers);
    assert.equal(result.status, 200, input);
    assert.equal(calls[0].body.voice.name, locale + "-Chirp3-HD-Schedar", input + " / " + language);
  }
});

test("読み上げ: 終了日の前に Google で作れなければ OpenAI で作り、ポイントは 1 回分だけ。記録に文章の中身は残さない", async () => {
  const env = setup({ GOOGLE_TTS_API_KEY: "g-test", GOOGLE_FOR_OPENAI_VOICES: "1" });
  const calls = [];
  mockSpeech(calls, { google: "fail" });
  const result = await speak(env, { input: JAPANESE, voice: "verse", instructions: "明るく" });
  assert.equal(result.status, 200);
  assert.deepEqual(calls.map((c) => c.to), ["google", "openai"]);
  assert.equal(calls[1].body.model, "gpt-4o-mini-tts");
  assert.equal(calls[1].body.voice, "verse");
  assert.equal(calls[1].body.instructions, "明るく");
  assert.equal(result.headers.get("x-vm-model"), "gpt-4o-mini-tts");
  assert.equal(points(env), 98);
  assert.deepEqual(backendLog(env), { "speech:google-for-openai:failed": { n: 1, detail: "HTTP 400 INVALID_ARGUMENT" } });
});

test("読み上げ: 10 文字に満たない端数は、作れたときだけ次に持ち越す(Google でも OpenAI でも、失敗しても同じ)", async () => {
  const env = setup({ GOOGLE_TTS_API_KEY: "g-test", GOOGLE_FOR_OPENAI_VOICES: "1" });
  const calls = [];
  mockSpeech(calls);
  const fifteen = "あいうえおかきくけこさしすせそ";
  assert.equal((await speak(env, { input: fifteen, voice: "alloy" })).status, 200);
  assert.deepEqual({ ...user(env) }, { points: 99, speech_carry: 5 });

  // Google でも OpenAI でも作れなかった: ポイントも端数も元のまま
  mockSpeech(calls, { google: "fail", openai: "down" });
  assert.equal((await speak(env, { input: fifteen, voice: "alloy" })).status, 500);
  assert.deepEqual({ ...user(env) }, { points: 99, speech_carry: 5 });

  // 持ち越した 5 文字 + 5 文字 = 1pt
  mockSpeech(calls, { google: "fail" });
  assert.equal((await speak(env, { input: "あいうえお", voice: "alloy" })).status, 200);
  assert.deepEqual({ ...user(env) }, { points: 98, speech_carry: 0 });
});

test("読み上げ: 終了日(2027-01-06)の後は、設定に関係なく Google の声だけで読む。作れなければポイントを戻す", async () => {
  Date.now = () => Date.UTC(2027, 0, 6, 0, 0, 1);
  const env = setup({ GOOGLE_TTS_API_KEY: "g-test", GOOGLE_FOR_OPENAI_VOICES: "0" });
  const calls = [];
  mockSpeech(calls);
  const ok = await speak(env, { input: JAPANESE, voice: "shimmer" });
  assert.equal(ok.status, 200);
  assert.deepEqual(calls.map((c) => c.to), ["google"]);
  assert.equal(calls[0].body.voice.name, "ja-JP-Chirp3-HD-Erinome");
  assert.equal(points(env), 98);

  calls.length = 0;
  mockSpeech(calls, { google: "fail" });
  const failed = await speak(env, { input: JAPANESE, voice: "shimmer" });
  assert.equal(failed.status, 400);
  assert.deepEqual(calls.map((c) => c.to), ["google"]);
  assert.equal(points(env), 98);
});

test("読み上げ: 終了日の前の日は、設定が 0 なら今までどおり OpenAI だけ", async () => {
  Date.now = () => Date.UTC(2027, 0, 5, 23, 59, 0);
  const env = setup({ GOOGLE_TTS_API_KEY: "g-test", GOOGLE_FOR_OPENAI_VOICES: "0" });
  const calls = [];
  mockSpeech(calls);
  const result = await speak(env, { input: JAPANESE, voice: "alloy" }, TESTFLIGHT);
  assert.equal(result.status, 200);
  assert.deepEqual(calls.map((c) => c.to), ["openai"]);
  assert.deepEqual(backendLog(env), {});
});

test("読み上げ: OpenAI が「モデルが無い」と答えたら、終了日の前でも Google の声で読む", async () => {
  const env = setup({ GOOGLE_TTS_API_KEY: "g-test" });
  const calls = [];
  mockSpeech(calls, { openai: "gone" });
  const result = await speak(env, { input: JAPANESE, voice: "fable" });
  assert.equal(result.status, 200);
  assert.deepEqual(calls.map((c) => c.to), ["openai", "google"]);
  assert.equal(result.headers.get("x-vm-model"), "google:ja-JP-Chirp3-HD-Sadaltager");
  assert.equal(points(env), 98);
});

test("読み上げ: Google のキーが無ければ読み替えない(終了日の後も OpenAI に送り、失敗したらポイントを戻す)", async () => {
  Date.now = () => Date.UTC(2027, 1, 1);
  const env = setup({ GOOGLE_FOR_OPENAI_VOICES: "1" });
  const calls = [];
  mockSpeech(calls, { openai: "gone" });
  const result = await speak(env, { input: JAPANESE, voice: "alloy" });
  assert.equal(result.status, 404);
  assert.deepEqual(calls.map((c) => c.to), ["openai"]);
  assert.equal(points(env), 100);
});

test("読み上げ: アプリで Google の声を選んだときは今までどおり(知らない声は最初の声。言語は声の名前から)", async () => {
  const env = setup({ GOOGLE_TTS_API_KEY: "g-test" });
  const calls = [];
  mockSpeech(calls);
  const neural = await speak(env, { input: JAPANESE, voice: "ja-JP-Neural2-B", provider: "google", speed: 3 });
  assert.equal(neural.status, 200);
  assert.deepEqual(calls[0].body.voice, { languageCode: "ja-JP", name: "ja-JP-Neural2-B" });
  assert.equal(calls[0].body.audioConfig.speakingRate, 2);
  assert.equal(neural.headers.get("x-vm-model"), "google:ja-JP-Neural2-B");
  const unknown = await speak(env, { input: JAPANESE, voice: "en-US-Chirp3-HD-Gacrux", provider: "google" });
  assert.equal(unknown.status, 200);
  assert.equal(calls[1].body.voice.name, "ja-JP-Chirp3-HD-Aoede");
  assert.equal(points(env), 96);

  mockSpeech(calls, { google: "fail" });
  const failed = await speak(env, { input: JAPANESE, voice: "ja-JP-Chirp3-HD-Kore", provider: "google" });
  assert.equal(failed.status, 400);
  assert.equal(points(env), 96);
  assert.deepEqual(backendLog(env), {});
});

test("読み上げ: 長い文章(韓国語)は文の切れ目で分け、単語の途中では切らない", async () => {
  const env = setup({ GOOGLE_TTS_API_KEY: "g-test", GOOGLE_FOR_OPENAI_VOICES: "1" });
  env.DB.raw.prepare("UPDATE users SET points = 1000 WHERE id = ?").run("apple:a");
  const calls = [];
  mockSpeech(calls);
  const sentence = "안녕하세요 여러분. ";
  const input = sentence.repeat(180).trim(); // 約 4,700 バイト(1 回の上限 4,500 を超える)
  const result = await speak(env, { input, voice: "alloy" });
  assert.equal(result.status, 200);
  const parts = calls.map((c) => c.body.input.text);
  assert.equal(parts.length, 2);
  assert.equal(parts.join(""), input);
  for (const part of parts) {
    assert.ok(new TextEncoder().encode(part).length <= 4500);
    assert.ok(part.endsWith("여러분."), part.slice(-12));
  }
  // 切れ目の無い長い文は、空白で切る
  calls.length = 0;
  const endless = "안녕하세요 여러분 ".repeat(190).trim();
  assert.equal((await speak(env, { input: endless, voice: "alloy" })).status, 200);
  const pieces = calls.map((c) => c.body.input.text);
  assert.ok(pieces.length >= 2);
  assert.equal(pieces.join(""), endless);
  for (const piece of pieces.slice(0, -1)) assert.match(piece, /(안녕하세요|여러분) $/);
});

test("/v1/me: Google の声で代わりに読む要求には「話し方の指示は効かない」と伝える", async () => {
  const env = setup({ GOOGLE_TTS_API_KEY: "g-test", GOOGLE_FOR_OPENAI_VOICES: "test" });
  const me = async (headers = {}) => {
    const response = await worker.fetch(
      new Request("https://videomania.test/v1/me", { headers: { authorization: "Bearer " + (await sessionToken("apple:a")), ...headers } }),
      env
    );
    return (await response.json()).speechInstructions;
  };
  assert.equal(await me(), true);
  assert.equal(await me(TESTFLIGHT), false);
  Date.now = () => Date.UTC(2027, 0, 7);
  assert.equal(await me(), false);
  delete env.GOOGLE_TTS_API_KEY;
  assert.equal(await me(), true);
});

// ---------------------------------------------------------------------
// 文字起こし
// ---------------------------------------------------------------------

/** moov → mvhd(version 0)に長さを書いた m4a のような中身 */
function fakeM4A(seconds) {
  const mvhd = Buffer.alloc(8 + 100);
  mvhd.writeUInt32BE(mvhd.length, 0);
  mvhd.write("mvhd", 4, "latin1");
  mvhd.writeUInt32BE(1000, 8 + 12);
  mvhd.writeUInt32BE(Math.round(seconds * 1000), 8 + 16);
  const moov = Buffer.concat([Buffer.alloc(8), mvhd]);
  moov.writeUInt32BE(moov.length, 0);
  moov.write("moov", 4, "latin1");
  const ftyp = Buffer.alloc(16);
  ftyp.writeUInt32BE(16, 0);
  ftyp.write("ftypM4A ", 4, "latin1");
  return Buffer.concat([ftyp, moov]);
}

function transcribeForm(model, seconds) {
  const form = new FormData();
  form.append("model", model);
  form.append("language", "ja");
  form.append("prompt", "こんにちは。今日はよろしくお願いします。");
  form.append("response_format", model.includes("diarize") ? "diarized_json" : "verbose_json");
  form.append("file", new File([fakeM4A(seconds)], "audio.m4a", { type: "audio/m4a" }));
  return form;
}

const SEGMENTS = [
  {
    start: 0, end: 1.2, text: "こんにちは。", temperature: 0, avg_logprob: -0.2, compression_ratio: 1.1, no_speech_prob: 0.01,
    words: [{ word: "こんにちは。", start: 0, end: 1.2 }],
  },
  {
    start: 1.5, end: 3, text: "今日は晴れです。", temperature: 0, avg_logprob: -0.3, compression_ratio: 1.2, no_speech_prob: 0.02,
    words: [{ word: "今日は", start: 1.5, end: 2.1 }, { word: "晴れです。", start: 2.1, end: 3 }, { word: "こわれた", start: "x", end: 3 }],
  },
];

/** Workers AI(env.AI)の代わり。渡された内容を runs に残す */
function fakeAI(runs, { fail = false, duration = 60, segments = SEGMENTS } = {}) {
  return {
    run: async (model, input) => {
      runs.push({ model, input });
      if (fail) throw new Error("3030: Internal Server Error");
      return {
        transcription_info: { language: "ja", language_probability: 0.99, duration, duration_after_vad: duration },
        text: segments.map((s) => s.text).join(""),
        word_count: 4,
        segments,
        vtt: "WEBVTT",
      };
    },
  };
}

/** OpenAI の文字起こしの代わり。送られたモデルを sent に残す */
function mockOpenAITranscribe(sent, { status = 200 } = {}) {
  globalThis.fetch = async (url, init) => {
    assert.match(String(url), /\/v1\/audio\/transcriptions$/);
    sent.push(init.body.get("model"));
    if (status !== 200) return new Response(JSON.stringify({ error: { message: "The model does not exist", code: "model_not_found" } }), { status });
    return new Response(JSON.stringify({ text: "オープンエーアイ", duration: 60 }), { status: 200, headers: { "content-type": "application/json" } });
  };
}

const transcribe = (env, model, seconds, headers) => call(env, "/v1/audio/transcriptions", { body: transcribeForm(model, seconds), headers });

test("文字起こし: test の設定では、TestFlight 版の whisper-1 の要求だけ Cloudflare に送り、whisper-1 と同じ形で返す", async () => {
  const runs = [];
  const env = setup({ AI: fakeAI(runs), CLOUDFLARE_TRANSCRIBE: "test" });
  const sent = [];
  mockOpenAITranscribe(sent);

  const store = await transcribe(env, "whisper-1", 60);
  assert.equal(store.status, 200);
  assert.deepEqual(sent, ["whisper-1"]);
  assert.equal(runs.length, 0);
  assert.equal(store.headers.get("x-vm-model"), "whisper-1");
  assert.equal(points(env), 90);

  const testflight = await transcribe(env, "whisper-1", 60, TESTFLIGHT);
  assert.equal(testflight.status, 200);
  assert.deepEqual(sent, ["whisper-1"]); // OpenAI には送っていない
  assert.equal(runs.length, 1);
  assert.equal(runs[0].model, "@cf/openai/whisper-large-v3-turbo");
  assert.equal(runs[0].input.language, "ja");
  assert.equal(runs[0].input.task, "transcribe");
  assert.equal(runs[0].input.initial_prompt, "こんにちは。今日はよろしくお願いします。");
  assert.deepEqual(Buffer.from(runs[0].input.audio, "base64"), fakeM4A(60));
  assert.equal(testflight.headers.get("x-vm-model"), "@cf/openai/whisper-large-v3-turbo");
  assert.deepEqual(testflight.body, {
    task: "transcribe",
    text: "こんにちは。今日は晴れです。",
    segments: [
      { id: 0, start: 0, end: 1.2, text: "こんにちは。", temperature: 0, avg_logprob: -0.2, compression_ratio: 1.1, no_speech_prob: 0.01 },
      { id: 1, start: 1.5, end: 3, text: "今日は晴れです。", temperature: 0, avg_logprob: -0.3, compression_ratio: 1.2, no_speech_prob: 0.02 },
    ],
    // 単語は whisper-1 と同じく句読点なし(アプリがセグメントの本文から付け直す)。時刻の読めない単語は捨てる
    words: [{ word: "こんにちは", start: 0, end: 1.2 }, { word: "今日は", start: 1.5, end: 2.1 }, { word: "晴れです", start: 2.1, end: 3 }],
    language: "ja",
    duration: 60,
  });
  assert.equal(points(env), 80); // 1 分 = 10pt(Cloudflare が返した長さで精算)
  assert.deepEqual(backendLog(env), { "transcribe:cloudflare": { n: 1, detail: null } });
});

// ---- アプリの字幕の作り方(Sources/Engine/CloudTranscriber.swift の parse・alignedTokens・attachPunctuation)を写したもの ----
// サーバーが返す形で、アプリの字幕に記号が二重に出ないことを確かめるために使う。アプリ側を変えたら、ここも合わせる
const OPENING_MARKS = new Set(["「", "『", "（", "(", "“", "‘", "【", "〔", "[", "〈", "《", "｢"]);
const isSpace = (s) => /\p{White_Space}/u.test(s);
const isMark = (s) => /[\p{P}\p{S}]/u.test(s);
const sameScalar = (a, b) => a === b || a.toLowerCase() === b.toLowerCase();

function matchesAt(scalars, index, core) {
  if (core.length === 0 || index < 0 || index + core.length > scalars.length) return false;
  for (let k = 0; k < core.length; k++) if (!sameScalar(scalars[index + k], core[k])) return false;
  return true;
}

function attachPunctuation(segmentText, words) {
  const scalars = [...segmentText];
  let cursor = 0;
  let mismatches = 0;
  const out = [];
  for (const word of words) {
    const core = [...word].filter((s) => !isSpace(s));
    let text = core.join("");
    while (cursor < scalars.length && isSpace(scalars[cursor])) cursor += 1;
    let prefix = [];
    let probe = cursor;
    while (probe < scalars.length && OPENING_MARKS.has(scalars[probe])) {
      prefix.push(scalars[probe]);
      probe += 1;
    }
    let matchedAt = null;
    if (matchesAt(scalars, probe, core)) {
      matchedAt = probe;
    } else {
      mismatches += 1;
      prefix = [];
      const maxStart = Math.min(scalars.length - core.length, cursor + 12);
      for (let i = Math.max(0, cursor); core.length > 0 && i <= maxStart; i++) {
        if (matchesAt(scalars, i, core)) {
          matchedAt = i;
          break;
        }
      }
    }
    if (matchedAt !== null) {
      let end = matchedAt + core.length;
      const suffix = [];
      while (end < scalars.length && isMark(scalars[end]) && !OPENING_MARKS.has(scalars[end])) {
        suffix.push(scalars[end]);
        end += 1;
      }
      text = prefix.join("") + core.join("") + suffix.join("");
      cursor = end;
    }
    if (text !== "") out.push(text);
  }
  return { tokens: mismatches * 2 > words.length ? words : out, mismatches };
}

/** サーバーの応答(verbose_json)から、アプリが字幕にする語の並び。セグメントごとに { tokens, mismatches } */
function appTokens(body) {
  const words = body.words.map((w) => ({ ...w, word: w.word.trim() })).filter((w) => w.word !== "");
  let index = 0;
  return body.segments.map((segment, i) => {
    const own = [];
    while (index < words.length) {
      const mid = (words[index].start + words[index].end) / 2;
      if (i !== body.segments.length - 1 && mid >= segment.end + 0.02) break;
      own.push(words[index].word);
      index += 1;
    }
    return attachPunctuation(segment.text.trim(), own);
  });
}

/** 単語を 0.1 秒ずつ並べたセグメント */
function segmentOf(start, text, rawWords) {
  const words = rawWords.map((word, i) => ({ word, start: start + i * 0.1, end: start + (i + 1) * 0.1 }));
  return { start, end: start + rawWords.length * 0.1, text, avg_logprob: -0.2, no_speech_prob: 0.01, words };
}

test("文字起こし: 句読点つき・記号だけの単語が来ても、アプリの字幕で記号が二重にならない", async () => {
  const segments = [
    segmentOf(0, " It is a well-known fact, 50% sure at 5:30.", [" It", " is", " a", " well", "-known", " fact,", " 50", "%", " sure", " at", " 5", ":30."]),
    segmentOf(2, "彼は「行きます」と言いました。", ["彼", "は", "「", "行き", "ます", "」", "と", "言い", "ました。"]),
    segmentOf(4, "ジョン・スミスさん…そうです。", ["ジョン", "・", "スミス", "さん", "…", "そう", "です。"]),
    segmentOf(6, " A - B costs $5, or 5 % more (really).", [" A", " -", " B", " costs", " $5,", " or", " 5", " %", " more", " (really)."]),
    segmentOf(8, "…えーと、「はい」。", ["…えー", "と、", "「はい」。"]),
  ];
  const runs = [];
  const env = setup({ AI: fakeAI(runs, { segments, duration: 10 }), CLOUDFLARE_TRANSCRIBE: "1" });
  mockOpenAITranscribe([]);
  const result = await transcribe(env, "whisper-1", 10);
  assert.equal(result.status, 200);
  assert.deepEqual(result.body.words.map((w) => w.word), [
    "It", "is", "a", "well", "known", "fact", "50", "sure", "at", "5", "30",
    "彼", "は", "行き", "ます", "と", "言い", "ました",
    "ジョン", "スミス", "さん", "そう", "です",
    "A", "-", "B", "costs", "$5", "or", "5", "%", "more", "really",
    "…えー", "と", "はい",
  ]);
  const shown = appTokens(result.body);
  assert.deepEqual(shown.map((s) => s.tokens), [
    ["It", "is", "a", "well-", "known", "fact,", "50%", "sure", "at", "5:", "30."],
    ["彼", "は", "「行き", "ます」", "と", "言い", "ました。"],
    ["ジョン・", "スミス", "さん…", "そう", "です。"],
    ["A", "-", "B", "costs", "$5,", "or", "5", "%", "more", "(really)."],
    ["…えー", "と、", "「はい」。"],
  ]);
  // どの語もセグメントの本文の順どおりに見つかる(ずれが多いと、アプリは句読点なしの単語に戻してしまう)
  assert.deepEqual(shown.map((s) => s.mismatches), [0, 0, 0, 0, 0]);
  // 記号を落としていない: つなげると本文と同じ(空白は除く)
  shown.forEach((s, i) => assert.equal(s.tokens.join(""), segments[i].text.replace(/\s/g, "")));
});

test("文字起こし: 終了日の前に Cloudflare で失敗したら whisper-1 でやり直し、ポイントは 1 回分だけ", async () => {
  const runs = [];
  const env = setup({ AI: fakeAI(runs, { fail: true }), CLOUDFLARE_TRANSCRIBE: "1" });
  const sent = [];
  mockOpenAITranscribe(sent);
  const result = await transcribe(env, "whisper-1", 60);
  assert.equal(result.status, 200);
  assert.equal(runs.length, 1);
  assert.deepEqual(sent, ["whisper-1"]);
  assert.equal(result.body.text, "オープンエーアイ");
  assert.equal(result.headers.get("x-vm-model"), "whisper-1");
  assert.equal(points(env), 90);
  assert.deepEqual(backendLog(env), { "transcribe:cloudflare:failed": { n: 1, detail: "3030: Internal Server Error" } });
});

test("文字起こし: 精度優先(diarize)は、終了日までは OpenAI のまま", async () => {
  const runs = [];
  const env = setup({ AI: fakeAI(runs), CLOUDFLARE_TRANSCRIBE: "1" });
  const sent = [];
  mockOpenAITranscribe(sent);
  const result = await transcribe(env, "gpt-4o-transcribe-diarize", 60, TESTFLIGHT);
  assert.equal(result.status, 200);
  assert.deepEqual(sent, ["gpt-4o-transcribe-diarize"]);
  assert.equal(runs.length, 0);
});

test("文字起こし: 終了日(2027-02-26)の後は whisper-1 も diarize も Cloudflare だけ。失敗したらポイントをすべて戻す", async () => {
  Date.now = () => Date.UTC(2027, 1, 26, 0, 0, 1);
  for (const model of ["whisper-1", "gpt-4o-transcribe-diarize"]) {
    const runs = [];
    const env = setup({ AI: fakeAI(runs, { duration: 30 }), CLOUDFLARE_TRANSCRIBE: "0" });
    const sent = [];
    mockOpenAITranscribe(sent);
    const ok = await transcribe(env, model, 30);
    assert.equal(ok.status, 200, model);
    assert.deepEqual(sent, [], model);
    assert.equal(ok.body.words.length, 3, model);
    assert.equal(points(env), 95, model);

    env.AI = fakeAI(runs, { fail: true });
    const failed = await transcribe(env, model, 30);
    assert.equal(failed.status, 502, model);
    assert.equal(failed.body.error.code, "upstream_unreachable", model);
    assert.deepEqual(sent, [], model);
    assert.equal(points(env), 95, model);
  }
});

test("文字起こし: OpenAI が whisper-1 を「モデルが無い」と答えたら、終了日の前でも Cloudflare で試す(diarize はエラーのまま返す)", async () => {
  const runs = [];
  const env = setup({ AI: fakeAI(runs), CLOUDFLARE_TRANSCRIBE: "0" });
  const sent = [];
  mockOpenAITranscribe(sent, { status: 404 });
  const result = await transcribe(env, "whisper-1", 60);
  assert.equal(result.status, 200);
  assert.deepEqual(sent, ["whisper-1"]);
  assert.equal(runs.length, 1);
  assert.equal(result.headers.get("x-vm-model"), "@cf/openai/whisper-large-v3-turbo");
  assert.equal(points(env), 90);

  // 精度優先のモデルが無いときは、今までどおりエラーを返す(アプリが whisper-1 で送り直す)
  const diarize = await transcribe(env, "gpt-4o-transcribe-diarize", 60);
  assert.equal(diarize.status, 404);
  assert.deepEqual(sent, ["whisper-1", "gpt-4o-transcribe-diarize"]);
  assert.equal(runs.length, 1);
  assert.equal(points(env), 90);
});

test("文字起こし: Workers AI の設定が無いサーバーでは、終了日の後も OpenAI に送る(今までどおり)", async () => {
  Date.now = () => Date.UTC(2027, 2, 1);
  const env = setup({ CLOUDFLARE_TRANSCRIBE: "1" });
  const sent = [];
  mockOpenAITranscribe(sent, { status: 404 });
  const result = await transcribe(env, "whisper-1", 60, TESTFLIGHT);
  assert.equal(result.status, 404);
  assert.deepEqual(sent, ["whisper-1"]);
  assert.equal(points(env), 100);
});

test("文字起こし: 本文だけのモデル(gpt-4o-transcribe)は受け付けない(Cloudflare にも OpenAI にも送らず、ポイントも引かない)", async () => {
  const runs = [];
  const env = setup({ AI: fakeAI(runs), CLOUDFLARE_TRANSCRIBE: "1" });
  const sent = [];
  mockOpenAITranscribe(sent);
  const result = await transcribe(env, "gpt-4o-transcribe", 60);
  assert.equal(result.status, 400);
  assert.equal(result.body.error.code, "bad_model");
  assert.deepEqual(sent, []);
  assert.equal(runs.length, 0);
  assert.equal(points(env), 100);
});

test("文字起こし: Cloudflare が長さを返さなかったら、確保した分をそのまま使う(音声ファイルに書かれた長さでは精算しない)", async () => {
  const runs = [];
  const env = setup({ AI: fakeAI(runs, { duration: 0 }), CLOUDFLARE_TRANSCRIBE: "1" });
  const sent = [];
  mockOpenAITranscribe(sent);
  // 4 秒 × 3 本: 長さが返れば 12 秒 = 2pt。返らないので、1 本ごとに確保した 1pt をそのまま使う
  for (let i = 0; i < 3; i++) {
    const result = await transcribe(env, "whisper-1", 4);
    assert.equal(result.status, 200);
    assert.equal(result.body.duration, undefined);
  }
  assert.equal(runs.length, 3);
  assert.deepEqual(sent, []);
  assert.equal(points(env), 97);
});

// ---------------------------------------------------------------------
// 記録(/stats)
// ---------------------------------------------------------------------

test("/stats に AI の送り先の回数が出る(表がまだ無い DB でも開ける)", async () => {
  const runs = [];
  const env = setup({ AI: fakeAI(runs), CLOUDFLARE_TRANSCRIBE: "1", STATS_TOKEN: "s3" });
  const sent = [];
  mockOpenAITranscribe(sent);
  await transcribe(env, "whisper-1", 60);
  const page = await worker.fetch(new Request("https://videomania.test/stats?token=s3"), env);
  assert.equal(page.status, 200);
  assert.match(await page.text(), /transcribe:cloudflare/);

  env.DB.raw.exec("DROP TABLE ai_backend_log");
  const empty = await worker.fetch(new Request("https://videomania.test/stats?token=s3"), env);
  assert.equal(empty.status, 200);
});
