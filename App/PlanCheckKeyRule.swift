import Foundation

/// What a key pressed with ⌘ alone does while the Plan check window or its sheet is key. An
/// accessory app may have no Edit menu, so the window sends the edit keys itself. A key pressed in
/// another window passes through, and ⌘W does not close the window while a sheet is up.
enum PlanCheckKeyRule {
    /// Where the key was pressed.
    enum Place: Equatable { case window, sheet, elsewhere }

    enum Action: Equatable {
        /// Left to the rest of the app.
        case pass
        /// Taken, and nothing done.
        case swallow
        case quit, close, copy, paste, cut, selectAll
    }

    static func action(key: String?, commandOnly: Bool, place: Place, sheetAttached: Bool) -> Action {
        guard place != .elsewhere, commandOnly, let key = key?.lowercased() else { return .pass }
        switch key {
        case "q": return .quit
        case "w": return place == .window && !sheetAttached ? .close : .swallow
        case "c": return .copy
        case "v": return .paste
        case "x": return .cut
        case "a": return .selectAll
        default: return .pass
        }
    }
}
