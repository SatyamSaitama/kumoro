import Foundation

/// How one lesson, drawing or tour looks: the sheet it's on (nil: straight over the screen) and the pen.
///
/// Who decides, most important first: what you asked for ("in pencil", "on graph paper"), what you picked in Settings,
/// what the model picked for the topic, and last a plain topic rule, so a model that says nothing doesn't get the same
/// sheet every time. Only the look depends on any of this, never what Kumoro does.
struct KumoroLessonStyle: Equatable {
    var paper: KumoroPaper?
    var ink: DrawingStyle

    /// A paper, a pen, both or neither.
    struct Picks: Equatable {
        var paper: KumoroPaper?
        var ink: DrawingStyle?
        init(paper: KumoroPaper? = nil, ink: DrawingStyle? = nil) { self.paper = paper; self.ink = ink }
    }

    /// Where it will be drawn.
    enum Surface {
        /// A lesson or a live drawing: always on a sheet.
        case sheet
        /// A picture: on a sheet if it was given one (or a pen that needs one), else over the screen.
        case picture
        /// Marks on what's on screen, or a drawing going onto a whiteboard: never covered by a sheet.
        case screen
    }

    // MARK: choosing

    static func choose(goal: String, surface: Surface, model: Picks = Picks(), saved: Picks = Picks(), teaching: Bool = false,
                       last: (goal: String, style: KumoroLessonStyle)? = nil) -> KumoroLessonStyle {
        let asked = request(in: goal)
        let same = last.map { isSame($0.goal, goal) } ?? false
        // "…in a different style": whatever it was, not that again.
        let refused = same && asked.wantsChange ? last?.style : nil
        func allowed(_ p: KumoroPaper) -> Bool { !asked.notPapers.contains(p) && p != refused?.paper }
        func allowed(_ i: DrawingStyle) -> Bool { !asked.notInks.contains(i) && i != refused?.ink }

        // Yours: used as given, even together with something that wouldn't normally go with it. A saved paper is for
        // lessons, so it doesn't put every picture on a sheet.
        var paper = asked.picks.paper ?? (surface == .sheet ? saved.paper.flatMap { allowed($0) ? $0 : nil } : nil)
        var ink = asked.picks.ink ?? saved.ink.flatMap { allowed($0) ? $0 : nil }
        if surface == .screen, asked.picks.paper == nil { paper = nil }

        // The model's, where you left it open and it goes with what's already settled.
        if surface != .screen, paper == nil, let p = model.paper, allowed(p), ink.map({ suits(p, $0) }) ?? true { paper = p }
        if ink == nil, let i = model.ink, teaching || paper != nil || ![.classic, .signature].contains(i), allowed(i), paper.map({ suits($0, i) }) ?? true { ink = i }

        // The same request again, or corrected midway, keeps its look apart from what just changed.
        if same, refused == nil, let was = last?.style {
            if surface == .sheet, paper == nil, let sheet = was.paper, ink.map({ suits(sheet, $0) }) ?? true { paper = sheet }
            if ink == nil, paper.map({ suits($0, was.ink) }) ?? (surface != .sheet) { ink = was.ink }
        }

        // Drawn straight over your apps it's the same chalk as an answer, unless you asked for something else.
        if !teaching, paper == nil, surface != .sheet, asked.picks.ink == nil, saved.ink.map({ !allowed($0) }) ?? true, allowed(.chalk),
           surface == .screen || ink == nil || ink == .chalk && last?.style.paper == nil {
            return KumoroLessonStyle(paper: nil, ink: .chalk)
        }

        // The rule, for whatever is still open.
        let previous = same ? nil : last?.style
        let subject = topic(of: goal)
        // Pencil, chalk and fineliner are made for paper, so a picture in one gets a sheet too.
        guard surface == .sheet || paper != nil || surface == .picture && ink?.isDry == true else {
            let pens = subject.pens.filter { allowed($0) }
            return KumoroLessonStyle(paper: nil, ink: ink ?? pens.first { $0 != previous?.ink } ?? pens.first ?? .signature)
        }
        if let paper, let ink { return KumoroLessonStyle(paper: paper, ink: ink) }
        let looks = subject.looks(for: goal).filter {
            (paper == nil ? allowed($0.0) : $0.0 == paper) && (ink == nil ? allowed($0.1) : $0.1 == ink)
        }
        if let hit = looks.first(where: { $0.0 != previous?.paper }) ?? (paper != nil ? looks.first : nil) {
            return KumoroLessonStyle(paper: hit.0, ink: hit.1)
        }
        // Nothing in the topic's list goes with what's settled: the nearest thing that does.
        if let paper { return KumoroLessonStyle(paper: paper, ink: pens(for: paper).first { allowed($0) } ?? .signature) }
        let settled = ink ?? .fineliner
        let sheets = (homes(of: settled) + KumoroPaper.allCases).filter { allowed($0) && suits($0, settled) }
        return KumoroLessonStyle(paper: sheets.first { $0 != previous?.paper } ?? sheets.first ?? .plain, ink: settled)
    }

