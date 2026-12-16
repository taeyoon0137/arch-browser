// The parts of Settings ▸ Automation ▸ Other Programs that reach outside Arch (`docs/agents.md`): Command-Line Tools, which links arch-cli and arch-mcp on the login shell's PATH and shows the configurations for Claude Code and Codex, and Agent Skills, which installs the arch-browser skill where Claude Code and Codex read skills.
// Each screen reads the login shell's PATH or environment when it shows, writes nothing before its confirmation card, and removes only Arch's own links and copies.
import Agent
import AgentControl
import AI
import AppKit
import Browsing
import Controls
import SwiftUI

// MARK: - Command-line tools

/// The Command-Line Tools screen of Settings ▸ Automation ▸ Other Programs apart from its view, for one bundle and one PATH: the links that Install Command-Line Tools… writes, the links into an Arch bundle that Remove removes, and the sentences that show them. `AgentLinkInstaller` makes every decision about folders and files.
struct AgentCommandLineTools {
    let bundle: AgentBundleLayout
    let installer: AgentLinkInstaller

    /// `searchPath` is the login shell's PATH, since the app's own PATH lacks the folders a shell profile adds.
    init(bundle: AgentBundleLayout, homeFolder: URL, searchPath: String) {
        self.bundle = bundle
        installer = AgentLinkInstaller(homeFolder: homeFolder, searchPath: searchPath)
    }

    /// Whether the bundle holds `arch-cli`. An app run from the build folder has no bundle, and so no tools to link or name.
    static func hasTools(_ bundle: AgentBundleLayout) -> Bool {
        FileManager.default.isExecutableFile(atPath: bundle.cliExecutableURL.path)
    }

    /// Whether macOS runs the bundle from a temporary folder (App Translocation), as it does for a downloaded app opened before it was moved. The folder changes at each launch, so a link, configuration, or skill that names it stops working; Settings then offers neither Install nor Update, nor the configurations.
    static func isTranslocated(_ bundle: AgentBundleLayout) -> Bool {
        bundle.bundleURL.pathComponents.contains("AppTranslocation")
    }

    static var translocatedSentence: String { localized("Move Arch to the Applications folder in Finder, then open it again. macOS is running this copy from a temporary location that changes at each launch.") }

    /// Both links in the folder that `AgentLinkInstaller` picks from PATH, `~/.local/bin` first.
    func plannedLinks() throws -> [AgentLinkInstaller.Link] {
        AgentLinkInstaller.links(in: try installer.installFolder(named: nil), for: bundle)
    }

    /// Writes the links; the installer checks both places again first.
    func install(_ links: [AgentLinkInstaller.Link]) throws {
        try installer.install(links)
    }

    /// The links into an Arch bundle's `Contents/Helpers` in PATH's folders inside the home folder, each folder once however PATH spells it, and each link with where it points: what Remove removes.
    func installedLinks() -> [AgentLinkInstaller.Link] {
        // Without a named folder, `removalFolders` does not throw.
        let folders = (try? installer.removalFolders(named: nil)) ?? []
        return folders.flatMap { folder in
            AgentLinkInstaller.names.compactMap { name -> AgentLinkInstaller.Link? in
                let location = folder.appendingPathComponent(name)
                guard let destination = try? FileManager.default.destinationOfSymbolicLink(atPath: location.path),
                      AgentLinkInstaller.isArchLink(destination: destination, in: folder) else { return nil }
                return AgentLinkInstaller.Link(location: location, destination: URL(fileURLWithPath: destination, relativeTo: folder).standardizedFileURL)
            }
        }
    }

    /// Removes the links that `installedLinks` lists and returns their locations.
    func removeLinks() throws -> [URL] {
        try installer.remove(from: installer.removalFolders(named: nil))
    }

