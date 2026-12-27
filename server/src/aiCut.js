// =====================================================================
// おまかせ編集の「AI カット(GPT-6.3 Astra)」(POST /v1/autoedit/cut)の、AI に渡す前と後の部分。
// 作り方は 2 つ:
// - ふつう(plan "quick"): 数秒おきの小さな静止画と、話している言葉だけを、安いモデル(QUICK_MODEL)に渡す。
//   値段は素材の長さだけで決まる(quickCutPoints)。アプリのボタンに出ている数のまま引く
// - じっくり(plan なし。前の版のアプリもこちら): GPT-6.3 Astra。使った分だけ引く。見せ方は次の 2 つ
// - 静止画: クリップごとの話している言葉(字幕から。元素材上の秒つき)と、1 秒おきほどの小さな静止画(JPEG。長い辺 320px)
// - 動画: クリップごとに小さくした動画(POST /v1/autoedit/video で先に OpenAI に預けた file)を、
//   Astra の video_read で見て・聞いてもらう(写真のクリップだけは静止画)。言葉も一緒に送る
// - AI は内容を見て、起承転結(導入・展開・山場・締め)の流れで「残す所」を選ぶ。
//   何も起きていない所・言い直し・同じ話の繰り返し・ただの移動・似た画の続きは削る
// - parseCutRequest: 送られた本文を確かめる / cutPayload: OpenAI の Responses API に渡す本文を作る
// - parseCutOutput / sanitizeCut: AI の答えを確かめる / cutCostPoints: 実際に使ったトークンからポイントを出す
// ポイントの確保と AI の呼び出し・動画の預け入れと削除は src/index.js の autoEditCut / autoEditVideo
// =====================================================================

export const CUT_MODEL = "gpt-6.3-astra";
/** 1M トークンあたりのドル(https://developers.openai.com/api/docs/models/gpt-6.3-astra 2026-12-16 確認。272k トークンまでの値段。
 *  画像・音声(動画の読み取り)も同じ入力の値段) */
export const CUT_INPUT_USD_PER_M = 8;
export const CUT_OUTPUT_USD_PER_M = 40;
/** ふつうの「AI で作る」のモデル。文と画像を受け取れて、Astra の 4 分の 1 の値段
 *  (https://developers.openai.com/api/docs/models/gpt-6.2-sol 2026-12-27 確認。272k トークンまでの値段) */
export const QUICK_MODEL = "gpt-6.2-sol";
export const QUICK_INPUT_USD_PER_M = 2;
export const QUICK_OUTPUT_USD_PER_M = 10;
/** 本文(JSON の文字列)の上限。静止画 600 枚 × 40KB ほど */
export const CUT_MAX_BODY_CHARS = 28 * 1024 * 1024;
export const CUT_MAX_FRAMES = 600;
export const CUT_MAX_CLIPS = 60;
/** 動画で見せるときの、動画の合計の長さの上限(秒)。これより長いと入力が 272k トークンを超えて値段が倍になりうる */
export const CUT_MAX_VIDEO_SECONDS = 12 * 60;
/** 動画の読み取り(video_read)の回数の上限 */
export const CUT_MAX_TOOL_CALLS = 30;
const MAX_IMAGE_CHARS = 60 * 1024;
const MAX_LINES = 1200;
const MAX_LINE_CHARS = 200;
const MAX_TOTAL_SPEECH_CHARS = 40000;
/** 答え(考える分を含む)の上限。値段の上限を決める */
export const CUT_MAX_OUTPUT_TOKENS = 8000;
/** 静止画 1 枚のトークンの見積もり(320×180 は 32px の升 60 個 × 1.2 = 72。余裕を見て) */
const IMAGE_TOKENS_ESTIMATE = 110;
/** 動画 1 秒あたりのトークンの見積もり(上限用): 全体を 0.5 コマ/秒・768×432(1 コマ約 400)で見て、
 *  音(20/秒)も聞き、気になる所を見直す分(1.5 倍)を足す */
