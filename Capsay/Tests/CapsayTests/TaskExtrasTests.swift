import XCTest
@testable import Capsay

final class TaskExtrasTests: XCTestCase {
    private let whole = "graph y equals x squared plus three x plus six in Desmos. also graph its derivative, then take a screenshot and send it to Jordan"

    func testOfferedOnlyWhenTheJobNeedsThem() {
        let all = TaskExtras(goal: whole)
        XCTAssertTrue(all.graph && all.screenshot && all.send)
        for goal in ["open Maps and find coffee near me", "text Mom the dentist time", "add AA batteries to my cart", "open Photos and search for beach"] {
            XCTAssertEqual(TaskExtras(goal: goal).added(to: TaskAgent.tunedPrompt), TaskAgent.tunedPrompt, goal)
        }
        XCTAssertFalse(TaskExtras(goal: "take a screenshot of this page").send)
        XCTAssertFalse(TaskExtras(goal: "email my professor a screenshot").send)
        XCTAssertTrue(TaskExtras(goal: "send that screenshot to Sam").send)
    }

    func testStepsGoFirstInBothPrompts() {
        for prompt in [TaskAgent.tunedPrompt, TaskAgent.prompt] {
            let added = TaskExtras(goal: whole).added(to: prompt)
            XCTAssertLessThan(added.range(of: "\"do\":\"graph\"")!.lowerBound, added.range(of: "\"do\":\"click\"")!.lowerBound)
        }
        for (part, alone) in [("In Desmos, graph the derivative of y = x^2 + 3x + 6", true), ("Take a screenshot of the current screen", true), ("In Messages, text Jordan the screenshot", true),
                              ("In Notes, open the note Plans", false), ("Scroll down and take a screenshot", false), ("Go to wikipedia.org and take a screenshot", false)] {
            XCTAssertEqual(TaskExtras(goal: part, whole: whole).alone, alone, part)
        }
        XCTAssertFalse(TaskExtras(goal: "Text Jordan the screenshot", whole: whole).screenshot)
    }

    func testSendsOnlyToTheNamedPerson() {
        let all = TaskExtras(goal: whole)
        XCTAssertTrue(all.maySend(to: "jordan"))
        for name in ["Sam", "", "Eth", "than", "1"] { XCTAssertFalse(all.maySend(to: name), name) }
    }

    func testWordsSentAreThePersonsOwn() {
        XCTAssertEqual(TaskExtras(goal: whole).words("Here is the graph of y = x^2 + 3x + 6 and its derivative."), "")
        XCTAssertEqual(TaskExtras(goal: "take a screenshot and send it to Sam saying look at this mess").words("Look at this mess"), "Look at this mess")
    }

    func testPartsOfOneStep() {
        func part(_ goal: String) -> TaskExtras { TaskExtras(goal: goal, whole: whole) }
        for goal in ["Calculate the derivative of the function in Desmos", "In Desmos, graph the derivative of the function", "Find the derivative"] {
            XCTAssertTrue(part(goal).onlyDerivative && part(goal).alone && part(goal).single, goal)
        }
        XCTAssertFalse(part("Open Desmos and plot the function y = 3x^3 - 5x").single)
        XCTAssertTrue(part("Open Desmos and plot the function y = 3x^3 - 5x").alone)
        XCTAssertFalse(part("Graph y = x^2 and its derivative in Desmos").onlyDerivative)
        XCTAssertTrue(part("Take a screenshot of the graph and derivative").single)
        XCTAssertFalse(TaskExtras(goal: whole).onlyDerivative)
        for goal in ["Open Desmos", "Open the Messages app", "Go to desmos.com in your browser"] { XCTAssertTrue(TaskExtras(goal: whole).onlyOpens(goal), goal) }
        XCTAssertFalse(TaskExtras(goal: whole).onlyOpens("Open Notes"))
    }

    func testDoneNeedsTheScreenshotSent() {
        let all = TaskExtras(goal: whole)
        XCTAssertNotNil(all.missing(took: true, sent: false))
        XCTAssertNil(all.missing(took: true, sent: true))
        XCTAssertNotNil(TaskExtras(goal: "graph y = x^2 and its derivative").missing(took: false, sent: false, derived: false))
        XCTAssertNil(TaskExtras(goal: "graph y = x^2").missing(took: false, sent: false, derived: false))
        XCTAssertNotNil(TaskExtras(goal: "take a screenshot of this").missing(took: false, sent: false))
        XCTAssertNil(TaskExtras(goal: "graph y = x").missing(took: false, sent: false))
    }