    /// What the confirmation shows before anything is written: where the tools are, and each link with the file it will point to.
    static func confirmation(for links: [AgentLinkInstaller.Link], bundle: AgentBundleLayout) -> String {
        let folder = links.first?.location.deletingLastPathComponent().path ?? ""
        return ([localized("arch-cli and arch-mcp are in \(bundle.helpersURL.path). Arch links them into \(folder):")] + links.map(line)).joined(separator: "\n")
    }

    static func line(_ link: AgentLinkInstaller.Link) -> String {
        "\(link.location.path) \u{2192} \(link.destination.path)"
    }

    /// What Install says after writing the links: the folder, and each file that PATH reaches first by a link's name and that a terminal runs instead, with Remove and Install again for one that Remove removes.
    func installedSentence(for links: [AgentLinkInstaller.Link]) -> String {
        let folder = links.first?.location.deletingLastPathComponent().path ?? ""
        let shadows = links.compactMap(installer.shadow(of:)).map { shadow in
            shadow.isRemovable
                ? localized("\(shadow.file.path) comes first on your PATH and runs instead; Remove Links, then Install Command-Line Tools again, to replace it.")
                : localized("\(shadow.file.path) comes first on your PATH and runs instead.")
        }
        return ([localized("Linked arch-cli and arch-mcp into \(folder).")] + shadows).joined(separator: " ")
    }

    /// The installer's sentence. With no writable folder, Settings has no `--dir`, so the sentence names the bundle's `arch-cli links install --dir`; and Arch reads the login shell's PATH once per launch, so a folder added to PATH counts only after Arch is opened again.
    static func sentence(for failure: AgentLinkInstaller.Failure, bundle: AgentBundleLayout) -> String {
        guard failure == .noFolder else { return failure.message }
        let command = AgentMCPConfiguration.shellCommand([bundle.cliExecutableURL.path, "links", "install", "--dir"]) + " <folder>"
        return AgentLinkInstaller.Failure.noFolderMessage(orElse: localized("run \(command) in a terminal")) + localized(" Arch reads PATH from your login shell once per launch, so quit and reopen Arch after changing it.")
    }

    /// What the section says when it cannot read the login shell's PATH, and so cannot tell which links are there: the bundle's commands that link and unlink with a terminal's PATH.
    static func unreadPathSentence(bundle: AgentBundleLayout) -> String {
        let command = { (action: String) in AgentMCPConfiguration.shellCommand([bundle.cliExecutableURL.path, "links", action]) }
        let install = command("install"), remove = command("remove")
        return localized("Arch could not read PATH from your login shell. In a terminal, \(install) links the tools with that shell's PATH, and \(remove) removes Arch's links.")
    }
}

/// Automation ▸ Other Programs ▸ Command-Line Tools: where `arch-cli` and `arch-mcp` are; the links on the login shell's PATH, with Install Command-Line Tools…, which shows both paths and then links both tools into a folder on it, and Remove Links; and the MCP configurations for Claude Code and Codex with Copy. Arch never edits another tool's configuration.
struct AgentCommandLineToolsSection: View {
    var bundle = AgentBundleLayout(bundleURL: Bundle.main.bundleURL)
    /// nil until the login shell's PATH is read, and while it cannot be.
    @State private var tools: AgentCommandLineTools?
    @State private var isReadingPath = true
    @State private var installed: [AgentLinkInstaller.Link] = []
    @State private var pendingLinks: [AgentLinkInstaller.Link] = []
    @State private var isConfirmingInstall = false
    @State private var outcome: String?
    @State private var problem: String?

    /// The configurations shown; `arch-cli mcp-config` also prints the JSON other MCP clients read.
    private static let configurations: [AgentMCPConfigurationFormat] = [.claude, .codex]

