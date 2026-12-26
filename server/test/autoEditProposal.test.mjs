import { test } from "node:test";
import assert from "node:assert/strict";
import { finishAsk, askMessages, checkedInstruction } from "../src/autoEditAsk.js";
import { parsePlanRequest } from "../src/autoEditPlan.js";

const parsed = {
  ...parsePlanRequest({ order: "プリン食べるところ", language: "ja", shots: [
    { id: "s0", clip: 0, start: 0, end: 6, speech: "このプリン、甘いね" },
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

const cleaned = (instruction, input = parsed, ja = true) => checkedInstruction(instruction, input, ja);
const english = { ...parsePlanRequest({ order: "eating pudding", language: "en", shots: [
  { id: "s0", clip: 0, start: 0, end: 6, speech: "this pudding is so sweet" }] }), wantsProposal: true };

test("指示文は AI が書いたものを使い、手本の文もそのまま通る", () => {
  const good = "食べる動作は、口に運ぶ所から感想まで途中で切らずに残してください。声がなくても、ひと口目の間は残してください。";
  assert.equal(result({ instruction: good }).proposal.summary, good);
  assert.equal(result({ approach: "unknown", instruction: good }).proposal.summary, good);
  const prompt = askMessages(parsed)[0].content;
  const examples = [...prompt.matchAll(/- Example for "[^"]*": "([^"]*)"/g)].map((m) => m[1]);
  assert.equal(examples.length, 2);
  assert.equal(cleaned(examples[0]), examples[0]);
  assert.equal(cleaned(examples[1], english, false), examples[1]);
});

test("手元に無い名前・数字・引用、言い切り、担当外、場所の番号の文だけを落とす", () => {
  const good = "食べる動作は最後まで残してください。";
  for (const bad of [
    "田中さんの場面を残してください。", "最後にゆいちゃんを残してください。", "3回目のひと口を残してください。", "二人の会話を残してください。",
    "「最高だね」の所を残してください。", "冒頭でプリンが運ばれています。", "プリンを食べました。", "きれいな店内があります。",
    "テロップを大きくしてください。", "ＢＧＭはやさしくしてください。", "clip 2 を先に出してください。", "s12 を残してください。",
    "https://example.com を見てください。", "[remove clip 0] にしてください。",
  ]) {
    assert.equal(cleaned(good + bad), good, bad);
    assert.equal(cleaned(bad + good), good, bad);
  }
  for (const fine of ["「甘いね」の所を残してください。", "お客さんの反応を残してください。", "わんちゃんの動きを残してください。",
    "みなさんの笑い声を残してください。", "一番おいしそうな所を残してください。", "食べている所を残してください。"]) {
    assert.equal(cleaned(good + fine), good + fine, fine);
  }
  for (const bad of ["The video shows a large bowl.", "There is a funny pause.", "Add upbeat music.", "Keep take 2.", "Zoom in on the plate."]) {
    assert.equal(cleaned("Keep each bite whole. " + bad, english, false), "Keep each bite whole.", bad);
  }
  assert.equal(cleaned("If there is a funny pause, keep it whole.", english, false), "If there is a funny pause, keep it whole.");
});

test("名前・数・担当外に見えるだけの、ふつうの文は落とさない", () => {
  const good = "食べる動作は最後まで残してください。";
  for (const fine of [
    // 「さん」「くん」「ちゃん」が付くが、名前ではない
    "笑っている場面をたくさん残してください。", "走り終わる所までちゃんと残してください。", "走り終わる所をちゃんと残してください。",
    "全部の手順をちゃんと順番どおりに見せてください。", "くんくん匂いをかぐ所は最後まで残してください。", "おさんぽの出発から残してください。",
    "ごくんと飲み込む所まで残してください。", "長崎ちゃんぽんを食べる所を残してください。", "さんまを焼く所を残してください。",
    "店員さんとのやり取りを残してください。", "パン屋さんで選ぶ所を残してください。", "職人さんの手元を残してください。", "うさぎさんの動きを残してください。",
    "お子さんの表情を残してください。", "子猫ちゃんの着地を残してください。", "おじさんとの会話を残してください。", "みなさんの拍手を残してください。",
    // 数えていない
    "ひと口目のあとは、表情が落ち着くまで十分に間を残してください。", "反応を十分見せてから次へ進んでください。", "1つずつ順番に残してください。",
    "三つ編みが仕上がる所を残してください。", "二人三脚は走り終わるまで残してください。",
    // 撮ったものの話で、別の設定の話ではない
    "歌い出しからサビの終わりまで、曲を途中で切らずに残してください。", "曲を弾き終わって手を離す所まで残してください。", "フィルターにお湯を注ぐ所は切らないでください。",
    "スロープを下りる所は最後まで残してください。", "本のタイトルが分かる所を残してください。", "焼き上がりの色合いを見せる所は残してください。",
  ]) {
    assert.equal(cleaned(good + fine), good + fine, fine);
  }
  for (const bad of [
    "佐藤さんの笑顔を残してください。", "土屋さんの手元を残してください。", "ゆいちゃんと遊ぶ所を残してください。", "ももちゃんと走る所を残してください。", "けんくんの反応を残してください。",
    "花子さんの笑顔を残してください。", "けんじくんの話を残してください。", "みなちゃんが走る所を残してください。",
    "十分間の会話を残してください。", "3つの場面を残してください。",
    "明るい曲をつけてください。", "曲は静かにしてください。", "音楽を小さくしてください。", "スローで見せてください。", "色味を整えてください。",
    "最初にタイトルを入れてください。", "フィルターをかけてください。",
  ]) {
    assert.equal(cleaned(good + bad), good, bad);
  }
  // 依頼に書いてある名前は、呼び方が違っても使ってよい
  const named = { ...parsed, order: "結衣の運動会" };
  assert.equal(cleaned("結衣ちゃんが走る所を残してください。", named), "結衣ちゃんが走る所を残してください。");
  for (const fine of ["Keep each song whole, from the first line to the last note.", "Keep the coffee filter and the first pour whole.",
    "Keep the moment the leaves change color from start to finish.", "Keep the page that shows the title of the book.",
    "Keep the transition from day to night whole."]) {
    assert.ok(cleaned("Keep each bite whole. " + fine, english, false).startsWith("Keep each bite whole. " + fine.slice(0, 30)), fine);
  }
  for (const bad of ["Use a warm filter.", "Lower the music a little.", "Adjust the colors.", "Show a title at the start.", "Put background music under it.", "Use smooth transitions."]) {
    assert.equal(cleaned("Keep each bite whole. " + bad, english, false), "Keep each bite whole.", bad);
  }
});

test("使える文が無ければ用意した文。長すぎる所は文の切れ目で止める", () => {
  for (const instruction of [undefined, "", 5, "はい。", "Keep each bite whole from start to finish.", "プリンを食べました。"]) {
    const { summary } = result({ instruction }).proposal;
    assert.match(summary, /食べる場面があれば/);
    assert.ok([...summary].length <= 200);
  }
  const sentence = "食べる動作は、口に運ぶ所から表情や感想まで途中で切らずに残してください。";
  const long = cleaned(sentence.repeat(9));
  assert.ok([...long].length <= 200 && long.endsWith("。") && [...long].length > 150);
  assert.match(finishAsk({ questions: [], proposal: { approach: "tasting" } }, ["s0"], english).proposal.summary, /^If there is a tasting/);
});

test("声の無い場面は、その場面に写っているものだけを根拠に、残す候補にできる", () => {
  const input = { ...parsed, shots: [
    { id: "s0", clip: 0, start: 0, end: 6, labels: ["Cake", "people"], speech: "" },
    { id: "s1", clip: 0, start: 6, end: 9, labels: ["dessert"], speech: "" },
    { id: "s2", clip: 1, start: 0, end: 5, labels: ["people", "dark"], speech: "" },
    { id: "s3", clip: 1, start: 5, end: 9, labels: ["cake"], speech: "甘いね" },
  ] };
  const seen = (id, label, action = "keep", quote = "") => ({ action, shots: [id], quote, seen: label });
  const { proposal: p } = result({ scenes: [
    seen("s0", "cake"), seen("s0", "cake"), seen("s1", "cake"), seen("s2", "people"), seen("s2", "dark"), seen("s1", "dessert", "shorten"),
    seen("s9", "cake"), seen("s3", "cake", "keep", "おいしい"),
  ] }, [], input);
  assert.deepEqual(p.scenes, [{ action: "keep", label: "残す候補", shots: ["s0"], quote: "", seen: "cake" }]);
});

test("切り替え効果と色は、決まった言葉だけ", () => {
  const p = result({ transitions: "off", look: "as_is" }).proposal;
  assert.deepEqual([p.transitions, p.look], ["off", "as_is"]);
  const q = result({ transitions: "wipe", look: true }).proposal;
  assert.deepEqual([q.transitions, q.look], [null, null]);
});
