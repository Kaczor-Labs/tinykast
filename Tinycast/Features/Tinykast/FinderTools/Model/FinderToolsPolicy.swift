import Foundation

/// Finder cut and paste; the tap side never waits, the main side resolves after a focus check.
struct FinderToolsPolicy: Sendable {
    enum Action: Sendable, Equatable { case cut, paste }

    struct Modifiers: OptionSet, Sendable, Hashable {
        let rawValue: UInt8
        static let command = Self(rawValue: 1)
        static let shift = Self(rawValue: 2)
        static let option = Self(rawValue: 4)
        static let control = Self(rawValue: 8)
    }

    /// One swallowed key or command; `keyCode` nil means there is no original key to send back.
    struct Request: Sendable, Equatable {
        let action: Action
        let pid: Int32
        let epoch: Int
        let keyCode: UInt16?
        let modifiers: Modifiers
    }

    enum Verdict: Sendable, Equatable { case pass, swallow }

    enum Outcome: Sendable, Equatable {
        /// Finder's own ⌘C; the clipboard version it makes is remembered as the pending cut.
        case copy
        /// Finder's Move Item Here, ⌥⌘V.
        case move
        /// The original key, sent back to Finder unchanged.
        case replay
        /// The original key, sent to the app that took the front from Finder.
        case forward
        case drop
    }

    static let escapeKeyCode: UInt16 = 53
    /// ANSI positions, used when the layout reports no character for a key.
    static let ansiKeyCodes: [Character: UInt16] = ["x": 7, "c": 8, "v": 9]

    /// Finder's pid while Finder is frontmost, refreshed on app activation.
    var finderPID: Int32?
    /// The ⌘-layer character of each key code in the current input source.
    var characters: [UInt16: String] = [:]
    private(set) var epoch = 0
    private var cutChangeCount: Int?
    private var cutsInFlight = 0
    private var swallowed: Set<UInt16> = []
    private var requests: [Request] = []

    var hasPendingCut: Bool { cutChangeCount != nil || cutsInFlight > 0 }
    var hasRequests: Bool { !requests.isEmpty }

    /// This key's press was taken, so no other handler may act on it.
    func holds(_ code: UInt16) -> Bool { swallowed.contains(code) }

    mutating func keyDown(_ code: UInt16, _ modifiers: Modifiers, isRepeat: Bool, isSynthetic: Bool) -> Verdict {
        guard !isSynthetic else { return .pass }
        if swallowed.contains(code) { return .swallow }
        let character = character(for: code)
        if code == Self.escapeKeyCode || (character == "c" && modifiers == .command) {
            forget()
            return .pass
        }
        guard !isRepeat, let pid = finderPID, let action = Self.action(character, modifiers),
              action != .paste || hasPendingCut
        else { return .pass }
        swallowed.insert(code)
        enqueue(action, pid: pid, keyCode: code, modifiers: modifiers)
        return .swallow
    }

    mutating func keyUp(_ code: UInt16) -> Verdict {
        swallowed.remove(code) != nil ? .swallow : .pass
    }

    mutating func takeRequests() -> [Request] {
        defer { requests = [] }
        return requests
    }

    /// Drops the pending cut and any cut still waiting for its focus check.
    mutating func forget() {
        epoch += 1
        cutChangeCount = nil
    }

    /// The tap went away and its swallowed keys' key-ups with it.
    mutating func reset() {
        forget()
        swallowed = []
    }

    /// `focus` nil: Finder is no longer frontmost, so the key goes to the app now in front.
    mutating func resolve(
        _ request: Request, focus: FinderToolsFocus?, changeCount: Int, hasFiles: Bool
    ) -> Outcome {
        if request.action == .cut { cutsInFlight = max(0, cutsInFlight - 1) }
        guard let focus else { return request.keyCode == nil ? .drop : .forward }
        switch focus {
        case .text:
            return request.keyCode == nil ? .drop : .replay
        case .blocked:
            forget()
            return request.keyCode == nil ? .drop : .replay
        case .fileList, .emptyFileList:
            switch request.action {
            case .cut:
                guard focus == .fileList else { return request.keyCode == nil ? .drop : .replay }
                // Finder's ⌘C bumps the clipboard once; any other change is someone else's copy.
                if request.epoch == epoch { cutChangeCount = changeCount + 1 }
                return .copy
            case .paste:
                let isCut = request.epoch == epoch && cutChangeCount == changeCount && hasFiles
                forget()
                return isCut ? .move : (request.keyCode == nil ? .drop : .replay)
            }
        }
    }

    /// Once Finder's ⌘C had time to land: how many files the cut holds, or nil after dropping it.
    mutating func confirmCut(epoch requestEpoch: Int, changeCount: Int, fileCount: Int) -> Int? {
        guard requestEpoch == epoch, let expected = cutChangeCount else { return nil }
        guard changeCount == expected, fileCount > 0 else {
            forget()
            return nil
        }
        return fileCount
    }

    /// The key code that types `character` in the current layout, for the keys this policy sends.
    func keyCode(for character: Character) -> UInt16 {
        let wanted = String(character)
        return characters.filter { $0.value.lowercased() == wanted }.keys.min()
            ?? Self.ansiKeyCodes[character] ?? 0
    }

    private func character(for code: UInt16) -> Character? {
        if let mapped = characters[code] { return mapped.lowercased().first }
        return Self.ansiKeyCodes.first { $0.value == code }?.key
    }

    private static func action(_ character: Character?, _ modifiers: Modifiers) -> Action? {
        switch (character, modifiers) {
        case ("x", .command): .cut
        case ("v", .command): .paste
        default: nil
        }
    }

    private mutating func enqueue(_ action: Action, pid: Int32, keyCode: UInt16?, modifiers: Modifiers) {
        if action == .cut { cutsInFlight += 1 }
        requests.append(Request(action: action, pid: pid, epoch: epoch, keyCode: keyCode, modifiers: modifiers))
    }
}