    var body: some View {
        SettingsGroup(localized("Tool Location")) {
            if AgentCommandLineTools.hasTools(bundle) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("arch-cli and arch-mcp are in", bundle: .module)
                    AgentPathText(bundle.helpersURL.path)
                }
                .settingsAnchor("commandLineTools.location")
                .task { await readTools() }
                .windowCard(isPresented: $isConfirmingInstall, card: {
                    .confirm(title: localized("Install Command-Line Tools?"), message: AgentCommandLineTools.confirmation(for: pendingLinks, bundle: bundle),
                             action: localized("Install"), symbol: "terminal")
                }) { answer in
                    if answer?.isAction == true { install(pendingLinks) }
                }
            } else {
                Text("This copy of Arch does not run from an app bundle, so it has no arch-cli or arch-mcp to link or configure.", bundle: .module).foregroundStyle(.secondary)
                    .settingsAnchor("commandLineTools.location")
            }
        }
        if AgentCommandLineTools.hasTools(bundle) {
            SettingsGroup(localized("Links on PATH"), footer: localized("Install links both tools into a folder on your PATH inside your home folder, ~/.local/bin first, so that terminals and agents run them by name. Arch replaces and removes only links into Arch.")) {
                linksRows
            }
            // A translocated copy gives its path to no other tool, so the configurations stay hidden; the links' group says why.
            if !AgentCommandLineTools.isTranslocated(bundle) {
                SettingsGroup(localized("Connect an Agent Tool"), footer: localized("Arch never edits Claude Code\u{2019}s or Codex\u{2019}s settings: run the Claude Code command in a terminal, or add the table to Codex\u{2019}s config.toml. Either reaches Arch only while Allow Other Programs to Use Arch is on.")) {
                    ForEach(Self.configurations, id: \.self) { format in
                        configurationRow(format)
                    }
                }
            }
        }
    }

    @ViewBuilder private var linksRows: some View {
        VStack(alignment: .leading, spacing: 4) {
            if isReadingPath {
                Text("Reading PATH from your login shell\u{2026}", bundle: .module).foregroundStyle(.secondary)
            } else if tools == nil {
                Text("Arch could not check the links on your PATH.", bundle: .module).foregroundStyle(.secondary)
            } else if installed.isEmpty {
                Text("Not linked into a folder on your PATH.", bundle: .module).foregroundStyle(.secondary)
            } else {
                Text("Linked on your PATH:", bundle: .module)
                ForEach(installed, id: \.location.path) { AgentPathText(AgentCommandLineTools.line($0)) }
            }
            if let problem {
                Text(problem).font(.callout).foregroundStyle(ArchColor.error).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
            } else if let outcome {
                Text(outcome).font(.callout).foregroundStyle(.secondary).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
            }
        }
        .settingsAnchor("commandLineTools.links")
        if AgentCommandLineTools.isTranslocated(bundle) {
            Text(AgentCommandLineTools.translocatedSentence).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
        HStack {
            Spacer()
            Button(localized("Remove Links")) { remove() }
                .disabled(isReadingPath || installed.isEmpty)
                .settingsAnchor("commandLineTools.remove")
            if !AgentCommandLineTools.isTranslocated(bundle) {
                Button(localized("Install Command-Line Tools\u{2026}")) { Task { await prepareInstall() } }
                    .disabled(isReadingPath)
                    .settingsAnchor("commandLineTools.install")
            }
        }
    }

    private func configurationRow(_ format: AgentMCPConfigurationFormat) -> some View {
        let text = AgentMCPConfiguration.text(format, mcpPath: bundle.mcpExecutableURL.path)
        return VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(format.title)
                Spacer()
                Button(localized("Copy")) {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(text, forType: .string)
                }
                .accessibilityLabel(localized("Copy \(format.title) Configuration"))
            }
            AgentPathText(text)
        }
        .settingsAnchor(format == .claude ? "commandLineTools.connect" : "commandLineTools.codex")
    }

    /// Reads the login shell's PATH and the links already on it. A failed read leaves `tools` nil, and Install reads again.
    private func readTools() async {
        isReadingPath = true
        defer { isReadingPath = false }
        guard let home = AgentLinkInstaller.userHomeFolder else {
            problem = localized("Arch could not read your home folder.")
            return
        }
        guard let searchPath = await AILoginShell.path() else {
            problem = AgentCommandLineTools.unreadPathSentence(bundle: bundle)
            return
        }
        let tools = AgentCommandLineTools(bundle: bundle, homeFolder: home, searchPath: searchPath)
        self.tools = tools
        installed = tools.installedLinks()
    }

    /// Picks the folder and shows both paths for confirmation before anything is written.
    private func prepareInstall() async {
        outcome = nil
        problem = nil
        if tools == nil { await readTools() }
        guard let tools else { return }
        do {
            pendingLinks = try tools.plannedLinks()
            isConfirmingInstall = true
        } catch {
            problem = sentence(for: error)
        }
    }

    private func install(_ links: [AgentLinkInstaller.Link]) {
        guard let tools, !links.isEmpty else { return }
        do {
            try tools.install(links)
            outcome = tools.installedSentence(for: links)
            problem = nil
        } catch {
            problem = sentence(for: error)
        }
        installed = tools.installedLinks()
    }

    private func remove() {
        guard let tools else { return }
        outcome = nil
        problem = nil
        do {
            let removed = try tools.removeLinks()
            outcome = removed.isEmpty ? localized("No links to Arch's tools were found.") : localized("Removed \(AppLocale.list(removed.map(\.path))).")
        } catch {
            problem = sentence(for: error)
        }
        installed = tools.installedLinks()
    }

    private func sentence(for error: Error) -> String {
        (error as? AgentLinkInstaller.Failure).map { AgentCommandLineTools.sentence(for: $0, bundle: bundle) } ?? error.localizedDescription
    }
}

