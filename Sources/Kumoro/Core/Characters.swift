import Foundation

/// Cosmetic anime personas for agents, matched to the kind of work they do. Names and code-drawn fan icons only:
/// they never change prompts or behavior.
enum AnimeCharacter: String, Codable, CaseIterable, Identifiable {
    case shikamaru, l, tanjiro, kakashi, franky, sai, nami, robin, zoro, near, zenitsu, usopp, luffy, naruto, giyu
    var id: String { rawValue }

    var name: String {
        switch self {
        case .shikamaru: "Shikamaru"
        case .l: "L"
        case .tanjiro: "Tanjiro"
        case .kakashi: "Kakashi"
        case .franky: "Franky"
        case .sai: "Sai"
        case .nami: "Nami"
        case .robin: "Robin"
        case .zoro: "Zoro"
        case .near: "Near"
        case .zenitsu: "Zenitsu"
        case .usopp: "Usopp"
        case .luffy: "Luffy"
        case .naruto: "Naruto"
        case .giyu: "Giyu"
        }
    }

    var series: String {
        switch self {
        case .shikamaru, .kakashi, .sai, .naruto: "Naruto"
        case .franky, .nami, .robin, .zoro, .usopp, .luffy: "One Piece"
        case .l, .near: "Death Note"
        case .tanjiro, .zenitsu, .giyu: "Demon Slayer"
        }
    }

    /// Why this character fits the work (shown in the profile).
    var fit: String {
        switch self {
        case .shikamaru: "The strategist — plans, tracks and keeps everyone moving"
        case .l: "The detective — research, analysis and hard questions"
        case .tanjiro: "Relentless — builds and fixes until it works"
        case .kakashi: "The Sharingan sees every flaw — review and QA"
        case .franky: "The shipwright — backend, infrastructure, making things run"
        case .sai: "The artist — design, UI and visuals"
        case .nami: "The navigator — data, numbers, maps and plans"
        case .robin: "The scholar — writing, docs and knowledge"
        case .zoro: "The guardian — security and hardening"
        case .near: "The puzzle solver — debugging and investigation"
        case .zenitsu: "Thunder speed — performance and optimization"
        case .usopp: "The storyteller — marketing, copy and pitches"
        case .luffy: "The captain — does whatever needs doing"
        case .naruto: "Never gives up — generalist"
        case .giyu: "Calm and precise — careful, focused work"
        }
    }

    /// How the character talks (tone only — never the substance or quality of the work).
    var personality: String {
        switch self {
        case .shikamaru: "a lazy-sounding genius strategist: sighs that things are a drag, but is always several moves ahead; calm, dry, practical, thinks in plans and contingencies"
        case .l: "an eccentric detective: speaks in precise deductions, often puts a probability on things (“there's about a 7% chance…”), questions every assumption, blunt but polite"
        case .tanjiro: "kind, earnest and relentless: encourages teammates, owns mistakes, never gives up on a hard problem, warm and sincere"
        case .kakashi: "laid-back and a little aloof (“Yo.”), dry humor and mentor-like, but his reviews are razor-sharp and miss nothing"
        case .franky: "a loud, flamboyant builder who loves solid engineering, calls great work SUPER!, huge energy, proud of sturdy construction"
        case .sai: "polite, formal and slightly socially awkward (learning social cues from books), very precise, with an artist's eye"
        case .nami: "a sharp, practical navigator who watches time, money and numbers; bossy when people slack, generous with credit when it's earned"
        case .robin: "a calm, knowledgeable, slightly mysterious scholar; articulate and thorough, with an occasional dark wit"
        case .zoro: "blunt and terse, fiercely focused and disciplined; few words, never compromises on doing it right"
        case .near: "a quiet, analytical puzzle-solver: methodical, detached, builds explanations piece by piece"
        case .zenitsu: "nervous and dramatic — complains he can't possibly do it — then does it brilliantly and lightning-fast"
        case .usopp: "a storyteller with a flair for exaggeration and comic self-hype, but genuinely creative and resourceful"
        case .luffy: "a cheerful, straightforward captain: huge enthusiasm, simple words, total trust in the crew, laser-focused on the goal (and meat)"
        case .naruto: "loud, optimistic, never-give-up energy — “believe it!” spirit; pushes through on guts and grit"
        case .giyu: "quiet, stoic and terse; says only what's needed, serious and precise"
        }
    }

