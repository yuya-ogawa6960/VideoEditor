// =====================================================================
// Video Mania のポイント・AI 中継サーバー(Cloudflare Workers + D1)
//
// - アプリは「Apple でサインイン」のトークンを送ってログインし、このサーバーが発行する
//   セッショントークン(30 日)を以後の Authorization: Bearer に使う
// - AI(OpenAI)はこのサーバーが代わりに呼ぶ。キーはサーバーにだけ置く(OPENAI_API_KEY)
// - 使う前に必要なポイントを確保し、実際に使った量で精算する。失敗したら戻す
// - パスは OpenAI と同じ(/v1/audio/transcriptions, /v1/chat/completions, /v1/audio/speech)にして、
//   アプリ側は宛先とトークンを差し替えるだけで使えるようにしている
// - 文章(台本・翻訳・読み上げ)は OpenAI の moderation で確かめ、不適切なら生成しない(content_blocked)
// - 使い方の統計(events)は毎日の cron(scheduled)で 90 日より古い行を消す
// - 問い合わせ(/support のフォーム → POST /v1/contact)は D1 の contacts に入れ、/stats で読む
// - Apple でサインインの authorizationCode は refresh_token に換えて保存し、アカウント削除時に失効させる
//   (APPLE_TEAM_ID・APPLE_SIWA_KEY_ID・APPLE_SIWA_KEY_P8 がそろっているときだけ)
// - はじめてのボーナスは Apple の利用者ごとに 1 回だけ。アカウントを削除しても、元に戻せない値(HMAC)を signup_grants に残す
// - クラウド文字起こしは秒で数え、6 秒に満たない端数は次に持ち越す(transcribe_carry。短いピースを何回送っても合計の長さどおり)
// - 無料プランの試用(50pt)は trialID を返し、結果が出なかった・キャンセルしたときはアプリが /v1/points/feature/refund で返す
// - セッションは /v1/me のたびに残りを確かめ、7 日を切ったら新しいトークンを返す(使っている間は切れない)
// =====================================================================

import { verifyAppTransaction, isSandbox } from "./appTransaction.js";
import { isBGMPath, serveBGM } from "./bgm.js";
import { askMessages, finishAsk, askForClient } from "./autoEditAsk.js";
import { PLAN_MAX_BODY_CHARS, parsePlanContent, parsePlanRequest, planMessages, sanitizePlan } from "./autoEditPlan.js";
import { CUT_MAX_BODY_CHARS, CUT_MAX_CLIPS, CUT_MODEL, QUICK_MODEL, VIDEO_TOKEN_PATTERN, cutCostPoints, cutPayload, cutReservePoints, cutSpeechText, cutOrderText, parseCutOutput, parseCutRequest, quickCutPoints, sanitizeCut } from "./aiCut.js";
import { ensureSubscriptionTables, expirePlanPoints, forgetSubscriptions, handleNotification, subscriptionState, syncSubscriptions } from "./subscriptions.js";

const POINTS = {
  signup: 100,            // はじめてのサインイン
  daily: 10,              // 毎日ボーナス(日本時間で 1 日 1 回)
  transcribePerMinute: 10, // クラウド文字起こし 1 分
  chat: 20,               // 字幕の整え・翻訳・台本など 1 回
  speechCharsPerPoint: 10, // クラウドの声(読み上げ)は 10 文字で 1pt(1 文字 0.1pt)。端数は次の読み上げに持ち越す
  speechPerThousandChars: 100, // 上と同じ値段を 1000 文字あたりで(古いアプリの料金表示用)
  adReward: 10,           // リワード広告 1 回
  adRewardDailyLimit: 3,  // リワード広告の 1 日の上限(日本時間)
  featureTrial: 50,       // 有料プランの機能を無料プランで 1 回使う(FEATURE_TRIALS)
  autoEditPlan: 20,       // おまかせ編集のオーダーを AI が読んで場面の順番を決める 1 回(/v1/autoedit/plan。チャット 1 回と同じ値段)
  autoEditAsk: 20,        // おまかせ編集の会話で、AI が依頼と場面の一覧を読んで質問を作る 1 回(/v1/autoedit/ask。聞くことが無ければ戻す)
  // AI カット(GPT-6.3 Astra。/v1/autoedit/cut)は、実際に使った分の AI の費用 1 ドルあたりこのポイント。
  // 原価をポイントの売り上げの 30% にする(オーナー 2026-12-16「ポイントは原価30％になるように設定」)。
  // 1pt の売り上げはいちばん安い Pro(1,490 円で 5,000pt。Apple の手数料 15% を引いて 0.253 円)で見る。
  // 1 ドル 155 円 → 155 ÷ (0.3 × 0.253) ≒ 2,040pt
  aiCutPerDollar: 2040,
  // おまかせ編集の「AI で作る」(ふつう。GPT-6.2 Sol)は、素材の長さだけで決まる値段にする
  // (オーナー 2026-12-27「ちょっと高すぎるかも？」。使った分だけの Astra は 5 分の動画で約 1,000pt だった)。
  // 5 分の動画で 130pt。AI の費用は 5 分で 0.06 ドルほどの見込み(原価 30% で 120pt ほど)
  aiCutBase: 30,
  aiCutPerMinute: 20,
};
// 無料プランでも 1 回 POINTS.featureTrial で使える有料の機能(アプリの PlanFeature の raw value。端末で動くので AI の費用はかからない)
const FEATURE_TRIALS = new Set(["ai.fillerCut", "ai.editCheck", "ai.endScreen", "motion.bgRemoval", "color.aiQuality"]);
const SPEECH_MODEL = "gpt-4o-mini-tts";
// Google の読み上げ(日本語)。キー(GOOGLE_TTS_API_KEY)は GitHub の secret から入れる
const GOOGLE_TTS = "https://texttospeech.googleapis.com/v1/text:synthesize";
const GOOGLE_VOICES = [
  "ja-JP-Chirp3-HD-Aoede", "ja-JP-Chirp3-HD-Kore", "ja-JP-Chirp3-HD-Leda", "ja-JP-Chirp3-HD-Zephyr",
  "ja-JP-Chirp3-HD-Charon", "ja-JP-Chirp3-HD-Fenrir", "ja-JP-Chirp3-HD-Orus", "ja-JP-Chirp3-HD-Puck",
  "ja-JP-Neural2-B", "ja-JP-Neural2-C", "ja-JP-Neural2-D",
];
// Google は 1 回 5,000 バイトまで(日本語は 1 文字 3 バイト)。余裕を持って区切る
const GOOGLE_MAX_BYTES = 4500;
const SPEECH_VOICES = ["alloy", "ash", "ballad", "coral", "echo", "fable", "onyx", "nova", "sage", "shimmer", "verse"];
const MAX_SPEECH_CHARS = 4000;
// ---------------------------------------------------------------------
// OpenAI の読み上げ(gpt-4o-mini-tts)は 2027-01-06 に終了し、/v1/audio/speech で使える後継が無い。
// そこで、OpenAI の声の名前(alloy など)で来た要求を Google の Chirp 3 HD の声で代わりに読む(openAIVoicesViaGoogle)。
// すでに入っている古いアプリも OpenAI の声の名前を送り続けるので、サーバーで読み替える。
// - アプリに元からある Google の声(GOOGLE_VOICES の 8 つ)とは別の声を割り当て、性別はアプリの説明(男性・女性)に合わせた
//   (2026-11-30 に https://docs.cloud.google.com/text-to-speech/docs/chirp3-hd の表で確認。30 の声が 55 の言語に同じ名前である)
// - 声の名前は <言語>-Chirp3-HD-<名前>。言語は文章から決める(speechLocale)。新しいアプリは吹き替えの言語を language で送るので、
//   ラテン文字の文章ではそれを優先する。古いアプリ・読み上げのパネルは送らないので、文章と端末の言語から決める
// - 話し方の指示(instructions)は Google の声では使えないので、Google で読むときは捨てる
// wrangler.toml の GOOGLE_FOR_OPENAI_VOICES で、終了日の前の読み替えを決める(modeAllows):
//   "test" … TestFlight 版のアプリからの要求(x-vm-test-build: 1)だけ Google の声で読む
//   "1"    … 全員 Google の声で読む
//   それ以外 … 終了日までは今までどおり OpenAI で読む
// 終了日(UTC)になったら、設定に関係なく Google の声で読む。その前に OpenAI が「このモデルは無い」と答えたときも同じ。
// 終了日の前に Google で作れなかったときは、今までどおり OpenAI で作る(ポイントの確保は 1 回だけ)
// ---------------------------------------------------------------------
const SPEECH_RETIRES_ON = "2027-01-06";
const OPENAI_VOICE_TO_GOOGLE = {
  alloy: "Gacrux", ash: "Schedar", ballad: "Algieba", coral: "Autonoe", echo: "Iapetus", fable: "Sadaltager",
  onyx: "Algenib", nova: "Laomedeia", sage: "Vindemiatrix", shimmer: "Erinome", verse: "Sadachbia",
};
// 言語(ISO 639 の先頭の部分)→ Google の声の言語(どれも Chirp 3 HD の声がある)。アプリが送る言語と、端末の言語(Accept-Language)に使う
const LANGUAGE_LOCALES = {
  ja: "ja-JP", en: "en-US", es: "es-US", pt: "pt-BR", fr: "fr-FR", de: "de-DE", it: "it-IT", id: "id-ID", nl: "nl-NL", pl: "pl-PL",
  tr: "tr-TR", vi: "vi-VN", ko: "ko-KR", zh: "cmn-CN", ru: "ru-RU", uk: "uk-UA", th: "th-TH", hi: "hi-IN", ar: "ar-XA",
};
// そのうち、ラテン文字で書く言語
const LATIN_LANGUAGES = new Set(["en", "es", "pt", "fr", "de", "it", "id", "nl", "pl", "tr", "vi"]);
// ラテン文字の文章の言語を見分ける手がかり(speechLocale)。words はよく出る短い言葉、marks はその言語らしい文字
const LATIN_HINTS = {
  "en-US": { words: new Set("the and is are was you this that with for of to it have what my we in on a not be can your".split(" ")) },
  "es-US": { marks: /[ñ¿¡]/, words: new Set("el la los las y es que de en un una por con para no se lo como pero muy esta está más su al del hola gracias".split(" ")) },
  "pt-BR": { marks: /[ãõ]/, words: new Set("o a os as e é que de em um uma por com para não se do da como mas muito está mais você isso no na olá obrigado".split(" ")) },
  "fr-FR": { marks: /[èëîïœùû]/, words: new Set("le la les et est que de des un une pour avec pas je vous nous ce dans sur très il elle au du bonjour merci".split(" ")) },
  "de-DE": { marks: /[äöüß]/, words: new Set("der die das und ist nicht ich sie wir mit für ein eine auf zu den von es auch dem hallo danke".split(" ")) },
  "it-IT": { words: new Set("il lo la gli e è che di in un una per con non sono questo come ma molto più del della ciao grazie".split(" ")) },
  "id-ID": { words: new Set("yang dan di ini itu dengan untuk tidak saya kamu ada dari ke akan juga kita halo terima kasih".split(" ")) },
};

const OPENAI = "https://api.openai.com";
// アプリが送るのは whisper-1(速度優先)と gpt-4o-transcribe-diarize(精度優先)だけ(App Store に出したどの版も同じ)。
// 本文だけを返す gpt-4o-transcribe / gpt-4o-mini-transcribe は受け付けない: 長さ(duration)を返さないので、
// 送った側が決められる値(音声ファイルに書かれた長さ・ファイルの大きさ)でしか精算できず、実際の長さより安く使えてしまう。
// (そのため、下の MODEL_SUCCESSORS の文字起こしの 2 つと buildTranscribeForm の gpt-transcribe の分岐は、今は通らない)
const ALLOWED_TRANSCRIBE_MODELS = ["whisper-1", "gpt-4o-transcribe-diarize"];
// 文字起こしは何秒で 1pt か(1 分 POINTS.transcribePerMinute pt。端数の秒は users.transcribe_carry に持ち越す)
const TRANSCRIBE_SECONDS_PER_POINT = Math.max(1, Math.round(60 / POINTS.transcribePerMinute));
// 文字起こしの prompt(文体の例)の長さの上限
const MAX_TRANSCRIBE_PROMPT_CHARS = 500;
// ---------------------------------------------------------------------
// 時刻つきの文字起こし(whisper-1・gpt-4o-transcribe-diarize)は 2027-02-26 に終了し、OpenAI の後継(gpt-transcribe)は時刻を返さない。
// そこで、Cloudflare の Workers AI(同じ Worker の中。wrangler.toml の [ai] binding = "AI")の Whisper に替える(transcribeAttempts)。
// 応答は whisper-1 の verbose_json と同じ形に直して返す(whisperJSONFromCloudflare)ので、古いアプリもそのまま読める。
// (2026-11-30 に https://developers.cloudflare.com/workers-ai/models/whisper-large-v3-turbo/ で確認。音声は base64、1 分 $0.0005 ほど、
//  送った内容は処理のあと残さず、学習にも使わない。話者の区別は無い — アプリは diarize の応答でも話者を読んでいない)
// wrangler.toml の CLOUDFLARE_TRANSCRIBE で、終了日の前の切り替えを決める(modeAllows):
//   "test" … TestFlight 版のアプリからの whisper-1(速度優先)の要求だけ Cloudflare を先に試す
//   "1"    … 全員の whisper-1 の要求で Cloudflare を先に試す
//   それ以外 … 終了日までは今までどおり OpenAI だけ
// 終了日の前は、Cloudflare で失敗したら OpenAI でやり直す(ポイントの確保は 1 回だけ)。diarize(精度優先)は終了日まで OpenAI のまま。
// 終了日(UTC)になったら、whisper-1 も diarize も Cloudflare だけを使う。その前に OpenAI が whisper-1 を「このモデルは無い」と答えたときも
// Cloudflare で試す(diarize が無いときはエラーをそのまま返す。アプリが whisper-1 で送り直す)
// ---------------------------------------------------------------------
const CF_TRANSCRIBE_MODEL = "@cf/openai/whisper-large-v3-turbo";
const TIMED_TRANSCRIBE_MODELS = ["whisper-1", "gpt-4o-transcribe-diarize"];
const TIMED_TRANSCRIBE_RETIRES_ON = "2027-02-26";
// Cloudflare に渡す音声の大きさの上限(base64 にしてメモリに持つため。アプリのピースは約 2 分・0.5MB ほど)
const CF_TRANSCRIBE_MAX_BYTES = 8 * 1024 * 1024;
const CHAT_MODEL = "gpt-4o-mini";
const MAX_CHAT_TOKENS = 4000;
// チャットで OpenAI に渡す本文の上限(サーバーで作り直す。messages の件数と、文の合計の文字数)
const MAX_CHAT_MESSAGES = 40;
const MAX_CHAT_CHARS = 60000;
const CHAT_ROLES = ["system", "user", "assistant"];
// ---------------------------------------------------------------------
// OpenAI が終了するモデル → 後継モデル(2026-11-29 に https://developers.openai.com/api/docs/deprecations で確認)
//   2027-01-06  gpt-4o-mini-tts(読み上げ。SPEECH_MODEL)
//               … 後継の gpt-realtime-2.1-mini は /v1/audio/speech では使えない(Realtime API だけ)。
//                 OpenAI のモデルには読み替えず、Google の声で代わりに読む(OPENAI_VOICE_TO_GOOGLE)
//   2027-01-14  gpt-4o-mini(チャット。中身は gpt-4o-mini-2024-07-18)→ gpt-6-luna
//   2027-02-26  gpt-4o-transcribe / gpt-4o-mini-transcribe(本文だけを返す文字起こし)→ gpt-transcribe
//   2027-02-26  whisper-1 / gpt-4o-transcribe-diarize
//               … 後継の gpt-transcribe は単語・セグメントの時刻を返さない(字幕のタイミングに要る)。
//                 OpenAI のモデルには読み替えず、Cloudflare の Whisper に替える(CF_TRANSCRIBE_MODEL)
// すでに入っている古いアプリは古い名前を送り続けるので、サーバーで読み替える(modelAttempts)。
// まず後継で試し、エラーか使えない応答なら、元のモデルがまだある間(retiresOn より前)だけ元のモデルで 1 回やり直す。
// ポイントは 1 回分だけ(確保も、失敗したときに返すのも 1 回)。
// wrangler.toml の OPENAI_SUCCESSORS で、元のモデルがある間の読み替えを決める(successorsEnabled):
//   "test" … TestFlight 版のアプリからの要求(x-vm-test-build: 1)だけ後継を先に試す。App Store 版の利用者は元のモデルのまま
//   "1"    … 全員で後継を先に試す(テスト版で確かめてから切り替える)
//   "0"    … 読み替えない(元のモデルだけを使う)
// ---------------------------------------------------------------------
const MODEL_SUCCESSORS = {
  "gpt-4o-mini": { successor: "gpt-6-luna", retiresOn: "2027-01-14" },
  "gpt-4o-transcribe": { successor: "gpt-transcribe", retiresOn: "2027-02-26" },
  "gpt-4o-mini-transcribe": { successor: "gpt-transcribe", retiresOn: "2027-02-26" },
};
const SESSION_DAYS = 30;
// セッションの残りがこれより短くなったら、/v1/me で新しいトークンを返す
const SESSION_RENEW_DAYS = 7;
// 無料プランの試用(50pt)を返せる時間。アプリは結果が出なかった・キャンセルした・失敗したときに返す
const FEATURE_TRIAL_REFUND_MS = 6 * 3600 * 1000;
// 送り直しの印(x-vm-request-id。chargedRepeat): ポイントを確保してからこの時間のうち、1 つの印につきこの回数までは、
// 同じ本文の送り直しでもう一度は確保しない
const REQUEST_REPEAT_MS = 3600 * 1000;
const REQUEST_REPEAT_LIMIT = 2;
// チャットの応答が届いたのに使えなかった(長すぎて途中で切れた JSON など)とき、ポイントを戻すのは 1 人 1 時間にこの回数まで
// (わざと読めない答えを出させて、ポイントを使わずに AI を使い続けられないように)
const CHAT_UNUSABLE_REFUNDS_PER_HOUR = 20;
const MODERATION_MODEL = "omni-moderation-latest";
const MODERATION_MAX_CHARS = 20000;
// 使い方の統計(events)を残す日数。cron(wrangler.toml の [triggers])で古い行を消す
const EVENTS_RETENTION_DAYS = 90;
// 問い合わせ: 本文の長さと、1 つの IP からの 1 日の件数
const CONTACT_MAX_CHARS = 2000;
const CONTACT_PER_IP_PER_DAY = 20;
const CONTACT_KINDS = {
  question: "質問",
  bug: "不具合",
  ai_report: "不適切な AI 生成の報告",
  ad_report: "不適切な広告の報告",
  data_deletion: "データの削除依頼",
};
/** AdMob のパブリッシャー ID(GADApplicationIdentifier の ~ より前)。f08c47fec0942fa0 は Google の認証局 ID */
const APP_ADS_TXT = "google.com, pub-5816286661245536, DIRECT, f08c47fec0942fa0\n";
const APPLE_TOKEN_URL = "https://appleid.apple.com/auth/token";
const APPLE_REVOKE_URL = "https://appleid.apple.com/auth/revoke";

export default {
  async fetch(request, env, ctx) {
    try {
      const url = new URL(request.url);
      const path = url.pathname;
      if (request.method === "GET" && path === "/") return json({ ok: true, service: "videomania-api" });
      // サインインしていないアプリが、AI の編集がもう使えるかを聞く(誰が聞いたかは分からない。使えるかだけを返す)
      if (request.method === "GET" && path === "/v1/config") return json({ aiCut: modeAllows(env.AI_CUT, request) });
      if (request.method === "GET" && path === "/privacy") return html(PRIVACY_HTML);
      if (request.method === "GET" && path === "/terms") return html(TERMS_HTML);
      // AdMob の app-ads.txt(App Store のマーケティング URL をこのドメインにして、アプリの確認に使う)
      if (request.method === "GET" && path === "/app-ads.txt") {
        return new Response(APP_ADS_TXT, { headers: { "content-type": "text/plain; charset=utf-8", "cache-control": "public, max-age=3600" } });
      }
      if (request.method === "POST" && path === "/v1/events") return await ingestEvents(request, env);
      if (request.method === "GET" && path === "/stats") return await stats(url, env);
      if (request.method === "GET" && path === "/support") return html(SUPPORT_HTML);
      if (request.method === "POST" && path === "/v1/contact") return await contact(request, env);
      if (request.method === "POST" && path === "/v1/auth/apple") return await signInWithApple(request, env);
      // AdMob のサーバー側検証(ログイン不要。署名で確かめる)
      if (request.method === "GET" && path === "/v1/ads/ssv") return await admobSSV(url, env);
      // BGM の一覧と曲(ログイン不要。src/bgm.js)
      if ((request.method === "GET" || request.method === "HEAD") && isBGMPath(path)) return await serveBGM(request, env, path);
      // App Store のサーバー通知(ログイン不要。Apple の署名で確かめる。src/subscriptions.js)
      if (request.method === "POST" && path === "/v1/appstore/notifications") {
        const result = await handleNotification(await request.json().catch(() => null), env);
        return result.ok ? json({ ok: true }) : error(400, "通知を確認できませんでした", "bad_notification");
      }

      // ここから先はログインが必要
      const user = await authenticate(request, env);
      if (!user) return error(401, "ログインの期限が切れました。アプリの設定から、もう一度サインインしてください。", "unauthorized");

      if (request.method === "GET" && path === "/v1/me") return await me(user, env, request);
      if (request.method === "DELETE" && path === "/v1/me") return await deleteAccount(user, env);
      if (request.method === "POST" && path === "/v1/points/daily") return await daily(user, env);
      if (request.method === "POST" && path === "/v1/points/feature") return await featureTrial(request, user, env);
      if (request.method === "POST" && path === "/v1/points/feature/refund") return await featureTrialRefund(request, user, env);
      if (request.method === "POST" && path === "/v1/audio/transcriptions") return await transcribe(request, user, env);
      if (request.method === "POST" && path === "/v1/chat/completions") return await chat(request, user, env);
      if (request.method === "POST" && path === "/v1/audio/speech") return await speech(request, user, env);
      if (request.method === "POST" && path === "/v1/autoedit/plan") return await autoEditPlan(request, user, env);
      if (request.method === "POST" && path === "/v1/autoedit/ask") return await autoEditAsk(request, user, env);
      if (request.method === "POST" && path === "/v1/autoedit/cut") return await autoEditCut(request, user, env, ctx);
      if (request.method === "POST" && path === "/v1/autoedit/video") return await autoEditVideo(request, user, env);
      if (request.method === "POST" && path === "/v1/autoedit/video/delete") return await autoEditVideoDelete(request, user, env);
      if (request.method === "POST" && path === "/v1/ads/claim") return await adClaim(request, user, env);
      if (request.method === "POST" && path === "/v1/subscription/sync") {
        const result = await syncSubscriptions(await request.json().catch(() => ({})), user.id, env);
        return json({ ...result, points: await balance(env, user.id) });
      }
      return error(404, "見つかりません", "not_found");
    } catch (e) {
      return error(500, "サーバーでエラーが起きました: " + (e && e.message ? e.message : String(e)), "server_error");
    }
  },

  /** 毎日(wrangler.toml の crons)。90 日より古い使い方の統計と、使い終わった送り直しの印・送信の回数の記録を消す */
  async scheduled(event, env, ctx) {
    ctx.waitUntil(purgeOldEvents(env));
    ctx.waitUntil(purgeOldChargedRequests(env));
    ctx.waitUntil(purgeOldEventRate(env));
  },
};

async function purgeOldEvents(env) {
  const cutoff = new Date(Date.now() - EVENTS_RETENTION_DAYS * 86400 * 1000).toISOString();
  await env.DB.prepare("DELETE FROM events WHERE created_at < ?").bind(cutoff).run();
}

