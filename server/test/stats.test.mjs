// 集計ページ(/stats)の「はじめて使った人の、その後」: 24 時間以内に保存した人と、7 日以内にもう 1 本作った人の数。
// D1 の代わりに Node の SQLite を使う。
//   実行: cd server && node --test test/*.test.mjs
import { test } from "node:test";
import assert from "node:assert/strict";
import { DatabaseSync } from "node:sqlite";
import { readFileSync } from "node:fs";
import worker from "../src/index.js";

function database() {
  const db = new DatabaseSync(":memory:");
  db.exec(readFileSync(new URL("../schema.sql", import.meta.url), "utf8"));
  // ?1・?2 のように番号で渡す文も、D1 と同じように順番に渡す
  const statement = (sql, args = []) => ({
    bind: (...values) => statement(sql, values),
    run: async () => ({ meta: { changes: Number(db.prepare(sql).run(...args).changes) } }),
    first: async () => db.prepare(sql).get(...args) ?? null,
    all: async () => ({ results: db.prepare(sql).all(...args) }),
  });
  return { raw: db, prepare: (sql) => statement(sql) };
}

const HOUR = 3600 * 1000;
const DAY = 24 * HOUR;

/** 端末 id の出来事を、はじめて開いた時(ago ミリ秒前)からの経過時間で入れる */
function person(db, id, ago, events, version = "1.12.141 (1205)") {
  const start = Date.now() - ago;
  for (const [after, name, params = {}] of [[0, "app_open"], ...events]) {
    db.raw.prepare("INSERT INTO events (install_id, name, params, app_version, created_at) VALUES (?, ?, ?, ?, ?)")
      .run(id, name, JSON.stringify(params), version, new Date(start + after).toISOString());
  }
}

/** 見出しのすぐあとの表(行ごとの値) */
function tables(html, title) {
  const part = html.split(`<h2>${title}</h2>`)[1].split("<h2>")[0];
  return [...part.matchAll(/<table>(.*?)<\/table>/gs)].map((t) =>
    [...t[1].matchAll(/<tr>(.*?)<\/tr>/gs)].slice(1).map((r) => [...r[1].matchAll(/<td>(.*?)<\/td>/gs)].map((c) => c[1])));
}

async function page(DB, days = 30) {
  const answer = await worker.fetch(new Request(`https://videomania.test/stats?token=s3&days=${days}`), { DB, STATS_TOKEN: "s3", SESSION_SECRET: "x" });
  assert.equal(answer.status, 200);
  return await answer.text();
}

test("はじめて使った人が、24 時間以内に保存したか、7 日以内にもう 1 本作ったかを数える", async () => {
  const DB = database();
  const [create, save] = ["project_create", "export_done"];
  // すぐ保存して、3 日後にもう 1 本
  person(DB, "a", 10 * DAY, [[60_000, create], [HOUR, save], [3 * DAY, create], [3 * DAY + HOUR, save]]);
  // 同じ動画を 2 回書き出しただけ
  person(DB, "b", 10 * DAY, [[60_000, create], [HOUR, save], [2 * HOUR, save]]);
  // 2 日目に保存。もう 1 本は 8 日目
  person(DB, "c", 10 * DAY, [[60_000, create], [30 * HOUR, save], [8 * DAY, create], [8 * DAY + HOUR, save]]);
  // 作っただけ。音だけの書き出しは、動画を保存したことにしない
  person(DB, "d", 10 * DAY, [[60_000, create], [HOUR, save, { audio_only: "1" }]]);
  const [weeks, versions] = tables(await page(DB), "はじめて使った人の、その後");
  assert.equal(weeks.length, 1);
  assert.match(weeks[0][0], /^\d{4}-\d{2}-\d{2}$/);
  assert.equal(new Date(weeks[0][0] + "T00:00:00Z").getUTCDay(), 1);
  assert.deepEqual(weeks[0].slice(1), ["4人", "2人(50%)", "1人(25%)", "0人"]);
  assert.deepEqual(versions, [["1.12.141 (1205)", "4人", "2人(50%)", "1人(25%)", "0人"]]);
});

test("まだ 7 日たっていない人を分けて出し、版ごとにも数える。前からいた人は、はじめての人に入れない", async () => {
  const DB = database();
  person(DB, "new", 2 * DAY, [[60_000, "project_create"], [HOUR, "export_done"]], "1.12.142 (1206)");
  person(DB, "older", 20 * DAY, [[60_000, "project_create"]]);
  // 40 日前から使っている人が、きのうも作った
  person(DB, "always", 40 * DAY, [[39 * DAY, "project_create"], [39 * DAY + HOUR, "export_done"]], "1.12.140 (1204)");
  const [weeks, versions] = tables(await page(DB), "はじめて使った人の、その後");
  assert.equal(weeks.length, 2);
  assert.deepEqual(weeks[0].slice(1), ["1人", "1人(100%)", "0人(0%)", "1人"]);
  assert.deepEqual(versions.map((v) => v[0]), ["1.12.142 (1206)", "1.12.141 (1205)"]);
  // 90 日を選んでも、消した記録の境目の人を「はじめて」と数えない
  person(DB, "edge", 89 * DAY, [[60_000, "project_create"]], "1.12.90 (1100)");
  const wide = tables(await page(DB, 90), "はじめて使った人の、その後")[1];
  assert.deepEqual(wide.map((v) => v[0]), ["1.12.142 (1206)", "1.12.141 (1205)", "1.12.140 (1204)"]);
});

test("まだだれも使っていなくても開ける", async () => {
  assert.match(await page(database()), /はじめて使った人の、その後/);
});
