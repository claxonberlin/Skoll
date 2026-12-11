import AppKit

// Skoll stays in English, whatever the Mac's language order: websites get English as the preferred
// language (Accept-Language, navigator.language) and system-provided menus and dialogs follow.
// Set before anything reads the language list, so it applies from this launch on.
UserDefaults.standard.set(["en-GB", "en"], forKey: "AppleLanguages")

let app = NSApplication.shared
let appDelegate = AppDelegate()
app.delegate = appDelegate
app.setActivationPolicy(.regular)
app.run()
