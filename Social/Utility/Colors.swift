import SwiftUI

extension Color: @retroactive ExpressibleByIntegerLiteral {
	public init(integerLiteral value: UInt32) {
		self.init(
			.sRGB,
			red: Double((value >> 16) & 0xFF) / 255.0,
			green: Double((value >> 8) & 0xFF) / 255.0,
			blue: Double(value & 0xFF) / 255.0,
			opacity: 1.0
		)
	}
}

extension ShapeStyle where Self == Color {
	static var socialistRed: Color { 0xDA291C }
	static var socialistGray: Color { 0xB1B3B3 }
}
