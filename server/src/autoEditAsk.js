// =====================================================================
// おまかせ編集の会話の「質問」(POST /v1/autoedit/ask)の、AI に渡す前と後の部分。
// - 本文はオーダー読み取り(/v1/autoedit/plan)と同じ形(src/autoEditPlan.js の parsePlanRequest)。動画・画像は受け取らない
// - AI は、依頼と場面の一覧を読み、決めないと仕上がりが変わる所だけを、選べる形で 2 つまで聞く
// - 長さ・作り方はアプリが自分で聞くので、ここでは聞かせない
// ポイントの確保と AI の呼び出しは src/index.js の autoEditAsk
// =====================================================================

import { planShotLines } from "./autoEditPlan.js";

export const ASK_MAX_QUESTIONS = 2;
const MAX_CHOICES = 4;
const MAX_CHOICE_SHOTS = 8;
const MAX_QUESTION_CHARS = 80;
const MAX_LABEL_CHARS = 30;

const ASK_INSTRUCTIONS = `You are the editor of a video app. Before cutting, you ask the user the few questions whose answers really change the result.
You get the user's request and a numbered list of shots from their own footage (you cannot see the video).
Each shot line is: id | clip number | start-end seconds inside that clip | score | when it was recorded | what is seen (on-device image labels in English; guesses) | what is said, if anything.
Reply with ONE JSON object only, no other text:
{"questions": [{"question": "short question", "shot": shot id the question is about, or null,
  "choices": [{"label": "short answer", "shots": [shot ids this answer is about], "effect": "keep" | "drop" | "none"}]}]}
Rules:
- At most ${ASK_MAX_QUESTIONS} questions, the most important first. Ask nothing that the request already answers. If nothing important is unclear, return {"questions": []}.
- Good questions are concrete and come from this footage: which of two takes or repeated explanations to keep, whether a certain line is the punchline the user means, whether a side story may go.
- Never ask about the length, music, captions, colours, effects, titles or the tool to use. Never ask for free text.
- Refer to a moment by what is said or seen there (quote a few words), never by its id.
- 2 to ${MAX_CHOICES} choices, each different, each under 15 words. Do not add "leave it to you"; the app adds that.
- "effect": "keep" when choosing it means those shots must stay, "drop" when those shots should go, otherwise "none". "keep" and "drop" need at least one id in "shots".
- Use only ids from the list. Never claim something the list does not show.
- Plain words, no editing jargon. Write in the language of the request.`;

/** AI に渡す messages(system と user の 2 つ) */
export function askMessages(parsed) {
  return [
    { role: "system", content: ASK_INSTRUCTIONS },
    { role: "user", content: ["Request: " + parsed.order, parsed.language ? "App language: " + parsed.language : "",
      "Shots (" + parsed.shots.length + "):", ...planShotLines(parsed)].filter(Boolean).join("\n") },
  ];
}

function oneLine(value, max) {
  if (typeof value !== "string") return "";
  return value.replace(/[\u0000-\u001f\u007f]+/g, " ").replace(/\s+/g, " ").trim().slice(0, max);
}

/**
 * AI の答えを確かめる。ids は送られた場面の id。返すのは [{ question, shot, choices: [{ label, shots, effect }] }]。
 * - id は送られたものだけ。場面の無い keep / drop は none にする
 * - 同じ答えは 1 つにし、選べるものが 2 つ無い質問は捨てる
 */
export function sanitizeQuestions(raw, ids) {
  const valid = new Set(ids);
  const questions = [];
  for (const q of raw && Array.isArray(raw.questions) ? raw.questions.slice(0, 10) : []) {
    if (!q || typeof q !== "object") continue;
    const question = oneLine(q.question, MAX_QUESTION_CHARS);
    if (!question) continue;
    const choices = [];
    for (const c of Array.isArray(q.choices) ? q.choices.slice(0, 10) : []) {
      const label = oneLine(c && c.label, MAX_LABEL_CHARS);
      if (!label || choices.some((o) => o.label === label) || choices.length >= MAX_CHOICES) continue;
      const shots = [...new Set((Array.isArray(c.shots) ? c.shots : []).filter((id) => valid.has(id)))].slice(0, MAX_CHOICE_SHOTS);
      const effect = shots.length && (c.effect === "keep" || c.effect === "drop") ? c.effect : "none";
      choices.push({ label, shots, effect });
    }
    if (choices.length < 2) continue;
    questions.push({ question, shot: valid.has(q.shot) ? q.shot : null, choices });
    if (questions.length >= ASK_MAX_QUESTIONS) break;
  }
  return questions;
}