    /// Whether a pen belongs on a paper. Graphite doesn't show on a blackboard, and chalk only shows on one.
    static func suits(_ paper: KumoroPaper, _ ink: DrawingStyle) -> Bool {
        switch ink {
        case .pencil: !paper.isDark
        case .chalk: paper.isDark
        case .fineliner: paper != .chalkboard
        case .signature, .classic, .sketchbook, .studio: true
        }
    }

    /// The papers a pen is most at home on.
    static func homes(of ink: DrawingStyle) -> [KumoroPaper] {
        switch ink {
        case .pencil: [.sketchpad, .plain, .kraft]
        case .chalk: [.chalkboard, .blueprint]
        case .fineliner: [.grid, .ruled, .blueprint, .plain]
        case .sketchbook: [.dots, .kraft, .plain]
        case .studio: [.dots, .plain, .grid]
        case .signature: [.chalkboard, .plain, .blueprint]
        case .classic: [.plain, .ruled, .dots]
        }
    }

    /// The pens a paper is usually drawn on with.
    static func pens(for paper: KumoroPaper) -> [DrawingStyle] {
        switch paper {
        case .ruled, .blueprint: [.fineliner, .classic]
        case .grid: [.fineliner, .pencil]
        case .dots: [.studio, .sketchbook]
        case .plain, .kraft: [.sketchbook, .pencil]
        case .sketchpad: [.pencil, .sketchbook]
        case .chalkboard: [.chalk, .signature]
        }
    }

    /// The same request, or that request with something added while it ran.
    static func isSame(_ before: String, _ now: String) -> Bool {
        let a = before.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let b = now.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return a == b || !a.isEmpty && b.hasPrefix(a + " — then")
    }

    // MARK: what you asked for

    struct Request: Equatable {
        var picks = Picks()
        var notPapers: Set<KumoroPaper> = []
        var notInks: Set<DrawingStyle> = []
        /// "…in another style": no name for it, just not the last one.
        var wantsChange = false
    }

