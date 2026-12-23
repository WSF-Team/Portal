import SwiftUI
import PhotosUI

/// Shows preset profile pictures from GitHub and lets the user crop a photo
/// from the photo library.
struct ProfilePicturePickerView: View {
	@Environment(\.dismiss) private var dismiss
	@StateObject private var _store = ProfilePictureStore.shared
	@State private var _selectedPhoto: PhotosPickerItem?
	@State private var _imageToCrop: UIImage?
	@State private var _isCropping = false
	@State private var _isLoadingPhoto = false

	private let _columns = [GridItem(.adaptive(minimum: 84), spacing: 12)]

	var body: some View {
		NavigationStack {
			ScrollView {
				VStack(alignment: .leading, spacing: 18) {
					_currentPreview
					PhotosPicker(selection: $_selectedPhoto, matching: .images, photoLibrary: .shared()) {
						Label("Choose from Photos", systemImage: "photo.on.rectangle")
							.frame(maxWidth: .infinity)
					}
					.buttonStyle(.borderedProminent)
					.disabled(_isLoadingPhoto)

					VStack(alignment: .leading, spacing: 10) {
						HStack {
							Text("Presets")
								.font(.headline)
							Spacer()
							if _store.isLoadingPresets {
								ProgressView()
							}
						}
						if let error = _store.errorMessage {
							Text(error)
								.font(.footnote)
								.foregroundStyle(.red)
						}
						LazyVGrid(columns: _columns, spacing: 12) {
							ForEach(_store.presetFileNames, id: \.self) { fileName in
								Button {
									Task {
										await _store.selectPreset(fileName: fileName)
										dismiss()
									}
								} label: {
									_presetTile(fileName)
								}
								.buttonStyle(.plain)
							}
						}
					}
				}
				.padding()
			}
			.navigationTitle("Profile Picture")
			.navigationBarTitleDisplayMode(.inline)
			.toolbar {
				ToolbarItem(placement: .cancellationAction) {
					Button("Close") { dismiss() }
				}
			}
			.task { await _store.loadPresetsIfNeeded() }
			.onChange(of: _selectedPhoto) { newValue in
				guard let newValue else { return }
				Task {
					_isLoadingPhoto = true
					defer { _isLoadingPhoto = false }
					if
						let data = try? await newValue.loadTransferable(type: Data.self),
						let image = UIImage(data: data)
					{
						_imageToCrop = image
						_isCropping = true
					}
				}
			}
			.fullScreenCover(isPresented: $_isCropping) {
				if let image = _imageToCrop {
					ImageCropperView(
						image: image,
						onCropped: { cropped in
							_store.setCustomImage(cropped)
							_isCropping = false
							_imageToCrop = nil
							dismiss()
						},
						onCancel: {
							_isCropping = false
							_imageToCrop = nil
						}
					)
					.ignoresSafeArea()
				}
			}
		}
	}

	private var _currentPreview: some View {
		HStack(spacing: 14) {
			Group {
				if let image = _store.currentImage {
					Image(uiImage: image)
						.resizable()
						.scaledToFill()
				} else {
					Image(systemName: "person.crop.circle.fill")
						.resizable()
						.foregroundStyle(.secondary)
				}
			}
			.frame(width: 72, height: 72)
			.clipShape(Circle())
			.overlay(Circle().stroke(Color.accentColor.opacity(0.35), lineWidth: 2))

			VStack(alignment: .leading, spacing: 4) {
				Text("Your Profile Picture")
					.font(.headline)
				Text("Pick a preset or choose a photo. You can crop it before saving.")
					.font(.footnote)
					.foregroundStyle(.secondary)
			}
		}
	}

	@ViewBuilder
	private func _presetTile(_ fileName: String) -> some View {
		Group {
			if let image = _store.presetImages[fileName] {
				Image(uiImage: image)
					.resizable()
					.scaledToFill()
			} else {
				ZStack {
					Color(.tertiarySystemFill)
					ProgressView()
				}
			}
		}
		.frame(width: 84, height: 84)
		.clipShape(Circle())
		.overlay(Circle().stroke(Color(.separator).opacity(0.4), lineWidth: 1))
		.accessibilityLabel(fileName)
	}
}

// MARK: - Cropper

struct ImageCropperView: UIViewControllerRepresentable {
	let image: UIImage
	let onCropped: (UIImage) -> Void
	let onCancel: () -> Void

	func makeUIViewController(context: Context) -> UINavigationController {
		let controller = ImageCropperViewController(
			image: image,
			onCrop: onCropped,
			onCancel: onCancel
		)
		let navigation = UINavigationController(rootViewController: controller)
		navigation.navigationBar.prefersLargeTitles = false
		return navigation
	}

	func updateUIViewController(_ uiViewController: UINavigationController, context: Context) {}
}