const VIDEO_TOKENS_PER_SECOND_MAX = 330;
/** 指示文などの見積もり */
const PROMPT_TOKENS_ESTIMATE = 2500;
/** 動画の預け入れの印("file-…" + "." + 署名 32 文字) */
export const VIDEO_TOKEN_PATTERN = /^(file-[A-Za-z0-9_-]{6,80})\.([0-9a-f]{32})$/;

export const CUT_PARTS = ["intro", "development", "climax", "ending"];

/** 利用者の注文の文の長さ、言ってほしい言葉・避ける言葉の数と長さの上限 */
// (アプリの会話では、依頼のあとに質問と答えが続く)
const MAX_ORDER_CHARS = 1500;
const MAX_WORDS = 20;
const MAX_WORD_CHARS = 40;
/** 必ず残す場面の数の上限(1 クリップあたり) */
const MAX_KEEPS_PER_CLIP = 60;
/** 削った所の理由・注文への答えの数の上限 */
const MAX_REMOVED = 40;
/** 詰めずに残す間の数と、1 つの長さ(秒)の上限 */
const MAX_PAUSES = 12;
const MAX_PAUSE_SECONDS = 20;
const MAX_REQUESTS = 10;
/** 残した見どころの数の上限(できあがりの下に、1 行ずつ出す) */
const MAX_MOMENTS = 4;
/** 直しのときに一緒に送られる、今の動画の並びの数の上限 */
const MAX_CURRENT = 400;

function wordList(value) {
  return (Array.isArray(value) ? value : []).map((w) => oneLine(w, MAX_WORD_CHARS)).filter(Boolean).slice(0, MAX_WORDS);
}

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
 * 送られた本文(JSON を読んだもの)を確かめる。形が違う・見せるもの(静止画か動画)が無いときは null。
 * 返すのは { mode("stills" | "video"), seconds(0 = 全部使う, 5〜3600), autoLength(長さは AI が決める), language,
 *           order(利用者の注文の文), must(言ってほしい言葉), avoid(避ける言葉),
 *           clips: [{ index, start, end, still, lines: [{ start, end, text }], keep: [[start, end]](必ず残す場面),
 *                     video(預け入れの印 or null) }],
 *           frames: [{ clip, t, image }],
 *           quick(ふつうの作り方か), price(アプリのボタンに出ていたポイント or null), heard(言葉は機械が聞き取ったものか),
 *           current: [{ clip, start, end }](直しのときの、今の動画の並び),
 *           longest(できあがりをこれより長くしない秒数。0 = 決めない) }(秒はどれも元素材上の秒)。
 * 動画の印の署名は確かめない(src/index.js で利用者ごとに確かめる)
 */
