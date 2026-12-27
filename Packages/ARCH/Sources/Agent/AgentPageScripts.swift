// The agents' page script (docs/agents.md, Page snapshots and refs): one JavaScript function written for Arch, which the host runs with an operation object through `executeJavaScript(_:inWorld:completion:)` in the world `arch.agent` and which answers with JSON text. WebKit runs it in a content world of its own; Chromium runs it in an isolated world of its own where Arch's engine makes them (VI.6), and otherwise in the page's main world, where a page can replace the built-ins it calls (Risks 2). Snapshots keep nothing in the page between calls (agent decision 13): a ref is an element's index in the script's walk, and the host keeps each ref's fingerprint with the document's address, so that an action walks again and fails as stale when the element at that index differs. Trusted input and protected field delivery also check the same element across calls within an action. The walk follows open shadow roots and same-origin frames, lists other sites' frames without reading them, and leaves out extension frames, hidden elements, `aria-hidden` and `inert` subtrees, and scripts; the boxes that screenshots paint over come from every subtree that shows on the screen. Field values and screenshot masking follow the caller's mode and grant.
import AgentControl
import ARCHEngine
import Foundation

/// The class of a field's value, masked unless the caller's mode reveals it.
public enum AgentValueClass: String, Codable, Sendable {
    case hidden
    case personal
}

/// A kind of field in an element's form, which P3 reads.
public enum AgentFormFieldKind: String, Codable, Sendable {
    case password
    case oneTimeCode
    case payment
    case personal
}

/// An element's box in CSS pixels, relative to the main frame's viewport.
public struct AgentBox: Codable, Equatable, Sendable {
    public var x: Double
    public var y: Double
    public var w: Double
    public var h: Double

    public init(x: Double, y: Double, w: Double, h: Double) {
        self.x = x
        self.y = y
        self.w = w
        self.h = h
    }
}

/// What the script reports about one element, which the policy reads (docs/agents.md, Page snapshots and refs ▸ Actions).
public struct AgentElementFacts: Codable, Equatable, Sendable {
    public var tag: String
    public var role: String
    /// The element's reduced accessible name, at most 80 characters; a field's value never joins it.
    public var name: String
    public var inputType: String?
    public var autocomplete: String?
    public var valueClass: AgentValueClass?
    /// A button's own value, such as an `<input type=submit>`'s, which P4 reads beside the name; never a field's text.
    public var value: String?
    public var isEditable: Bool
    public var isFileInput: Bool
    public var isSelect: Bool
    public var submitsForm: Bool
    /// Names the element's form within the document, so that the host can tell which forms the session typed into (P5).
    public var formKey: String?
    public var formFields: [AgentFormFieldKind]
    /// The host the form sends to: a submit control's own `formaction` when it has one, and for a field the `formaction` of the button that Enter submits with, else the form's action.
    public var formActionHost: String?
    /// For a field of a form, the name and value of the button that Enter submits the form with, its first enabled submit button, which P4 reads for a submission by Enter.
    public var submitterName: String?
    public var submitterValue: String?
    public var box: AgentBox?

    public init(tag: String, role: String, name: String, inputType: String? = nil, valueClass: AgentValueClass? = nil,
                isEditable: Bool = false, isFileInput: Bool = false, submitsForm: Bool = false, formKey: String? = nil, formFields: [AgentFormFieldKind] = [],
                formActionHost: String? = nil) {
        self.tag = tag
        self.role = role
        self.name = name
        self.inputType = inputType
        self.autocomplete = nil
        self.valueClass = valueClass
        self.value = nil
        self.isEditable = isEditable
        self.isFileInput = isFileInput
        self.isSelect = false
        self.submitsForm = submitsForm
        self.formKey = formKey
        self.formFields = formFields
        self.formActionHost = formActionHost
        self.submitterName = nil
        self.submitterValue = nil
        self.box = nil
    }
}

/// A ref as the script reads it: the frame (0 for the document the script runs in, then its visible frames in walk order) and the element's index there, with the fingerprint the snapshot gave. The refs a snapshot gives number the frames of every document of the page together, and the host maps each number to its frame's document (`AgentFrameRoute`).
public struct AgentRefTarget: Codable, Equatable, Sendable {
    public var frame: Int
    public var index: Int
    public var fingerprint: String

    /// Reads `e5` or `f1e3`; nil for anything else.
    public init?(_ ref: String, fingerprint: String = "") {
        let pattern = #"^(?:f([1-9][0-9]*))?e([1-9][0-9]*)$"#
        guard let match = ref.firstMatch(of: try! Regex(pattern)), let index = match[2].substring.flatMap({ Int($0) }) else { return nil }
        frame = match[1].substring.flatMap { Int($0) } ?? 0
        self.index = index
        self.fingerprint = fingerprint
    }

    public init(frame: Int, index: Int, fingerprint: String) {
        self.frame = frame
        self.index = index
        self.fingerprint = fingerprint
    }

    public var ref: String { frame == 0 ? "e\(index)" : "f\(frame)e\(index)" }
}

/// What the host asks the script.
enum AgentPageOperation: Encodable {
    /// The outline: `interactive` or `full`, optionally only the subtree of `ref`. With `reveal`, as the caller's mode or grant decides, fields include their values.
    case snapshot(full: Bool, ref: AgentRefTarget?, shared: Bool, reveal: Bool = false)
    /// The facts of an element, or of the focused element without a ref, and whether an action can reach it. With `scroll`, it scrolls into view first and must be on top at its center; without, the page stays where it is and only a detached, hidden, or disabled element is named.
    case element(AgentRefTarget?, scroll: Bool)
    /// Pin the field before approval, check it again before consuming the input, then deliver in the same document.
    case protectedInput(AgentProtectedField, kind: AgentInputKind? = nil, scroll: Bool = true, value: String? = nil)
    /// The control at a point of the viewport, or the element there when it is in none, for `click` and `hover` with `x` and `y`.
    case elementAt(AgentPoint)
    /// The boxes a screenshot paints over, file inputs that hold files among them, and the viewport and page sizes; in a tab the user shared, every field's box too.
    case boxes(shared: Bool, reveal: Bool = false)
    case act(AgentPageAction)
    /// Before trusted input (VII.21): the element as `act` checks it, a field focused with its selection placed for `type`, the point to act at with the visual viewport, and the target check armed for the input's events, with the token that its reads take.
    case prepare(AgentInputPreparation)
    /// What the target check saw of the input's events, with the page's scroll position; `need` replaces the counts that mark the input's end, `cancelRest` cancels the input's events still to come, and `disarm` ends the check. A check whose counts are reached ends by itself. Each applies only to the check that `token` armed; without a token, only the scroll position comes.
    case inputState(token: Int?, need: AgentInputNeed?, cancelRest: Bool, disarm: Bool)
    /// Ends whatever the target check holds, so that it cancels none of the user's own input once the user acts in the tab.
    case releaseInput
    /// The visible text of the page's frames that a snapshot reads, the same-origin frames in walk order, at most `limit` characters in all, and how many visible frames of other sites it could not read (`AgentFrameText`).
    case frameText(limit: Int)
    /// How many visible fields of a sign-in or verification step the page and its same-origin frames show: password fields and fields for a one-time code (`AgentSignInFields`), which `hand_to_user`'s sign-in check reads.
    case signInFields
    /// Where the document of the frame at `path`, frame indexes down from this document's window, starts in this document's viewport, as far as frames of this origin go (`AgentFrameOriginReply`). With `scroll`, a frame outside its document's viewport scrolls into view first.
    case frameOrigin(path: [Int], scroll: Bool)
    /// The frame path of the document the script runs in.
    case framePath

    /// The keys of the operation's JSON for the page script.
    private enum Keys: String, CodingKey { case op, full, ref, shared, reveal, scroll, action, words, token, need, cancelRest, disarm, point, limit, path, kind, value }

    /// Encodes the operation and the policy word lists for the page script.
    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: Keys.self)
        try container.encode(AgentPageScripts.words, forKey: .words)
        switch self {
        case .snapshot(let full, let ref, let shared, let reveal):
            try container.encode("snapshot", forKey: .op)
            try container.encode(full, forKey: .full)
            try container.encodeIfPresent(ref, forKey: .ref)
            try container.encode(shared, forKey: .shared)
            try container.encode(reveal, forKey: .reveal)
        case .element(let ref, let scroll):
            try container.encode("element", forKey: .op)
            try container.encodeIfPresent(ref, forKey: .ref)
            try container.encode(scroll, forKey: .scroll)
        case .protectedInput(let target, let kind, let scroll, let value):
            try container.encode("protectedInput", forKey: .op)
            try container.encode(target, forKey: .action)
            try container.encodeIfPresent(kind?.rawValue, forKey: .kind)
            try container.encode(scroll, forKey: .scroll)
            try container.encodeIfPresent(value, forKey: .value)
        case .elementAt(let point):
            try container.encode("elementAt", forKey: .op)
            try container.encode(point, forKey: .point)
        case .boxes(let shared, let reveal):
            try container.encode("boxes", forKey: .op)
            try container.encode(shared, forKey: .shared)
            try container.encode(reveal, forKey: .reveal)
        case .act(let action):
            try container.encode("act", forKey: .op)
            try container.encode(action, forKey: .action)
        case .prepare(let preparation):
            try container.encode("prepare", forKey: .op)
            try container.encode(preparation, forKey: .action)
        case .inputState(let token, let need, let cancelRest, let disarm):
            try container.encode("inputState", forKey: .op)
            try container.encodeIfPresent(token, forKey: .token)
            try container.encodeIfPresent(need, forKey: .need)
            try container.encode(cancelRest, forKey: .cancelRest)
            try container.encode(disarm, forKey: .disarm)
        case .releaseInput:
            try container.encode("releaseInput", forKey: .op)
        case .frameText(let limit):
            try container.encode("frameText", forKey: .op)
            try container.encode(limit, forKey: .limit)
        case .signInFields:
            try container.encode("signInFields", forKey: .op)
        case .frameOrigin(let path, let scroll):
            try container.encode("frameOrigin", forKey: .op)
            try container.encode(path, forKey: .path)
            try container.encode(scroll, forKey: .scroll)
        case .framePath:
            try container.encode("framePath", forKey: .op)
        }
    }
}

/// What `prepare` readies for trusted input.
struct AgentInputPreparation: Encodable, Equatable {
    /// `click`, `hover`, `type`, `press`, or `scroll`; for a `scroll` without a ref the check only counts `wheel` events.
    var kind: String
    var ref: AgentRefTarget?
    /// For `type`: select the field's text, which the input replaces, instead of placing the caret at its end.
    var replace: Bool?
    /// For `press` without a ref: the focused element the policy classified the step by, which must still have focus; nil when no element had focus.
    var focus: AgentFocusedElement?
    /// The events whose target the check checks, and `keyup`, which it only counts, since a key's own default action, such as Tab's, moves focus before it.
    var kinds: [String]
    var need: AgentInputNeed
    /// How long the check stays armed, in milliseconds.
    var holdMs: Int
    /// For `click` and `hover` with `x` and `y`: the point, whose control must still be the one the policy read (`expect`).
    var point: AgentPoint? = nil
    var expect: AgentFocusedElement? = nil
    /// For a click that fires `contextmenu`: the check prevents the engine's menu.
    var menu: Bool? = nil
    /// For a later line of `type`'s text: the selection stays where the earlier line ended.
    var keep: Bool? = nil
}