// MARK: - Skills

/// The Agent Skills screen of Settings ▸ Automation ▸ Other Programs apart from its view, for one bundle and the login shell's environment: where the entry skill goes for Claude Code and Codex, its state there, what each row offers, and the sentences the section shows. `AgentSkillInstaller` makes every decision about folders and files.
struct AgentSkillPlaces {
    /// The rows that offer Install: Claude Code's skill folder, and Codex's in `$HOME/.agents/skills` only, since Codex lists the skill twice when the folder under `CODEX_HOME` holds a copy too.
    static let targets: [AgentSkillInstaller.Target] = [.claude, .codex]

    /// The bundle's `arch-cli`, which the skill names.
    let cliPath: String
    let skill: AgentSkill
    let installer: AgentSkillInstaller
    /// Whether macOS runs the bundle from a temporary folder, whose `arch-cli` path a skill must not name.
    let isTranslocated: Bool

    /// `environment` is the login shell's, since the app's own lacks the `CLAUDE_CONFIG_DIR` and `CODEX_HOME` that a profile exports; `accountHomeFolder` stands in for an unset `HOME`.
    init(bundle: AgentBundleLayout, accountHomeFolder: URL, environment: [String: String]) {
        cliPath = bundle.cliExecutableURL.path
        skill = AgentHarness.entrySkill(cliPath: cliPath)
        installer = AgentSkillInstaller(accountHomeFolder: accountHomeFolder, environment: environment)
        isTranslocated = AgentCommandLineTools.isTranslocated(bundle)
    }

    /// A row of the section: a tool's folder and the state there, or why the folder cannot be named, with the buttons the row offers and its sentence.
    struct Row: Equatable {
        var target: AgentSkillInstaller.Target
        var place: Place
        var actions: [Action]
        var sentence: String

        var destination: AgentSkillInstaller.Destination? {
            guard case .found(let destination, _) = place else { return nil }
            return destination
        }
    }

    /// Claude Code's and Codex's rows, and the folder under `CODEX_HOME` while it holds a skill of that name, as `arch-cli skills install --target codex-home` writes it, since Codex reads that one too, unless it is Codex's row's folder itself. That row offers only Remove, and Codex's row offers no Install meanwhile, which would add a copy that Codex lists twice. A translocated bundle offers neither Install nor Update.
    func rows() -> [Row] {
        var rows = Self.targets.map(row(for:))
        let codexHome = row(for: .codexHome)
        guard case .found(let destination, let state) = codexHome.place, state != .absent,
              !rows.contains(where: { $0.destination?.folder.path == destination.folder.path }) else { return rows }
        if let index = rows.firstIndex(where: { $0.target == .codex }), case .found(_, .absent) = rows[index].place {
            rows[index].actions = []
            rows[index].sentence = Self.codexHomeCopySentence
        }
        rows.append(codexHome)
        return rows
    }

