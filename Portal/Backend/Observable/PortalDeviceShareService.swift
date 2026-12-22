import Foundation
import Combine
import MultipeerConnectivity
import UIKit

final class PortalDeviceShareService: NSObject, ObservableObject {
	static let shared = PortalDeviceShareService()
	
	@Published private(set) var discoveredPeers: [MCPeerID] = []
	@Published private(set) var status = "Not connected"
	@Published private(set) var receivedBackupURL: URL?
	@Published private(set) var receivedBackupPassword: String?
	@Published private(set) var errorMessage: String?
	@Published private(set) var invitationPeer: MCPeerID?
	
	private let _serviceType = "portalbackup"
	private var _peerID: MCPeerID?
	private var _session: MCSession?
	private var _advertiser: MCNearbyServiceAdvertiser?
	private var _browser: MCNearbyServiceBrowser?
	private var _incomingPassword: String?
	private var _pendingResourceURL: URL?
	private var _invitationHandler: ((Bool, MCSession?) -> Void)?
	
	private override init() { super.init() }
	
	func startReceiving() {
		_prepareSessionIfNeeded()
		guard let peerID = _peerID else { return }
		_advertiser?.stopAdvertisingPeer()
		_advertiser = MCNearbyServiceAdvertiser(peer: peerID, discoveryInfo: nil, serviceType: _serviceType)
		_advertiser?.delegate = self
		_advertiser?.startAdvertisingPeer()
		status = "Available for a nearby backup"
	}
	
	func startBrowsing() {
		_prepareSessionIfNeeded()
		guard let peerID = _peerID else { return }
		_browser?.stopBrowsingForPeers()
		discoveredPeers = []
		_browser = MCNearbyServiceBrowser(peer: peerID, serviceType: _serviceType)
		_browser?.delegate = self
		_browser?.startBrowsingForPeers()
		status = "Looking for nearby devices…"
	}
	
	func stop() {
		_invitationHandler?(false, nil)
		_invitationHandler = nil
		invitationPeer = nil
		_advertiser?.stopAdvertisingPeer()
		_browser?.stopBrowsingForPeers()
		_session?.disconnect()
		_advertiser = nil
		_browser = nil
		_session = nil
		discoveredPeers = []
		status = "Not connected"
	}
	
	func acceptInvitation() {
		guard let invitationHandler = _invitationHandler else { return }
		_invitationHandler = nil
		invitationPeer = nil
		invitationHandler(true, _session)
	}
	
	func declineInvitation() {
		guard let invitationHandler = _invitationHandler else { return }
		_invitationHandler = nil
		invitationPeer = nil
		invitationHandler(false, nil)
	}
	
	func sendBackup(at url: URL, password: String, to peer: MCPeerID) {
		guard let session = _session else { return }
		do {
			let envelope = try JSONSerialization.data(withJSONObject: ["type": "portal-backup-password", "password": password])
			try session.send(envelope, toPeers: [peer], with: .reliable)
			session.sendResource(at: url, withName: "Portal-Backup.zip", toPeer: peer) { [weak self] error in
				DispatchQueue.main.async {
					self?.status = error == nil ? "Backup sent" : "Transfer failed"
					self?.errorMessage = error?.localizedDescription
					try? FileManager.default.removeItem(at: url)
				}
			}
			status = "Sending encrypted backup…"
		} catch {
			try? FileManager.default.removeItem(at: url)
			errorMessage = error.localizedDescription
			status = "Transfer failed"
		}
	}
	
	func clearReceivedBackup() {
		if let receivedBackupURL { try? FileManager.default.removeItem(at: receivedBackupURL) }
		receivedBackupURL = nil
		receivedBackupPassword = nil
	}
	
	private func _completeReceivedBackupIfReady() {
		guard let url = _pendingResourceURL, let password = _incomingPassword else { return }
		receivedBackupURL = url
		receivedBackupPassword = password
		_pendingResourceURL = nil
		_incomingPassword = nil
		status = "Backup received — ready to restore"
	}
	
	private func _prepareSessionIfNeeded() {
		guard _session == nil else { return }
		let suffix = String(UUID().uuidString.prefix(4))
		let peerID = MCPeerID(displayName: "Portal-\(UIDevice.current.name)-\(suffix)")
		_peerID = peerID
		let session = MCSession(peer: peerID, securityIdentity: nil, encryptionPreference: .required)
		session.delegate = self
		_session = session
	}
}

