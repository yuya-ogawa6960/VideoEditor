// =====================================================================
// おまかせ編集の「AI カット(GPT-6.3 Astra)」(POST /v1/autoedit/cut)の、AI に渡す前と後の部分。
// - アプリは、クリップごとの長さ・話している言葉(字幕から。元素材上の秒つき)と、
//   2〜数秒おきの小さな静止画(JPEG。長い辺 320px ほど)を送る。動画そのものは送らない
// - AI は内容を見て、起承転結(導入・展開・山場・締め)の流れで「残す所」を選ぶ。
//   何も起きていない所・言い直し・同じ話の繰り返し・ただの移動・似た画の続きは削る
// - parseCutRequest: 送られた本文を確かめる / cutPayload: OpenAI の Responses API に渡す本文を作る
// - parseCutOutput / sanitizeCut: AI の答えを確かめる / cutCostPoints: 実際に使ったトークンからポイントを出す
// ポイントの確保と AI の呼び出しは src/index.js の autoEditCut
// =====================================================================

export const CUT_MODEL = "gpt-6.3-astra";
/** 1M トークンあたりのドル(https://developers.openai.com/api/docs/models/gpt-6.3-astra 2026-12-16 確認。272k トークンまでの値段) */
export const CUT_INPUT_USD_PER_M = 8;
export const CUT_OUTPUT_USD_PER_M = 40;
/** 本文(JSON の文字列)の上限。静止画 300 枚 × 40KB ほど */
export const CUT_MAX_BODY_CHARS = 14 * 1024 * 1024;
export const CUT_MAX_FRAMES = 300;
export const CUT_MAX_CLIPS = 60;
const MAX_IMAGE_CHARS = 60 * 1024;
const MAX_LINES = 1200;
const MAX_LINE_CHARS = 200;
const MAX_TOTAL_SPEECH_CHARS = 40000;
/** 答え(考える分を含む)の上限。値段の上限を決める */
export const CUT_MAX_OUTPUT_TOKENS = 8000;
/** 静止画 1 枚のトークンの見積もり(320×180 は 32px の升 60 個 × 1.2 = 72。余裕を見て) */
const IMAGE_TOKENS_ESTIMATE = 110;
/** 指示文などの見積もり */
const PROMPT_TOKENS_ESTIMATE = 2500;

export const CUT_PARTS = ["intro", "development", "climax", "ending"];

function finite(value) {
  const n = typeof value === "string" && value.trim() !== "" ? Number(value) : value;
  return typeof n === "number" && Number.isFinite(n) ? n : null;
}

function oneLine(value, max) {
  if (typeof value !== "string") return "";
  return value.replace(/[\u0000-\u001f\u007f]+/g, " ").replace(/\s+/g, " ").trim().slice(0, max);
}

function round1(n) {
  return Math.round(n * 10) / 10;
}

/**
 * 送られた本文(JSON を読んだもの)を確かめる。形が違う・クリップか静止画が無いときは null。
 * 返すのは { seconds(0 = AI が決める, 5〜3600), language, clips: [{ index, start, end, still, lines: [{ start, end, text }] }],
 *           frames: [{ clip, t, image }] }(秒はどれも元素材上の秒)
 */
export function parseCutRequest(body) {
  if (!body || typeof body !== "object") return null;
  if (!Array.isArray(body.clips) || body.clips.length === 0 || body.clips.length > CUT_MAX_CLIPS) return null;
  if (!Array.isArray(body.frames) || body.frames.length === 0) return null;
  const clips = [];
  let lineCount = 0;
  let speechChars = 0;
  for (let i = 0; i < body.clips.length; i++) {
    const c = body.clips[i];
    if (!c || typeof c !== "object") return null;
    const start = finite(c.start);
    const end = finite(c.end);
    if (start == null || end == null || start < 0 || end <= start || end > 36000) return null;
    const lines = [];
    for (const l of Array.isArray(c.lines) ? c.lines : []) {
      if (lineCount >= MAX_LINES || speechChars >= MAX_TOTAL_SPEECH_CHARS) break;
      const ls = finite(l && l.start);
      const le = finite(l && l.end);
      const text = oneLine(l && l.text, MAX_LINE_CHARS);
      if (ls == null || le == null || !text || le < ls) continue;
      lines.push({ start: round1(Math.max(start, ls)), end: round1(Math.min(end, le)), text });
      lineCount += 1;
      speechChars += text.length;
    }
    clips.push({ index: i, start: round1(start), end: round1(end), still: c.still === true, lines });
  }
  const frames = [];
  for (const f of body.frames.slice(0, CUT_MAX_FRAMES)) {
    if (!f || typeof f !== "object") continue;
    const clip = finite(f.clip);
    const t = finite(f.t);
    const image = typeof f.image === "string" ? f.image : "";
    if (clip == null || !Number.isInteger(clip) || clip < 0 || clip >= clips.length || t == null) continue;
    if (!image || image.length > MAX_IMAGE_CHARS || !/^[A-Za-z0-9+/=]+$/.test(image)) continue;
    frames.push({ clip, t: round1(t), image });
  }
  if (frames.length === 0) return null;
  let seconds = finite(body.seconds);
  if (seconds == null || seconds <= 0) seconds = 0;
  else seconds = Math.min(Math.max(seconds, 5), 3600);
  const language = oneLine(body.language, 20) || "ja";
  return { seconds, language, clips, frames };
}

