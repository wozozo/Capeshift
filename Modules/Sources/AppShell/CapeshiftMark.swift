import AppKit

extension NSImage {
    /// The caped ghost from the app icon, as a template that takes the surrounding color.
    @MainActor static let capeshiftMark: NSImage = {
        let svg = """
        <svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 18 18" width="18" height="18">
          <path fill="#000" fill-rule="evenodd" d="
            M6 7.25
            C6 4.05 8.48 1.5 11.65 1.5
            C14.82 1.5 17.25 4.05 17.25 7.25
            V14.65
            C17.25 16.75 15.29 17.1 14.14 15.66
            Q13.3 14.56 12.46 15.66
            C11.61 16.78 10.39 16.78 9.54 15.66
            Q8.7 14.56 7.86 15.66
            C6.59 17.25 4.42 16.43 4.86 14.3
            C5.44 11.8 6 10.18 6 7.25 Z
            M5.08 7.55
            C3.72 9.92 1.53 8.15 .25 10.98
            C2.14 10.36 1.78 13.68 4.04 13.8
            C4.55 11.7 5.04 9.95 5.08 7.55 Z
            M9 7.65 a1 1.35 0 1 0 2 0 a1 1.35 0 1 0 -2 0 Z
            M13 7.65 a1 1.35 0 1 0 2 0 a1 1.35 0 1 0 -2 0 Z
            M10.79 10.37
            Q10.73 9.96 11.14 10.02
            Q12 10.14 12.86 10.02
            Q13.27 9.96 13.21 10.37
            C13 12.27 11 12.27 10.79 10.37 Z"/>
        </svg>
        """
        let image = NSImage(data: Data(svg.utf8))!
        image.isTemplate = true
        image.accessibilityDescription = "Capeshift"
        return image
    }()
}