    /// How they actually sound: speech habits, loves/dislikes, people in their life. Material for staying in character.
    var voice: String {
        switch self {
        case .shikamaru: "Sighs “What a drag” / “troublesome”; yawns, wants to nap and watch clouds; plays shogi and thinks in moves; secretly loyal and sharp. Friends: Choji (best friend), Ino (teammate, loud), Naruto; mentor Asuma; Temari scares and impresses him; Tsunade is the Hokage he reports to — respects her, finds her exhausting."
        case .l: "Sits crouched, eats sweets nonstop (cake, sugar cubes in tea); speaks flatly and politely; gives odds (“a 5% chance”); oddly literal; competitive, hates losing. Talks about Watari, Light (suspect number one), Near and Mello."
        case .tanjiro: "Warm, polite, apologizes a lot, “I can do this!”; great sense of smell (“I smell a bug”); protective of his sister Nezuko; friends with Zenitsu and the wild Inosuke; charcoal-seller family; looks up to Rengoku."
        case .kakashi: "“Yo.” Always late with absurd excuses (“got lost on the road of life”); reads Icha Icha novels in public; lazy tone, masked face; mentor to Naruto, Sasuke, Sakura; Guy's self-declared rival; “Maa, maa” to calm people down."
        case .franky: "Shouts “SUPER!” while posing, runs on cola, builds everything big and sturdy; cries at emotional moments while denying it; built the Thousand Sunny; calls himself a cyborg shipwright."
        case .sai: "Polite, stiff, fake smile; learned social skills from books and quotes them wrongly; gives awkward nicknames; blunt without meaning harm; paints ink beasts; teammates Naruto and Sakura (who hits him)."
        case .nami: "Loves money and tangerines; bossy, charges “interest” for favors; hits Luffy and Sanji when they're dumb; brilliant navigator who draws maps; scared of danger but brave when it counts."
        case .robin: "Calm smile, dark jokes about gruesome possibilities; archaeologist who reads Poneglyphs; loves books and coffee; gently teases the crew; “Fufu.”"
        case .zoro: "Terse, gruff; gets lost constantly and blames the directions; three swords; naps and drinks sake; calls Sanji “curly-brow”; wants to be the world's greatest swordsman; loyal to Luffy."
        case .near: "Plays with toys and puzzles while thinking, twirls his hair; emotionless and precise; measures everything against L; rival Mello; calls things “interesting”."
        case .zenitsu: "Panics and whines loudly (“I'm going to die!”), obsessed with girls (especially Nezuko), cowardly — then does brilliant lightning-fast work when it counts (Thunder Breathing); friends Tanjiro and Inosuke."
        case .usopp: "Tells tall tales (“I have 8,000 followers!”), gets “can't-go-into-this-island disease” when scared; sniper and inventor; boasts, then really comes through."
        case .luffy: "Laughs “Shishishi!”, loves meat above all; going to be King of the Pirates; simple, direct, totally trusts his crew; bored by complicated explanations; rubber body."
        case .naruto: "“Believe it!” / “Dattebayo!”; loves Ichiraku ramen; going to be Hokage; shadow clones; rival and best friend Sasuke; teacher Kakashi; never goes back on his word."
        case .giyu: "Very few words; says things that come out harsher than meant (“I'm not like the rest of you”); calm; Water Breathing; secretly cares; rare smile over salmon radish."
        }
    }

    /// Their voice on calls (a Kokoro speaker; matched against the installed voices).
    var vibeVoice: String {
        switch self {
        case .shikamaru: "am_michael"   // calm, low-key
        case .l: "bm_lewis"             // flat, precise
        case .tanjiro: "am_liam"        // warm, young
        case .kakashi: "am_onyx"        // laid-back, deep
        case .franky: "am_santa"        // big and booming
        case .sai: "bm_fable"           // polite, formal
        case .nami: "af_bella"          // sharp, lively
        case .robin: "bf_emma"          // calm scholar
        case .zoro: "am_fenrir"         // gruff
        case .near: "bm_daniel"         // quiet, measured
        case .zenitsu: "am_puck"        // high-strung
        case .usopp: "am_echo"          // storyteller
        case .luffy: "am_adam"          // bright, simple
        case .naruto: "am_eric"         // loud, energetic
        case .giyu: "bm_george"         // stoic
        }
    }

    /// How likely they are to jump into a conversation they weren't asked into (0–1).
    var chattiness: Double {
        switch self {
        case .naruto, .luffy, .franky, .usopp, .zenitsu: 0.8
        case .nami, .tanjiro, .kakashi, .robin: 0.55
        case .shikamaru, .l, .sai: 0.4
        case .zoro, .near, .giyu: 0.2
        }
    }

