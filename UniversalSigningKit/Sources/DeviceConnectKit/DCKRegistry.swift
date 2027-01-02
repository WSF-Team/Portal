import Foundation

public protocol DCKDeviceRegistry: Sendable {
    func all() -> [DCKDevice]
    func upsert(_ device: DCKDevice)
    func remove(id: String)
    func removeAll()
}

/// Persists non-sensitive device metadata in UserDefaults. Pairing secrets and
/// private identifiers are never written here.
public final class DCKUserDefaultsDeviceRegistry: DCKDeviceRegistry, @unchecked Sendable {
    private let defaults: UserDefaults
    private let key = "com.Portal.DeviceConnectKit.devices"
    private let lock = NSLock()

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    public func all() -> [DCKDevice] {
        lock.lock()
        defer { lock.unlock() }
        return load()
    }

    public func upsert(_ device: DCKDevice) {
        lock.lock()
        defer { lock.unlock() }
        var devices = load()
        if let index = devices.firstIndex(where: { $0.id == device.id }) {
            devices[index] = device
        } else {
            devices.append(device)
        }
        save(devices)
    }

    public func remove(id: String) {
        lock.lock()
        defer { lock.unlock() }
        save(load().filter { $0.id != id })
    }

    public func removeAll() {
        lock.lock()
        defer { lock.unlock() }
        defaults.removeObject(forKey: key)
    }

    private func load() -> [DCKDevice] {
        guard let data = defaults.data(forKey: key) else { return [] }
        return (try? JSONDecoder().decode([DCKDevice].self, from: data)) ?? []
    }

    private func save(_ devices: [DCKDevice]) {
        guard let data = try? JSONEncoder().encode(devices) else { return }
        defaults.set(data, forKey: key)
    }
}

/// In-memory registry for tests.
public final class DCKMockDeviceRegistry: DCKDeviceRegistry, @unchecked Sendable {
    private var devices: [DCKDevice]
    private let lock = NSLock()

    public init(devices: [DCKDevice] = []) {
        self.devices = devices
    }

    public func all() -> [DCKDevice] {
        lock.lock()
        defer { lock.unlock() }
        return devices
    }

    public func upsert(_ device: DCKDevice) {
        lock.lock()
        defer { lock.unlock() }
        if let index = devices.firstIndex(where: { $0.id == device.id }) {
            devices[index] = device
        } else {
            devices.append(device)
        }
    }

    public func remove(id: String) {
        lock.lock()
        defer { lock.unlock() }
        devices.removeAll { $0.id == id }
    }

    public func removeAll() {
        lock.lock()
        defer { lock.unlock() }
        devices.removeAll()
    }
}

/// Stores trusted device metadata and implements "Forget Device". Apple
/// developer pairing credentials live in the system pairing store, not here.
public final class DCKTrustedDeviceStore: @unchecked Sendable {
    private let registry: DCKDeviceRegistry

    public init(registry: DCKDeviceRegistry) {
        self.registry = registry
    }

    public func trustedDevices() -> [DCKDevice] {
        registry.all()
    }

    public func markPaired(_ device: DCKDevice) -> DCKDevice {
        var updated = device
        updated.pairingStatus = .paired
        updated.state = .paired
        updated.lastSeen = Date()
        registry.upsert(updated)
        return updated
    }

    public func markConnected(_ device: DCKDevice) -> DCKDevice {
        var updated = device
        updated.state = .connected
        updated.lastConnected = Date()
        updated.lastSeen = Date()
        registry.upsert(updated)
        return updated
    }

    /// Removes stored metadata only. To revoke Apple developer trust, the user
    /// must also remove the device in Xcode's Devices window or reset the
    /// pairing on the device.
    public func forget(deviceID: String) {
        registry.remove(id: deviceID)
    }

    public func forgetAll() {
        registry.removeAll()
    }
}