/// The focused element as the policy read it.
struct AgentFocusedElement: Encodable, Equatable {
    var tag: String
    var role: String
    var name: String

    init(_ facts: AgentElementFacts) {
        tag = facts.tag
        role = facts.role
        name = facts.name
    }
}

/// The counts of the target check after which an input's events have all come: clicks, key ups, moves, wheel turns, and the length of the text that `beforeinput` events carry.
struct AgentInputNeed: Codable, Equatable {
    var clicks: Int?
    var auxclicks: Int?
    var presses: Int?
    var keyups: Int?
    var moves: Int?
    var wheels: Int?
    var text: Int?
}

/// The page's visual viewport in CSS pixels of the layout viewport, with its pinch zoom.
struct AgentVisualViewport: Decodable, Equatable {
    var left: Double
    var top: Double
    var scale: Double
    var w: Double
    var h: Double
}

/// A point in CSS pixels of the layout viewport.
struct AgentPoint: Codable, Equatable {
    var x: Double
    var y: Double
}

/// What `prepare` reports.
struct AgentInputReply: Decodable {
    var url: String
    /// Why the input cannot go: `act`'s problems; `stale` when focus is on another element than the one the step is for; and `noCheck` (no target check in the document), `inFrame` (focus inside a frame), `noFocus` (the element takes no focus itself), `noSelection` (a field without a selection to place), `readOnly` (a read-only field), `inner` (another control lies at the element's center, as a button inside a grid cell does), and `invisible` (a click on a hidden file input, which has no point to press), for which the action uses DOM events.
    var problem: String?
    var cover: String?
    var hit: String?
    /// The token of the check that `prepare` armed, which the call's reads of the check take.
    var token: Int?
    /// The element's center in CSS pixels of the layout viewport.
    var point: AgentPoint?
    var viewport: AgentVisualViewport
    /// Whether the element that receives keys takes text.
    var editable: Bool?
    /// For `inFrame`: the path of the frame whose own script readies the input, and for a point, the point in that frame's viewport.
    var path: [Int]?
    var local: AgentPoint?
}

/// What the target check saw.
struct AgentInputState: Decodable {
    var url: String
    /// False once the check ended, timed out, or was never armed in this document, as after the input loaded another.
    var armed: Bool
    var seen: Int
    var cancelled: Bool
    var complete: Bool
    var scrollX: Double
    var scrollY: Double
}

/// An action as the script performs it through DOM events (agent decision 7).
struct AgentPageAction: Encodable, Equatable {
    var kind: String
    var ref: AgentRefTarget?
    var text: String?
    var replace: Bool?
    var submit: Bool?
    var keys: String?
    var values: [String]?
    var count: Int?
    var modifiers: [String]?
    var direction: String?
    var amount: Int?
    /// For `click` and `hover` with `x` and `y`: the point, in CSS pixels of the viewport, whose control the events go to, at that point.
    var point: AgentPoint? = nil
    /// For `move`, one step of the pointer's glide through DOM events: where the previous step was, whose element gets `pointerout` and `pointerleave` when the pointer leaves it.
    var from: AgentPoint? = nil
    /// For `click`: `right` or `middle`, whose events are those of that button.
    var button: String? = nil
    /// For `drag`: where the drag ends, in CSS pixels of the document's viewport, and how many moves go on the way.
    var to: AgentPoint? = nil
    var steps: Int? = nil
}

/// One line of the outline as the script reports it; the host writes the line and adds the policy's annotations.
struct AgentOutlineNode: Decodable, Equatable {
    var depth: Int
    var role: String
    var name: String?
    var ref: String?
    var fingerprint: String?
    /// A field's value when the operation permits it for this mode.
    var value: String?
    var valueClass: AgentValueClass?
    var level: Int?
    var checked: Bool?
    var disabled: Bool?
    /// A link's full address, which the host keeps and shows reduced.
    var href: String?
    var submits: Bool?
    var formFields: [AgentFormFieldKind]?
    var inputType: String?
    var isEditable: Bool?
    var isFileInput: Bool?
    /// Another site's frame, listed and not read by this document's script, with its address.
    var otherSite: Bool?
    var frameURL: String?
    /// For a frame: its number in this document's walk and its path of frame indexes from the top, by which its own script's outline joins this one.
    var frame: Int?
    var path: [Int]?
    /// Set by the host for a frame of another site whose own script's outline it joined in.
    var read: Bool?
    /// Full mode's visible text.
    var text: String?
}

/// The page address, title, and outline returned by a snapshot operation.
struct AgentSnapshotReply: Decodable {
    var url: String
    var title: String
    var nodes: [AgentOutlineNode]
    /// The ref that `snapshot`'s `ref` named is gone or no longer the same element.
    var stale: Bool?
    /// The frame path of the document the outline is of.
    var path: [Int]?
}

struct AgentProtectedField: Encodable {
    let ref: AgentRefTarget
    let address: String
    let origin: String
    let token = UUID().uuidString
}

/// An element's facts, or why an action cannot reach it.
struct AgentElementReply: Decodable {
    var url: String
    var facts: AgentElementFacts?
    /// `stale`, `notFound`, `hidden`, `disabled`, `covered`, `offscreen`, or `detached`.
    var problem: String?
    /// The element on top of it, as `button "Accept cookies"`, and whether the covered element has the focus, so that text still reaches it.
    var cover: String?
    var hasFocus: Bool?
    var viewport: AgentSize?
    /// For `elementAt`: the visual viewport, which maps the point to the view for the pointer's glide.
    var visual: AgentVisualViewport?
    /// For `elementAt` at a point in a frame of another site (`inOtherFrame`): the frame's path and the point in its viewport.
    var path: [Int]?
    var local: AgentPoint?
    /// For the focused element in a frame of another site: the frame's path, whose own script reads it.
    var focusPath: [Int]?
}

/// Where a frame's document starts in the viewport of the document the script ran in (`frameOrigin`), in CSS pixels, after `consumed` steps of the path.
struct AgentFrameOriginReply: Decodable {
    var url: String
    var x: Double?
    var y: Double?
    var consumed: Int?
    var problem: String?
    var visual: AgentVisualViewport
}

/// The frame path of the document a script ran in (`framePath`).
struct AgentFramePathReply: Decodable {
    var url: String
    var path: [Int]?
    /// Whether the document has the main frame's origin, whose script may move focus into it.
    var topOrigin: Bool?
}

/// A width and height in CSS pixels.
struct AgentSize: Codable, Equatable {
    var w: Double
    var h: Double
}

/// The page and viewport sizes and areas a screenshot must cover.
struct AgentBoxesReply: Decodable, Equatable {
    /// One area to cover in a screenshot, with its reason.
    struct Box: Decodable, Equatable {
        var x: Double
        var y: Double
        var w: Double
        var h: Double
        /// `hidden`, `personal`, `frame` (another site's), `extension`, `shared` (any other field of a tab the user shared), or `file` (a file input that holds files, whose control shows their names).
        var kind: String
        /// A frame's address; when the mode reveals the page, the host paints over only frames without one.
        var url: String?
    }

    var url: String
    var viewport: AgentSize
    var page: AgentSize
    var scrollX: Double
    var scrollY: Double
    var boxes: [Box]
}

/// The page address and outcome of an action performed through DOM events.
struct AgentActionReply: Decodable {
    var url: String
    var problem: String?
    var cover: String?
    /// What the action reached, as `button "Next"`.
    var hit: String?
    var selected: [String]?
    var scrollX: Double?
    var scrollY: Double?
    var missing: String?
    /// For `drag`: what lies where the drag ended, and for the page's drag and drop, whether the page took the drop.
    var target: String?
    var dropped: Bool?
    /// For a point in a frame of another site: the frame's path and the point in its viewport.
    var path: [Int]?
    var local: AgentPoint?
}

/// Builds the page script and input check used for agent snapshots and actions.
public enum AgentPageScripts {
    /// The script world of the agents' page script.
    static let world = "arch.agent"

    /// The global through which `prepare` arms the target check and `inputState` reads it.
    static let targetCheckName = "__archAgentInput"

    /// The roles and tags of controls (docs/agents.md, Actions): a click whose element has another control at its center goes as DOM events, and the target check lets no event other than a hover reach the element through another control. `prepare` and the check read this one copy.
    static let controlRoles = ["button", "checkbox", "combobox", "link", "listbox", "menuitem", "menuitemcheckbox", "menuitemradio", "option", "radio", "searchbox", "slider",
                               "spinbutton", "switch", "tab", "textbox", "treeitem"]
    static let controlTags = ["button", "input", "option", "select", "summary", "textarea"]
    /// The two lists as a JavaScript literal; `a` and `area` with an `href` are controls too.
    static var controlsLiteral: String {
        func list(_ names: [String]) -> String { "[" + names.map { "\"\($0)\"" }.joined(separator: ", ") + "]" }
        return "{ roles: \(list(controlRoles)), tags: \(list(controlTags)) }"
    }

    /// The target check of trusted input (docs/agents.md, Actions), which `Browsing` gives every frame of a tab at document start in the world `arch.agent`, each frame's document its own check, so that its capture-phase listeners on the window come before any of the page's. While `prepare` has it armed, it cancels with `preventDefault()` and `stopImmediatePropagation()` each trusted event of the action's kinds whose target is not the element, or inside it, or a label of it, or for any event other than a hover reaches the element through another control, such as a button inside a grid cell or a label, and every later one of the action, and counts what came; for a click that fires `contextmenu`, it prevents only that event's default action, so the engine opens no menu while the page's handlers still run. A `keyup` it only counts and cancels after an earlier cancel, since the key's own default action, such as Tab's, moves focus before it; a `wheel` event it only counts, through a passive listener. Arming returns a token, and a read or an end of the check applies only to the check of its token; `release` ends whatever the check holds once the user acts in the tab. It holds the built-ins it calls from document start. On WebKit the page cannot see its world; on Chromium it shares the page's main world, where the page can find and change the check (Risks 19).
    public static let targetCheck = EnginePageScript(world: world, source: targetCheckSource, injectionTime: .documentStart, mainFrameOnly: false)

