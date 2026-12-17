// アプリ内課金(src/subscriptions.js)のテスト。D1 の代わりに Node の SQLite(node:sqlite)を使い、
// 購入の記録は test/fixtures の証明書で署名する(Apple のルートの代わりに fixtures の root.pem を信頼する)。
//   - 正しい購入 → プランが有効になり、毎月のポイントが 1 回だけ付く
//   - ほかのアカウントに結びついた購入・偽の署名・知らない商品・家族共有 → 使えない
//   - 更新(新しい transactionId)→ 前の月のプランの残りを消してから付け直す(無料のポイントは残る)
//   - 返金(サーバー通知の REFUND)→ プランが外れ、プランの残りが消える
//   - 期限切れ(サーバー通知の EXPIRED)→ プランの残りが消える
//   - Sandbox(TestFlight)の購入 → 毎月のポイントは同じアカウントに実時間で 30 日に 1 回だけ
//   実行: cd server && node --test test/*.test.mjs
import { test } from "node:test";
import assert from "node:assert/strict";
import { DatabaseSync } from "node:sqlite";
import { readFileSync } from "node:fs";
import { certificate, privateKey, makeJWS } from "./helpers.mjs";
import { syncSubscriptions, handleNotification, subscriptionState } from "../src/subscriptions.js";

const BUNDLE_ID = "com.yuyaogawa6960.videomania";
const STANDARD = "com.yuyaogawa6960.videomania.standard.month";
const PRO = "com.yuyaogawa6960.videomania.pro.month";
const ROOT = certificate("root.pem");
const SIGNED = Date.UTC(2026, 5, 1); // fixtures の 3 枚とも有効な日時
const NOW = SIGNED + 1000;
const DAY = 86400 * 1000;
const options = { fetchRoot: async () => ROOT, nowMs: NOW };

/** D1 と同じ呼び方(prepare → bind → run / first / all、batch)をする SQLite */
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
  return {
    raw: db,
    prepare: (sql) => statement(sql),
    batch: async (list) => {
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
    },
  };
}

function setup(users = { "apple:a": 30, "apple:b": 0 }) {
  const DB = d1();
  for (const [id, points] of Object.entries(users)) {
    DB.raw.prepare("INSERT INTO users (id, points, created_at) VALUES (?, ?, ?)").run(id, points, "2026-06-01");
  }
  return { DB, APPLE_AUDIENCE: BUNDLE_ID };
}

function points(env, id) {
  return env.DB.raw.prepare("SELECT points FROM users WHERE id = ?").get(id).points;
}

function transaction(extra = {}, signer = {}) {
  return makeJWS({
    x5c: signer.x5c || [certificate("leaf.pem"), certificate("inter.pem"), ROOT],
    key: signer.key || privateKey("leaf.key"),
    payload: {
      bundleId: BUNDLE_ID, productId: STANDARD, type: "Auto-Renewable Subscription", inAppOwnershipType: "PURCHASED",
      environment: "Production", transactionId: "1000", originalTransactionId: "1000",
      purchaseDate: SIGNED, signedDate: SIGNED, expiresDate: NOW + 30 * DAY, ...extra,
    },
  });
}

test("正しい購入でプランが有効になり、毎月のポイントは 1 回だけ付く", async () => {
  const env = setup();
  const first = await syncSubscriptions({ transactions: [transaction()] }, "apple:a", env, options);
  assert.equal(first.plan, "standard");
  assert.equal(first.granted, 1500);
  assert.equal(points(env, "apple:a"), 1530);
  const again = await syncSubscriptions({ transactions: [transaction()] }, "apple:a", env, options);
  assert.equal(again.granted, 0);
  assert.equal(points(env, "apple:a"), 1530);
});

