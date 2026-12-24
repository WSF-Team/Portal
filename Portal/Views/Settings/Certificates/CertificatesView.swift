import SwiftUI
import NimbleViews

struct CertificatesView: View {
	@AppStorage("portal.selectedCert") private var _storedSelectedCert: Int = 0
	@StateObject private var _appleAccountManager = AppleAccountSigningManager.shared
	
	@State private var _isAddingPresenting = false
	@State private var _isSelectedInfoPresenting: CertificatePair?

	@FetchRequest(
		entity: CertificatePair.entity(),
		sortDescriptors: [NSSortDescriptor(keyPath: \CertificatePair.date, ascending: false)],
		animation: .snappy
	) private var _certificates: FetchedResults<CertificatePair>
	
	private var _bindingSelectedCert: Binding<Int>?
	private var _selectedCertBinding: Binding<Int> {
		_bindingSelectedCert ?? $_storedSelectedCert
	}
	
	init(selectedCert: Binding<Int>? = nil) {
		self._bindingSelectedCert = selectedCert
	}
	
	var body: some View {
		NBGrid {
			if _bindingSelectedCert == nil {
				NavigationLink {
					AppleAccountSigningView()
				} label: {
					_appleAccountCell
				}
				.buttonStyle(.plain)
				.guidanceTip(.appleAccount)
			}
			ForEach(Array(_certificates.enumerated()), id: \.element.uuid) { index, cert in
				_cellButton(for: cert, at: index)
			}
		}
		.navigationTitle(.localized("Certificates"))
		.guidanceTip(.certificates)
		.overlay {
			if _certificates.isEmpty {
				if #available(iOS 17, *) {
					ContentUnavailableView {
						Label(.localized("No Certificates"), systemImage: "questionmark.folder.fill")
					}
				}
			}
		}
		.toolbar {
			if _bindingSelectedCert == nil {
				NBToolbarButton(
					systemImage: "plus",
					style: .icon,
					placement: .topBarTrailing
				) {
					_isAddingPresenting = true
				}
			}
		}
		.sheet(item: $_isSelectedInfoPresenting) { cert in
			CertificatesInfoView(cert: cert)
		}
		.sheet(isPresented: $_isAddingPresenting) {
			CertificatesAddView()
				.presentationDetents([.large])
		}
	}
}

extension CertificatesView {
	private var _appleAccountCell: some View {
		let cornerRadius = {
			if #available(iOS 26.0, *) {
				28.0
			} else {
				10.5
			}
		}()

		return HStack(spacing: 12) {
			Image(systemName: "person.badge.key")
				.font(.title2)
				.foregroundStyle(.tint)
				.frame(width: 28)

			VStack(alignment: .leading, spacing: 2) {
				Text(.localized("Apple Account Signing"))
					.font(.headline)
				Text(_appleAccountManager.isSignedIn
					 ? (_appleAccountManager.appleAccount ?? .localized("Signed In"))
					 : .localized("Not Signed In"))
					.font(.footnote)
					.foregroundStyle(.secondary)
			}

			Spacer()

			Image(systemName: "chevron.right")
				.font(.footnote.weight(.semibold))
				.foregroundStyle(.tertiary)
		}
		.padding()
		.frame(maxWidth: .infinity, alignment: .leading)
		.background(
			RoundedRectangle(cornerRadius: cornerRadius)
				.fill(Color(uiColor: .quaternarySystemFill))
		)
	}

	@ViewBuilder
	private func _cellButton(for cert: CertificatePair, at index: Int) -> some View {
		let cornerRadius = {
			if #available(iOS 26.0, *) {
				28.0
			} else {
				10.5
			}
		}()
		
		Button {
			_selectedCertBinding.wrappedValue = index
			_isSelectedInfoPresenting = cert
		} label: {
			CertificatesCellView(
				cert: cert
			)
			.padding()
			.background(
				RoundedRectangle(cornerRadius: cornerRadius)
					.fill(Color(uiColor: .quaternarySystemFill))
			)
			.overlay(
				RoundedRectangle(cornerRadius: cornerRadius)
					.strokeBorder(
						_selectedCertBinding.wrappedValue == index ? Color.accentColor : Color.clear,
						lineWidth: 2
					)
			)
			.transaction {
				$0.animation = nil
			}
		}
		.buttonStyle(.plain)
	}
}
