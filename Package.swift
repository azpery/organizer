// swift-tools-version:6.2
import PackageDescription

let package = Package(
    name: "Organizer",
    platforms: [.macOS(.v14)],
    dependencies: [
        // Détection des locuteurs (CoreML, sur l'appareil) pour les enregistrements de réunion.
        // Seul le trait « Diarizer » est activé : ni synthèse vocale ni normalisation de texte.
        .package(url: "https://github.com/FluidInference/FluidAudio.git", from: "0.18.6", traits: ["Diarizer"]),
    ],
    targets: [
        .executableTarget(
            name: "Organizer",
            dependencies: [.product(name: "FluidAudio", package: "FluidAudio")],
            path: "Sources/Organizer",
            swiftSettings: [.swiftLanguageMode(.v5)],
            linkerSettings: [.linkedLibrary("sqlite3")]
        )
    ]
)
