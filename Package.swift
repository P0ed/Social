// swift-tools-version: 6.2
import PackageDescription

let shared: Target.Dependency = .product(name: "SocialShared", package: "Shared")

let package = Package(
	name: "Social",
	platforms: [.macOS("27.0"), .iOS("27.0")],
	products: [
		.library(name: "SocialServerCore", targets: ["SocialServerCore"]),
		.library(name: "SocialClientCore", targets: ["SocialClientCore"]),
		.executable(name: "social-server", targets: ["SocialServer"]),
	],
	dependencies: [
		.package(path: "Shared"), .package(url: "https://github.com/apple/swift-nio.git", exact: "2.105.0"),
	],
	targets: [
		.target(
			name: "SocialServerCore",
			dependencies: [
				shared, .product(name: "NIOCore", package: "swift-nio"),
				.product(name: "NIOPosix", package: "swift-nio"),
				.product(name: "NIOHTTP1", package: "swift-nio"),
			], path: "Server/Sources/SocialServerCore"),
		.executableTarget(
			name: "SocialServer", dependencies: ["SocialServerCore", shared], path: "Server/Sources/SocialServer"),
		.target(name: "SocialClientCore", dependencies: [shared], path: "Client/Core"),
		.testTarget(
			name: "SocialServerTests", dependencies: ["SocialServerCore", shared, "SocialClientCore"],
			path: "Tests/SocialServerTests"),
		.testTarget(
			name: "SocialClientTests", dependencies: ["SocialClientCore", shared], path: "Tests/SocialClientTests"),
	],
	swiftLanguageModes: [.v6]
)
