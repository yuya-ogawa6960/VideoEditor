// =====================================================================
// おまかせ編集の「AI のオーダー読み取り」(POST /v1/autoedit/plan)の、AI に渡す前と後の部分。
// - アプリは、オーダーの文・頼んだ長さ・スタイルと、場面の候補の短い一覧(id・クリップ番号・秒・点数・
//   端末の Vision で見た写っているもの・話している言葉の一部・撮った時刻)を送る。動画・画像は送らない
// - parsePlanRequest: 送られた本文を確かめて小さくする(形が違えば null。多すぎる分は切る)
// - planMessages: AI(チャット)に渡す文を作る
// - sanitizePlan: AI の答えを確かめる(id は送られた候補のものだけ・値の範囲・重なり)
// ポイントの確保と AI の呼び出しは src/index.js の autoEditPlan
// =====================================================================

/** 本文(JSON の文字列)の上限。場面 150 件 × 1 件 300 字ほど */
export const PLAN_MAX_BODY_CHARS = 64 * 1024;
export const PLAN_MAX_ORDER_CHARS = 500;
export const PLAN_MAX_SHOTS = 150;
const MAX_LABELS = 6;
const MAX_LABEL_CHARS = 30;
const MAX_SPEECH_CHARS = 120;
const MAX_NOTES_CHARS = 200;
const MAX_MOOD_CHARS = 40;
/** アプリの AutoEditStyle の raw value(Sources/Model/Phase4Models.swift) */
export const PLAN_STYLES = ["documentary", "vlog", "short", "family", "howto"];
export const PLAN_PACES = ["slow", "normal", "fast"];
/** 曲の雰囲気。アプリの BGMMood の raw value(Sources/Model/BGMLibraryModels.swift)のうち、オーダーで頼まれそうなもの */
export const PLAN_MOODS = ["bright", "calm", "stylish", "emotional", "energetic", "cute", "tense", "natural", "party", "mysterious", "dance", "classical"];
const ID_PATTERN = /^[A-Za-z0-9_-]{1,40}$/;

function finite(value) {
  const n = typeof value === "string" && value.trim() !== "" ? Number(value) : value;
  return typeof n === "number" && Number.isFinite(n) ? n : null;
}

function oneLine(value, max) {
  if (typeof value !== "string") return "";
  return value.replace(/[\u0000-\u001f\u007f]+/g, " ").replace(/\s+/g, " ").trim().slice(0, max);
}

/** 撮った時刻: ISO の文字列か、1970 年からの秒(ミリ秒でもよい)。読めなければ "" */
function recordedText(value) {
  let ms = null;
  const n = finite(value);
  if (n != null) ms = n > 1e11 ? n : n * 1000;
  else if (typeof value === "string" && value.length <= 40) ms = Date.parse(value);
  if (ms == null || !Number.isFinite(ms)) return "";
  // 2000 年〜2100 年だけ
  if (ms < 946684800000 || ms > 4102444800000) return "";
  return new Date(ms).toISOString().slice(0, 16).replace("T", " ");
}

/**
 * 送られた本文(JSON を読んだもの)を確かめる。形が違う・候補が無いときは null。
 * 返すのは { order, seconds(null か 0 か 5〜3600), style(null か PLAN_STYLES), language, shots: [{ id, clip, start, end, score, labels, speech, recorded }] }
 */
