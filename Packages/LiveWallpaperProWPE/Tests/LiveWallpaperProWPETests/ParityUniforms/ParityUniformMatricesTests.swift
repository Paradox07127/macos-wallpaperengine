@testable import LiveWallpaperProWPE
import simd
import XCTest

final class ParityUniformMatricesTests: XCTestCase {
    private func assertEqual(_ lhs: simd_float4x4, _ rhs: simd_float4x4, accuracy: Float = 1e-4,
                             file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertTrue(simd_almost_equal_elements(lhs, rhs, accuracy), "\(lhs) != \(rhs)", file: file, line: line)
    }

    func testTransposedPackingPutsRowsInRegisters() {
        let matrix = simd_float4x4(rows: [
            SIMD4(1, 2, 3, 4), SIMD4(5, 6, 7, 8), SIMD4(9, 10, 11, 12), SIMD4(13, 14, 15, 16),
        ])
        guard case let .matrix(packed) = WPECBufferValue.wpeTransposed(matrix) else {
            return XCTFail("not a matrix")
        }
        XCTAssertEqual(packed.columns[0], [1, 2, 3, 4])
        XCTAssertEqual(packed.columns[3], [13, 14, 15, 16])
    }

    func testNormalMatrixNormalizesColumnsNotInverseTranspose() {
        let angle = Float.pi / 6
        let rotation = simd_float4x4(simd_quatf(angle: angle, axis: SIMD3(0, 0, 1)))
        let model = rotation * simd_float4x4(diagonal: SIMD4(2, 3, 4, 1))
        let matrices = WPEParityUniformMatrices(model: model, view: matrix_identity_float4x4,
                                                projection: matrix_identity_float4x4)
        let normal = matrices.normalModel
        let expected = simd_float3x3(simd_quatf(angle: angle, axis: SIMD3(0, 0, 1)))
        XCTAssertTrue(simd_almost_equal_elements(normal, expected, 2e-3), "\(normal)")
        let mat3 = simd_float3x3(SIMD3(model.columns.0.x, model.columns.0.y, model.columns.0.z),
                                 SIMD3(model.columns.1.x, model.columns.1.y, model.columns.1.z),
                                 SIMD3(model.columns.2.x, model.columns.2.y, model.columns.2.z))
        let inverseTranspose = mat3.inverse.transpose
        XCTAssertEqual(simd_length(inverseTranspose.columns.0), 0.5, accuracy: 1e-5)
        XCTAssertFalse(simd_almost_equal_elements(normal, inverseTranspose, 0.1))
    }

    func testEffectPassPlainMatricesUseOrtho() {
        let effect = WPEParityUniformMatrices.effectPass
        var ortho = simd_float4x4(diagonal: SIMD4(1, 1, 0.0005, 1))
        ortho.columns.3.z = 0.5
        assertEqual(effect.viewProjection, ortho)
        assertEqual(effect.modelViewProjection, ortho)
        assertEqual(effect.model, matrix_identity_float4x4)
        XCTAssertEqual(effect.values.count, 7)
    }

    func testEffectOrthoMapsDepthToZeroOne() {
        let projection = WPEParityUniformMatrices.effectPass.projection
        XCTAssertEqual((projection * SIMD4<Float>(0, 0, -1000, 1)).z, 0, accuracy: 1e-6)
        XCTAssertEqual((projection * SIMD4<Float>(0, 0, 1000, 1)).z, 1, accuracy: 1e-6)
    }

    func testEffectIntermediateVersusLastPass() {
        let layerModel = simd_float4x4(rows: [
            SIMD4(1, 0, 0, 100), SIMD4(0, 1, 0, 50), SIMD4(0, 0, 1, 0), SIMD4(0, 0, 0, 1),
        ])
        let layerMVP = simd_float4x4(diagonal: SIMD4(1.0 / 960, 1.0 / 540, -0.001, 1)) * layerModel
        let scale = simd_float4x4(diagonal: SIMD4(200, 100, 1, 1))
        var pass = WPEParityUniformEffectPass(layerModel: layerModel, layerModelViewProjection: layerMVP,
                                              size: SIMD2(400, 200), isLastPass: false)
        assertEqual(pass.effectModel, layerModel * scale)
        assertEqual(pass.effectModelViewProjection, layerMVP * scale)
        assertEqual(pass.effectTextureProjection, layerMVP * scale)
        pass.isLastPass = true
        assertEqual(pass.effectModel, layerModel)
        assertEqual(pass.effectModelViewProjection, layerMVP)
        assertEqual(pass.effectTextureProjection, layerMVP * scale)
        XCTAssertEqual(Set(pass.values.keys), [
            "g_EffectModelMatrix", "g_EffectModelViewProjectionMatrix", "g_EffectModelViewProjectionMatrixInverse",
            "g_EffectTextureProjectionMatrix", "g_EffectTextureProjectionMatrixInverse", "g_LayerModelMatrix",
        ])
        assertEqual(pass.effectModelViewProjection.inverse * pass.effectModelViewProjection, matrix_identity_float4x4)
    }

    private func nearFadePlane(_ matrices: WPEParityUniformMatrices) -> SIMD4<Float>? {
        guard case let .vector(plane)? = matrices.values["g_ParticleNearFadePlane"], plane.count == 4 else {
            return nil
        }
        return SIMD4(plane[0], plane[1], plane[2], plane[3])
    }

    func testParticleNearFadePlaneLeavesOrthographicParticlesOpaque() throws {
        let plane = try XCTUnwrap(nearFadePlane(.effectPass))
        XCTAssertEqual(plane, SIMD4(0, 0, 1 / Float(1e-6), 0))
        let clip = WPEParityUniformMatrices.effectPass.projection * SIMD4<Float>(0, 0, 0, 1)
        XCTAssertGreaterThan(simd_dot(clip, plane), 1)
    }

    func testParticleNearFadePlaneRampsOverFiveCentimetresPastThePerspectiveNearPlane() throws {
        let near: Float = 0.1
        let projection = WPEParityCamera.perspective(fovY: 50, aspect: 16.0 / 9, near: near, far: 10000)
        let matrices = WPEParityUniformMatrices(model: matrix_identity_float4x4, view: matrix_identity_float4x4,
                                                projection: projection)
        let plane = try XCTUnwrap(nearFadePlane(matrices))
        func fade(atDistance distance: Float) -> Float {
            simd_dot(projection * SIMD4(0, 0, -distance, 1), plane)
        }
        XCTAssertEqual(fade(atDistance: near), 0, accuracy: 1e-3)
        XCTAssertEqual(fade(atDistance: near + 0.05), 1, accuracy: 1e-3)
        XCTAssertGreaterThan(fade(atDistance: 10), 1)
    }

    func testGroundMirrorNegatesWorldYThenClipY() {
        let main = WPEParityUniformMatrices(
            model: simd_float4x4(columns: (SIMD4(1, 0, 0, 0), SIMD4(0, 1, 0, 0), SIMD4(0, 0, 1, 0), SIMD4(1, 2, 3, 1))),
            view: WPEParityCamera.lookAt(eye: SIMD3(3.084, 2.299, 3.8), center: SIMD3(0, 0.5, 0), up: SIMD3(0, 1, 0)),
            projection: WPEParityCamera.perspective(fovY: 0.8, aspect: 16 / 9, near: 0.1, far: 100)
        )
        let mirrored = main.mirroredAcrossGround()
        let flip = simd_float4x4(diagonal: SIMD4(1, -1, 1, 1))
        assertEqual(mirrored.viewProjection, flip * main.viewProjection * flip)
        assertEqual(mirrored.model, main.model)
    }
}
