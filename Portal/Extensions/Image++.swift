import SwiftUI

extension Image {
	func appIconStyle(
		size: CGFloat = 56,
		isCircle: Bool = false,
		background: Color = .clear
	) -> some View {
		var multiplier: CGFloat = 0.2337
		if #available(iOS 26.0, *) {
			multiplier = 0.2677
		}
		
		let radius = isCircle ? (size / 2) : (size * multiplier)
		
		return self.resizable()
			.scaledToFit()
			.frame(width: size, height: size)
			.background(
				RoundedRectangle(cornerRadius: radius, style: .continuous)
					.fill(background)
			)
			.clipShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
	}
}
