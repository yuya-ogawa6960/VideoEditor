-- Video Mania のポイント台帳(Cloudflare D1)
CREATE TABLE IF NOT EXISTS users (
  id TEXT PRIMARY KEY,            -- Apple でサインインの sub(利用者ごとに固定の ID)
  points INTEGER NOT NULL DEFAULT 0,
  created_at TEXT NOT NULL,
  last_daily TEXT,                -- 毎日ボーナスを最後に受け取った日(日本時間 YYYY-MM-DD)
  apple_refresh_token TEXT,       -- Apple のトークン(アカウント削除時に失効させる)。既存の DB には index.js が ALTER TABLE で足す
  speech_carry INTEGER NOT NULL DEFAULT 0, -- まだポイントにしていない読み上げの文字数(10 文字で 1pt の端数)。既存の DB には index.js が ALTER TABLE で足す
  sub_points INTEGER NOT NULL DEFAULT 0,   -- points のうち、プランで付けた今月の分の残り(月が替わると消す)。既存の DB には subscriptions.js が ALTER TABLE で足す
  transcribe_carry INTEGER NOT NULL DEFAULT 0 -- まだポイントにしていない文字起こしの秒数(6 秒で 1pt の端数)。既存の DB には index.js が ALTER TABLE で足す
);

-- はじめてのボーナスを付けた Apple の利用者(sub_hash は SESSION_SECRET で作った HMAC。元に戻せない)。
-- アカウントを削除しても残し、作り直したときにボーナスをもう一度付けない。削除した日の毎日ボーナス・広告の回数も引き継ぐ
CREATE TABLE IF NOT EXISTS signup_grants (
  sub_hash TEXT PRIMARY KEY,
  created_at TEXT NOT NULL,
  last_daily TEXT,                -- 削除したときの毎日ボーナスの日(日本時間 YYYY-MM-DD)
  ad_day TEXT,                    -- 削除した日(日本時間)
  ad_count INTEGER NOT NULL DEFAULT 0 -- 削除した日に広告でもらった回数
);

-- 無料プランの試用(50pt)。結果が出なかった・キャンセルしたときにアプリが返す(state: reserved / refunded)
CREATE TABLE IF NOT EXISTS feature_trials (
  id TEXT PRIMARY KEY,
  user_id TEXT NOT NULL,
  feature TEXT NOT NULL,
  amount INTEGER NOT NULL,
  from_plan INTEGER NOT NULL DEFAULT 0, -- そのうちプランの分から引いた量(返すときはプランの分に戻す)
  state TEXT NOT NULL,
  created_at TEXT NOT NULL
);

CREATE INDEX IF NOT EXISTS feature_trials_user ON feature_trials (user_id);

-- リワード広告で Google に渡す ID(アカウントの ID の HMAC)→ 利用者
CREATE TABLE IF NOT EXISTS reward_ids (
  reward_id TEXT PRIMARY KEY,
  user_id TEXT NOT NULL
);

CREATE INDEX IF NOT EXISTS reward_ids_user ON reward_ids (user_id);

CREATE TABLE IF NOT EXISTS ledger (
  id INTEGER PRIMARY KEY AUTOINCREMENT,
  user_id TEXT NOT NULL,
  delta INTEGER NOT NULL,         -- 増えたら +、使ったら -
  reason TEXT NOT NULL,
  created_at TEXT NOT NULL
);

CREATE INDEX IF NOT EXISTS ledger_user ON ledger (user_id, id);

-- アプリ内課金(src/subscriptions.js)。購入(original_transaction_id)は 1 つのアカウントにだけ結びつく
CREATE TABLE IF NOT EXISTS subscriptions (
  original_transaction_id TEXT PRIMARY KEY,
  user_id TEXT NOT NULL,
  product_id TEXT NOT NULL,
  plan TEXT NOT NULL,             -- standard / pro
  expires_at INTEGER NOT NULL,    -- 期限(ミリ秒)
  environment TEXT NOT NULL,      -- Production / Sandbox(TestFlight)
  revoked INTEGER NOT NULL DEFAULT 0, -- 返金・取り消し
  updated_at TEXT NOT NULL,
  transaction_id TEXT,            -- いま記録している期間(更新のたびに変わる)
  signed_at INTEGER NOT NULL DEFAULT 0 -- その記録に Apple が署名した時刻(ミリ秒。古い通知を見分ける)
);

CREATE INDEX IF NOT EXISTS subscriptions_user ON subscriptions (user_id);

-- 毎月のポイントを付けた期間(transaction_id ごとに 1 回だけ。アカウントを消しても残し、同じ月に二重に付けない)
CREATE TABLE IF NOT EXISTS subscription_grants (
  transaction_id TEXT PRIMARY KEY,
  amount INTEGER NOT NULL,
  created_at TEXT NOT NULL
);