export function parseCutRequest(body) {
  if (!body || typeof body !== "object") return null;
  if (!Array.isArray(body.clips) || body.clips.length === 0 || body.clips.length > CUT_MAX_CLIPS) return null;
  const quick = body.plan === "quick";
  const mode = !quick && body.mode === "video" ? "video" : "stills";
  const clips = [];
  let lineCount = 0;
  let speechChars = 0;
  let videoSeconds = 0;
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
    const keep = [];
    for (const k of Array.isArray(c.keep) ? c.keep.slice(0, MAX_KEEPS_PER_CLIP) : []) {
      if (!Array.isArray(k)) continue;
      const ks = finite(k[0]);
      const ke = finite(k[1]);
      if (ks == null || ke == null) continue;
      const from = round1(Math.max(start, ks));
      const to = round1(Math.min(end, ke));
      if (to > from) keep.push([from, to]);
    }
    let video = null;
    if (mode === "video" && c.still !== true && typeof c.video === "string") {
      if (!VIDEO_TOKEN_PATTERN.test(c.video)) return null;
      video = c.video;
      videoSeconds += end - start;
    }
    clips.push({ index: i, start: round1(start), end: round1(end), still: c.still === true, lines, keep, video });
  }
  if (videoSeconds > CUT_MAX_VIDEO_SECONDS + 5) return null;
  const frames = [];
  for (const f of Array.isArray(body.frames) ? body.frames.slice(0, CUT_MAX_FRAMES) : []) {
    if (!f || typeof f !== "object") continue;
    const clip = finite(f.clip);
    const t = finite(f.t);
    const image = typeof f.image === "string" ? f.image : "";
    if (clip == null || !Number.isInteger(clip) || clip < 0 || clip >= clips.length || t == null) continue;
    // 動画で見せるクリップの静止画は使わない(二重に払わない)
    if (clips[clip].video) continue;
    if (!image || image.length > MAX_IMAGE_CHARS || !/^[A-Za-z0-9+/=]+$/.test(image)) continue;
    frames.push({ clip, t: round1(t), image });
  }
  if (frames.length === 0 && !clips.some((c) => c.video)) return null;
  let seconds = finite(body.seconds);
  if (seconds == null || seconds <= 0) seconds = 0;
  else seconds = Math.min(Math.max(seconds, 5), 3600);
  const language = oneLine(body.language, 20) || "ja";
  const current = [];
  for (const c of Array.isArray(body.current) ? body.current.slice(0, MAX_CURRENT) : []) {
    if (!Array.isArray(c)) continue;
    const [clip, start, end] = c.map(finite);
    if (clip == null || !Number.isInteger(clip) || clip < 0 || clip >= clips.length || start == null || end == null) continue;
    const from = round1(Math.max(clips[clip].start, start));
    const to = round1(Math.min(clips[clip].end, end));
    if (to > from) current.push({ clip, start: from, end: to });
  }
  const price = finite(body.price);
  const longest = finite(body.longest);
  return {
    longest: longest != null && longest >= 5 ? Math.min(longest, 3600) : 0,
    quick, price: price != null && price > 0 ? Math.floor(price) : null, heard: body.heard === true, current,
    mode, seconds, autoLength: body.length === "auto" && seconds === 0, language,
    order: oneLine(body.order, MAX_ORDER_CHARS), must: wordList(body.must), avoid: wordList(body.avoid),
    clips, frames,
  };
}

/** 利用者が書いた文(注文と言葉)。不適切な内容の確かめと見積もりに使う */
export function cutOrderText(parsed) {
  return [parsed.order, ...parsed.must, ...parsed.avoid].filter(Boolean).join("\n");
}

/** 話している言葉の合計の文字数(不適切な内容の確かめと見積もりに使う) */
export function cutSpeechText(parsed) {
  return parsed.clips.flatMap((c) => c.lines.map((l) => l.text)).join("\n");
}

/** 動画で見せる長さの合計(秒) */
export function cutVideoSeconds(parsed) {
  return parsed.clips.reduce((sum, c) => sum + (c.video ? c.end - c.start : 0), 0);
}

/** ふつうの作り方の値段(ポイント): 決まった分 + 素材 1 分ごと。写真のクリップは長さに数えない。
 *  アプリの AICutEditor.price と同じ数え方(1 秒までの端数は切り捨てる) */
export function quickCutPoints(parsed, base, perMinute) {
  const seconds = parsed.clips.reduce((sum, c) => sum + (c.still ? 0 : c.end - c.start), 0);
  return base + perMinute * Math.max(1, Math.ceil((seconds - 1) / 60));
}

/** 確保するポイント(多くてもこれだけ)。入力の見積もり + 答えの上限で計算する */
export function cutReservePoints(parsed, pointsPerDollar) {
  const keeps = parsed.clips.reduce((sum, c) => sum + c.keep.length, 0);
  const textChars = cutSpeechText(parsed).length + cutOrderText(parsed).length + keeps * 12
    + parsed.clips.length * 60 + parsed.frames.length * 20;
  const inputTokens = PROMPT_TOKENS_ESTIMATE + parsed.frames.length * IMAGE_TOKENS_ESTIMATE + textChars
    + cutVideoSeconds(parsed) * VIDEO_TOKENS_PER_SECOND_MAX;
  return usdToPoints((inputTokens * CUT_INPUT_USD_PER_M + CUT_MAX_OUTPUT_TOKENS * CUT_OUTPUT_USD_PER_M) / 1e6, pointsPerDollar);
}

