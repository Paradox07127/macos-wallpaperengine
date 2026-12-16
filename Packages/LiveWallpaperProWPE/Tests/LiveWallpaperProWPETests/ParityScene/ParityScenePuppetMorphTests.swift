import Foundation
@testable import LiveWallpaperProWPE
import Testing

/// 140206ae0.c:333-343: inside the skinned block, mesh0's float4 position (format 0x10000) adds MORPHING.
@Suite("Puppet MORPHING combo")
struct ParityScenePuppetMorphTests {
    private func puppet(format: UInt32, morphModifiers: Bool = false) -> WPEParityScenePuppet {
        WPEParityScenePuppet(vertices: [], indices: [], boneCount: 1, skinned: true,
                             vertexStream: WPEPuppetVertexStream(data: Data(), layout: WPEPuppetVertexLayout(format: format)),
                             morphModifiers: morphModifiers)
    }

    @Test("Mesh flag 0x2000 on a float4 position adds MORPHING_MODIFIERS")
    func morphModifierFlagAddsCombo() {
        #expect(puppet(format: 0x181000E, morphModifiers: true).skinningCombos["MORPHING_MODIFIERS"] == 1)
        #expect(puppet(format: 0x181000E).skinningCombos["MORPHING_MODIFIERS"] == nil)
        #expect(puppet(format: 0x180000F, morphModifiers: true).skinningCombos["MORPHING_MODIFIERS"] == nil)
    }

    @Test("Format 0x181000e morphs")
    func vec4PositionAddsMorphing() {
        #expect(puppet(format: 0x181000E).skinningCombos["MORPHING"] == 1)
    }

    @Test("A float3 position does not morph")
    func vec3PositionHasNoMorphing() {
        #expect(puppet(format: 0x180000F).skinningCombos["MORPHING"] == nil)
    }
}