    static let targetCheckSource = #"""
    (channel) => {
      "use strict";
      if (Object.getOwnPropertyDescriptor(globalThis, "\#(targetCheckName)")) return;
      const apply = Reflect.apply, describe = Object.getOwnPropertyDescriptor, define = Object.defineProperty, freeze = Object.freeze, create = Object.create;
      const listen = EventTarget.prototype.addEventListener, now = Performance.prototype.now, clock = performance;
      const pathOf = Event.prototype.composedPath, cancel = Event.prototype.preventDefault, stop = Event.prototype.stopImmediatePropagation;
      const typeOf = describe(Event.prototype, "type").get, dataOf = describe(InputEvent.prototype, "data").get;
      const parentOf = describe(Node.prototype, "parentNode").get, hostOf = describe(ShadowRoot.prototype, "host").get;
      const localNameOf = describe(Element.prototype, "localName").get, controlOf = describe(HTMLLabelElement.prototype, "control").get;
      const attributeOf = Element.prototype.getAttribute, lower = String.prototype.toLowerCase;
      const rootOf = describe(Document.prototype, "documentElement").get;
      const KINDS = ["pointerover", "mouseover", "pointerdown", "mousedown", "pointerup", "mouseup", "click", "dblclick", "auxclick", "contextmenu", "pointermove", "mousemove",
        "keydown", "keypress", "keyup", "beforeinput"];
      const HOVERS = create(null);
      HOVERS.pointerover = HOVERS.mouseover = HOVERS.pointermove = HOVERS.mousemove = true;
      const CONTROLS = \#(controlsLiteral);
      const controlRoles = create(null), controlTags = create(null);
      for (let index = 0; index < CONTROLS.roles.length; index += 1) controlRoles[CONTROLS.roles[index]] = true;
      for (let index = 0; index < CONTROLS.tags.length; index += 1) controlTags[CONTROLS.tags[index]] = true;
      const doc = document;
      let state = null, serial = 0;
      const call = (getter, node) => { try { return apply(getter, node, []); } catch (error) { return null; } };
      const attribute = (node, name) => { try { return apply(attributeOf, node, [name]); } catch (error) { return null; } };
      const slotOf = describe(Element.prototype, "assignedSlot").get;
      const textSlotOf = describe(Text.prototype, "assignedSlot").get;
      const up = (node) => call(slotOf, node) || call(textSlotOf, node) || call(parentOf, node) || call(hostOf, node);
      // The first token of the role attribute, in lower case.
      const roleOf = (node) => {
        const value = attribute(node, "role");
        if (typeof value !== "string") return "";
        let token = "";
        for (let index = 0; index < value.length; index += 1) {
          const character = value[index];
          if (character === " " || character === "\t" || character === "\n" || character === "\r" || character === "\f") { if (token) break; } else token += character;
        }
        return apply(lower, token, []);
      };
      const isControl = (node) => {
        const name = call(localNameOf, node);
        if (!name) return false;
        if (controlTags[name]) return true;
        if ((name === "a" || name === "area") && attribute(node, "href") !== null) return true;
        return !!controlRoles[roleOf(node)];
      };
      const within = (target, element, strict) => {
        for (let node = target; node; node = up(node)) {
          if (node === element) return true;
          if (call(localNameOf, node) === "label" && call(controlOf, node) === element) return true;
          if (strict && isControl(node)) return false;
        }
        return false;
      };
      const accepts = (current, target, type) => current.exact ? target === current.element || target === doc || target === call(rootOf, doc) : within(target, current.element, !HOVERS[type]);
      const listener = (event) => {
        const current = state;
        if (!current || current.done || !event.isTrusted) return;
        if (apply(now, clock, []) > current.until) { current.done = true; return; }
        const type = apply(typeOf, event, []);
        if (!current.kinds[type]) return;
        current.seen += 1;
        // A wheel turn scrolls what lies under the point and activates nothing, so it is only counted.
        if (type === "wheel") { current.wheels += 1; return; }
        if (!current.cancelled && type !== "keyup" && !accepts(current, apply(pathOf, event, [])[0], type)) current.cancelled = true;
        if (current.cancelled) {
          apply(cancel, event, []);
          apply(stop, event, []);
        }
        // An agent's click that fires `contextmenu` opens no menu of the engine's; the page's own handlers still run.
        else if (type === "contextmenu" && current.menu) apply(cancel, event, []);
        if (type === "click") current.clicks += 1;
        else if (type === "auxclick") current.auxclicks += 1;
        else if (type === "mousedown") current.presses += 1;
        else if (type === "keyup") current.keyups += 1;
        else if (type === "keypress") current.keypresses += 1;
        else if (type === "mousemove") current.moves += 1;
        else if (type === "beforeinput") {
          const data = apply(dataOf, event, []);
          if (typeof data === "string") current.text += data.length;
        }
      };
      for (let index = 0; index < KINDS.length; index += 1) apply(listen, window, [KINDS[index], listener, true]);
      const passive = create(null);
      passive.capture = true;
      passive.passive = true;
      apply(listen, window, ["wheel", listener, passive]);
      const counts = (need) => ({ clicks: need.clicks, auxclicks: need.auxclicks, presses: need.presses, keyups: need.keyups, moves: need.moves, wheels: need.wheels, text: need.text });
      const complete = (current) => {
        const need = current.need;
        // Text comes as one `beforeinput`, or on Chromium as a keypress per UTF-16 unit, whose `beforeinput` the same task dispatches.
        return (!need.clicks || current.clicks >= need.clicks) && (!need.auxclicks || current.auxclicks >= need.auxclicks) && (!need.presses || current.presses >= need.presses)
          && (!need.keyups || current.keyups >= need.keyups) && (!need.moves || current.moves >= need.moves)
          && (!need.wheels || current.wheels >= need.wheels) && (!need.text || current.text >= need.text || current.keypresses >= need.text);
      };
      define(globalThis, "\#(targetCheckName)", { value: freeze({
        arm(element, exact, kinds, need, holdMs, menu) {
          const set = create(null);
          for (let index = 0; index < kinds.length; index += 1) set[kinds[index]] = true;
          serial += 1;
          state = { token: serial, element, exact, kinds: set, need: counts(need), until: apply(now, clock, []) + holdMs, menu: !!menu,
            done: false, seen: 0, cancelled: false, clicks: 0, auxclicks: 0, presses: 0, keyups: 0, keypresses: 0, moves: 0, wheels: 0, text: 0 };
          return serial;
        },
        read(token, need, cancelRest, disarm) {
          const current = state;
          if (!current) return { armed: false, seen: 0, cancelled: false, complete: false };
          // Another action armed the check since, so this one's later events met that action's check, and none of them counts as delivered.
          if (current.token !== token) return { armed: false, seen: 0, cancelled: true, complete: false };
          if (need) current.need = counts(need);
          if (cancelRest) current.cancelled = true;
          if (apply(now, clock, []) > current.until) current.done = true;
          const reply = { armed: !current.done, seen: current.seen, cancelled: current.cancelled, complete: complete(current) };
          if (disarm || reply.complete) state = null;
          return reply;
        },
        release() {
          if (state) state.done = true;
        },
      }) });
    }
    """#

    /// The lists the script reads, from the policy, so that one copy of each exists.
    struct Words: Encodable {
        var secret = AgentPolicy.secretWords
        var hiddenAutocomplete = AgentPolicy.hiddenAutocomplete
        var hiddenAutocompletePrefix = AgentPolicy.hiddenAutocompletePrefix
        var personalAutocomplete = AgentPolicy.personalAutocomplete
    }

    static let words = Words()

    /// The function expression for one operation: the operation as a JSON literal, then the script.
    static func source(for operation: AgentPageOperation) -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        let json = (try? encoder.encode(operation)).map { String(decoding: $0, as: UTF8.self) } ?? "{}"
        return "(channel) => {\nconst op = \(json);\n\(body)\n}"
    }

    /// The script's body, which ends by returning the reply as JSON text. Never retain input values between calls.
    static let body = #"""
    "use strict";
    const MAX_NAME = 80, MAX_VALUE = 200, MAX_TEXT = 200;
    // The extension schemes of Arch's two engines.
    const EXTENSION = /^(chrome|webkit)-extension:/i;
    // A form's named fields shadow its own properties, as a field named "action" does `form.action`, so the form's action and fields are read through the prototype's getters.
    const FORM_ACTION = Object.getOwnPropertyDescriptor(HTMLFormElement.prototype, "action").get;
    const FORM_ELEMENTS = Object.getOwnPropertyDescriptor(HTMLFormElement.prototype, "elements").get;
    // A climb out of shadow trees reads each step the same way: a form or frame named "host" shadows the document's, and a link's own `host` is its address's.
    const SLOT_OF = Object.getOwnPropertyDescriptor(Element.prototype, "assignedSlot").get;
    const PARENT_OF = Object.getOwnPropertyDescriptor(Node.prototype, "parentNode").get;
    const SHADOW_HOST_OF = Object.getOwnPropertyDescriptor(ShadowRoot.prototype, "host").get;
    const SKIPPED = new Set(["script", "style", "template", "noscript", "head", "meta", "link", "title"]);
    const INTERACTIVE = new Set(["link", "button", "textbox", "searchbox", "checkbox", "radio", "combobox", "listbox", "slider", "spinbutton", "switch", "tab", "menuitem",
      "menuitemcheckbox", "menuitemradio", "option", "treeitem", "gridcell"]);
    const LANDMARKS = new Set(["banner", "navigation", "main", "contentinfo", "complementary", "region", "search", "form", "dialog", "alertdialog"]);
    const NAMED_BY_CONTENT = new Set(["link", "button", "heading", "option", "tab", "menuitem", "menuitemcheckbox", "menuitemradio", "checkbox", "radio", "switch", "treeitem",
      "gridcell", "cell"]);
    const TEXT_TYPES = new Set(["text", "email", "tel", "url", "search", "password", "number", "date", "datetime-local", "month", "time", "week", ""]);
    const words = op.words;

