import Foundation

/// Debug-build launch arguments for screenshots. All are off in release.
enum ReaderDebug {
    /// `-NRShowChrome YES`: open with the chrome shown.
    static var showsChromeOnOpen: Bool { flag("NRShowChrome") }

    /// `-NRShowWhereWasI YES`: always show the "Where was I" card.
    static var forcesWhereWasI: Bool { flag("NRShowWhereWasI") }

    /// `-NRPage N`: open on page N (1-based) once. Returned 0-based.
    static var openingPageIndex: Int? {
        #if DEBUG
        let page = UserDefaults.standard.integer(forKey: "NRPage")
        return page > 0 ? page - 1 : nil
        #else
        return nil
        #endif
    }

    private static func flag(_ key: String) -> Bool {
        #if DEBUG
        return UserDefaults.standard.bool(forKey: key)
        #else
        return false
        #endif
    }
}