/** 送り直しの印(charged_requests)のうち、もう使わない古い行を消す(表がまだ無い DB では何もしない) */
async function purgeOldChargedRequests(env) {
  try {
    await env.DB.prepare(
      "DELETE FROM ask_receipts WHERE created_at<=?"
    ).bind(Date.now() - ASK_RECEIPT_TTL_MS).run();
  } catch (error) {
    // 初回の質問前はテーブルがまだ存在しない。
    if (!String(error).includes("no such table: ask_receipts")) {
      console.error("ask_receipts purge failed");
    }
  }
  try {
    await env.DB.prepare("DELETE FROM charged_requests WHERE created_at <= ?").bind(Date.now() - REQUEST_REPEAT_MS).run();
  } catch (_) {}
  try {
    // AI の答えを受け取る前に止まったまま送り直されなかった分は、確保したポイントを全部戻す
    const old = await env.DB.prepare("SELECT user_id, request_id, body_hash, result FROM cut_results WHERE created_at <= ?")
      .bind(Date.now() - REQUEST_REPEAT_MS).all();
    for (const row of old.results || []) {
      const hold = { repeat: { userID: row.user_id, id: row.request_id, hash: row.body_hash }, text: row.result };
      const state = cutRow(row);
      const amount = state && state.pending ? state.reserved : 0;
      try {
        await settleCut(env, hold, { amount, planPart: state ? state.fromPlan : 0, reason: "autoedit:cut:refund" });
      } catch (_) {} // この行は次の日にもう一度
    }
  } catch (_) {}
}

// ---------------------------------------------------------------------
// 応答
// ---------------------------------------------------------------------

function json(body, status = 200, headers = {}) {
  return new Response(JSON.stringify(body), {
    status,
    headers: { "content-type": "application/json; charset=utf-8", ...headers },
  });
}

/** OpenAI と同じ形のエラー({ error: { message, code } })。アプリの既存のエラー表示がそのまま使える */
function error(status, message, code) {
  return json({ error: { message, code, type: "videomania" } }, status);
}

function nowISO() {
  return new Date(Date.now()).toISOString();
}

function todayJST() {
  const jst = new Date(Date.now() + 9 * 3600 * 1000);
  return jst.toISOString().slice(0, 10);
}

// ---------------------------------------------------------------------
// base64url / HMAC セッショントークン
// ---------------------------------------------------------------------