/** 実際に使ったトークン(Responses API の usage)からポイントを出す。読めなければ null */
export function cutCostPoints(usage, pointsPerDollar, quick = false) {
  if (!usage || typeof usage !== "object") return null;
  const input = finite(usage.input_tokens);
  const output = finite(usage.output_tokens);
  if (input == null || output == null) return null;
  const cached = Math.max(0, Math.min(input, finite(usage.input_tokens_details && usage.input_tokens_details.cached_tokens) || 0));
  // 長い入力(272k 超)は全体が倍の値段
  const longContext = input > 272000;
  const inBase = quick ? QUICK_INPUT_USD_PER_M : CUT_INPUT_USD_PER_M;
  const outBase = quick ? QUICK_OUTPUT_USD_PER_M : CUT_OUTPUT_USD_PER_M;
  const inRate = longContext ? inBase * 2 : inBase;
  const outRate = longContext ? outBase * 1.5 : outBase;
  const usd = ((input - cached) * inRate + cached * inRate * 0.05 + output * outRate) / 1e6;
  return usdToPoints(usd, pointsPerDollar);
}

function usdToPoints(usd, pointsPerDollar) {
  return Math.max(1, Math.ceil(usd * pointsPerDollar));
}

const SYSTEM_PROMPT = `You are a professional video editor. You receive the raw footage of one project as a list of clips.
For each clip you get its usable range in seconds, the spoken lines with their times (from captions; may be missing),
and either its video (watch and listen with the video_read tool) or small still frames (each labelled with its clip number and time).

Your job is the cut edit a skilled human editor would do: keep what the story needs and remove what it does not.
- Build a clear flow like 起承転結: intro (sets the scene / hook), development, climax (the most interesting or emotional part), ending (a calm, satisfying close).
- Remove: moments where nothing happens, camera fumbling and pointing at the ground, retakes and false starts (keep only the best/last take),
  repeated explanations of the same point, plain walking/driving with nothing new, many similar shots in a row (keep the best one),
  silence in which nothing changes.
- Keep: complete sentences (never start or end a range in the middle of a spoken line, and leave the last short word or particle its full sound),
  key information, reactions, laughter, the best views and actions.
- An action is one unit. Keep it whole, from the moment it starts until it settles, even when nobody speaks: lifting the food, the bite, the face and
  the comment; a throw and its landing; a reveal and the reaction. Never cut away in the middle, and never keep only half of it: keep it or drop it.
- Silence is not always dead air. Keep the pause before a punchline or an answer, a look, a first bite, a shared laugh.
- "pauses": after your cut, the app shortens silent gaps of 0.6 seconds or more inside the ranges you keep. List here the silent moments inside "keep"
  that must stay at full length because they work: that pause, look, bite or reveal. At most 12. Leave out ordinary gaps between sentences.
- Keep a set-up together with its pay-off (a question and its answer, a plan and its result, a joke and its later call-back). If you drop one, drop both.
- A retake is the same sentence started again. These are NOT retakes: saying a word twice on purpose, correcting a fact ("tomorrow, no, the day after"),
  two people saying the same thing. When people laugh at a stumble, it is a moment worth keeping, not a mistake.
  When you do drop a retake, drop the failed attempt completely, with its "sorry" or "once more", and keep the good one from its first word.
- Each kept range should be at least 1.5 seconds, except very short punchy reactions. Prefer range edges between spoken lines and where the camera is steady.
- For video clips: first get an overview of the whole clip (low frame rate, with audio), then look closer only where a cut decision is unclear. Do not re-read parts you already understand.
- Use only times that exist inside each clip's range, in the time base stated for that clip.
- Keep the footage order unless a different order clearly tells the story better (then put the ranges in playing order).
- The user's request, when given, comes before the general rules above. Judge it against what is really in the footage.
  Ranges marked in it as candidates were guessed without watching: check them yourself and keep them only if they fit.
- Ranges marked MUST KEEP were chosen by the user by hand: include every one of them completely in "keep".
- "removed": the main parts you cut and why, so the user can check and bring one back. Merge neighbours, skip gaps under 1 second,
  at most 25 entries, the most important first. Say concretely what is there and why it went (for example: "second explanation of the price, same as 0:40"), under 40 characters.
- "moments": the 2 to 4 moments that make THIS footage worth watching and that your cut keeps, in playing order: what a friend would talk about afterwards
  (the face at the first bite, the pause while someone searches for a word, a joke and its later call-back). Each is one range of 2 to 15 seconds inside "keep".
  "words" is one short line to the user, in the user's language, that names exactly what is there and says it stays
  (for example 「ひと口目の表情を残しました」 or "Kept your face at the first bite"): under 20 Japanese characters, or under 45 letters in other languages.
  Only what you really saw or heard; from stills without spoken lines, name only what the stills show. No praise and no general words such as "a good scene".
  Give fewer, or none, when nothing stands out.
- "requests": split the user's request into its separate wishes (at most 8) and say for each one honestly whether this cut fulfils it.
  "request" is the wish in the user's own words, as short as possible (under 15 characters). "note" is one plain fact (under 30 characters) or empty.
  You only choose and order ranges. Music, captions, colours, effects, zooms and titles are outside your control: mark those as "not_mine". Empty when there is no request.
- Write reasons, words, notes and part titles in the user's language.`;

