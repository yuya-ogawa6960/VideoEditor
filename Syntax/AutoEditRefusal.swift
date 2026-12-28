import Foundation

// =====================================================================
// 「字幕は消さないで」「BGMは入れないで」のような、しないでほしいという頼み。
// 「字幕」「消」の言葉だけを拾うと、反対のことをしてしまう。だから、ほかの頼みと分けて読む
// =====================================================================

extension AutoEditOrder {
    enum Refusal: Equatable {
        /// 元のまま・いまのままにする(「消さないで」「切らないで」「変えないで」「そのままで」)
        case leave
        /// 付けない・使わない(「入れないで」「付けないで」「出さないで」)
        case without
    }

    static func refusal(in raw: String) -> Refusal? {
        // 題名の中の言葉(「タイトルは「忘れないで」」)は読まない
        let text = plainApostrophes(withoutTitle(raw))
        // 「1分より長くしないで」は、長さの頼み
        guard !found(text, limitWords) else { return nil }
        if found(text, leaveWords) || found(text, latinLeaveWords) { return .leave }
        return found(text, withoutWords) || found(text, latinWithoutWords) ? .without : nil
    }

    /// 「1分より長くしないで」「1分以上にしないで」「don't make it longer than 1 minute」
    private static let limitWords = #"(秒|分|半|:\d\d)(より|以上)(も)?(長く|に)?(し|なら)(すぎ)?ない|\b(longer|more) than \d"#

    static func plainApostrophes(_ text: String) -> String {
        text.lowercased().replacingOccurrences(of: "’", with: "'")
    }

