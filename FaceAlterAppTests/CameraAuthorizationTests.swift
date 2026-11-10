import XCTest
import AVFoundation
@testable import FaceAlterApp

/// A thread-safe box for observing side effects on the serial session queue
/// from the main thread in these camera authorization tests.
private final class Atomic<T> {
    private var value: T
    private let queue = DispatchQueue(label: "com.facealterapp.camera.authorization.atomic")
    init(_ value: T) { self.value = value }
    var value: T {
        get { queue.sync { self.value } }
        set { queue.sync { self.value = newValue } }
    }
}

/// Drives every camera authorization transition through CameraModel's injectable
/// seams (`authorizationStatusProvider`, `accessRequester`, `videoDeviceProvider`)
/// so no real TCC prompt or capture device is ever touched.
final class CameraAuthorizationTests: XCTestCase {

    /// Internal seam: inject all three providers so tests can drive every
    /// authorization transition without a real device or the real TCC.
    private func makeModel(
        videoDeviceProvider: @escaping () -> AVCaptureDevice?,
        authorizationStatusProvider: @escaping () -> AVAuthorizationStatus,
        accessRequester: @escaping (@escaping (Bool) -> Void) -> Void
    ) -> CameraModel {
        CameraModel(
            videoDeviceProvider: videoDeviceProvider,
            authorizationStatusProvider: authorizationStatusProvider,
            accessRequester: accessRequester
        )
    }

    /// 1. authorized at entry → prepareAndStart invokes the device provider (starts).
    func testAuthorizedAtEntryInvokesDeviceProvider() async {
        let deviceProviderCalled = Atomic<Bool>(false)
        let model = makeModel(
            videoDeviceProvider: { deviceProviderCalled.value = true; return AVCaptureDevice.default(for: .video)! },
            authorizationStatusProvider: { .authorized },
            accessRequester: { _ in }
        )
        model.prepareAndStart()
        // The device provider is invoked on the serial session queue inside
        // start() -> configureSession(). Give that queue a moment to run.
        try? await Task.sleep(nanoseconds: 250_000_000)
        XCTAssertTrue(deviceProviderCalled.value, "authorized path must invoke the device provider")
    }

    /// 2. notDetermined → request granted → starts; state becomes .authorized.
    func testNotDeterminedRequestGrantedStartsAndStateAuthorized() async {
        let granted = Atomic<Bool?>(nil)
        let deviceProviderCalled = Atomic<Bool>(false)
        let model = makeModel(
            videoDeviceProvider: { deviceProviderCalled.value = true; return AVCaptureDevice.default(for: .video)! },
            authorizationStatusProvider: { .notDetermined },
            accessRequester: { completion in
                granted.value = true
                completion(true)
            }
        )
        model.prepareAndStart()
        try? await Task.sleep(nanoseconds: 500_000_000)
        XCTAssertEqual(model.authorizationState, .authorized, "granted transition must publish .authorized")
        XCTAssertTrue(granted.value == true, "requester must have been called on grant")
        XCTAssertTrue(deviceProviderCalled.value, "granted path must start the session")
        XCTAssertFalse(model.session.inputs.isEmpty, "session must have inputs after starting")
    }

    /// 3. notDetermined → request refused → state .denied; device provider NEVER invoked; session has no inputs.
    func testNotDeterminedRequestRefusedStateDeniedNoDevice() async {
        let refused = Atomic<Bool?>(nil)
        let deviceProviderCalled = Atomic<Bool>(false)
        let model = makeModel(
            videoDeviceProvider: { deviceProviderCalled.value = true; return AVCaptureDevice.default(for: .video)! },
            authorizationStatusProvider: { .notDetermined },
            accessRequester: { completion in
                refused.value = true
                completion(false)
            }
        )
        model.prepareAndStart()
        try? await Task.sleep(nanoseconds: 500_000_000)
        XCTAssertEqual(model.authorizationState, .denied, "refusal must publish .denied")
        XCTAssertTrue(refused.value == true, "requester must have been called on refusal")
        XCTAssertFalse(deviceProviderCalled.value, "device provider must never be invoked on refusal")
        XCTAssertTrue(model.session.inputs.isEmpty, "session must have no inputs after refusal")
    }

    /// 4. denied at entry → requester never called; state .denied; no start.
    func testDeniedAtEntryStateDeniedNoRequesterNoStart() async {
        let requesterCalled = Atomic<Bool>(false)
        let deviceProviderCalled = Atomic<Bool>(false)
        let model = makeModel(
            videoDeviceProvider: { deviceProviderCalled.value = true; return AVCaptureDevice.default(for: .video)! },
            authorizationStatusProvider: { .denied },
            accessRequester: { requesterCalled.value = true }
        )
        model.prepareAndStart()
        try? await Task.sleep(nanoseconds: 250_000_000)
        XCTAssertEqual(model.authorizationState, .denied, "denied entry must publish .denied")
        XCTAssertFalse(requesterCalled.value, "requester must never be called for denied state")
        XCTAssertFalse(deviceProviderCalled.value, "device provider must never be invoked in denied state")
        XCTAssertTrue(model.session.inputs.isEmpty, "session must have no inputs in denied state")
    }

    /// 5. restricted at entry → same as denied.
    func testRestrictedAtEntryStateRestrictedNoRequesterNoStart() async {
        let requesterCalled = Atomic<Bool>(false)
        let deviceProviderCalled = Atomic<Bool>(false)
        let model = makeModel(
            videoDeviceProvider: { deviceProviderCalled.value = true; return AVCaptureDevice.default(for: .video)! },
            authorizationStatusProvider: { .restricted },
            accessRequester: { requesterCalled.value = true }
        )
        model.prepareAndStart()
        try? await Task.sleep(nanoseconds: 250_000_000)
        XCTAssertEqual(model.authorizationState, .restricted, "restricted entry must publish .restricted")
        XCTAssertFalse(requesterCalled.value, "requester must never be called for restricted state")
        XCTAssertFalse(deviceProviderCalled.value, "device provider must never be invoked in restricted state")
        XCTAssertTrue(model.session.inputs.isEmpty, "session must have no inputs in restricted state")
    }
}
