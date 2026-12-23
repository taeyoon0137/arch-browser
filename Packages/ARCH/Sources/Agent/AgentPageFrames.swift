// The documents of a tab's page that the page script runs in (docs/agents.md, Page snapshots and refs): the main frame's, and each frame's, of any site, by the frame's path of frame indexes from the top, which a script of any site can read (`framePathOf` in `AgentPageScripts`). The engines name frames by identifiers of their own (`EngineWebContents.subframes`), so each lookup asks the listed frames' scripts for their paths. Where a frame's document starts in the main frame's viewport comes from the scripts of the frames above it, as far as each can read (`frameOrigin`).
import AgentControl
import ARCHEngine
import Foundation

/// A document of a tab's page: the main frame's, or a frame's, by the engine's identifier and the frame's path.
struct AgentPageDocument: Equatable {
    /// The engine's identifier of the frame; nil for the main frame.
    var frame: String?
    var path: [Int]
    /// Whether the frame's document has another origin than the main frame's, so that a page's script may not move focus into it.
    var isRemote: Bool

    static let main = AgentPageDocument(frame: nil, path: [], isRemote: false)
}

/// How a frame number of a snapshot's refs reaches its document: the frame's path, and for a frame of the main frame's origin, its number in the main frame's walk, by which the main frame's script reaches it where the engine runs no script in frames.
struct AgentFrameRoute: Equatable {
    var path: [Int]
    var mainFrame: Int?
}

extension AgentToolHost {
    /// The most frames a lookup asks for their paths.
    static let frameLookupLimit = 40

    /// The page's frames by path, each with whether its document has the main frame's origin, from the scripts of the frames the engine lists. Frames whose script does not answer are left out.
    func framesByPath(in tab: AgentTabInfo, handle: String) async -> [[Int]: AgentPageDocument] {
        let host = host
        let frames = await withCheckedContinuation { continuation in host.pageFrames(of: tab.id) { continuation.resume(returning: $0) } }
        var byPath: [[Int]: AgentPageDocument] = [:]
        for frame in frames.prefix(Self.frameLookupLimit) {
            guard case .value(let reply) = await pageScript(.framePath, in: tab, as: AgentFramePathReply.self, handle: handle, frame: frame.id), let path = reply.path, !path.isEmpty,
                  byPath[path] == nil else { continue }
            byPath[path] = AgentPageDocument(frame: frame.id, path: path, isRemote: reply.topOrigin != true)
        }
        return byPath
    }

    /// The document of the frame at `path`, or the main frame's for an empty path; nil when no listed frame's script answers for it.
    func document(at path: [Int], in tab: AgentTabInfo, handle: String) async -> AgentPageDocument? {
        guard !path.isEmpty else { return .main }
        return await framesByPath(in: tab, handle: handle)[path]
    }

    /// Where the document of the frame at `path` starts in the main frame's viewport, in CSS pixels of its layout viewport, with the main frame's visual viewport: the scripts of the frames above it each add what they can read, from the main frame's down, and with `scroll` a frame element outside its document's viewport scrolls into view. Nil when a frame on the way is gone or its script does not answer.
    func frameOrigin(of path: [Int], in tab: AgentTabInfo, handle: String, scroll: Bool = true) async -> (AgentPoint, AgentVisualViewport)? {
        var x = 0.0, y = 0.0, done = 0
        var main: AgentVisualViewport?
        var frames: [[Int]: AgentPageDocument]?
        while done < path.count {
            var frame: String?
            if done > 0 {
                if frames == nil { frames = await framesByPath(in: tab, handle: handle) }
                guard let document = frames?[Array(path[..<done])] else { return nil }
                frame = document.frame
            }
            guard case .value(let reply) = await pageScript(.frameOrigin(path: Array(path[done...]), scroll: scroll), in: tab, as: AgentFrameOriginReply.self, handle: handle, frame: frame),
                  reply.problem == nil, let consumed = reply.consumed, consumed > 0 else { return nil }
            if main == nil { main = reply.visual }
            x += reply.x ?? 0
            y += reply.y ?? 0
            done += consumed
        }
        guard let main else { return nil }
        return (AgentPoint(x: x, y: y), main)
    }
}