/** 話している言葉の合計の文字数(不適切な内容の確かめと見積もりに使う) */
export function cutSpeechText(parsed) {
  return parsed.clips.flatMap((c) => c.lines.map((l) => l.text)).join("\n");
}

/** 確保するポイント(多くてもこれだけ)。入力の見積もり + 答えの上限で計算する */
export function cutReservePoints(parsed, pointsPerDollar) {
  const textChars = cutSpeechText(parsed).length + parsed.clips.length * 40 + parsed.frames.length * 20;
  const inputTokens = PROMPT_TOKENS_ESTIMATE + parsed.frames.length * IMAGE_TOKENS_ESTIMATE + textChars;
  return usdToPoints((inputTokens * CUT_INPUT_USD_PER_M + CUT_MAX_OUTPUT_TOKENS * CUT_OUTPUT_USD_PER_M) / 1e6, pointsPerDollar);
}

/** 実際に使ったトークン(Responses API の usage)からポイントを出す。読めなければ null */
export function cutCostPoints(usage, pointsPerDollar) {
  if (!usage || typeof usage !== "object") return null;
  const input = finite(usage.input_tokens);
  const output = finite(usage.output_tokens);
  if (input == null || output == null) return null;
  const cached = Math.max(0, Math.min(input, finite(usage.input_tokens_details && usage.input_tokens_details.cached_tokens) || 0));
  // 長い入力(272k 超)は全体が倍の値段。ここまで大きくなることは無いが、念のため
  const longContext = input > 272000;
  const inRate = longContext ? CUT_INPUT_USD_PER_M * 2 : CUT_INPUT_USD_PER_M;
  const outRate = longContext ? 60 : CUT_OUTPUT_USD_PER_M;
  const usd = ((input - cached) * inRate + cached * inRate * 0.05 + output * outRate) / 1e6;
  return usdToPoints(usd, pointsPerDollar);
}

function usdToPoints(usd, pointsPerDollar) {
  return Math.max(1, Math.ceil(usd * pointsPerDollar));
}

const SYSTEM_PROMPT = `You are a professional video editor. You receive the raw footage of one project as a list of clips.
For each clip you get its usable range in seconds, the spoken lines with their times (from captions; may be missing),
and small still frames taken every few seconds (each labelled with its clip number and time).

Your job is the cut edit a skilled human editor would do: keep what the story needs and remove what it does not.
- Build a clear flow like 起承転結: intro (sets the scene / hook), development, climax (the most interesting or emotional part), ending (a calm, satisfying close).
- Remove: moments where nothing happens, camera fumbling and pointing at the ground, retakes and false starts (keep only the best/last take),
  repeated explanations of the same point, plain walking/driving with nothing new, many similar shots in a row (keep the best one),
  dead air before and after talking.
- Keep: complete sentences (never start or end a range in the middle of a spoken line), key information, reactions, the best views.
- Each kept range should be at least 1.5 seconds, except very short punchy reactions. Prefer range edges between spoken lines.
- Use only times that exist inside each clip's range. Times are seconds in the clip's own source time.
- Keep the footage order unless a different order clearly tells the story better (then put the ranges in playing order).
- Write reasons and part titles in the user's language.`;