    /// 「〜しないで」と、動画の一部だけの頼みを除いた頼み。無ければ、そのまま(「1分より長くしないで」は「1分以内に」)
    static func asked(_ raw: String) -> String {
        let (all, isWhole) = pieces(raw)
        let rest = all.filter { refusal(in: $0) == nil && !isForPart($0) }
        return clockAsWords(isWhole && rest.count == all.count ? raw : rest.joined(separator: "\n"))
            .replacingOccurrences(of: #"([秒分半])(より|以上)も?(長く|に)?(し|なら)(すぎ)?ない(で|ように?)?"#, with: "$1以内に", options: .regularExpression)
    }

    /// 「切らないで」「短くしないで」のように、動画を短くしないでほしいか(「犬の所は切らないで」のような、場所の頼みは含めない)
    static func keepsEverything(_ part: String) -> Bool {
        guard refusal(in: part) == .leave else { return false }
        let text = plainApostrophes(withoutTitle(part))
        return !found(text, littleWords) && (found(text, wholeWords) || found(text, latinWholeWords))
    }

    /// 最初の頼みの「短くしないで」「あまり短くしないで」「長くしないで」から決まる長さ
    enum RefusedLength { case all, longer, shorter }
    static func refusedLength(in raw: String) -> RefusedLength? {
        for part in parts(raw) where refusal(in: part) == .leave {
            if keepsEverything(part) { return .all }
            let text = plainApostrophes(withoutTitle(part))
            if found(text, littleWords), found(text, #"短|縮|詰め|切ら|切り|カット|\b(shorter|cut|trim)"#) { return .longer }
            if found(text, #"^[^をは]{0,8}長く|\blonger\b"#) { return .shorter }
        }
        return nil
    }

    // MARK: 日本語

    /// 切る・消すことば(「〜ない」の前の形)
    private static let cutStems = "消さ|けさ|切ら|きら|削ら|けずら|外さ|はずさ|除か|省か|なくさ|無くさ|抜か|飛ばさ|とばさ|取ら|(?:カット|削除|省略)し"
    /// 変えることば
    private static let changeStems = "減らさ|増やさ|動かさ|落とさ|いじら|触ら|さわら|直さ|伸ばさ|延ばさ|変え|かえ|替え|換え|縮め|詰め|下げ|上げ"
        + "|(?:変更|編集|加工|修正|調整)し|[くに](?:は|も)?(?:し|なら)"
    /// 足すことば
    private static let addStems = "付け|つけ|入れ|いれ|載せ|のせ|加え|かけ|重ね|見せ|出さ|ださ|使わ|つかわ|流さ|足さ|鳴らさ|貼ら|映さ|写さ|(?:表示|追加|挿入|使用)し"

    private static let not = "(?:ない(?:で|よう|方|ほう|こと)|なくて|ぬよう)"
    /// 「切りすぎないで」「短くしすぎないで」
    private static let overNot = "(?:すぎ|過ぎ)\(not)"

    /// 「〜したくない」「〜しちゃだめ」の前の形
    private static let cutForms = "消し|切り|切っ|削り|削っ|外し|除き|省き|なくし|無くし|抜き|飛ばし|取り|取っ|カットし|削除し"
    private static let changeForms = "減らし|増やし|動かし|落とし|いじり|触り|直し|伸ばし|延ばし|変え|かえ|替え|換え|縮め|詰め|下げ|上げ|変更し|編集し|加工し|[くに](?:は|も)?し|[くに](?:は|も)?なり"
    private static let addForms = "付け|つけ|入れ|いれ|載せ|のせ|加え|かけ|重ね|見せ|出し|だし|使い|つかい|流し|足し|鳴らし|貼り|映し|写し|(?:表示|追加|挿入|使用)し"
    private static let dislike = "(?:たくない|ちゃ(?:だめ|ダメ|駄目|いや|嫌)|ては?(?:だめ|ダメ|駄目|いけない))"

    /// 作り方に関わるもの(場面の中身ではないもの)
    static let methodWords = "字幕|テロップ|キャプション|タイトル|題名|文字|テキスト|bgm|音楽|曲|効果音|音声|音量|音|色味|色|フィルター|明るさ|画質|画面|向き|サイズ|大きさ"
        + "|順番|並び|長さ|時間|尺|テンポ|スピード|速さ|速度|リズム|背景|モザイク|ぼかし|トランジション|切り替え|エフェクト|効果|スタンプ|ロゴ|雰囲気|スタイル|デザイン|フォント|位置|構成|内容"

    private static let leaveWords: String = {
        return "(?:\(cutStems)|\(changeStems))\(not)|(?:\(cutForms)|\(changeForms))\(overNot)"
            + "|(?:\(cutStems)|\(changeStems)|(?:カット|削除|変更|編集|加工)せ|[くに]せ)ず"
            + "|(?:\(cutForms)|\(changeForms))\(dislike)"
            + "|(?:消す|切る|削る|外す|変える|カットする)な(?:よ|$)"
            // 「短くするのはやめて」「変えるのはなしで」
            + "|(?:消す|切る|削る|外す|変える|替える|縮める|詰める|減らす|増やす|伸ばす|いじる|(?:カット|削除|変更|編集|[くに])する)の(?:は|を|も)?(?:やめ|なし|無し|禁止|だめ|ダメ|駄目|いや|嫌)"
            + "|\(kept)|^(?:この|その|今の|いまの|元の)まま"
    }()

    /// 「字幕はそのまま」「曲は残して」
    private static let kept = "(?:\(methodWords)|声|言い直し|撮り直し|言いよどみ|無言(?:の(?:所|ところ|部分))?|沈黙|(?<![時人期瞬])間)(?:は|を|も)?(?:全部|すべて|ぜんぶ|必ず|絶対に?|ちゃんと)?(?:(?:今|いま|元|もと)の)?(?:(?:その|この|の)?まま|残し|キープ|維持)"

    private static let withoutWords = "(?:\(addStems))\(not)|(?:\(addStems)|(?:表示|追加|挿入|使用)せ)ず|(?:\(addForms))\(dislike)"
        // 「曲を入れるのはやめて」「エフェクトをかけるのはなしで」
        + "|(?:付ける|つける|入れる|いれる|載せる|のせる|加える|かける|重ねる|見せる|出す|使う|流す|足す|鳴らす|貼る|映す|写す|(?:表示|追加|挿入|使用)する)の(?:は|を|も)?(?:やめ|なし|無し|禁止|だめ|ダメ|駄目|いや|嫌)"

    /// 「あまり短くしないで」「切りすぎないで」
    private static let littleWords = #"あまり|あんまり|そんなに|すぎ|過ぎ|\b(too )?much\b|\bdemasiado\b|\bmuito\b"#
    /// 「〜くしないで」「〜にしないで」のうち、アプリが勝手にはしないこと(「寂しくならないように」のような、できるか分からない頼みは含めない)
    static let leaveThings = "\(methodWords)|声|話|\(cutStems)|\(cutForms)|カットせ|削除せ|消す|切る|削る|外す|カットする|削除する|減ら|増や|動か|落と|いじ|触|さわ|直|伸ば|延ば|変え|かえ|替え|換え|縮め|詰め|下げ|上げ|変更|編集|加工|修正|調整"
        + "|短く|長く|明るく|暗く|大きく|小さく|速く|早く|遅く|濃く|薄く|縦に|横に|四角に|正方形に|白黒に|モノクロに|無音に|なしに|鮮やかに|派手に|地味に|別に|最初に|最後に|先に|気に|無理に|まま"
    /// 何を、と言っていない「切らないで」「短くしないで」「長さは変えないで」
    private static let wholeWords = "^(?:(?:動画|映像|全体|全部|何|なに|どこ|一つ|1つ|もう|これ以上|絶対に?|なるべく|できるだけ|勝手に|一切|まったく)(?:は|を|も)?)*"
        + "(?:\(cutStems)|\(cutForms)|短く|縮め|詰め|(?:カット|削除)せ|(?:消す|切る|削る|カットする|縮める|詰める)(?=の(?:は|を|も)?(?:やめ|なし|無し|禁止|だめ|ダメ|駄目|いや|嫌)))|^(?:長さ|時間|尺)(?:は|を|も)?(?:\(changeStems)|\(changeForms)|その|今の|いまの|元の)"

    /// 「途中で切らないで」のような、切り方の頼み
    static let mannerWords = "途中|中途半端|変な(?:所|ところ|とこ)で|いきなり|急に|雑に|無理に|ぶつ切り|ブツ切り"

    /// 「くしゃみは切らないで」の、切らないでほしいもの(切る・消すことばの前)
    static func keptObject(_ part: String) -> String? {
        let verbs = "(?:(?:\(cutStems))\(not)|(?:\(cutForms))(?:\(overNot)|\(dislike))|(?:\(cutStems)|(?:カット|削除)せ)ず|(?:消す|切る|削る|外す|カットする)な)"
        let before = "(?:は|を|も|だけは)?(?:全部|絶対に?|必ず|勝手に|なるべく|できるだけ|あまり|あんまり|もう|これ以上)*"
        guard let range = part.range(of: before + verbs, options: [.regularExpression, .caseInsensitive]) else { return nil }
        let object = part[..<range.lowerBound].trimmingCharacters(in: .whitespaces)
        return object.isEmpty ? nil : object
    }

    /// 続けて次の頼みを書くときの、「〜しないで」の切れ目(「字幕は消さないで短くして」「曲はそのままで短くして」)
    static let refusalEnd = "(?:(?:\(cutStems)|\(changeStems)|\(addStems))(?:ないで|ないようにして|ないように)"
        + "|(?:\(cutForms)|\(changeForms))(?:すぎ|過ぎ)(?:ないで|ないように)|\(kept)(?:で|にして)"
        + "|(?:\(cutStems)|\(changeStems)|\(addStems)|(?:カット|削除|変更|表示|追加)せ|[くに]せ)ずに?)"
        + #"(?=[^\s!?]{2})(?!くださ|下さ|ほし|欲し|もら|くれ|いただ|頂|お願|おね|ね(?!こ)|よ(?!く)|も(?!う|っと)|は(?!じめ)|の(?!んび)|に|し[てた]|い[いてらく]|お[いく]|済|す[むみ]|き[てた]|大丈夫|ok)"#

    // MARK: 英語・スペイン語・ポルトガル語

    private static let latinNot = #"\b(?:don't|dont|do not|not|never|without|no|nunca|sin|não|nao|sem)\s+"#
        + #"(?:(?:you|to|want|need|any|ever|please|quiero|quiera|quieras|que|me|se|lo|la|los|las|le|quero|queira|o|a|os|as)\s+){0,4}"#
    private static let latinCuts = #"remov\w*|cut|cuts|cutting|delet\w*|trim\w*|shorten\w*|drop\w*|skip\w*|quit\w*|cort\w*|elimin\w*|borr(?:es|e|en|ar)|acort\w*|recort\w*|tir[aeo]\w*|apag\w*|encurt\w*"#
    private static let latinChanges = #"chang\w*|touch\w*|cambi\w*|toqu\w*|mud(?:e|es|em|ar|a)|alter(?:e|es|em|ar|ing)?|mex(?:a|as|am|er)|troqu\w*|alargu?\w*|along(?:ar|ue|ues|uem)"#
        + #"|make (?:it|this|them|the \w+) (?:any |much )?(?:shorter|longer|faster|slower|brighter|darker|louder|quieter|smaller|bigger)"#

    private static let latinLeaveWords = latinNot + "(?:\(latinCuts)|\(latinChanges))" + #"\b"#
        + #"|\b(?:keep|leave|conserva|mantén|deja|mantenha|deixe)\s+(?:(?:the|my|all|el|la|los|las|o|a|os|as|mi|meu|minha)\s+){0,2}"# + latinThings
        + "|" + latinAsItIs
    private static let latinWithoutWords = latinNot
        + #"(?:add|adds|adding|use|uses|using|usar|usen|usem|put|putting|includ\w*|insert\w*|show|showing|play|playing|añad\w*|agreg\w*|pon(?:gas|ga|gan|er|ha|has|ham)|metas|inclu\w*|muestr\w*|adicion\w*|coloqu\w*|coloc\w*|mostr\w*)\b"#
        + #"|\b(?:don't|dont|do not) (?:want|need)\b(?! to| you)|\bno (?:quiero|necesito)\b(?! que)|\bnão (?:quero|preciso)\b(?! que)"#
    /// 「keep it as it is」「leave it alone」「déjalo así」「deixa assim」
    private static let latinAsItIs: String = #"\b(?:keep|leave)\s+(?:it|this|everything|the video)\s+(?:exactly\s+)?(?:as\s+(?:it\s+)?is|like\s+(?:this|that)|alone|the\s+same|unchanged)\b"#
        + #"|\bd[ée]j[ae]l[oa]\s+(?:así|como\s+está|igual)\b|\bdeix[ae]\s+(?:assim|como\s+está|igual)\b"#
    private static let latinWholeWords = "(?:" + latinNot + "(?:\(latinCuts)" + #"|make (?:it|this|the video) (?:any )?shorter)(?: (?:it|this|anything|any of it|the video|nada|el video|el vídeo|o vídeo))?"#
        + "|" + latinNot + #"(?:chang\w*|cambi\w*|mud\w*|alter\w*) (?:the length|la duración|a duração)|"# + latinAsItIs + #")(?: please| por favor)?$"#

    /// 作り方に関わるもの(「don't remove the captions」)
    private static let latinThings = #"(?:captions?|subtitles?|titles?|text|music|songs?|soundtrack|sound|audio|voices?|colou?rs?|look|filters?|order|length|duration|transitions?|pace|speed|size|format|background|volume"#
        + #"|subtítulos?|legendas?|títulos?|textos?|música|canción|sonido|voz|voces|color|colores|orden|ordem|duración|duração|velocidad|velocidade|ritmo|som|áudio|cor|cores|fondo|fundo|transiciones|transições)\b"#
    static let latinMethodWords = #"\b"# + latinThings + #"|\b(?:anything|everything|it|this|them|nada|todo|tudo)\b"#

    /// 「〜しないで」が入った文を、次の頼みの前で分ける所(「don't remove the captions but make it shorter」)
    static let latinJoint = #"\s+(?:but|pero|mas)\s+|\s+(?:and|y|e)\s+(?=(?:then|also|just|too (?:dark|bright|loud|quiet|slow|fast|short|long)|speed|slow down|shorten|make|add|cut|use|put|remove|change|keep|turn|trim|give|set|pon|añad|agreg|haz|cort|quit|usa|cambi|deja|coloqu|adicion|faça|tir|deix|troqu|mud)\w*\b)"#
}
