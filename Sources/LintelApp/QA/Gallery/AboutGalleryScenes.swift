#if DEBUG
import LintelUI
import SwiftUI

/// DEBUG only: the About window, the REAL `AboutView` over an invented version and invented notices.
@MainActor enum AboutGallery {
    static var scene: GalleryScene {
        GalleryScene(
            id: "about.window", title: "About Lintel",
            states: [
                GalleryState(
                    id: "bundled",
                    summary:
                        "The icon, the version and one line, two links, the card with the notices and the copyright.",
                    presentation: .window(width: 600)
                ) {
                    AnyView(
                        AboutView(
                            info: AboutInfo(
                                version: "1.0", build: "42", copyright: "Copyright © 2026. MIT License.",
                                notices: String(
                                    repeating: "Sample Library 1.0\nPermission is hereby granted, free of charge.\n\n",
                                    count: 8))))
                }
            ])
    }
}
#endif