/** Responses API に渡す本文。fileIDs: 動画で見せるクリップの番号 → OpenAI の file id(署名を確かめたもの) */
export function cutPayload(parsed, fileIDs = {}) {
  const content = [];
  // いまのプランで書き出せる長さ。長さはきっちり守られないので少し短めに伝える(頼まれた長さより短くは言わない)
  const most = parsed.longest > 0 && (parsed.seconds > 0 || parsed.autoLength)
    ? ` The finished video must never be longer than ${Math.floor(Math.max(parsed.longest * 0.95, Math.min(parsed.seconds, parsed.longest)))} seconds in total.` : "";
  const target = parsed.seconds > 0
    ? `Target length of the finished video: about ${Math.round(parsed.seconds)} seconds (stay within ±15%; MUST KEEP ranges may push it over). The user picked this length: if the request below names another total length, keep to this one and say so in "requests".`
    : parsed.autoLength ? "No fixed length: choose the length at which this footage is most worth watching to the end. Cut everything that does not earn its place, but keep all the points needed to follow the story."
    : "No fixed length: the user chose to use all of the footage. Keep every scene and topic of every clip. Remove only dead air, false starts, repeated takes and clearly unusable shots (accidental recording, camera pointed at the ground). Do not shorten the story.";
  const wishes = [];
  if (parsed.order) wishes.push(`User's request: ${JSON.stringify(parsed.order)}`);
  if (parsed.must.length) wishes.push(`These words must be spoken or stay in the finished video (keep at least one complete line for each): ${JSON.stringify(parsed.must)}`);
  if (parsed.avoid.length) wishes.push(`Avoid keeping lines that contain these words: ${JSON.stringify(parsed.avoid)}`);
  if (parsed.current.length) {
    // 直し: 言われたこと以外は変えない
    wishes.push(`The user already has this cut, in playing order (clip: start–end): ${parsed.current.map((c) => `${c.clip}: ${c.start}–${c.end}`).join(", ")}
The newest wish in the request asks for a change to THIS cut. Change only what it asks for and keep every other range and the order as they are. Answer with the whole new cut in "keep".`);
  }
  if (parsed.heard) wishes.push("The spoken lines were recognised by a machine: small mistakes are normal, so judge them by their meaning.");
  content.push({ type: "input_text", text: [target + most, ...wishes, `User language: ${parsed.language}`, "Clips:"].join("\n") });
  const keepLine = (clip, base) => clip.keep.length
    ? "\n  MUST KEEP: " + clip.keep.map(([a, b]) => `${round1(a - base)}–${round1(b - base)}`).join(", ") : "";
  let usesVideo = false;
  for (const clip of parsed.clips) {
    const fileID = clip.video ? fileIDs[clip.index] : null;
    if (fileID) {
      // 動画のファイルは使う範囲だけを切り出したもの。答えも言葉も、ファイルの先頭からの秒で扱う
      const length = round1(clip.end - clip.start);
      const lines = clip.lines.length
        ? clip.lines.map((l) => `  [${round1(l.start - clip.start)}–${round1(l.end - clip.start)}] ${l.text}`).join("\n")
        : "  (no captions; listen to the audio)";
      content.push({ type: "input_text", text: `Clip ${clip.index}: video, ${length}s long. Time base: seconds from the start of this clip's video file (0–${length}).${keepLine(clip, clip.start)}\n${lines}` });
      content.push({ type: "input_video_reference", execution: "server", file_id: fileID });
      usesVideo = true;
      continue;
    }
    const head = `Clip ${clip.index}: ${clip.still ? "photo" : "video shown as stills"}, usable range ${clip.start}s–${clip.end}s. Time base: source seconds.`;
    const lines = clip.lines.length
      ? clip.lines.map((l) => `  [${l.start}–${l.end}] ${l.text}`).join("\n")
      : "  (no spoken lines)";
    content.push({ type: "input_text", text: head + keepLine(clip, 0) + "\n" + lines });
  }
  if (parsed.frames.length) {
    content.push({ type: "input_text", text: "Still frames (clip, time in seconds):" });
    for (const f of parsed.frames) {
      content.push({ type: "input_text", text: `clip ${f.clip} t=${f.t}` });
      // 送る静止画は長い辺 320px なので、ふつうの作り方では細かく見る指定をしない(値段が決まっているため)
      content.push({ type: "input_image", image_url: "data:image/jpeg;base64," + f.image, detail: parsed.quick ? "low" : "auto" });
    }
  }
  const payload = {
    model: parsed.quick ? QUICK_MODEL : CUT_MODEL,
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
          required: ["parts", "keep", "pauses", "moments", "removed", "requests", "notes"],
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
            pauses: {
              type: "array",
              items: {
                type: "object",
                additionalProperties: false,
                required: ["clip", "start", "end"],
                properties: { clip: { type: "integer" }, start: { type: "number" }, end: { type: "number" } },
              },
            },
            moments: {
              type: "array",
              items: {
                type: "object",
                additionalProperties: false,
                required: ["clip", "start", "end", "words"],
                properties: {
                  clip: { type: "integer" }, start: { type: "number" }, end: { type: "number" }, words: { type: "string" },
                },
              },
            },
            removed: {
              type: "array",
              items: {
                type: "object",
                additionalProperties: false,
                required: ["clip", "start", "end", "reason"],
                properties: {
                  clip: { type: "integer" }, start: { type: "number" }, end: { type: "number" }, reason: { type: "string" },
                },
              },
            },
            requests: {
              type: "array",
              items: {
                type: "object",
                additionalProperties: false,
                required: ["request", "result", "note"],
                properties: {
                  request: { type: "string" },
                  result: { type: "string", enum: ["done", "partly", "not_done", "not_mine"] },
                  note: { type: "string" },
                },
              },
            },
            notes: { type: "string" },
          },
        },
      },
    },
  };
  if (usesVideo) {
    payload.tools = [{ type: "video_read", execution: "server" }];
    payload.max_tool_calls = CUT_MAX_TOOL_CALLS;
  }
  return payload;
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
 * AI の答えを確かめる: クリップ番号は送られたものだけ、動画で見せたクリップはファイルの秒を元素材の秒に直し、
 * 秒はクリップの範囲の中、0.5 秒より短い所は捨てる、同じクリップで重なる所はつなぐ(順番は AI の順のまま)。
 * 残す所が無ければ null。videoClips: 動画で見せたクリップの番号の集まり。
 * 返すのは { keep: [{ clip, start, end, part, reason }](元素材上の秒), parts: [{ part, title }],
 *           pauses: [{ clip, start, end }](残す所の中の、詰めずに残す間。元素材上の秒),
 *           moments: [{ clip, start, end, words }](残した見どころと、利用者に見せる一言。残す所の中だけ),
 *           removed: [{ clip, start, end, reason }](削った所の理由), requests: [{ request, result, note }](注文への答え), notes }
 */
