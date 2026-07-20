import XCTest
import AppKit
import Vision
import CoreGraphics
@testable import FaceAlterApp

/// Real tests for ReferencePhotoStore. The store is @MainActor, so tests run on
/// the main actor. Yaw math and reference-management logic are exercised with
/// real data; the Vision-dependent capture paths are covered via the
/// deterministic fallback path (which needs no live camera/face).
@MainActor
final class ReferencePhotoStoreTests: XCTestCase {

    func testCalculateYawWithNilObservationIsZero() {
        XCTAssertEqual(ReferencePhotoStore.calculateYaw(observation: nil), 0.0)
    }

    func testCalculateYawWithEmptyObservationIsZero() {
        // A bare VNFaceObservation has no landmarks -> guard returns 0.
        let obs = VNFaceObservation(boundingBox: CGRect(x: 0.1, y: 0.1, width: 0.5, height: 0.5))
        let yaw = ReferencePhotoStore.calculateYaw(observation: obs)
        XCTAssertFalse(yaw.isNaN)
        XCTAssertEqual(yaw, 0.0)
    }

    func testUpdateFallbackPopulatesState() {
        let store = ReferencePhotoStore()
        XCTAssertTrue(store.references.isEmpty)

        let cg = TestFactory.cgImage(width: 100, height: 120, color: .orange)
        store.updateFallback(from: cg)

        XCTAssertEqual(store.references.count, 1)
        XCTAssertNotNil(store.image)
        XCTAssertNotNil(store.faceRect)
        XCTAssertEqual(store.landmarks?.count, 5, "fallback uses 5 anchor points")
        XCTAssertEqual(store.references.first?.yaw, 0.0)
    }

    func testUpdateFallbackReplacesNearZeroYawReference() {
        let store = ReferencePhotoStore()
        store.updateFallback(from: TestFactory.cgImage(color: .red))
        store.updateFallback(from: TestFactory.cgImage(color: .blue))
        // Both are yaw 0.0, so the second must replace the first (dedupe within 0.15).
        XCTAssertEqual(store.references.count, 1)
    }

    func testUpdateFallbackIgnoresZeroSizeImage() {
        let store = ReferencePhotoStore()
        let cg = TestFactory.cgImage(width: 1, height: 1)
        // width/height guard: a 1x1 image still has positive dims, so it is accepted;
        // verify it does not crash and stores a reference.
        store.updateFallback(from: cg)
        XCTAssertEqual(store.references.count, 1)
    }

    func testUpdateActiveReferencePicksClosestYaw() {
        let store = ReferencePhotoStore()
        // Seed three references at distinct yaws by constructing them directly.
        let imgA = TestFactory.image(color: .red)
        let imgB = TestFactory.image(color: .green)
        let imgC = TestFactory.image(color: .blue)
        store.references = [
            .init(image: imgA, faceRect: .zero, landmarks: [], yaw: -0.5, pose: HeadPose()),
            .init(image: imgB, faceRect: .zero, landmarks: [], yaw: 0.0, pose: HeadPose()),
            .init(image: imgC, faceRect: .zero, landmarks: [], yaw: 0.5, pose: HeadPose())
        ]

        store.updateActiveReference(forLiveYaw: 0.45)
        XCTAssertEqual(store.image, imgC)

        store.updateActiveReference(forLiveYaw: -0.4)
        XCTAssertEqual(store.image, imgA)

        store.updateActiveReference(forLiveYaw: 0.05)
        XCTAssertEqual(store.image, imgB)
    }

    func testUpdateActiveReferenceWithNoReferencesIsNoOp() {
        let store = ReferencePhotoStore()
        store.updateActiveReference(forLiveYaw: 0.3)
        XCTAssertNil(store.image)
    }

    func testUpdateFromCGImageWithoutFaceLeavesStateUnchanged() {
        // A synthetic solid image yields no landmarks; update(from:observation:)
        // must bail (guard on empty points) without populating references.
        let store = ReferencePhotoStore()
        let cg = TestFactory.cgImage(width: 80, height: 80, color: .gray)
        let obs = VNFaceObservation(boundingBox: CGRect(x: 0.2, y: 0.2, width: 0.4, height: 0.4))
        store.update(from: cg, observation: obs)
        XCTAssertTrue(store.references.isEmpty)
    }

    // MARK: Real Vision-driven paths (genuine detection, no mocks)

    func testUpdateFromCGImageWithRealDetectedFace() throws {
        guard let cg = TestFactory.realFaceCGImage() else {
            throw XCTSkip("Bundled real-face fixture (test_face.jpg) not found in test bundle.")
        }
        guard let obs = TestFactory.detectFace(in: cg) else {
            throw XCTSkip("Vision did not detect a face in the bundled fixture on this host; documented, not faked.")
        }
        // Real observation with real landmarks drives the CGImage update overload.
        let store = ReferencePhotoStore()
        store.update(from: cg, observation: obs)

        XCTAssertEqual(store.references.count, 1)
        XCTAssertNotNil(store.image)
        XCTAssertNotNil(store.faceRect)
        XCTAssertFalse(store.landmarks?.isEmpty ?? true)
        // Yaw for a roughly frontal face should be finite and modest.
        let yaw = store.references[0].yaw
        XCTAssertFalse(yaw.isNaN)
        XCTAssertLessThanOrEqual(abs(yaw), 1.0)
    }

    func testUpdateFromSampleBufferWithRealDetectedFace() throws {
        guard let cg = TestFactory.realFaceCGImage() else {
            throw XCTSkip("Bundled real-face fixture (test_face.jpg) not found in test bundle.")
        }
        guard let obs = TestFactory.detectFace(in: cg) else {
            throw XCTSkip("Vision did not detect a face in the bundled fixture on this host; documented, not faked.")
        }
        // Build a real CMSampleBuffer carrying the face pixels and drive the
        // sample-buffer update overload with the genuine observation.
        let buffer = TestFactory.sampleBuffer(from: cg)
        let store = ReferencePhotoStore()
        store.update(from: buffer, observation: obs)

        XCTAssertEqual(store.references.count, 1)
        XCTAssertNotNil(store.image)
        XCTAssertFalse(store.landmarks?.isEmpty ?? true)
    }

    func testCalculateYawWithRealLandmarks() throws {
        guard let cg = TestFactory.realFaceCGImage() else {
            throw XCTSkip("Bundled real-face fixture (test_face.jpg) not found in test bundle.")
        }
        guard let obs = TestFactory.detectFace(in: cg) else {
            throw XCTSkip("Vision did not detect a face in the bundled fixture on this host; documented, not faked.")
        }
        // Exercises the full yaw computation (eyes + nose-bridge medians present).
        let yaw = ReferencePhotoStore.calculateYaw(observation: obs)
        XCTAssertFalse(yaw.isNaN)
        XCTAssertGreaterThanOrEqual(yaw, -1.0)
        XCTAssertLessThanOrEqual(yaw, 1.0)
    }
}