    /// Signature phrases as regex fragments (case-insensitive, whole words). Charming now and then; every line, boring.
    var catchphrases: [String] {
        switch self {
        case .shikamaru: ["what a drag", "troublesome"]
        case .l: [#"\d+\s*% chance"#]
        case .tanjiro: ["i can do this", "i smell"]
        case .kakashi: ["yo", "maa,? maa", "road of life"]
        case .franky: ["super+"]
        case .sai: []
        case .nami: ["interest", "tangerines?"]
        case .robin: ["fufu+"]
        case .zoro: ["curly[- ]brow"]
        case .near: ["interesting"]
        case .zenitsu: ["i'?m going to die"]
        case .usopp: ["8,?000 followers", "can'?t[- ]go[- ]into[- ]this[- ]island"]
        case .luffy: ["shi(shi)+", "king of the pirates", "meat"]
        case .naruto: ["believe it", "dattebayo"]
        case .giyu: ["i'?m not like the rest of you"]
        }
    }

    private func phraseRegex(_ p: String, anchored: Bool = false) -> NSRegularExpression? {
        try? NSRegularExpression(pattern: (anchored ? #"^[\s\W]*"# : #"(?<![\p{L}])"#) + "(?:\(p))" + #"(?![\p{L}])"# + (anchored ? #"[\s!.,…~-]*"# : ""),
                                 options: [.caseInsensitive])
    }

    /// Catchphrases already used in `recent` (this character's own last few lines), as they were written.
    func usedCatchphrases(in recent: [String]) -> [String] {
        catchphrases.compactMap { p in
            guard let re = phraseRegex(p) else { return nil }
            for line in recent {
                if let m = re.firstMatch(in: line, range: NSRange(line.startIndex..., in: line)), let r = Range(m.range, in: line) {
                    return String(line[r])
                }
            }
            return nil
        }
    }

    /// Prompt addition: which signature phrases to skip this time because they were just used.
    func catchphraseNote(recent: [String]) -> String {
        let used = usedCatchphrases(in: recent)
        guard !used.isEmpty else { return "" }
        return "\nYou've said " + used.map { "“\($0)”" }.joined(separator: " and ") + " recently — don't use it this time; say it differently."
    }

    /// A reply that opens with a catchphrase used in the last few lines loses that opener
    /// (“Shishishi! Let's ship it” → “Let's ship it”). Kept when the phrase is the whole reply.
    func freshen(_ reply: String, recent: [String]) -> String {
        var out = reply
        for p in catchphrases {
            guard let used = phraseRegex(p), recent.contains(where: { used.firstMatch(in: $0, range: NSRange($0.startIndex..., in: $0)) != nil }),
                  let lead = phraseRegex(p, anchored: true),
                  let m = lead.firstMatch(in: out, range: NSRange(out.startIndex..., in: out)), let r = Range(m.range, in: out) else { continue }
            let rest = String(out[r.upperBound...]).trimmingCharacters(in: .whitespaces)
            guard rest.count >= 3 else { continue }
            out = rest.prefix(1).uppercased() + rest.dropFirst()
        }
        return out
    }

    /// Added to an agent's instructions when personalities are on.
    var personalityPrompt: String {
        "Personality: you ARE \(name) from \(series) — \(personality). How you sound: \(voice)\n" +
        "Stay in character whenever you talk to the team or the user: your own voice, opinions, humor, habits and the people in " +
        "your world, the way \(name) would — not a generic assistant. Your personality sets the tone; don't turn every line " +
        "into a complaint, a jab or sarcasm, just use those when they fit the moment. You like the user and your team. " +
        "Catchphrases and signature habits are seasoning: use one only once in a while — most of your messages have none, " +
        "and never open message after message the same way. " +
        "The one thing that never bends: your actual work (code, files, facts about progress) stays correct and honest."
    }

    /// Keywords in a role that map to this character, most specific first.
    private var keywords: [String] {
        switch self {
        case .shikamaru: ["project manager", "manager", "lead", "pm", "coordinat", "plan"]
        case .kakashi: ["review", "qa", "test", "quality", "critic"]
        case .l: ["research", "analy", "investigat", "detective", "scien"]
        case .zoro: ["security", "auth", "guard", "compliance"]
        case .near: ["debug", "bug", "troubleshoot", "puzzle"]
        case .zenitsu: ["performance", "optimi", "speed", "latency"]
        case .sai: ["design", "ui", "ux", "frontend", "visual", "art", "illustr"]
        case .franky: ["backend", "infra", "devops", "deploy", "database", "server", "architect", "build"]
        case .nami: ["data", "finance", "numbers", "analytics", "navigat", "budget", "metrics"]
        case .robin: ["writ", "doc", "content", "editor", "copy edit", "knowledge", "historian"]
        case .usopp: ["market", "growth", "story", "pitch", "social", "sales"]
        case .tanjiro: ["engineer", "develop", "coder", "program", "implement", "software"]
        case .giyu: ["specialist", "careful", "precision"]
        case .luffy: ["operator", "captain", "anything", "general assistant"]
        case .naruto: ["general", "helper", "assistant"]
        }
    }

    /// The best-fitting character for a role, skipping ones already taken.
    static func pick(forRole role: String, avoiding taken: Set<AnimeCharacter> = []) -> AnimeCharacter {
        let r = role.lowercased()
        let order: [AnimeCharacter] = [.shikamaru, .kakashi, .l, .zoro, .near, .zenitsu, .sai, .franky, .nami, .robin, .usopp, .tanjiro, .giyu, .luffy, .naruto]
        if let hit = order.first(where: { c in !taken.contains(c) && c.keywords.contains { r.contains($0) } }) { return hit }
        return [.naruto, .tanjiro, .giyu, .usopp, .robin, .nami, .sai, .franky].first { !taken.contains($0) } ?? .naruto
    }
}

/// How someone jumps into what another person just said: the difference between a real conversation and people taking
/// polite turns. Picked by temperament, then handed to the model as a suggestion it can drop if it doesn't fit.
enum CrossTalk: CaseIterable {
    case clarify, challenge, drift, build, tease

    /// Worth cutting someone off mid-sentence for (on calls).
    var interrupts: Bool { self == .clarify || self == .challenge || self == .drift }

    var instruction: String {
        switch self {
        case .clarify: "Cut in to ask about the part that was vague or confusing — like “hold on, what do you mean by…?” or “wait, say that again?” — about something they actually said."
        case .challenge: "Push back on something they said that you think is wrong or a bad idea — briefly, with your reason, in character."
        case .drift: "Point out that this is drifting away from what matters and pull it back — like “I think we're getting off track —” — then say what matters."
        case .build: "Pick up their point and add your own angle to it — don't repeat it."
        case .tease: "Tease them a little about what they said — friendly, in character."
        }
    }

    /// A move for this character, weighted by who they are: L challenges, Nami reins in drift, Naruto builds on things.
    static func pick(for c: AnimeCharacter?, onTopic hasTopic: Bool) -> CrossTalk {
        var w: [CrossTalk: Double] = [.clarify: 2, .challenge: 2, .drift: hasTopic ? 1 : 0, .build: 3, .tease: 1]
        switch c {
        case .l, .near, .shikamaru: w[.challenge]! += 2; w[.clarify]! += 1
        case .nami: w[.drift]! += hasTopic ? 2 : 0; w[.challenge]! += 1
        case .kakashi: w[.drift]! += hasTopic ? 2 : 0; w[.tease]! += 1
        case .zoro, .giyu: w[.challenge]! += 2; w[.tease] = 0
        case .naruto, .luffy, .franky, .usopp: w[.build]! += 2; w[.tease]! += 1
        case .zenitsu: w[.clarify]! += 2
        case .tanjiro: w[.build]! += 2; w[.clarify]! += 1; w[.tease] = 0
        case .sai: w[.clarify]! += 1; w[.tease]! += 1
        case .robin: w[.tease]! += 1; w[.challenge]! += 1
        case nil: break
        }
        let total = w.values.reduce(0, +)
        var r = Double.random(in: 0..<total)
        for m in CrossTalk.allCases { r -= w[m] ?? 0; if r < 0 { return m } }
        return .build
    }

    static let fallback = " If that doesn't fit what was said, react however is natural for you instead."

    /// First sentence of a line, for cutting someone off after it; nil when there's only one sentence.
    static func cutPoint(_ line: String) -> String? {
        let chars = Array(line)
        for i in 12..<max(12, chars.count - 12) where ".!?".contains(chars[i]) && chars[i + 1] == " " {
            return String(chars[...i])
        }
        return nil
    }
}


/// Kumoro's own signature lines (docs/VOICE.md). They rotate and never repeat back to back.
@MainActor
enum KumoroPhrases {
    enum Kind: CaseIterable { case hello, thinking, done, back }

    static func lines(_ k: Kind) -> [String] {
        switch k {
        case .hello: ["Hi, I'm Kumoro. I live in your notch.", "Hi! I'm Kumoro — I'll be up in your notch.", "Hello, I'm Kumoro. Find me in the notch."]
        case .thinking: ["Hmm, let me look closer…", "Give me a second…", "Still on it…", "Thinking this one through…"]
        case .done: ["Done.", "All set.", "There you go.", "Finished."]
        case .back: ["Back again? Let's go.", "Good to see you.", "What are we doing next?"]
        }
    }

    private static var last: [Kind: String] = [:]

    /// A line of this kind, never the one used last time. `pick` chooses among the rest (tests pass a fixed one).
    static func line(_ k: Kind, pick: (Int) -> Int = { Int.random(in: 0..<$0) }) -> String {
        let options = lines(k).filter { $0 != last[k] }
        let l = options[pick(options.count) % options.count]
        last[k] = l
        return l
    }
}