/** Responses API に渡す本文 */
export function cutPayload(parsed) {
  const content = [];
  const target = parsed.seconds > 0
    ? `Target length of the finished video: about ${Math.round(parsed.seconds)} seconds (stay within ±15%).`
    : "No fixed length: keep everything the story needs and cut everything else.";
  content.push({ type: "input_text", text: `${target}\nUser language: ${parsed.language}\nClips:` });
  for (const clip of parsed.clips) {
    const head = `Clip ${clip.index}: ${clip.still ? "photo" : "video"}, usable range ${clip.start}s–${clip.end}s.`;
    const lines = clip.lines.length
      ? clip.lines.map((l) => `  [${l.start}–${l.end}] ${l.text}`).join("\n")
      : "  (no spoken lines)";
    content.push({ type: "input_text", text: head + "\n" + lines });
  }
  content.push({ type: "input_text", text: "Still frames (clip, time in seconds):" });
  for (const f of parsed.frames) {
    content.push({ type: "input_text", text: `clip ${f.clip} t=${f.t}` });
    content.push({ type: "input_image", image_url: "data:image/jpeg;base64," + f.image, detail: "auto" });
  }
  return {
    model: CUT_MODEL,
    reasoning: { effort: "low" },
    max_output_tokens: CUT_MAX_OUTPUT_TOKENS,
    store: false,
    input: [
      { role: "developer", content: [{ type: "input_text", text: SYSTEM_PROMPT }] },
      { role: "user", content },
    ],
    text: {
      format: {
        type: "json_schema",
        name: "cut_plan",
        strict: true,
        schema: {
          type: "object",
          additionalProperties: false,
          required: ["parts", "keep", "notes"],
          properties: {
            parts: {
              type: "array",
              items: {
                type: "object",
                additionalProperties: false,
                required: ["part", "title"],
                properties: { part: { type: "string", enum: CUT_PARTS }, title: { type: "string" } },
              },
            },
            keep: {
              type: "array",
              items: {
                type: "object",
                additionalProperties: false,
                required: ["clip", "start", "end", "part", "reason"],
                properties: {
                  clip: { type: "integer" },
                  start: { type: "number" },
                  end: { type: "number" },
                  part: { type: "string", enum: CUT_PARTS },
                  reason: { type: "string" },
                },
              },
            },
            notes: { type: "string" },
          },
        },
      },
    },
  };
}

/** Responses API の応答の本文(JSON の文字列)から、答えの文を取り出して読む。読めなければ null */
export function parseCutOutput(responseText) {
  let body = null;
  try {
    body = JSON.parse(responseText);
  } catch (_) {
    return null;
  }
  let text = typeof body.output_text === "string" ? body.output_text : "";
  if (!text && Array.isArray(body.output)) {
    for (const item of body.output) {
      if (!item || item.type !== "message" || !Array.isArray(item.content)) continue;
      for (const part of item.content) {
        if (part && part.type === "output_text" && typeof part.text === "string") text += part.text;
      }
    }
  }
  if (!text) return null;
  try {
    const answer = JSON.parse(text);
    return answer && typeof answer === "object" ? answer : null;
  } catch (_) {
    return null;
  }
}

/**
 * AI の答えを確かめる: クリップ番号は送られたものだけ、秒はクリップの範囲の中、0.5 秒より短い所は捨てる、
 * 同じクリップで重なる所はつなぐ(順番は AI の順のまま)。残す所が無ければ null。
 * 返すのは { keep: [{ clip, start, end, part, reason }], parts: [{ part, title }], notes }
 */
export function sanitizeCut(answer, parsed) {
  if (!answer || !Array.isArray(answer.keep)) return null;
  const keep = [];
  for (const k of answer.keep.slice(0, 400)) {
    if (!k || typeof k !== "object") continue;
    const clip = finite(k.clip);
    if (clip == null || !Number.isInteger(clip) || clip < 0 || clip >= parsed.clips.length) continue;
    const range = parsed.clips[clip];
    let start = finite(k.start);
    let end = finite(k.end);
    if (start == null || end == null) continue;
    if (end < start) [start, end] = [end, start];
    start = Math.max(range.start, start);
    end = Math.min(range.end, end);
    if (end - start < 0.5) continue;
    const part = CUT_PARTS.includes(k.part) ? k.part : "development";
    const item = { clip, start: round1(start), end: round1(end), part, reason: oneLine(k.reason, 120) };
    // 前に残した同じクリップの所と重なれば、そちらを広げる
    const overlap = keep.find((o) => o.clip === clip && item.start < o.end && item.end > o.start);
    if (overlap) {
      overlap.start = Math.min(overlap.start, item.start);
      overlap.end = Math.max(overlap.end, item.end);
      continue;
    }
    keep.push(item);
  }
  if (keep.length === 0) return null;
  const parts = [];
  for (const p of Array.isArray(answer.parts) ? answer.parts.slice(0, 8) : []) {
    if (!p || !CUT_PARTS.includes(p.part)) continue;
    const title = oneLine(p.title, 60);
    if (title) parts.push({ part: p.part, title });
  }
  return { keep, parts, notes: oneLine(answer.notes, 300) };
}
