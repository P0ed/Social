// swift-tools-version: 6.2
import PackageDescription

let common: Target.Dependency = .product(name: "Common", package: "Common")

let package = Package(
	name: "Social",
	platforms: [.macOS("27.0"), .iOS("27.0")],
	products: [
		.library(name: "SocialServerCore", targets: ["SocialServerCore"]),
		.library(name: "SocialClientCore", targets: ["SocialClientCore"]),
		.executable(name: "social-server", targets: ["SocialServer"]),
	],
	dependencies: [
		.package(path: "Common"), .package(url: "https://github.com/apple/swift-nio.git", exact: "2.105.0"),
	],
	targets: [
		.target(
			name: "SocialServerCore",
			dependencies: [
				common, .product(name: "NIOCore", package: "swift-nio"),
				.product(name: "NIOPosix", package: "swift-nio"),
				.product(name: "NIOHTTP1", package: "swift-nio"),
			], path: "Server/Sources/SocialServerCore"),
		.executableTarget(
			name: "SocialServer", dependencies: ["SocialServerCore", common], path: "Server/Sources/SocialServer"),
		.target(name: "SocialClientCore", dependencies: [common], path: "Client/Core"),
		.testTarget(
			name: "SocialServerTests", dependencies: ["SocialServerCore", common, "SocialClientCore"],
			path: "Tests/SocialServerTests"),
		.testTarget(
			name: "SocialClientTests", dependencies: ["SocialClientCore", common], path: "Tests/SocialClientTests"),
	],
	swiftLanguageModes: [.v6]
)
