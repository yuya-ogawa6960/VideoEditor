import { test } from "node:test";
import assert from "node:assert/strict";
import { finishAsk, askMessages } from "../src/autoEditAsk.js";
import { parsePlanRequest } from "../src/autoEditPlan.js";

const parsed = {
  ...parsePlanRequest({ order: "ケーキ食べるやつ", language: "ja", shots: [
    { id: "s0", clip: 0, start: 0, end: 6, speech: "このケーキ、甘いね" },
    { id: "s1", clip: 0, start: 4, end: 8, speech: "すごくおいしい" },
    { id: "s2", clip: 1, start: 0, end: 5, labels: ["cake"] },
  ] }),
  wantsProposal: true,
};
const item = (id, quote, action = "keep") => ({ action, shots: [id], quote });
const result = (proposal = {}, questions = [], input = parsed) =>
  finishAsk({ questions, proposal: { approach: "tasting", ...proposal } }, input.shots.map(s => s.id), input);
const choice = (id, label) => ({ shots: [id], label, effect: "keep" });

test("提案は明示した場合だけ。同じ依頼で従来の質問は変えない", () => {
  const old = { ...parsed, wantsProposal: false };
  assert.doesNotMatch(askMessages(old)[0].content, /"proposal"/);
  assert.match(askMessages(parsed)[0].content, /"proposal"/);
  assert.deepEqual(result({}, [], old), { questions: [] });
  assert.equal(finishAsk({}, [], parsed), null);
  assert.deepEqual(result({ approach: "__proto__" }), { questions: [] });
});

test("根拠は同じ発話内の部分文字列。別場面・推測・未知の ID・重複・対立する短縮を採らない", () => {
  const { proposal: p } = result({ summary: "田中さんが二口食べた", scenes: [
    item("s1", "おいしい", "shorten"), item("s1", "おいしい"), item("s1", "すごく"),
    item("s0", "おいしい"), item("s2", "cake"), item("s9", "甘いね"), item("s0", ""),
    { shots: ["s0", "s9"], action: "keep", quote: "甘いね" }, item("s0", "甘いね", "drop"),
    { ...item("s0", "甘いね", "shorten"), label: "田中さん" },
  ] });
  assert.equal(p.scenes.length, 2);
  assert.deepEqual(p.scenes.map(({ label, ...rest }) => rest), [item("s1", "おいしい"), item("s0", "甘いね", "shorten")]);
  assert.doesNotMatch(JSON.stringify(p), /田中/);
  assert.match(p.summary, /あれば/);
});

test("字幕なしなら質問・引用を捏造せず、方針と設定だけ", () => {
  const input = { ...parsed, shots: parsed.shots.map(s => ({ ...s, speech: "" })) };
  const r = result({ scenes: [item("s0", "甘いね")], music: "off" },
    [{ choices: [choice("s0", "甘いね"), choice("s1", "おいしい")] }], input);
  assert.deepEqual(r.questions, []);
  assert.deepEqual(r.proposal.scenes, []);
  assert.equal(r.proposal.music, "off");
});

test("質問は実在する別々の発話の選択、最大一つ。提案との重複なし", () => {
  const one = choice("s0", "甘いね");
  const two = choice("s1", "おいしい");
  const q = { question: "田中さん？", choices: [one, one, two, choice("s9", "田中さん")] };
  const r = result({ scenes: [item("s0", "甘いね")] }, [{ choices: [one, one] }, q, q]);
  assert.equal(r.questions.length, 1);
  assert.deepEqual(r.questions[0].choices, [one, two]);
  assert.deepEqual(r.proposal.scenes, []);
  assert.doesNotMatch(JSON.stringify(r), /田中/);
});

test("同一クリップの重なりを除いた 13 秒まで。範囲外・無効な設定は null", () => {
  for (const seconds of [4, 10.5, 14, "12", 3601]) {
    const p = result({ seconds, style: "fun", pace: "max", music: "theme" }).proposal;
    assert.deepEqual([p.seconds, p.style, p.pace, p.music], [null, null, null, null]);
  }
  const p = result({ seconds: 13, style: "vlog", pace: "normal", music: "auto" }).proposal;
  assert.deepEqual([p.seconds, p.style, p.pace, p.music], [13, "vlog", "normal", "auto"]);
});