    /// From a real session, 29 December: each of these went wrong.
    func testRealSessionWholeJobInOneRequest() {
        for job in ["graph y equals 3x squared minus 8x plus 2 in Desmos. also graph its derivative. then take a screenshot and send it to Jordandelanie",
                    "take a screenshot and text it to Mom", "can you plot y equals x cubed and its derivative", "open desmos and graph sine of x then send Sam a screenshot",
                    "grab a screenshot of this and share it with Priya", "draw a circle in desmos, radius 7", "graph a circle with radius 2"] { XCTAssertTrue(TaskExtras.isJob(job), job) }
        for plain in ["take a screenshot", "graph y equals x squared", "what is the derivative of x squared", "what does the graph of the derivative show", "text Mom I'm late",
                      "explain the graph and the derivative", "how do I take a screenshot and send it", "open Photos", "did you send the screenshot", "draw a circle", "what line is this graph", "open desmos"] { XCTAssertFalse(TaskExtras.isJob(plain), plain) }
    }

    func testThatScreenshotIsTheOneThereIs() {
        for goal in ["send that screenshot to Jordan Delanie", "text the screenshot to Sam", "send my last screenshot to Mom"] { XCTAssertFalse(TaskExtras(goal: goal).screenshot, goal) }
        for goal in ["send Jordan a screenshot", "text Mom a screenshot of this", "take a screenshot and send that screenshot to Sam"] { XCTAssertTrue(TaskExtras(goal: goal).screenshot, goal) }
    }

    func testItsDerivativeIsOfTheLastFormula() {
        let last = SpokenMath.written("y = 3x^2 - 8x + 2")
        for words in ["graph, its derivative", "graph its derivative", "plot the derivative", "graph the derivative of that"] {
            XCTAssertEqual(SpokenMath.request(words, last: last), SpokenMath.written("derivative of 3x^2 - 8x + 2"), words)
        }
        XCTAssertNil(SpokenMath.request("graph its derivative"))
        for goal in ["graph its derivative", "also graph the derivative", "graph the derivative of that function"] { XCTAssertTrue(TaskExtras(goal: goal).ofLast, goal) }
        for goal in ["graph the derivative of x squared", "graph the derivative of y = 3x", "graph the derivative of the first one", "graph y = x and its derivative"] { XCTAssertFalse(TaskExtras(goal: goal).ofLast, goal) }
    }

    func testCannotStopBeforeTrying() {
        let send = TaskExtras(goal: "send that screenshot to Jordan")
        XCTAssertTrue(send.untried([], derived: false))
        XCTAssertFalse(send.untried(["send"], derived: false))
        let all = TaskExtras(goal: whole)
        XCTAssertTrue(all.untried(["graph", "derivative", "screenshot"], derived: true))
        XCTAssertFalse(all.left(done: [], derived: true).send) // the picture first
        XCTAssertTrue(all.left(done: ["screenshot"], derived: true).send)
        XCTAssertFalse(all.left(done: ["screenshot"], derived: true).derivative)
    }

    func testOrderComesFromTheWords() {
        XCTAssertEqual(TaskExtras(goal: whole).stages, ["graph", "derivative", "screenshot", "send"])
        XCTAssertEqual(TaskExtras(goal: "graph, its derivative").stages, ["derivative"])
        XCTAssertEqual(TaskExtras(goal: "send Sam a pic of my screen").stages, ["screenshot", "send"])
        for goal in ["open Notes and take a screenshot", "graph y = x, take a screenshot, then graph y = 2x and take another screenshot"] { XCTAssertNil(TaskExtras(goal: goal).stages, goal) }
        XCTAssertTrue(TaskExtras(goal: "graph 3x squared minus 8x plus 2 and also x cubed").severalGraphs)
        for goal in [whole, "graph y equals x squared plus three x and its derivative"] { XCTAssertFalse(TaskExtras(goal: goal).severalGraphs, goal) }
    }

    func testReadsTheFormulasItself() {
        func f(_ s: String) -> String? { SpokenMath.written(s) }
        XCTAssertEqual(TaskExtras(goal: whole).formulas, [f("y=x^2+3x+6")!])
        XCTAssertEqual(TaskExtras(goal: "Graph 3 x squared minus 8 x plus 2, then graph x cubed, then take a screenshot and send it to Mom").formulas, [f("3x^2-8x+2")!, f("x^3")!])
        XCTAssertEqual(TaskExtras(goal: "plot sine of x and its derivative on desmos").formulas, [f("sin(x)")!])
        XCTAssertNil(TaskExtras(goal: "graph a parabola in desmos and take a screenshot").formulas)
    }