export function parsePlanRequest(body) {
  if (!body || typeof body !== "object") return null;
  const order = oneLine(body.order, PLAN_MAX_ORDER_CHARS);
  if (!order) return null;
  if (!Array.isArray(body.shots) || body.shots.length === 0) return null;
  const shots = [];
  const seen = new Set();
  for (const s of body.shots.slice(0, PLAN_MAX_SHOTS)) {
    if (!s || typeof s !== "object") continue;
    const id = typeof s.id === "number" ? String(s.id) : s.id;
    if (typeof id !== "string" || !ID_PATTERN.test(id) || seen.has(id)) continue;
    const start = finite(s.start);
    const end = finite(s.end);
    if (start == null || end == null || start < 0 || end <= start || end > 86400) continue;
    seen.add(id);
    const clip = finite(s.clip);
    const score = finite(s.score);
    const rawLabels = Array.isArray(s.labels) ? s.labels : typeof s.labels === "string" ? s.labels.split(",") : [];
    const labels = [];
    for (const l of rawLabels) {
      const text = oneLine(typeof l === "string" ? l : "", MAX_LABEL_CHARS);
      if (text && !labels.includes(text)) labels.push(text);
      if (labels.length >= MAX_LABELS) break;
    }
    shots.push({
      id,
      clip: clip == null ? null : Math.max(0, Math.min(9999, Math.round(clip))),
      start: Math.round(start * 10) / 10,
      end: Math.round(end * 10) / 10,
      score: score == null ? null : Math.round(Math.max(0, Math.min(1, score)) * 100) / 100,
      labels,
      speech: oneLine(s.speech, MAX_SPEECH_CHARS),
      recorded: recordedText(s.recorded),
    });
  }
  if (shots.length === 0) return null;
  const secondsValue = finite(body.seconds);
  let seconds = null;
  if (secondsValue != null) seconds = secondsValue <= 0 ? 0 : Math.min(Math.max(secondsValue, 5), 3600);
  const style = typeof body.style === "string" && PLAN_STYLES.includes(body.style.toLowerCase()) ? body.style.toLowerCase() : null;
  const language = typeof body.language === "string" && /^[a-z]{2,3}(-[A-Za-z0-9]{2,8})*$/.test(body.language) ? body.language : null;
  return { order, seconds, style, language, shots };
}

const PLAN_INSTRUCTIONS = `You plan an automatic video edit. You get the user's request and a numbered list of candidate shots cut from their own footage.
Each shot line is: id | clip number | start-end seconds inside that clip | score 0-1 (higher = livelier, better framed) | when it was recorded | what is seen (on-device image labels in English; guesses) | what is said, if anything.
Reply with ONE JSON object only, no other text:
{"style": "documentary" | "vlog" | "short" | "family" | "howto" | null,
 "seconds": target length in seconds, 0 = use all footage, or null,
 "pace": "slow" | "normal" | "fast" | null,
 "music": {"wanted": true or false, "mood": ${PLAN_MOODS.map((m) => '"' + m + '"').join(" | ")} | null} or null,
 "shotOrder": [shot ids in the order they should play],
 "mustInclude": [shot ids the request clearly asks for],
 "exclude": [shot ids the request clearly rules out],
 "openingShot": shot id or null,
 "endingShot": shot id or null,
 "notes": "one short sentence in the language of the request saying what you understood"}
Rules:
- Use only ids from the list. Never invent ids.
- Set a field only when the request says something about it. Otherwise use null (or [] for lists).
- shotOrder: only when the request is about order or flow (for example "end with the sunset", "start with the most exciting part", "in the order it happened"). List the shots you would use, in playback order; leave out weak or unrelated shots. Otherwise [].
- "more of X" (for example "more beach scenes") means: put the shots that show X in mustInclude.
- "start with the exciting part" means: openingShot = the shot with the highest score that fits.
- "end with X" means: endingShot = the best shot showing X.
- Rule-outs (for example "no shaky shots", "no dark scenes", "don't use the part where I'm eating") go to exclude, matched against labels and speech. Labels may include "shaky", "blurry", "dark". If nothing matches, leave exclude empty.
- Match labels loosely and across languages (beach, ocean, sea, shore, coast = 海 / playa / praia; sunset, sunrise, dusk = 夕日 / 夕焼け).
- Never exclude every shot.
- Music: "bright song" → {"wanted": true, "mood": "bright"}; "no music" → {"wanted": false}.`;

