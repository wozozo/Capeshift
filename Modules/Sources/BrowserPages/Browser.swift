/// The browsers that Raycast Companion can be told apart in.
enum Browser: String {
    case chrome = "Chrome"
    case safari = "Safari"

    /// Web pages can’t fake their origin. Returns nil for anything but the extension.
    init?(origin: String) {
        if origin == "chrome-extension://fgacdjnoljjfikkadhogeofgjoglooma" {
            self = .chrome
        } else if origin.hasPrefix("safari-web-extension://") {
            // Safari gives an extension another ID on each Mac, so other Safari extensions can’t be told apart. They
            // could only send a false page.
            self = .safari
        } else {
            return nil
        }
    }

    /// Other browsers based on Chromium use the same extension as Chrome, so they have no value of their own.
    init?(app: String) {
        switch app {
        case "com.google.Chrome": self = .chrome
        case "com.apple.Safari": self = .safari
        default: return nil
        }
    }
}