test("サインインせずに買い、あとからサインインして送っても、その期間のポイントが 1 回だけ付く", async () => {
  const env = setup();
  // 買ってすぐの更新の通知は、まだどのアカウントにも結びついていないので何も付けない
  const early = await applyUnknown(env);
  assert.equal(early.ok, false);
  assert.equal(points(env, "apple:a"), 30);

  // 20 日後にサインインして、アプリが同じ購入の記録を送る
  const late = { ...options, nowMs: NOW + 20 * DAY };
  const first = await syncSubscriptions({ transactions: [transaction()] }, "apple:a", env, late);
  assert.equal(first.plan, "standard");
  assert.equal(first.granted, 1500);
  assert.equal(points(env, "apple:a"), 1530);
  // 何度送り直しても(サインインし直し・起動のたび)、同じ期間の分は二度と付かない
  for (let i = 0; i < 3; i++) {
    const again = await syncSubscriptions({ transactions: [transaction()] }, "apple:a", env, late);
    assert.equal(again.granted, 0);
  }
  assert.equal(points(env, "apple:a"), 1530);
  // 期限が切れたあとに送っても付かない(過ぎた月の分は付けない)
  const expired = await syncSubscriptions({ transactions: [transaction({ transactionId: "999", originalTransactionId: "999", expiresDate: NOW - DAY })] },
    "apple:b", env, late);
  assert.equal(expired.granted, 0);
  assert.equal(points(env, "apple:b"), 0);
});

/** まだどのアカウントにも結びついていない購入を、サーバー通知と同じ形(利用者なし)で反映する */
async function applyUnknown(env) {
  const { applyTransaction, verifyTransaction } = await import("../src/subscriptions.js");
  const tx = await verifyTransaction(transaction(), env, options);
  return await applyTransaction(env, null, tx, NOW);
}

test("ほかのアカウントに結びついた購入は使えない", async () => {
  const env = setup();
  await syncSubscriptions({ transactions: [transaction()] }, "apple:a", env, options);
  const other = await syncSubscriptions({ transactions: [transaction()] }, "apple:b", env, options);
  assert.equal(other.plan, "free");
  assert.deepEqual(other.rejected, ["owned_by_other"]);
  assert.equal(points(env, "apple:b"), 0);
});

test("偽の署名・知らない商品・家族共有・別のアプリ・期限切れは使えない", async () => {
  const env = setup();
  const forged = transaction({}, {
    x5c: [certificate("forged-leaf.pem"), certificate("forged-inter.pem"), certificate("forged-root.pem")],
    key: privateKey("forged-leaf.key"),
  });
  const list = [
    forged,
    transaction({ productId: "com.example.other", originalTransactionId: "2" }),
    transaction({ inAppOwnershipType: "FAMILY_SHARED", originalTransactionId: "3" }),
    transaction({ bundleId: "com.example.app", originalTransactionId: "4" }),
  ];
  const result = await syncSubscriptions({ transactions: list }, "apple:a", env, options);
  assert.equal(result.plan, "free");
  assert.equal(result.rejected.length, 4);
  const expired = await syncSubscriptions({ transactions: [transaction({ expiresDate: NOW - 1 })] }, "apple:a", env, options);
  assert.equal(expired.plan, "free");
  assert.equal(expired.granted, 0);
  assert.equal(points(env, "apple:a"), 30);
});

test("更新されると前の月のプランの残りは消え、無料のポイントは残る", async () => {
  const env = setup();
  await syncSubscriptions({ transactions: [transaction()] }, "apple:a", env, options);
  // 1000pt 使う(プランの分から先に減る)
  env.DB.raw.prepare("UPDATE users SET points = points - 1000, sub_points = MAX(sub_points - 1000, 0) WHERE id = ?").run("apple:a");
  assert.equal(points(env, "apple:a"), 530); // 無料 30 + プランの残り 500
  const renewed = await syncSubscriptions({ transactions: [transaction({ transactionId: "1001", expiresDate: NOW + 60 * DAY })] }, "apple:a", env, options);
  assert.equal(renewed.granted, 1500);
  assert.equal(points(env, "apple:a"), 1530); // 残り 500 は消えて、新しい 1500 + 無料 30
});

test("Pro に上げるとその場で Pro のポイントに置き換わる", async () => {
  const env = setup();
  await syncSubscriptions({ transactions: [transaction()] }, "apple:a", env, options);
  const upgraded = await syncSubscriptions({ transactions: [transaction({ productId: PRO, transactionId: "1002" })] }, "apple:a", env, options);
  assert.equal(upgraded.plan, "pro");
  assert.equal(points(env, "apple:a"), 5030);
});