    static var codexHomeCopySentence: String { localized("Not installed here. Codex reads the skill under CODEX_HOME, and would list a second copy here twice.") }

    /// A tool's row with the buttons its state offers; Settings writes nothing under `CODEX_HOME`, and nothing that names a translocated bundle.
    private func row(for target: AgentSkillInstaller.Target) -> Row {
        let place = place(for: target)
        switch place {
        case .found(_, let state):
            var actions = Self.actions(for: state)
            if target == .codexHome || isTranslocated { actions.removeAll { $0 != .remove } }
            return Row(target: target, place: place, actions: actions, sentence: Self.sentence(for: state))
        case .unresolved(let problem):
            return Row(target: target, place: place, actions: [], sentence: problem)
        }
    }

    /// A tool's row: the skill's folder and the state there, or why the folder cannot be named, as when a variable is not an absolute path.
    enum Place: Equatable {
        case found(AgentSkillInstaller.Destination, AgentSkillInstaller.State)
        case unresolved(String)
    }

    /// A button that a tool's skill row offers for the skill's folder.
    enum Action: Hashable {
        case install, update, remove

        var buttonTitle: String {
            switch self {
            case .install: return localized("Install\u{2026}")
            case .update: return localized("Update\u{2026}")
            case .remove: return localized("Remove")
            }
        }
    }

    func place(for target: AgentSkillInstaller.Target) -> Place {
        do {
            let destination = try installer.destination(for: .target(target), skillName: skill.name)
            return .found(destination, installer.state(of: destination, skill: skill))
        } catch {
            return .unresolved(Self.sentence(for: error))
        }
    }

    /// What a row offers: Install where no copy is, Remove and Update for an outdated copy, Remove for a current one, and nothing for a folder that Arch leaves alone.
    static func actions(for state: AgentSkillInstaller.State) -> [Action] {
        switch state {
        case .absent: return [.install]
        case .current: return [.remove]
        case .outdated: return [.remove, .update]
        case .modified, .foreign: return []
        }
    }

    static func sentence(for state: AgentSkillInstaller.State) -> String {
        switch state {
        case .absent: return localized("Not installed.")
        case .current: return localized("Installed, with this Arch's text.")
        case .outdated: return localized("Installed, but older than this Arch or written by a copy of Arch elsewhere.")
        case .modified: return localized("Arch's copy with changes made after Arch wrote it, which Arch leaves alone.")
        case .foreign: return localized("A folder that Arch did not write, which Arch leaves alone.")
        }
    }

    /// What the confirmation shows before Install or Update writes: the file, and the `arch-cli` that the skill names.
    func confirmation(for action: Action, at destination: AgentSkillInstaller.Destination) -> String {
        switch action {
        case .update: return localized("Arch replaces its copy at \(destination.file.path) with this Arch's skill, which names \(cliPath).")
        case .install, .remove: return localized("Arch writes its skill to \(destination.file.path), a copy that names \(cliPath).")
        }
    }

    /// Writes the skill, or replaces Arch's earlier copy; the installer checks the folder again first.
    func install(at destination: AgentSkillInstaller.Destination) throws {
        try installer.install(skill, at: [destination])
    }

    /// Removes Arch's unchanged copy and returns whether there was one.
    func remove(at destination: AgentSkillInstaller.Destination) throws -> Bool {
        try installer.remove(at: destination)
    }

    static func installedSentence(at destination: AgentSkillInstaller.Destination, for target: AgentSkillInstaller.Target) -> String {
        localized("Wrote \(destination.file.path). New \(target.title) sessions read it.")
    }