extension PortalDeviceShareService: MCSessionDelegate {
	func session(_ session: MCSession, peer peerID: MCPeerID, didChange state: MCSessionState) {
		DispatchQueue.main.async {
			switch state {
			case .connected: self.status = "Connected to \(peerID.displayName)"
			case .connecting: self.status = "Connecting to \(peerID.displayName)…"
			case .notConnected: self.status = "Not connected"
		@unknown default: self.status = "Connection state changed"
			}
		}
	}
	
	func session(_ session: MCSession, didReceive data: Data, fromPeer peerID: MCPeerID) {
		guard let message = try? JSONSerialization.jsonObject(with: data) as? [String: String],
		      message["type"] == "portal-backup-password",
		      let password = message["password"]
		else { return }
		DispatchQueue.main.async {
			self._incomingPassword = password
			self._completeReceivedBackupIfReady()
		}
	}
	
	func session(_ session: MCSession, didReceive stream: InputStream, withName streamName: String, fromPeer peerID: MCPeerID) {}
	func session(_ session: MCSession, didStartReceivingResourceWithName resourceName: String, fromPeer peerID: MCPeerID, with progress: Progress) {
		DispatchQueue.main.async { self.status = "Receiving backup…" }
	}
	
	func session(_ session: MCSession, didFinishReceivingResourceWithName resourceName: String, fromPeer peerID: MCPeerID, at localURL: URL?, withError error: Error?) {
		DispatchQueue.main.async {
			if let error {
				self.errorMessage = error.localizedDescription
				self.status = "Transfer failed"
				return
			}
			guard let localURL else {
				self.errorMessage = "The backup transfer was incomplete."
				self.status = "Transfer failed"
				return
			}
			do {
				let destination = FileManager.default.temporaryDirectory.appendingPathComponent("Portal-Received-\(UUID().uuidString).zip")
				try FileManager.default.copyItem(at: localURL, to: destination)
				self._pendingResourceURL = destination
				self._completeReceivedBackupIfReady()
			} catch {
				self.errorMessage = error.localizedDescription
				self.status = "Transfer failed"
			}
		}
	}
	
	func session(_ session: MCSession, didReceiveCertificate certificate: [Any]?, fromPeer peerID: MCPeerID, certificateHandler: @escaping (Bool) -> Void) {
		certificateHandler(true)
	}
}

extension PortalDeviceShareService: MCNearbyServiceAdvertiserDelegate {
	func advertiser(_ advertiser: MCNearbyServiceAdvertiser, didReceiveInvitationFromPeer peerID: MCPeerID, withContext context: Data?, invitationHandler: @escaping (Bool, MCSession?) -> Void) {
		DispatchQueue.main.async {
			self.invitationPeer = peerID
			self._invitationHandler = invitationHandler
			self.status = "Connection request from \(peerID.displayName)"
		}
	}
	
	func advertiser(_ advertiser: MCNearbyServiceAdvertiser, didNotStartAdvertisingPeer error: Error) {
		DispatchQueue.main.async { self.errorMessage = error.localizedDescription; self.status = "Could not start device sharing" }
	}
}

extension PortalDeviceShareService: MCNearbyServiceBrowserDelegate {
	func browser(_ browser: MCNearbyServiceBrowser, foundPeer peerID: MCPeerID, withDiscoveryInfo info: [String: String]?) {
		DispatchQueue.main.async {
			if !self.discoveredPeers.contains(peerID) { self.discoveredPeers.append(peerID) }
		}
	}
	
	func browser(_ browser: MCNearbyServiceBrowser, lostPeer peerID: MCPeerID) {
		DispatchQueue.main.async { self.discoveredPeers.removeAll { $0 == peerID } }
	}
	
	func browser(_ browser: MCNearbyServiceBrowser, didNotStartBrowsingForPeers error: Error) {
		DispatchQueue.main.async { self.errorMessage = error.localizedDescription; self.status = "Could not find devices" }
	}
	
	func invite(_ peer: MCPeerID) {
		guard let browser = _browser, let session = _session else { return }
		browser.invitePeer(peer, to: session, withContext: nil, timeout: 60)
		status = "Connecting to \(peer.displayName)…"
	}
}