    func testShapesHaveTheirOwnEquations() {
        func eq(_ json: String) -> String? {
            ((try? JSONSerialization.jsonObject(with: Data(json.utf8))) as? [String: Any]).flatMap(GraphShape.equation)
        }
        for (json, want) in [(#"{"a":"circle","at":[0,0],"radius":2}"#, "x^2+y^2=4"), (#"{"a":"circle","at":[1,-3],"radius":2.5}"#, "(x-1)^2+(y+3)^2=6.25"),
                             (#"{"a":"ellipse","at":[0,0],"width":6,"height":4}"#, "x^2/9+y^2/4=1"), (#"{"a":"parabola","at":[2,5],"opens":"down"}"#, "y=-(x-2)^2+5"),
                             (#"{"a":"parabola","at":[0,0],"opens":"right"}"#, "x=y^2"), (#"{"a":"line","points":[[0,1],[2,5]]}"#, "y=2x+1"), (#"{"a":"line","points":[[3,1],[3,5]]}"#, "x=3"),
                             (#"{"a":"line","point":[0,-3],"slope":-0.5}"#, "y=-0.5x-3"), (#"{"a":"vertical line","x":3}"#, "x=3")] {
            XCTAssertEqual(eq(json), want)
            XCTAssertNotNil(SpokenMath.written(want), want)
        }
        for bad in [#"{"a":"circle","at":[0,0],"radius":0}"#, #"{"a":"line","points":[[1,1],[1,1]]}"#] { XCTAssertNil(eq(bad), bad) }
        XCTAssertNotNil(SpokenMath.written("(x^2+y^2-1)^3=x^2*y^3"))
        for one in ["graph a circle centered at 1, 3 with radius 5", "graph a line through 0 1 and 2 5 in desmos", "graph a parabola that opens down with its vertex at 2, 5"] { XCTAssertFalse(TaskExtras(goal: one).severalGraphs, one) }
        for more in ["graph a circle of radius 2 and a line with slope 1", "graph two circles", "graph a circle with radius 3 and y equals x"] { XCTAssertTrue(TaskExtras(goal: more).severalGraphs, more) }
    }

    func testInequalitiesAndMore() {
        for (said, want) in [("y is less than 2x plus 1", "y<2x+1"), ("y >= x^2", "y\\ge x^{2}"), ("y = |x|", "y=\\left|x\\right|"), ("r equals 1 plus cosine theta", "r=1+\\cos\\left(\\theta \\right)")] { XCTAssertEqual(SpokenMath.written(said), want) }
    }

    func testSendItToHim() {
        XCTAssertFalse(TaskExtras(goal: "take a screenshot and share it with her").maySend(to: "her"))
        let job = TaskExtras(goal: "take a screenshot and send it to him")
        XCTAssertTrue(job.maySend(to: "Jordan", earlier: ["text Jordan I'm on my way"]))
        XCTAssertFalse(job.maySend(to: "Marcus", earlier: ["text Jordan I'm on my way"]))
        XCTAssertFalse(TaskExtras(goal: "take a screenshot and send it to Sam").maySend(to: "Jordan", earlier: ["text Jordan hi"]))
    }

    func testNamesHeardWrong() {
        let people = ["Mom", "Jordan Delaney", "Jordan Brooks", "Priya Nair", "Marcus Lee", "Elena Isaacs"]
        for name in ["Jordandelanie", "Jordan Delanie", "Jordandelaney"] { XCTAssertEqual(ContactFinder.soundalike(name, from: people), 1, name) }
        for name in ["Jordan", "Nathaniel", "Elizabeth", "Alexander", "Christopher"] { XCTAssertNil(ContactFinder.soundalike(name, from: people), name) }
    }

    func testFormulasAsTheModelWritesThem() {
        for (text, latex) in [("y = x^2 + 3x + 6", "y=x^{2}+3x+6"), ("y=x^{2}+3x+6", "y=x^{2}+3x+6"), ("x**2+3x+6", "x^{2}+3x+6"),
                              ("derivative of y=x^2+3x+6", "\\frac{d}{dx}\\left(x^{2}+3x+6\\right)"), ("derivative of x^2+3x+6", "\\frac{d}{dx}\\left(x^{2}+3x+6\\right)"),
                              ("d/dx(x^2+3x+6)", "\\frac{d}{dx}\\left(x^{2}+3x+6\\right)"), ("\\frac{d}{dx}(x^2+3x+6)", "\\frac{d}{dx}\\left(x^{2}+3x+6\\right)"),
                              ("y' = 2x+3", "y=2x+3"), ("f(x) = sin(x)", "y=\\sin\\left(x\\right)"), ("$\\sin(x)$", "\\sin\\left(x\\right)")] {
            XCTAssertEqual(SpokenMath.written(text), latex, text)
        }
        XCTAssertNotNil(SpokenMath.written("\\frac{1}{x}"))
        XCTAssertNil(SpokenMath.written("the first one"))
        XCTAssertNil(SpokenMath.written(""))
    }

    func testDraftHoldsOnePicture() {
        XCTAssertTrue(TextMessage.holdsPicture("\u{FFFC}", ""))
        XCTAssertTrue(TextMessage.holdsPicture("look at this\u{FFFC}", "look at this"))
        XCTAssertFalse(TextMessage.holdsPicture("", ""))
        XCTAssertFalse(TextMessage.holdsPicture("old draft\u{FFFC}", ""))
        XCTAssertFalse(TextMessage.holdsPicture("\u{FFFC}\u{FFFC}", ""))
        XCTAssertFalse(TextMessage.holdsPicture(nil, ""))
    }

    func testMissingAppIsAHintNotTheEnd() { XCTAssertTrue(TaskAgent.notAnApp("Desmos").contains("open_url")) }
}
