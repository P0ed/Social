// swift-tools-version: 6.2
import PackageDescription

let package = Package(
	name: "Common",
	platforms: [.macOS("27.0"), .iOS("27.0")],
	products: [.library(name: "Common", targets: ["Common"])],
	targets: [.target(name: "Common")],
	swiftLanguageModes: [.v6]
)
