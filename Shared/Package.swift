// swift-tools-version: 6.2
import PackageDescription

let package = Package(
	name: "SocialShared",
	platforms: [.macOS("27.0"), .iOS("27.0")],
	products: [.library(name: "SocialShared", targets: ["SocialShared"])],
	targets: [.target(name: "SocialShared")],
	swiftLanguageModes: [.v6]
)
