import AppKit

/// Works toward a goal one step at a time, like a person at the Mac: look at the screen, do one
/// thing, look again. Runs on the local model; the screen picture and text go only to Ollama.
@MainActor
final class TaskAgent {
    struct Step { let text: String; let failed: Bool }

    /// Whether this task has actually put something in the cart.
    private var addedToCart = false

    nonisolated static func wantsCart(_ goal: String) -> Bool {
        goal.range(of: #"(?i)\b(?:add|put|place|get|throw)\b.+\b(?:cart|card|basket|bag)\b"#, options: .regularExpression) != nil
    }

    nonisolated static func clickedLabel(_ step: [String: Any], on screen: Screen) -> String {
        guard step["do"] as? String == "click" else { return "" }
        if let label = step["label"] as? String { return label }
        if let id = int(step["id"]), id >= 1, id <= screen.controls.count { return screen.controls[id - 1].labels[0] }
        return ""
    }

    nonisolated static func isAddToCart(_ label: String) -> Bool {
        label.range(of: #"(?i)\badd\b.{0,20}\b(?:cart|basket|bag)\b"#, options: .regularExpression) != nil
    }

    nonisolated static func isOpenCart(_ label: String) -> Bool {
        label.range(of: #"(?i)^(?:go to (?:the )?cart|view (?:the )?cart|cart|\d+ items? in cart|proceed to checkout.*)$"#, options: .regularExpression) != nil
    }

    /// A page can hold many "Add to cart" buttons (ads, "buy it again", related items). One is
    /// pressed only if its item is the one asked for: a headset once went in the cart for batteries.
    private func checkCartItem(_ node: AXScanner.Node, on screen: Screen) throws {
        let label = node.labels.first ?? ""
        guard Self.wantsCart(whole), Self.isAddToCart(label) else { return }
        let all = screen.everyControl.isEmpty ? screen.controls : screen.everyControl
        let item = Self.cartItem(for: node, among: all, title: screen.title, url: screen.url)
        if !Self.itemMatches(item, goal: whole) {
            throw MacAction.Failure.invalid("That Add to cart is for a different item (\u{201C}\(item.prefix(60))\u{201D}). Search for the item asked for and use the button beside it.")
        }
    }

    /// On a search results page, the first Add to cart button for exactly the item asked for. Left
    /// to the model, it clicked a "Recent searches" link with the item's name over and over.
    /// Nil when the choice needs judging (cheapest, best, under a price) or nothing fits.
    nonisolated static func readyCartButton(for goal: String, among controls: [AXScanner.Node], title: String, url: String) -> AXScanner.Node? {
        guard wantsCart(goal), url.range(of: #"/(?:s\?|sch/|search)"#, options: .regularExpression) != nil,
              goal.range(of: #"(?i)\b(?:cheap\w*|best|top|lowest|highest|under|below|less than|rated|reviews?|and)\b|\$"#, options: .regularExpression) == nil else { return nil }
        let wanted = keywords(goal).subtracting(["cart", "card", "basket", "bag", "amazon", "ebay", "walmart", "target", "website", "site",
                                                 "shopping", "some", "pack", "one", "more", "put", "place", "throw", "double", "triple", "com"])
        guard !wanted.isEmpty else { return nil }
        return controls.first { n in
            guard isAddToCart(n.labels.first ?? "") else { return false }
            let item = keywords(cartItem(for: n, among: controls, title: title, url: url))
            return wanted.allSatisfy { w in item.contains(w) || (w.count > 4 && item.contains { $0.hasPrefix(w.dropLast(3)) }) }
        }
    }

    /// What an Add to Cart button would add, as far as the page shows: its own name, else the
    /// product link just above it, else the page's title.
    nonisolated static func cartItem(for button: AXScanner.Node, among controls: [AXScanner.Node], title: String, url: String) -> String {
        let label = button.labels.joined(separator: " ")
        let filler: Set<String> = ["add", "to", "cart", "basket", "bag", "the", "your"]
        if label.lowercased().split(whereSeparator: { !$0.isLetter && !$0.isNumber }).filter({ !filler.contains(String($0)) }).count >= 3 { return label }
        let box = button.box
        let above = controls.filter { n in
            n.role == "AXLink" && (n.labels.first?.count ?? 0) > 15 && !isAddToCart(n.labels[0])
                && n.box.minY < box.minY && box.minY - n.box.minY < 420 && n.box.minX < box.maxX && n.box.maxX > box.minX
        }.max { $0.box.minY < $1.box.minY }?.labels[0]
        let productPage = url.range(of: #"/(?:dp|gp/product)/"#, options: .regularExpression) != nil
        // On a product page the buy box sits under short links (delivery, sizes), not the item's name.
        if productPage, (above?.count ?? 0) <= 40 { return title }
        return above ?? title
    }

    /// Whether an item's name is what the goal asked to add. Short specifics ("AA", "24") must all
    /// appear; otherwise at least half of the goal's words.
    nonisolated static func itemMatches(_ item: String, goal: String) -> Bool {
        let ignore: Set<String> = ["cart", "card", "basket", "bag", "amazon", "ebay", "walmart", "target", "website", "site", "shopping", "cheap",
                                   "cheapest", "best", "new", "some", "pack", "one", "more", "put", "place", "throw", "double", "triple", "com"]
        let words = keywords(goal).subtracting(ignore)
        guard !words.isEmpty else { return true }
        let tokens = Set(item.lowercased().split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map(String.init))
        func has(_ w: String) -> Bool { tokens.contains(w) || (w.count > 4 && tokens.contains { $0.hasPrefix(w.dropLast(3)) }) }
        let specific = words.filter { $0.count <= 3 || $0.contains(where: \.isNumber) }
        if !specific.isEmpty { return specific.allSatisfy(has) }
        return words.filter(has).count * 2 >= words.count
    }

    /// The task needs the person (a bot check): pause and tell them.
    var onNeedsPerson: (String) -> Void = { _ in }

    nonisolated static func isHumanCheck(_ screen: Screen) -> Bool {
        screen.humanCheck || isHumanCheck(text: screen.text, labels: screen.controls.flatMap(\.labels), url: screen.url)
    }

    nonisolated static func isHumanCheck(text: String, labels: [String], url: String) -> Bool {
        if url.range(of: #"(?i)/(?:checkpoint|captcha|challenge|errors/validatecaptcha)\b"#, options: .regularExpression) != nil { return true }
        let words = (text + " " + labels.joined(separator: " ")).lowercased()
        return words.range(of: #"\b(?:i am human|i'm not a robot|i am not a robot|verify (?:that )?you are (?:a )?human|are you a robot|captcha|check the box to continue|press (?:and|&) hold|confirm you are human|security check)\b"#,
                           options: .regularExpression) != nil
    }

    /// What the overlay should show before a step runs: where, and in words.
    var onStep: (_ caption: String, _ target: CGRect?) -> Void = { _, _ in }
    /// Which part of the job this is, and which step since it began. How many steps are left isn't known.
    var onProgress: (_ part: Int, _ parts: Int, _ step: Int) -> Void = { _, _, _ in }
    private var stepNumber = 0
    /// Each finished step, for the chat.
    var onDone: (_ text: String, _ failed: Bool) -> Void = { _, _ in }

    private let executor: ActionExecutor
    let model: OllamaModel
    private let sees: Bool
    private let contextTokens: Int
    private var steps: [Step] = []
    /// For the stress tests: how often and how long the model was asked, and what happened.
    private(set) var modelCalls = 0
    private(set) var modelSeconds = 0.0
    var log: [String] { steps.map { ($0.failed ? "✗ " : "✓ ") + $0.text } }
    private let maxSteps = 25
    /// Looking at a picture costs the model 6 to 10 seconds; reading the controls and text a
    /// tenth of one, and on most apps and pages they hold everything needed (prices included).
    /// So steps go by text, and the picture only goes along when there is little to read (a game,
    /// a video, a canvas), after a failure (two in a row on Speed), or when the model asks to look.
    private var pictureKey = ""
    private var wantsLook = false
    private var lastFailed = false { didSet { failStreak = lastFailed ? failStreak + 1 : 0 } }
    private var failStreak = 0

    private let everyStep: Bool

    init(executor: ActionExecutor, model: OllamaModel, sees: Bool, everyStep: Bool = false, contextTokens: Int = ActionEngine.contextTokens) {
        self.executor = executor
        self.model = model
        self.sees = sees
        self.everyStep = everyStep
        self.contextTokens = contextTokens
    }

    /// Returns what to tell the person at the end.
    private enum Outcome { case done(String), stopped(String), turned(String) }

    /// The whole job as asked, and the parts it was split into.
    private var whole = ""
    private(set) var parts: [String] = []
    private var partIndex = 0
    private var stepsTaken = 0

    /// Returns what to tell the person at the end.
    func run(_ goal: String) async throws -> String {
        whole = goal
        if tuned, ActionPolicy.asksToDeleteFiles(goal) { return ActionPolicy.keepsFiles }
        // A task that names a site starts on that site, opened directly: left to the model, it
        // clicked around the browser's start page instead (Opera's Speed Dial).
        if world == nil, scriptedReplies == nil, let url = Self.site(in: goal) {
            let front = NSWorkspace.shared.frontmostApplication
            let app = front?.processIdentifier == getpid() ? AppWatcher.forReading : front
            let pid = app?.processIdentifier
            let here = pid.map { p in AXScanner.snapshot(pid: p, controlLimit: 1, textLimit: 1).url } ?? ""
            // A shopping job goes straight to the item's search results: clicking the search box drops
            // down recent searches and ads, and one of those put a headset in the cart.
            let search = Self.searchPage(for: goal)
            if search != nil || !here.contains(url.host ?? "~") {
                let name = search.map { "search results for \u{201C}\($0.item)\u{201D}" } ?? url.host ?? "the site"
                onStep("Opening \(name)", nil)
                let done = try await executor.run(.browse(search?.url ?? url, label: name))
                let note = search == nil ? ". The site is open now." : ". The results are showing: don't search again, click Add to cart under the right item."
                steps.append(Step(text: done + note, failed: false))
                onDone(done, false)
                let browser = NSWorkspace.shared.frontmostApplication?.processIdentifier
                try await ScreenSettle.waitAX(after: "open_url", pid: browser)
            }
        }
        // "Go to Amazon and add batteries to my cart": Capsay opened Amazon itself, so the model
        // gets only the rest. Given the whole sentence, it took "go to Amazon" as the job and stopped.
        let job = world == nil && scriptedReplies == nil && Self.site(in: goal) != nil ? Self.afterOpening(goal) : goal
        whole = job
        didEver = false
        parts = sturdy && TaskExtras(goal: job).stages != nil ? [job] : try await plan(job)
        var last = "Done."
        var next = 0
        while next < parts.count {
            let i = next, part = parts[i]
            next += 1
            partIndex = i
            // "Open Desmos" or "Open Messages" as a part of its own: the step that follows opens it.
            if sturdy, i < parts.count - 1, TaskExtras(goal: whole).onlyOpens(part) { continue }
            if parts.count > 1 { onProgress(i + 1, parts.count, stepNumber); onStep(part, nil) }
            // "In Messages, text Mom ...": start the part in that app rather than leave it to the model.
            // Graphs and screenshots have steps of their own that need no app brought up first: with Messages in
            // front, the screenshot would be of Messages.
            if parts.count > 1, let app = Self.partApp(part) { if !extras.covers(app) { try await start(in: app) } }
            // "Open Notes and ...": left to the model, it clicked around the app that happened to be in front.
            else if sturdy, world == nil, scriptedReplies == nil, let app = Self.firstApp(part), AppFinder.installed(app, fuzzy: false) != nil { try await switchTo(app) }
            switch try await runPart(part) {
            case .done(let say):
                last = say
                if parts.count > 1 { steps.append(Step(text: "Finished part \(i + 1) (\(part)): \(say)", failed: false)) }
            case .stopped(let why):
                return why
            case .turned(let goal):
                if sturdy { keepWhatStands(from: whole, to: goal) }
                whole = goal
                addedToCart = false
                stepsTaken = 0
                parts = sturdy && TaskExtras(goal: goal).stages != nil ? [goal] : try await plan(goal)
                next = 0
            }
        }
        return last
    }

    /// Performance has its own instructions; every other model keeps the ones it was tested with.
    private var tuned: Bool { ActionEngine.usesTools(model) }
    private var sturdy: Bool { ActionEngine.sturdy(model) }
    private var basePrompt: String { tuned ? Self.tunedPrompt : sturdy ? Self.prompt + Self.sums : Self.prompt }
    private var prompt: String { extras.added(to: basePrompt) }
    /// Steps offered only to the jobs that need them, so every other job reads the same instructions as before.
    /// In a job of several parts, only the part being done: told of them all, the model did the whole job in part one, then again.
    private var extras: TaskExtras {
        guard sturdy else { return TaskExtras() }
        var extras = TaskExtras(goal: parts.count > 1 ? parts[partIndex] : whole, whole: whole)
        if derivativeLeft, extras.derivative { extras.onlyDerivative = true }
        return extras
    }
    /// The model graphed the formula and then asked for it again: only its derivative is left.
    private var derivativeLeft = false
    private var tookScreenshot = false
    /// The kinds of step tried in this part, and in the whole job.
    private var tried = Set<String>(), everTried = Set<String>()
    private var tookHere = false
    private var derived: Bool { ownDone.contains { $0.contains("{dx}") } }
    private var left: TaskExtras {
        guard let stages = extras.stages else { return extras.left(done: tookHere ? ["screenshot"] : [], derived: derived) }
        // In the order asked, one at a time.
        let done = tried.subtracting(failedKinds)
        return extras.only(stages.first { !done.contains($0) && !($0 == "derivative" && derived) }.map { [$0] } ?? [])
    }
    /// Own steps that failed last time they were tried, and those already chosen: the other formulas, the other people.
    private var failedKinds = Set<String>(), queue: [[String: Any]] = []
    /// The next step, when Capsay can tell without asking a model.
    private func known() -> String? {
        func json(_ step: [String: Any]) -> String? { (try? JSONSerialization.data(withJSONObject: step)).map { String(decoding: $0, as: UTF8.self) } }
        guard failedKinds.isEmpty else { return nil }
        if !queue.isEmpty { return json(queue.removeFirst()) }
        guard extras.stages != nil else { return nil }
        let left = left
        if left.onlyDerivative, left.derivative, extras.ofLast || extras.ofSame, let last = executor.lastFormula, !last.contains("{dx}"), extras.ofLast || !last.replacingOccurrences(of: "y=", with: "").contains("=") { return json(["do": "derivative", "of": last]) }
        if left.graph, !left.onlyDerivative, let all = extras.formulas {
            queue = all.dropFirst().map { ["do": "graph", "formula": $0] }
            return json(["do": "graph", "formula": all[0]])
        }
        if left.screenshot, !left.graph { return json(["do": "screenshot"]) }
        return nil
    }
    /// Steps of this job that a change to it leaves as they are, for the part that starts over.
    private var stands = Set<String>()
    /// The one graph made so far was of the wrong formula: the right one takes its line.
    private var overwrites = false

    /// "Send it to Jake instead" keeps the graph and the picture; another formula makes both out of date.
    private func keepWhatStands(from old: String, to new: String) {
        func wanted(_ goal: String) -> Set<String>? {
            TaskExtras(goal: goal).formulas.map { Set($0.compactMap { Self.ownStep(["do": "graph", "formula": $0]) }) }
        }
        let graphs = ownDone.filter { $0 != "screenshot" && !$0.contains("{dx}") }
        let before = wanted(old), after = wanted(new)
        stands = []
        let same = before == after && (after != nil || SpokenMath.numbers(old) == SpokenMath.numbers(new))
        if same || TaskExtras(goal: new).graph == false {
            if !graphs.isEmpty, after?.isSubset(of: graphs) != false { stands.insert("graph") }
            if tookScreenshot { stands.insert("screenshot") }
        } else {
            overwrites = graphs.count == 1 && !derived && after?.count == 1
            ownDone = ownDone.filter { graphs.contains($0) && after?.contains($0) == true }
            if ownDone.isEmpty == false, after?.isSubset(of: ownDone) == true { stands.insert("graph") }
            tookScreenshot = false
            sentTo = []
        }
    }

    /// What the person said before this job, latest last.
    var earlier: [String] = []
    /// Graphs and screenshots made in this job.
    private var ownDone = Set<String>()
    /// The same graph however it is written: 3*x^3 is 3x^3.
    private static let notAFormula = "That isn't one formula Desmos can graph. Write the user's own formula alone, starting with y="

    nonisolated static func ownStep(_ step: [String: Any]) -> String? {
        switch step["do"] as? String {
        case "screenshot": return "screenshot"
        case "graph", "derivative": return formula(step)?.replacingOccurrences(of: "\\cdot ", with: "").replacingOccurrences(of: "y=", with: "")
        default: return nil
        }
    }

    nonisolated static func formula(_ step: [String: Any], last: String? = nil) -> String? {
        if step["do"] as? String == "derivative" { return (step["of"] as? String).flatMap { SpokenMath.written("derivative of " + $0, last: last) } }
        return (step["formula"] as? String).flatMap { SpokenMath.written($0, last: last) }
    }
    /// Who has been sent the screenshot in this job. Nobody gets it twice.
    private var sentTo = Set<String>()
    /// Clicking a sum in digit by digit, Speed lost its place; after a search it kept clicking around.
    private static let sums = "\n\nIn Calculator, never click the digits: type the whole sum at once, without id, using * and / and ending with an equals sign, then read the result on the next screen.\nA search is done once its results show, whatever they are. Open one only if the goal asks."

    /// Everything the screens have shown in this job, to check typed details against.
    private var seen = ""

    /// Any part of this job has done something beyond opening an app.
    private var didEver = false

    private func runPart(_ goal: String) async throws -> Outcome {
        var failuresInARow = 0
        var lastAction = ""
        var repeats = 0
        var earlyDones = 0
        var blocked = 0
        var failed: [String: Int] = [:]
        derivativeLeft = false
        tried = stands
        everTried.formUnion(stands)
        tookHere = stands.contains("screenshot")
        stands = []
        failedKinds = []
        queue = []
        var didSomething = false // beyond opening an app or waiting, in this part
        var emptyDones = 0
        var falseClaims = 0, missedSteps = 0
        var emptyCartDones = 0
        var lastError = ""
        var triedReady = false
        var unseenNumbers = 0
        var before = "", idle: [String: Int] = [:] // steps that changed nothing on this screen
        for _ in 0..<15 {
            stepsTaken += 1
            if stepsTaken > maxSteps { return .stopped("That was taking too many steps, so I stopped. Tell me what to do next.") }
            try await waitIfPaused()
            if let goal = turned { turned = nil; return .turned(goal) }
            var timing: [String: Double] = [:]
            let stepStart = Date()
            defer { record(&timing, since: stepStart) }
            var screen = await look()
            timing["ax_read_ms"] = Date().timeIntervalSince(stepStart) * 1000
            // A bot check is for a person: never clicked by Capsay. Hold the task until they've done it.
            var checks = 0
            while Self.isHumanCheck(screen) {
                checks += 1
                if checks > 3 { return .stopped("The \u{201C}I am human\u{201D} check is still there, so I stopped.") }
                onNeedsPerson("This site wants to know you're a person. Tick the box, then press Resume.")
                try await waitIfPaused()
                screen = await look()
            }
            if screen.saysAddedToCart { addedToCart = true }
            let now = "\(screen.name ?? "")|\(screen.url)|\(screen.text)|\(screen.window)|" + screen.controls.map { $0.labels[0] + ($0.value ?? "") }.joined(separator: "|")
            if now != before { idle = [:] } else if !lastAction.isEmpty, !lastFailed { idle[lastAction, default: 0] += 1 }
            before = now
            seen = String((seen + "\n" + screen.text + "\n" + screen.controls.map { $0.labels[0] + " " + ($0.value ?? "") }.joined(separator: "\n")).suffix(20_000))
            if screen.picture != nil { timing["picture"] = 1 }
            if screen.recognized { timing["text_recognition"] = 1 }
            onStep(screen.picture == nil ? "Thinking" : "Looking at the screen", nil)
            let asked = Date()
            // The right button already on screen needs no model. Tried once; if it fails, the model takes over.
            var ready: String?
            if !triedReady, !addedToCart, partIndex == parts.count - 1,
               let button = Self.readyCartButton(for: whole, among: screen.controls, title: screen.title, url: screen.url),
               let index = screen.controls.firstIndex(where: { $0.order == button.order }) {
                triedReady = true
                ready = #"{"do":"click","id":\#(index + 1)}"#
            }
            let reply: String
            // Nothing it asks for is left.
            if ready == nil, extras.alone, !left.offered, queue.isEmpty { return .done(steps.last { !$0.failed }?.text ?? "Done.") }
            // It can't stop, or say a step couldn't be done, before trying it.
            let mayStop = (didSomething || failuresInARow > 0) && !extras.untried(tried, derived: derived)
            if ready == nil { ready = known() }
            if let ready { reply = ready } else { reply = extras.alone && failuresInARow < 2 ? try await askAlone(goal: goal, mayStop: mayStop) : try await ask(goal: goal, screen: screen) }
            timing["llm_ms"] = Date().timeIntervalSince(asked) * 1000
            timing.merge(lastStats) { $1 }
            try await waitIfPaused()
            if turned != nil { continue } // chosen for the job as it was
            guard var step = (tuned ? Self.several(reply) : nil) ?? Self.parse(reply) else {
                failuresInARow += 1
                steps.append(Step(text: "Replied with something that wasn't a step; reply with one JSON object", failed: true))
                if failuresInARow >= 3 { return .stopped("I got stuck and stopped.") }
                continue
            }
            var kind = step["do"] as? String ?? ""
            // "Its derivative" is of the formula Capsay graphed last, not of one the model came up with.
            if let items = step["items"] as? [[String: Any]] {
                step["items"] = nil
                step["formula"] = items.enumerated().compactMap { i, item -> String? in
                    // Beyond the first, a formula has only numbers that were said.
                    if item["a"] == nil, i > 0, !SpokenMath.numbers(item["formula"] as? String ?? "").isSubset(of: SpokenMath.numbers(whole)) { return nil }
                    let equation = GraphShape.equation(item)
                    if item["a"] != nil, let formula = equation.flatMap({ SpokenMath.written($0) }) { executor.shapes[formula] = GraphShape.json(item) }
                    return equation
                }
            }
            let fromShapes = extras.shaped
            for field in ["to", "formula"] {
                guard var all = step[field] as? [String] else { continue }
                // Beyond the first, a formula has only numbers that were said.
                if field == "formula", !fromShapes { all = all.enumerated().filter { $0.offset == 0 || Self.formula(["formula": $0.element]) != nil && SpokenMath.numbers($0.element).isSubset(of: SpokenMath.numbers(whole)) }.map(\.element) }
                queue = all.dropFirst().map { step.merging([field: $0]) { $1 } }
                step[field] = all.first ?? ""
            }
            if kind == "derivative" || kind == "graph", extras.ofLast || TaskExtras(goal: whole).ofLast {
                guard let last = executor.lastFormula else { return .stopped("I'm not sure which formula you mean. Say it with the request, like \u{201C}graph the derivative of x squared\u{201D}.") }
                if last.replacingOccurrences(of: "y=", with: "").contains(where: { "=<>".contains($0) }) { return .stopped("The last graph isn't a y = function, so I can't graph its derivative.") }
                if !last.contains("{dx}") { step = ["do": "derivative", "of": last]; kind = "derivative" }
            }
            if kind == "send" { step["text"] = extras.words(step["text"] as? String ?? "") }
            if kind == "done" {
                var say = (step["say"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? "Done."
                // It typed "48*12", never pressed equals, and reported 576 from its own head.
                if sturdy, let number = Self.unseenNumber(in: say, seen: whole + "\n" + seen + "\n" + screen.text + "\n" + screen.controls.map { $0.labels[0] + " " + ($0.value ?? "") }.joined(separator: "\n")) {
                    unseenNumbers += 1
                    if unseenNumbers <= 2 {
                        steps.append(Step(text: "You said \(number), but that is not on the screen. Finish the job so the screen shows the result, then report what it shows.", failed: true))
                        continue
                    }
                    say += " I couldn't see \(number) on the screen to check it."
                }
                // Small models use "done" to report progress ("Next, I'll add the event"). That isn't the end.
                if partIndex == parts.count - 1, earlyDones < 2, Self.soundsUnfinished(say) {
                    earlyDones += 1
                    steps.append(Step(text: "You replied done, but said more is left (\u{201C}\(say.prefix(140))\u{201D}). Done ends the whole task. Reply the next step instead.", failed: true))
                    continue
                }
                // Right after a failed step, "it worked" isn't something the screen showed.
                if Self.claimsSuccessAfterFailure(lastFailed: lastFailed, say: say) {
                    falseClaims += 1
                    // Never report success the screen didn't show: after three tries, say what went wrong.
                    if falseClaims > 3 {
                        return .stopped("I couldn't confirm that worked. The last step failed\(lastError.isEmpty ? "" : ": \(lastError)").")
                    }
                    steps.append(Step(text: "Your last step failed, so nothing on screen shows the goal was reached yet. Try it again or another way; reply done only to say it couldn't be done.", failed: true))
                    continue
                }
                // "I sent it", with nothing sent: what was asked for has to have been done, or said not to be.
                if sturdy, let missing = (partIndex == parts.count - 1 ? TaskExtras(goal: whole) : extras).missing(took: tookScreenshot, sent: !sentTo.isEmpty, derived: derived),
                   // "His contact information was not available", said without looking: only a step that was tried can have failed.
                   !everTried.contains(missing.kind) || Self.claimsSuccessAfterFailure(lastFailed: true, say: say) {
                    missedSteps += 1
                    if missedSteps > 2 { return .stopped(everTried.contains(missing.kind) ? say + " But \(missing.spoken)." : "\(missing.spoken), so that part is still to do.") }
                    steps.append(Step(text: missing.hint, failed: true))
                    continue
                }
                // A part (not the last) that only opened an app hasn't been done yet.
                // Also for one-part jobs that ask for more than opening something ("add ... to my cart").
                let onlyOpening = goal.range(of: #"(?i)\b(?:open|find|read|look|check|see|go to|switch to|launch)\b"#, options: .regularExpression) != nil
                    && !TaskHint.asksForMoreThanOpening(goal)
                // "Add 19.99 and 24.50": part one typed the whole sum, so the next parts have nothing left to do.
                if !didSomething, emptyDones < (sturdy && didEver ? 1 : 2), (parts.count > 1 || TaskHint.asksForMoreThanOpening(goal)), !onlyOpening {
                    emptyDones += 1
                    steps.append(Step(text: "You replied done, but nothing has been done for this part yet besides opening or waiting. \(sturdy && didEver ? "If the screen shows an earlier part already did it, reply done again; if not, do" : "Do") it now: \(goal)", failed: true))
                    continue
                }
                // "Add ... to my cart" is done only once Add to Cart was really pressed, whatever the model says.
                if partIndex == parts.count - 1, Self.wantsCart(whole), !addedToCart {
                    emptyCartDones += 1
                    if emptyCartDones > 2 { return .stopped("I didn't add anything to your cart: I never got to press Add to Cart.") }
                    steps.append(Step(text: "Nothing has been added to the cart yet. Find an \u{201C}Add to cart\u{201D} button for the right item (scroll down if none is listed) and click it.", failed: true))
                    continue
                }
                return .done(say)
            }
            if kind == "look" {
                // Asking twice in a row means the picture didn't help; carry on without it.
                if wantsLook || screen.picture != nil { steps.append(Step(text: "Looked at the screen", failed: false)) }
                wantsLook = screen.picture == nil
                continue
            }
            // Opening the cart before anything is in it leads away from the item.
            if Self.wantsCart(whole), !addedToCart, Self.isOpenCart(Self.clickedLabel(step, on: screen)) {
                blocked += 1
                if blocked >= 3 { return .stopped("I didn't add anything to your cart: I couldn't find the Add to Cart button.") }
                steps.append(Step(text: "Don't open the cart: nothing has been added yet. Click \u{201C}Add to cart\u{201D} on the item (scroll down if needed).", failed: true))
                continue
            }
            // Never go further than asked: a task to fill a cart stops before the checkout.
            if let stop = overreach(step, screen: screen, goal: whole) { return .stopped(stop) }
            // A step that already failed isn't tried again as is: the model is asked for another way.
            let signature = Self.signature(step)
            if failed[signature, default: 0] >= 3 { // a button that loads late gets two more tries
                blocked += 1
                if blocked >= 3 { return .stopped("I tried every way I could think of and couldn't get past that, so I stopped.") }
                steps.append(Step(text: "You already tried \(Self.describe(step)) and it failed, so it wasn't done again. Choose a different way: another control, a keyboard shortcut (cmd+s saves, cmd+w closes, enter submits), the menu bar, or reply done and explain the problem.", failed: true))
                continue
            }
            // Equals again after a sum that ended with one works out the next: 576 turned into 6,912.
            if sturdy, screen.app?.bundleIdentifier == "com.apple.calculator", let last = steps.last, !last.failed, Self.workedOut(last.text), equals(step, on: screen) {
                steps.append(Step(text: "The sum is already worked out, so equals wasn't pressed again. The result is on the screen: reply done and say it.", failed: true))
                blocked += 1
                if blocked >= 4 { return .stopped("I kept trying, but nothing changed on the screen, so I stopped.") }
                continue
            }
            // Its own step again, already done: what this part asked for is there.
            if let own = Self.ownStep(step), ownDone.contains(own) {
                if kind == "graph", !derivativeLeft, extras.derivative, !ownDone.contains(where: { $0.contains("{dx}") }) {
                    derivativeLeft = true
                    steps.append(Step(text: "That formula is graphed already. Now graph its derivative with derivative.", failed: true))
                    continue
                }
                if didSomething, !extras.untried(tried, derived: derived) { return .done(steps.last { !$0.failed }?.text ?? "Done.") }
                if kind != "screenshot" {
                    blocked += 1
                    if blocked >= 4 { return .stopped("I kept trying the same thing without getting further, so I stopped.") }
                    steps.append(Step(text: "\(Self.describe(step)) was already done in an earlier part, so it wasn't done again. Do what this part asks for.", failed: true))
                    continue
                }
            }
            // Click, wait, click, wait: each worked, and nothing came of it.
            if sturdy, idle[signature, default: 0] >= (kind == "wait" ? 2 : 1) {
                blocked += 1
                if blocked >= 4 { return .stopped("I kept trying, but nothing changed on the screen, so I stopped.") }
                steps.append(Step(text: "\(Self.describe(step)) changed nothing on the screen, so it wasn't done again. That is not the way: use a different control or a keyboard shortcut, or reply done and say what you couldn't do.", failed: true))
                continue
            }
            if kind == "send", sentTo.contains((step["to"] as? String ?? "").lowercased()) {
                blocked += 1
                if blocked >= 3 { return .done("Sent the screenshot to \(step["to"] ?? "them").") }
                steps.append(Step(text: "The screenshot was already sent to \(step["to"] ?? "them"), so it wasn't sent again. Do what is left, or reply done.", failed: true))
                continue
            }
            // A message goes only to someone the person named.
            if kind == "send", !extras.maySend(to: step["to"] as? String ?? "", earlier: earlier) {
                blocked += 1
                if blocked >= 3 { return .stopped("I wasn't sure who to send it to, so I didn't send anything.") }
                steps.append(Step(text: "Not sent: \u{201C}\(step["to"] as? String ?? "")\u{201D} is not who the goal names. Use the name in the goal.", failed: true))
                continue
            }
            // The same successful step twice in a row: its result is already on screen.
            repeats = signature == lastAction ? repeats + 1 : 0
            if repeats >= 2 { return .stopped("I kept trying the same thing without getting further, so I stopped.") }
            if repeats == 1 {
                steps.append(Step(text: "You asked for \(Self.describe(step)) again, but it was just done. Read the screen and do the next part of the goal.", failed: true))
                continue
            }

            // Nothing made up goes into a field: an email, time or number has to come from the goal or a screen.
            if sturdy, let invented = Self.inventedDetail(in: step, seen: whole + "\n" + seen + "\n" + steps.map(\.text).joined(separator: "\n")) {
                blocked += 1
                if blocked >= 3 { return .stopped("I stopped because I couldn't find the right details to type in.") }
                steps.append(Step(text: "Not typed: \u{201C}\(invented)\u{201D} is not in the goal or on any screen so far. Use the real one, or reply done and say what is missing.", failed: true))
                continue
            }

            if kind == "batch" {
                do {
                    let batch = try TaskBatch.parse(step)
                    let acted = Date()
                    let (done, problem) = try await run(batch, on: screen)
                    timing["ax_exec_ms"] = Date().timeIntervalSince(acted) * 1000
                    timing["batch_steps"] = Double(batch.steps.count)
                    steps.append(Step(text: done + (problem.map { ". Then: \($0)" } ?? ""), failed: problem != nil))
                    onDone(problem ?? done, problem != nil)
                    if problem == nil { failuresInARow = 0; lastFailed = false; didSomething = true; didEver = true; lastAction = signature } else {
                        lastAction = ""
                        failuresInARow += 1
                        lastFailed = true
                        if problem!.contains(ActionPolicy.keepsFiles) { return .stopped(ActionPolicy.keepsFiles) }
                        if failuresInARow >= 3 { return .stopped("I couldn't get past that, so I stopped. \(problem!)") }
                    }
                } catch let error as TaskBatch.Failure {
                    failuresInARow += 1
                    lastFailed = true
                    steps.append(Step(text: "The batch was rejected: \(error.localizedDescription)", failed: true))
                    if failuresInARow >= 3 { return .stopped("I got stuck and stopped.") }
                } catch is InputInjector.Held {
                    steps.append(Step(text: "Nothing was done: the user paused first. Look at the screen again.", failed: false))
                } catch ActionExecutor.Failure.cancelled {
                    return .stopped("Okay, I stopped there.")
                }
                continue
            }

            do {
                let acted = Date()
                let ticket = InputInjector.holds
                tried.insert(kind)
                everTried.insert(kind)
                failedKinds.insert(kind)
                let done = try await Self.limited(TaskExtras.kinds.contains(kind) ? .seconds(30) : Self.stepLimit, unless: { [executor] in executor.isAsking }) {
                    try await InputInjector.$since.withValue(ticket) { try await self.perform(step, on: screen) }
                }
                timing["ax_exec_ms"] = Date().timeIntervalSince(acted) * 1000
                failedKinds = []
                lastAction = signature
                if Self.isAddToCart(Self.clickedLabel(step, on: screen)) { addedToCart = true }
                if !["open_app", "wait", "look", "scroll"].contains(kind) { didSomething = true; didEver = true }
                if kind == "screenshot" { tookScreenshot = true; tookHere = true }
                if let own = Self.ownStep(step) { ownDone.insert(own) }
                if kind == "send" { sentTo.insert((step["to"] as? String ?? "").lowercased()) }
                steps.append(Step(text: done, failed: false))
                onDone(done, false)
                failuresInARow = 0
                lastFailed = false
                if parts.count > 1, extras.single, queue.isEmpty { return .done(done + ".") }
                let settled = Date()
                try await ScreenSettle.waitAX(after: kind, pid: screen.app?.processIdentifier)
                timing["settle_ms"] = Date().timeIntervalSince(settled) * 1000
            } catch let error as ActionExecutor.Failure {
                // Declined questions and moved windows end the task; the rest is worth another try.
                switch error {
                case .cancelled: return .stopped("Okay, I stopped there.")
                case .moved, .permission: throw error
                case .refused(ActionPolicy.keepsFiles): return .stopped(ActionPolicy.keepsFiles)
                case .refused(let why) where kind == "send": return .stopped(why) // asked and answered: never asked again
                default: break
                }
                failuresInARow += 1
                lastFailed = true
                failed[signature, default: 0] += 1
                lastError = error.localizedDescription
                // A missing button has usually not loaded yet: say so, or the model gives up.
                let hint: String
                if case .notFound = error { hint = "It may still be loading: wait, then try it again (or press Return in the last field)." }
                else { hint = "Try a different way." }
                var text = "\(Self.describe(step)) failed: \(error.localizedDescription). \(hint)"
                if sturdy, case .noApp(let name) = error { text = Self.notAnApp(name) }
                steps.append(Step(text: text, failed: true))
                onDone(error.localizedDescription, true)
                if failuresInARow >= 3 { return .stopped("I couldn't get past that, so I stopped. \(error.localizedDescription)") }
            } catch let error as ContactFinder.Failure {
                return .stopped(error.localizedDescription)
            } catch is InputInjector.Held {
                // The person paused between choosing the step and doing it: it is chosen again from a fresh look.
                steps.append(Step(text: "\(Self.describe(step)) wasn't done: the user paused first. Look at the screen again.", failed: false))
            } catch is StepTookTooLong {
                // Slow is not known to have failed, nor to have worked: the model checks the screen
                // (a cart count, a message) and repeats it only if it didn't happen.
                lastFailed = false
                steps.append(Step(text: "\(Self.describe(step)) took over 3 seconds; it may or may not have happened. Check the screen before repeating it.", failed: false))
                onDone("That step was slow; checking whether it went through", false)
            } catch let error as MacAction.Failure {
                failuresInARow += 1
                lastFailed = true
                failed[signature, default: 0] += 1
                lastError = error.localizedDescription
                steps.append(Step(text: "\(Self.describe(step)) failed: \(error.localizedDescription). Try a different way.", failed: true))
                if failuresInARow >= 3 { return .stopped("I couldn't get past that, so I stopped.") }
            }
        }
        return .stopped("That part was taking too many steps, so I stopped. Tell me what to do next.")
    }

    // MARK: Pausing and steering

    private(set) var isPaused = false
    private var resumeWaiters: [CheckedContinuation<Void, Never>] = []

    /// Holds the task before its next step (the mouse moved, or the person is talking to it).
    func pause() {
        isPaused = true
        InputInjector.holds += 1
    }

    func resume() {
        isPaused = false
        resumeWaiters.forEach { $0.resume() }
        resumeWaiters = []
    }

    /// What the person said mid-task. It goes into the history the model reads, so the task
    /// keeps everything done so far and changes course from here.
    func steer(_ words: String) {
        steps.append(Step(text: "The user said: \u{201C}\(words)\u{201D}. Follow this from now on.", failed: false))
    }

    /// The job as it is now, after a change. The task picks it up before its next step, wherever it is.
    private var turned: String?
    func turn(to goal: String, words: String) {
        steer(words)
        turned = goal
    }

    private func waitIfPaused() async throws {
        while isPaused {
            await withTaskCancellationHandler {
                await withCheckedContinuation { resumeWaiters.append($0) }
            } onCancel: { [weak self] in
                Task { @MainActor in self?.resume() }
            }
            try Task.checkCancellation()
        }
    }

    private(set) var lastStats: [String: Double] = [:]
    /// The task's running conversation with the model, which part it belongs to, and how many
    /// steps it has already been told about.
    private var conversation: [[String: Any]] = []
    private var conversationPart = -1
    private var reported = 0
    private var lastScreenKey = ""
    private var lastScreenText = ""

    /// Every step's timings, for the logs and the stress tests.
    private(set) var timings: [[String: Double]] = []

    private func record(_ timing: inout [String: Double], since start: Date) {
        timing["total_ms"] = Date().timeIntervalSince(start) * 1000
        timings.append(timing)
        let line = ["ax_read_ms", "llm_ms", "prompt_tokens", "prompt_ms", "reply_tokens", "reply_ms", "ax_exec_ms", "settle_ms", "total_ms"]
            .map { "\($0)=\(Int(timing[$0] ?? 0))" }.joined(separator: " ")
        let extra = (timing["picture"] != nil ? " picture" : "") + (timing["text_recognition"] != nil ? " text_recognition" : "")
            + (timing["batch_steps"].map { " batch=\(Int($0))" } ?? "")
        Log.app.info("task step \(line, privacy: .public)\(extra, privacy: .public)")
    }

    /// For --try-task: steps as if already done.
    func pretend(steps lines: [String]) { steps = lines.map { Step(text: $0, failed: false) } }

    // MARK: Looking

    struct Screen {
        var app: NSRunningApplication?
        /// Set by a simulated world in tests, where there is no running app.
        var appName: String?
        var name: String? { appName ?? app?.localizedName }
        var window = CGRect.zero
        var controls: [AXScanner.Node] = []
        var text = ""
        var url = ""
        var picture: String?
        var pictureArea: CGRect?
        /// Words came from text recognition, not Accessibility.
        var recognized = false
        /// Judged on the whole page, before it is trimmed to what matches the goal.
        var humanCheck = false
        var saysAddedToCart = false
        var title = ""
        /// Every visible control, before trimming: where an Add to Cart button's item is looked up.
        var everyControl: [AXScanner.Node] = []
        /// Parts of the page are scrolled out of view.
        var moreBelow = false
        var moreAbove = false
    }

    /// A stand-in for the Mac, for the stress tests: what is on screen, and what a step does.
    var world: TaskWorld?

    private func look(picture allowed: Bool = true) async -> Screen {
        if let world { return await world.look() }
        var screen = Screen()
        let front = NSWorkspace.shared.frontmostApplication
        let app = front?.processIdentifier == getpid() ? AppWatcher.forReading : front
        screen.app = app
        guard let app else { return screen }
        let pid = app.processIdentifier
        if AXScanner.isChromium(app) { executor.expose(pid) }
        // One pass for controls and text, visible part only.
        let browser = AXScanner.isBrowser(app), rows = sturdy
        var shot = await Task.detached { AXScanner.snapshot(pid: pid, controlLimit: 120, browser: browser, rows: rows) }.value
        // A page that has just opened isn't in the tree yet: wait for it (up to 2 s) rather than
        // show the model only the browser's toolbar.
        if browser, shot.url.isEmpty {
            for _ in 0..<13 where shot.url.isEmpty {
                try? await Task.sleep(for: .milliseconds(150))
                shot = await Task.detached { AXScanner.snapshot(pid: pid, controlLimit: 120, browser: browser, rows: rows) }.value
            }
        }
        screen.window = shot.window
        // What the model sees is chosen by relevance to the goal, not by position: on Amazon the
        // header and menu alone filled the first 30 slots, so the products never made the list.
        let focus = parts.isEmpty ? whole : parts[min(partIndex, parts.count - 1)] + " " + whole
        // Every step's screen is read by the model in full (about 300 tokens a second on an M4), so
        // it is kept to what matters: 20 controls and 300 characters of the most relevant text.
        // With a page showing, the browser's own Back and address buttons only lead the model astray:
        // it has keys and "open_url" for those.
        let offered = browser && !shot.url.isEmpty
            ? shot.controls.filter { $0.inWeb || !["back", "forward", "address field", "address and search bar"].contains($0.labels.first?.lowercased() ?? "") }
            : shot.controls
        // An app's window has fewer controls than a web page, and any of them may be the one: all ten
        // of Calculator's digits, or every page in System Settings.
        screen.controls = Self.relevant(offered, to: focus, limit: sturdy && !browser ? 40 : 20)
        if sturdy { screen.controls = screen.controls.map(Self.named) }
        screen.text = Self.relevantText(shot.pieces, to: focus, limit: 300)
        screen.url = shot.url
        screen.title = shot.title
        screen.everyControl = shot.controls
        let page = shot.pieces.joined(separator: " ")
        screen.humanCheck = Self.isHumanCheck(text: page, labels: shot.controls.flatMap(\.labels), url: shot.url)
        screen.saysAddedToCart = page.range(of: #"(?i)\badded to (?:your )?(?:cart|basket|bag)\b"#, options: .regularExpression) != nil
        screen.moreBelow = shot.moreBelow
        screen.moreAbove = shot.moreAbove
        if app.bundleIdentifier == "com.apple.MobileSMS", let page = await Task.detached(operation: { PageReader.read(pid: pid) }).value {
            screen.text = String(page.text.suffix(1200)) // who said what, newest last
        }
        // Little to read through Accessibility (a game, a canvas), or two failures in a row: read the
        // words off the screen with macOS's text recognition. A third of a second, not a picture for the model.
        if (screen.controls.count < 3 || failStreak >= 2), shot.window.width > 0, ScreenGrab.allowed, !sturdy || ActionExecutor.hasWindow(pid) {
            let words = await ScreenGrab.recognizeText(in: shot.window)
            let dummy = AXUIElementCreateApplication(pid)
            let start = screen.controls.count
            for (i, word) in words.prefix(50 - min(50, start)).enumerated() {
                screen.controls.append(AXScanner.Node(element: dummy, role: "OCRText", labels: [word.text], box: word.box,
                                                      url: nil, inWeb: false, inHeading: false, order: start + i))
            }
            if screen.text.count < 200 { screen.text = String(words.map(\.text).joined(separator: " ").prefix(1200)) }
            screen.recognized = !words.isEmpty
        }
        let key = "\(pid)|\(screen.url)|" + screen.controls.prefix(15).map { $0.labels[0] }.joined(separator: "|")
        let needed = Self.needsPicture(controls: screen.controls.count, textLength: screen.text.count,
                                       failStreak: failStreak, asked: wantsLook, careful: everyStep)
        if sees, allowed, needed, ScreenGrab.allowed {
            let marks = screen.controls.enumerated().map { (number: $0.offset + 1, box: $0.element.box) }
            let area = shot.window.width > 0 ? shot.window : nil
            screen.picture = try? await ScreenGrab.jpeg(showing: area, marks: marks, width: 1024)
            screen.pictureArea = await Self.displayFrame(containing: area)
            pictureKey = key
            wantsLook = false
        }
        return screen
    }

    /// A picture costs the model 6 to 10 seconds, past the 3-second budget for a step, so it goes
    /// only when the model asks to look. Thin windows and repeated failures get text recognition instead.
    nonisolated static func needsPicture(controls: Int, textLength: Int, failStreak: Int, asked: Bool, careful: Bool) -> Bool {
        asked
    }

    private static func displayFrame(containing area: CGRect?) async -> CGRect? {
        let point = area.map { CGPoint(x: $0.midX, y: $0.midY) }
        // Screens in Accessibility's top-left coordinates.
        let primary = NSScreen.screens.first?.frame.height ?? 0
        let frames = NSScreen.screens.map { CGRect(x: $0.frame.minX, y: primary - $0.frame.maxY, width: $0.frame.width, height: $0.frame.height) }
        if let point, let frame = frames.first(where: { $0.contains(point) }) { return frame }
        return frames.first
    }

    // MARK: Asking the model

    /// --run-real: what the model was shown and what it answered.
    static var trace: ((String) -> Void)?

    /// Tests: model replies to hand out in order instead of asking Ollama.
    var scriptedReplies: [String]?

    func ask(goal: String, screen: Screen) async throws -> String {
        if scriptedReplies != nil {
            modelCalls += 1
            return scriptedReplies!.isEmpty ? "{\"do\":\"done\",\"say\":\"(script ran out)\"}" : scriptedReplies!.removeFirst()
        }
        // An ongoing conversation: each step only adds what happened and the new screen at the end.
        // Ollama reuses its saved copy of a prompt only when the new one extends it; rebuilding the
        // prompt each step (steps listed near the top) re-read all of it, about 2.5 s on this Mac.
        let system = sees ? prompt + Self.seeing : prompt
        let tooLong = conversation.reduce(0) { $0 + (($1["content"] as? String)?.count ?? 0) } > 15_000 // about 4,000 tokens
        var lines: [String] = []
        if conversation.isEmpty || conversationPart != partIndex || tooLong || conversation.first?["content"] as? String != system {
            conversation = [["role": "system", "content": system]]
            conversationPart = partIndex
            lastScreenKey = ""
            lastScreenText = ""
            lines = parts.count > 1
                ? ["Whole goal: \(whole)",
                   "It has \(parts.count) parts: " + parts.enumerated().map { "\($0.offset + 1). \($0.element)" }.joined(separator: " "),
                   "Now do only part \(partIndex + 1): \(goal)",
                   partIndex < parts.count - 1 ? "When this part is finished, reply done and put in \"say\" anything a later part needs (a time, a name, a number)." : "", ""]
                : ["Goal: \(goal)", ""]
            if !steps.isEmpty {
                lines.append("Steps so far:")
                for (i, step) in steps.suffix(6).enumerated() {
                    lines.append("\(i + 1). " + (step.text.count > (sturdy ? 400 : 120) ? step.text.prefix(sturdy ? 397 : 117) + "..." : step.text))
                }
                lines.append("")
            }
        } else {
            // What happened since the last reply: the step's result, and any notes from the guards.
            let news = steps[min(reported, steps.count)...].map { $0.text.count > 160 ? String($0.text.prefix(157)) + "..." : $0.text }
            lines = news.isEmpty ? ["Nothing was done."] : news
            lines.append("")
        }
        reported = steps.count
        let title = screen.window.width > 0 ? "" : " (no window)"
        // Nothing moved since the last step: say so instead of listing it all again.
        let key = screen.url + "|" + screen.controls.map { $0.labels[0] + ($0.value ?? "") }.joined(separator: "|") + "|" + screen.text
        // After a failure the full list goes again: with only "unchanged", the model forgot the button was there.
        if conversation.count > 1, key == lastScreenKey, screen.picture == nil, !lastFailed {
            lines += ["Screen unchanged since the last step (same controls and numbers).", "", "Next step, or done if the goal is reached?"]
            conversation.append(["role": "user", "content": lines.joined(separator: "\n")])
            return try await send(conversation, screen: screen)
        }
        lastScreenKey = key
        lines.append("Screen now. In front: \(screen.name ?? "nothing")\(title)\(screen.url.isEmpty ? "" : " at \(Self.shortURL(screen.url))")")
        if sturdy, let pid = screen.app?.processIdentifier, let window = AXScanner.window(pid), AXScanner.value(window, "AXFullScreen") as? Bool == true {
            lines.append("(This window is already full screen.)")
        }
        if screen.moreBelow || screen.moreAbove {
            lines.append("(There is more of the page \(screen.moreBelow && screen.moreAbove ? "above and below" : screen.moreBelow ? "below" : "above"): scroll to see it.)")
        }
        if screen.controls.isEmpty {
            lines.append(screen.picture != nil
                ? "Controls: none listed for this window, so there are no ids. To click something, use click_at with its position in the picture."
                : "Controls: none found")
        } else {
            lines.append("Controls:")
            for (i, node) in screen.controls.enumerated() {
                var line = "[\(i + 1)] \(Self.kind(node.role)) \"\(node.labels[0].prefix(40))\""
                if let value = node.value, !value.isEmpty { line += " = \"\(value.prefix(30))\"" }
                if node.focused { line += " (focused)" }
                lines.append(line)
            }
        }
        if !screen.text.isEmpty, screen.text != lastScreenText { lines += ["", "Text:", screen.text] }
        lastScreenText = screen.text
        if screen.picture != nil { lines += ["", "The picture shows the screen now, with each control's number in a yellow box."] }
        lines += ["", "Next step, or done if the goal is reached?"]

        var user: [String: Any] = ["role": "user", "content": lines.joined(separator: "\n")]
        if let picture = screen.picture { user["images"] = [picture] }
        conversation.append(user)
        return try await send(conversation, screen: screen)
    }

    /// A page address without its tracking and session parts, which cost tokens and mean nothing to the model.
    nonisolated static func shortURL(_ url: String) -> String {
        guard var parts = URLComponents(string: url) else { return url }
        parts.queryItems = parts.queryItems?.filter { ["k", "q", "query", "search", "_nkw", "searchTerm"].contains($0.name) }
        if parts.queryItems?.isEmpty == true { parts.queryItems = nil }
        parts.fragment = nil
        let short = parts.string ?? url
        return short.count > 90 ? String(short.prefix(90)) : short
    }

    /// A part that is only graphs, screenshots or sending one needs no list of what is on the screen.
    private func askAlone(goal: String, mayStop: Bool) async throws -> String {
        var lines = ["Whole goal: \(whole)"]
        if parts.count > 1 {
            lines.append("Its parts: " + parts.enumerated().map { "\($0.offset + 1). \($0.element)" }.joined(separator: " "))
            lines.append("Now do only part \(partIndex + 1): \(goal)")
        }
        if extras.namesNobody, !earlier.isEmpty { lines.append("Earlier the user said, only to tell who is meant: " + earlier.joined(separator: " / ")) }
        lines.append(steps.isEmpty ? "\nNo steps so far." : "\nSteps so far:\n" + steps.suffix(8).map { "- " + ($0.failed ? "FAILED: " : "") + $0.text.prefix(300) }.joined(separator: "\n"))
        lines.append("\nNext step, or done if this \(parts.count > 1 ? "part" : "goal") is finished?")
        return try await send([["role": "system", "content": left.alonePrompt(mayStop: mayStop)], ["role": "user", "content": lines.joined(separator: "\n")]], format: left.aloneFormat(mayStop: mayStop))
    }

    private func send(_ messages: [[String: Any]], format: [String: Any]? = nil, screen: Screen = Screen()) async throws -> String {
        if LocalServer.hidesScreen(from: model.name) { throw OllamaClient.Failure.server(LocalServer.screenRefused) }
        var body: [String: Any] = [
            "model": model.name, "messages": messages, "stream": false, "keep_alive": "30m", // never unloads mid-task
            "options": ["num_ctx": contextTokens, "num_predict": 256, "temperature": 0], // a step or a batch of up to 6
        ]
        if let format { body["format"] = format }
        if model.thinks { body["think"] = false }
        if let dump = ProcessInfo.processInfo.environment["CAPSAY_DUMP_REQUEST"],
           let data = try? JSONSerialization.data(withJSONObject: body, options: [.sortedKeys]) { try? data.write(to: URL(fileURLWithPath: dump)) }
        let request = try OllamaClient.request("api/chat", body, timeout: 120)
        let asked = Date()
        let (data, _) = try await OllamaClient.data(for: request)
        modelCalls += 1
        modelSeconds += Date().timeIntervalSince(asked)
        guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let message = root["message"] as? [String: Any] else { throw OllamaClient.Failure.notRunning }
        // Where the model's time went: reading the prompt, or writing the reply.
        lastStats = ["prompt_tokens": (root["prompt_eval_count"] as? NSNumber)?.doubleValue ?? 0,
                     "prompt_ms": ((root["prompt_eval_duration"] as? NSNumber)?.doubleValue ?? 0) / 1e6,
                     "reply_tokens": (root["eval_count"] as? NSNumber)?.doubleValue ?? 0,
                     "reply_ms": ((root["eval_duration"] as? NSNumber)?.doubleValue ?? 0) / 1e6]
        OllamaClient.Recorder.saveStats(lastStats)
        // Some models hand JSON back as a native tool call; put it back in the shape parse() reads.
        var reply = message["content"] as? String ?? ""
        if let call = (message["tool_calls"] as? [[String: Any]])?.first,
           let function = call["function"] as? [String: Any], let name = function["name"] as? String {
            var step = function["arguments"] as? [String: Any] ?? [:]
            if step["do"] == nil { step["do"] = name }
            if let json = try? JSONSerialization.data(withJSONObject: step) { reply = String(decoding: json, as: UTF8.self) }
        }
        Self.trace?("SHOWN:\n\(messages.last?["content"] as? String ?? "")\nANSWER: \(reply)")
        if format == nil { conversation.append(["role": "assistant", "content": reply]) }
        // A picture in the history would be sent again with every step: start over next time instead.
        if screen.picture != nil { conversation = [] }
        return reply
    }

    /// Qwen 3.5 often writes the steps of a batch one after another instead of inside one. They are
    /// the same steps, so they run as a batch. Nil when the reply is one step, or anything else.
    nonisolated static func several(_ reply: String) -> [String: Any]? {
        var steps: [[String: Any]] = [], start: String.Index?, depth = 0, quoted = false, escaped = false
        for i in reply.indices {
            let c = reply[i]
            if quoted {
                if escaped { escaped = false } else if c == "\\" { escaped = true } else if c == "\"" { quoted = false }
            } else if c == "\"", depth > 0 { quoted = true
            } else if c == "{" { if depth == 0 { start = i }; depth += 1
            } else if c == "}", depth > 0 {
                depth -= 1
                guard depth == 0, let from = start else { continue }
                guard let step = parse(String(reply[from...i])) else { return nil }
                steps.append(step)
            }
        }
        guard depth == 0, steps.count > 1 else { return nil }
        // Steps up to the first that needs a look at the screen (done, look, another batch) go now.
        let run = Array(steps.prefix { TaskBatch.allowed.contains($0["do"] as? String ?? "") }.prefix(TaskBatch.maxSteps))
        return run.isEmpty ? steps[0] : run.count == 1 ? run[0] : ["do": "batch", "steps": run]
    }

    nonisolated static func parse(_ reply: String) -> [String: Any]? {
        guard let start = reply.firstIndex(of: "{"), let end = reply.lastIndex(of: "}"), start < end else { return nil }
        guard let object = try? JSONSerialization.jsonObject(with: Data(reply[start...end].utf8)) as? [String: Any] else { return nil }
        if object["do"] == nil, let action = object["action"] { var o = object; o["do"] = action; return o }
        return object["do"] is String ? object : nil
    }

    /// For "add X to my cart" on a shop: the address of X's search results.
    nonisolated static func searchPage(for goal: String) -> (item: String, url: URL)? {
        let pages = ["www.amazon.com": "https://www.amazon.com/s?k=", "www.ebay.com": "https://www.ebay.com/sch/i.html?_nkw=",
                     "www.walmart.com": "https://www.walmart.com/search?q=", "www.target.com": "https://www.target.com/s?searchTerm="]
        guard let host = site(in: goal)?.host, let base = pages[host] else { return nil }
        let pattern = #"(?i)\b(?:add|put|place|get|throw)\s+(?:(?:a|an|some|the|me)\s+)?(?:(?:pack|box|set) of\s+)?(?:(?:cheapest|best)\s+)?(.+?)\s+(?:to|in|into)\s+(?:my |the )?(?:[\w.]+ )?(?:shopping )?(?:cart|card|basket|bag)\b"#
        guard let regex = try? NSRegularExpression(pattern: pattern), let match = regex.firstMatch(in: goal, range: NSRange(goal.startIndex..., in: goal)),
              let range = Range(match.range(at: 1), in: goal) else { return nil }
        let item = String(goal[range])
            .replacingOccurrences(of: #"(?i)\bdouble[ -]a\b"#, with: "AA", options: .regularExpression)
            .replacingOccurrences(of: #"(?i)\btriple[ -]a\b"#, with: "AAA", options: .regularExpression)
        guard !["it", "this", "that", "them", "these", "those", "one"].contains(item.lowercased()),
              let query = item.addingPercentEncoding(withAllowedCharacters: .alphanumerics), let url = URL(string: base + query) else { return nil }
        return (item, url)
    }

    /// The goal without its opening clause: "go to Amazon and add AA batteries to my cart" →
    /// "add AA batteries to my cart (on Amazon)". Unchanged when there is no such clause.
    nonisolated static func afterOpening(_ goal: String) -> String {
        let pattern = #"(?i)^\s*(?:please\s+|can you\s+|could you\s+)*(?:go to|open|visit|head to|go on|get on|use)\s+(?:the\s+)?([\w.' -]{2,30}?)(?:\s+(?:website|site|app))?\s*(?:,\s*)?(?:and|then|,)\s+(?:then\s+)?"#
        guard let range = goal.range(of: pattern, options: .regularExpression) else { return goal }
        let site = goal[range].replacingOccurrences(of: pattern, with: "$1", options: .regularExpression).trimmingCharacters(in: .whitespaces)
        let rest = goal[range.upperBound...].trimmingCharacters(in: .whitespacesAndNewlines)
        guard rest.count > 3 else { return goal }
        return rest.lowercased().contains(site.lowercased()) ? rest : "\(rest) (on \(site))"
    }

    /// The website a goal names: "on Amazon", "go to youtube", "ebay.com".
    nonisolated static func site(in goal: String) -> URL? {
        let known = ["amazon": "www.amazon.com", "youtube": "www.youtube.com", "ebay": "www.ebay.com", "walmart": "www.walmart.com",
                     "target": "www.target.com", "best buy": "www.bestbuy.com", "etsy": "www.etsy.com", "reddit": "www.reddit.com",
                     "netflix": "www.netflix.com", "wikipedia": "www.wikipedia.org", "github": "github.com", "gmail": "mail.google.com",
                     "google flights": "www.google.com/travel/flights", "doordash": "www.doordash.com", "instacart": "www.instacart.com"]
        let lower = goal.lowercased()
        if let domain = lower.range(of: #"\b[a-z0-9-]+(?:\.[a-z0-9-]+)*\.(?:com|org|net|edu|io|co|gov|dev|app)\b"#, options: .regularExpression) {
            return URL(string: "https://" + lower[domain])
        }
        for (name, host) in known where lower.range(of: "\\b\(name)\\b", options: .regularExpression) != nil {
            return URL(string: "https://" + host)
        }
        return nil
    }

    /// The app a part names at its start: "In Messages, text Mom" → Messages.
    nonisolated static func partApp(_ part: String) -> String? {
        guard let range = part.range(of: #"^(?:In|Open|Using|On) (?:the )?([A-Z][\w.]*(?: [A-Z][\w.]*){0,2})(?: app)?(?:,| and| to)"#, options: .regularExpression)
        else { return nil }
        let words = part[range].split(separator: " ").dropFirst().filter { !["the", "app", "and", "to"].contains($0.lowercased().trimmingCharacters(in: .punctuationCharacters)) }
        let name = words.joined(separator: " ").trimmingCharacters(in: .punctuationCharacters.union(.whitespaces))
        // Websites are opened by site(in:), not as apps.
        return name.isEmpty || name.contains(".") || site(in: name) != nil ? nil : name
    }

    /// The step typed a whole sum: `Typed "48*12="`.
    nonisolated static func workedOut(_ step: String) -> Bool { step.range(of: #"^Typed .*=\W*$"#, options: .regularExpression) != nil }

    /// The goal is to search in this app, and says nothing of the web.
    nonisolated static func searchesInside(_ app: String, goal: String) -> Bool {
        let goal = goal.lowercased()
        return !app.isEmpty && goal.contains(app.lowercased())
            && goal.range(of: #"\b(?:search|find|look (?:up|for))\b"#, options: .regularExpression) != nil
            && goal.range(of: #"\b(?:web|online|internet|google|browser)\b"#, options: .regularExpression) == nil
    }

    nonisolated static func isSearchBox(_ field: AXScanner.Node) -> Bool {
        field.role == "AXSearchField" || field.labels.contains { $0.lowercased() == "search" }
    }

    private func equals(_ step: [String: Any], on screen: Screen) -> Bool {
        if let keys = step["keys"] as? [String] { return keys.count == 1 && ["enter", "return", "="].contains(keys[0].lowercased()) }
        guard step["do"] as? String == "click", let id = Self.number(step["id"]).map({ Int($0) }), screen.controls.indices.contains(id - 1) else { return false }
        return screen.controls[id - 1].labels.contains { $0.lowercased() == "equals" }
    }

    /// The app a job starts by opening: "open Calculator and work out ..." is Calculator.
    nonisolated static func firstApp(_ part: String) -> String? {
        guard let regex = try? NSRegularExpression(pattern: #"^(?i)(?:please )?(?:open|launch|start|go to|switch to)(?: up)? (?:the |my )?(.{2,30}?)(?: app)?(?:,|,? and|,? then|$)(?:\s|$)"#),
              let m = regex.firstMatch(in: part, range: NSRange(part.startIndex..., in: part)), let r = Range(m.range(at: 1), in: part) else { return nil }
        return String(part[r])
    }

    /// The part's first words only look like an app: "In Desmos, graph ..." names a website, and the
    /// whole job once ended there. What can't be opened is one failed step, and the model goes on from it.
    private func start(in app: String) async throws {
        do { try await switchTo(app) } catch where sturdy && !(error is CancellationError) {
            switch error as? ActionExecutor.Failure {
            case .cancelled, .moved, .permission, .refused: throw error
            case .noApp: steps.append(Step(text: Self.notAnApp(app), failed: true))
            default: steps.append(Step(text: "Opening \(app) failed: \(error.localizedDescription) Try a different way.", failed: true))
            }
        }
    }

    nonisolated static func notAnApp(_ name: String) -> String {
        "There is no app called \(name) on this Mac. If it is a website, go to it with open_url; if you don't know the address, use search."
    }

    private func switchTo(_ app: String) async throws {
        let front = world == nil ? NSWorkspace.shared.frontmostApplication : nil
        if let front, front.localizedName?.lowercased() == app.lowercased(), !sturdy || ActionExecutor.hasWindow(front.processIdentifier) { return }
        let done: String
        if let world {
            done = try await world.perform(["do": "open_app", "app": app])
        } else {
            guard let actions = try? MacAction.parse(String(decoding: try JSONSerialization.data(withJSONObject: ["action": "open_app", "app": app]), as: UTF8.self)),
                  let action = actions.first else { return }
            done = try await executor.run(action)
            try await ScreenSettle.waitAX(after: "open_app", pid: NSWorkspace.shared.frontmostApplication?.processIdentifier)
            // An app is in front before its window is up, and words typed then went nowhere.
            for _ in 0..<15 where sturdy {
                if let pid = NSWorkspace.shared.frontmostApplication?.processIdentifier, ActionExecutor.hasWindow(pid) { break }
                try await Task.sleep(for: .milliseconds(200))
            }
        }
        steps.append(Step(text: done, failed: false))
        onDone(done, false)
    }

    nonisolated static func isSubmitClick(_ step: [String: Any], after previous: [String: Any], on screen: Screen) -> Bool {
        guard step["do"] as? String == "click", previous["do"] as? String == "type", previous["enter"] as? Bool == true else { return false }
        var label = (step["label"] as? String) ?? ""
        if label.isEmpty, let id = int(step["id"]), id >= 1, id <= screen.controls.count { label = screen.controls[id - 1].labels[0] }
        return ["go", "search", "submit", "search amazon", "search google"].contains(label.lowercased().trimmingCharacters(in: .whitespaces))
    }

    // MARK: Relevance

    nonisolated static func keywords(_ text: String) -> Set<String> {
        let stop: Set<String> = ["the", "a", "an", "to", "my", "in", "on", "of", "for", "and", "or", "it", "this", "that", "me", "i", "with",
                                 "at", "by", "from", "is", "be", "do", "go", "please", "can", "you", "your", "then", "add", "find", "get"]
        let words = text.lowercased().split { !$0.isLetter && !$0.isNumber }.map(String.init)
        var out = Set(words.filter { !stop.contains($0) && ($0.count > 1 || $0.first?.isNumber == true) })
        // "double A" is how people say AA.
        if text.lowercased().contains("double a") { out.insert("aa") }
        if text.lowercased().contains("triple a") { out.insert("aaa") }
        return out
    }

    /// The controls most worth showing: those that share words with the goal, then fields and the
    /// buttons a task tends to need, then the rest in screen order. Shown in screen order.
    nonisolated static func relevant(_ controls: [AXScanner.Node], to goal: String, limit: Int) -> [AXScanner.Node] {
        guard controls.count > limit else { return controls }
        let want = keywords(goal)
        let usual = ["add to cart", "add to basket", "search", "go", "submit", "continue", "next", "sign in", "save", "send", "done", "ok", "sort"]
        func score(_ n: AXScanner.Node) -> Int {
            let label = n.labels.joined(separator: " ").lowercased()
            var s = keywords(label).intersection(want).count * 3
            if ["AXTextField", "AXSearchField", "AXComboBox", "AXTextArea"].contains(n.role) { s += 2 }
            if usual.contains(where: { label == $0 || label.hasPrefix($0 + " ") }) { s += 2 }
            if n.focused { s += 2 }
            return s
        }
        let ranked = controls.enumerated().sorted { a, b in
            let sa = score(a.element), sb = score(b.element)
            return sa != sb ? sa > sb : a.offset < b.offset
        }
        return ranked.prefix(limit).sorted { $0.offset < $1.offset }.map(\.element)
    }

    /// The window's own buttons, by what they do. macOS describes the green one as "this button also
    /// has an action to zoom the window", and the model never found it.
    private static func named(_ node: AXScanner.Node) -> AXScanner.Node {
        guard node.role == "AXButton", !node.inWeb,
              let name = ["AXFullScreenButton": "make the window full screen", "AXCloseButton": "close the window", "AXMinimizeButton": "minimize the window",
                          "AXZoomButton": "zoom the window"][AXScanner.value(node.element, kAXSubroleAttribute) as? String ?? ""] else { return node }
        return AXScanner.Node(element: node.element, role: node.role, labels: [name] + node.labels, box: node.box, url: node.url, inWeb: false, inHeading: node.inHeading, order: node.order)
    }

    /// The window's text, keeping first the pieces that mention the goal's words or a price.
    nonisolated static func relevantText(_ pieces: [String], to goal: String, limit: Int) -> String {
        let all = pieces.joined(separator: " ")
        guard all.count > limit else { return all }
        let want = keywords(goal)
        let marked = pieces.enumerated().map { (index: $0.offset, text: $0.element,
                                                hit: !keywords($0.element).isDisjoint(with: want) || $0.element.contains("$")) }
        var chosen: [(index: Int, text: String)] = [], used = 0
        for piece in marked.filter(\.hit) + marked.filter({ !$0.hit }) where used + piece.text.count + 1 <= limit {
            chosen.append((piece.index, piece.text))
            used += piece.text.count + 1
        }
        return chosen.sorted { $0.index < $1.index }.map(\.text).joined(separator: " ")
    }

    // MARK: Planning

    /// A job that spans apps or pages is split into parts first: a small model does one part well
    /// and loses the thread across many. One quick call; a simple goal stays one part.
    private func plan(_ goal: String) async throws -> [String] {
        guard scriptedReplies == nil, Self.mayNeedParts(goal) else { return [goal] }
        onStep("Planning", nil)
        let messages: [[String: Any]] = [
            // The same system prompt as the steps, so Ollama's saved copy of it carries into the first step.
            ["role": "system", "content": sees ? basePrompt + Self.seeing : basePrompt],
            ["role": "user", "content": Self.planPrompt + "\n\nGoal: " + goal],
        ]
        var body: [String: Any] = ["model": model.name, "messages": messages, "stream": false, "keep_alive": ActionEngine.keepAlive,
                                   "options": ["num_ctx": contextTokens, "num_predict": 200, "temperature": 0]]
        if model.thinks { body["think"] = false }
        let asked = Date()
        guard let request = try? OllamaClient.request("api/chat", body, timeout: 60),
              let (data, _) = try? await OllamaClient.data(for: request) else { try Task.checkCancellation(); return [goal] }
        modelCalls += 1
        modelSeconds += Date().timeIntervalSince(asked)
        try Task.checkCancellation()
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let content = (root["message"] as? [String: Any])?["content"] as? String else { return [goal] }
        let parts = Self.parts(from: content, goal: goal)
        // "Open the Maps app" was all that was left of "open Maps and find coffee near me".
        let dropped = parts.count == 1 && ActionEngine.jobs(in: parts[0]) < ActionEngine.jobs(in: goal)
        return sturdy && (dropped || Self.staysInOneApp(parts, goal: goal)) ? [goal] : parts
    }

    /// "Open Calculator and add 19.99 and 24.50" came back as five parts, one per key. Parts are for jobs
    /// that move between apps or sites; inside one app the steps are enough.
    nonisolated static func staysInOneApp(_ parts: [String], goal: String) -> Bool {
        guard parts.count > 1, let first = firstApp(goal)?.lowercased() else { return false }
        let others = parts.compactMap { partApp($0) ?? firstApp($0) }.map { $0.lowercased() }.filter { $0 != first && $0 != first + " app" }
        return others.isEmpty && !parts.contains { site(in: $0) != nil }
    }

    /// More than one clause: "..., then ...", "... and text Mom ...".
    nonisolated static func mayNeedParts(_ goal: String) -> Bool {
        goal.range(of: #"(?i)(,|;|\band then\b|\bthen\b|\band\b.*\b(?:open|text|send|email|add|make|create|put|copy|save|go|search|find|write)\b)"#,
                   options: .regularExpression) != nil
    }

    nonisolated static func parts(from reply: String, goal: String) -> [String] {
        guard let start = reply.firstIndex(of: "{"), let end = reply.lastIndex(of: "}"), start < end,
              let object = try? JSONSerialization.jsonObject(with: Data(reply[start...end].utf8)) as? [String: Any],
              let list = object["parts"] as? [String] else { return [goal] }
        let clean = list.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        return clean.isEmpty || clean.count > 6 ? [goal] : clean
    }

    static let planPrompt = #"""
    Split the user's goal for operating their Mac into parts, in order. A part is what gets done in one app or on one website. Keep exact names, times, numbers and text from the goal in each part, and say in a part when it needs something found in an earlier part. A goal that stays in one app or page is a single part. At most 6 parts.
    Reply with ONLY JSON: {"parts":["...","..."]}
    Example: find the dentist time in my Notes note Plans, add it to Calendar as Dentist, then text Mom the time -> {"parts":["In Notes, open the note Plans and find the dentist appointment time","In Calendar, add an event called Dentist at the time found in part 1","In Messages, text Mom the dentist time found in part 1"]}
    Example: sign me up for the newsletter on this page as Alex Kim -> {"parts":["Sign up for the newsletter on this page as Alex Kim"]}
    """#

    // MARK: Guards

    /// A number in the final answer that no screen showed. Single digits are left alone ("opened 1 note").
    nonisolated static func unseenNumber(in say: String, seen: String) -> String? {
        func plain(_ text: String) -> String { text.replacingOccurrences(of: #"(?<=\d)[,\s\u{200E}\u{202F}](?=\d{3})"#, with: "", options: .regularExpression) }
        let known = plain(seen), text = plain(say)
        var from = text.startIndex
        while let r = text.range(of: #"\d+(?:\.\d+)?"#, options: .regularExpression, range: from..<text.endIndex) {
            from = r.upperBound
            let number = String(text[r])
            // 533.34 for 533.3372 on screen: compared without the last, rounded, decimal.
            let stem = number.contains(".") ? String(number.dropLast()) : number
            if number.count > 1, !known.contains(stem) { return number }
        }
        return nil
    }

    /// An email address, a time or a long number about to be typed that nobody gave: small models fill
    /// a gap with one from an example or thin air. Dates are left alone, since "Friday" may become one.
    nonisolated static func inventedDetail(in step: [String: Any], seen: String) -> String? {
        let typed = ([step] + (step["steps"] as? [[String: Any]] ?? [])).filter { $0["do"] as? String == "type" }.compactMap { $0["text"] as? String }
        let known = seen.lowercased(), digits = known.filter(\.isNumber)
        func found(_ pattern: String, in text: String) -> [String] {
            var from = text.startIndex, all: [String] = []
            while let r = text.range(of: pattern, options: .regularExpression, range: from..<text.endIndex) { all.append(String(text[r])); from = r.upperBound }
            return all
        }
        for text in typed.map({ $0.lowercased() }) {
            // A placeholder copied from the instructions.
            if text.range(of: #"^\s*(?:\.{3}|…|<[^<>]*>|\[[^\[\]]*\])\s*$"#, options: .regularExpression) != nil, !known.contains(text) || text.contains("...") { return text }
            for email in found(#"[^\s@,;:]+@[^\s@,;]+"#, in: text) where !known.contains(email) { return email }
            for time in found(#"\b\d{1,2}:\d{2}\b"#, in: text) {
                let parts = time.split(separator: ":"), hour = Int(parts[0]) ?? 0, minutes = parts[1]
                let hours = Set([hour, hour > 12 ? hour - 12 : hour + 12, hour])
                let known = hours.contains { h in known.range(of: "\\b0?\(h):\(minutes)\\b", options: .regularExpression) != nil
                    || minutes == "00" && known.range(of: "\\b0?\(h)\\b", options: .regularExpression) != nil }
                if !known { return time }
            }
            for number in found(#"\d[\d\-() ]{1,}\d"#, in: text).map({ $0.filter(\.isNumber) }) where number.count > 4 && !digits.contains(number) { return number }
        }
        return nil
    }

    /// "Done, it worked" right after a step that failed: nothing on screen showed that.
    nonisolated static func claimsSuccessAfterFailure(lastFailed: Bool, say: String) -> Bool {
        lastFailed && say.range(of: #"(?i)\b(?:couldn't|could not|can't|cannot|unable|failed|didn't|did not|not able|stopped|problem|isn't|wasn't)\b"#,
                                options: .regularExpression) == nil
    }

    /// A done that talks about what comes next, or about a button that is only visible.
    nonisolated static func soundsUnfinished(_ say: String) -> Bool {
        let patterns = [#"(?i)\b(?:next|then|now),? (?:i'll|i will|i need to|i'm going to|let's|we'll|proceed|go|open|text|send|move on)\b"#,
                        #"(?i)\bproceed to\b"#,
                        // Handing the rest to the person: "you can now browse the results and add items".
                        #"(?i)\b(?:you can now|now you can|you may now|you can (?:browse|add|choose|select|pick|click|go)|you(?:'ll| will)? need to|next,? you)\b"#,
                        #"(?i)\bi (?:will|'ll|need to|still need to|am going to) (?:now |then |next )?(?:add|click|open|type|go|send|press|fill|enter|select|create|save|text|search|find|navigate)\b"#,
                        #"(?i)\b(?:still (?:need|have) to|remaining step|not (?:yet )?(?:finished|complete|done))\b"#,
                        #"(?i)\b(?:button|link) is (?:visible|available|shown|ready)\b"#]
        return patterns.contains { say.range(of: $0, options: .regularExpression) != nil }
    }

    struct StepTookTooLong: LocalizedError {
        var errorDescription: String? { "That step took too long; the app may be busy" }
    }

    /// One step may not hold the task up longer than this.
    nonisolated(unsafe) static var stepLimit: Duration = .seconds(3)

    /// Runs `work`, giving up after `limit`. The work isn't stopped (an app call can't be), but
    /// the task moves on and learns the step took too long.
    /// Time spent waiting for a yes or no doesn't count.
    static func limited<T>(_ limit: Duration, unless waiting: @escaping @MainActor () -> Bool = { false }, _ work: @escaping @MainActor () async throws -> T) async throws -> T {
        let once = OnceFlag()
        return try await withCheckedThrowingContinuation { continuation in
            Task { @MainActor in
                do {
                    let value = try await work()
                    if !once.done { once.done = true; continuation.resume(returning: value) }
                } catch {
                    if !once.done { once.done = true; continuation.resume(throwing: error) }
                }
            }
            Task { @MainActor in
                try? await Task.sleep(for: limit)
                while !once.done, waiting() { try? await Task.sleep(for: .seconds(1)) }
                if !once.done { once.done = true; continuation.resume(throwing: StepTookTooLong()) }
            }
        }
    }

    // MARK: Batches

    /// Runs a batch without asking the model. Numbers point at the screen the batch was planned
    /// on; after the first step they are looked up again by label, since the screen may have moved.
    /// Returns what was done, and what went wrong if anything did.
    private func run(_ batch: TaskBatch, on first: Screen) async throws -> (String, String?) {
        var done: [String] = []
        for (i, original) in batch.steps.enumerated() {
            try await waitIfPaused()
            let ticket = InputInjector.holds // taken before looking, so a pause during the look counts
            var step = original
            // Typing with Return already submitted: clicking Go/Search too sends the search twice.
            if i > 0, Self.isSubmitClick(step, after: batch.steps[i - 1], on: first) { continue }
            var screen = first
            if i > 0 {
                screen = await look(picture: false)
                // A bot check appeared mid-batch: leave the rest to the main loop, which pauses for the person.
                if Self.isHumanCheck(screen) { return (done.joined(separator: "; "), nil) }
                if let id = Self.int(step["id"]), (1...max(1, first.controls.count)).contains(id), id <= first.controls.count {
                    let label = first.controls[id - 1].labels[0]
                    step["id"] = nil
                    step["label"] = label
                    // Three "Add to Cart" buttons: keep which one it was.
                    step["occurrence"] = first.controls[..<(id - 1)].filter { TaskBatch.fold($0.labels[0]) == TaskBatch.fold(label) }.count
                }
            }
            do {
                done.append(try await Self.limited(Self.stepLimit) {
                    try await InputInjector.$since.withValue(ticket) { try await self.perform(step, on: screen) }
                })
                if Self.isAddToCart(Self.clickedLabel(step, on: screen)) { addedToCart = true }
                try await ScreenSettle.waitAX(after: step["do"] as? String ?? "", pid: screen.app?.processIdentifier)
            } catch let held as InputInjector.Held {
                if done.isEmpty { throw held }
                return (done.joined(separator: "; ") + "; the rest wasn't done because the user paused", nil)
            } catch ActionExecutor.Failure.cancelled {
                throw ActionExecutor.Failure.cancelled
            } catch let error as ActionExecutor.Failure where error.endsTask {
                throw error
            } catch {
                let summary = done.isEmpty ? "Started a batch" : done.joined(separator: "; ")
                var hint = ""
                if case ActionExecutor.Failure.notFound = error { hint = " It may still be loading: wait, then try that step again." }
                return (summary, "step \(i + 1) of the batch (\(Self.describe(step))) failed: \(error.localizedDescription).\(hint)")
            }
        }
        let summary = done.joined(separator: "; ")
        guard !batch.expect.isEmpty else { return (summary, nil) }
        onStep("Checking for \(batch.expect.description)", nil)
        let deadline = ContinuousClock.now + .milliseconds(Int(batch.timeout * 1000))
        repeat {
            let now = await look(picture: false)
            if batch.expect.isMet(text: now.text, controls: now.controls.map { $0.labels.joined(separator: " ") },
                                  url: now.url, app: now.name ?? "") { return (summary + " (checked)", nil) }
            try await Task.sleep(for: .milliseconds(250))
        } while ContinuousClock.now < deadline
        return (summary, "expected \(batch.expect.description), but it didn't appear")
    }

    /// The control on screen best matching a label the model gave: exact first, then contained.
    nonisolated static func control(_ label: String, in controls: [AXScanner.Node], occurrence: Int = 0) -> AXScanner.Node? {
        let want = TaskBatch.fold(label.trimmingCharacters(in: .whitespaces))
        guard !want.isEmpty else { return nil }
        let exact = controls.filter { $0.labels.contains { TaskBatch.fold($0) == want } }
        if occurrence > 0, occurrence < exact.count { return exact[occurrence] }
        return exact.first
            ?? controls.first { $0.labels.contains { TaskBatch.fold($0).contains(want) } }
    }

    // MARK: Doing

    private func perform(_ step: [String: Any], on screen: Screen) async throws -> String {
        stepNumber += 1
        onProgress(partIndex + 1, parts.count, stepNumber)
        if let world {
            let kind = step["do"] as? String ?? ""
            var resolved = step
            // Numbers and labels resolve as they do on the Mac, so tests see the same mistakes.
            if kind == "click" || kind == "type", step["id"] != nil || step["label"] != nil {
                if let label = step["label"] as? String {
                    let occurrence = Self.int(step["occurrence"]) ?? 0
                    guard let found = Self.control(label, in: screen.controls, occurrence: occurrence) else { throw ActionExecutor.Failure.notFound(label, screen.name ?? "this app") }
                    resolved["target"] = found.labels[0]
                    // Which of several same-named controls, by its number on that screen.
                    if let index = screen.controls.firstIndex(where: { $0.element == found.element && $0.order == found.order }) { resolved["id"] = index + 1 }
                } else {
                    guard let id = Self.int(step["id"]), (1...max(1, screen.controls.count)).contains(id), id <= screen.controls.count else {
                        throw MacAction.Failure.invalid("There is no control with that number.")
                    }
                    resolved["target"] = screen.controls[id - 1].labels[0]
                }
            }
            if let id = Self.int(resolved["id"]), id >= 1, id <= screen.controls.count, kind == "click" {
                try checkCartItem(screen.controls[id - 1], on: screen)
            }
            onStep(Self.describe(step), nil)
            if ["graph", "derivative"].contains(step["do"] as? String), Self.formula(step, last: executor.lastFormula) == nil { throw MacAction.Failure.invalid(Self.notAFormula) }
            let done = try await world.perform(resolved)
            if extras.graph, let formula = Self.formula(step, last: executor.lastFormula) { executor.lastFormula = formula }
            return done
        }
        let kind = step["do"] as? String ?? ""
        let why = (step["why"] as? String).map { " to \($0)" } ?? ""
        func node(_ key: String = "id") throws -> AXScanner.Node {
            if let label = step["label"] as? String {
                guard let found = Self.control(label, in: screen.controls, occurrence: Self.int(step["occurrence"]) ?? 0) else {
                    throw ActionExecutor.Failure.notFound(label, screen.name ?? "this app")
                }
                return found
            }
            guard let id = Self.int(step[key]), (1...screen.controls.count).contains(id) else {
                throw MacAction.Failure.invalid("There is no control with that number.")
            }
            return screen.controls[id - 1]
        }
        switch kind {
        case "graph" where extras.graph, "derivative" where extras.graph:
            guard let formula = Self.formula(step, last: executor.lastFormula) else {
                throw MacAction.Failure.invalid(Self.notAFormula)
            }
            onStep("Graphing \(SpokenMath.readable(formula))", nil)
            if overwrites {
                overwrites = false
                if let done = try? await executor.changeGraph(to: formula) { return done }
            }
            return try await executor.graph(formula)
        case "screenshot" where extras.screenshot:
            onStep("Taking a screenshot", nil)
            return try await executor.screenshot(showing: screen.window)
        case "send" where extras.send:
            onStep("Texting \(step["to"] as? String ?? "them") the screenshot", nil)
            return try await executor.sendScreenshot(to: step["to"] as? String ?? "", text: step["text"] as? String ?? "")
        default: break
        }
        guard let pid = screen.app?.processIdentifier else { throw ActionExecutor.Failure.nothingInFront }
        // Clicking Capsay's panel or bar makes it the front app, and Capsay never acts on itself
        // ("I don't operate system prompts"). Put the task's app back in front first.
        if NSWorkspace.shared.frontmostApplication?.processIdentifier == getpid(), let app = screen.app, !app.isTerminated,
           !["open_app", "open_url", "search"].contains(kind) {
            app.activate()
            for _ in 0..<10 where NSWorkspace.shared.frontmostApplication?.processIdentifier != pid {
                try await Task.sleep(for: .milliseconds(30))
            }
        }
        switch kind {
        case "click":
            let target = try node()
            try checkCartItem(target, on: screen)
            onStep("Clicking \u{201C}\(ActionPolicy.brief(target.labels[0]))\u{201D}\(why)", target.box)
            // In a Mac app, "Search" beside the box is its magnifying glass and does nothing: Return is what searches.
            if sturdy, target.role == "AXButton", target.labels[0].lowercased() == "search", let app = NSWorkspace.shared.frontmostApplication, !AXScanner.isBrowser(app),
               AXScanner.focusedText(pid)?.isEmpty == false {
                _ = try await executor.run(.shortcut(Shortcut(["enter"])!))
                return "Pressed Return to search"
            }
            if target.role == "OCRText" { // seen on screen, not in Accessibility: click where it is
                return try await executor.clickPoint(CGPoint(x: target.box.midX, y: target.box.midY), label: target.labels[0], pid: pid)
            }
            return try await executor.press(target, pid: pid)
        case "click_at":
            guard sees, let area = screen.pictureArea, let x = Self.number(step["x"]), let y = Self.number(step["y"]),
                  (0...1000).contains(x), (0...1000).contains(y) else { throw MacAction.Failure.invalid("That spot isn't on the screen.") }
            let point = CGPoint(x: area.minX + area.width * x / 1000, y: area.minY + area.height * y / 1000)
            let label = Self.label(at: point) ?? "that spot"
            if Self.wantsCart(whole), Self.isAddToCart(label) {
                throw MacAction.Failure.invalid("Click an Add to cart button by its number, not by position.")
            }
            onStep("Clicking \(label == "that spot" ? label : "\u{201C}\(ActionPolicy.brief(label))\u{201D}")\(why)",
                   CGRect(x: point.x - 18, y: point.y - 18, width: 36, height: 36))
            try await Task.sleep(for: .milliseconds(150))
            return try await executor.clickPoint(point, label: label, pid: pid)
        case "type":
            guard let text = step["text"] as? String, !text.isEmpty else { throw MacAction.Failure.invalid("Type what?") }
            var done: String
            if step["id"] != nil || step["label"] != nil {
                let field = try node()
                if sturdy, ["AXButton", "AXMenuItem", "AXCheckBox", "AXRadioButton", "AXLink"].contains(field.role) {
                    throw MacAction.Failure.invalid("\u{201C}\(ActionPolicy.brief(field.labels[0]))\u{201D} is a button, not a field, so nothing was typed. Click it, or leave out id to type on the keyboard")
                }
                onStep("Typing into \u{201C}\(ActionPolicy.brief(field.labels[0]))\u{201D}", field.box)
                if field.role == "OCRText" {
                    _ = try await executor.clickPoint(CGPoint(x: field.box.midX, y: field.box.midY), label: field.labels[0], pid: pid)
                    done = try await executor.run(.type(text))
                } else {
                    done = try await executor.fill(field, text: text, pid: pid) // Accessibility focus, no pointer travel
                }
            } else {
                // Nothing is ready to be typed in, and the search is a click away.
                if sturdy, whole.range(of: #"(?i)\bsearch\b"#, options: .regularExpression) != nil, !ActionPolicy.isTextRole(AXScanner.focus(pid).role),
                   let i = screen.controls.firstIndex(where: { $0.labels.contains { $0.lowercased().hasPrefix("search") } }) {
                    throw MacAction.Failure.invalid("No text field is selected, so nothing was typed. Click \u{201C}\(ActionPolicy.brief(screen.controls[i].labels[0]))\u{201D} [\(i + 1)] first, then type into its field")
                }
                onStep("Typing \u{201C}\(ActionPolicy.brief(text))\u{201D}", nil)
                done = try await executor.run(.type(text))
            }
            // Words left in a Mac app's search box search for nothing until Return.
            let searches = try sturdy && (step["id"] != nil || step["label"] != nil) && Self.isSearchBox(try node())
                && NSWorkspace.shared.frontmostApplication.map(AXScanner.isBrowser) == false
            if step["enter"] as? Bool == true || searches, !(sturdy && text.hasSuffix("=")) { // after an equals sign, Return repeats the sum
                try await Task.sleep(for: .milliseconds(60))
                _ = try await executor.run(.shortcut(Shortcut(["enter"])!))
                done += " and pressed Return"
            }
            return done
        case "key":
            let keys = (step["keys"] as? [String]) ?? (step["key"] as? String).map { $0.components(separatedBy: "+") } ?? []
            guard let shortcut = Shortcut(keys.map { $0.trimmingCharacters(in: .whitespaces).lowercased() }) else {
                throw MacAction.Failure.unknown(keys.joined(separator: " + "))
            }
            onStep("Pressing \(shortcut.label)", nil)
            return try await executor.run(.shortcut(shortcut))
        case "scroll":
            let down = (step["direction"] as? String)?.lowercased() != "up"
            onStep(down ? "Scrolling down" : "Scrolling up", screen.window.width > 0 ? screen.window : nil)
            return try await executor.scroll(down: down, pid: pid)
        case "wait":
            onStep("Waiting for it to load", nil)
            try await ScreenSettle.waitAX(after: "wait", pid: pid)
            return "Waited for the page"
        case "open_app", "open_url", "search":
            // "Open Maps and find coffee": the search is Maps' own, not the web's.
            if sturdy, kind == "search", let query = step["query"] as? String, let app = NSWorkspace.shared.frontmostApplication, !AXScanner.isBrowser(app),
               Self.searchesInside(app.localizedName ?? "", goal: whole) {
                if let i = screen.controls.firstIndex(where: { ActionPolicy.isTextRole($0.role) && Self.isSearchBox($0) }) {
                    return try await perform(["do": "type", "id": i + 1, "text": query, "enter": true], on: screen)
                }
                if let i = screen.controls.firstIndex(where: { $0.labels.contains { $0.lowercased().hasPrefix("search") } }) {
                    throw MacAction.Failure.invalid("That would search the web, not \(app.localizedName ?? "this app"). Click \u{201C}\(ActionPolicy.brief(screen.controls[i].labels[0]))\u{201D} [\(i + 1)], then type into its field")
                }
            }
            var legacy: [String: Any] = [:]
            if kind == "open_app" { legacy = ["action": "open_app", "app": step["app"] ?? ""] }
            if kind == "open_url" { legacy = ["action": "browser_action", "url": step["url"] ?? ""] }
            if kind == "search" { legacy = ["action": "browser_action", "query": step["query"] ?? "", "site": step["site"] ?? "google"] }
            let json = String(decoding: try JSONSerialization.data(withJSONObject: legacy), as: UTF8.self)
            let actions = try MacAction.parse(json)
            onStep(Self.describe(step), nil)
            var done = ""
            for action in actions { done = try await executor.run(action) }
            return done
        default:
            throw MacAction.Failure.unknown(kind)
        }
    }

    /// A purchase step the goal never asked for ends the task instead.
    private func overreach(_ step: [String: Any], screen: Screen, goal: String) -> String? {
        let kind = step["do"] as? String ?? ""
        var label = ""
        if kind == "click", let id = Self.int(step["id"]), (1...max(1, screen.controls.count)).contains(id), id <= screen.controls.count {
            label = screen.controls[id - 1].labels.joined(separator: " ")
        }
        let buying = #"(?i)\b(check ?out|buy now|place (?:your )?order|purchase|pay now|pay \$|complete order|submit order)\b"#
        guard label.range(of: buying, options: .regularExpression) != nil,
              goal.range(of: #"(?i)\b(buy|check ?out|order|purchase|pay)\b"#, options: .regularExpression) == nil else { return nil }
        let last = steps.last(where: { !$0.failed })?.text ?? "Done"
        return "\(last). I stopped before \u{201C}\(ActionPolicy.brief(screen.controls[Self.int(step["id"])! - 1].labels[0]))\u{201D}, since you didn't ask me to buy anything."
    }

    /// The accessible name of whatever is at a point, so the safety rules can judge a click there.
    private static func label(at point: CGPoint) -> String? {
        var element: AXUIElement?
        guard AXUIElementCopyElementAtPosition(AXUIElementCreateSystemWide(), Float(point.x), Float(point.y), &element) == .success,
              let element else { return nil }
        for name in [kAXTitleAttribute, kAXDescriptionAttribute, kAXValueAttribute, kAXHelpAttribute] {
            var value: CFTypeRef?
            if AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success, let text = value as? String, !text.isEmpty {
                return String(text.prefix(80))
            }
        }
        return nil
    }

    // MARK: Words

    nonisolated private static func int(_ value: Any?) -> Int? {
        if let n = value as? Int { return n }
        if let s = value as? String { return Int(s.trimmingCharacters(in: CharacterSet(charactersIn: "[] "))) }
        if let d = value as? Double { return Int(d) }
        return nil
    }

    private static func number(_ value: Any?) -> Double? {
        if let d = value as? Double { return d }
        if let n = value as? Int { return Double(n) }
        if let s = value as? String { return Double(s) }
        return nil
    }

    private static func signature(_ step: [String: Any]) -> String {
        let keys = ["do", "id", "label", "text", "keys", "app", "url", "query", "x", "y", "direction", "formula", "of", "to"]
        var parts = keys.map { "\(step[$0] ?? "")" }
        if let inner = step["steps"], let data = try? JSONSerialization.data(withJSONObject: inner, options: [.sortedKeys]) {
            parts.append(String(decoding: data, as: UTF8.self))
        }
        return parts.joined(separator: "|")
    }

    static func describe(_ step: [String: Any]) -> String {
        let kind = step["do"] as? String ?? ""
        switch kind {
        case "open_app": return "Opening \(step["app"] ?? "the app")"
        case "open_url": return "Going to \(step["url"] ?? "the page")"
        case "graph": return "Graphing \(step["formula"] ?? "the formula")"
        case "derivative": return "Graphing the derivative of \(step["of"] ?? "the formula")"
        case "screenshot": return "Taking a screenshot"
        case "send": return "Sending the screenshot to \(step["to"] ?? "them")"
        case "search": return "Searching for \u{201C}\(step["query"] ?? "")\u{201D}"
        case "click": return (step["label"] as? String).map { "Clicking \u{201C}\($0)\u{201D}" } ?? "Clicking [\(step["id"] ?? "?")]"
        case "type": return "Typing \u{201C}\(ActionPolicy.brief(step["text"] as? String ?? ""))\u{201D}"
        default: return kind.capitalized
        }
    }

    private static func kind(_ role: String) -> String {
        switch role {
        case "AXButton", "AXMenuButton": return "button"
        case "AXLink": return "link"
        case "AXRow": return "row"
        case "AXTextField", "AXSearchField", "AXComboBox": return "field"
        case "AXTextArea": return "text area"
        case "AXStaticText": return "row"
        case "AXTab": return "tab"
        case "AXCheckBox": return "checkbox"
        case "AXRadioButton": return "option"
        case "AXPopUpButton": return "menu"
        case "AXMenuItem", "AXMenuBarItem": return "menu item"
        case "AXSwitch": return "switch"
        case "OCRText": return "text on screen"
        case "AXDisclosureTriangle": return "expander"
        default: return "control"
        }
    }

    // Short on purpose: Ollama re-reads the whole prompt every step for this model (no reuse
    // measured), at about 650 words a second, so every word here costs every step.
    static let prompt = #"""
    You control a Mac step by step to reach the user's goal. Each turn: the goal, steps done, and the screen (app, numbered controls, some text).
    Reply with ONE JSON object only.
    {"do":"batch","steps":[...]} up to 6 obvious steps at once, best for forms and searches: {"do":"batch","steps":[{"do":"type","id":1,"text":"Alex"},{"do":"type","id":2,"text":"a@b.com"},{"do":"click","id":4}]}
    {"do":"click","id":3}
    {"do":"type","id":5,"text":"words","enter":true}  (clicks field 5 first; enter presses Return)
    {"do":"key","keys":["cmd","t"]}
    {"do":"scroll","direction":"down"}
    {"do":"open_app","app":"Notes"}  {"do":"open_url","url":"https://..."}  {"do":"search","query":"..."}  {"do":"wait"}
    {"do":"done","say":"short result for the user"}
    Rules:
    - Use only ids from this list. To type in a field, type with its id; don't click it first.
    - Only what is on screen is listed. If what you need isn't there, scroll to find it.
    - Match the goal exactly: "AA" is not "AAA"; "cheapest" means compare the prices.
    - If a step failed, try another way.
    - Never buy, pay, send, delete or check out unless the goal says to. Never type passwords.
    - Human checks ("I am human", CAPTCHA): reply done saying the user must complete it.
    - Reply done as soon as the steps or screen show the goal is reached. Done ends the task; never use it for progress.
    """#

    /// For Performance. Qwen 3.5 typed the sample email from the prompt above into a real form, so the
    /// examples here hold no values it could copy, and the rules say where a value must come from.
    static let tunedPrompt = #"""
    You work a Mac for the user, one reply at a time, until their goal is reached. Each turn shows what happened and the screen: the app in front, numbered controls, some text.
    Reply with ONE JSON object only, one of:
    {"do":"click","id":N}
    {"do":"type","id":N,"text":"..."}  types into field N, no click needed first. Add "enter":true to press Return after.
    {"do":"type","text":"...","enter":true}  without id, only in an app with no field to type in. In Calculator type the whole sum and an equals sign: 48*12=, or 80*15/100= for a percentage
    {"do":"batch","steps":[...]}  up to 6 of the steps above at once, best for filling in a form
    {"do":"key","keys":["cmd","s"]}  full screen is ctrl cmd f, settings is cmd comma, find is cmd f
    {"do":"scroll","direction":"down"}
    {"do":"open_app","app":"..."}
    {"do":"open_url","url":"https://..."}
    {"do":"search","query":"..."}
    {"do":"wait"}  when something is still loading or a button isn't ready
    {"do":"done","say":"one short spoken sentence on the result"}
    Rules:
    - Every name, email, time and number you type comes from the goal, the steps so far or the screen. If one is missing, look for it; if you can't find it, reply done and say what is missing.
    - Read each control's name before using its number: a person goes in To, the words of a message go in Message.
    - Use only numbers listed now; they change when the screen does. If what you need isn't listed, scroll.
    - Match the goal exactly: "AA" is not "AAA"; "cheapest" means compare the prices.
    - If a step fails, wait and try once more, then try another way.
    - Do only what the goal asks: never make, add or change anything else.
    - A search is done once its results show, whatever they are. Open one only if the goal asks.
    - Never buy, pay, send, delete or check out unless the goal says to. Never type passwords.
    - Human checks ("I am human", CAPTCHA): reply done saying the user must do it.
    - Reply done once the screen shows the goal is reached, not before, and say only what you saw happen.
    """#

    static let seeing = #"""

    No picture comes unless you reply {"do":"look"}. With a picture, click spots that have no id with {"do":"click_at","x":500,"y":300} (0 to 1000 across and down).
    """#
}

/// Stands in for the Mac in the stress tests.
@MainActor
protocol TaskWorld: AnyObject {
    func look() async -> TaskAgent.Screen
    func perform(_ step: [String: Any]) async throws -> String
}

/// Set the first time; for racing a step against its time limit.
@MainActor
final class OnceFlag { var done = false }