test("返金の通知でプランが外れ、プランの残りが消える", async () => {
  const env = setup();
  await syncSubscriptions({ transactions: [transaction()] }, "apple:a", env, options);
  const signedPayload = makeJWS({
    x5c: [certificate("leaf.pem"), certificate("inter.pem"), ROOT],
    key: privateKey("leaf.key"),
    payload: { notificationType: "REFUND", signedDate: SIGNED, data: { bundleId: BUNDLE_ID, environment: "Production", signedTransactionInfo: transaction() } },
  });
  const result = await handleNotification({ signedPayload }, env, options);
  assert.equal(result.applied, true);
  assert.equal((await subscriptionState(env, "apple:a", NOW)).plan, "free");
  assert.equal(points(env, "apple:a"), 30);
});

test("期限切れの通知でプランの残りが消え、無料のポイントは残る", async () => {
  const env = setup();
  await syncSubscriptions({ transactions: [transaction()] }, "apple:a", env, options);
  assert.equal(points(env, "apple:a"), 1530);
  const signedPayload = makeJWS({
    x5c: [certificate("leaf.pem"), certificate("inter.pem"), ROOT],
    key: privateKey("leaf.key"),
    payload: { notificationType: "EXPIRED", signedDate: SIGNED, data: { bundleId: BUNDLE_ID, environment: "Production",
      signedTransactionInfo: transaction({ expiresDate: NOW - 1000 }) } },
  });
  // DB には前の期限(NOW + 30 日)が残るので、期限が過ぎた時刻の通知として扱う
  const later = { ...options, nowMs: NOW + 31 * DAY };
  env.DB.raw.prepare("UPDATE subscriptions SET expires_at = ?").run(NOW - 1000);
  const result = await handleNotification({ signedPayload }, env, later);
  assert.equal(result.applied, true);
  assert.equal(points(env, "apple:a"), 30);
});

test("Sandbox の購入の毎月のポイントは、早回しの更新でも 30 日に 1 回だけ", async () => {
  const env = setup();
  const first = await syncSubscriptions({ transactions: [transaction({ environment: "Sandbox" })] }, "apple:a", env, options);
  assert.equal(first.granted, 1500);
  // 5 分後の更新(TestFlight の早回し)では付けない
  const renewed = await syncSubscriptions({ transactions: [transaction({ environment: "Sandbox", transactionId: "1001", expiresDate: NOW + 60 * DAY })] }, "apple:a", env, options);
  assert.equal(renewed.granted, 0);
  assert.equal(points(env, "apple:a"), 1530);
  // 30 日たてばまた付く
  env.DB.raw.prepare("UPDATE sandbox_grants SET granted_at = ?").run(NOW - 31 * DAY);
  const month = await syncSubscriptions({ transactions: [transaction({ environment: "Sandbox", transactionId: "1002", expiresDate: NOW + 90 * DAY })] }, "apple:a", env, options);
  assert.equal(month.granted, 1500);
  // 本番の購入は今までどおり更新ごとに付く
  const env2 = setup();
  await syncSubscriptions({ transactions: [transaction()] }, "apple:a", env2, options);
  const prod = await syncSubscriptions({ transactions: [transaction({ transactionId: "1001", expiresDate: NOW + 60 * DAY })] }, "apple:a", env2, options);
  assert.equal(prod.granted, 1500);
});

test("偽の通知は受け付けない", async () => {
  const env = setup();
  const signedPayload = makeJWS({
    x5c: [certificate("forged-leaf.pem"), certificate("forged-inter.pem"), certificate("forged-root.pem")],
    key: privateKey("forged-leaf.key"),
    payload: { notificationType: "DID_RENEW", data: { bundleId: BUNDLE_ID, signedTransactionInfo: transaction() } },
  });
  assert.equal((await handleNotification({ signedPayload }, env, options)).ok, false);
});

