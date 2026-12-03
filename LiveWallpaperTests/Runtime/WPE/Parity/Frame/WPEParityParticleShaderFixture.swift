#if !LITE_BUILD && DEBUG
import Foundation
import LiveWallpaperProWPE

enum WPEParityParticleShaderFixture {
    static func source(at root: URL) throws -> WPEParityProgramAssets.Source {
        var files = [
            "shaders/genericparticle.vert": spriteVertex,
            "shaders/genericparticle.geom": quadGeometry,
            "shaders/genericparticle.frag": particleFragment,
            "shaders/genericropeparticle.vert": ropeVertex,
            "shaders/genericropeparticle.geom": quadGeometry,
            "shaders/genericropeparticle.frag": particleFragment,
            "shaders/genericimage4.vert": imageVertex,
            "shaders/genericimage4.frag": imageFragment,
            "shaders/passthrough.vert": imageVertex,
            "shaders/passthrough.frag": imageFragment,
        ].mapValues { Data(($0 + "\n").utf8) }
        files["scripts/jsclasses/baseclasses.js"] = try RepositoryRoot.data("Packages/LiveWallpaperProWPE/Tests/Fixtures/ParityScript/baseclasses.js")
        let assets = files
        return .lookup(root) { assets[$0] }
    }

    private static let spriteVertex = """
    attribute vec3 a_Position;
    attribute vec4 a_TexCoordVec4;
    attribute vec4 a_Color;
    varying vec4 v_Color;
    varying float v_Size;
    uniform mat4 g_ModelMatrix;
    void main() {
        gl_Position = mul(vec4(a_Position, 1.0), g_ModelMatrix);
        v_Size = a_TexCoordVec4.w;
        v_Color = a_Color;
    }
    """

    private static let ropeVertex = """
    attribute vec4 a_PositionVec4;
    attribute vec4 a_Color;
    varying vec4 v_Color;
    varying float v_Size;
    uniform mat4 g_ModelMatrix;
    void main() {
        gl_Position = mul(vec4(a_PositionVec4.xyz, 1.0), g_ModelMatrix);
        v_Size = a_PositionVec4.w;
        v_Color = a_Color;
    }
    """

    private static let quadGeometry = """
    in vec4 gl_Position;
    in vec4 v_Color;
    in float v_Size;
    out vec4 gl_Position;
    out vec4 v_Color;
    out vec2 v_ScreenUV;
    uniform mat4 g_ModelMatrix;
    uniform mat4 g_ViewProjectionMatrix;
    [maxvertexcount(4)]
    void main() {
        for (int index = 0; index < 4; ++index) {
            vec2 corner = vec2((index >= 2) ? 1.0 : -1.0, (index & 1) ? -1.0 : 1.0);
            vec4 offset = mul(vec4(corner * (0.5 * IN[0].v_Size), 0.0, 0.0), g_ModelMatrix);
            PS_INPUT pixel;
            pixel.gl_Position = mul(IN[0].gl_Position + offset, g_ViewProjectionMatrix);
            pixel.v_Color = IN[0].v_Color;
            pixel.v_ScreenUV = (pixel.gl_Position.xy / pixel.gl_Position.w) * vec2(0.5, -0.5) + 0.5;
            OUT.Append(pixel);
        }
    }
    """

    private static let particleFragment = """
    varying vec4 v_Color;
    varying vec2 v_ScreenUV;
    #if REFRACT
    uniform sampler2D g_Texture3; // {"default":"_rt_FullFrameBuffer"}
    #endif
    void main() {
        gl_FragColor = v_Color;
    #if REFRACT
        gl_FragColor.rgb *= texSample2D(g_Texture3, v_ScreenUV).rgb;
    #endif
    }
    """

    private static let imageVertex = """
    attribute vec3 a_Position;
    attribute vec2 a_TexCoord;
    varying vec2 v_TexCoord;
    uniform mat4 g_ModelViewProjectionMatrix;
    void main() {
        gl_Position = mul(vec4(a_Position, 1.0), g_ModelViewProjectionMatrix);
        v_TexCoord = a_TexCoord;
    }
    """

    private static let imageFragment = """
    varying vec2 v_TexCoord;
    uniform sampler2D g_Texture0;
    void main() {
        gl_FragColor = texSample2D(g_Texture0, v_TexCoord);
    }
    """
}
#endif