    const normalized = (text) => String(text || "").replace(/([a-z])([A-Z])/g, "$1 $2").replace(/([A-Za-z])([0-9])/g, "$1 $2").replace(/([0-9])([A-Za-z])/g, "$1 $2")
      .toLowerCase().replace(/[^\p{L}\p{N}']+/gu, " ").trim();
    const namesOneOf = (text, list) => {
      const t = " " + normalized(text) + " ";
      return list.some((word) => /^[\x00-\x7f]*$/.test(word) ? t.includes(" " + word.toLowerCase() + " ") : t.includes(word.toLowerCase()));
    };
    const cut = (text, length) => {
      const t = String(text || "").replace(/\s+/g, " ").trim();
      return t.length > length ? t.slice(0, length - 1).replace(/[\uD800-\uDBFF]$/, "") + "…" : t;
    };
    const windowOf = (el) => el.ownerDocument.defaultView;
    /// Scrolls at once, whatever the page's `scroll-behavior`, so that boxes read afterward are final.
    const scrollIntoView = (el) => {
      try { el.scrollIntoView({ block: "center", inline: "center", behavior: "instant" }); } catch (error) { el.scrollIntoView({ block: "center", inline: "center" }); }
    };
    const styleOf = (el) => windowOf(el).getComputedStyle(el);
    const tagOf = (el) => el.localName;
    const typeOf = (el) => tagOf(el) === "input" ? (el.getAttribute("type") || "text").toLowerCase() : null;

    function isVisible(el) {
      const style = styleOf(el);
      if (style.display === "none" || style.visibility === "hidden" || style.visibility === "collapse") return false;
      for (const rect of el.getClientRects()) if (rect.width > 0 || rect.height > 0) return true;
      return false;
    }

    /// A file input the page hides, as one behind its own upload button, which keeps a ref so that a click opens its chooser with the user's gesture.
    const isHiddenFileInput = (el) => typeOf(el) === "file" && !isVisible(el);

    function isEditable(el) {
      const tag = tagOf(el);
      if (tag === "textarea") return true;
      if (tag === "input") return TEXT_TYPES.has(typeOf(el));
      // An SVG element has no isContentEditable, and the facts need an answer.
      return !!el.isContentEditable && !(el.parentElement && el.parentElement.isContentEditable);
    }

    function roleOf(el) {
      const explicit = (el.getAttribute("role") || "").trim().split(/\s+/)[0].toLowerCase();
      if (explicit && !["none", "presentation", "generic"].includes(explicit)) return explicit;
      const tag = tagOf(el);
      switch (tag) {
        case "a": case "area": return el.hasAttribute("href") ? "link" : null;
        case "button": case "summary": return "button";
        case "select": return el.multiple || el.size > 1 ? "listbox" : "combobox";
        case "textarea": return "textbox";
        case "input": {
          const type = typeOf(el);
          if (type === "hidden") return null;
          const roles = { button: "button", submit: "button", reset: "button", image: "button", file: "button", color: "button", checkbox: "checkbox", radio: "radio",
            range: "slider", number: "spinbutton", search: "searchbox" };
          return roles[type] || "textbox";
        }
        case "h1": case "h2": case "h3": case "h4": case "h5": case "h6": return "heading";
        case "nav": return "navigation";
        case "main": return "main";
        case "aside": return "complementary";
        case "dialog": return "dialog";
        case "header": case "footer": return el.closest("article, aside, main, nav, section") ? null : (tag === "header" ? "banner" : "contentinfo");
        case "form": return nameOf(el, "form") ? "form" : null;
        case "section": return nameOf(el, "region") ? "region" : null;
        case "img": return el.getAttribute("alt") ? "img" : null;
      }
      if (isEditable(el)) return "textbox";
      return null;
    }

    function textOf(node, skip) {
      let text = "";
      const visit = (n) => {
        if (n.nodeType === 3) { text += n.data; return; }
        if (n.nodeType !== 1 || n === skip) return;
        const tag = tagOf(n);
        if (SKIPPED.has(tag) || ["input", "select", "textarea"].includes(tag) || n.getAttribute("aria-hidden") === "true") return;
        if (tag === "img") { text += " " + (n.getAttribute("alt") || "") + " "; return; }
        if (styleOf(n).display === "none") return;
        for (const child of childrenOf(n)) visit(child);
        if (styleOf(n).display !== "inline") text += " ";
      };
      for (const child of childrenOf(node)) visit(child);
      return text.replace(/\s+/g, " ").trim();
    }

    function nameOf(el, role) {
      // An element the page took out of its document has a root without `getElementById`.
      const root = el.getRootNode(), doc = root.getElementById ? root : el.ownerDocument;
      const labelledBy = el.getAttribute("aria-labelledby");
      if (labelledBy) {
        const text = labelledBy.split(/\s+/).map((id) => doc.getElementById(id)).filter(Boolean).map((l) => textOf(l)).join(" ").trim();
        if (text) return cut(text, MAX_NAME);
      }
      const label = el.getAttribute("aria-label");
      if (label && label.trim()) return cut(label, MAX_NAME);
      const tag = tagOf(el), type = typeOf(el);
      if (["input", "select", "textarea"].includes(tag) && el.labels && el.labels.length) {
        const text = Array.from(el.labels).map((l) => textOf(l, el)).join(" ").trim();
        if (text) return cut(text, MAX_NAME);
      }
      if (tag === "img" || type === "image") { const alt = el.getAttribute("alt"); if (alt) return cut(alt, MAX_NAME); }
      if (type === "submit" || type === "reset" || type === "button") return cut(el.getAttribute("value") || (type === "submit" ? "Submit" : type === "reset" ? "Reset" : ""), MAX_NAME);
      if (role && NAMED_BY_CONTENT.has(role)) { const text = textOf(el); if (text) return cut(text, MAX_NAME); }
      if (tag === "iframe" || tag === "frame") {
        const title = el.getAttribute("title") || el.getAttribute("name");
        if (title) return cut(title, MAX_NAME);
        try { if (el.contentDocument && el.contentDocument.title) return cut(el.contentDocument.title, MAX_NAME); } catch (error) {}
      }
      const title = el.getAttribute("title");
      if (title && title.trim()) return cut(title, MAX_NAME);
      const placeholder = el.getAttribute("placeholder");
      if (placeholder && placeholder.trim()) return cut(placeholder, MAX_NAME);
      return "";
    }

    /// The class of a field's value from its type, `autocomplete`, and the words of its label, name, ID, and placeholder.
    function valueClassOf(el, name) {
      const tag = tagOf(el), type = typeOf(el);
      if (!(["input", "textarea", "select"].includes(tag) || isEditable(el))) return null;
      if (type === "password" || type === "hidden") return "hidden";
      const tokens = (el.getAttribute("autocomplete") || "").toLowerCase().split(/\s+/).filter(Boolean);
      if (tokens.some((t) => words.hiddenAutocomplete.includes(t) || t.startsWith(words.hiddenAutocompletePrefix))) return "hidden";
      const described = [name, el.getAttribute("name"), el.id, el.getAttribute("placeholder"), el.getAttribute("aria-label")].join(" ");
      if (namesOneOf(described, words.secret)) return "hidden";
      if (tokens.some((t) => words.personalAutocomplete.includes(t)) || type === "email" || type === "tel") return "personal";
      return null;
    }

    /// The kinds of the fields a person fills in a form, for P3: text fields, text areas, and selects, never hidden inputs or buttons, whose values no person types.
    function formFieldsOf(form) {
      const kinds = new Set();
      if (!form) return [];
      for (const field of FORM_ELEMENTS.call(form)) {
        const tag = tagOf(field), type = typeOf(field);
        if (!(tag === "textarea" || tag === "select" || (tag === "input" && TEXT_TYPES.has(type)))) continue;
        const tokens = (field.getAttribute("autocomplete") || "").toLowerCase().split(/\s+/);
        if (type === "password" || tokens.includes("current-password") || tokens.includes("new-password")) kinds.add("password");
        else if (tokens.includes("one-time-code")) kinds.add("oneTimeCode");
        else if (tokens.some((t) => t.startsWith(words.hiddenAutocompletePrefix))) kinds.add("payment");
        else {
          const cls = valueClassOf(field, nameOf(field, roleOf(field)));
          if (cls === "hidden") kinds.add(namesOneOf([field.getAttribute("name"), field.id, nameOf(field, null)].join(" "), ["card number", "credit card", "cvv", "cvc", "security code", "카드번호", "카드 번호"]) ? "payment" : "password");
          else if (cls === "personal") kinds.add("personal");
        }
      }
      return Array.from(kinds);
    }

    function submitsForm(el) {
      if (!el.form) return false;
      const tag = tagOf(el), type = typeOf(el);
      if (tag === "button") return (el.getAttribute("type") || "submit").toLowerCase() === "submit";
      return type === "submit" || type === "image";
    }

    /// The form's default button, which Enter in one of its fields submits with: its first submit button in tree order, enabled or not. Enter submits nothing while it is disabled.
    function defaultSubmitterOf(form) {
      if (!form) return null;
      return Array.from(FORM_ELEMENTS.call(form)).find((e) => submitsForm(e)) || null;
    }

    /// Where a submission goes: the submitter's own `formaction` when it has one, else the form's action.
    function actionOf(form, submitter) {
      return submitter && submitter.hasAttribute("formaction") ? submitter.formAction : FORM_ACTION.call(form);
    }

    function formKeyOf(el, frame) {
      const form = el.form;
      if (!form) return null;
      const path = framePathOf(windowOf(el));
      return (path ? path.join(".") : frame) + ":" + Array.prototype.indexOf.call(el.ownerDocument.forms, form);
    }

    function hostOf(address, base) {
      try { return new URL(address, base).hostname || null; } catch (error) { return null; }
    }

    function fingerprintOf(el, role, name) {
      return [tagOf(el), role, typeOf(el) || "", name.slice(0, 40).replace(/[\uD800-\uDBFF]$/, "")].join("|");
    }

    function describe(el) {
      const role = roleOf(el) || tagOf(el);
      const name = nameOf(el, role);
      return name ? role + " “" + name + "”" : role;
    }

    function childrenOf(node) {
      if (node.shadowRoot) return Array.from(node.shadowRoot.childNodes);
      if (node.localName === "slot") {
        const assigned = node.assignedNodes({ flatten: true });
        if (assigned.length) return assigned;
      }
      return Array.from(node.childNodes);
    }

    /// Walks the main frame's document and its same-origin frames in document order and calls the visitor's methods. Refs count the visible interactive elements of each frame from 1; frames count from 1 in the order the walk reaches them. Every operation that names refs walks the same way, so that a ref names the same element in each. `everyRendered` also enters `aria-hidden` and `inert` subtrees, which still show on the screen, for the boxes a screenshot paints over.
    function walk(visitor, everyRendered) {
      const counters = [0];
      const offsets = [{ x: 0, y: 0 }];
      const visit = (node, depth, frame, inRef) => {
        if (visitor.done) return;
        if (node.nodeType === 3) { if (visitor.text && !inRef) visitor.text(node, depth); return; }
        if (node.nodeType !== 1) return;
        const el = node, tag = tagOf(el);
        if (SKIPPED.has(tag) || (!everyRendered && (el.getAttribute("aria-hidden") === "true" || el.hasAttribute("inert")))) return;
        const style = styleOf(el);
        if (style.display === "none" && typeOf(el) !== "file") return;
        if (tag === "iframe" || tag === "frame") {
          const src = el.getAttribute("src") || "";
          if (EXTENSION.test(src)) { if (visitor.extensionFrame) visitor.extensionFrame(el, frame, offsets[frame]); return; }
          let inner = null;
          try { inner = el.contentDocument; } catch (error) { inner = null; }
          if (!isVisible(el)) return;
          // Every visible frame takes the next number, whether the walk reads it or its own document's script does.
          const index = counters.length;
          counters.push(0);
          const origin = contentOrigin(el);
          offsets.push({ x: offsets[frame].x + origin.x, y: offsets[frame].y + origin.y });
          if (inner && inner.documentElement) {
            if (visitor.frame) visitor.frame(el, depth, frame, index);
            for (const child of childrenOf(inner.body || inner.documentElement)) visit(child, depth + 1, index, false);
          } else if (visitor.otherFrame) {
            visitor.otherFrame(el, depth, frame, offsets[frame], index);
          }
          return;
        }
        const role = roleOf(el);
        let childDepth = depth, childInRef = inRef;
        const visible = isVisible(el);
        if (role && INTERACTIVE.has(role) && !(role === "option" && el.closest("select")) && (visible || isHiddenFileInput(el))) {
          counters[frame] += 1;
          if (visitor.ref) visitor.ref(el, role, depth, frame, counters[frame], offsets[frame]);
          if (visitor.done) return;
          childDepth = depth + 1;
          childInRef = true;
        } else if (role && (LANDMARKS.has(role) || role === "heading" || role === "img") && visible) {
          if (visitor.landmark) visitor.landmark(el, role, depth, frame);
          childDepth = depth + 1;
          childInRef = inRef || role === "heading";
        } else if (visitor.field && visible) {
          visitor.field(el, frame, offsets[frame]);
        }
        if (visitor.field && visible && role && INTERACTIVE.has(role)) visitor.field(el, frame, offsets[frame]);
        for (const child of childrenOf(el)) visit(child, childDepth, frame, childInRef);
        if (visitor.leave) visitor.leave(el);
      };
      for (const child of childrenOf(document.body || document.documentElement)) visit(child, 0, 0, false);
      return { offsets };
    }

    /// Where a frame element's document starts, relative to the element's own viewport: inside its border and padding.
    function contentOrigin(el) {
      const rect = el.getBoundingClientRect(), style = styleOf(el);
      return { x: rect.left + el.clientLeft + (parseFloat(style.paddingLeft) || 0), y: rect.top + el.clientTop + (parseFloat(style.paddingTop) || 0) };
    }

    /// A window's place among the frames from the top: the index of each frame in its parent's `frames`, which a script may read of a frame of any site.
    function framePathOf(win) {
      const path = [];
      try {
        for (let w = win; w && w !== w.top; w = w.parent) {
          const parent = w.parent;
          let found = -1;
          for (let index = 0; index < parent.length; index += 1) if (parent[index] === w) { found = index; break; }
          if (found < 0) return null;
          path.unshift(found);
        }
      } catch (error) { return null; }
      return path;
    }

    /// The path of the frame that a frame element shows.
    function childPath(el) {
      const parent = framePathOf(windowOf(el)), win = el.contentWindow;
      if (!parent || !win) return null;
      const frames = windowOf(el);
      for (let index = 0; index < frames.length; index += 1) if (frames[index] === win) return parent.concat([index]);
      return null;
    }

    /// The frame element in a document that shows the frame at `index` of the document's window, through open shadow roots.
    function frameElementAt(doc, index) {
      const win = doc.defaultView;
      let target = null;
      try { target = win.frames[index]; } catch (error) { target = null; }
      if (!target) return null;
      const visit = (root) => {
        for (const el of root.querySelectorAll("*")) {
          if ((tagOf(el) === "iframe" || tagOf(el) === "frame") && el.contentWindow === target) return el;
          if (el.shadowRoot) { const inner = visit(el.shadowRoot); if (inner) return inner; }
        }
        return null;
      };
      return visit(doc);
    }

    function factsOf(el, role, frame, offset) {
      const name = nameOf(el, role);
      const rect = el.getBoundingClientRect();
      const type = typeOf(el);
      const tokens = el.getAttribute("autocomplete");
      const isButton = tagOf(el) === "button" || ["submit", "button", "reset", "image"].includes(type);
      const submits = submitsForm(el);
      // A submit control sends the form itself; Enter in a field sends it with the form's default button.
      const submitter = submits ? el : defaultSubmitterOf(el.form);
      return {
        tag: tagOf(el), role, name, inputType: type, autocomplete: tokens || null, valueClass: valueClassOf(el, name),
        value: isButton ? cut(el.getAttribute("value") || "", MAX_NAME) || null : null,
        isEditable: isEditable(el), isFileInput: type === "file", isSelect: tagOf(el) === "select", submitsForm: submits,
        formKey: formKeyOf(el, frame), formFields: formFieldsOf(el.form), formActionHost: el.form ? hostOf(actionOf(el.form, submitter), el.ownerDocument.baseURI) : null,
        submitterName: !submits && submitter ? nameOf(submitter, "button") || null : null,
        submitterValue: !submits && submitter ? cut(submitter.getAttribute("value") || "", MAX_NAME) || null : null,
        box: { x: rect.left + offset.x, y: rect.top + offset.y, w: rect.width, h: rect.height },
      };
    }

    function valueOf(el, valueClass) {
      if (!op.reveal && (op.shared || valueClass)) return null;
      const tag = tagOf(el), type = typeOf(el);
      if (tag === "select") return cut(Array.from(el.selectedOptions).map((o) => o.label || o.text).join(", "), MAX_VALUE);
      if (tag === "textarea" || (tag === "input" && TEXT_TYPES.has(type)) || type === "range") return cut(el.value, MAX_VALUE);
      if (isEditable(el)) return cut(textOf(el), MAX_VALUE);
      return null;
    }

    function snapshot() {
      const nodes = [];
      let pending = null;
      let target = op.ref || null, inTarget = !target, targetElement = null, stale = false;
      const flush = () => { if (pending && pending.text.trim()) nodes.push({ depth: pending.depth, role: "text", text: cut(pending.text, MAX_TEXT) }); pending = null; };
      const emit = (node) => { if (inTarget) { flush(); nodes.push(node); } };
      walk({
        ref(el, role, depth, frame, index) {
          const name = nameOf(el, role);
          const fingerprint = fingerprintOf(el, role, name);
          if (target && !inTarget && frame === target.frame && index === target.index) {
            if (fingerprint !== target.fingerprint) { stale = true; this.done = true; return; }
            inTarget = true;
            targetElement = el;
          }
          const valueClass = valueClassOf(el, name);
          const type = typeOf(el);
          const node = { depth, role, name, ref: (frame ? "f" + frame : "") + "e" + index, fingerprint, valueClass, value: valueOf(el, valueClass),
            inputType: type, isEditable: isEditable(el), isFileInput: type === "file", disabled: el.matches(":disabled") || el.getAttribute("aria-disabled") === "true" || null };
          if (role === "checkbox" || role === "radio" || role === "switch") node.checked = !!(el.checked || el.getAttribute("aria-checked") === "true");
          if (role === "link" && el.href) {
            try { node.href = new URL(el.href.baseVal ?? el.href, el.baseURI).href; } catch (error) {}
          }
          if (submitsForm(el)) { node.submits = true; node.formFields = formFieldsOf(el.form); }
          emit(node);
        },
        landmark(el, role, depth) {
          const node = { depth, role, name: nameOf(el, role) };
          if (role === "heading") node.level = Number((el.getAttribute("aria-level") || tagOf(el).slice(1))) || 2;
          if (role === "img" && !op.full) return;
          emit(node);
        },
        frame(el, depth, parent, index) { emit({ depth, role: "frame", name: nameOf(el, "frame"), frame: index, path: childPath(el) }); },
        otherFrame(el, depth, parent, offset, index) { emit({ depth, role: "frame", name: nameOf(el, "frame"), otherSite: true, frameURL: el.src || null, frame: index, path: childPath(el) }); },
        text(node, depth) {
          // A label's text is its field's name already.
          const parent = node.parentElement || node.getRootNode().host;
          if (!op.full || !inTarget || !parent || parent.closest("label") || !isVisible(parent)) return;
          const data = node.data.replace(/\s+/g, " ");
          if (!data.trim()) { if (pending) pending.text += " "; return; }
          if (!pending || pending.depth !== depth || pending.text.length >= MAX_TEXT) { flush(); pending = { depth, text: "" }; }
          pending.text += data;
        },
        leave(el) {
          if (el === targetElement) { flush(); inTarget = false; this.done = true; }
          else if (op.full && pending && styleOf(el).display !== "inline") flush();
        },
      });
      flush();
      if (target && !targetElement) stale = true;
      return { url: location.href, title: document.title, nodes, stale: stale || null, path: framePathOf(window) };
    }

    /// The element a ref names, if the walk finds one there with the same fingerprint.
    function resolve(target) {
      let found = null, problem = "notFound";
      walk({
        ref(el, role, depth, frame, index, offset) {
          if (frame !== target.frame || index !== target.index) return;
          this.done = true;
          if (target.fingerprint && fingerprintOf(el, role, nameOf(el, role)) !== target.fingerprint) { problem = "stale"; return; }
          found = { el, role, frame, offset };
        },
      });
      return found ? { found } : { problem };
    }

    function offsetOf(el) {
      let x = 0, y = 0, win = windowOf(el);
      while (win && win !== window && win.frameElement) {
        const origin = contentOrigin(win.frameElement);
        x += origin.x;
        y += origin.y;
        win = win.parent;
      }
      return { x, y };
    }

    const read = (getter, node) => { try { return getter.call(node); } catch (error) { return null; } };
    /// The node above one as the page shows it: its slot, its parent, or, for a shadow root, its host. Null above the document and above an element taken out of it.
    const above = (node) => read(SLOT_OF, node) || read(PARENT_OF, node) || read(SHADOW_HOST_OF, node);

    function contains(outer, inner) {
      for (let node = inner; node; node = above(node)) if (node === outer) return true;
      return false;
    }

    /// Why no action can reach the element wherever the page is scrolled: it must be connected, visible unless it is a file input, and enabled.
    function unusable(el) {
      if (!el.isConnected) return { problem: "detached" };
      if (!isVisible(el) && typeOf(el) !== "file") return { problem: "hidden" };
      if (el.matches(":disabled") || el.getAttribute("aria-disabled") === "true") return { problem: "disabled" };
      return null;
    }

    function centerOf(el) {
      const root = el.getRootNode();
      const rects = el.getClientRects();
      if (rects.length > 1 && root.elementFromPoint) {
        for (const rect of rects) {
          if (!rect.width || !rect.height) continue;
          const x = rect.left + rect.width / 2, y = rect.top + rect.height / 2;
          if (contains(el, root.elementFromPoint(x, y))) return { x, y };
        }
      }
      const rect = el.getBoundingClientRect();
      return { x: rect.left + rect.width / 2, y: rect.top + rect.height / 2 };
    }

    /// Why an action cannot reach the element, after it scrolls into view, or null when it can: it must be usable and on top at its center. A hidden file input has no center, and its click goes through `click()` alone.
    function blocked(el) {
      const reason = unusable(el);
      if (reason) return reason;
      if (isHiddenFileInput(el)) return null;
      scrollIntoView(el);
      const { x, y } = centerOf(el);
      const root = el.getRootNode();
      const hit = (root.elementFromPoint ? root.elementFromPoint(x, y) : null) || el.ownerDocument.elementFromPoint(x, y);
      if (!hit) return { problem: "offscreen" };
      if (read(SHADOW_HOST_OF, root) === hit) {
        for (const slot of el.querySelectorAll("slot")) {
          for (const text of slot.assignedNodes({ flatten: true })) {
            if (text.nodeType !== 3) continue;
            const range = el.ownerDocument.createRange();
            range.selectNodeContents(text);
            if (Array.from(range.getClientRects()).some(r => r.left <= x && x < r.right && r.top <= y && y < r.bottom)) return null;
          }
        }
      }
      if (contains(el, hit) || contains(hit, el) && hit.localName === "label") return null;
      if (el.labels && Array.from(el.labels).some((label) => contains(label, hit))) return null;
      if (hit.localName === "label" && hit.control === el) return null;
      return { problem: "covered", cover: describe(hit), hasFocus: root.activeElement === el };
    }

    /// Why an action cannot reach the element. Keys and text go to the focused element whatever lies over it, as in a field whose suggestions the page shows on top of it.
    function unreachable(el, kind) {
      if (kind === "press") return unusable(el);
      const reason = blocked(el);
      return kind === "type" && reason && reason.hasFocus ? null : reason;
    }

    /// The element at a point of the viewport, through open shadow roots and frames of the page's origin, and the control it is in, or the element itself when it is in none: what a press there reaches, with where its document starts in this one's viewport. A point outside the viewport is a problem; one in a frame of another site is `inOtherFrame`, with the frame's path and the point in that frame's viewport, since that frame's own script answers for it.
    function targetAt(point) {
      if (!point || point.x < 0 || point.y < 0 || point.x >= innerWidth || point.y >= innerHeight) return { problem: "offscreen" };
      let doc = document, x = point.x, y = point.y;
      const origin = { x: 0, y: 0 };
      for (let level = 0; level < 16; level += 1) {
        let hit = doc.elementFromPoint(x, y);
        for (let depth = 0; hit && hit.shadowRoot && depth < 32; depth += 1) {
          const inner = hit.shadowRoot.elementFromPoint(x, y);
          if (!inner || inner === hit) break;
          hit = inner;
        }
        if (!hit) return { problem: "offscreen" };
        if (tagOf(hit) === "iframe" || tagOf(hit) === "frame") {
          const start = contentOrigin(hit);
          let inner = null;
          try { inner = hit.contentDocument; } catch (error) { inner = null; }
          if (inner && inner.documentElement) {
            origin.x += start.x; origin.y += start.y;
            x -= start.x; y -= start.y;
            doc = inner;
            continue;
          }
          return { problem: "inOtherFrame", cover: describe(hit), path: childPath(hit), local: { x: x - start.x, y: y - start.y } };
        }
        let control = null;
        for (let node = hit; node; node = above(node)) {
          if (isControl(node)) { control = node; break; }
        }
        const el = control || hit;
        return { el, role: roleOf(el) || tagOf(el), origin };
      }
      return { problem: "offscreen" };
    }

    function elementAt() {
      const found = targetAt(op.point);
      if (!found.el) return { url: location.href, problem: found.problem, cover: found.cover || null, path: found.path || null, local: found.local || null, visual: visual() };
      const facts = factsOf(found.el, found.role, 0, offsetOf(found.el));
      return Object.assign({ url: location.href, facts, viewport: { w: innerWidth, h: innerHeight }, visual: visual() }, unusable(found.el) || {});
    }

    function element() {
      if (!op.ref) {
        let el = document.activeElement;
        while (el && el.shadowRoot && el.shadowRoot.activeElement) el = el.shadowRoot.activeElement;
        while (el && (tagOf(el) === "iframe" || tagOf(el) === "frame")) {
          let inner = null;
          try { inner = el.contentDocument; } catch (error) { inner = null; }
          // Focus in a frame of another site: that frame's own script reads its focused element.
          if (!inner) return { url: location.href, focusPath: childPath(el), viewport: { w: innerWidth, h: innerHeight } };
          if (!inner.activeElement) break;
          el = inner.activeElement;
          while (el.shadowRoot && el.shadowRoot.activeElement) el = el.shadowRoot.activeElement;
        }
        if (!el || el === document.body || el === document.documentElement) return { url: location.href, viewport: { w: innerWidth, h: innerHeight } };
        return { url: location.href, facts: factsOf(el, roleOf(el) || tagOf(el), 0, offsetOf(el)), viewport: { w: innerWidth, h: innerHeight } };
      }
      const resolved = resolve(op.ref);
      if (!resolved.found) return { url: location.href, problem: resolved.problem };
      const { el, role, frame } = resolved.found;
      const reason = op.scroll ? blocked(el) : unusable(el);
      const facts = factsOf(el, role, frame, offsetOf(el));
      return Object.assign({ url: location.href, facts, viewport: { w: innerWidth, h: innerHeight } }, reason || {});
    }

    // Only the main document walks to the field. A new document or an identical replacement
    // input cannot inherit the original field's check. The weak map never stores the value.
    function protectedInput() {
      const target = op.action;
      if (window !== top || location.href !== target.address || location.origin !== target.origin || window.origin !== target.origin) return false;
      const { found } = resolve(target.ref);
      if (!found) return op.kind ? false : { url: location.href, problem: "stale" };
      const { el, role, frame } = found;
      const win = windowOf(el);
      if (!win || win.origin !== location.origin || win.location.origin !== location.origin) return false;
      const textarea = el instanceof win.HTMLTextAreaElement;
      if (!textarea && !(el instanceof win.HTMLInputElement)) return false;
      const type = el.type;
      if (!textarea && !["text", "email", "search", "tel", "url", "password"].includes(type)) return false;
      if (el.readOnly || el.getAttribute("aria-readonly") === "true" || el.inputMode === "none" ||
          (op.scroll ? blocked(el) : unusable(el))) return false;
      const fields = window[Symbol.for("arch.agent.protectedFields")] ??= new WeakMap();
      const key = formKeyOf(el, frame);
      if (!op.kind) {
        fields.set(el, { token: target.token, doc: el.ownerDocument, form: el.form, key, type });
        return { url: location.href, facts: factsOf(el, role, frame, offsetOf(el)) };
      }
      const pinned = fields.get(el);
      if (!pinned || pinned.token !== target.token || pinned.doc !== el.ownerDocument || pinned.form !== el.form ||
          pinned.key !== key || pinned.type !== type || op.kind !== (type === "password" ? "password" : "text")) return false;
      if (op.value === undefined) return true;
      fields.delete(el);
      // No focus change, key events or page callbacks between the target check and the native setter.
      const prototype = textarea ? win.HTMLTextAreaElement.prototype : win.HTMLInputElement.prototype;
      if (el.type !== type || el.readOnly || el.inputMode === "none" || unusable(el)) return false;
      Object.getOwnPropertyDescriptor(prototype, "value").set.call(el, op.value);
      el.dispatchEvent(new win.InputEvent("input", { bubbles: true, composed: true, inputType: "insertReplacementText" }));
      el.dispatchEvent(new win.Event("change", { bubbles: true }));
      return true;
    }

    function boxes() {
      const list = [];
      const add = (el, offset, kind, url) => {
        for (const rect of el.getClientRects()) if (rect.width > 0 && rect.height > 0) list.push({ x: rect.left + offset.x, y: rect.top + offset.y, w: rect.width, h: rect.height, kind, url: url || null });
      };
      // Every subtree that shows on the screen, `aria-hidden` and `inert` ones too, as when a dialog's library hides the page behind it from assistive apps.
      walk({
        field(el, frame, offset) {
          const cls = valueClassOf(el, nameOf(el, roleOf(el)));
          // With reveal, as the mode decides, all field classes show.
          if (cls) { if (!op.reveal) add(el, offset, cls); }
          else if (!op.reveal && op.shared && (isEditable(el) || tagOf(el) === "select")) add(el, offset, "shared");
          // The engine's control draws the names of the files picked (P7), which show with reveal.
          else if (!op.reveal && typeOf(el) === "file" && el.files && el.files.length) add(el, offset, "file");
        },
        otherFrame(el, depth, frame, offset) { add(el, offset, "frame", el.src); },
        extensionFrame(el, frame, offset) { add(el, offset, "extension"); },
      }, true);
      const root = document.documentElement;
      return { url: location.href, viewport: { w: innerWidth, h: innerHeight }, page: { w: Math.max(root.scrollWidth, innerWidth), h: Math.max(root.scrollHeight, innerHeight) },
        scrollX, scrollY, boxes: list };
    }

    const MODIFIERS = { Shift: "shiftKey", Control: "ctrlKey", Alt: "altKey", Meta: "metaKey" };
    const KEY_CODES = { Enter: "Enter", Escape: "Escape", Tab: "Tab", Backspace: "Backspace", Delete: "Delete", ArrowUp: "ArrowUp", ArrowDown: "ArrowDown",
      ArrowLeft: "ArrowLeft", ArrowRight: "ArrowRight", Home: "Home", End: "End", PageUp: "PageUp", PageDown: "PageDown", Space: "Space" };

    /// The DOM's `button` and `buttons` of each mouse button.
    const BUTTONS = { left: { button: 0, buttons: 1 }, middle: { button: 1, buttons: 4 }, right: { button: 2, buttons: 2 } };

    /// Dispatches pointer and mouse events on the element, at its center or at `at`; `held` names the button that a move or a press holds.
    function pointer(el, kinds, modifiers, detail, at, button, held, related) {
      const win = windowOf(el);
      const point = at || centerOf(el);
      const press = BUTTONS[button || "left"], hold = held ? BUTTONS[held].buttons : 0;
      const init = Object.assign({ bubbles: true, cancelable: true, composed: true, view: win, clientX: point.x, clientY: point.y,
        button: press.button, detail: detail || 1, pointerId: 1, pointerType: "mouse", isPrimary: true }, modifiers);
      let proceed = true;
      for (const kind of kinds) {
        const bubbles = !kind.endsWith("enter") && !kind.endsWith("leave");
        const Event = kind.startsWith("pointer") && win.PointerEvent ? win.PointerEvent : win.MouseEvent;
        const targets = [];
        for (let node = el; node; node = above(node)) {
          if (!bubbles && related && contains(node, related)) break;
          if (node.nodeType === 1) targets.push(node);
          if (bubbles) break;
        }
        if (kind.endsWith("enter")) targets.reverse();
        for (const target of targets) {
          const options = { bubbles, composed: bubbles, cancelable: bubbles, relatedTarget: related || null, buttons: kind.endsWith("down") ? press.buttons : hold };
          proceed = target.dispatchEvent(new Event(kind, Object.assign({}, init, options))) && proceed;
        }
      }
      return proceed;
    }

    /// Whether a press on the element starts the page's HTML drag and drop: it, or an element it is in, is draggable, as links and images are by default.
    function startsDrag(el) {
      for (let node = el; node; node = above(node)) {
        if (node.nodeType !== 1) continue;
        if (node.draggable === true) return true;
        if (node.getAttribute && node.getAttribute("draggable") === "false") return false;
      }
      return false;
    }

    /// The element under a point of the document's viewport, through open shadow roots.
    function hitAt(doc, p) {
      if (!p) return null;
      let hit = doc.elementFromPoint(p.x, p.y);
      for (let depth = 0; hit && hit.shadowRoot && depth < 32; depth += 1) {
        const inner = hit.shadowRoot.elementFromPoint(p.x, p.y);
        if (!inner || inner === hit) break;
        hit = inner;
      }
      return hit;
    }

    /// A drag through DOM events, from the element at `from` to the point `to`, in `steps` moves: pointer and mouse events with the button held, and for an element that starts the page's drag and drop, its drag events with one DataTransfer from `dragstart` to `drop`.
    function dragThrough(source, from, to, steps) {
      const win = windowOf(source), doc = source.ownerDocument;
      const path = [];
      for (let index = 1; index <= steps; index += 1) path.push({ x: from.x + (to.x - from.x) * index / steps, y: from.y + (to.y - from.y) * index / steps });
      pointer(source, ["pointerover", "pointerenter", "mouseover", "mouseenter", "pointerdown", "mousedown"], {}, 1, from, "left", "left");
      const html = startsDrag(source) && win.DragEvent && win.DataTransfer;
      let data = null, over = null, dropped = false;
      const drag = (el, kind, at) => {
        const init = { bubbles: true, cancelable: kind !== "dragleave" && kind !== "dragend", composed: true, view: win, clientX: at.x, clientY: at.y, dataTransfer: data };
        return el.dispatchEvent(new win.DragEvent(kind, init));
      };
      if (html) {
        data = new win.DataTransfer();
        if (!drag(source, "dragstart", from)) return { hit: describe(source), html: true, cancelled: true };
      }
      let last = source;
      for (const p of path) {
        const el = hitAt(doc, p) || last;
        if (html) {
          if (el !== over) {
            if (over) drag(over, "dragleave", p);
            drag(el, "dragenter", p);
            over = el;
          }
          drag(el, "dragover", p);
        } else {
          if (el !== last) {
            pointer(last, ["pointerout", "pointerleave", "mouseout", "mouseleave"], {}, 0, p, "left", "left", el);
            pointer(el, ["pointerover", "pointerenter", "mouseover", "mouseenter"], {}, 0, p, "left", "left", last);
          }
          pointer(el, ["pointermove", "mousemove"], {}, 0, p, "left", "left");
        }
        last = el;
      }
      const target = hitAt(doc, to) || last;
      if (html) {
        // A drop goes only where the page took the drag, as its `dragover` handler does by preventing the event's default action.
        const accepts = !drag(target, "dragover", to);
        if (accepts) { drag(target, "drop", to); dropped = true; } else drag(target, "dragleave", to);
        drag(source, "dragend", to);
      }
      pointer(target, ["pointerup", "mouseup"], {}, 1, to, "left", null);
      return { hit: describe(source), target: describe(target), html: !!html, dropped };
    }

    function press(el, keys) {
      const win = windowOf(el);
      const parts = keys.split("+");
      const name = parts.pop();
      const modifiers = {};
      for (const part of parts) if (MODIFIERS[part]) modifiers[MODIFIERS[part]] = true;
      const key = name === "Space" ? " " : name;
      const code = KEY_CODES[name] || (key.length === 1 ? (/[a-z]/i.test(key) ? "Key" + key.toUpperCase() : /[0-9]/.test(key) ? "Digit" + key : "") : name);
      const init = Object.assign({ key, code, bubbles: true, cancelable: true, composed: true, view: win }, modifiers);
      const proceed = el.dispatchEvent(new win.KeyboardEvent("keydown", init));
      if (proceed && (key.length === 1 || key === "Enter")) el.dispatchEvent(new win.KeyboardEvent("keypress", init));
      el.dispatchEvent(new win.KeyboardEvent("keyup", init));
      // Enter submits with the form's default button, or on a submit input with that input, as a click on it would: the one whose name and `formaction` the policy read. As in a browser, a disabled default button submits nothing.
      if (proceed && key === "Enter" && !Object.keys(modifiers).length && tagOf(el) === "input" && el.form) {
        const button = submitsForm(el) ? el : defaultSubmitterOf(el.form);
        if (!button || !button.matches(":disabled")) el.form.requestSubmit(button || undefined);
      }
    }

    function typeInto(el, text, replace) {
      const win = windowOf(el), doc = el.ownerDocument;
      el.focus();
      if (tagOf(el) === "input" || tagOf(el) === "textarea") {
        const prototype = tagOf(el) === "input" ? win.HTMLInputElement.prototype : win.HTMLTextAreaElement.prototype;
        const setter = Object.getOwnPropertyDescriptor(prototype, "value").set;
        setter.call(el, (replace ? "" : el.value) + text);
        el.dispatchEvent(new win.InputEvent("input", { bubbles: true, composed: true, inputType: "insertText", data: text }));
        el.dispatchEvent(new win.Event("change", { bubbles: true }));
      } else {
        const selection = doc.getSelection();
        const range = doc.createRange();
        range.selectNodeContents(el);
        if (!replace) range.collapse(false);
        selection.removeAllRanges();
        selection.addRange(range);
        doc.execCommand("insertText", false, text);
      }
    }

    function act() {
      const action = op.action;
      const reply = { url: location.href };
      // One step of the pointer's glide: the element under the point gets a move, and over and enter when the pointer comes from another element, which gets out and leave.
      if (action.kind === "move") {
        const at = (p) => {
          if (!p || p.x < 0 || p.y < 0 || p.x >= innerWidth || p.y >= innerHeight) return null;
          let hit = document.elementFromPoint(p.x, p.y);
          for (let depth = 0; hit && hit.shadowRoot && depth < 32; depth += 1) {
            const inner = hit.shadowRoot.elementFromPoint(p.x, p.y);
            if (!inner || inner === hit) break;
            hit = inner;
          }
          return hit;
        };
        const el = at(action.point), before = at(action.from);
        if (!el) return reply;
        if (before && before !== el) pointer(before, ["pointerout", "pointerleave", "mouseout", "mouseleave"], {}, 0, action.point, null, null, el);
        if (before !== el) pointer(el, ["pointerover", "pointerenter", "mouseover", "mouseenter"], {}, 0, action.point, null, null, before);
        pointer(el, ["pointermove", "mousemove"], {}, 0, action.point);
        return reply;
      }
      if (action.kind === "scroll" && !action.ref) {
        const amount = action.amount || Math.round((action.direction === "left" || action.direction === "right" ? innerWidth : innerHeight) * 0.8);
        const dx = action.direction === "left" ? -amount : action.direction === "right" ? amount : 0;
        const dy = action.direction === "up" ? -amount : action.direction === "down" ? amount : 0;
        try { window.scrollBy({ left: dx, top: dy, behavior: "instant" }); } catch (error) { window.scrollBy(dx, dy); }
        return Object.assign(reply, { scrollX, scrollY });
      }
      let el = null;
      if (action.point) {
        const found = targetAt(action.point);
        if (!found.el) return Object.assign(reply, { problem: found.problem, cover: found.cover || null, path: found.path || null, local: found.local || null });
        el = found.el;
        const reason = unusable(el);
        if (reason) return Object.assign(reply, reason);
        // Events in a frame of the page's origin carry the point in that frame's viewport.
        if (found.origin && (found.origin.x || found.origin.y)) {
          action.point = { x: action.point.x - found.origin.x, y: action.point.y - found.origin.y };
          if (action.to) action.to = { x: action.to.x - found.origin.x, y: action.to.y - found.origin.y };
        }
      } else if (action.ref) {
        const resolved = resolve(action.ref);
        if (!resolved.found) return Object.assign(reply, { problem: resolved.problem });
        el = resolved.found.el;
        const reason = action.kind === "scroll" ? (el.isConnected ? null : { problem: "detached" }) : unreachable(el, action.kind);
        if (reason) return Object.assign(reply, reason);
      } else {
        el = focusedElement() || document.body;
        while ((tagOf(el) === "iframe" || tagOf(el) === "frame") && el.contentDocument?.activeElement) {
          el = el.contentDocument.activeElement;
          while (el.shadowRoot && el.shadowRoot.activeElement) el = el.shadowRoot.activeElement;
        }
      }
      reply.hit = describe(el);
      const modifiers = {};
      for (const name of action.modifiers || []) modifiers[MODIFIERS[name]] = true;
      switch (action.kind) {
        case "click": {
          const at = action.point || null;
          // Another button fires `contextmenu` or `auxclick`, never `click`.
          if (action.button === "right" || action.button === "middle") {
            for (let count = 1; count <= (action.count || 1); count += 1) {
              pointer(el, ["pointerover", "pointerenter", "mouseover", "mouseenter", "pointerdown", "mousedown"], modifiers, count, at, action.button, action.button);
              if (action.button === "right") pointer(el, ["contextmenu"], modifiers, count, at, "right", "right");
              pointer(el, ["pointerup", "mouseup", "auxclick"], modifiers, count, at, action.button, null);
            }
            break;
          }
          for (let count = 1; count <= (action.count || 1); count += 1) {
            pointer(el, ["pointerover", "pointerenter", "mouseover", "mouseenter", "pointerdown", "mousedown"], modifiers, count, at);
            if (el.focus) el.focus();
            pointer(el, ["pointerup", "mouseup"], modifiers, count, at);
            if (Object.keys(modifiers).length || count > 1 || at || typeof el.click !== "function") pointer(el, ["click"], modifiers, count, at);
            else el.click();
          }
          if ((action.count || 1) > 1) pointer(el, ["dblclick"], modifiers, 2, at);
          break;
        }
        case "hover": pointer(el, ["pointerover", "pointerenter", "mouseover", "mouseenter", "pointermove", "mousemove"], {}, 0, action.point || null); break;
        case "drag": {
          const from = action.point || centerOf(el);
          const to = action.to;
          if (!to || to.x < 0 || to.y < 0 || to.x >= innerWidth || to.y >= innerHeight) return Object.assign(reply, { problem: "offscreen" });
          const dragged = dragThrough(el, from, to, Math.max(1, Math.min(action.steps || 12, 60)));
          reply.target = dragged.target || null;
          reply.dropped = dragged.html ? dragged.dropped : null;
          break;
        }
        case "type": {
          if (!isEditable(el)) return Object.assign(reply, { problem: "notEditable" });
          typeInto(el, action.text || "", !!action.replace);
          if (action.submit) press(el, "Enter");
          break;
        }
        case "press": press(el, action.keys || ""); break;
        case "select": {
          if (tagOf(el) !== "select") return Object.assign(reply, { problem: "notSelect" });
          const options = Array.from(el.options);
          const chosen = [];
          for (const value of action.values || []) {
            const option = options.find((o) => o.value === value) || options.find((o) => (o.label || o.text).trim() === value.trim());
            if (!option) return Object.assign(reply, { problem: "noOption", missing: value });
            chosen.push(option);
          }
          if (!el.multiple && chosen.length > 1) return Object.assign(reply, { problem: "single" });
          for (const option of options) option.selected = chosen.includes(option);
          const win = windowOf(el);
          el.dispatchEvent(new win.Event("input", { bubbles: true }));
          el.dispatchEvent(new win.Event("change", { bubbles: true }));
          reply.selected = Array.from(el.selectedOptions).map((o) => cut(o.label || o.text, MAX_NAME));
          break;
        }
        case "scroll": {
          scrollIntoView(el);
          reply.scrollX = scrollX;
          reply.scrollY = scrollY;
          break;
        }
      }
      return reply;
    }

    /// The main frame's focused element, through open shadow roots; focus in a frame stays the frame's element.
    function focusedElement() {
      let el = document.activeElement;
      while (el && el.shadowRoot && el.shadowRoot.activeElement) el = el.shadowRoot.activeElement;
      return el;
    }

    /// The visual viewport in CSS pixels of the layout viewport, which `getBoundingClientRect()` measures in, with its pinch zoom.
    function visual() {
      const vv = window.visualViewport;
      return vv ? { left: vv.offsetLeft, top: vv.offsetTop, scale: vv.scale, w: vv.width, h: vv.height } : { left: 0, top: 0, scale: 1, w: innerWidth, h: innerHeight };
    }

    /// Places the selection where trusted text goes: over the field's text, which the text replaces, or at its end, as `act` adds after it. False for a field without a selection to place, such as an email or number field that holds text.
    function placeSelection(el, replace) {
      const tag = tagOf(el);
      if (tag === "input" || tag === "textarea") {
        let start = null;
        try { start = el.selectionStart; } catch (error) { start = null; }
        if (start === null) return !el.value;
        if (replace) el.select();
        else el.setSelectionRange(el.value.length, el.value.length);
        return true;
      }
      const doc = el.ownerDocument, selection = doc.getSelection(), range = doc.createRange();
      range.selectNodeContents(el);
      if (!replace) range.collapse(false);
      selection.removeAllRanges();
      selection.addRange(range);
      return true;
    }

    const CONTROLS = \#(AgentPageScripts.controlsLiteral);
    const CONTROL_ROLES = new Set(CONTROLS.roles), CONTROL_TAGS = new Set(CONTROLS.tags);

    /// Whether an element is a control, as the target check counts one.
    function isControl(node) {
      if (!node || node.nodeType !== 1) return false;
      const tag = tagOf(node);
      if (CONTROL_TAGS.has(tag)) return true;
      if ((tag === "a" || tag === "area") && node.hasAttribute("href")) return true;
      return CONTROL_ROLES.has((node.getAttribute("role") || "").trim().split(/\s+/)[0].toLowerCase());
    }

    /// Whether a press at the element's center would reach another control first, such as a button inside a grid cell, whose facts the policy did not read. The hit follows open shadow roots, as the event's target does.
    function controlAtCenter(el) {
      const { x, y } = centerOf(el);
      const root = el.getRootNode();
      let hit = (root.elementFromPoint ? root.elementFromPoint(x, y) : null) || el.ownerDocument.elementFromPoint(x, y);
      // A hit on the host for bare slotted text cannot identify the control to the trusted event check.
      if (hit && read(SHADOW_HOST_OF, root) === hit) return true;
      for (let depth = 0; hit && hit.shadowRoot && depth < 32; depth += 1) {
        const inner = hit.shadowRoot.elementFromPoint(x, y);
        if (!inner || inner === hit) break;
        hit = inner;
      }
      for (let node = hit; node; node = above(node)) {
        if (node === el || (tagOf(node) === "label" && node.control === el)) return false;
        if (isControl(node)) return true;
      }
      return false;
    }

    /// Readies trusted input (docs/agents.md, Actions): the element passes `act`'s checks, and a click's has no other control at its center; for `type`, and `press` with a ref, the element itself takes focus; for `press` without a ref, the element the policy read still has focus. Then the target check of the element's own document is armed in the same task, so no page script runs between the checks and the arming, and the reply carries its token. A scroll without a ref arms the check to count the wheel turn. An element in a frame, of this origin or another, is `inFrame`, with the frame's path and the point in its viewport, since that frame's own script readies the input there; a drag of an element that starts the page's HTML drag and drop is `htmlDrag`, which goes as DOM events, since the engine's own drag would follow the hardware's pointer.
    function prepare() {
      const action = op.action;
      const reply = { url: location.href, viewport: visual() };
      const check = globalThis.\#(AgentPageScripts.targetCheckName);
      if (!check) return Object.assign(reply, { problem: "noCheck" });
      if (action.kind === "scroll" && !action.ref) {
        reply.token = check.arm(document.documentElement, false, action.kinds, action.need, action.holdMs, false);
        return reply;
      }
      let el = null, exact = false;
      if (action.point) {
        const found = targetAt(action.point);
        if (!found.el) {
          if (found.problem === "inOtherFrame") return Object.assign(reply, { problem: "inFrame", path: found.path || null, local: found.local || null });
          return Object.assign(reply, { problem: found.problem, cover: found.cover || null });
        }
        el = found.el;
        if (windowOf(el) !== window) return Object.assign(reply, { problem: "inFrame", path: framePathOf(windowOf(el)), local: { x: action.point.x - found.origin.x, y: action.point.y - found.origin.y } });
        const reason = unusable(el);
        if (reason) return Object.assign(reply, reason);
        // The control under the point must still be the one the policy read.
        if (!action.expect || tagOf(el) !== action.expect.tag || found.role !== action.expect.role || nameOf(el, found.role) !== action.expect.name) return Object.assign(reply, { problem: "stale" });
        if (action.kind === "drag" && startsDrag(el)) return Object.assign(reply, { problem: "htmlDrag" });
        reply.hit = describe(el);
        reply.editable = false;
        reply.point = { x: action.point.x, y: action.point.y };
        reply.token = check.arm(el, false, action.kinds, action.need, action.holdMs, !!action.menu);
        return reply;
      }
      if (action.ref) {
        const resolved = resolve(action.ref);
        if (!resolved.found) return Object.assign(reply, { problem: resolved.problem });
        if (resolved.found.frame !== 0) return Object.assign(reply, { problem: "inFrame", path: framePathOf(windowOf(resolved.found.el)) });
        el = resolved.found.el;
        const reason = unreachable(el, action.kind);
        if (reason) return Object.assign(reply, reason);
        if (action.kind === "click" && isHiddenFileInput(el)) return Object.assign(reply, { problem: "invisible" });
        if (action.kind === "click" && controlAtCenter(el)) return Object.assign(reply, { problem: "inner" });
        if (action.kind === "drag" && startsDrag(el)) return Object.assign(reply, { problem: "htmlDrag" });
      } else {
        el = focusedElement();
        if (el && (tagOf(el) === "iframe" || tagOf(el) === "frame")) {
          let inner = null;
          try { inner = el.contentDocument; } catch (error) { inner = null; }
          return Object.assign(reply, { problem: "inFrame", path: inner ? framePathOf(inner.defaultView) : childPath(el) });
        }
        const none = !el || el === document.body || el === document.documentElement;
        if (!action.focus !== none) return Object.assign(reply, { problem: "stale" });
        if (none) {
          el = document.body || document.documentElement;
          exact = true;
        } else {
          const role = roleOf(el) || tagOf(el);
          if (tagOf(el) !== action.focus.tag || role !== action.focus.role || nameOf(el, role) !== action.focus.name) return Object.assign(reply, { problem: "stale" });
        }
      }
      reply.hit = describe(el);
      if (action.kind === "type" || (action.kind === "press" && action.ref)) {
        if (action.kind === "type" && !isEditable(el)) return Object.assign(reply, { problem: "notEditable" });
        // A read-only field takes no text, so trusted text would send no event the check could see.
        if (action.kind === "type" && (tagOf(el) === "input" || tagOf(el) === "textarea") && el.readOnly) return Object.assign(reply, { problem: "readOnly" });
        // The element itself takes focus, not a control inside it, such as a grid cell's button, which would receive the key.
        const before = focusedElement();
        if (before !== el) el.focus();
        const after = focusedElement();
        // A page whose focus handler moved focus on is stale; an element that takes no focus itself, or hands it into its own shadow tree, gets DOM events.
        if (after !== el) return Object.assign(reply, { problem: after === before || (el.shadowRoot && contains(el.shadowRoot, after)) ? "noFocus" : "stale" });
        // A later line of the text goes on where the earlier one ended.
        if (action.kind === "type" && !action.keep && !placeSelection(el, !!action.replace)) return Object.assign(reply, { problem: "noSelection" });
      }
      const keyTarget = exact ? null : focusedElement();
      reply.editable = !!keyTarget && isEditable(keyTarget);
      reply.point = centerOf(el);
      reply.token = check.arm(el, exact, action.kinds, action.need, action.holdMs, !!action.menu);
      return reply;
    }

    /// Where a frame's document starts in this document's viewport: down the path of frame indexes, through the frames of this origin, which this script can read. `consumed` says how many steps it took; a frame of another site stops it, and that frame's own script goes on from there. With `scroll`, a frame element outside this document's viewport scrolls into view first, as far as it must.
    function frameOrigin() {
      let doc = document, x = 0, y = 0, consumed = 0;
      const steps = op.path || [];
      while (consumed < steps.length) {
        const el = frameElementAt(doc, steps[consumed]);
        if (!el) return { url: location.href, problem: "notFound", visual: visual() };
        const win = doc.defaultView;
        let rect = el.getBoundingClientRect();
        if (op.scroll && (rect.bottom <= 0 || rect.right <= 0 || rect.top >= win.innerHeight || rect.left >= win.innerWidth)) {
          try { el.scrollIntoView({ block: "nearest", inline: "nearest", behavior: "instant" }); } catch (error) { el.scrollIntoView(false); }
        }
        const start = contentOrigin(el);
        x += start.x;
        y += start.y;
        consumed += 1;
        let inner = null;
        try { inner = el.contentDocument; } catch (error) { inner = null; }
        if (!inner || !inner.documentElement) break;
        doc = inner;
      }
      return { url: location.href, x, y, consumed, visual: visual() };
    }

    /// This document's frame path, which tells a frame's script apart from another's.
    function framePath() {
      let sameOrigin = false;
      try { sameOrigin = window.top.location.href !== undefined && window.top.document !== undefined; } catch (error) { sameOrigin = false; }
      return { url: location.href, path: framePathOf(window), topOrigin: sameOrigin };
    }

    function inputState() {
      const check = globalThis.\#(AgentPageScripts.targetCheckName);
      const state = check && op.token ? check.read(op.token, op.need || null, !!op.cancelRest, !!op.disarm) : { armed: false, seen: 0, cancelled: false, complete: false };
      return Object.assign({ url: location.href, scrollX, scrollY }, state);
    }

    function releaseInput() {
      const check = globalThis.\#(AgentPageScripts.targetCheckName);
      if (check) check.release();
      return { url: location.href };
    }

    /// The visible text of each same-origin frame the walk enters, as a snapshot reads them, without the frames inside it, which the walk reaches on their own; fields, editable areas, and hidden, `aria-hidden`, and `inert` subtrees give none. Other sites' visible frames are only counted, since no script of the page can read them.
    function frameText() {
      const documents = [];
      let unread = 0;
      walk({
        frame(el) { documents.push(el.contentDocument); },
        otherFrame() { unread += 1; },
      });
      const NO_TEXT = new Set(["input", "select", "textarea", "option", "datalist", "iframe", "frame", "object", "embed", "canvas", "svg"]);
      const frames = [];
      let room = Math.max(0, op.limit || 0);
      for (const doc of documents) {
        let text = "";
        const visit = (node) => {
          if (node.nodeType === 3) {
            const parent = node.parentElement || node.getRootNode().host;
            if (parent && styleOf(parent).visibility === "visible") text += node.data;
            return;
          }
          if (node.nodeType !== 1) return;
          const tag = tagOf(node);
          if (SKIPPED.has(tag) || NO_TEXT.has(tag) || node.isContentEditable || node.getAttribute("aria-hidden") === "true" || node.hasAttribute("inert")) return;
          const style = styleOf(node);
          if (style.display === "none") return;
          for (const child of childrenOf(node)) visit(child);
          if (style.display !== "inline") text += "\n";
        };
        const root = doc && (doc.body || doc.documentElement);
        if (root) visit(root);
        text = text.replace(/[^\S\n]+/g, " ").replace(/\s*\n\s*/g, "\n").trim();
        if (text.length > room) text = text.slice(0, room).replace(/[\uD800-\uDBFF]$/, "");
        room -= text.length;
        if (text) frames.push(text);
      }
      return { url: location.href, frames, unread };
    }

    /// The visible fields of a sign-in or verification step in the page and its same-origin frames: a password field, or a field whose `autocomplete`, name, ID, or label asks for a one-time code, or a short numeric field. It errs toward counting a field, since a count keeps a handoff open.
    function signInFields() {
      const CODE = /one-time-code|current-password|new-password|otp|totp|passcode|one.?time|2fa|mfa|verif|pincode|smscode|authcode|securitycode|twofactor|two.?factor/;
      const WORD = /(^|[^a-z])(pin|code)([^a-z]|$)/;
      let fields = 0;
      walk({
        ref(el, role) {
          if (!["textbox", "spinbutton", "searchbox"].includes(role) || tagOf(el) !== "input") return;
          if (typeOf(el) === "password") { fields += 1; return; }
          const words = ["autocomplete", "name", "id", "aria-label", "placeholder"].map((key) => (el.getAttribute(key) || "").toLowerCase()).join(" ");
          const numeric = (el.getAttribute("inputmode") || "").toLowerCase() === "numeric" && el.maxLength > 0 && el.maxLength <= 8;
          if (CODE.test(words) || WORD.test(words) || numeric) fields += 1;
        },
      });
      return { url: location.href, fields };
    }

    if (op.op === "protectedInput") {
      try {
        const result = protectedInput();
        return JSON.stringify(!op.kind && !result ? { url: location.href, problem: "manualInputRequired" } : result);
      } catch { return "false"; }
    }
    const operations = { snapshot, element, elementAt, boxes, act, prepare, inputState, releaseInput, frameText, signInFields, frameOrigin, framePath };
    return JSON.stringify(operations[op.op]());
    """#
}