    static func removedSentence(at destination: AgentSkillInstaller.Destination, removed: Bool) -> String {
        removed ? localized("Removed \(destination.folder.path).") : localized("No skill of Arch's is at \(destination.folder.path).")
    }

    /// The installer's sentence as Settings says it: Arch, not arch-cli, leaves the folder alone.
    static func sentence(for error: Error) -> String {
        guard let failure = error as? AgentSkillInstaller.Failure else { return error.localizedDescription }
        switch failure {
        case .insideAppBundle(let path): return localized("\(path) is inside an app bundle, whose signature covers its files, so Arch leaves it alone.")
        case .foreignFolder(let path): return localized("\(path) holds files that Arch did not write, so Arch leaves it alone.")
        case .modifiedSkill(let path): return localized("\(path) holds Arch's skill with changes made after Arch wrote it, so Arch leaves it alone.")
        case .notAbsolute, .notAFolder, .system: return failure.message
        }
    }

    /// What the section says when it cannot read the login shell's environment, and so cannot tell where the tools read skills: the bundle's commands that write and remove the skill with a terminal's environment.
    static func unreadEnvironmentSentence(bundle: AgentBundleLayout) -> String {
        let command = { (action: String) in AgentMCPConfiguration.shellCommand([bundle.cliExecutableURL.path, "skills", action, "--target", "claude", "--target", "codex"]) }
        let install = command("install"), remove = command("remove")
        return localized("Arch could not read your login shell's environment, which tells where Claude Code and Codex read skills. In a terminal, \(install) writes the skill, and \(remove) removes Arch's copies.")
    }
}

/// Automation ▸ Other Programs ▸ Agent Skills: for Claude Code and Codex, the entry skill's folder from the login shell's environment and the state there, with Install, which shows the file before writing it, Update for an outdated copy, and Remove, and the folder under `CODEX_HOME` with Remove while it holds a skill of that name. A folder Arch did not write, and Arch's copy changed since Arch wrote it, show that Arch leaves them alone, with no buttons; a translocated bundle offers only Remove.
struct AgentSkillsSection: View {
    var bundle = AgentBundleLayout(bundleURL: Bundle.main.bundleURL)
    /// nil until the login shell's environment is read, and while it cannot be.
    @State private var places: AgentSkillPlaces?
    @State private var isReading = true
    @State private var rows: [AgentSkillPlaces.Row] = []
    @State private var pendingWrite: PendingWrite?
    @State private var isConfirmingWrite = false
    @State private var outcome: String?
    @State private var problem: String?

    /// An Install or Update waiting for its confirmation.
    private struct PendingWrite {
        var action: AgentSkillPlaces.Action
        var target: AgentSkillInstaller.Target
        var destination: AgentSkillInstaller.Destination
    }