final class ImageCropperViewController: UIViewController, UIScrollViewDelegate {
	private let _scrollView = UIScrollView()
	private let _imageView = UIImageView()
	private let _image: UIImage
	private let _onCrop: (UIImage) -> Void
	private let _onCancel: () -> Void
	private var _didConfigure = false

	init(image: UIImage, onCrop: @escaping (UIImage) -> Void, onCancel: @escaping () -> Void) {
		self._image = image.normalizedForCropping()
		self._onCrop = onCrop
		self._onCancel = onCancel
		super.init(nibName: nil, bundle: nil)
	}

	required init?(coder: NSCoder) {
		fatalError("init(coder:) has not been implemented")
	}

	override func viewDidLoad() {
		super.viewDidLoad()
		view.backgroundColor = .systemBackground
		overrideUserInterfaceStyle = .dark
		navigationItem.title = "Crop Picture"
		navigationItem.leftBarButtonItem = UIBarButtonItem(title: "Cancel", style: .plain, target: self, action: #selector(_cancelTapped))
		navigationItem.rightBarButtonItem = UIBarButtonItem(title: "Use", style: .done, target: self, action: #selector(_doneTapped))

		_scrollView.delegate = self
		_scrollView.showsHorizontalScrollIndicator = false
		_scrollView.showsVerticalScrollIndicator = false
		_scrollView.bouncesZoom = true
		_scrollView.decelerationRate = .fast
		_scrollView.backgroundColor = .black
		_scrollView.layer.cornerRadius = 20
		_scrollView.clipsToBounds = true
		_scrollView.contentInsetAdjustmentBehavior = .never
		_imageView.image = _image
		_imageView.contentMode = .scaleAspectFill
		_scrollView.addSubview(_imageView)
		view.addSubview(_scrollView)
	}

	override func viewDidLayoutSubviews() {
		super.viewDidLayoutSubviews()
		let bounds = view.bounds
		guard bounds.width > 0, bounds.height > 0 else { return }
		let side = max(1, min(bounds.width, bounds.height) - 48)
		let square = CGRect(
			x: (bounds.width - side) / 2,
			y: (bounds.height - side) / 2,
			width: side,
			height: side
		)
		_scrollView.frame = square

		guard !_didConfigure else { return }
		_didConfigure = true

		let imageSize = _image.size
		guard imageSize.width > 0, imageSize.height > 0 else { return }
		let fillScale = max(side / imageSize.width, side / imageSize.height)
		let fitted = CGSize(width: imageSize.width * fillScale, height: imageSize.height * fillScale)
		_imageView.frame = CGRect(origin: .zero, size: fitted)
		_scrollView.contentSize = fitted
		_scrollView.minimumZoomScale = 1
		_scrollView.maximumZoomScale = 6
		_scrollView.zoomScale = 1
		_scrollView.contentOffset = CGPoint(
			x: max((fitted.width - side) / 2, 0),
			y: max((fitted.height - side) / 2, 0)
		)
	}

	func viewForZooming(in scrollView: UIScrollView) -> UIView? {
		_imageView
	}

	@objc private func _cancelTapped() {
		_onCancel()
	}

	@objc private func _doneTapped() {
		let zoom = max(_scrollView.zoomScale, 0.0001)
		let visible = CGRect(
			x: _scrollView.contentOffset.x / zoom,
			y: _scrollView.contentOffset.y / zoom,
			width: _scrollView.bounds.width / zoom,
			height: _scrollView.bounds.height / zoom
		)
		guard
			let cgImage = _image.cgImage,
			_imageView.bounds.width > 0,
			_imageView.bounds.height > 0
		else {
			_onCrop(_image)
			return
		}
		let scaleX = CGFloat(cgImage.width) / _imageView.bounds.width
		let scaleY = CGFloat(cgImage.height) / _imageView.bounds.height
		let pixelRect = CGRect(
			x: visible.origin.x * scaleX,
			y: visible.origin.y * scaleY,
			width: visible.width * scaleX,
			height: visible.height * scaleY
		).integral
		let bounds = CGRect(x: 0, y: 0, width: cgImage.width, height: cgImage.height)
		let clamped = pixelRect.intersection(bounds)
		guard !clamped.isEmpty, let cropped = cgImage.cropping(to: clamped) else {
			_onCrop(_image)
			return
		}
		_onCrop(UIImage(cgImage: cropped, scale: _image.scale, orientation: .up))
	}
}

extension UIImage {
	func normalizedForCropping() -> UIImage {
		if imageOrientation == .up, scale == 1 {
			return self
		}
		let format = UIGraphicsImageRendererFormat.default()
		format.scale = 1
		format.opaque = false
		return UIGraphicsImageRenderer(size: size, format: format).image { _ in
			draw(in: CGRect(origin: .zero, size: size))
		}
	}
}