/** サーバー通知(type)で transaction(extra) を届ける */
async function notify(env, type, extra = {}, opts = options) {
  const signedPayload = makeJWS({
    x5c: [certificate("leaf.pem"), certificate("inter.pem"), ROOT],
    key: privateKey("leaf.key"),
    payload: { notificationType: type, signedDate: SIGNED, data: { bundleId: BUNDLE_ID, environment: "Production", signedTransactionInfo: transaction(extra) } },
  });
  return await handleNotification({ signedPayload }, env, opts);
}

test("前の月の返金の通知では、いまのプランもポイントも消えない", async () => {
  const env = setup();
  await syncSubscriptions({ transactions: [transaction({ expiresDate: NOW + DAY })] }, "apple:a", env, options);
  await syncSubscriptions({ transactions: [transaction({ productId: PRO, transactionId: "1001" })] }, "apple:a", env, options);
  assert.equal(points(env, "apple:a"), 5030);
  await notify(env, "REFUND", { expiresDate: NOW + DAY, signedDate: SIGNED + 500 });
  assert.equal((await subscriptionState(env, "apple:a", NOW)).plan, "pro");
  assert.equal(points(env, "apple:a"), 5030);
  // いまの期間の返金なら外れる
  await notify(env, "REFUND", { productId: PRO, transactionId: "1001", signedDate: SIGNED + 600 });
  assert.equal((await subscriptionState(env, "apple:a", NOW)).plan, "free");
  assert.equal(points(env, "apple:a"), 30);
});

test("返金のあとに、同じ期間の古い記録が届いても有効に戻らない", async () => {
  const env = setup();
  await syncSubscriptions({ transactions: [transaction()] }, "apple:a", env, options);
  await notify(env, "REFUND", { signedDate: SIGNED + 500 });
  const again = await syncSubscriptions({ transactions: [transaction()] }, "apple:a", env, options);
  assert.equal(again.plan, "free");
  assert.equal(again.granted, 0);
  assert.equal(points(env, "apple:a"), 30);
  // 返金の取り消し(あとから署名された記録)では有効に戻る
  await notify(env, "REFUND_REVERSED", { signedDate: SIGNED + 900 });
  assert.equal((await subscriptionState(env, "apple:a", NOW)).plan, "standard");
});

test("列を足す前の記録(transaction_id なし)も、送り直しと更新を反映する", async () => {
  const env = setup();
  await syncSubscriptions({ transactions: [transaction()] }, "apple:a", env, options);
  env.DB.raw.prepare("UPDATE subscriptions SET transaction_id = NULL, signed_at = 0").run();
  await syncSubscriptions({ transactions: [transaction()] }, "apple:a", env, options);
  assert.equal(env.DB.raw.prepare("SELECT transaction_id FROM subscriptions").get().transaction_id, "1000");
  assert.equal(points(env, "apple:a"), 1530);
});

test("毎月のポイントを付ける途中で失敗しても、次に送ったときに付く", async () => {
  const env = setup();
  env.DB.raw.exec("CREATE TRIGGER boom BEFORE UPDATE OF points ON users BEGIN SELECT RAISE(ABORT, 'boom'); END");
  await assert.rejects(syncSubscriptions({ transactions: [transaction()] }, "apple:a", env, options));
  env.DB.raw.exec("DROP TRIGGER boom");
  assert.equal(points(env, "apple:a"), 30);
  const again = await syncSubscriptions({ transactions: [transaction()] }, "apple:a", env, options);
  assert.equal(again.granted, 1500);
  assert.equal(points(env, "apple:a"), 1530);
});

test("同じ購入が同時に届いても 1 回だけ付き、期限切れの片付けが重なっても残高はマイナスにならない", async () => {
  const { expirePlanPoints } = await import("../src/subscriptions.js");
  const env = setup();
  await Promise.all([1, 2, 3].map(() => syncSubscriptions({ transactions: [transaction()] }, "apple:a", env, options)));
  assert.equal(points(env, "apple:a"), 1530);
  const later = NOW + 90 * DAY;
  await Promise.all([1, 2, 3].map(() => expirePlanPoints(env, "apple:a", later)));
  assert.equal(points(env, "apple:a"), 30);
  const sum = env.DB.raw.prepare("SELECT SUM(delta) AS n FROM ledger WHERE user_id = 'apple:a'").get().n;
  assert.equal(sum, 0);
});