/** 場面の一覧(1 場面 1 行) */
export function planShotLines(parsed) {
  return parsed.shots.map((s) => {
    const parts = [
      s.id,
      s.clip == null ? "clip ?" : "clip " + (s.clip + 1),
      s.start.toFixed(1) + "-" + s.end.toFixed(1) + "s",
      "score " + (s.score == null ? "?" : s.score.toFixed(2)),
      s.recorded ? "recorded " + s.recorded : "recorded ?",
      s.labels.length ? "seen: " + s.labels.join(", ") : "seen: ?",
    ];
    if (s.speech) parts.push('says: "' + s.speech.replace(/"/g, "'") + '"');
    return parts.join(" | ");
  });
}

/** AI に渡す messages(system と user の 2 つ) */
export function planMessages(parsed) {
  const lines = planShotLines(parsed);
  const settings = [];
  if (parsed.seconds != null) settings.push("target length " + (parsed.seconds === 0 ? "all footage" : parsed.seconds + " s"));
  if (parsed.style) settings.push("style " + parsed.style);
  if (parsed.language) settings.push("app language " + parsed.language);
  const user = [
    "Request: " + parsed.order,
    settings.length ? "Current app settings: " + settings.join(", ") : "",
    "Shots (" + parsed.shots.length + "):",
    ...lines,
  ].filter(Boolean).join("\n");
  return [
    { role: "system", content: PLAN_INSTRUCTIONS },
    { role: "user", content: user },
  ];
}

/** AI の答えの文(JSON。前後に余計な文があっても { … } を探す)を読む。読めなければ null */
export function parsePlanContent(content) {
  if (typeof content !== "string") return null;
  const start = content.indexOf("{");
  const end = content.lastIndexOf("}");
  if (start < 0 || end <= start) return null;
  try {
    const value = JSON.parse(content.slice(start, end + 1));
    return value && typeof value === "object" && !Array.isArray(value) ? value : null;
  } catch (_) {
    return null;
  }
}

/**
 * AI の答え(parsePlanContent の結果)を確かめて、アプリに返す形にする。ids は送られた候補の id の配列。
 * - id は候補にあるものだけ(数字で返ってきたら文字にする)。同じ id は 1 回だけ
 * - exclude にある id は、ほかのどこにも入れない。全部を exclude にしたときは exclude を空にする
 * - openingShot と endingShot が同じなら endingShot を外す(候補が 1 つのときは除く)
 * - 中身の無い項目は入れない(全部無ければ {})
 */
export function sanitizePlan(raw, ids) {
  const valid = new Set(ids);
  const plan = {};
  if (!raw || typeof raw !== "object") return plan;
  const idOf = (value) => {
    const id = typeof value === "number" && Number.isFinite(value) ? String(value) : typeof value === "string" ? value.trim() : "";
    return valid.has(id) ? id : null;
  };
  const idList = (value) => {
    const out = [];
    if (!Array.isArray(value)) return out;
    for (const v of value.slice(0, ids.length * 2)) {
      const id = idOf(v);
      if (id && !out.includes(id)) out.push(id);
    }
    return out;
  };

  const style = typeof raw.style === "string" ? raw.style.toLowerCase().trim() : "";
  if (PLAN_STYLES.includes(style)) plan.style = style;
  const seconds = finite(raw.seconds);
  if (seconds != null) plan.seconds = seconds <= 0 ? 0 : Math.round(Math.min(Math.max(seconds, 5), 3600));
  const pace = typeof raw.pace === "string" ? raw.pace.toLowerCase().trim() : "";
  if (PLAN_PACES.includes(pace)) plan.pace = pace;
  if (raw.music && typeof raw.music === "object" && typeof raw.music.wanted === "boolean") {
    plan.music = { wanted: raw.music.wanted };
    const mood = oneLine(raw.music.mood, MAX_MOOD_CHARS).toLowerCase();
    if (raw.music.wanted && PLAN_MOODS.includes(mood)) plan.music.mood = mood;
  }

  let exclude = idList(raw.exclude);
  if (exclude.length >= ids.length) exclude = [];
  const excluded = new Set(exclude);
  const keep = (id) => id && !excluded.has(id);
  const shotOrder = idList(raw.shotOrder).filter(keep);
  const mustInclude = idList(raw.mustInclude).filter(keep);
  const opening = idOf(raw.openingShot);
  let ending = idOf(raw.endingShot);
  if (ending && ending === opening && ids.length > 1) ending = null;
  if (shotOrder.length) plan.shotOrder = shotOrder;
  if (mustInclude.length) plan.mustInclude = mustInclude;
  if (exclude.length) plan.exclude = exclude;
  if (keep(opening)) plan.openingShot = opening;
  if (keep(ending)) plan.endingShot = ending;
  const notes = oneLine(raw.notes, MAX_NOTES_CHARS);
  if (notes) plan.notes = notes;
  return plan;
}