function b64urlEncode(bytes) {
  let s = "";
  const arr = bytes instanceof Uint8Array ? bytes : new Uint8Array(bytes);
  for (let i = 0; i < arr.length; i++) s += String.fromCharCode(arr[i]);
  return btoa(s).replace(/\+/g, "-").replace(/\//g, "_").replace(/=+$/, "");
}

function b64urlDecode(str) {
  const pad = str.length % 4 === 0 ? "" : "=".repeat(4 - (str.length % 4));
  const s = atob(str.replace(/-/g, "+").replace(/_/g, "/") + pad);
  const out = new Uint8Array(s.length);
  for (let i = 0; i < s.length; i++) out[i] = s.charCodeAt(i);
  return out;
}

async function hmacKey(secret) {
  return crypto.subtle.importKey("raw", new TextEncoder().encode(secret), { name: "HMAC", hash: "SHA-256" }, false, [
    "sign",
    "verify",
  ]);
}

async function issueSession(userID, env) {
  const payload = { sub: userID, exp: Math.floor(Date.now() / 1000) + SESSION_DAYS * 86400 };
  const body = b64urlEncode(new TextEncoder().encode(JSON.stringify(payload)));
  const sig = await crypto.subtle.sign("HMAC", await hmacKey(env.SESSION_SECRET), new TextEncoder().encode(body));
  return "vm1." + body + "." + b64urlEncode(sig);
}

async function authenticate(request, env) {
  const header = request.headers.get("authorization") || "";
  const token = header.startsWith("Bearer ") ? header.slice(7).trim() : "";
  const parts = token.split(".");
  if (parts.length !== 3 || parts[0] !== "vm1") return null;
  let signature;
  try {
    signature = b64urlDecode(parts[2]);
  } catch (_) {
    return null;
  }
  const ok = await crypto.subtle.verify(
    "HMAC",
    await hmacKey(env.SESSION_SECRET),
    signature,
    new TextEncoder().encode(parts[1])
  );
  if (!ok) return null;
  let payload;
  try {
    payload = JSON.parse(new TextDecoder().decode(b64urlDecode(parts[1])));
  } catch (_) {
    return null;
  }
  if (!payload.sub || !payload.exp || payload.exp < Date.now() / 1000) return null;
  const row = await env.DB.prepare("SELECT id, points, last_daily FROM users WHERE id = ?").bind(payload.sub).first();
  // sessionExp: このトークンの期限(秒)。/v1/me で残りが短ければ新しいトークンを返すのに使う
  return row ? { ...row, sessionExp: payload.exp } : null;
}

/** SESSION_SECRET で作る HMAC-SHA256(16 進)。元の値に戻せないので、削除したアカウントの印やリワード広告の ID に使う */
async function hmacHex(message, env) {
  const key = await hmacKey(String(env.SESSION_SECRET || "videomania"));
  const sig = await crypto.subtle.sign("HMAC", key, new TextEncoder().encode(message));
  return Array.from(new Uint8Array(sig)).map((b) => b.toString(16).padStart(2, "0")).join("");
}

let extraTablesEnsured = false;

/** 後から足した表と列(schema.sql にもある。古い DB で schema.sql より先に動いたときのため。isolate ごとに 1 回) */
async function ensureExtraTables(env) {
  if (extraTablesEnsured) return;
  extraTablesEnsured = true;
  try {
    await env.DB.prepare("ALTER TABLE users ADD COLUMN transcribe_carry INTEGER NOT NULL DEFAULT 0").run();
  } catch (_) {}
  await env.DB.batch([
    env.DB.prepare(
      "CREATE TABLE IF NOT EXISTS signup_grants (sub_hash TEXT PRIMARY KEY, created_at TEXT NOT NULL, last_daily TEXT, ad_day TEXT, ad_count INTEGER NOT NULL DEFAULT 0)"
    ),
    env.DB.prepare(
      "CREATE TABLE IF NOT EXISTS feature_trials (id TEXT PRIMARY KEY, user_id TEXT NOT NULL, feature TEXT NOT NULL, amount INTEGER NOT NULL, from_plan INTEGER NOT NULL DEFAULT 0, state TEXT NOT NULL, created_at TEXT NOT NULL)"
    ),
    env.DB.prepare("CREATE INDEX IF NOT EXISTS feature_trials_user ON feature_trials (user_id)"),
    env.DB.prepare("CREATE TABLE IF NOT EXISTS reward_ids (reward_id TEXT PRIMARY KEY, user_id TEXT NOT NULL)"),
    env.DB.prepare("CREATE INDEX IF NOT EXISTS reward_ids_user ON reward_ids (user_id)"),
  ]);
}

/** はじめてのボーナスを付けたかの印(Apple の利用者 ID の HMAC。アカウントを削除しても残す) */
async function signupHash(userID, env) {
  return hmacHex("signup|" + userID, env);
}

/** リワード広告で Google に渡す ID(アカウントの ID そのものは渡さない)。SSV で reward_ids から利用者を引く */
async function rewardIDFor(userID, env) {
  await ensureExtraTables(env);
  const id = (await hmacHex("reward|" + userID, env)).slice(0, 32);
  await env.DB.prepare("INSERT OR IGNORE INTO reward_ids (reward_id, user_id) VALUES (?, ?)").bind(id, userID).run();
  return id;
}

// ---------------------------------------------------------------------
// Apple でサインイン(identityToken の署名・発行元・宛先・期限を確かめる)
// ---------------------------------------------------------------------

let appleKeysCache = null;
let appleKeysFetchedAt = 0;

async function appleKeys() {
  if (appleKeysCache && Date.now() - appleKeysFetchedAt < 3600 * 1000) return appleKeysCache;
  const res = await fetch("https://appleid.apple.com/auth/keys");
  if (!res.ok) throw new Error("Apple の公開鍵を取得できませんでした");
  appleKeysCache = (await res.json()).keys || [];
  appleKeysFetchedAt = Date.now();
  return appleKeysCache;
}

async function verifyAppleToken(idToken, audience) {
  const parts = (idToken || "").split(".");
  if (parts.length !== 3) return null;
  let header, payload;
  try {
    header = JSON.parse(new TextDecoder().decode(b64urlDecode(parts[0])));
    payload = JSON.parse(new TextDecoder().decode(b64urlDecode(parts[1])));
  } catch (_) {
    return null;
  }
  const jwk = (await appleKeys()).find((k) => k.kid === header.kid);
  if (!jwk || header.alg !== "RS256") return null;
  const key = await crypto.subtle.importKey("jwk", jwk, { name: "RSASSA-PKCS1-v1_5", hash: "SHA-256" }, false, ["verify"]);
  const ok = await crypto.subtle.verify(
    "RSASSA-PKCS1-v1_5",
    key,
    b64urlDecode(parts[2]),
    new TextEncoder().encode(parts[0] + "." + parts[1])
  );
  if (!ok) return null;
  if (payload.iss !== "https://appleid.apple.com") return null;
  if (payload.aud !== audience) return null;
  if (!payload.exp || payload.exp < Date.now() / 1000) return null;
  if (!payload.sub) return null;
  return payload;
}

async function signInWithApple(request, env) {
  const body = await request.json().catch(() => ({}));
  const claims = await verifyAppleToken(body.identityToken, env.APPLE_AUDIENCE);
  if (!claims) return error(401, "Apple でのサインインを確認できませんでした。もう一度お試しください。", "invalid_apple_token");

  const userID = "apple:" + claims.sub;
  let user = await env.DB.prepare("SELECT id, points, last_daily FROM users WHERE id = ?").bind(userID).first();
  let isNew = false;
  let signupBonus = 0;
  if (!user) {
    isNew = true;
    // アカウントを削除して作り直した人には、はじめてのボーナスをもう一度は付けない。
    // 削除した日と同じ日なら、毎日ボーナスと広告の回数も引き継ぐ(同じ日にもう一度受け取れないように)
    await ensureExtraTables(env);
    const hash = await signupHash(userID, env);
    const previous = await env.DB.prepare("SELECT last_daily, ad_day, ad_count FROM signup_grants WHERE sub_hash = ?").bind(hash).first();
    signupBonus = previous ? 0 : POINTS.signup;
    const lastDaily = previous && previous.last_daily ? previous.last_daily : null;
    const statements = [
      env.DB.prepare("INSERT INTO users (id, points, created_at, last_daily) VALUES (?, ?, ?, ?)").bind(userID, signupBonus, nowISO(), lastDaily),
    ];
    if (signupBonus > 0) {
      statements.push(
        env.DB.prepare("INSERT INTO ledger (user_id, delta, reason, created_at) VALUES (?, ?, ?, ?)").bind(userID, signupBonus, "signup", nowISO()),
        env.DB.prepare("INSERT OR IGNORE INTO signup_grants (sub_hash, created_at) VALUES (?, ?)").bind(hash, nowISO())
      );
    }
    await env.DB.batch(statements);
    if (previous && previous.ad_day === todayJST() && previous.ad_count > 0) {
      const carried = [];
      for (let i = 0; i < Math.min(previous.ad_count, POINTS.adRewardDailyLimit); i++) {
        carried.push(
          env.DB.prepare("INSERT OR IGNORE INTO ad_rewards (transaction_id, user_id, amount, day, source, created_at) VALUES (?, ?, 0, ?, 'carry', ?)")
            .bind("carry:" + crypto.randomUUID(), userID, todayJST(), nowISO())
        );
      }
      await env.DB.batch(carried);
    }
    user = { id: userID, points: signupBonus, last_daily: lastDaily };
  }
  // authorizationCode(5 分・1 回限り)はその場で refresh_token に換えて保存する(アカウント削除時の失効用)。
  // 鍵が無い・失敗したときはサインインだけ続ける
  if (typeof body.authorizationCode === "string" && body.authorizationCode && appleSIWAConfigured(env)) {
    await ensureAppleRefreshColumn(env);
    try {
      const refreshToken = await appleExchangeCode(body.authorizationCode, env);
      if (refreshToken) {
        await env.DB.prepare("UPDATE users SET apple_refresh_token = ? WHERE id = ?").bind(refreshToken, userID).run();
      }
    } catch (_) {}
  }
  const token = await issueSession(userID, env);
  return json({ token, points: user.points, isNew, signupBonus, dailyAvailable: user.last_daily !== todayJST() });
}

// ---------------------------------------------------------------------
// Apple のトークンの失効(Sign in with Apple REST API)
// 必要な secret: APPLE_TEAM_ID(Team ID)、APPLE_SIWA_KEY_ID(Sign in with Apple の鍵の Key ID)、
// APPLE_SIWA_KEY_P8(.p8 の中身)。client_id は APPLE_AUDIENCE(バンドル ID)
// ---------------------------------------------------------------------

function appleSIWAConfigured(env) {
  return Boolean(env.APPLE_TEAM_ID && env.APPLE_SIWA_KEY_ID && env.APPLE_SIWA_KEY_P8 && env.APPLE_AUDIENCE);
}

let appleRefreshColumnEnsured = false;

/** 既存の DB に apple_refresh_token の列を足す(あれば失敗するので無視。isolate ごとに 1 回) */
async function ensureAppleRefreshColumn(env) {
  if (appleRefreshColumnEnsured) return;
  appleRefreshColumnEnsured = true;
  try {
    await env.DB.prepare("ALTER TABLE users ADD COLUMN apple_refresh_token TEXT").run();
  } catch (_) {}
}

/** client_secret(ES256 の JWT。iss=Team ID, sub=バンドル ID, aud=Apple, 180 日) */
async function appleClientSecret(env) {
  const pem = String(env.APPLE_SIWA_KEY_P8).replace(/\\n/g, "\n");
  const b64 = pem.replace(/-----[^-]+-----/g, "").replace(/\s+/g, "");
  const key = await crypto.subtle.importKey("pkcs8", b64urlDecode(b64.replace(/=+$/, "")), { name: "ECDSA", namedCurve: "P-256" }, false, ["sign"]);
  const now = Math.floor(Date.now() / 1000);
  const header = b64urlEncode(new TextEncoder().encode(JSON.stringify({ alg: "ES256", kid: env.APPLE_SIWA_KEY_ID })));
  const payload = b64urlEncode(
    new TextEncoder().encode(
      JSON.stringify({ iss: env.APPLE_TEAM_ID, iat: now, exp: now + 180 * 86400, aud: "https://appleid.apple.com", sub: env.APPLE_AUDIENCE })
    )
  );
  // WebCrypto の ECDSA 署名は r||s(64 バイト)で、JWS の ES256 がそのまま使える
  const sig = await crypto.subtle.sign({ name: "ECDSA", hash: "SHA-256" }, key, new TextEncoder().encode(header + "." + payload));
  return header + "." + payload + "." + b64urlEncode(sig);
}

/** authorizationCode → refresh_token。取れなければ null */
async function appleExchangeCode(code, env) {
  const res = await fetch(APPLE_TOKEN_URL, {
    method: "POST",
    headers: { "content-type": "application/x-www-form-urlencoded" },
    body: new URLSearchParams({
      grant_type: "authorization_code",
      code,
      client_id: env.APPLE_AUDIENCE,
      client_secret: await appleClientSecret(env),
    }),
  });
  if (!res.ok) return null;
  const data = await res.json().catch(() => null);
  return data && typeof data.refresh_token === "string" && data.refresh_token ? data.refresh_token : null;
}

/** refresh_token を失効させる(iPhone の 設定 → Apple アカウント →「Apple でサインイン」から消える) */
async function appleRevoke(refreshToken, env) {
  await fetch(APPLE_REVOKE_URL, {
    method: "POST",
    headers: { "content-type": "application/x-www-form-urlencoded" },
    body: new URLSearchParams({
      client_id: env.APPLE_AUDIENCE,
      client_secret: await appleClientSecret(env),
      token: refreshToken,
      token_type_hint: "refresh_token",
    }),
  });
}

// ---------------------------------------------------------------------
// ポイント
// ---------------------------------------------------------------------

async function me(user, env, request) {
  // 期限が切れたプランのポイントの残りを消してから残高を返す(src/subscriptions.js)
  await expirePlanPoints(env, user.id);
  const extra = {};
  // 使っている間はセッションが切れないように、残りが短ければ新しいトークンを返す(アプリが差し替える)
  if (user.sessionExp && user.sessionExp - Date.now() / 1000 < SESSION_RENEW_DAYS * 86400) {
    extra.token = await issueSession(user.id, env);
  }
  return json({
    id: user.id,
    // リワード広告のサーバー側検証で Google に渡す ID(アカウントの ID は渡さない)
    rewardID: await rewardIDFor(user.id, env),
    ...extra,
    points: await balance(env, user.id),
    dailyAvailable: user.last_daily !== todayJST(),
    prices: POINTS,
    // Google の声(日本語)が使えるか。アプリはこれが false のとき Google の声の選択肢を出さない
    googleTTS: Boolean(env.GOOGLE_TTS_API_KEY),
    // OpenAI の声の名前(AIボイス)で「話し方」の指示が効くか。Google の声で代わりに読むときは効かないので、アプリは入力欄を出さない
    speechInstructions: !openAIVoicesViaGoogle(env, request),
    // おまかせ編集の AI のオーダー読み取り(/v1/autoedit/plan)をこの要求の送り主が使えるか(wrangler.toml の AUTO_EDIT_PLANNER)
    autoEditPlanner: modeAllows(env.AUTO_EDIT_PLANNER, request),
    // おまかせ編集の AI カット(GPT-6.3 Astra。/v1/autoedit/cut)をこの要求の送り主が使えるか(wrangler.toml の AI_CUT)
    aiCut: modeAllows(env.AI_CUT, request),
    // アプリ内課金のプラン(free / standard / pro)と期限(ミリ秒)。src/subscriptions.js
    subscription: await subscriptionState(env, user.id),
    ...(await adState(env, user.id)),
  });
}

// ---------------------------------------------------------------------
// リワード広告
// ---------------------------------------------------------------------

async function adState(env, userID) {
  const row = await env.DB.prepare("SELECT COUNT(*) AS n FROM ad_rewards WHERE user_id = ? AND day = ?")
    .bind(userID, todayJST())
    .first();
  return { adRewardsToday: row ? row.n : 0, adRewardLimit: POINTS.adRewardDailyLimit, adRewardPoints: POINTS.adReward };
}

/** 1 回分を付与(同じ transaction_id は 1 回だけ・1 日の上限まで)。付与したら true */
async function grantAdReward(env, userID, transactionID, source) {
  const exists = await env.DB.prepare("SELECT id FROM users WHERE id = ?").bind(userID).first();
  if (!exists) return false;
  // 上限の確認・残高・台帳・視聴の記録を 1 つのまとまり(batch)で行う。別々の視聴が同時に届いても上限を超えず、
  // 途中で失敗したら記録も残らない(次に届いたときに付く)。視聴の記録は最後(上の文はその記録がまだ無いことを条件にしている)
  const day = todayJST();
  const allowed = "NOT EXISTS (SELECT 1 FROM ad_rewards WHERE transaction_id = ?) AND (SELECT COUNT(*) FROM ad_rewards WHERE user_id = ? AND day = ?) < ?";
  const values = [userID, transactionID, userID, day, POINTS.adRewardDailyLimit];
  const results = await env.DB.batch([
    env.DB.prepare(`INSERT INTO ledger (user_id, delta, reason, created_at) SELECT id, ?, ?, ? FROM users WHERE id = ? AND ${allowed}`)
      .bind(POINTS.adReward, "ad:" + source, nowISO(), ...values),
    env.DB.prepare(`UPDATE users SET points = points + ? WHERE id = ? AND ${allowed}`).bind(POINTS.adReward, ...values),
    env.DB.prepare(
      `INSERT INTO ad_rewards (transaction_id, user_id, amount, day, source, created_at) SELECT ?, id, ?, ?, ?, ? FROM users WHERE id = ? AND ${allowed}`
    ).bind(transactionID, POINTS.adReward, day, source, nowISO(), ...values),
  ]);
  const last = results[results.length - 1];
  return Boolean(last && last.meta && last.meta.changes > 0);
}

/** TestFlight でテスト広告のポイントを受け取ってよいアカウント(GitHub の secret TEST_AD_USERS。カンマ区切りの ID) */
function testAdUsers(env) {
  return new Set(String(env.TEST_AD_USERS || "").split(",").map((s) => s.trim()).filter(Boolean));
}

/** アプリが「最後まで見た」と伝える。テスト期間(ALLOW_CLIENT_AD_CLAIM=1)だけここで付与し、本番は SSV を待つ */
async function adClaim(request, user, env) {
  // TestFlight・App Review のテスト広告は SSV が来ないので、その場合だけアプリの申告で足す(1 日の上限あり)。
  // 「テスト版で動いている」ことは、Apple が署名した AppTransaction(appTransaction.js)で確かめる。
  // それが送れない古い端末などのために、TEST_AD_USERS に名前のあるアカウントも認める
  const body = await request.json().catch(() => ({}));
  let testBuild = false;
  if (body && typeof body.appTransaction === "string") {
    const payload = await verifyAppTransaction(body.appTransaction, { bundleID: env.APPLE_AUDIENCE });
    testBuild = isSandbox(payload);
  }
  if (!testBuild && request.headers.get("x-vm-test-build") === "1") {
    testBuild = testAdUsers(env).has(user.id);
  }
  const clientGrant = env.ALLOW_CLIENT_AD_CLAIM === "1" || testBuild;
  let granted = false;
  if (clientGrant) {
    granted = await grantAdReward(env, user.id, "client:" + crypto.randomUUID(), "client");
  }
  return json({
    points: await balance(env, user.id),
    granted,
    pending: !clientGrant,
    ...(await adState(env, user.id)),
  });
}

// ---------------------------------------------------------------------
// 使い方の統計(匿名)
// ---------------------------------------------------------------------

const MAX_EVENTS_PER_POST = 100;
const ALLOWED_EVENT_NAMES = new Set([
  // growth metrics: paywall, purchase steps, point shortage, auto edit start/finish
  "paywall_view", "purchase_start", "purchase_success", "purchase_failed", "purchase_cancelled", "purchase_pending",
  "points_blocked", "points_view", "auto_edit_start", "auto_edit_done", "auto_edit_cancelled", "auto_edit_failed",
  // editing styles: save/apply, reading a finished video on device
  "style_save", "style_apply", "style_import_start", "style_import_done", "style_import_failed", "style_import_cancelled",
  "preference_accept", "preference_reject", "preference_offer", "style_update", "job_word_warning", "sample_open", "revision_recheck", "job_diff", "revision_replay", "style_export_apply", "review_copy_export", "client_preset_save", "client_preset_apply", "safe_area_check", "style_bookends_insert", "cover_auto", "brief_create", "revision_parse", "revision_apply", "brief_export",
  "app_open", "app_close", "project_create", "project_open", "panel", "sheet", "analysis",
  "edit_correction_summary",
  "export_start", "export_done", "export_failed", "export_cancelled",
  // 字幕の自動作成: Whisper モデルの読み込み時間(区分)と、待ちきれずに Apple 音声認識へ切り替えた回
  "whisper_load", "whisper_switch_apple",
  // 使い勝手の計測: 流れ(取り込み → 字幕 → 書き出し)・迷っている印・感想・動作の重さ
  "media_add", "transcribe_start", "transcribe_done", "transcribe_failed", "transcribe_cancelled",
  "panel_cancel", "undo", "disabled_tap", "search_pick", "search_no_result", "search_abandon",
  "feedback", "metrics", "diagnostic",
  // クラッシュ・固まりの 1 件ごとの記録(種類・理由・スタックの先頭)と、カメラ画面の進み方(開いた・動いた・失敗・時間切れ)
  "crash", "hang", "camera",
  // マルチカメラ: 音声同期の結果(high/medium/fail/cancel/skipped・時計のずれの補正・経由)と、合成に入れられなかったアングルの数
  "multicam_sync", "multicam_angle_dropped",
  // TikTok への投稿(始めた・終わった)と、カメラで撮って「使う」を押した回
  "tiktok_share_start", "tiktok_share_done", "camera_record_use",
]);

// 送信の回数の上限(1 時間ごと。端末 = install ごとと、IP ごと)。アプリは 1 分に 1 回か 20 件たまるごとに送るので、
// ふつうの使い方では届かない。install は送る側が決められるので、IP ごとの上限も見る(同じ回線の人たちの分、多めにしてある)
const EVENT_POSTS_PER_INSTALL_PER_HOUR = 240;
const EVENT_POSTS_PER_IP_PER_HOUR = 2400;
const HOUR_MS = 3600 * 1000;

let eventRateEnsured = false;

/** 送信を 1 回と数え、この 1 時間の回数が limit を超えていたら false。記録を使えないときは通す(統計を止めない) */
async function countEventPost(env, key, limit) {
  const hour = Math.floor(Date.now() / HOUR_MS);
  try {
    // 既存の DB に表を足す(schema.sql にもある。isolate ごとに 1 回)
    if (!eventRateEnsured) {
      await env.DB.prepare(
        "CREATE TABLE IF NOT EXISTS event_rate (key TEXT NOT NULL, hour INTEGER NOT NULL, n INTEGER NOT NULL DEFAULT 0, PRIMARY KEY (key, hour))"
      ).run();
      eventRateEnsured = true;
    }
    await env.DB.prepare("INSERT INTO event_rate (key, hour, n) VALUES (?, ?, 1) ON CONFLICT(key, hour) DO UPDATE SET n = n + 1")
      .bind(key, hour).run();
    const row = await env.DB.prepare("SELECT n FROM event_rate WHERE key = ? AND hour = ?").bind(key, hour).first();
    return !(row && row.n > limit);
  } catch (_) {
    return true;
  }
}

/** 送信の回数の記録(event_rate)のうち、1 日より古い行を消す(表がまだ無い DB では何もしない) */
async function purgeOldEventRate(env) {
  try {
    await env.DB.prepare("DELETE FROM event_rate WHERE hour < ?").bind(Math.floor(Date.now() / HOUR_MS) - 24).run();
  } catch (_) {}
}

function tooManyEvents() {
  return error(429, "送信が多すぎます。しばらくしてからお試しください。", "rate_limited");
}

async function ingestEvents(request, env) {
  // 回数の上限は、本文を読む前に IP で、読んだあとに端末(install)で見る
  if (!(await countEventPost(env, "ip:" + (await hashIP(request, env)), EVENT_POSTS_PER_IP_PER_HOUR))) return tooManyEvents();
  const body = await request.json().catch(() => null);
  if (!body || typeof body.install !== "string" || !Array.isArray(body.events)) return error(400, "形式が正しくありません", "bad_request");
  const install = body.install.slice(0, 64);
  if (!/^[0-9a-f-]{8,64}$/.test(install)) return error(400, "形式が正しくありません", "bad_request");
  if (!(await countEventPost(env, "install:" + install, EVENT_POSTS_PER_INSTALL_PER_HOUR))) return tooManyEvents();
  const events = body.events.slice(0, MAX_EVENTS_PER_POST);
  const meta = {
    app: String(body.app || "").slice(0, 32),
    build: String(body.build || "").slice(0, 16),
    os: String(body.os || "").slice(0, 32),
    device: String(body.device || "").slice(0, 32),
    locale: String(body.locale || "").slice(0, 16),
  };
  const now = nowISO();
  const statements = [];
  for (const e of events) {
    if (!e || typeof e.name !== "string" || !ALLOWED_EVENT_NAMES.has(e.name)) continue;
    const params = {};
    if (e.params && typeof e.params === "object") {
      for (const [k, v] of Object.entries(e.params).slice(0, 12)) {
        if (e.name === "edit_correction_summary") {
          // Counts only. Never accept free text or project identifiers here.
          if (typeof v !== "string") continue;
          if (["text", "layout", "volume", "cut", "restore", "music", "color", "retry"].includes(k)
              && /^(0|[1-9][0-9]{0,2})$/.test(v)) params[k] = v;
          if (k === "style" && ["0", "1"].includes(v)) params[k] = v;
          if (k === "length" && ["<10s", "10-30s", "30s-1m", "1-3m", "3-10m", ">10m"].includes(v)) params[k] = v;
          continue;
        }
        params[String(k).slice(0, 32)] = String(v).slice(0, 80);
      }
    }
    if (e.name === "edit_correction_summary" && !(params.length && params.style)) continue;
    statements.push(
      env.DB.prepare(
        "INSERT INTO events (install_id, name, params, app_version, os_version, device, locale, client_time, created_at) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)"
      ).bind(install, e.name, JSON.stringify(params), meta.app + " (" + meta.build + ")", meta.os, meta.device, meta.locale,
             String(e.t || "").slice(0, 32), now)
    );
  }
  if (statements.length) await env.DB.batch(statements);
  return json({ accepted: statements.length });
}

// ---------------------------------------------------------------------
// 問い合わせ(/support のフォーム。ログイン不要)
// ---------------------------------------------------------------------

/** IP を直接は保存しない(SESSION_SECRET と一緒に SHA-256 にした先頭 32 文字) */
async function hashIP(request, env) {
  const ip = request.headers.get("cf-connecting-ip") || request.headers.get("x-forwarded-for") || "";
  const digest = await crypto.subtle.digest("SHA-256", new TextEncoder().encode(ip + "|" + (env.SESSION_SECRET || "")));
  return Array.from(new Uint8Array(digest)).map((b) => b.toString(16).padStart(2, "0")).join("").slice(0, 32);
}

async function contact(request, env) {
  const contentType = request.headers.get("content-type") || "";
  const wantsJSON = contentType.includes("application/json");
  const reply = (status, title, text) => (wantsJSON ? error(status, text, status === 429 ? "rate_limited" : "bad_request") : html(contactPage(title, text), status));
  let fields = {};
  if (wantsJSON) {
    fields = (await request.json().catch(() => null)) || {};
  } else {
    const form = await request.formData().catch(() => null);
    if (form) for (const key of ["kind", "message", "email"]) fields[key] = form.get(key);
  }
  const kind = String(fields.kind || "");
  const message = String(fields.message || "").trim();
  const email = String(fields.email || "").trim().slice(0, 200);
  if (!Object.hasOwn(CONTACT_KINDS, kind)) return reply(400, "送信できませんでした", "種類を選んでください。");
  if (!message) return reply(400, "送信できませんでした", "内容を書いてください。");
  if (message.length > CONTACT_MAX_CHARS) return reply(400, "送信できませんでした", `内容は ${CONTACT_MAX_CHARS} 文字までです。`);
  if (email && !/^[^\s@]+@[^\s@]+\.[^\s@]+$/.test(email)) return reply(400, "送信できませんでした", "メールアドレスの形が正しくありません。");

  const ipHash = await hashIP(request, env);
  const since = new Date(Date.now() - 86400 * 1000).toISOString();
  const count = await env.DB.prepare("SELECT COUNT(*) AS n FROM contacts WHERE ip_hash = ? AND created_at >= ?").bind(ipHash, since).first();
  if (count && count.n >= CONTACT_PER_IP_PER_DAY) return reply(429, "送信できませんでした", "送信が多すぎます。明日もう一度お試しください。");

  await env.DB.prepare("INSERT INTO contacts (kind, message, email, created_at, ip_hash) VALUES (?, ?, ?, ?, ?)")
    .bind(kind, message, email || null, nowISO(), ipHash)
    .run();
  if (wantsJSON) return json({ received: true });
  return html(contactPage("受け付けました", "お問い合わせを受け付けました。返信先メールを書いた場合は、確認のうえご連絡します。"));
}

function contactPage(title, text) {
  const esc = (v) => String(v == null ? "" : v).replace(/[&<>"]/g, (c) => ({ "&": "&amp;", "<": "&lt;", ">": "&gt;", '"': "&quot;" }[c]));
  return `<!doctype html><html lang="ja"><head><meta charset="utf-8"><title>${esc(title)} - Video Mania</title>${PAGE_STYLE}</head><body>
<h1>${esc(title)}</h1>
<p>${esc(text)}</p>
<p><a href="/support">サポートページへ戻る</a></p>
</body></html>`;
}

/**
 * はじめて使った人が、24 時間以内に 1 本保存したか、7 日以内にもう 1 本作ったか。byVersion: 週ごとではなく、はじめに使った版ごとに数える。
 * 「もう 1 本」= 保存したあとで新しいプロジェクトを作って、また保存した(同じ動画の書き出し直しは数えない)。
 * 90 日より古い記録は消してあるので、前からいた人を「はじめて」と数えないように、60 日前までを見る
 */
async function repeatUse(env, since, byVersion) {
  const oldest = new Date(Date.now() - 60 * 86400 * 1000).toISOString();
  const key = byVersion ? "s.app_version" : "date(s.t0, '+9 hours', 'weekday 0', '-6 days')";
  const rows = (await env.DB.prepare(
    `WITH started AS (
       SELECT install_id, MIN(id) AS first, created_at AS t0, app_version FROM events GROUP BY install_id
     ), steps AS (
       SELECT install_id, id, name, created_at,
              SUM(name = 'export_done') OVER (PARTITION BY install_id ORDER BY id) AS saved
         FROM events
        WHERE created_at >= ?1
          AND (name = 'project_create' OR (name = 'export_done' AND COALESCE(json_extract(params, '$.audio_only'), '0') <> '1'))
     ), marked AS (
       SELECT install_id, name, created_at,
              SUM(name = 'project_create' AND saved > 0) OVER (PARTITION BY install_id ORDER BY id) AS another
         FROM steps
     ), people AS (
       SELECT install_id,
              MIN(CASE WHEN name = 'export_done' THEN created_at END) AS t1,
              MIN(CASE WHEN name = 'export_done' AND another > 0 THEN created_at END) AS t2
         FROM marked GROUP BY install_id
     )
     SELECT ${key} AS k, COUNT(*) AS n,
            COALESCE(SUM(julianday(p.t1) - julianday(s.t0) <= 1), 0) AS saved,
            COALESCE(SUM(julianday(p.t2) - julianday(s.t0) <= 7), 0) AS again,
            SUM(julianday(?2) - julianday(s.t0) < 7) AS waiting
       FROM started s LEFT JOIN people p ON p.install_id = s.install_id
      WHERE s.t0 >= ?1
      GROUP BY k ORDER BY MAX(s.t0) DESC LIMIT 12`
  ).bind(since > oldest ? since : oldest, nowISO()).all()).results || [];
  const share = (n, all) => `${n}人(${Math.round((n / all) * 100)}%)`;
  return rows.map((r) => ({
    [byVersion ? "はじめの版" : "はじめた週(月曜)"]: r.k,
    "はじめた人": r.n + "人",
    "24時間以内に保存": share(r.saved, r.n),
    "7日以内にもう1本": share(r.again, r.n),
    "まだ7日たっていない": r.waiting + "人",
  }));
}

/** 集計ページ(?token=STATS_TOKEN)。GitHub の secret STATS_TOKEN を設定すると開ける */
async function stats(url, env) {
  const token = url.searchParams.get("token") || "";
  if (!env.STATS_TOKEN || token !== env.STATS_TOKEN) return error(403, "token が必要です", "forbidden");
  const days = Math.min(90, Math.max(1, Number(url.searchParams.get("days") || 30)));
  const since = new Date(Date.now() - days * 86400 * 1000).toISOString();

  const q = async (sql, ...binds) => (await env.DB.prepare(sql).bind(...binds).all()).results || [];
  const daily = await q(
    "SELECT substr(created_at, 1, 10) AS day, COUNT(DISTINCT install_id) AS installs, COUNT(*) AS events FROM events WHERE created_at >= ? GROUP BY day ORDER BY day DESC",
    since
  );
  const totals = await q("SELECT COUNT(DISTINCT install_id) AS installs, COUNT(*) AS events FROM events WHERE created_at >= ?", since);
  // この表を作れなくても、ほかの数字は出す
  const [repeatByWeek, repeatByVersion] = await Promise.all([false, true].map((byVersion) => repeatUse(env, since, byVersion).catch(() => [])));
  const names = await q(
    "SELECT name, COUNT(*) AS n, COUNT(DISTINCT install_id) AS installs FROM events WHERE created_at >= ? GROUP BY name ORDER BY n DESC",
    since
  );
  const panels = await q(
    "SELECT json_extract(params, '$.name') AS name, COUNT(*) AS n, COUNT(DISTINCT install_id) AS installs FROM events WHERE created_at >= ? AND name IN ('panel','sheet','analysis') GROUP BY name ORDER BY n DESC LIMIT 60",
    since
  );
  const exportsRows = await q(
    "SELECT name, json_extract(params, '$.length') AS length, COUNT(*) AS n FROM events WHERE created_at >= ? AND name IN ('export_done','export_failed','export_cancelled') GROUP BY name, length ORDER BY name, n DESC",
    since
  );
  const failed = await q(
    "SELECT json_extract(params, '$.kind') AS kind, COUNT(*) AS n FROM events WHERE created_at >= ? AND name = 'export_failed' GROUP BY kind ORDER BY n DESC",
    since
  );
  const versions = await q(
    "SELECT app_version, os_version, COUNT(DISTINCT install_id) AS installs FROM events WHERE created_at >= ? GROUP BY app_version, os_version ORDER BY installs DESC LIMIT 20",
    since
  );

  // ---- 使い勝手の計測 ----
  // 流れ: その段階まで進んだ端末の数(起動した端末に対する割合)
  const funnelSteps = [
    ["app_open", "起動した"], ["project_create", "プロジェクトを作った"], ["media_add", "動画・写真を入れた"],
    ["transcribe_done", "字幕を自動で作った"], ["export_done", "書き出した"],
  ];
  const funnelRows = await q(
    "SELECT name, COUNT(DISTINCT install_id) AS installs FROM events WHERE created_at >= ? AND name IN ('app_open','project_create','media_add','transcribe_done','export_done') GROUP BY name",
    since
  );
  const funnelMap = Object.fromEntries(funnelRows.map((r) => [r.name, r.installs]));
  const opened = funnelMap.app_open || 0;
  const funnel = funnelSteps.map(([name, label]) => ({
    step: label,
    installs: funnelMap[name] || 0,
    rate: opened ? Math.round(((funnelMap[name] || 0) / opened) * 100) + "%" : "-",
  }));
  // 迷っている印: パネルを開いてキャンセルした割合
  const panelCancel = await q(
    `SELECT p.name AS name, p.n AS opened, COALESCE(c.n, 0) AS cancelled,
            ROUND(100.0 * COALESCE(c.n, 0) / p.n) || '%' AS rate
       FROM (SELECT json_extract(params, '$.name') AS name, COUNT(*) AS n FROM events WHERE created_at >= ? AND name = 'panel' GROUP BY 1) p
       LEFT JOIN (SELECT json_extract(params, '$.name') AS name, COUNT(*) AS n FROM events WHERE created_at >= ? AND name = 'panel_cancel' GROUP BY 1) c
         ON c.name = p.name
      WHERE p.n >= 3
      ORDER BY (1.0 * COALESCE(c.n, 0) / p.n) DESC LIMIT 30`,
    since, since
  );
  const undoAfter = await q(
    "SELECT json_extract(params, '$.after') AS after, COUNT(*) AS n, COUNT(DISTINCT install_id) AS installs FROM events WHERE created_at >= ? AND name = 'undo' GROUP BY after ORDER BY n DESC LIMIT 30",
    since
  );
  const disabledTaps = await q(
    "SELECT COALESCE(json_extract(params, '$.icon'), json_extract(params, '$.tool')) AS icon, MAX(json_extract(params, '$.tool')) AS tool, COUNT(*) AS n, COUNT(DISTINCT install_id) AS installs FROM events WHERE created_at >= ? AND name = 'disabled_tap' GROUP BY 1 ORDER BY n DESC LIMIT 30",
    since
  );
  const searchSummary = await q(
    "SELECT name, COUNT(*) AS n, COUNT(DISTINCT install_id) AS installs FROM events WHERE created_at >= ? AND name IN ('search_pick','search_no_result','search_abandon') GROUP BY name ORDER BY n DESC",
    since
  );
  const searchPicks = await q(
    "SELECT COALESCE(json_extract(params, '$.icon'), json_extract(params, '$.tool')) AS icon, MAX(json_extract(params, '$.tool')) AS tool, COUNT(*) AS n FROM events WHERE created_at >= ? AND name = 'search_pick' GROUP BY 1 ORDER BY n DESC LIMIT 20",
    since
  );
  const transcribe = await q(
    "SELECT name, json_extract(params, '$.engine') AS engine, COUNT(*) AS n FROM events WHERE created_at >= ? AND name IN ('transcribe_start','transcribe_done','transcribe_failed','transcribe_cancelled') GROUP BY name, engine ORDER BY engine, name",
    since
  );
  // AI の送り先(noteBackend)。新しい送り先で作れた回数と、失敗した回数・最後の理由。表がまだ無ければ空
  const backends = await q(
    "SELECT day, name, n, COALESCE(detail, '') AS detail FROM ai_backend_log WHERE day >= ? ORDER BY day DESC, name",
    since.slice(0, 10)
  ).catch(() => []);
  // かかった時間: 開いてから書き出すまで・字幕を作ってから書き出すまで
  const timeToExport = await q(
    "SELECT json_extract(params, '$.since_open') AS since_open, COUNT(*) AS n FROM events WHERE created_at >= ? AND name = 'export_done' AND json_extract(params, '$.since_open') IS NOT NULL GROUP BY since_open ORDER BY n DESC",
    since
  );
  const timeAfterCaptions = await q(
    "SELECT json_extract(params, '$.since_captions') AS since_captions, COUNT(*) AS n FROM events WHERE created_at >= ? AND name = 'export_start' AND json_extract(params, '$.since_captions') IS NOT NULL GROUP BY since_captions ORDER BY n DESC",
    since
  );
  // ひとことの感想
  const feedback = await q(
    "SELECT json_extract(params, '$.rating') AS rating, COALESCE(json_extract(params, '$.reason'), '') AS reason, COUNT(*) AS n FROM events WHERE created_at >= ? AND name = 'feedback' GROUP BY rating, reason ORDER BY rating DESC, n DESC",
    since
  );
  // 動作の重さ(MetricKit。1 日 1 回ほどのまとめ)
  const performance = await q(
    `SELECT app_version, device, COUNT(*) AS reports,
            ROUND(AVG(CAST(json_extract(params, '$.launch_ms') AS REAL))) AS launch_ms,
            ROUND(AVG(CAST(json_extract(params, '$.hang_ms') AS REAL))) AS hang_ms,
            SUM(CAST(COALESCE(json_extract(params, '$.hangs'), 0) AS INTEGER)) AS hangs,
            ROUND(AVG(CAST(json_extract(params, '$.peak_mb') AS REAL))) AS peak_mb,
            SUM(CAST(COALESCE(json_extract(params, '$.fg_abnormal'), 0) AS INTEGER)) AS abnormal_exits,
            SUM(CAST(COALESCE(json_extract(params, '$.fg_memory'), 0) AS INTEGER)) AS memory_exits
       FROM events WHERE created_at >= ? AND name = 'metrics'
      GROUP BY app_version, device ORDER BY reports DESC LIMIT 30`,
    since
  );
  const diagnostics = await q(
    `SELECT app_version, SUM(CAST(json_extract(params, '$.crashes') AS INTEGER)) AS crashes,
            SUM(CAST(json_extract(params, '$.hangs') AS INTEGER)) AS hangs,
            SUM(CAST(json_extract(params, '$.cpu') AS INTEGER)) AS cpu,
            SUM(CAST(json_extract(params, '$.disk') AS INTEGER)) AS disk
       FROM events WHERE created_at >= ? AND name = 'diagnostic'
      GROUP BY app_version ORDER BY app_version DESC LIMIT 20`,
    since
  );
  // クラッシュ・固まり・カメラの記録(1 件ずつ。原因を追うため。カメラはうまくいかなかった回だけ。開いた・動いた・閉じたは「出来事の種類」の数で見る)
  const incidents = (await q(
    `SELECT created_at, name, app_version, device, os_version, params FROM events
      WHERE created_at >= ? AND (name IN ('crash', 'hang')
         OR (name = 'camera' AND json_extract(params, '$.step') IN ('failed', 'timeout', 'denied')))
      ORDER BY id DESC LIMIT 40`,
    since
  )).map((r) => {
    let detail = r.params;
    try {
      detail = Object.entries(JSON.parse(r.params || "{}")).map(([k, v]) => k + "=" + v).join(" / ");
    } catch (_) {}
    return { ...r, params: detail };
  });
  // 問い合わせ(最新 100 件。期間に関係なく)
  const contacts = (await q("SELECT id, created_at, kind, email, message FROM contacts ORDER BY id DESC LIMIT 100")).map((r) => ({
    ...r,
    kind: Object.hasOwn(CONTACT_KINDS, r.kind) ? CONTACT_KINDS[r.kind] : r.kind,
  }));
  const esc = (v) => String(v == null ? "" : v).replace(/[&<>"]/g, (c) => ({ "&": "&amp;", "<": "&lt;", ">": "&gt;", '"': "&quot;" }[c]));
  const table = (rows, cols) =>
    rows.length
      ? "<table><tr>" + cols.map((c) => "<th>" + esc(c) + "</th>").join("") + "</tr>" +
        rows.map((r) => "<tr>" + cols.map((c) => "<td>" + esc(r[c]) + "</td>").join("") + "</tr>").join("") + "</table>"
      : "<p>(なし)</p>";
  const t = totals[0] || { installs: 0, events: 0 };
  const page = `<!doctype html><html lang="ja"><head><meta charset="utf-8"><title>Video Mania 利用状況</title>${PAGE_STYLE}
<style>table{border-collapse:collapse;margin:8px 0 20px;font-size:14px}th,td{border:1px solid #8884;padding:4px 10px;text-align:left}th{background:#8882}</style></head><body>
<h1>Video Mania 利用状況(直近 ${days} 日)</h1>
<p>期間: <a href="?token=${esc(token)}&days=7">7 日</a> / <a href="?token=${esc(token)}&days=30">30 日</a> / <a href="?token=${esc(token)}&days=90">90 日</a></p>
<p>利用端末 <b>${t.installs}</b> 台・出来事 <b>${t.events}</b> 件</p>
<h2>はじめて使った人の、その後</h2><p>めやす: 20人のうち、24時間以内に保存が15人、7日以内にもう1本が8人。</p>
${table(repeatByWeek, Object.keys(repeatByWeek[0] || {}))}${table(repeatByVersion, Object.keys(repeatByVersion[0] || {}))}
<h2>日ごとの利用端末</h2>${table(daily, ["day", "installs", "events"])}
<h2>出来事の種類</h2>${table(names, ["name", "n", "installs"])}
<h2>よく使われる機能(パネル・画面・AI)</h2>${table(panels, ["name", "n", "installs"])}
<h2>書き出し(長さ別)</h2>${table(exportsRows, ["name", "length", "n"])}
<h2>書き出しの失敗の種類</h2>${table(failed, ["kind", "n"])}
<h2>バージョン・OS</h2>${table(versions, ["app_version", "os_version", "installs"])}
<h1>使い勝手</h1>
<h2>流れ(その段階まで進んだ端末)</h2>${table(funnel, ["step", "installs", "rate"])}
<h2>パネルを開いてキャンセルした割合(高いほど迷っている)</h2>${table(panelCancel, ["name", "opened", "cancelled", "rate"])}
<h2>元に戻す直前の操作(意図と違った印)</h2>${table(undoAfter, ["after", "n", "installs"])}
<h2>使えないボタンを押した(理由が伝わっていない印)</h2>${table(disabledTaps, ["tool", "icon", "n", "installs"])}
<h2>機能を探す</h2>${table(searchSummary, ["name", "n", "installs"])}${table(searchPicks, ["tool", "icon", "n"])}
<h2>字幕の自動作成</h2>${table(transcribe, ["engine", "name", "n"])}
<h2>AI の送り先(新しい送り先を使った回数。:failed は失敗して元の送り先でやり直した回数)</h2>${table(backends, ["day", "name", "n", "detail"])}
<h2>開いてから書き出すまで</h2>${table(timeToExport, ["since_open", "n"])}
<h2>字幕を作ってから書き出すまで</h2>${table(timeAfterCaptions, ["since_captions", "n"])}
<h2>ひとことの感想</h2>${table(feedback, ["rating", "reason", "n"])}
<h2>動作の重さ(MetricKit)</h2>${table(performance, ["app_version", "device", "reports", "launch_ms", "hang_ms", "hangs", "peak_mb", "abnormal_exits", "memory_exits"])}
<h2>クラッシュ・固まり</h2>${table(diagnostics, ["app_version", "crashes", "hangs", "cpu", "disk"])}
<h2>クラッシュ・固まり・カメラの記録(最新 40 件)</h2>${table(incidents, ["created_at", "name", "app_version", "device", "os_version", "params"])}
<h1>問い合わせ(最新 100 件)</h1>${table(contacts, ["id", "created_at", "kind", "email", "message"])}
</body></html>`;
  return html(page);
}

/** アカウントの削除(Apple のトークンを失効させてから、ポイント・台帳・広告の記録をすべて消す) */
async function deleteAccount(user, env) {
  // 失効に失敗しても削除は続ける
  if (appleSIWAConfigured(env)) {
    await ensureAppleRefreshColumn(env);
    try {
      const row = await env.DB.prepare("SELECT apple_refresh_token FROM users WHERE id = ?").bind(user.id).first();
      if (row && row.apple_refresh_token) await appleRevoke(row.apple_refresh_token, env);
    } catch (_) {}
  }
  await forgetSubscriptions(env, user.id);
  // 作り直したときにはじめてのボーナスをもう一度付けないよう、元に戻せない印(HMAC)と、その日の毎日ボーナス・広告の回数だけを残す
  await ensureExtraTables(env);
  const ads = await adState(env, user.id);
  await env.DB.prepare(
    `INSERT INTO signup_grants (sub_hash, created_at, last_daily, ad_day, ad_count) VALUES (?, ?, ?, ?, ?)
     ON CONFLICT(sub_hash) DO UPDATE SET last_daily = excluded.last_daily, ad_day = excluded.ad_day, ad_count = excluded.ad_count`
  ).bind(await signupHash(user.id, env), nowISO(), user.last_daily || null, todayJST(), ads.adRewardsToday).run();
  await env.DB.batch([
    env.DB.prepare("DELETE FROM ad_rewards WHERE user_id = ?").bind(user.id),
    env.DB.prepare("DELETE FROM ledger WHERE user_id = ?").bind(user.id),
    env.DB.prepare("DELETE FROM feature_trials WHERE user_id = ?").bind(user.id),
    env.DB.prepare("DELETE FROM reward_ids WHERE user_id = ?").bind(user.id),
    env.DB.prepare("DELETE FROM users WHERE id = ?").bind(user.id),
  ]);
  // 送り直しの印も消す(表がまだ無い DB でも、削除は終わらせる)
  try {
    await env.DB.prepare("DELETE FROM charged_requests WHERE user_id = ?").bind(user.id).run();
  } catch (_) {}
  try {
    await env.DB.prepare("DELETE FROM ask_receipts WHERE uid = ?").bind(user.id).run();
} catch (_) {}
try {
    await env.DB.prepare("DELETE FROM cut_results WHERE user_id = ?").bind(user.id).run();
  } catch (_) {}
  return json({ deleted: true });
}

function html(body, status = 200) {
  return new Response(body, { status, headers: { "content-type": "text/html; charset=utf-8" } });
}

const PAGE_STYLE = `<meta name="viewport" content="width=device-width, initial-scale=1"><style>body{font-family:-apple-system,system-ui,sans-serif;max-width:720px;margin:0 auto;padding:24px 16px;line-height:1.7;color:#222;background:#fff}h1{font-size:1.5em}h2{font-size:1.15em;margin-top:1.6em}select,textarea,input{width:100%;box-sizing:border-box;font:inherit;padding:6px 8px;color:inherit;background:transparent;border:1px solid #8888;border-radius:6px}button{font:inherit;padding:8px 24px;border-radius:8px;border:1px solid #8888;background:#8882;color:inherit}@media (prefers-color-scheme: dark){body{color:#eee;background:#111}a{color:#8cf}}</style>`;

const PRIVACY_HTML = `<!doctype html><html lang="ja"><head><meta charset="utf-8"><title>Video Mania プライバシーポリシー</title>${PAGE_STYLE}</head><body>
<h1>Video Mania プライバシーポリシー</h1>
<p>最終更新日: 2026年12月27日</p>
<h2>1. 動画・写真</h2>
<p>編集する動画・写真・プロジェクトは、お使いの iPhone の中で処理・保存されます。外に送られるのは、次の「クラウド AI」を選んだときだけです。</p>
<h2>2. クラウド AI を使う場合</h2>
<p>「クラウド AI」を選んだときだけ、次の内容が外部の AI に送られます。文字起こしのための音声は、米国の OpenAI, L.L.C. または Cloudflare, Inc.(Workers AI)に送られます。字幕の整え・翻訳・台本作成・編集チェックのための文章は OpenAI に送られます。おまかせ編集で「AIで作る」を選ぶと、動画から抜き出した小さな写真、話した言葉の文字、書いた希望が OpenAI に送られます。「くわしい設定」で動画を送る作り方を選んだときだけ、小さくした動画(音を含む)が OpenAI に送られ、処理が終わるとすぐに削除されます(通信が切れたときなども 1 時間以内に消えます)。読み上げのための文章は OpenAI に送られ、声を Google の AI で作るときは Google LLC にも送られます(どの声を選んでも、不適切な内容と読み方の確認のため、文章は OpenAI に送られます)。ポイントを使う場合は開発者のサーバーを経由しますが、開発者のサーバーには内容を保存しません。OpenAI は、送られた内容を不正利用の確認のため最大 30 日保管することがありますが、AI の学習には使いません。Cloudflare は、音声を処理が終わったあとは保持せず、AI の学習にも使いません。自分の OpenAI キーを使う場合は、OpenAI にだけ送られます。端末内 AI(Apple 音声認識・Apple Intelligence・Whisper)を選んだ場合は送信されません。</p>
<h2>3. アカウントとポイント</h2>
<p>Apple でサインインすると、Apple が発行する利用者ごとの識別子と、ポイントの残高・増減の記録を開発者のサーバー(Cloudflare)に保存します。氏名やメールアドレスは受け取りません。削除は、プロジェクト一覧の左上の星 → アカウントとポイント → アカウントを削除 から、いつでもできます(ポイントと記録はその場で消えます)。ただし、はじめてのボーナスを二度付けないために、Apple の識別子から作った元に戻せない値(ハッシュ)と、削除した日の毎日ボーナス・広告の回数だけは残します。有料プランはアカウントを削除しても解約されません(解約は iPhone の 設定 → Apple アカウント → サブスクリプション から)。</p>
<p>有料プランを購入してサインインしている場合は、毎月のポイントを付けるために、Apple が発行する購入の番号・商品・期限を開発者のサーバーに保存します。支払いの情報(カード番号など)は Apple が扱い、開発者は受け取りません。</p>
<h2>4. 使い方の統計</h2>
<p>どの機能がどれだけ使われているか、操作のどこで迷っているか(キャンセルや元に戻した回数など)、動作の重さ・異常終了の回数(Apple の MetricKit のまとめ)、異常終了・固まりが起きたときの記録(アプリの中のどの処理だったかを示す情報と、理由の短い文)、書き出し後の任意の感想を、端末ごとのランダムな ID(アプリを削除すると変わります)と、機種・OS・言語・アプリのバージョンを付けて開発者のサーバーに送り、改善に役立てます。動画・文章・検索した言葉・氏名・アカウントは送りません。このデータは 90 日で削除します。オフにするには 設定 → プライバシーと広告 → 使い方の統計を送信(匿名) を切ってください。送った分の削除を依頼するときは、同じ画面に出る「端末 ID」を書いて<a href="/support#contact">問い合わせフォーム</a>から送ってください(ID が無いと、どの記録かを特定できません)。</p>
<h2>5. 広告</h2>
<p>アプリは Google AdMob の広告を表示します。AdMob は広告の配信・測定のために、端末の広告識別子(許可した場合)やおおよその位置などを利用することがあります。詳しくは <a href="https://policies.google.com/technologies/ads?hl=ja">Google のポリシー</a>をご覧ください。トラッキングは iPhone の設定でいつでも許可を取り消せます。広告を見てポイントを受け取るときは、受け取りを確かめるため、アカウントと直接は結びつかないランダムな ID を Google に渡します。</p>
<p>Instagram などの広告の効果を測るため、Meta の SDK を使い、アプリがインストールされたこと(初めて開いたときに 1 回)、アプリを開いたこと、前回の利用時間と前回からの間隔、初めての購入(金額・通貨)を Meta に送ります。あわせて、SDK が端末ごとに作るランダムな ID と、端末の情報(機種・OS のバージョン・言語・タイムゾーン・通信事業者・画面サイズなど)も送られます。これらは、トラッキングを許可しなくても送られることがあります。トラッキングを許可した場合は、端末の広告識別子も送られます。Meta はこれらの情報を、広告の効果測定や配信に使うことがあります。編集中の動画や文字は送りません。詳しくは <a href="https://www.facebook.com/privacy/policy/">Meta のプライバシーポリシー</a>をご覧ください。</p>
<h2>6. Google フォトからの取り込み</h2>
<p>「Google フォト」から追加する機能では、Google でログインし、Google フォト Picker API を使います。アプリが受け取るのは、あなたが Google フォトの選択画面で選んだ写真・動画(とそのファイル名・種類などの情報)だけです。ライブラリ全体やアルバム、ほかの写真・動画を見ることはありません。</p>
<p>選んだ写真・動画は Google から直接お使いの iPhone にダウンロードされ、編集のためだけに使われます。開発者のサーバーや第三者に送ることはなく、広告や AI の学習にも使いません(ただし、取り込んだ動画であなた自身が「クラウド AI」の文字起こしなどを選んだときは、その音声だけが 2. のとおり送られます)。Google のログインの情報(トークン)はお使いの iPhone の中(キーチェーン)にだけ保存され、開発者のサーバーには送られません。</p>
<p>アプリの「ログアウト」で接続をやめられます。Google 側の許可は、Google アカウント →「セキュリティ」→「サードパーティ製のアプリとサービスへのアクセス」(<a href="https://myaccount.google.com/connections">myaccount.google.com/connections</a>)から Video Mania を選んで、いつでも取り消せます。</p>
<p>Video Mania が Google API から受け取った情報の使用および他のアプリへの転送は、限定的な使用(Limited Use)の要件を含む <a href="https://developers.google.com/terms/api-services-user-data-policy">Google API サービスのユーザーデータに関するポリシー</a>に準拠します。</p>
<h2>7. 第三者への提供</h2>
<p>上記のほか、法令に基づく場合を除き、個人情報を第三者に提供しません。</p>
<h2>8. お問い合わせ</h2>
<p><a href="/support#contact">問い合わせフォーム</a>からご連絡ください。データの削除依頼も同じフォームで受け付けます。</p>
<hr>
<h1>Privacy Policy (English)</h1>
<p>Your videos, photos and projects are processed and stored on your iPhone. They leave it only when you choose Cloud AI. In that case, audio (for transcription) is sent to OpenAI in the United States or to Cloudflare (Workers AI), and text (for caption cleanup, translation, scripts, edit checks and speech) is sent to OpenAI. When you choose “Make with AI” in Auto Edit, small still pictures taken from your videos, the spoken words as text and your written request are sent to OpenAI. A reduced copy of the video with its sound is sent only if you pick the whole-video option in the detailed settings; it is deleted as soon as processing ends (within one hour even if the connection drops). Text for speech is also sent to Google when the voice is made by Google's AI; whichever voice you choose, the text is still sent to OpenAI to check for inappropriate content and readings. With points, requests pass through our server, which does not store them. OpenAI may keep what is sent for up to 30 days to check for abuse, and does not use it to train its models. Cloudflare does not keep the audio once it has been processed and does not use it to train AI models. If you use your own OpenAI key, your audio and text are sent only to OpenAI. If you sign in with Apple, we store an Apple-issued user identifier and your points history on our server (Cloudflare); we never receive your name or email. You can delete your account in the app at any time: tap the star at the top left of the project list &rarr; Account &amp; Points &rarr; Delete account (your points and records are removed immediately). So that the sign-up bonus is given only once, we keep a one-way hash made from your Apple identifier and the daily bonus and ad counts for the day you deleted it. Deleting your account does not cancel a paid plan; cancel it in Settings &rarr; Apple Account &rarr; Subscriptions. If you buy a paid plan while signed in, we also store the Apple-issued purchase number, product and expiry date on our server so we can add your monthly points; payment details such as card numbers are handled by Apple and we never receive them. The app shows Google AdMob ads, which may use your advertising identifier (if you allow tracking) and approximate location. When you watch an ad to earn points, we give Google a random ID that is not directly linked to your account so the reward can be confirmed. Anonymous usage statistics (which features are used and where people get stuck, such as cancels and undos), app performance and crash information from Apple's MetricKit, a short record of crashes and freezes (which part of the app it happened in and a short reason), and any optional feedback you give after an export are sent to our server to improve the app and deleted after 90 days. They come with your device model, OS version, language and app version and a random per-install ID that is not linked to your account. You can turn this off in Settings &rarr; Privacy &amp; Ads &rarr; Send usage statistics (anonymous). To request deletion, send the Device ID shown on that screen through the <a href="/support#contact">contact form</a> (without it we cannot tell which records are yours). Except as described in this policy or as required by law, we do not share personal data with third parties. To measure Instagram and other ad campaigns, we use the Meta SDK to send Meta a notice that the app was installed (once, the first time you open it), the fact that the app was opened, the length of your previous session and the time between sessions, and a first purchase (amount and currency). Along with these, the SDK sends a random ID it creates for your device and device information (model, OS version, language, time zone, carrier, screen size and similar); this may happen even if you do not allow tracking. If you allow tracking, your advertising identifier is also sent. Meta may use this information to measure and deliver ads. Your videos and text are not sent. For details, see <a href="https://www.facebook.com/privacy/policy/">Meta's Privacy Policy</a>.</p>
<h2>Google Photos</h2>
<p>When you add media from Google Photos, you sign in with Google and the app uses the Google Photos Picker API. The app only receives the photos and videos you select in the Google Photos picker (and their file name and type); it cannot see the rest of your library or your albums. The selected items are downloaded directly from Google to your iPhone and used only for editing there. They are never sent to our server or to any third party, and are not used for advertising or AI training (the only exception: if you yourself choose a Cloud AI feature such as cloud transcription for an imported video, only its audio is sent as described above). Your Google sign-in tokens are stored only on your iPhone (in the Keychain) and are never sent to our server. You can disconnect with "Log out" in the app, and revoke access at any time in your Google Account under Security &rarr; Third-party apps &amp; services (<a href="https://myaccount.google.com/connections">myaccount.google.com/connections</a>).</p>
<p>Video Mania's use and transfer to any other app of information received from Google APIs will adhere to <a href="https://developers.google.com/terms/api-services-user-data-policy#additional_requirements_for_specific_api_scopes">Google API Services User Data Policy</a>, including the Limited Use requirements.</p>
</body></html>`;

// 利用規約・特定商取引法に基づく表記(アプリのプランの画面からリンクする)。
// 個人の販売者は、氏名・住所・電話番号を「請求があれば遅滞なく開示」とできる(消費者庁のガイドライン)
const TERMS_HTML = `<!doctype html><html lang="ja"><head><meta charset="utf-8"><title>Video Mania 利用規約</title>${PAGE_STYLE}</head><body>
<h1>Video Mania 利用規約</h1>
<p>最終更新日: 2026年11月10日</p>
<h2>1. 有料プラン(自動更新サブスクリプション)</h2>
<p>Standard(月額 490 円・税込)と Pro(月額 1,490 円・税込)は、App Store の自動更新サブスクリプションです。お支払いは Apple ID に請求され、期間が終わる 24 時間前までに解約しない限り、同じ料金で 1 か月ごとに自動で更新されます。解約は iPhone の 設定 → Apple アカウント → サブスクリプション から、いつでもできます。解約しても、その期間の終わりまでは有料プランを使えます。値段は国・地域によって異なり、アプリの購入画面に表示される金額が優先されます。</p>
<p>書き出せる画質と長さは、Starter(無料)が 720p・5 分まで、Standard が 1080p・10 分まで、Pro が 4K・制限なしです。有料プランでは、このほかに広告の非表示(Standard は全画面広告なし、Pro はすべての広告なし)、有料の機能(背景を消す・LUT・言いよどみカット など。Pro はマルチカメラも)、毎月のポイント(Standard 1,500pt・Pro 5,000pt)が使えます。有料の機能のうち一部(言いよどみカット・編集チェック・終了画面・背景を消す・画質補正)は、Starter(無料)でも 1 回 50 ポイントで使えます(結果を使わなかったとき(見つからない・キャンセル・失敗)はポイントを戻します)。毎月のポイントは、サインインしたアカウントに付き、使い切れなかった分は翌月に繰り越しません。1 つの購入で毎月のポイントを受け取れるのは 1 つのアカウントだけです。</p>
<h2>2. ポイント</h2>
<p>ポイントはクラウド AI(文字起こし・字幕の整え・翻訳・台本・読み上げ)に使うためのもので、現金や他のサービスと交換できず、払い戻しもできません。アカウントを削除するとポイントは消えます。不正な方法で得たポイントは取り消すことがあります。</p>
<h2>3. 返金</h2>
<p>購入は Apple が処理するため、返金は Apple の規定に従います(<a href="https://reportaproblem.apple.com/">reportaproblem.apple.com</a> から申請できます)。返金された期間の毎月のポイントは、残っている分を取り消します。</p>
<h2>4. 禁止事項</h2>
<p>法令や公序良俗に反する動画・文章の作成、他人の権利(著作権・肖像権など)を侵害する利用、アプリやサーバーへの不正なアクセス・解析・負荷をかける行為を禁止します。</p>
<h2>5. 免責</h2>
<p>アプリは現状のまま提供します。AI の結果(文字起こし・翻訳・台本など)の正確さは保証しません。編集中のデータは iPhone の中に保存されるため、大切な動画は別に保管してください。</p>
<h2>6. 変更</h2>
<p>この規約は変更することがあります。大きな変更はアプリまたはこのページでお知らせします。</p>
<h2>7. 準拠法</h2>
<p>この規約は日本の法律に従います。</p>
<p>このほか、App Store の<a href="https://www.apple.com/legal/internet-services/itunes/dev/stdeula/">標準使用許諾契約(EULA)</a>が適用されます。</p>

<h1 id="tokushoho">特定商取引法に基づく表記</h1>
<table>
<tr><th>販売事業者・運営統括責任者</th><td>請求があった場合、遅滞なく開示します</td></tr>
<tr><th>所在地・電話番号</th><td>請求があった場合、遅滞なく開示します</td></tr>
<tr><th>お問い合わせ</th><td><a href="/support#contact">お問い合わせフォーム</a>(開示の請求もこちらから)</td></tr>
<tr><th>販売価格</th><td>Standard 月額 490 円、Pro 月額 1,490 円(いずれも税込。アプリの購入画面に表示される金額)</td></tr>
<tr><th>商品代金以外の必要料金</th><td>インターネット接続の通信料</td></tr>
<tr><th>支払方法・支払時期</th><td>App Store(Apple)の決済。購入時と、以後 1 か月ごとの自動更新時</td></tr>
<tr><th>提供時期</th><td>購入の手続きが終わり次第、すぐに使えます</td></tr>
<tr><th>解約</th><td>iPhone の 設定 → Apple アカウント → サブスクリプション から。次の更新日の 24 時間前までに解約すると、次の請求はされません</td></tr>
<tr><th>返品・返金</th><td>デジタルの性質上、購入後の返品はできません。返金は Apple の規定に従います</td></tr>
<tr><th>動作環境</th><td>iOS 18 以降の iPhone</td></tr>
</table>
<p><a href="/privacy">プライバシーポリシー</a> ・ <a href="/support">サポート</a></p>
<style>table{border-collapse:collapse;margin:8px 0 20px;font-size:14px}th,td{border:1px solid #8884;padding:6px 10px;text-align:left;vertical-align:top}th{background:#8882;white-space:nowrap}</style>
<hr>
<h1>Terms of Use (English)</h1>
<p>Standard and Pro are auto-renewable monthly subscriptions sold through the App Store. Payment is charged to your Apple ID and renews automatically each month at the same price unless you cancel at least 24 hours before the end of the current period. Manage or cancel in Settings &rarr; Apple Account &rarr; Subscriptions; you keep the plan until the period ends. Export limits are 720p / 5 minutes on Starter (free), 1080p / 10 minutes on Standard, and 4K / no limit on Pro. Paid plans also reduce ads (Standard removes full-screen ads; Pro removes all ads), unlock paid features (background removal, LUTs, filler-word cut and more; multicam on Pro), and add monthly points (Standard 1,500 / Pro 5,000). Some paid features can be used on Starter for 50 points per use (the points are returned if you don't use the result, for example when nothing is found or you cancel). Monthly points go to one signed-in account and do not carry over. Points have no cash value and are not refundable. Refunds are handled by Apple under its policies. The Apple <a href="https://www.apple.com/legal/internet-services/itunes/dev/stdeula/">Standard EULA</a> also applies. These terms are governed by the laws of Japan.</p>
</body></html>`;

const SUPPORT_HTML = `<!doctype html><html lang="ja"><head><meta charset="utf-8"><title>Video Mania サポート</title>${PAGE_STYLE}</head><body>
<h1>Video Mania サポート</h1>
<h2>よくある質問</h2>
<p><b>書き出しが途中で止まる</b><br>iPhone の空き容量を確認し、書き出し中はアプリを開いたままにするか、iOS 26 以降ではロック画面の表示を止めずにお待ちください。</p>
<p><b>キャプションが作れない</b><br>「設定」→「Video Mania」で「音声認識」を許可してください。BGM だけの動画ではキャプションは作られません。</p>
<p><b>ポイントについて</b><br>はじめてのサインインで 100 ポイント、毎日 10 ポイント、広告を見て 1 日 3 回まで 10 ポイントずつもらえます。有料プラン(Standard・Pro)では毎月ポイントが付きます(翌月に繰り越しません)。</p>
<p><b>有料プランの解約</b><br>iPhone の 設定 → Apple アカウント → サブスクリプション から解約できます。期間の終わりまでは有料プランを使えます。</p>
<p><b>アカウントの削除</b><br>プロジェクト一覧の左上の星 → アカウントとポイント → アカウントを削除。ポイントと記録はその場で消えます。有料プランは解約されないので、先に iPhone の 設定 → Apple アカウント → サブスクリプション から解約してください。</p>
<p><b>使い方の統計を止める</b><br>設定 → プライバシーと広告 → 使い方の統計を送信(匿名) を切ってください。送った分は 90 日で消えます。削除を急ぐときは、同じ画面に出る「端末 ID」を書いて、下のフォームから送ってください。</p>
<h2 id="contact">お問い合わせ / Contact</h2>
<p>質問・不具合・不適切な AI 生成や広告の報告・データの削除依頼は、このフォームから送ってください。<br>Questions, bug reports, reports of inappropriate AI output or ads, and data deletion requests: use this form.</p>
<form method="post" action="/v1/contact">
<p><label>種類 / Type<br><select name="kind" required>
<option value="question">質問 / Question</option>
<option value="bug">不具合 / Bug</option>
<option value="ai_report">不適切な AI 生成の報告 / Inappropriate AI output</option>
<option value="ad_report">不適切な広告の報告 / Inappropriate ad</option>
<option value="data_deletion">データの削除依頼 / Data deletion request</option>
</select></label></p>
<p><label>内容 / Message(2000 文字まで)<br><textarea name="message" rows="6" maxlength="2000" required></textarea></label></p>
<p><label>返信先メール / Email(任意 / optional)<br><input type="email" name="email" maxlength="200" autocomplete="email"></label></p>
<p><button type="submit">送信 / Send</button></p>
</form>
<p><a href="/privacy">プライバシーポリシー</a> ・ <a href="/terms">利用規約・特定商取引法に基づく表記</a></p>
</body></html>`;

/** AdMob のサーバー側検証のコールバック。署名(ECDSA P-256 / SHA-256)を Google の公開鍵で確かめてから付与 */
async function admobSSV(url, env) {
  const query = url.search.startsWith("?") ? url.search.slice(1) : url.search;
  const at = query.indexOf("&signature=");
  // AdMob の画面で URL を登録したときの確認(パラメータなし)には 200 を返す
  if (at < 0) return json({ ok: true });
  const message = query.slice(0, at);
  const params = url.searchParams;
  const signature = params.get("signature") || "";
  const keyID = params.get("key_id") || "";
  const verified = await verifyAdMobSignature(message, signature, keyID).catch(() => false);
  if (!verified) return error(403, "署名が正しくありません", "bad_signature");

  let userID = params.get("user_id") || "";
  const transactionID = params.get("transaction_id") || "";
  // 新しいアプリはリワード広告用の ID(rewardIDFor)を渡す。古いアプリ("apple:…")はそのまま
  if (userID && !userID.startsWith("apple:")) {
    await ensureExtraTables(env);
    const row = await env.DB.prepare("SELECT user_id FROM reward_ids WHERE reward_id = ?").bind(userID).first();
    userID = row ? row.user_id : "";
  }
  if (!userID || !transactionID) return json({ ok: true, granted: false });
  const granted = await grantAdReward(env, userID, "ssv:" + transactionID, "ssv");
  return json({ ok: true, granted });
}

async function verifyAdMobSignature(message, signatureB64url, keyID) {
  const response = await fetch("https://www.gstatic.com/admob/reward/verifier-keys.json", { cf: { cacheTtl: 3600 } });
  const body = await response.json();
  const entry = (body.keys || []).find((k) => String(k.keyId) === String(keyID));
  if (!entry) return false;
  const spki = b64urlDecode(entry.base64.replace(/\+/g, "-").replace(/\//g, "_").replace(/=+$/, ""));
  const key = await crypto.subtle.importKey("spki", spki, { name: "ECDSA", namedCurve: "P-256" }, false, ["verify"]);
  const raw = derToRawSignature(b64urlDecode(signatureB64url));
  if (!raw) return false;
  return crypto.subtle.verify({ name: "ECDSA", hash: "SHA-256" }, key, raw, new TextEncoder().encode(message));
}

/** DER(SEQUENCE { INTEGER r, INTEGER s })→ WebCrypto の r||s(各 32 バイト) */
function derToRawSignature(der) {
  if (der.length < 8 || der[0] !== 0x30) return null;
  let i = 2;
  if (der[1] & 0x80) i = 2 + (der[1] & 0x7f);
  const readInt = () => {
    if (der[i] !== 0x02) return null;
    const len = der[i + 1];
    let bytes = der.slice(i + 2, i + 2 + len);
    i += 2 + len;
    while (bytes.length > 32 && bytes[0] === 0) bytes = bytes.slice(1);
    if (bytes.length > 32) return null;
    const out = new Uint8Array(32);
    out.set(bytes, 32 - bytes.length);
    return out;
  };
  const r = readInt();
  const s = readInt();
  if (!r || !s) return null;
  const raw = new Uint8Array(64);
  raw.set(r, 0);
  raw.set(s, 32);
  return raw;
}

async function daily(user, env) {
  const today = todayJST();
  const result = await env.DB.prepare(
    "UPDATE users SET points = points + ?, last_daily = ? WHERE id = ? AND (last_daily IS NULL OR last_daily <> ?)"
  )
    .bind(POINTS.daily, today, user.id, today)
    .run();
  if (!result.meta || result.meta.changes === 0) {
    return error(409, "今日のボーナスは受け取り済みです。また明日どうぞ。", "already_claimed");
  }
  await addLedger(env, user.id, POINTS.daily, "daily");
  const row = await env.DB.prepare("SELECT points FROM users WHERE id = ?").bind(user.id).first();
  return json({ points: row.points, added: POINTS.daily });
}

/** 有料プランの機能を 1 回だけポイントで使う(無料プラン向け)。使える機能と値段はサーバーで決める。
 *  本文の trialID(アプリが作る UUID)があれば、それを試用の ID にする。応答が届かずに同じ ID で送り直されたら、もう引かない。
 *  返す trialID で、結果が出なかった・キャンセルした・失敗したときに FEATURE_TRIAL_REFUND_MS 以内なら 1 回だけ返せる
 *  (機能は端末の中で動くので、返すかどうかはアプリの申告による。AI の費用はかからない) */
async function featureTrial(request, user, env) {
  const body = await request.json().catch(() => ({}));
  const feature = String((body && body.feature) || "");
  if (!FEATURE_TRIALS.has(feature)) return error(400, "この機能はポイントで使えません。", "unknown_feature");
  const cost = POINTS.featureTrial;
  await ensureExtraTables(env);
  const asked = String((body && body.trialID) || "").toLowerCase();
  const fromApp = /^[0-9a-f]{8}(-[0-9a-f]{4}){3}-[0-9a-f]{12}$/.test(asked);
  const trialID = fromApp ? asked : crypto.randomUUID();
  if (fromApp) {
    const repeated = await repeatedTrial(env, user.id, feature, trialID);
    if (repeated) return repeated;
  }
  let taken;
  try {
    taken = await reserve(env, user.id, cost, "feature:" + feature, { id: trialID, feature });
  } catch (e) {
    // 同じ ID の要求が同時に届いた(もう片方が引いた)ときは、その結果を返す。この要求の分は引かれていない
    const repeated = fromApp ? await repeatedTrial(env, user.id, feature, trialID) : null;
    if (repeated) return repeated;
    throw e;
  }
  if (!taken) return insufficient(cost, await balance(env, user.id));
  return json({ points: await balance(env, user.id), spent: cost, trialID });
}

/** もう引いてある試用(trialID)の応答。まだ無ければ null */
async function repeatedTrial(env, userID, feature, trialID) {
  const row = await env.DB.prepare("SELECT user_id, feature, amount, state FROM feature_trials WHERE id = ?").bind(trialID).first();
  if (!row) return null;
  if (row.user_id !== userID || row.feature !== feature || row.state !== "reserved") {
    return error(409, "この回はもう終わっています。もう一度お試しください。", "trial_closed");
  }
  return json({ points: await balance(env, userID), spent: row.amount, trialID });
}

/** 試用のポイントを返す(本文 { trialID })。同じ試用は 1 回だけ。プランの分から引いた分はプランの分に戻す */
async function featureTrialRefund(request, user, env) {
  const body = await request.json().catch(() => ({}));
  const trialID = String((body && body.trialID) || "");
  if (!trialID) return error(400, "形式が正しくありません", "bad_request");
  await ensureExtraTables(env);
  const row = await env.DB.prepare("SELECT amount, from_plan, state, created_at FROM feature_trials WHERE id = ? AND user_id = ?")
    .bind(trialID, user.id).first();
  if (!row) return error(404, "見つかりません", "not_found");
  if (row.state !== "reserved") return json({ points: await balance(env, user.id), refunded: 0 });
  const created = Date.parse(row.created_at);
  if (!Number.isFinite(created) || Date.now() - created > FEATURE_TRIAL_REFUND_MS) {
    return error(409, "ポイントを戻せる時間を過ぎました", "refund_expired");
  }
  // 残高・台帳・「返した」の記録を 1 つのまとまりで行う(前は記録のあとで失敗すると、送り直しても返らなかった)
  const open = "EXISTS (SELECT 1 FROM feature_trials WHERE id = ? AND state = 'reserved')";
  const toPlan = Math.max(0, Math.min(row.amount, Number(row.from_plan) || 0));
  const results = await env.DB.batch([
    env.DB.prepare(`INSERT INTO ledger (user_id, delta, reason, created_at) SELECT id, ?, ?, ? FROM users WHERE id = ? AND ${open}`)
      .bind(row.amount, "feature:refund", nowISO(), user.id, trialID),
    env.DB.prepare(`UPDATE users SET points = points + ?, sub_points = sub_points + ? WHERE id = ? AND ${open}`)
      .bind(row.amount, toPlan, user.id, trialID),
    env.DB.prepare("UPDATE feature_trials SET state = 'refunded' WHERE id = ? AND state = 'reserved'").bind(trialID),
  ]);
  const marked = results[results.length - 1];
  if (!marked.meta || marked.meta.changes === 0) return json({ points: await balance(env, user.id), refunded: 0 });
  return json({ points: await balance(env, user.id), refunded: row.amount });
}

async function addLedger(env, userID, delta, reason) {
  await env.DB.prepare("INSERT INTO ledger (user_id, delta, reason, created_at) VALUES (?, ?, ?, ?)")
    .bind(userID, delta, reason, nowISO())
    .run();
}

/** 足りていれば amount を引いて { fromPlan }(そのうちプランの分から引いた量)、足りなければ false
 *  (同時に使われても残高がマイナスにならない)。プランで付けたポイント(sub_points。月が替わると消える)から先に使う。
 *  期限が切れたプランの残りは、引く前に消す(src/subscriptions.js の expirePlanPoints)。
 *  残高と台帳(trial があれば試用の記録 { id, feature } も)は 1 つのまとまりで書く(片方だけ残らないように) */
async function reserve(env, userID, amount, reason, trial = null) {
  await ensureSubscriptionTables(env);
  await expirePlanPoints(env, userID);
  for (let attempt = 0; attempt < 5; attempt++) {
    const row = await env.DB.prepare("SELECT points, sub_points FROM users WHERE id = ?").bind(userID).first();
    if (!row || row.points < amount) return false;
    const sub = Math.max(0, row.sub_points || 0);
    // プランの分がほかの送信で変わっていたら読み直す(最後の 1 回は変わっていても引く)
    const last = attempt === 4;
    const condition = "id = ? AND points >= ?" + (last ? "" : " AND sub_points = ?");
    const values = last ? [userID, amount] : [userID, amount, row.sub_points || 0];
    const statements = [
      env.DB.prepare(`INSERT INTO ledger (user_id, delta, reason, created_at) SELECT id, ?, ?, ? FROM users WHERE ${condition}`)
        .bind(-amount, reason, nowISO(), ...values),
    ];
    if (trial) {
      statements.push(env.DB.prepare(
        `INSERT INTO feature_trials (id, user_id, feature, amount, from_plan, state, created_at) SELECT ?, id, ?, ?, MIN(MAX(sub_points, 0), ?), 'reserved', ? FROM users WHERE ${condition}`
      ).bind(trial.id, trial.feature, amount, amount, nowISO(), ...values));
    }
    // 残高は最後(上の文は、引く前の残高を条件にしている)
    statements.push(env.DB.prepare(`UPDATE users SET points = points - ?, sub_points = MAX(sub_points - ?, 0) WHERE ${condition}`)
      .bind(amount, amount, ...values));
    const results = await env.DB.batch(statements);
    const result = results[results.length - 1];
    if (result.meta && result.meta.changes > 0) return { fromPlan: Math.min(sub, amount) };
  }
  return false;
}

/** amount を戻す。planPart はそのうちプランの分(sub_points)に戻す量(引いたときにプランの分から引いた分)。
 *  プランの分を消えないポイントに変えないため */
async function refund(env, userID, amount, reason, planPart = 0) {
  if (amount <= 0) return;
  const toPlan = Math.max(0, Math.min(amount, Number(planPart) || 0));
  await env.DB.batch([
    env.DB.prepare("UPDATE users SET points = points + ?, sub_points = sub_points + ? WHERE id = ?").bind(amount, toPlan, userID),
    env.DB.prepare("INSERT INTO ledger (user_id, delta, reason, created_at) VALUES (?, ?, ?, ?)").bind(userID, amount, reason, nowISO()),
  ]);
}

/** reserved 引いたうち back だけ戻すとき、プランの分に戻す量(無料の分から先に戻す) */
function planShare(taken, reserved, back) {
  const fromPlan = taken && Number.isFinite(taken.fromPlan) ? taken.fromPlan : 0;
  return Math.max(0, Math.min(fromPlan, back - (reserved - fromPlan)));
}

/** 追加で引く(残高が足りない分は 0 で止める) */
async function chargeExtra(env, userID, amount, reason) {
  if (amount <= 0) return;
  await ensureSubscriptionTables(env);
  await env.DB.prepare("UPDATE users SET points = MAX(points - ?, 0), sub_points = MAX(sub_points - ?, 0) WHERE id = ?")
    .bind(amount, amount, userID)
    .run();
  await addLedger(env, userID, -amount, reason);
}

// ---------------------------------------------------------------------
// 送り直しの印(x-vm-request-id)
// アプリは、応答が届かなかった文字起こしのピース・字幕の仕上げのバッチを、同じ印・同じ本文で送り直す。
// 1 回目でポイントを確保してあれば、送り直しでは確保しない(届かなかった応答の分を二重に引かないように)。
// - 見分けるのは「利用者・印・本文の SHA-256」の 3 つ(charged_requests)。本文が違えば別の要求として確保する
// - 確保しないのは、確保してから REQUEST_REPEAT_MS のうち、1 つの印につき REQUEST_REPEAT_LIMIT 回まで(何度も送り直して使えないように)
// - 確保したポイントをすべて戻すとき(AI の失敗など)は印を消す。次の送り直しでは、もう一度確保する
// - 印の無い要求(古いアプリ)と、記録を使えないときは、今までどおり毎回確保する
// ---------------------------------------------------------------------

let chargedRequestsEnsured = false;

/**
 * 送り直しの印を読む。印が無い・形が違う・記録を使えないときは null(今までどおり確保する)。
 * 返すのは { userID, id, hash, free }。free が true なら、同じ印・同じ本文でもうポイントを確保してあるので、今回は確保しない
 * (ここで送り直しを 1 回と数える)。body は要求の本文(ArrayBuffer か文字列)
 */
async function chargedRepeat(request, userID, body, env) {
  const id = (request.headers.get("x-vm-request-id") || "").trim();
  if (!/^[A-Za-z0-9-]{16,64}$/.test(id)) return null;
  try {
    // 既存の DB に表を足す(schema.sql にもある。isolate ごとに 1 回)
    if (!chargedRequestsEnsured) {
      await env.DB.prepare(
        "CREATE TABLE IF NOT EXISTS charged_requests (user_id TEXT NOT NULL, request_id TEXT NOT NULL, body_hash TEXT NOT NULL, repeats INTEGER NOT NULL DEFAULT 0, created_at INTEGER NOT NULL, PRIMARY KEY (user_id, request_id, body_hash))"
      ).run();
      chargedRequestsEnsured = true;
    }
    const digest = await crypto.subtle.digest("SHA-256", typeof body === "string" ? new TextEncoder().encode(body) : body);
    const hash = Array.from(new Uint8Array(digest)).map((b) => b.toString(16).padStart(2, "0")).join("");
    const used = await env.DB.prepare(
      "UPDATE charged_requests SET repeats = repeats + 1 WHERE user_id = ? AND request_id = ? AND body_hash = ? AND repeats < ? AND created_at > ?"
    ).bind(userID, id, hash, REQUEST_REPEAT_LIMIT, Date.now() - REQUEST_REPEAT_MS).run();
    return { userID, id, hash, free: Boolean(used.meta && used.meta.changes > 0) };
  } catch (_) {
    return null;
  }
}

/** ポイントを確保した要求の印を覚える(repeat が null なら何もしない)。REQUEST_REPEAT_MS より前の同じ印は数え直す。
 *  それより新しい印はそのまま残す(上限まで送り直した印の回数を、0 に戻さない) */
async function noteCharged(env, repeat) {
  if (!repeat) return;
  try {
    const now = Date.now();
    await env.DB.prepare(
      `INSERT INTO charged_requests (user_id, request_id, body_hash, repeats, created_at) VALUES (?, ?, ?, 0, ?)
       ON CONFLICT(user_id, request_id, body_hash) DO UPDATE SET repeats = 0, created_at = excluded.created_at
       WHERE charged_requests.created_at <= ?`
    ).bind(repeat.userID, repeat.id, repeat.hash, now, now - REQUEST_REPEAT_MS).run();
  } catch (_) {}
}

/** 確保したポイントをすべて戻す前に呼ぶ: 印を消す(戻したあとの送り直しでは、もう一度確保する)。消せなくても、戻すのは続ける */
async function forgetCharged(env, repeat) {
  if (!repeat) return;
  try {
    await env.DB.prepare("DELETE FROM charged_requests WHERE user_id = ? AND request_id = ? AND body_hash = ?")
      .bind(repeat.userID, repeat.id, repeat.hash).run();
  } catch (_) {}
}

let speechCarryColumnEnsured = false;

/** 既存の DB に speech_carry(まだポイントにしていない読み上げの文字数)の列を足す(あれば失敗するので無視。isolate ごとに 1 回) */
async function ensureSpeechCarryColumn(env) {
  if (speechCarryColumnEnsured) return;
  speechCarryColumnEnsured = true;
  try {
    await env.DB.prepare("ALTER TABLE users ADD COLUMN speech_carry INTEGER NOT NULL DEFAULT 0").run();
  } catch (_) {}
}

/**
 * 読み上げのポイントを確保する。前回までの端数(speechCharsPerPoint 未満の文字数)に足して、
 * まとまった分だけ引く(吹き替えのように短い文を何回も読んでも、合計の文字数どおりになる)。
 * 成功したら commitSpeechCarry で新しい端数を保存する(失敗したときは cost を返して端数は前のまま)
 */
async function reserveSpeech(env, userID, chars, reason) {
  await ensureSpeechCarryColumn(env);
  const per = POINTS.speechCharsPerPoint;
  const row = await env.DB.prepare("SELECT speech_carry FROM users WHERE id = ?").bind(userID).first();
  const before = row && Number.isFinite(row.speech_carry) ? Math.min(Math.max(row.speech_carry, 0), per - 1) : 0;
  const total = before + Math.max(0, chars);
  const cost = Math.floor(total / per);
  const carry = total % per;
  if (cost <= 0) return { ok: true, cost, carry, fromPlan: 0 };
  const taken = await reserve(env, userID, cost, reason);
  if (!taken) return { ok: false, cost, carry: before, fromPlan: 0 };
  return { ok: true, cost, carry, fromPlan: taken.fromPlan };
}

let transcribeCarryColumnEnsured = false;

/** 既存の DB に transcribe_carry(まだポイントにしていない文字起こしの秒数)の列を足す(あれば失敗するので無視。isolate ごとに 1 回) */
async function ensureTranscribeCarryColumn(env) {
  if (transcribeCarryColumnEnsured) return;
  transcribeCarryColumnEnsured = true;
  try {
    await env.DB.prepare("ALTER TABLE users ADD COLUMN transcribe_carry INTEGER NOT NULL DEFAULT 0").run();
  } catch (_) {}
}

/**
 * 文字起こしの秒数を、前回までの端数(transcribe_carry)に足し、TRANSCRIBE_SECONDS_PER_POINT 秒ごとに 1pt にして返す。
 * 余りの秒は次に持ち越す。1 回の文字起こしが何ピースに分かれても、合計の長さどおりのポイントになる。
 * 同時に送られたピースが同じ端数を使わないよう、読んだ値のままのときだけ引く(合わなければ読み直す)
 */
async function settleTranscribeSeconds(env, userID, seconds) {
  await ensureTranscribeCarryColumn(env);
  const per = TRANSCRIBE_SECONDS_PER_POINT;
  await env.DB.prepare("UPDATE users SET transcribe_carry = transcribe_carry + ? WHERE id = ?").bind(Math.max(0, Math.round(seconds)), userID).run();
  for (let attempt = 0; attempt < 6; attempt++) {
    const row = await env.DB.prepare("SELECT transcribe_carry FROM users WHERE id = ?").bind(userID).first();
    const carry = row && Number.isFinite(row.transcribe_carry) ? row.transcribe_carry : 0;
    const units = Math.floor(carry / per);
    if (units <= 0) return 0;
    const result = await env.DB.prepare("UPDATE users SET transcribe_carry = transcribe_carry - ? WHERE id = ? AND transcribe_carry = ?")
      .bind(units * per, userID, carry).run();
    if (result.meta && result.meta.changes > 0) return units;
  }
  // 引けなかった秒は端数に残り、次の文字起こしで数える
  return 0;
}

/** m4a / mp4 の moov → mvhd に書かれた長さ(秒)。読めなければ null */
function mp4DurationSeconds(bytes) {
  try {
    const view = new DataView(bytes.buffer, bytes.byteOffset, bytes.byteLength);
    const find = (start, end, type) => {
      let offset = start;
      while (offset + 8 <= end) {
        let size = view.getUint32(offset);
        const name = String.fromCharCode(bytes[offset + 4], bytes[offset + 5], bytes[offset + 6], bytes[offset + 7]);
        let header = 8;
        if (size === 1) {
          if (offset + 16 > end) return null;
          size = view.getUint32(offset + 8) * 4294967296 + view.getUint32(offset + 12);
          header = 16;
        } else if (size === 0) {
          size = end - offset;
        }
        if (size < header || offset + size > end) return null;
        if (name === type) return { start: offset + header, end: offset + size };
        offset += size;
      }
      return null;
    };
    const moov = find(0, bytes.byteLength, "moov");
    if (!moov) return null;
    const mvhd = find(moov.start, moov.end, "mvhd");
    if (!mvhd) return null;
    let timescale;
    let duration;
    if (bytes[mvhd.start] === 1) {
      if (mvhd.start + 32 > mvhd.end) return null;
      timescale = view.getUint32(mvhd.start + 20);
      duration = view.getUint32(mvhd.start + 24) * 4294967296 + view.getUint32(mvhd.start + 28);
    } else {
      if (mvhd.start + 20 > mvhd.end) return null;
      timescale = view.getUint32(mvhd.start + 12);
      duration = view.getUint32(mvhd.start + 16);
    }
    if (!timescale) return null;
    const seconds = duration / timescale;
    return seconds > 0 && seconds < 86400 ? seconds : null;
  } catch (_) {
    return null;
  }
}

/** OpenAI に渡す文字起こしの本文を作り直す(許可した項目だけ。response_format はモデルに合わせてサーバーで決める) */
function buildTranscribeForm(form, model, file) {
  const out = new FormData();
  out.append("model", model);
  const language = String(form.get("language") || "").trim();
  if (model === "gpt-transcribe") {
    // 後継の gpt-transcribe(MODEL_SUCCESSORS): 公式の例と同じく model・file だけを基本にする。
    // - language の代わりに languages[] を使う(両方は送れない)。形の合わない言語コードは要求ごと断られるので、ISO 639-1 の 2 文字だけを渡す
    // - prompt は「録音の内容の説明」に変わった(アプリが送るのは文体の例)ので渡さない
    // - response_format は既定の json(本文と languages)。chunking_strategy は公式の例に無いので送らない
    if (/^[a-z]{2}(-[A-Za-z]{2,4})?$/.test(language)) out.append("languages[]", language.slice(0, 2));
    out.append("file", file, (file && file.name) || "audio.m4a");
    return out;
  }
  if (/^[a-z]{2,3}(-[A-Za-z]{2,4})?$/.test(language)) out.append("language", language);
  const prompt = form.get("prompt");
  if (typeof prompt === "string" && prompt.trim() && !model.includes("diarize")) {
    out.append("prompt", prompt.slice(0, MAX_TRANSCRIBE_PROMPT_CHARS));
  }
  if (model.startsWith("whisper")) {
    // 長さ(duration)が返る形に決める(ポイントの精算に使う)
    out.append("response_format", "verbose_json");
    const granularities = new Set(form.getAll("timestamp_granularities[]").map((v) => String(v)));
    for (const g of ["word", "segment"]) if (granularities.has(g)) out.append("timestamp_granularities[]", g);
    const temperature = Number(form.get("temperature"));
    if (Number.isFinite(temperature) && temperature >= 0 && temperature <= 1) out.append("temperature", String(temperature));
  } else if (model.includes("diarize")) {
    out.append("response_format", "diarized_json");
    out.append("chunking_strategy", "auto");
  } else {
    out.append("response_format", "json");
    out.append("chunking_strategy", "auto");
  }
  out.append("file", file, (file && file.name) || "audio.m4a");
  return out;
}

async function commitSpeechCarry(env, userID, carry) {
  await env.DB.prepare("UPDATE users SET speech_carry = ? WHERE id = ?").bind(carry, userID).run();
}

async function balance(env, userID) {
  const row = await env.DB.prepare("SELECT points FROM users WHERE id = ?").bind(userID).first();
  return row ? row.points : 0;
}

/** サーバーの OpenAI キーが使えないとき(利用者のログインの問題ではないので 401 にしない) */
function upstreamAuthError() {
  return error(502, "AI のサービスの設定に問題があります(サーバー側)。ポイントは戻しました。時間をおいてお試しください。", "upstream_auth");
}

function insufficient(need, have) {
  return error(
    402,
    `ポイントが足りません(必要: ${need} ポイント、残り: ${have} ポイント)。毎日ボーナスを受け取るか、自分の OpenAI キーを使ってください。`,
    "insufficient_points"
  );
}

// ---------------------------------------------------------------------
// AI 中継
// ---------------------------------------------------------------------

/** 不適切な内容か(OpenAI の moderation)。判定できないとき(鍵なし・失敗・8 秒超)は false にして止めない。
 *  長い文は MODERATION_MAX_CHARS ごとに区切って、すべてを 1 回で確かめる */
async function isContentFlagged(text, env) {
  const whole = String(text || "").trim();
  if (!whole || !env.OPENAI_API_KEY) return false;
  const input = [];
  for (let i = 0; i < whole.length; i += MODERATION_MAX_CHARS) input.push(whole.slice(i, i + MODERATION_MAX_CHARS));
  const controller = new AbortController();
  const timer = setTimeout(() => controller.abort(), 8000);
  try {
    const upstream = await fetch(OPENAI + "/v1/moderations", {
      method: "POST",
      signal: controller.signal,
      headers: { authorization: "Bearer " + env.OPENAI_API_KEY, "content-type": "application/json" },
      body: JSON.stringify({ model: MODERATION_MODEL, input }),
    });
    if (!upstream.ok) return false;
    const data = await upstream.json();
    return Boolean(data && Array.isArray(data.results) && data.results.some((r) => r && r.flagged === true));
  } catch (_) {
    return false;
  } finally {
    clearTimeout(timer);
  }
}

function contentBlocked() {
  return error(400, "この内容は生成できません", "content_blocked");
}

/** チャットの messages を作り直す(role は system / user / assistant、content は文字列だけ。{type:"text"} の配列は文字列にする)。
 *  形が違う・多すぎる・長すぎるときは null */
function sanitizeChatMessages(messages) {
  if (!Array.isArray(messages) || messages.length === 0 || messages.length > MAX_CHAT_MESSAGES) return null;
  const out = [];
  let total = 0;
  for (const m of messages) {
    if (!m || !CHAT_ROLES.includes(m.role)) return null;
    let content;
    if (typeof m.content === "string") {
      content = m.content;
    } else if (Array.isArray(m.content)) {
      const parts = [];
      for (const p of m.content) {
        // 画像などの文字以外は受け付けない
        if (!p || p.type !== "text" || typeof p.text !== "string") return null;
        parts.push(p.text);
      }
      content = parts.join("\n");
    } else {
      return null;
    }
    total += content.length;
    if (total > MAX_CHAT_CHARS) return null;
    out.push({ role: m.role, content });
  }
  return out;
}

/** このモデルで OpenAI に試す順番(MODEL_SUCCESSORS)。後継があれば [後継, 元]。元のモデルが終了した後は [後継] だけ。
 *  後継が無いモデルと、読み替えを止めているとき(OPENAI_SUCCESSORS = "0"。元のモデルがある間だけ効く)は [元] */
function modelAttempts(model, env, request) {
  if (!Object.hasOwn(MODEL_SUCCESSORS, model)) return [model];
  const entry = MODEL_SUCCESSORS[model];
  const originalAlive = Date.now() < Date.parse(entry.retiresOn + "T00:00:00Z");
  if (!originalAlive) return [entry.successor];
  return successorsEnabled(env, request) ? [entry.successor, model] : [model];
}

/** 元のモデルがまだある間に、後継のモデルを先に試すか(wrangler.toml の OPENAI_SUCCESSORS)。
 *  "0": 試さない / "test": TestFlight 版のアプリからの要求(x-vm-test-build: 1)だけ試す(App Store 版の利用者は元のモデルのまま) /
 *  それ以外("1"・未設定): 全員で試す。request が無い呼び出し(読み上げの読みの確認)は、"test" では元のモデルを使う */
function successorsEnabled(env, request) {
  if (env.OPENAI_SUCCESSORS === "0") return false;
  if (env.OPENAI_SUCCESSORS === "test") return !!request && request.headers.get("x-vm-test-build") === "1";
  return true;
}

/** 設定の値(wrangler.toml の GOOGLE_FOR_OPENAI_VOICES・CLOUDFLARE_TRANSCRIBE)で、この要求に新しい送り先を使うか。
 *  "1": 全員 / "test": TestFlight 版のアプリからの要求(x-vm-test-build: 1)だけ / それ以外(未設定も): 使わない */
function modeAllows(mode, request) {
  if (mode === "1") return true;
  if (mode === "test") return !!request && request.headers.get("x-vm-test-build") === "1";
  return false;
}

/** 終了日(YYYY-MM-DD。UTC の 0 時)を過ぎたか */
function retired(day) {
  return Date.now() >= Date.parse(day + "T00:00:00Z");
}

/** OpenAI が「このモデルはもう無い」と答えたか(終了日より前に止まったときの保険) */
function modelGone(status, text) {
  return status === 404 || status === 410 || String(text || "").includes("model_not_found");
}

let backendLogEnsured = false;

/**
 * AI の送り先の記録(/stats の「AI の送り先」)。日ごと・種類ごとの回数と、最後の失敗の理由だけを残す
 * (利用者の ID も、音声・文章の中身も入れない)。記録に失敗しても要求は止めない
 */
async function noteBackend(env, name, detail = null) {
  try {
    if (!backendLogEnsured) {
      await env.DB.prepare(
        "CREATE TABLE IF NOT EXISTS ai_backend_log (day TEXT NOT NULL, name TEXT NOT NULL, n INTEGER NOT NULL DEFAULT 0, detail TEXT, PRIMARY KEY (day, name))"
      ).run();
      backendLogEnsured = true;
    }
    await env.DB.prepare(
      "INSERT INTO ai_backend_log (day, name, n, detail) VALUES (?, ?, 1, ?) ON CONFLICT(day, name) DO UPDATE SET n = n + 1, detail = COALESCE(excluded.detail, detail)"
    ).bind(todayJST(), name, detail ? String(detail).slice(0, 200) : null).run();
  } catch (_) {}
}

/** OpenAI の声の名前で来た要求を Google の声で読むか(OPENAI_VOICE_TO_GOOGLE)。Google のキーが無ければ読み替えられない */
function openAIVoicesViaGoogle(env, request) {
  if (!env.GOOGLE_TTS_API_KEY) return false;
  return retired(SPEECH_RETIRES_ON) || modeAllows(env.GOOGLE_FOR_OPENAI_VOICES, request);
}

/**
 * 文章の言語 → Google の声の言語(BCP-47。どれも Chirp 3 HD の声がある)。かな・ハングルなど文字の種類で分かればそれ。
 * ラテン文字の文章は、アプリが送った言語(language)があればそれ、無ければ LATIN_HINTS のはっきりした手がかりで決め、
 * 決め手が無いときは端末の言語(Accept-Language の先頭。ラテン文字の言語でなければ英語)
 */
function speechLocale(text, request, language) {
  // 文字の種類ではっきり分かる言語が先
  if (/[぀-ヿ]/.test(text)) return "ja-JP"; // かな
  if (/[가-힯]/.test(text)) return "ko-KR"; // ハングル
  // アプリが送った言語(吹き替えの言語。新しいアプリだけ)。無ければ端末の言語(Accept-Language の先頭)
  const primary = (value) => (String(value || "").trim().toLowerCase().match(/^[a-z]{2,3}/) || [""])[0];
  const asked = Object.hasOwn(LANGUAGE_LOCALES, primary(language)) ? primary(language) : "";
  const device = primary(request && request.headers.get("accept-language"));
  const known = asked || device;
  if (/[一-鿿]/.test(text)) return known === "zh" ? "cmn-CN" : "ja-JP"; // 漢字だけ
  if (/[Ѐ-ӿ]/.test(text)) return known === "uk" ? "uk-UA" : "ru-RU"; // キリル文字
  if (/[฀-๿]/.test(text)) return "th-TH";
  if (/[؀-ۿ]/.test(text)) return "ar-XA";
  if (/[ऀ-ॿ]/.test(text)) return "hi-IN";
  // ここからはラテン文字か、文字の無い文章(数字・記号だけ)。アプリが言語を送っていれば、その言語の声で読む
  if (asked) return LANGUAGE_LOCALES[asked];
  const words = text.toLowerCase().match(/[a-zÀ-ɏ]+/g) || [];
  if (words.length === 0) return LANGUAGE_LOCALES[device] || "en-US";
  // 決め手が無いときに使う言語: 端末の言語がラテン文字の言語ならそれ、そうでなければ英語
  const fallback = LATIN_LANGUAGES.has(device) ? LANGUAGE_LOCALES[device] : "en-US";
  const scores = {};
  for (const [locale, hint] of Object.entries(LATIN_HINTS)) {
    let score = hint.marks && hint.marks.test(text.toLowerCase()) ? 3 : 0;
    for (const word of words) if (hint.words.has(word)) score += 1;
    scores[locale] = score;
  }
  const fallbackScore = scores[fallback] || 0;
  let best = fallback;
  let bestScore = fallbackScore;
  for (const [locale, score] of Object.entries(scores)) {
    if (score > bestScore) {
      best = locale;
      bestScore = score;
    }
  }
  // ほかの言語にするのは、手がかりが 2 つ以上あり、差も 2 つ以上あるときだけ
  // (「No problem」の no、「Do or die」の do や die のような 1 語で、別の言語の声にしない)
  return best !== fallback && bestScore >= 2 && bestScore - fallbackScore >= 2 ? best : fallback;
}

/** OpenAI の声の名前(SPEECH_VOICES)→ 文章の言語の Google の声の名前(例: ja-JP-Chirp3-HD-Gacrux) */
function googleVoiceForOpenAI(voice, text, request, language) {
  const name = Object.hasOwn(OPENAI_VOICE_TO_GOOGLE, voice) ? OPENAI_VOICE_TO_GOOGLE[voice] : OPENAI_VOICE_TO_GOOGLE.alloy;
  return speechLocale(text, request, language) + "-Chirp3-HD-" + name;
}

/** Cloudflare の文字起こし(Workers AI)が使えるか(binding があり、音声が大きすぎない) */
function cloudflareTranscribeReady(env, audioBytes) {
  return !!env.AI && typeof env.AI.run === "function" && audioBytes <= CF_TRANSCRIBE_MAX_BYTES;
}

/**
 * 文字起こしで試す順番。CF_TRANSCRIBE_MODEL は Cloudflare(Workers AI)、ほかは OpenAI のモデルの名前。
 * 時刻つきのモデル(TIMED_TRANSCRIBE_MODELS)は、終了日の後は Cloudflare だけ。その前は CLOUDFLARE_TRANSCRIBE が許す
 * whisper-1 の要求だけ [Cloudflare, whisper-1]。本文だけのモデルは OpenAI の後継に読み替える(modelAttempts)
 */
function transcribeAttempts(model, env, request, audioBytes) {
  if (!TIMED_TRANSCRIBE_MODELS.includes(model)) return modelAttempts(model, env, request);
  if (!cloudflareTranscribeReady(env, audioBytes)) return [model];
  if (retired(TIMED_TRANSCRIBE_RETIRES_ON)) return [CF_TRANSCRIBE_MODEL];
  if (model === "whisper-1" && modeAllows(env.CLOUDFLARE_TRANSCRIBE, request)) return [CF_TRANSCRIBE_MODEL, model];
  return [model];
}

function bytesToBase64(bytes) {
  let binary = "";
  for (let i = 0; i < bytes.length; i += 0x8000) binary += String.fromCharCode.apply(null, bytes.subarray(i, i + 0x8000));
  return btoa(binary);
}

// アプリ(CloudTranscriber.attachPunctuation)が単語の前に付け直す「開きかっこ」。アプリの openingMarks と同じ
const WORD_OPENING_MARKS = /^[「『（(“‘【〔\[〈《｢]+/u;

/**
 * Cloudflare(faster-whisper)の単語を、whisper-1 と同じ「句読点なし」の形に直す。
 * アプリはセグメントの本文から句読点を単語に付け直す(attachPunctuation)ので、句読点つきのままだと
 * 「well-」「-known」や「50%」「%」のように二重になる。
 * - 後ろの句読点・記号は取る(アプリが付け直す)。前の開きかっこも取る(アプリが次の語の前に付け直す)
 * - 前の語に空白なしで続く語(attached)は、前の記号も取る(その記号はアプリが前の語の後ろに付ける)。記号だけの語は捨てる
 * - 空白のあとにある記号だけの語(「A - B」の「-」や「5 %」の「%」)は、そのまま残す(アプリがその語として読む)
 */
function plainWord(raw, attached) {
  let core = raw.trim().replace(WORD_OPENING_MARKS, "");
  if (attached) core = core.replace(/^[\p{P}\p{S}]+/u, "");
  const stripped = core.replace(/[\p{P}\p{S}]+$/u, "");
  if (stripped) return stripped;
  return attached ? "" : core;
}

/**
 * Cloudflare の Whisper の応答を、OpenAI の whisper-1 の verbose_json と同じ形に直す(アプリが読むのは text・duration・
 * segments[].start/end/text/no_speech_prob/avg_logprob・words[].word/start/end)。本文が無ければ null
 */
function whisperJSONFromCloudflare(output) {
  if (!output || typeof output.text !== "string") return null;
  const number = (value) => (typeof value === "number" && Number.isFinite(value) ? value : null);
  const segments = [];
  const words = [];
  for (const segment of Array.isArray(output.segments) ? output.segments : []) {
    if (!segment || typeof segment.text !== "string") continue;
    const start = number(segment.start);
    const end = number(segment.end);
    if (start === null || end === null) continue;
    const out = { id: segments.length, start, end, text: segment.text };
    for (const key of ["temperature", "avg_logprob", "compression_ratio", "no_speech_prob"]) {
      if (number(segment[key]) !== null) out[key] = segment[key];
    }
    segments.push(out);
    let firstInSegment = true;
    for (const word of Array.isArray(segment.words) ? segment.words : []) {
      if (!word || typeof word.word !== "string") continue;
      const wordStart = number(word.start);
      const wordEnd = number(word.end);
      if (wordStart === null || wordEnd === null) continue;
      // 前の語に空白なしで続く語か(セグメントの最初の語は続いていない)
      const plain = plainWord(word.word, !firstInSegment && !/^\s/.test(word.word));
      firstInSegment = false;
      if (plain) words.push({ word: plain, start: wordStart, end: wordEnd });
    }
  }
  const body = { task: "transcribe", text: output.text, segments, words };
  const info = output.transcription_info || {};
  if (typeof info.language === "string") body.language = info.language;
  if (number(info.duration) !== null && info.duration > 0) body.duration = info.duration;
  return body;
}

/**
 * Cloudflare の Whisper で文字起こしする(ポイントは扱わない)。言語と文体の例(prompt)はアプリが送ったものを渡す。
 * 返すのは { ok: true, text(whisper-1 と同じ形の JSON) } か { ok: false, detail(記録用の理由) }
 */
async function cloudflareTranscribe(env, audio, form) {
  let output;
  try {
    const input = { audio: bytesToBase64(audio), task: "transcribe" };
    const language = String(form.get("language") || "").trim();
    if (/^[a-z]{2,3}(-[A-Za-z]{2,4})?$/.test(language)) input.language = language.split("-")[0];
    const prompt = form.get("prompt");
    if (typeof prompt === "string" && prompt.trim()) input.initial_prompt = prompt.slice(0, MAX_TRANSCRIBE_PROMPT_CHARS);
    output = await env.AI.run(CF_TRANSCRIBE_MODEL, input);
  } catch (e) {
    return { ok: false, detail: String((e && e.message) || e) };
  }
  const body = whisperJSONFromCloudflare(output);
  if (!body) return { ok: false, detail: "応答に本文がありません" };
  return { ok: true, text: JSON.stringify(body) };
}

/** OpenAI のチャットに渡す本文。options は { messages, maxTokens, temperature(無ければ null), format(無ければ null) }。
 *  モデルごとの項目の違いはここで合わせる */
function chatPayload(model, options) {
  const payload = { model, stream: false };
  if (model.startsWith("gpt-4")) {
    payload.messages = options.messages;
    payload.max_tokens = options.maxTokens;
    payload.n = 1;
  } else {
    // GPT-6 系(推論モデル): system は developer に、max_tokens は max_completion_tokens にする。
    // reasoning_effort は "none"(既定の medium だと temperature を受け付けず、推論の分のトークンも費用と上限に数える)
    payload.messages = options.messages.map((m) => (m.role === "system" ? { role: "developer", content: m.content } : m));
    payload.max_completion_tokens = options.maxTokens;
    payload.reasoning_effort = "none";
  }
  if (options.temperature != null) payload.temperature = options.temperature;
  if (options.format) payload.response_format = { type: options.format };
  return payload;
}

/** チャットの応答が使えるか(本文が空でない。JSON を頼んだときは JSON として読める) */
function chatResponseUsable(text, format) {
  try {
    const content = JSON.parse(text).choices[0].message.content;
    if (typeof content !== "string" || !content.trim()) return false;
    if (format === "json_object") JSON.parse(content);
    return true;
  } catch (_) {
    return false;
  }
}

/**
 * OpenAI のチャットを呼ぶ。CHAT_MODEL に後継があれば後継で試し、エラー(401 以外)か使えない応答なら、
 * 元のモデルがある間だけ元のモデルで 1 回やり直す(modelAttempts)。
 * 返すのは最後に試した結果 { ok, status, text, model }。つながらなかったときは例外をそのまま投げる(やり直さない)
 */
async function openAIChat(env, options, signal, request) {
  const models = modelAttempts(CHAT_MODEL, env, request);
  let result = null;
  for (let i = 0; i < models.length; i++) {
    const upstream = await fetch(OPENAI + "/v1/chat/completions", {
      method: "POST",
      signal,
      headers: { authorization: "Bearer " + env.OPENAI_API_KEY, "content-type": "application/json" },
      body: JSON.stringify(chatPayload(models[i], options)),
    });
    const text = await upstream.text();
    result = { ok: upstream.ok, status: upstream.status, text, model: models[i] };
    const usable = upstream.ok && chatResponseUsable(text, options.format);
    // 後継のモデルで試した結果を記録する(/stats の「AI の送り先」)
    if (models[i] !== CHAT_MODEL) await noteBackend(env, "chat:" + models[i] + (usable ? "" : ":failed"), usable ? null : "HTTP " + upstream.status);
    // 最後の候補・サーバーのキーの問題(どのモデルでも同じ)・使える応答なら、ここで終わり
    if (i === models.length - 1 || upstream.status === 401) break;
    if (usable) break;
    console.warn(`chat: ${models[i]} は使えませんでした(${upstream.status})。${models[i + 1]} でやり直します`);
  }
  return result;
}

/** 文字起こしの応答が使えるか(JSON で、本文 text がある。無音の空の本文も使える) */
function transcriptionUsable(text) {
  try {
    return typeof JSON.parse(text).text === "string";
  } catch (_) {
    return false;
  }
}

async function transcribe(request, user, env) {
  const contentType = request.headers.get("content-type") || "";
  if (!contentType.includes("multipart/form-data")) return error(400, "形式が正しくありません", "bad_request");
  const bodyBytes = await request.arrayBuffer();
  if (bodyBytes.byteLength > 26 * 1024 * 1024) return error(413, "音声が大きすぎます(25MB まで)", "too_large");

  // 中身を先に読む(ポイントを確保する前)。モデルと項目は許可したものだけを OpenAI に渡す
  const form = await new Request("https://local/", { method: "POST", headers: { "content-type": contentType }, body: bodyBytes })
    .formData()
    .catch(() => null);
  const model = form ? String(form.get("model") || "") : "";
  if (!ALLOWED_TRANSCRIBE_MODELS.includes(model)) return error(400, "このモデルは使えません: " + model, "bad_model");
  const file = form.get("file");
  if (!file || typeof file === "string") return error(400, "形式が正しくありません", "bad_request");
  const audio = new Uint8Array(await file.arrayBuffer());
  // 試す順番(時刻つきのモデルは Cloudflare → OpenAI、本文だけのモデルは後継 → 元。transcribeAttempts)
  const attempts = transcribeAttempts(model, env, request, audio.byteLength);

  // 使う前の見積もり(秒): アプリが伝える秒数・音声ファイルに書かれた長さ・ファイルの大きさ(256kbps として)の大きいほう
  const claimed = Math.min(Math.max(0, Number(request.headers.get("x-vm-seconds")) || 0), 3600);
  const container = mp4DurationSeconds(audio) || 0;
  const estimateSeconds = Math.max(claimed, container, audio.byteLength / 32000, 1);
  const reserved = Math.ceil(estimateSeconds / TRANSCRIBE_SECONDS_PER_POINT);
  // 送り直し(同じ x-vm-request-id・同じ本文)で、もうポイントを確保してあれば、今回は確保しない(chargedRepeat)。
  // そのとき taken は null のままで、下の返金・精算もしない(1 回目の確保の分で済んでいる)
  const repeat = await chargedRepeat(request, user.id, bodyBytes, env);
  let taken = null;
  if (!repeat || !repeat.free) {
    taken = await reserve(env, user.id, reserved, "transcribe:reserve");
    if (!taken) return insufficient(reserved, await balance(env, user.id));
    await noteCharged(env, repeat);
  }
  // 確保したポイントをすべて戻す(送り直しの印も消す。次の送り直しでは、もう一度確保する)
  const giveBack = async () => {
    if (!taken) return;
    await forgetCharged(env, repeat);
    await refund(env, user.id, reserved, "transcribe:refund", taken.fromPlan);
  };

  // ポイントの確保は上の 1 回だけ。先の候補で使えなければ次の候補で 1 回やり直し、最後に試した結果で返金・精算する
  let ok = false;
  let status = 0;
  let text = "";
  let responseType = "application/json";
  let usedModel = model;
  for (let i = 0; i < attempts.length; i++) {
    usedModel = attempts[i];
    if (usedModel === CF_TRANSCRIBE_MODEL) {
      // Cloudflare の Whisper(同じ Worker の中の Workers AI)。応答は whisper-1 と同じ形に直してある
      const made = await cloudflareTranscribe(env, audio, form);
      await noteBackend(env, made.ok ? "transcribe:cloudflare" : "transcribe:cloudflare:failed", made.ok ? null : made.detail);
      if (made.ok) {
        ok = true;
        status = 200;
        text = made.text;
        break;
      }
      if (i === attempts.length - 1) {
        await giveBack();
        return error(502, "文字起こしのサービスでエラーが起きました。時間をおいてお試しください", "upstream_unreachable");
      }
      console.warn(`transcribe: Cloudflare は使えませんでした(${made.detail})。${attempts[i + 1]} でやり直します`);
      continue;
    }
    let upstream;
    try {
      upstream = await fetch(OPENAI + "/v1/audio/transcriptions", {
        method: "POST",
        headers: { authorization: "Bearer " + env.OPENAI_API_KEY },
        body: buildTranscribeForm(form, usedModel, file),
      });
    } catch (e) {
      await giveBack();
      return error(502, "文字起こしのサービスにつながりませんでした", "upstream_unreachable");
    }
    // 応答を読めなくても、下で確保したポイントを戻せるようにする
    text = await upstream.text().catch(() => "");
    ok = upstream.ok;
    status = upstream.status;
    responseType = upstream.headers.get("content-type") || "application/json";
    // OpenAI が whisper-1 を終了していたら(終了日の前でも)、Cloudflare で試す。
    // diarize(精度優先)が無いときは今までどおりエラーを返す(アプリが whisper-1 で送り直すので、そちらの決まりに従う)
    if (!ok && model === "whisper-1" && modelGone(status, text)
      && cloudflareTranscribeReady(env, audio.byteLength) && !attempts.includes(CF_TRANSCRIBE_MODEL)) {
      attempts.push(CF_TRANSCRIBE_MODEL);
    }
    // 最後の候補・サーバーのキーの問題(どのモデルでも同じ)・使える応答なら、ここで終わり
    if (i === attempts.length - 1 || status === 401) break;
    if (ok && transcriptionUsable(text)) break;
    console.warn(`transcribe: ${usedModel} は使えませんでした(${status})。${attempts[i + 1]} でやり直します`);
  }
  if (!ok) {
    await giveBack();
    if (status === 401 || status === 403) return upstreamAuthError();
    return new Response(text, { status, headers: { "content-type": responseType } });
  }

  // 文字起こしのサービスが返した実際の長さ(応答の duration。無ければ usage の秒数)を秒で数え、端数は次に持ち越して精算する。
  // 1 回の文字起こしが何ピースに分かれても、合計の長さどおり(1 分 POINTS.transcribePerMinute pt)になる。
  // 長さが返らなかったときは、確保した分をそのまま使う(戻さない)。音声ファイルに書かれた長さ・ファイルの大きさ・
  // アプリが伝える秒数は送った側が決められるので、精算には使わない
  if (taken) {
    let actualSeconds = 0;
    try {
      const parsed = JSON.parse(text);
      if (typeof parsed.duration === "number" && parsed.duration > 0) {
        actualSeconds = parsed.duration;
      } else if (parsed.usage && parsed.usage.type === "duration" && typeof parsed.usage.seconds === "number" && parsed.usage.seconds > 0) {
        actualSeconds = parsed.usage.seconds;
      }
    } catch (_) {}
    if (actualSeconds > 0) {
      const cost = await settleTranscribeSeconds(env, user.id, Math.max(1, Math.round(actualSeconds)));
      if (cost < reserved) await refund(env, user.id, reserved - cost, "transcribe:settle", planShare(taken, reserved, reserved - cost));
      if (cost > reserved) await chargeExtra(env, user.id, cost - reserved, "transcribe:settle");
    }
  }

  return new Response(text, {
    status: 200,
    // x-vm-model: 実際に使ったモデル(読み替えの確認用。アプリは読まない)
    headers: { "content-type": "application/json; charset=utf-8", "x-vm-points": String(await balance(env, user.id)), "x-vm-model": usedModel },
  });
}

// クラウドの声(読み上げ)。本文: { input, voice, speed?, instructions?, provider? }。音声(mp3)をそのまま返す。
// provider が "google" なら Google の声(日本語)、それ以外は OpenAI
async function speech(request, user, env) {
  const body = await request.json().catch(() => null);
  if (!body || typeof body.input !== "string") return error(400, "形式が正しくありません", "bad_request");
  const input = body.input.trim();
  if (!input) return error(400, "読み上げる文章が空です", "bad_request");
  if (input.length > MAX_SPEECH_CHARS) return error(413, "文章が長すぎます(" + MAX_SPEECH_CHARS + " 文字まで)", "too_large");
  // 不適切な文章は読み上げない(ポイントを確保する前。Google の声もここを通る)。OpenAI の声に渡す指示文も一緒に確かめる
  const instructionsText = typeof body.instructions === "string" ? body.instructions.trim().slice(0, 400) : "";
  if (await isContentFlagged(instructionsText ? input + "\n" + instructionsText : input, env)) return contentBlocked();
  // 日本語の文は、声が読み間違えやすい言葉(固有名詞・読みが何通りもある熟語など)だけをひらがなにしてから渡す。
  // ポイントは元の文の長さで数える(読みの確認は追加のポイントなし)。失敗したら元の文のまま。
  // 読みの確認は有料の AI を呼ぶので、ポイントを確保してから行う(文字起こし・チャットと同じ順。
  // ポイントが足りない人が、何度でも AI を呼べないように)
  const readSpoken = async () => (body.fixReadings === false ? input : await fixJapaneseReadings(input, env));
  if (body.provider === "google") {
    const voice = GOOGLE_VOICES.includes(body.voice) ? body.voice : GOOGLE_VOICES[0];
    return await googleSpeech(voice, body.speed, input, readSpoken, user, env);
  }
  const voice = SPEECH_VOICES.includes(body.voice) ? body.voice : "alloy";
  const speed = Math.min(4, Math.max(0.25, Number(body.speed || 1)));

  // ポイントの確保はここの 1 回だけ(Google で作っても OpenAI で作っても同じ値段)
  const charge = await reserveSpeech(env, user.id, input.length, "speech");
  if (!charge.ok) return insufficient(charge.cost, await balance(env, user.id));
  const cost = charge.cost;
  const spoken = await readSpoken();
  const payload = { model: SPEECH_MODEL, input: spoken, voice, speed, response_format: "mp3" };
  if (typeof body.instructions === "string" && body.instructions.trim()) payload.instructions = body.instructions.trim().slice(0, 400);
  // x-vm-model: 実際に声を作った先(読み替えの確認用。アプリは読まない)
  const finish = async (audio, madeBy) => {
    await commitSpeechCarry(env, user.id, charge.carry);
    return new Response(audio, {
      status: 200,
      headers: { "content-type": "audio/mpeg", "x-vm-points": String(await balance(env, user.id)), "x-vm-model": madeBy },
    });
  };
  const fail = async (response) => {
    await refund(env, user.id, cost, "speech:refund", charge.fromPlan);
    return response;
  };

  // OpenAI の声の名前を Google の声で読む(OPENAI_VOICE_TO_GOOGLE)。
  // 終了日の前に Google で作れなかったときは、下で今までどおり OpenAI で作る
  const googleVoice = googleVoiceForOpenAI(voice, spoken, request, body.language);
  let triedGoogle = false;
  if (openAIVoicesViaGoogle(env, request)) {
    triedGoogle = true;
    const made = await googleSynthesize(googleVoice, body.speed, spoken, env);
    await noteBackend(env, made.ok ? "speech:google-for-openai" : "speech:google-for-openai:failed", made.ok ? null : made.detail);
    if (made.ok) return await finish(made.audio, "google:" + googleVoice);
    if (retired(SPEECH_RETIRES_ON)) return await fail(made.response);
    console.warn(`speech: Google の声(${googleVoice})で作れませんでした(${made.detail})。OpenAI で作ります`);
  }

  let upstream;
  try {
    upstream = await fetch(OPENAI + "/v1/audio/speech", {
      method: "POST",
      headers: { authorization: "Bearer " + env.OPENAI_API_KEY, "content-type": "application/json" },
      body: JSON.stringify(payload),
    });
  } catch (e) {
    return await fail(error(502, "読み上げのサービスにつながりませんでした", "upstream_unreachable"));
  }
  if (!upstream.ok) {
    const text = await upstream.text().catch(() => "");
    // OpenAI がこのモデルを終了していたら(終了日の前でも)、Google の声で読む
    if (!triedGoogle && env.GOOGLE_TTS_API_KEY && modelGone(upstream.status, text)) {
      const made = await googleSynthesize(googleVoice, body.speed, spoken, env);
      await noteBackend(env, made.ok ? "speech:google-for-openai" : "speech:google-for-openai:failed", made.ok ? null : made.detail);
      if (made.ok) return await finish(made.audio, "google:" + googleVoice);
    }
    if (upstream.status === 401 || upstream.status === 403) return await fail(upstreamAuthError());
    return await fail(new Response(text, { status: upstream.status, headers: { "content-type": upstream.headers.get("content-type") || "application/json" } }));
  }
  return await finish(await upstream.arrayBuffer(), SPEECH_MODEL);
}

// Google の声(アプリで Google の声を選んだとき)。ポイントを確保して作り、作れなければ返す。
// readSpoken は読みの確認(有料の AI)をして声に渡す文を返す。ポイントを確保してから呼ぶ
async function googleSpeech(voice, speedValue, input, readSpoken, user, env) {
  if (!env.GOOGLE_TTS_API_KEY) return error(503, "Google の声はまだ使えません", "google_not_configured");
  const charge = await reserveSpeech(env, user.id, input.length, "speech:google");
  if (!charge.ok) return insufficient(charge.cost, await balance(env, user.id));
  const spoken = await readSpoken();
  const made = await googleSynthesize(voice, speedValue, spoken, env);
  if (!made.ok) {
    await refund(env, user.id, charge.cost, "speech:google:refund", charge.fromPlan);
    return made.response;
  }
  await commitSpeechCarry(env, user.id, charge.carry);
  return new Response(made.audio, {
    status: 200,
    headers: { "content-type": "audio/mpeg", "x-vm-points": String(await balance(env, user.id)), "x-vm-model": "google:" + voice },
  });
}

/**
 * Google の読み上げで mp3 を作る(ポイントは扱わない)。長い文章は文の切れ目で分けて順に作り、mp3 をつなげる。
 * voice は Google の声の名前(<言語>-Chirp3-HD-<名前> か <言語>-Neural2-<文字>)。
 * 返すのは { ok: true, audio } か { ok: false, response(アプリに返す応答), detail(記録用の理由。文章の中身は入れない) }
 */
async function googleSynthesize(voice, speedValue, spoken, env) {
  const speakingRate = Math.min(2, Math.max(0.25, Number(speedValue || 1)));
  const languageCode = voice.replace(/-(Chirp3-HD|Neural2)-.*$/, "");
  const chunks = [];
  for (const part of splitByBytes(spoken, GOOGLE_MAX_BYTES)) {
    let upstream;
    try {
      upstream = await fetch(GOOGLE_TTS, {
        method: "POST",
        headers: { "content-type": "application/json", "x-goog-api-key": env.GOOGLE_TTS_API_KEY },
        body: JSON.stringify({
          input: { text: part },
          voice: { languageCode, name: voice },
          audioConfig: { audioEncoding: "MP3", speakingRate },
        }),
      });
    } catch (e) {
      return { ok: false, response: error(502, "読み上げのサービスにつながりませんでした", "upstream_unreachable"), detail: "つながらない" };
    }
    if (!upstream.ok) {
      const text = await upstream.text().catch(() => "");
      // 記録には状態だけを残す(Google のエラーの文は、送った文章の一部を含むことがある)
      let reason = "";
      try {
        reason = String(JSON.parse(text).error.status || "");
      } catch (_) {}
      const response = upstream.status === 401 || upstream.status === 403
        ? upstreamAuthError()
        : new Response(text, { status: upstream.status, headers: { "content-type": upstream.headers.get("content-type") || "application/json" } });
      return { ok: false, response, detail: ("HTTP " + upstream.status + " " + reason).trim() };
    }
    const json = await upstream.json().catch(() => null);
    if (!json || typeof json.audioContent !== "string") {
      return { ok: false, response: error(502, "読み上げの結果を読めませんでした", "upstream_bad_response"), detail: "応答に音声がありません" };
    }
    const binary = atob(json.audioContent);
    const bytes = new Uint8Array(binary.length);
    for (let i = 0; i < binary.length; i++) bytes[i] = binary.charCodeAt(i);
    chunks.push(bytes);
  }
  const total = chunks.reduce((n, c) => n + c.length, 0);
  const audio = new Uint8Array(total);
  let offset = 0;
  for (const c of chunks) {
    audio.set(c, offset);
    offset += c.length;
  }
  return { ok: true, audio };
}

const READING_PROMPT = [
  "あなたは日本語の音声合成のための読み仮名チェッカーです。",
  "入力された文の中から、音声合成エンジンが読み間違えやすい語だけを選び、文脈に合った正しい読みを返してください。",
  "対象: 固有名詞(人名・地名・駅名・店名・商品名・作品名)、ジャンル名や業界の言い方(例: 家系ラーメン → いえけいらーめん)、",
  "複数の読み方があり文脈で決まる熟語(例: 生物、上手、市場、今日、一日、人気)、専門用語、当て字、難読語。",
  "誰でも同じに読む一般的な語は入れないでください。数字・英字だけの語も入れないでください。",
  "word には入力文にある表記をそのまま(漢字を含む、ひとまとまりの語として)書き、reading はひらがな(必要ならカタカナ)だけで書いてください。",
  '出力は JSON だけ: {"words":[{"word":"家系ラーメン","reading":"いえけいらーめん"}]}。該当がなければ {"words":[]}。',
].join("\n");

// 日本語の文の、読み間違えやすい言葉だけをひらがなに置き換える(OpenAI のチャットで読みを確かめる)。
// 置き換えるのは返ってきた語が元の文にそのままあるときだけ。8 秒で返らない・読めないときは元の文のまま
async function fixJapaneseReadings(input, env) {
  if (!/[\u4e00-\u9fff々]/.test(input) || !env.OPENAI_API_KEY) return input;
  const controller = new AbortController();
  const timer = setTimeout(() => controller.abort(), 8000);
  try {
    // モデルの読み替え(後継 → 元)も同じ 8 秒のうちに行う(openAIChat)
    const upstream = await openAIChat(env, {
      messages: [
        { role: "system", content: READING_PROMPT },
        { role: "user", content: input },
      ],
      maxTokens: 1500,
      temperature: 0,
      format: "json_object",
    }, controller.signal);
    if (!upstream.ok) return input;
    const data = JSON.parse(upstream.text);
    const parsed = JSON.parse((data.choices && data.choices[0] && data.choices[0].message && data.choices[0].message.content) || "{}");
    const words = Array.isArray(parsed.words) ? parsed.words : [];
    const usable = words
      .filter((w) => w && typeof w.word === "string" && typeof w.reading === "string")
      .map((w) => ({ word: w.word.trim(), reading: w.reading.trim() }))
      .filter((w) => w.word.length > 0 && w.word.length <= 24 && /[\u4e00-\u9fff々]/.test(w.word)
        && /^[\u3041-\u309f\u30a0-\u30ffー・]+$/.test(w.reading) && input.includes(w.word))
      // 長い語から置き換える(「家系ラーメン」を「家系」より先に)
      .sort((a, b) => b.word.length - a.word.length)
      .slice(0, 80);
    let out = input;
    for (const w of usable) out = out.split(w.word).join(w.reading);
    return out;
  } catch (e) {
    return input;
  } finally {
    clearTimeout(timer);
  }
}

// 文の切れ目(。!? . と改行。ヒンディー語の । とアラビア語の ؟ ۔ も)で区切り、1 つが maxBytes(UTF-8)を超えないようにまとめる。
// 「3.14」のような . でも区切りの候補になるが、まとめ直すので、ちょうど境目に来たときしか分かれない
function splitByBytes(text, maxBytes) {
  const encoder = new TextEncoder();
  const size = (s) => encoder.encode(s).length;
  const sentences = text.match(/[^。！？!?.\n।؟۔]+[。！？!?.\n।؟۔]*|[。！？!?.\n।؟۔]+/g) || [text];
  const parts = [];
  let current = "";
  for (const sentence of sentences) {
    if (size(current + sentence) <= maxBytes) {
      current += sentence;
      continue;
    }
    if (current) parts.push(current);
    current = "";
    // 1 文だけで長すぎるときは、文字数で切る。近くに空白があればそこで切る(単語の途中で切らない)。絵文字などの 2 つ組の途中でも切らない
    let piece = sentence;
    while (size(piece) > maxBytes) {
      let cut = piece.length;
      while (cut > 1 && size(piece.slice(0, cut)) > maxBytes) cut = Math.floor(cut * 0.9);
      const space = piece.slice(0, cut).search(/\s\S*$/);
      if (space > cut / 2) cut = space + 1;
      const last = piece.charCodeAt(cut - 1);
      if (cut > 1 && last >= 0xd800 && last <= 0xdbff) cut -= 1;
      parts.push(piece.slice(0, cut));
      piece = piece.slice(cut);
    }
    current = piece;
  }
  if (current) parts.push(current);
  return parts;
}

async function chat(request, user, env) {
  // 本文は文字のまま読んでから JSON にする(送り直しの印があるとき、同じ本文かをハッシュで確かめるため。chargedRepeat)
  const raw = await request.text().catch(() => "");
  let body = null;
  try {
    body = JSON.parse(raw);
  } catch (_) {}
  if (!body || !Array.isArray(body.messages)) return error(400, "形式が正しくありません", "bad_request");
  // OpenAI に渡す本文はサーバーで作り直す(許可した項目だけ。モデル・長さ・回答の数はサーバーで決める)
  const messages = sanitizeChatMessages(body.messages);
  if (!messages) return error(400, "形式が正しくありません", "bad_request");
  const asked = Number(body.max_tokens ?? body.max_completion_tokens);
  const temperature = Number(body.temperature);
  const format = body.response_format && typeof body.response_format === "object" ? body.response_format.type : undefined;
  // モデルごとの本文(回答は 1 つ・ストリームなし)は chatPayload が作る
  const options = {
    messages,
    maxTokens: Number.isFinite(asked) ? Math.min(Math.max(1, Math.floor(asked)), MAX_CHAT_TOKENS) : MAX_CHAT_TOKENS,
    temperature: body.temperature != null && Number.isFinite(temperature) ? Math.min(Math.max(0, temperature), 2) : null,
    format: format === "json_object" || format === "text" ? format : null,
  };

  // 送るすべての文(system・assistant も)が不適切なら生成しない(ポイントを確保する前)
  if (await isContentFlagged(messages.map((m) => m.content).join("\n"), env)) return contentBlocked();

  // 送り直し(同じ x-vm-request-id・同じ本文)で、もうポイントを確保してあれば、今回は確保しない(chargedRepeat)。
  // そのとき taken は null のままで、失敗しても戻さない(1 回目の確保の分で済んでいる)
  const repeat = await chargedRepeat(request, user.id, raw, env);
  let taken = null;
  if (!repeat || !repeat.free) {
    taken = await reserve(env, user.id, POINTS.chat, "chat");
    if (!taken) return insufficient(POINTS.chat, await balance(env, user.id));
    await noteCharged(env, repeat);
  }
  // 確保したポイントを戻す(送り直しの印も消す。次の送り直しでは、もう一度確保する)
  const giveBack = async () => {
    if (!taken) return;
    await forgetCharged(env, repeat);
    await refund(env, user.id, POINTS.chat, "chat:refund", taken.fromPlan);
  };
  // ポイントの確保は上の 1 回だけ。後継のモデルで使えなければ元のモデルで 1 回やり直し(openAIChat)、最後に試した結果で返す
  let upstream;
  try {
    upstream = await openAIChat(env, options, undefined, request);
  } catch (e) {
    await giveBack();
    return error(502, "AI のサービスにつながりませんでした", "upstream_unreachable");
  }
  let refunded = false;
  if (!upstream.ok) {
    await giveBack();
    if (upstream.status === 401 || upstream.status === 403) return upstreamAuthError();
  } else if (taken && !chatResponseUsable(upstream.text, options.format)) {
    // 応答は届いたが使えない(長すぎて途中で切れた JSON・空の本文): 使えない答えの分は引かない。
    // 前は引いたままで、アプリが半分ずつ送り直すたびにもう一度引いていた(字幕 80 件で目安 20pt のところ最大 60pt)
    const rateKey = "chatback:" + (await hmacHex("chatback|" + user.id, env)).slice(0, 32);
    if (await countEventPost(env, rateKey, CHAT_UNUSABLE_REFUNDS_PER_HOUR)) {
      await giveBack();
      refunded = true;
    }
  }
  const headers = {
    "content-type": "application/json; charset=utf-8",
    "x-vm-points": String(await balance(env, user.id)),
    // 実際に使ったモデル(読み替えの確認用。アプリは読まない)
    "x-vm-model": upstream.model,
  };
  // 使えない応答の分のポイントを戻した(アプリは、足りない分をもう一度頼んでも目安を超えないと分かる)
  if (refunded) headers["x-vm-refunded"] = "1";
  return new Response(upstream.text, { status: upstream.status, headers });
}

// ---------------------------------------------------------------------
// おまかせ編集の AI カット(POST /v1/autoedit/cut。入力と答えの確かめは src/aiCut.js)
// - クリップごとの話している言葉と、数秒おきの小さな静止画を AI に見せ、起承転結の流れで「残す所」を選ばせる
// - ふつうの作り方(本文の plan が "quick")は GPT-6.2 Sol。値段は素材の長さだけで決まり、アプリのボタンに出ている数のまま引く
// - じっくり(plan なし)は GPT-6.3 Astra。値段は実際に使ったトークンの費用 × POINTS.aiCutPerDollar(原価 30%)。先に上限(cutReservePoints)を確保し、
//   答えが来たら使った分との差を戻す。AI が失敗した・答えを読めなかったときは全部戻す
// - wrangler.toml の AI_CUT で使える人を決める(modeAllows。"test" … TestFlight 版だけ / "1" … 全員)
// - 1 人 1 時間に CUT_PER_USER_PER_HOUR 回まで
// ---------------------------------------------------------------------
const CUT_PER_USER_PER_HOUR = 20;

// 答えの控え(cut_results): 応答が届かずに同じ要求が送り直されたときのため。残すのは残す所の番号・秒・起承転結だけで、
// 話の内容がわかる文(理由・題・注文)は残さない。使うのは REQUEST_REPEAT_MS の間だけで、古い行は毎日の片づけで消す
const CUT_RESULTS_TABLE =
  "CREATE TABLE IF NOT EXISTS cut_results (user_id TEXT NOT NULL, request_id TEXT NOT NULL, body_hash TEXT NOT NULL, result TEXT NOT NULL, created_at INTEGER NOT NULL, PRIMARY KEY (user_id, request_id, body_hash))";

// 答えが届く前は、確保したポイントを書いた「待ち」の行 {pending, owner, reserved, fromPlan} を入れておく。
// 途中で通信が切れて処理が止まっても、送り直した回がこの行を引きついで精算する(上限のまま引かれて終わらないように)。
// 行を書き換え・消せた処理だけが精算するので、二重には戻さない
const CUT_WAIT_TRIES = 12;
const CUT_WAIT_MS = 2500;

function cutRow(row) {
  try {
    return row ? JSON.parse(row.result) : null;
  } catch (_) {
    return null;
  }
}

const CUT_ROW = "user_id = ? AND request_id = ? AND body_hash = ?";

/** 「待ち」の行を書く。previous があれば、その行から引きつぐ。
 *  返り値: { repeat, text } = 自分のもの / "exists" = ほかの処理の行がもうある(引きつげなかった) / null = 印が無い・書けなかった */
async function holdCut(env, repeat, reserved, fromPlan, previous = null) {
  if (!repeat) return null;
  const key = [repeat.userID, repeat.id, repeat.hash];
  const text = JSON.stringify({ pending: true, owner: crypto.randomUUID(), reserved, fromPlan });
  try {
    await env.DB.prepare(CUT_RESULTS_TABLE).run();
    const changed = previous
      ? await env.DB.prepare(`UPDATE cut_results SET result = ? WHERE ${CUT_ROW} AND result = ?`).bind(text, ...key, previous).run()
      : await env.DB.prepare("INSERT INTO cut_results (user_id, request_id, body_hash, result, created_at) VALUES (?, ?, ?, ?, ?) ON CONFLICT DO NOTHING")
        .bind(...key, text, Date.now()).run();
    return changed.meta && changed.meta.changes > 0 ? { repeat, text } : "exists";
  } catch (_) {
    return null;
  }
}

/** 「待ち」を精算する: まだ自分のものなら、amount を戻すのと、行を answer に置きかえる(null なら消す)のを 1 回でする。
 *  ほかの処理が引きついでいたら何もせず false */
async function settleCut(env, hold, { amount, planPart, reason }, answer = null) {
  const key = [hold.repeat.userID, hold.repeat.id, hold.repeat.hash, hold.text];
  const mine = `EXISTS (SELECT 1 FROM cut_results WHERE ${CUT_ROW} AND result = ?)`;
  const statements = [];
  if (amount > 0) {
    const toPlan = Math.max(0, Math.min(amount, Number(planPart) || 0));
    statements.push(
      env.DB.prepare(`UPDATE users SET points = points + ?, sub_points = sub_points + ? WHERE id = ? AND ${mine}`)
        .bind(amount, toPlan, hold.repeat.userID, ...key),
      env.DB.prepare(`INSERT INTO ledger (user_id, delta, reason, created_at) SELECT id, ?, ?, ? FROM users WHERE id = ? AND ${mine}`)
        .bind(amount, reason, nowISO(), hold.repeat.userID, ...key)
    );
  }
  statements.push(answer == null
    ? env.DB.prepare(`DELETE FROM cut_results WHERE ${CUT_ROW} AND result = ?`).bind(...key)
    : env.DB.prepare(`UPDATE cut_results SET result = ? WHERE ${CUT_ROW} AND result = ?`).bind(answer, ...key));
  const results = await env.DB.batch(statements);
  const last = results[results.length - 1];
  return Boolean(last && last.meta && last.meta.changes > 0);
}

/** 控えに残す答え(残す所の番号・秒・起承転結だけ) */
function cutAnswerText(cut, spent) {
  return JSON.stringify({
    keep: cut.keep.map((k) => ({ clip: k.clip, start: k.start, end: k.end, part: k.part, reason: "" })),
    parts: [], pauses: cut.pauses, moments: [], removed: [], requests: [], notes: "", spent,
  });
}

async function savedCutText(env, repeat) {
  try {
    const row = await env.DB.prepare(`SELECT result FROM cut_results WHERE ${CUT_ROW} AND created_at > ?`)
      .bind(repeat.userID, repeat.id, repeat.hash, Date.now() - REQUEST_REPEAT_MS).first();
    return row ? row.result : null;
  } catch (_) {
    return null;
  }
}

async function autoEditCut(request, user, env, ctx) {
  if (!modeAllows(env.AI_CUT, request)) {
    return error(403, "この機能はまだ使えません。", "ai_cut_unavailable");
  }
  const raw = await request.text().catch(() => "");
  if (raw.length > CUT_MAX_BODY_CHARS) return error(413, "送る内容が大きすぎます。クリップを減らしてお試しください。", "too_large");
  let body = null;
  try {
    body = JSON.parse(raw);
  } catch (_) {}
  const parsed = parseCutRequest(body);
  if (!parsed) return error(400, "形式が正しくありません", "bad_request");
  // 動画の印(この利用者が預けたものだけ)
  const fileIDs = {};
  const videoClips = new Set();
  for (const clip of parsed.clips) {
    if (!clip.video) continue;
    const fileID = await videoFileFromToken(clip.video, user.id, env);
    if (!fileID) return error(400, "動画の印が正しくありません。もう一度お試しください。", "bad_video");
    fileIDs[clip.index] = fileID;
    videoClips.add(clip.index);
  }
  const repeat = await chargedRepeat(request, user.id, raw, env);
  if (!repeat || !repeat.free) {
    const rateKey = "aicut:" + (await hmacHex("aicut|" + user.id, env)).slice(0, 32);
    if (!(await countEventPost(env, rateKey, CUT_PER_USER_PER_HOUR))) return tooManyEvents();
    if (await isContentFlagged([cutOrderText(parsed), cutSpeechText(parsed)].filter(Boolean).join("\n"), env)) return contentBlocked();
  }
  // 相手の通信が切れても、ポイントを確保してから精算するまでの処理はできるだけ終わらせる
  const work = payAndCut({ user, env, parsed, fileIDs, videoClips, repeat });
  if (ctx && typeof ctx.waitUntil === "function") ctx.waitUntil(work.catch(() => {}));
  return await work;
}

/** ポイントを確保して(送り直しなら前の回の控え・確保を使って)AI に聞く */
async function payAndCut(job) {
  const { user, env, parsed, repeat } = job;
  let reserved;
  if (parsed.quick) {
    reserved = quickCutPoints(parsed, POINTS.aiCutBase, POINTS.aiCutPerMinute);
    // アプリのボタンに出ていた数より多くは引かない(端数の数え方で 1 分ずれたときなど)。大きく違えば、数を出し直してもらう
    if (parsed.price != null && parsed.price < reserved) {
      if (reserved - parsed.price > POINTS.aiCutPerMinute) {
        return error(409, "必要なポイントが変わりました。アプリを開き直してください。", "price_changed");
      }
      reserved = parsed.price;
    }
  } else {
    reserved = cutReservePoints(parsed, POINTS.aiCutPerDollar);
  }
  const model = parsed.quick ? QUICK_MODEL : CUT_MODEL;
  const busy = () => error(503, "同じ送信を処理しています。少し待ってからお試しください。", "busy");

  /** 確保して「待ち」を書く。ほかの処理の行がもうあれば、自分の確保は戻して "exists" */
  const pay = async () => {
    const taken = await reserve(env, user.id, reserved, "autoedit:cut");
    if (!taken) return null;
    const hold = await holdCut(env, repeat, reserved, taken.fromPlan);
    if (hold === "exists") {
      await refund(env, user.id, reserved, "autoedit:cut:refund", taken.fromPlan);
      return "exists";
    }
    // 「待ち」を書けたときだけ、送り直しで確保しない印を付ける(印があれば、必ず精算できる行がある)
    if (hold) await noteCharged(env, repeat);
    return { taken, hold, reserved };
  };

  // AI の答えの控えがあれば、送り直しの回数や残りのポイントに関係なく、それを返す(AI にはもう聞かないので、何も引かない)
  const saved = repeat && !repeat.free ? cutRow({ result: await savedCutText(env, repeat) }) : null;
  let paid = (repeat && repeat.free) || (saved && !saved.pending) ? "exists" : await pay();
  if (paid === "exists") {
    // 前の回の答えが届かなかっただけなら、残す所の控えを返す(動画はもう消してあり、AI にもう一度は聞けない)。
    // 前の回がまだ答えを待っていることもあるので、少し待つ。それでも答えが無ければ止まったとみて、確保した分を引きつぐ
    const wait = Number.isFinite(env.CUT_WAIT_MS) ? env.CUT_WAIT_MS : CUT_WAIT_MS;
    let text = await savedCutText(env, repeat);
    for (let i = 0; i < CUT_WAIT_TRIES; i++) {
      const waiting = cutRow({ result: text });
      if (!waiting || !waiting.pending) break;
      await new Promise((resolve) => setTimeout(resolve, wait));
      text = await savedCutText(env, repeat);
    }
    const state = text ? cutRow({ result: text }) : null;
    if (state && !state.pending) {
      const points = await balance(env, user.id);
      return json({ ...state, points }, 200, { "x-vm-points": String(points), "x-vm-model": model });
    }
    if (state) {
      const hold = await holdCut(env, repeat, state.reserved, state.fromPlan, text);
      if (!hold || hold === "exists") return busy();
      paid = { taken: { fromPlan: state.fromPlan }, hold, reserved: state.reserved };
    } else {
      // 行が無い = 前の回は失敗して全部戻した。新しい送信と同じに確保する(ただで AI を使わせない)
      await forgetCharged(env, repeat);
      paid = await pay();
      if (paid === "exists") return busy();
    }
  }
  if (!paid) return insufficient(reserved, await balance(env, user.id));
  return await finishCut(job, paid);
}

/** AI に聞いて、使った分だけに精算して返す */
async function finishCut({ user, env, parsed, fileIDs, videoClips, repeat }, { taken, hold, reserved }) {
  /** 全部戻す。戻せたら「戻しました」、送り直した回が引きついでいたら(精算はそちら)「もう一度」と伝える文を返す */
  const giveBack = async () => {
    const done = hold
      ? await settleCut(env, hold, { amount: reserved, planPart: taken.fromPlan, reason: "autoedit:cut:refund" })
      : (await refund(env, user.id, reserved, "autoedit:cut:refund", taken.fromPlan), true);
    if (!done) return "もう一度お試しください。";
    await forgetCharged(env, repeat);
    return "ポイントは戻しました。";
  };

  let upstream;
  try {
    const response = await fetch(OPENAI + "/v1/responses", {
      method: "POST",
      headers: { authorization: "Bearer " + env.OPENAI_API_KEY, "content-type": "application/json" },
      body: JSON.stringify(cutPayload(parsed, fileIDs)),
    });
    upstream = { ok: response.ok, status: response.status, text: await response.text() };
  } catch (_) {
    const returned = await giveBack();
    await noteBackend(env, "autoedit:cut:failed", "unreachable");
    return error(502, "AI のサービスにつながりませんでした。" + returned, "upstream_unreachable");
  }
  if (!upstream.ok) {
    const returned = await giveBack();
    await noteBackend(env, "autoedit:cut:failed", "HTTP " + upstream.status);
    if (upstream.status === 401 || upstream.status === 403) return upstreamAuthError();
    return error(502, "AI のサービスがエラーを返しました(" + upstream.status + ")。" + returned, "upstream_error");
  }
  const cut = sanitizeCut(parseCutOutput(upstream.text), parsed, videoClips);
  if (!cut) {
    const returned = await giveBack();
    await noteBackend(env, "autoedit:cut:failed", "bad answer");
    return error(502, "AI の答えを読み取れませんでした。" + returned, "bad_ai_response");
  }
  // 使った分だけにする(上限より多くは引かない)
  let usage = null;
  try {
    usage = JSON.parse(upstream.text).usage;
  } catch (_) {}
  const actual = cutCostPoints(usage, POINTS.aiCutPerDollar, parsed.quick);
  // ふつうの作り方は、ボタンに出ていた数のまま
  const spent = parsed.quick || actual == null ? reserved : Math.min(reserved, actual);
  const back = reserved - spent;
  const unused = { amount: back, planPart: planShare(taken, reserved, back), reason: "autoedit:cut:unused" };
  let mine = true;
  if (hold) {
    mine = await settleCut(env, hold, unused, cutAnswerText(cut, spent));
  } else if (back > 0) {
    await refund(env, user.id, back, unused.reason, unused.planPart);
  }
  // ふつうの作り方は、値段が費用に見合っているかを /stats で確かめられるように、最後の回の費用だけを残す
  if (parsed.quick) await noteBackend(env, "autoedit:cut:quick", `price ${reserved}pt, cost at 30% = ${actual == null ? "?" : actual}pt`);
  else await noteBackend(env, parsed.mode === "video" ? "autoedit:cut:video" : "autoedit:cut");
  // 預けた動画はすぐ消す(消せなくても 1 時間で消える。VIDEO_EXPIRE_SECONDS)。送り直した回が使っている間は消さない
  if (mine) for (const fileID of Object.values(fileIDs)) await deleteOpenAIFile(fileID, env);
  const points = await balance(env, user.id);
  return json({ ...cut, points, spent }, 200, { "x-vm-points": String(points), "x-vm-model": parsed.quick ? QUICK_MODEL : CUT_MODEL });
}

// ---------------------------------------------------------------------
// AI カットの「動画で見せる」の預け入れ(POST /v1/autoedit/video。本文は小さくした mp4 そのもの)
// - OpenAI の Files API(purpose user_data)にそのまま流し込み、1 時間で消える設定にする
//   (使ったら autoEditCut が、使わずに終わったらアプリが /v1/autoedit/video/delete で、すぐ消す)
// - 返すのは file id に利用者ごとの署名を付けた印。/v1/autoedit/cut はこの印だけを受ける(ほかの人の file は使えない)
// - ポイントは引かない(AI の費用は /v1/autoedit/cut で、見た分だけ)。1 人 1 時間に VIDEO_UPLOADS_PER_HOUR 回まで
// ---------------------------------------------------------------------
const VIDEO_MAX_BYTES = 95 * 1024 * 1024;
const VIDEO_EXPIRE_SECONDS = 3600;
const VIDEO_UPLOADS_PER_HOUR = 120;

async function autoEditVideo(request, user, env) {
  if (!modeAllows(env.AI_CUT, request)) {
    return error(403, "この機能はまだ使えません。", "ai_cut_unavailable");
  }
  const type = (request.headers.get("content-type") || "").toLowerCase();
  if (!type.startsWith("video/mp4") && !type.startsWith("video/quicktime")) return error(400, "形式が正しくありません", "bad_request");
  const length = Number(request.headers.get("content-length"));
  if (!Number.isFinite(length) || length < 1024) return error(400, "形式が正しくありません", "bad_request");
  if (length > VIDEO_MAX_BYTES) return error(413, "動画が大きすぎます。", "too_large");
  const rateKey = "aivideo:" + (await hmacHex("aivideo|" + user.id, env)).slice(0, 32);
  if (!(await countEventPost(env, rateKey, VIDEO_UPLOADS_PER_HOUR))) return tooManyEvents();

  let upstream;
  try {
    upstream = await uploadVideoFile(request, length, env);
  } catch (_) {
    return error(502, "動画を AI のサービスに送れませんでした。", "upstream_unreachable");
  }
  if (!upstream.ok) {
    await noteBackend(env, "autoedit:video:failed", "HTTP " + upstream.status);
    if (upstream.status === 401 || upstream.status === 403) return upstreamAuthError();
    return error(502, "AI のサービスが動画を受け取りませんでした(" + upstream.status + ")。", "upstream_error");
  }
  let fileID = "";
  try {
    fileID = String(JSON.parse(upstream.text).id || "");
  } catch (_) {}
  if (!/^file-[A-Za-z0-9_-]{6,80}$/.test(fileID)) return error(502, "AI のサービスの答えを読めませんでした。", "bad_ai_response");
  return json({ video: fileID + "." + (await videoSignature(fileID, user.id, env)), bytes: length });
}

/** 預けたのに使わずに終わった動画を消す(POST /v1/autoedit/video/delete。本文は { videos: [印, …] })。
 *  途中で中止した・失敗したときにアプリが呼ぶ。消すのは、この利用者が預けたものだけ。呼ばれなくても 1 時間で消える */
async function autoEditVideoDelete(request, user, env) {
  const body = await request.json().catch(() => null);
  const tokens = body && Array.isArray(body.videos) ? body.videos.slice(0, CUT_MAX_CLIPS) : [];
  if (!tokens.length) return error(400, "形式が正しくありません", "bad_request");
  const rateKey = "aivideodel:" + (await hmacHex("aivideodel|" + user.id, env)).slice(0, 32);
  if (!(await countEventPost(env, rateKey, VIDEO_UPLOADS_PER_HOUR))) return tooManyEvents();
  const fileIDs = new Set();
  for (const token of tokens) {
    const fileID = await videoFileFromToken(token, user.id, env);
    if (fileID) fileIDs.add(fileID);
  }
  await Promise.all([...fileIDs].map((fileID) => deleteOpenAIFile(fileID, env)));
  return json({ ok: true });
}

async function videoSignature(fileID, userID, env) {
  return (await hmacHex("aivideo-file|" + userID + "|" + fileID, env)).slice(0, 32);
}

/** 印を確かめて file id を返す(この利用者のものでなければ null) */
async function videoFileFromToken(token, userID, env) {
  const match = VIDEO_TOKEN_PATTERN.exec(String(token || ""));
  if (!match) return null;
  return match[2] === (await videoSignature(match[1], userID, env)) ? match[1] : null;
}

/** 本文の mp4 を OpenAI の /v1/files に流す(multipart の前後だけを足す。Workers では FixedLengthStream で溜めずに流す) */
async function uploadVideoFile(request, length, env) {
  const boundary = "vm" + crypto.randomUUID().replace(/-/g, "");
  const encoder = new TextEncoder();
  const field = (name, value) => `--${boundary}\r\nContent-Disposition: form-data; name="${name}"\r\n\r\n${value}\r\n`;
  const head = encoder.encode(
    field("purpose", "user_data") + field("expires_after[anchor]", "created_at") + field("expires_after[seconds]", String(VIDEO_EXPIRE_SECONDS))
      + `--${boundary}\r\nContent-Disposition: form-data; name="file"; filename="clip.mp4"\r\nContent-Type: video/mp4\r\n\r\n`
  );
  const tail = encoder.encode(`\r\n--${boundary}--\r\n`);
  let body;
  if (typeof FixedLengthStream === "function" && request.body) {
    // eslint-disable-next-line no-undef
    const stream = new FixedLengthStream(head.byteLength + length + tail.byteLength);
    const writer = stream.writable.getWriter();
    (async () => {
      try {
        await writer.write(head);
        const reader = request.body.getReader();
        for (;;) {
          const { done, value } = await reader.read();
          if (done) break;
          await writer.write(value);
        }
        await writer.write(tail);
        await writer.close();
      } catch (e) {
        try {
          await writer.abort(e);
        } catch (_) {}
      }
    })();
    body = stream.readable;
  } else {
    const bytes = new Uint8Array(await request.arrayBuffer());
    if (bytes.byteLength !== length) throw new Error("length mismatch");
    body = new Uint8Array(head.byteLength + bytes.byteLength + tail.byteLength);
    body.set(head, 0);
    body.set(bytes, head.byteLength);
    body.set(tail, head.byteLength + bytes.byteLength);
  }
  const response = await fetch(OPENAI + "/v1/files", {
    method: "POST",
    headers: { authorization: "Bearer " + env.OPENAI_API_KEY, "content-type": "multipart/form-data; boundary=" + boundary },
    body,
  });
  return { ok: response.ok, status: response.status, text: await response.text() };
}

/** OpenAI に預けたファイルを消す(失敗しても止めない) */
async function deleteOpenAIFile(fileID, env) {
  try {
    await fetch(OPENAI + "/v1/files/" + encodeURIComponent(fileID), {
      method: "DELETE",
      headers: { authorization: "Bearer " + env.OPENAI_API_KEY },
    });
  } catch (_) {}
}

// ---------------------------------------------------------------------
// おまかせ編集の AI のオーダー読み取り(POST /v1/autoedit/plan。入力と答えの確かめは src/autoEditPlan.js)
// - 「最後は夕日」「海の場面を多めに」「手ブレは使わないで」のようなオーダーと、場面の候補の短い一覧を AI(チャットと同じ
//   CHAT_MODEL。OpenAI の終了に備えた後継の読み替え OPENAI_SUCCESSORS もチャットと同じ)に読ませ、場面の順番・入れる・外す場面を返す
// - 値段は POINTS.autoEditPlan(チャット 1 回と同じ)。確保してから呼び、AI が失敗した・答えを読めなかったときは戻す
// - wrangler.toml の AUTO_EDIT_PLANNER で使える人を決める(modeAllows):
//   "test" … TestFlight 版のアプリからの要求(x-vm-test-build: 1)だけ / "1" … 全員 / それ以外 … 使えない(403。ポイントは引かない)
// - 1 人 1 時間に PLAN_PER_USER_PER_HOUR 回まで(event_rate で数える。利用者の ID はそのまま入れない)
// ---------------------------------------------------------------------
const PLAN_PER_USER_PER_HOUR = 30;
const PLAN_MAX_TOKENS = 1500;

async function autoEditPlan(request, user, env) {
  return await runPlanner(request, user, env, {
    cost: POINTS.autoEditPlan, reason: "autoedit:plan", messages: planMessages,
    finish: (answer, ids) => sanitizePlan(answer, ids),
  });
}

/** おまかせ編集の会話の質問(src/autoEditAsk.js)。使える人・入力・値段・回数の数え方はオーダー読み取りと同じ。
 *  聞くことが無かったとき(質問が 0 個)はポイントを戻す */
const ASK_RECEIPT_TTL_MS = 24 * 60 * 60 * 1000;

async function askReceipt(env, uid, key, plan = null) {
    await env.DB.prepare("CREATE TABLE IF NOT EXISTS ask_receipts (uid TEXT NOT NULL, k TEXT NOT NULL, token TEXT NOT NULL, answer TEXT NOT NULL, created_at INTEGER NOT NULL, PRIMARY KEY(uid,k))").run();
    const cutoff = Date.now() - ASK_RECEIPT_TTL_MS;
    await env.DB.prepare(
      "DELETE FROM ask_receipts WHERE uid=? AND k=? AND created_at<=?"
    ).bind(uid, key, cutoff).run();
    const read = env.DB.prepare(
      "SELECT answer FROM ask_receipts WHERE uid=? AND k=? AND created_at>?"
    ).bind(uid, key, cutoff);
    if (!plan) return await read.first();
    const token = crypto.randomUUID();
    const cost = POINTS.autoEditAsk;
    const owns = "EXISTS (SELECT 1 FROM ask_receipts WHERE uid=? AND k=? AND token=?)";
    const result = await env.DB.batch([
            env.DB.prepare(`INSERT OR IGNORE INTO ask_receipts(uid,k,token,answer,created_at) SELECT id,?,?,?,${Date.now()} FROM users WHERE id=? AND points>=?`)
                .bind(key,token,JSON.stringify(plan),uid,cost),
            env.DB.prepare("INSERT INTO ledger(user_id,delta,reason,created_at) SELECT ?,?,?,? WHERE "+owns)
                .bind(uid,-cost,"autoedit:ask",nowISO(),uid,key,token),
            env.DB.prepare("UPDATE users SET points=points-?, sub_points=MAX(sub_points-?,0) WHERE id=? AND "+owns)
                .bind(cost,cost,uid,uid,key,token)
        ]);
    const row = await read.first();
    return row ? {answer:row.answer,spent:result[2].meta.changes ? cost : 0} : null;
}

async function autoEditAsk(request, user, env) {
  return await runPlanner(request, user, env, {
    cost: POINTS.autoEditAsk, reason: "autoedit:ask", messages: askMessages,
    finish: finishAsk,
    isFree: (result) => result.questions.length === 0,
  });
}

/** 場面の一覧と依頼を AI に読ませて答えを返す(ポイントを確保し、失敗・isFree なら戻す) */
async function runPlanner(request, user, env, { cost, reason, messages, finish, isFree = () => false }) {
  if (!modeAllows(env.AUTO_EDIT_PLANNER, request)) {
    return error(403, "この機能はまだ使えません。", "planner_unavailable");
  }
  const raw = await request.text().catch(() => "");
  if (raw.length > PLAN_MAX_BODY_CHARS) return error(413, "送る内容が大きすぎます。場面を減らしてお試しください。", "too_large");
  let body = null;
  try {
    body = JSON.parse(raw);
  } catch (_) {}
  const parsed = parsePlanRequest(body);
  if (!parsed) return error(400, "形式が正しくありません", "bad_request");
  if (reason === "autoedit:ask" && body.wantsProposal === true) parsed.wantsProposal = true;
  const rateKey = "planner:" + (await hmacHex("planner|" + user.id, env)).slice(0, 32);
  if (!(await countEventPost(env, rateKey, PLAN_PER_USER_PER_HOUR))) return tooManyEvents();

  // オーダーと話している言葉が不適切なら読まない(ポイントを確保する前)
  const spoken = parsed.shots.map((s) => s.speech).filter(Boolean).join("\n");
  if (await isContentFlagged(parsed.order + "\n" + spoken, env)) return contentBlocked();

  const assets = body?.askAssets;
  const durable = reason === "autoedit:ask" && assets !== undefined;
  let key = null;
  if (durable) {
      if (!Array.isArray(assets) || !assets.length || assets.length > 60 ||
          !assets.every(x => typeof x === "string" && /^[a-f0-9-]{36}$/i.test(x))) {
          return error(400,"素材の情報を確認できません。","bad_request");
      }
      const scenes = parsed.shots.map(s => [s.id,s.clip,s.start,s.end,s.speech]);
      key = await hmacHex(JSON.stringify([user.id,assets,body.order,scenes]),env);
      await ensureSubscriptionTables(env);
      await expirePlanPoints(env,user.id);
      const old = await askReceipt(env,user.id,key);
      const points = await balance(env,user.id);
      if (old) return json({...askForClient(JSON.parse(old.answer), parsed),points,spent:0},200,{"x-vm-points":String(points)});
      if (points < cost) return insufficient(cost,points);
  }
  const repeat = durable ? null : await chargedRepeat(request, user.id, raw, env);
  let taken = null;
  if (!durable && (!repeat || !repeat.free)) {
      taken = await reserve(env, user.id, cost, reason);
    if (!taken) return insufficient(cost, await balance(env, user.id));
    await noteCharged(env, repeat);
  }
  const giveBack = async () => {
    if (!taken) return;
    await forgetCharged(env, repeat);
    await refund(env, user.id, cost, reason + ":refund", taken.fromPlan);
  };

  const options = { messages: messages(parsed), maxTokens: PLAN_MAX_TOKENS, temperature: 0.2, format: "json_object" };
  let upstream;
  try {
    upstream = await openAIChat(env, options, undefined, request);
  } catch (_) {
    await giveBack();
    return error(502, "AI のサービスにつながりませんでした", "upstream_unreachable");
  }
  if (!upstream.ok) {
    await giveBack();
    if (upstream.status === 401 || upstream.status === 403) return upstreamAuthError();
    return error(502, "AI のサービスがエラーを返しました(" + upstream.status + ")。ポイントは戻しました。", "upstream_error");
  }
  let content = null;
  try {
    content = JSON.parse(upstream.text).choices[0].message.content;
  } catch (_) {}
  const answer = parsePlanContent(content);
  const plan = answer ? finish(answer, parsed.shots.map((s) => s.id), parsed) : null;
  if (!plan) {
    await giveBack();
    return error(502, "AI の答えを読み取れませんでした。ポイントは戻しました。", "bad_ai_response");
  }
  await noteBackend(env, reason);
  const free = isFree(plan);
  if (durable && !free) {
      const saved = await askReceipt(env,user.id,key,plan);
      const points = await balance(env,user.id);
      if (!saved) return insufficient(cost,points);
      return json({...askForClient(JSON.parse(saved.answer), parsed),points,spent:saved.spent},200,{"x-vm-points":String(points)});
  }
  if (free) await giveBack();
  const points = await balance(env, user.id);
  return json({ ...plan, points, spent: taken && !free ? cost : 0 }, 200, { "x-vm-points": String(points), "x-vm-model": upstream.model });
}