    private static let paperWords: [(KumoroPaper, String)] = [
        (.grid, #"(?:graph|grid|squared|millimet(?:er|re))"#), (.dots, #"(?:dot(?:ted)?[ -]grid|dotted|bullet journal)"#),
        (.ruled, #"(?:ruled|lined|notebook)"#), (.plain, #"(?:plain|blank|white|ivory)"#), (.kraft, #"(?:kraft|brown|parchment)"#),
        (.sketchpad, #"(?:sketch ?book|sketch ?pad|sketch|drawing)"#),
    ]
    private static let inkWords: [(DrawingStyle, String)] = [
        (.pencil, #"(?:graphite|(?:colou?red )?pencils?)"#), (.chalk, #"(?:colou?red )?chalks?"#),
        (.fineliner, #"(?:fine ?liner|technical pen|ball ?point(?: pen)?|biro|fountain pen|pen(?: and ink)?)"#),
        (.sketchbook, #"(?:markers?|felt[ -]tips?|taped notes)"#), (.signature, #"(?:signature ink|glowing (?:pen|ink))"#),
    ]

    /// The paper and pen named in a request, when they're named as the way to draw it: "in pencil", "on graph paper",
    /// "blueprint style". "Explain how pencils are made" names a pencil and asks for nothing. The last mention wins, so a
    /// correction said halfway through does too.
    static func request(in goal: String) -> Request {
        let t = goal.lowercased().replacingOccurrences(of: "’", with: "'")
        var out = Request()
        var paperAt = -1, inkAt = -1
        let how = #"\b(?:in|on|onto|with|using|use|as|like|to)\s+(?:an? |the |some |my )?"#
        let look = #"[ -](?:style|styled|look|sketch|sketches|drawing|drawings|illustration|version)\b"#
        func each(_ pattern: String, _ found: (Int, Bool) -> Void) {
            guard let re = try? NSRegularExpression(pattern: pattern) else { return }
            let ns = t as NSString
            for m in re.matches(in: t, range: NSRange(location: 0, length: ns.length)) {
                let before = ns.substring(with: NSRange(location: max(0, m.range.location - 24), length: min(24, m.range.location)))
                let refused = before.range(of: #"\b(?:not|no|don't|dont|do not|never|without|instead of|rather than|stop|avoid)(?: (?:use|using|draw|drawn|it|that|this|any|the|a|an|duct|washi))*\s*$"#,
                                           options: .regularExpression) != nil
                found(m.range.location, refused)
            }
        }
        func paper(_ p: KumoroPaper, _ pattern: String) {
            each(pattern) { at, no in
                if no { out.notPapers.insert(p) } else if at >= paperAt { paperAt = at; out.picks.paper = p }
            }
        }
        func ink(_ i: DrawingStyle, _ pattern: String) {
            each(pattern) { at, no in
                if no { out.notInks.insert(i) } else if at >= inkAt { inkAt = at; out.picks.ink = i }
            }
        }
        for (p, w) in paperWords {
            // "White paper" and "drawing paper" are also things to read about, so those need the "on".
            paper(p, how + w + #"(?: |-)?(?:paper|page|sheet)\b"#)
            if p != .plain, p != .sketchpad, p != .kraft { paper(p, #"\b"# + w + #"[ -]paper"# + look) }
            each(#"\b(?:not|no|without)\s+(?:any )?"# + w + #"[ -]?paper\b"#) { _, _ in out.notPapers.insert(p) }
        }
        paper(.sketchpad, #"\b(?:in|on|like|from)\s+(?:an? |the |my )?(?:artist's |illustrator's )?sketch ?(?:book|pad)\b"#)
        paper(.ruled, #"\b(?:in|on|like)\s+(?:an? |the |my )?notebook\b"#)
        paper(.blueprint, #"\b(?:in|on|as|like)\s+(?:an? |the )?(?:\w+ )?blueprints?(?:[ -]paper)?\b(?! (?:for|of) )|\bblueprint(?:[ -]paper)?"# + look)
        paper(.chalkboard, #"\b(?:on|like|as)\s+(?:an? |the )?(?:chalk|black) ?board\b|\b(?:chalk|black) ?board"# + look)
        for (i, w) in inkWords {
            ink(i, how + w + #"(?![\w-]|\s+(?:and|or)?\s*paper)"#)
            ink(i, #"\b"# + w + look)
            each(#"\b(?:not|no|without)\s+(?:any |a )?"# + w + #"\b"#) { _, _ in out.notInks.insert(i) }
        }
        // These are style names first, so they only count as one.
        for (i, w) in [(DrawingStyle.studio, "studio"), (.classic, "classic"), (.signature, "signature"), (.sketchbook, "sketch ?book")] {
            ink(i, #"\b"# + w + #"[ -](?:style|look|ink|pen)\b"#)
        }
        each(#"\btape\b|\btaped\b"#) { _, no in if no { out.notInks.insert(.sketchbook); out.notPapers.insert(.dots) } }
        // Only the newest words: an earlier "another style" was already dealt with.
        let newest = t.components(separatedBy: " — then ").last ?? t
        out.wantsChange = newest.range(of: #"\b(?:different|another|new|change (?:the|your)|switch (?:the|your)|other) (?:kind of |type of )?(?:drawing |teaching )?(?:style|look|paper|pen|ink)\b"#,
                                  options: .regularExpression) != nil
        // The latest word on a style: "in pencil … no, not in pencil" is a refusal, "not chalk … ok, chalk" isn't.
        if let p = out.picks.paper { out.notPapers.remove(p) }
        if let i = out.picks.ink { out.notInks.remove(i) }
        return out
    }

    // MARK: the topic rule

    enum Topic: String, CaseIterable {
        case living, machines, maths, computing, science, stories, steps, general

        /// The sheets and pens that suit it, best first. Neighbours differ, so two lessons in a row never look the same.
        var looks: [(KumoroPaper, DrawingStyle)] {
            switch self {
            case .living: [(.sketchpad, .pencil), (.plain, .pencil), (.kraft, .pencil)]
            case .machines: [(.blueprint, .fineliner), (.grid, .pencil), (.sketchpad, .pencil)]
            case .maths: [(.grid, .fineliner), (.chalkboard, .chalk), (.ruled, .fineliner)]
            case .computing: [(.dots, .studio), (.blueprint, .fineliner), (.grid, .fineliner)]
            case .science: [(.chalkboard, .chalk), (.grid, .fineliner), (.plain, .pencil)]
            case .stories: [(.kraft, .sketchbook), (.sketchpad, .pencil), (.plain, .sketchbook)]
            case .steps: [(.ruled, .fineliner), (.dots, .sketchbook), (.kraft, .sketchbook)]
            case .general: [(.chalkboard, .chalk), (.sketchpad, .pencil), (.ruled, .fineliner), (.plain, .sketchbook), (.dots, .studio)]
            }
        }

        /// A request that fits no topic starts somewhere different depending on its words, and in the same place each time.
        func looks(for goal: String) -> [(KumoroPaper, DrawingStyle)] {
            guard self == .general else { return looks }
            // FNV-1a: Swift's own hash changes every launch.
            let hash = goal.lowercased().utf8.reduce(UInt64(0xcbf2_9ce4_8422_2325)) { ($0 ^ UInt64($1)) &* 0x100_0000_01b3 }
            let k = Int(hash % UInt64(looks.count))
            return Array(looks[k...] + looks[..<k])
        }

        /// Pens for drawing straight over the screen, where there's no paper to suit.
        var pens: [DrawingStyle] {
            switch self {
            case .living, .stories, .general: [.sketchbook, .signature]
            case .machines, .computing, .steps: [.studio, .sketchbook]
            case .maths, .science: [.signature, .studio]
            }
        }

        fileprivate var words: Set<String> {
            switch self {
            case .living: ["heart", "lung", "brain", "kidney", "liver", "stomach", "organ", "muscle", "bone", "skeleton", "skull", "cell", "neuron",
                           "dna", "blood", "body", "eye", "ear", "skin", "hand", "face", "anatomy", "biology", "animal", "cat", "dog", "bird", "fish",
                           "horse", "insect", "bee", "butterfly", "whale", "plant", "leaf", "leave", "flower", "tree", "root", "seed", "photosynthesis",
                           "nature", "species", "evolution", "virus", "bacteria", "immune", "digestion", "digestive", "lungs", "spine", "tooth", "teeth",
                           "mushroom", "frog", "portrait", "breathing", "breathe", "mitosis"]
            case .machines: ["engine", "motor", "gear", "gearbox", "piston", "turbine", "machine", "car", "bike", "bicycle", "train", "plane", "aircraft",
                             "airplane", "helicopter", "rocket", "ship", "submarine", "bridge", "building", "house", "tower", "architecture", "crane",
                             "pump", "valve", "clutch", "brake", "transmission", "robot", "drone", "watch", "lock", "elevator", "lift", "mechanism",
                             "mechanical", "engineering", "construction", "skyscraper", "dam", "fridge", "refrigerator", "camera", "telescope", "printer",
                             "suspension", "wheel", "lever", "pulley", "hydraulic", "speaker"]
            case .maths: ["math", "maths", "mathematics", "algebra", "equation", "calculus", "derivative", "integral", "geometry", "triangle", "circle",
                          "pythagoras", "pythagorean", "trigonometry", "sine", "cosine", "probability", "statistics", "statistic", "matrix", "vector",
                          "fraction", "percentage", "percent", "logarithm", "exponential", "function", "slope", "graph", "chart", "data", "average", "median",
                          "distribution", "regression", "interest", "compound", "inflation", "budget", "number", "prime", "ratio", "bayes", "theorem"]
            case .computing: ["api", "dns", "http", "https", "network", "internet", "server", "database", "sql", "code", "coding", "algorithm", "program",
                              "programming", "software", "app", "website", "web", "browser", "transformer", "neural", "ai", "llm", "token", "embedding",
                              "encryption", "git", "cloud", "cache", "compiler", "recursion", "hash", "blockchain", "bitcoin", "cpu", "gpu", "computer",
                              "kubernetes", "docker", "microservice", "frontend", "backend", "signup", "login", "startup", "product", "marketing", "funnel",
                              "excel", "spreadsheet", "attention"]
            case .science: ["physics", "gravity", "force", "atom", "atomic", "quantum", "electricity", "electric", "electron", "magnet", "magnetic", "light",
                            "energy", "chemistry", "chemical", "molecule", "reaction", "relativity", "planet", "orbit", "solar", "star", "moon", "sun",
                            "space", "galaxy", "weather", "climate", "rain", "tide", "wave", "sound", "volcano", "earthquake", "tectonic", "water", "season",
                            "eclipse", "heat", "entropy", "friction", "momentum", "velocity", "acceleration", "nuclear", "radiation", "tornado", "science"]
            case .stories: ["history", "war", "empire", "revolution", "roman", "rome", "greek", "egypt", "egyptian", "medieval", "king", "queen", "ancient",
                            "novel", "story", "stories", "poem", "poetry", "myth", "mythology", "religion", "philosophy", "art", "painting", "music", "culture",
                            "map", "country", "colonial", "independence", "civilization", "civilisation", "shakespeare", "renaissance", "pirate", "viking",
                            "language", "grammar", "literature", "character", "plot", "ww2", "ww1", "trade"]
            case .steps: ["step", "recipe", "cook", "cooking", "bake", "baking", "bread", "coffee", "checklist", "plan", "planning", "routine", "habit",
                          "guide", "process", "flowchart", "instruction", "schedule", "study", "exam", "revision", "essay", "interview", "productivity",
                          "agenda", "todo", "workout", "exercise", "knit", "fold", "origami", "chess", "rule", "tax", "contract", "law"]
            case .general: []
            }
        }
    }

    /// What a request is mostly about, by counting its words. Ties go to the earlier topic, "general" when none match.
    static func topic(of goal: String) -> Topic {
        let words = goal.lowercased().split { !$0.isLetter && !$0.isNumber }.map(String.init)
        var best = Topic.general, most = 0
        for topic in Topic.allCases {
            let known = topic.words
            let hits = words.filter { w in
                known.contains(w) || w.count > 3 && w.hasSuffix("s") && known.contains(String(w.dropLast()))
                    || w.count > 5 && w.hasSuffix("es") && known.contains(String(w.dropLast(2)))
            }.count
            if hits > most { best = topic; most = hits }
        }
        return best
    }

    // MARK: talking to the model

    /// The paper and pen words after "m lesson": any order, filler words and near names allowed. Nil when one of them
    /// isn't a paper or a pen, so a made-up style is still an error instead of being silently dropped.
    static func parse(_ words: [String]) -> Picks? {
        var out = Picks()
        let filler: Set<String> = ["paper", "ink", "pen", "on", "in", "with", "and", "a", "an", "the", "style", "page", "model"]
        for w in words {
            if let ink = DrawingStyle.named(w) {
                if out.ink == nil { out.ink = ink; continue }
                // "sketchbook pencil": both are pens here, but only one of them is also a kind of page.
                guard out.paper == nil, ink == .sketchbook || out.ink == .sketchbook else { return nil }
                out.paper = .sketchpad
                if out.ink == .sketchbook { out.ink = ink }
            } else if let paper = KumoroPaper.named(w) {
                guard out.paper == nil else { return nil }
                out.paper = paper
            } else if !filler.contains(w) { return nil }
        }
        return out
    }

    /// What the model is told when it picks what to make. It used to say only "optional paper/ink", with no names to pick
    /// from, so it never picked. `settled`: you chose both in Settings, so there's nothing left to choose.
    static func choices(last: KumoroLessonStyle?, settled: Bool, lines: Bool = true) -> String {
        guard !settled else { return "" }
        let before = last.map { " The last one was \([$0.paper?.rawValue, $0.ink.rawValue].compactMap { $0 }.joined(separator: " ")): make this look different unless they want that again." } ?? ""
        return """

        Then name a paper and a pen that suit the topic, or what the user asked for: sketchpad pencil (body, nature), \
        blueprint fineliner (machines, buildings), grid fineliner (maths, data), chalkboard chalk (science), ruled fineliner \
        (steps, notes), kraft sketchbook (history, stories), dots studio (software, business). Also plain paper, and the pens \
        signature and classic. Mix freely. \(lines ? "Example: m lesson blueprint fineliner." : #"Example: "output":"lesson","paper":"blueprint","ink":"fineliner"."#) \
        With a paper, a drawing goes on a sheet; without one, over the screen. Tours and tutorials take only a pen.\(before)
        """
    }

    /// The sheet and pen, for the artist who draws on it.
    var artistNote: String {
        guard let paper else { return "" }
        let sheet = switch paper {
        case .ruled: "a ruled notebook page"
        case .dots: "dot grid paper"
        case .grid: "graph paper: line axes, bars and boxes up with its squares (about 18 units each)"
        case .plain: "a plain ivory sheet"
        case .kraft: "brown kraft paper"
        case .sketchpad: "a page from an artist's sketchbook"
        case .blueprint: "a dark blue blueprint sheet with a border"
        case .chalkboard: "a dark green chalkboard"
        }
        let hand = switch ink {
        case .pencil: "Graphite pencil. Draw it like a study from life: light, connected outlines, then shading. Every fill becomes pencil strokes, and a dark fill (#1e1e1e) is cross-hatched, so give each form a shadow side. Use #1e1e1e for almost everything and one colour for what matters most."
        case .chalk: "Chalk. Few, bold, simple shapes with stroke-width 4 to 6; big labels; colour only to tell parts apart."
        case .fineliner where paper == .blueprint: "A technical drawing in thin lines (stroke-width 2 or 3): front, side or cut-away views, dashed centre lines, dimension lines with arrows at both ends, and labels joined to parts by thin leader lines."
        case .fineliner: "A fine technical pen: thin, exact lines (stroke-width 2 or 3), straight edges, sparing fills."
        case .sketchbook: "Marker, gone over twice. Fills become hatching, and each label sits on its own small paper note, so leave room for it."
        case .studio: "A clean diagram: rounded boxes, even lines, soft fills. Each label sits on a chip of its own colour, so leave room for it."
        case .signature: "A soft glowing pen: flowing lines, few fills."
        case .classic: "Plain, even lines."
        }
        return """
        THE SHEET: \(sheet). THE PEN: \(hand) Write the usual dark ink colours even on a dark sheet: they're changed for you \
        to ones that read on this paper.
        """
    }
}

extension DrawingStyle {
    /// Pens that write straight on the paper, with no notes, chips or glow of their own.
    var isDry: Bool { self == .pencil || self == .chalk || self == .fineliner }

    /// The words models and people use for it.
    static func named(_ word: String) -> DrawingStyle? {
        let w = word.lowercased()
        if let exact = DrawingStyle(rawValue: w) { return exact }
        return switch w {
        case "graphite", "pencils": .pencil
        case "chalks": .chalk
        case "ballpoint", "biro", "technical", "drafting": .fineliner
        case "marker", "markers": .sketchbook
        default: nil
        }
    }
}

extension KumoroArtist {
    /// The first ask for a picture that was given its own sheet, instead of being drawn over the screen.
    static func sheetPrompt(goal: String, style: KumoroLessonStyle) -> String {
        """
        Request: \(goal)
        It goes on its own sheet in the middle of the screen. Use viewBox="0 0 1000 700", fill it, and keep 40 units clear \
        at every edge. Draw what was asked for, not what's on the screen.
        \(style.artistNote)
        \(KumoroAssets.catalog(for: goal, lesson: false))
        """
    }
}