    var body: some View {
        SettingsGroup {
            if AgentCommandLineTools.hasTools(bundle) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(localized("The arch-browser skill names arch-cli at"))
                    AgentPathText(bundle.cliExecutableURL.path)
                }
                .settingsAnchor("agentSkills.cliPath")
                .task { await read() }
                .windowCard(item: Binding(get: { isConfirmingWrite ? pendingWrite : nil }, set: { if $0 == nil { isConfirmingWrite = false } }), card: { pending in
                    .confirm(title: pending.action == .update ? localized("Update the Skill for \(pending.target.title)?") : localized("Install the Skill for \(pending.target.title)?"),
                             message: places?.confirmation(for: pending.action, at: pending.destination),
                             action: pending.action == .update ? localized("Update") : localized("Install"))
                }) { pending, answer in
                    if answer?.isAction == true { write(pending) }
                }
                if AgentCommandLineTools.isTranslocated(bundle) {
                    Text(AgentCommandLineTools.translocatedSentence).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            } else {
                Text("This copy of Arch does not run from an app bundle, so it has no arch-cli for a skill to name.", bundle: .module).foregroundStyle(.secondary)
                    .settingsAnchor("agentSkills.cliPath")
            }
        }
        if AgentCommandLineTools.hasTools(bundle) {
            SettingsGroup(footer: localized("Install copies Arch's skill into the folder that Claude Code or Codex reads, so that their sessions in a terminal know how to use Arch; new sessions read it. Arch replaces and removes only its own copies that nobody changed. Codex also reads skills under CODEX_HOME, but lists a skill found in both folders twice, so Arch writes only to ~/.agents/skills, and not while a skill of that name is under CODEX_HOME.")) {
                if isReading {
                    Text("Reading your login shell's environment\u{2026}", bundle: .module).foregroundStyle(.secondary)
                }
                ForEach(rows, id: \.target) { row in
                    AgentSkillRow(row: row) { action, destination in perform(action, for: row.target, at: destination) }
                        .settingsAnchor("agentSkills.\(row.target.rawValue)")
                }
                if let problem {
                    Text(problem).font(.callout).foregroundStyle(ArchColor.error).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                } else if let outcome {
                    Text(outcome).font(.callout).foregroundStyle(.secondary).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    /// Reads the login shell's environment and each tool's folder. A failed read leaves the rows out and says how to install from a terminal; the next showing of the section reads again.
    private func read() async {
        isReading = true
        problem = nil
        defer { isReading = false }
        guard let home = AgentLinkInstaller.userHomeFolder else {
            problem = localized("Arch could not read your home folder.")
            return
        }
        guard let environment = await AILoginShell.environment() else {
            problem = AgentSkillPlaces.unreadEnvironmentSentence(bundle: bundle)
            return
        }
        places = AgentSkillPlaces(bundle: bundle, accountHomeFolder: home, environment: environment)
        refresh()
    }

    private func refresh() {
        guard let places else { return }
        rows = places.rows()
    }

    /// Install and Update show the file first; Remove removes Arch's unchanged copy at the path the row shows.
    private func perform(_ action: AgentSkillPlaces.Action, for target: AgentSkillInstaller.Target, at destination: AgentSkillInstaller.Destination) {
        outcome = nil
        problem = nil
        switch action {
        case .install, .update:
            pendingWrite = PendingWrite(action: action, target: target, destination: destination)
            isConfirmingWrite = true
        case .remove:
            guard let places else { return }
            do {
                outcome = AgentSkillPlaces.removedSentence(at: destination, removed: try places.remove(at: destination))
            } catch {
                problem = AgentSkillPlaces.sentence(for: error)
            }
            refresh()
        }
    }

    private func write(_ pending: PendingWrite) {
        guard let places else { return }
        do {
            try places.install(at: pending.destination)
            outcome = AgentSkillPlaces.installedSentence(at: pending.destination, for: pending.target)
        } catch {
            problem = AgentSkillPlaces.sentence(for: error)
        }
        refresh()
    }
}

/// One tool’s row in Agent Skills: the skill's folder, the row's sentence, and the buttons it offers.
struct AgentSkillRow: View {
    let row: AgentSkillPlaces.Row
    let perform: (AgentSkillPlaces.Action, AgentSkillInstaller.Destination) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(row.target.title)
                Spacer()
                if let destination = row.destination {
                    ForEach(row.actions, id: \.self) { action in
                        Button(action.buttonTitle) { perform(action, destination) }
                            .accessibilityLabel("\(action.buttonTitle) \(row.target.title)")
                    }
                }
            }
            if let destination = row.destination {
                AgentPathText(destination.folder.path)
            }
            Text(row.sentence).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }
}

/// A path or command in Settings ▸ Automation ▸ Other Programs: small monospaced text that can be selected and copied.
struct AgentPathText: View {
    let text: String

    init(_ text: String) {
        self.text = text
    }

    var body: some View {
        Text(text).font(.caption.monospaced()).foregroundStyle(.secondary).textSelection(.enabled)
    }
}