export function sanitizeCut(answer, parsed, videoClips = new Set()) {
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
    if (videoClips.has(clip)) {
      start += range.start;
      end += range.start;
    }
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
  // 詰めずに残す間: 残す所の中にある分だけ
  const pauses = [];
  for (const p of Array.isArray(answer.pauses) ? answer.pauses.slice(0, 60) : []) {
    const clip = finite(p && p.clip);
    const a = finite(p && p.start);
    const b = finite(p && p.end);
    if (clip == null || !Number.isInteger(clip) || clip < 0 || clip >= parsed.clips.length || a == null || b == null) continue;
    const base = videoClips.has(clip) ? parsed.clips[clip].start : 0;
    for (const k of keep) {
      if (k.clip !== clip || pauses.length >= MAX_PAUSES) continue;
      const start = round1(Math.max(k.start, Math.min(a, b) + base));
      const end = round1(Math.min(k.end, Math.max(a, b) + base, start + MAX_PAUSE_SECONDS));
      if (end - start >= 0.3) pauses.push({ clip, start, end });
    }
  }
  // 残した見どころ: 本当に残す所に入っている分だけ(ほとんど入っていないものは、言葉と中身が食い違うので捨てる)
  const moments = [];
  for (const m of Array.isArray(answer.moments) ? answer.moments.slice(0, 20) : []) {
    const clip = finite(m && m.clip);
    const a = finite(m && m.start);
    const b = finite(m && m.end);
    const words = oneLine(m && m.words, 60);
    if (moments.length >= MAX_MOMENTS || clip == null || !Number.isInteger(clip) || clip < 0 || clip >= parsed.clips.length) continue;
    if (a == null || b == null || !words || moments.some((o) => o.words === words)) continue;
    const base = videoClips.has(clip) ? parsed.clips[clip].start : 0;
    const from = Math.min(a, b) + base;
    const to = Math.max(a, b) + base;
    let best = null;
    for (const k of keep) {
      if (k.clip !== clip) continue;
      const start = Math.max(k.start, from);
      const end = Math.min(k.end, to);
      if (end > start && (!best || end - start > best.end - best.start)) best = { start, end };
    }
    if (!best || best.end - best.start < 0.5 || best.end - best.start < (to - from) * 0.5) continue;
    moments.push({ clip, start: round1(best.start), end: round1(best.end), words });
  }
  const removed = [];
  for (const r of Array.isArray(answer.removed) ? answer.removed.slice(0, MAX_REMOVED) : []) {
    const clip = finite(r && r.clip);
    const a = finite(r && r.start);
    const b = finite(r && r.end);
    const reason = oneLine(r && r.reason, 80);
    if (clip == null || !Number.isInteger(clip) || clip < 0 || clip >= parsed.clips.length || a == null || b == null || !reason) continue;
    const range = parsed.clips[clip];
    const base = videoClips.has(clip) ? range.start : 0;
    const start = round1(Math.max(range.start, Math.min(a, b) + base));
    const end = round1(Math.min(range.end, Math.max(a, b) + base));
    if (end > start) removed.push({ clip, start, end, reason });
  }
  const requests = [];
  // 注文が無いのに答えを作っても出さない
  for (const q of parsed.order && Array.isArray(answer.requests) ? answer.requests.slice(0, MAX_REQUESTS) : []) {
    const request = oneLine(q && q.request, 80);
    if (!request || !["done", "partly", "not_done", "not_mine"].includes(q.result)) continue;
    requests.push({ request, result: q.result, note: oneLine(q.note, 120) });
  }
  return { keep, parts, pauses, moments, removed, requests, notes: oneLine(answer.notes, 300) };
}