-- Sandbox(TestFlight・App Review)の購入で最後に毎月のポイントを付けた時刻(ミリ秒)。実時間で 30 日に 1 回だけ付ける
CREATE TABLE IF NOT EXISTS sandbox_grants (
  user_id TEXT PRIMARY KEY,
  granted_at INTEGER NOT NULL
);

-- リワード広告でもらったポイント(transaction_id で二重付与を防ぐ。day は日本時間 YYYY-MM-DD)
CREATE TABLE IF NOT EXISTS ad_rewards (
  transaction_id TEXT PRIMARY KEY,
  user_id TEXT NOT NULL,
  amount INTEGER NOT NULL,
  day TEXT NOT NULL,
  source TEXT NOT NULL,           -- ssv(AdMob のサーバー側検証)/ client(テスト期間のアプリからの申告)
  created_at TEXT NOT NULL
);

CREATE INDEX IF NOT EXISTS ad_rewards_user_day ON ad_rewards (user_id, day);

-- 使い方の統計(匿名。install_id は端末ごとのランダムな ID で、users とは結びつけない)
CREATE TABLE IF NOT EXISTS events (
  id INTEGER PRIMARY KEY AUTOINCREMENT,
  install_id TEXT NOT NULL,
  name TEXT NOT NULL,
  params TEXT NOT NULL,           -- JSON
  app_version TEXT,
  os_version TEXT,
  device TEXT,
  locale TEXT,
  client_time TEXT,
  created_at TEXT NOT NULL
);

CREATE INDEX IF NOT EXISTS events_created ON events (created_at);
CREATE INDEX IF NOT EXISTS events_name_created ON events (name, created_at);

-- 問い合わせ(/support のフォーム → POST /v1/contact。ip_hash は IP のハッシュで、1 日の件数の制限に使う)
CREATE TABLE IF NOT EXISTS contacts (
  id INTEGER PRIMARY KEY AUTOINCREMENT,
  kind TEXT NOT NULL,             -- question / bug / ai_report / ad_report / data_deletion
  message TEXT NOT NULL,
  email TEXT,                     -- 返信先(任意)
  created_at TEXT NOT NULL,
  ip_hash TEXT NOT NULL
);

CREATE INDEX IF NOT EXISTS contacts_ip_created ON contacts (ip_hash, created_at);

-- AI の送り先の記録(index.js の noteBackend。/stats で見る)。日ごと(日本時間)・種類ごとの回数と、最後の失敗の理由だけ。
-- 利用者の ID も、音声・文章の中身も入れない。name の例: transcribe:cloudflare / transcribe:cloudflare:failed / speech:google-for-openai / chat:gpt-6-luna
CREATE TABLE IF NOT EXISTS ai_backend_log (
  day TEXT NOT NULL,
  name TEXT NOT NULL,
  n INTEGER NOT NULL DEFAULT 0,
  detail TEXT,
  PRIMARY KEY (day, name)
);

-- AI カットの答えの控え(応答が届かずに送り直されたとき用。残す所の秒だけで、話の内容は入れない。毎日の片づけで消す)
CREATE TABLE IF NOT EXISTS cut_results (
  user_id TEXT NOT NULL,
  request_id TEXT NOT NULL,
  body_hash TEXT NOT NULL,
  result TEXT NOT NULL,
  created_at INTEGER NOT NULL,
  PRIMARY KEY (user_id, request_id, body_hash)
);

-- 送り直しの印(index.js の chargedRepeat)。アプリが x-vm-request-id を付けて送った文字起こし・チャットで、ポイントを確保した要求。
-- 同じ利用者・同じ印・同じ本文(SHA-256)の送り直しでは、1 時間のうち 2 回まで、もう一度は確保しない。
-- 本文そのものは入れない。確保したポイントをすべて戻したときと、古くなったとき(毎日の cron)に消す
CREATE TABLE IF NOT EXISTS charged_requests (
  user_id TEXT NOT NULL,
  request_id TEXT NOT NULL,
  body_hash TEXT NOT NULL,
  repeats INTEGER NOT NULL DEFAULT 0, -- ポイントを確保せずに通した送り直しの回数
  created_at INTEGER NOT NULL,        -- ポイントを確保した時刻(ミリ秒)
  PRIMARY KEY (user_id, request_id, body_hash)
);

-- 使い方の統計(POST /v1/events)の送信の回数(index.js の countEventPost)。1 時間ごとに、端末(key = install:<install_id>)と
-- IP(key = ip:<IP のハッシュ>)で数え、上限を超えた送信は受け付けない。古い行は毎日の cron で消す
CREATE TABLE IF NOT EXISTS event_rate (
  key TEXT NOT NULL,
  hour INTEGER NOT NULL,              -- 1970 年からの時間(ミリ秒 ÷ 3,600,000 の切り捨て)
  n INTEGER NOT NULL DEFAULT 0,       -- この 1 時間の送信の回数
  PRIMARY KEY (key, hour)
);
