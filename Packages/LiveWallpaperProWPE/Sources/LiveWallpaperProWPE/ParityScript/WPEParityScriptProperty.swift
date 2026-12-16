/// One scriptable descriptor: the state field a script write lands in and the hook WPE's onChanged runs.
/// Every write overwrites the field (setNative copies); only flag 4 converts units.
public struct WPEParityScriptProperty: Hashable, Sendable {
    /// Descriptor type codes.
    public enum ValueType: Int, Sendable {
        case int = 0, vec2, vec3, vec4, float, string, flagBool, object, byteBool

        public var componentCount: Int {
            switch self {
            case .vec2: 2
            case .vec3: 3
            case .vec4: 4
            case .string, .object: 0
            default: 1
            }
        }

        /// The type a material constant of `components` floats registers with (140154480.c:484-513).
        public init?(constantComponents components: Int) {
            switch components {
            case 1: self = .float
            case 2: self = .vec2
            case 3: self = .vec3
            case 4: self = .vec4
            default: return nil
            }
        }
    }

    public struct Flags: OptionSet, Hashable, Sendable {
        public let rawValue: Int

        public init(rawValue: Int) {
            self.rawValue = rawValue
        }

        /// The native wrapper registers this member without a setter, and JSON does not parse it.
        public static let notFromJSON = Flags(rawValue: 2)
        /// Float and vec3 object conversions use the native angle branch.
        public static let angle = Flags(rawValue: 4)
    }

    /// The object class that registers the descriptor.
    public enum Owner: Hashable, Sendable {
        /// Every object (1401e0530).
        case object
        case image
        case effect
        case material
        /// A particle system's instance override object (14024d940).
        case particleInstance
        case camera
        case light
        case text
        case sound
        /// The IVideoTexture of an image layer (140214050).
        case video
        case scene
        /// One puppet `animationlayers[i]` entry (IAnimationLayer, 1401730d0.c:21-51).
        case animationLayer
        case path
        case cameraPath(item: Int)
    }

    public enum Target: Hashable, Sendable {
        case object(WPEParitySceneState.Property)
        case effectVisible
        case constant
        case field
    }

    public let name: String
    public let owner: Owner
    public let type: ValueType
    public let flags: Flags
    public let target: Target
    public let invalidation: WPEParitySceneState.Invalidation

    public init(name: String, owner: Owner, type: ValueType, flags: Flags = [], target: Target = .field,
                invalidation: WPEParitySceneState.Invalidation = .none) {
        self.name = name
        self.owner = owner
        self.type = type
        self.flags = flags
        self.target = target
        self.invalidation = invalidation
    }

    /// The accepted-write hook is separate from changed-value render invalidation (1401a49f0/1f7090).
    var isSoundVolumeWrite: Bool {
        owner == .sound && name == "volume" && type == .float && target == .field
            && !flags.contains(.notFromJSON)
    }

    var isSceneBloom: Bool {
        owner == .scene && name == "bloom" && type == .flagBool && target == .field
    }

    var isSceneCameraFade: Bool {
        owner == .scene && name == "camerafade" && type == .flagBool && target == .field
    }

    var isSceneBloomFloat: Bool {
        guard owner == .scene, type == .float, target == .field else { return false }
        switch name {
        case "bloomstrength", "bloomthreshold", "bloomhdrstrength", "bloomhdrthreshold", "bloomhdrfeather", "bloomhdrscatter": return true
        default: return false
        }
    }

    var isSceneBloomIterations: Bool {
        owner == .scene && name == "bloomhdriterations" && type == .int && target == .field
    }

    var isSceneBloomTint: Bool {
        owner == .scene && name == "bloomtint" && type == .vec3 && target == .field
    }

    var isSceneBloomField: Bool {
        isSceneBloom || isSceneBloomFloat || isSceneBloomIterations || isSceneBloomTint
    }

    var isSceneCameraParallax: Bool {
        guard owner == .scene, target == .field else { return false }
        switch (name, type) {
        case ("cameraparallax", .flagBool), ("cameraparallaxamount", .float),
             ("cameraparallaxdelay", .float), ("cameraparallaxmouseinfluence", .float): return true
        default: return false
        }
    }

    var isSceneCameraShake: Bool {
        guard owner == .scene, target == .field else { return false }
        switch (name, type) {
        case ("camerashake", .flagBool), ("camerashakespeed", .float),
             ("camerashakeamplitude", .float), ("camerashakeroughness", .float): return true
        default: return false
        }
    }

    var isSceneForce: Bool {
        guard owner == .scene, target == .field else { return false }
        switch (name, type) {
        case ("gravitydirection", .vec3), ("gravitystrength", .float), ("windenabled", .flagBool),
             ("winddirection", .vec3), ("windstrength", .float): return true
        default: return false
        }
    }

    var isSceneProjection: Bool {
        guard owner == .scene, type == .float, target == .field else { return false }
        switch name {
        case "fov", "nearz", "farz", "perspectiveoverridefov", "zoom": return true
        default: return false
        }
    }

    /// 14019b4e0/19c620/19c850 accept only a JSON Bool or an object's immediate Bool `value`.
    /// Nil preserves storage; each descriptor supplies its own constructor bit and hook contract.
    public static func sceneBoolValue(fromJSON value: WPESceneJSONValue?) -> Bool? {
        switch value {
        case let .bool(flag)?: flag
        case let .object(entries)?:
            if case let .bool(flag)? = entries["value"] {
                flag
            } else {
                nil
            }
        default: nil
        }
    }

    /// 1401a4b00 admits numeric JSON tags directly or at an object's immediate `value`.
    /// Invalid seeds preserve storage; Bool, numeric strings and nested envelopes are not numbers here.
    public static func sceneFloatValue(fromJSON value: WPESceneJSONValue?) -> Float? {
        switch value {
        case let .number(number)?: Float(number)
        case let .object(entries)?:
            if case let .number(number)? = entries["value"] {
                Float(number)
            } else {
                nil
            }
        default: nil
        }
    }

    /// 1401a4930 admits numeric JSON directly or at the immediate `value` and truncates a Double with CVTTSD2SI.
    public static func bloomIterationsValue(fromJSON value: WPESceneJSONValue?) -> Int32? {
        guard case let .number(number)? = sceneSeed(value) else { return nil }
        return WPEParityNumericConversion.cvttsd2si(number)
    }

    /// 1401a4230 broadcasts a number or reads up to three ASCII-space runs from a string; invalid shapes preserve storage.
    public static func bloomTintValue(fromJSON value: WPESceneJSONValue?) -> SIMD3<Float>? {
        switch sceneSeed(value) {
        case let .number(number)?: SIMD3(repeating: Float(number))
        case let .string(text)?: WPEParityNumericConversion.asciiSpaceVector3(text)
        default: nil
        }
    }

    private static func sceneSeed(_ value: WPESceneJSONValue?) -> WPESceneJSONValue? {
        if case let .object(entries)? = value {
            entries["value"]
        } else {
            value
        }
    }

    /// π/180 as WPE multiplies it (DAT_140492628).
    public static let degreesToRadians: Float = 0.017_453_292
    public static let radiansToDegrees: Float = 57.295_78

    /// Base class members (1401e0530.c:69-739).
    public static let base: [WPEParityScriptProperty] = [
        WPEParityScriptProperty(name: "origin", owner: .object, type: .vec3, target: .object(.origin),
                                invalidation: .transform),
        WPEParityScriptProperty(name: "scale", owner: .object, type: .vec3, target: .object(.scale),
                                invalidation: .transform),
        WPEParityScriptProperty(name: "angles", owner: .object, type: .vec3, flags: .angle, target: .object(.angles),
                                invalidation: .transform),
        WPEParityScriptProperty(name: "parallaxDepth", owner: .object, type: .vec2),
        WPEParityScriptProperty(name: "sortorder", owner: .object, type: .int),
        WPEParityScriptProperty(name: "name", owner: .object, type: .string),
        WPEParityScriptProperty(name: "solid", owner: .object, type: .flagBool),
        WPEParityScriptProperty(name: "disablepropagation", owner: .object, type: .flagBool),
        WPEParityScriptProperty(name: "pathfollow", owner: .object, type: .flagBool),
        WPEParityScriptProperty(name: "pathprogress", owner: .object, type: .float),
        WPEParityScriptProperty(name: "pathalign", owner: .object, type: .flagBool),
    ]

    /// Layer visible: +0x120 bit0, no hook.
    public static let visible = WPEParityScriptProperty(name: "visible", owner: .object, type: .flagBool,
                                                        target: .object(.visible), invalidation: .visibility)

    /// Image members (1401ee520.c:69-247); none has a hook.
    public static let image: [WPEParityScriptProperty] = [
        WPEParityScriptProperty(name: "alpha", owner: .image, type: .float, target: .object(.alpha)),
        WPEParityScriptProperty(name: "color", owner: .image, type: .vec3, target: .object(.color)),
        WPEParityScriptProperty(name: "brightness", owner: .image, type: .float, target: .object(.brightness)),
        WPEParityScriptProperty(name: "size", owner: .image, type: .vec2),
        WPEParityScriptProperty(name: "perspective", owner: .image, type: .flagBool),
        WPEParityScriptProperty(name: "castshadow", owner: .image, type: .flagBool),
        WPEParityScriptProperty(name: "rootmotion", owner: .image, type: .flagBool),
        WPEParityScriptProperty(name: "rootMotionDeltaTranslation", owner: .image, type: .vec3, flags: .notFromJSON),
        WPEParityScriptProperty(name: "rootMotionDeltaYaw", owner: .image, type: .float, flags: .notFromJSON),
        WPEParityScriptProperty(name: "copybackground", owner: .image, type: .flagBool),
        WPEParityScriptProperty(name: "nointerpolation", owner: .image, type: .flagBool),
        WPEParityScriptProperty(name: "clampuvs", owner: .image, type: .flagBool),
        WPEParityScriptProperty(name: "ledsource", owner: .image, type: .flagBool),
        WPEParityScriptProperty(name: "colorBlendMode", owner: .image, type: .int),
        WPEParityScriptProperty(name: "pathdeform", owner: .image, type: .flagBool),
        WPEParityScriptProperty(name: "pathdeformmode", owner: .image, type: .int),
        WPEParityScriptProperty(name: "pathdeformorientation", owner: .image, type: .int),
        WPEParityScriptProperty(name: "pathdeformprogress", owner: .image, type: .float),
        WPEParityScriptProperty(name: "pathdeformalignstart", owner: .image, type: .flagBool),
        WPEParityScriptProperty(name: "pathdeformalignend", owner: .image, type: .flagBool),
        WPEParityScriptProperty(name: "pathdeformwidth", owner: .image, type: .float),
        WPEParityScriptProperty(name: "pathdeformlength", owner: .image, type: .float),
        WPEParityScriptProperty(name: "pathdeformfeather", owner: .image, type: .float),
    ]

    public static let path: [WPEParityScriptProperty] = [
        WPEParityScriptProperty(name: "pathquality", owner: .path, type: .int),
        WPEParityScriptProperty(name: "path", owner: .path, type: .string),
    ]

    /// Effect visible: the hook recounts visible effects and rebuilds the passes (1401e6300.c:17-30).
    public static let effectVisible = WPEParityScriptProperty(name: "visible", owner: .effect, type: .flagBool,
                                                              target: .effectVisible, invalidation: .effectPasses)

    public static func cameraPath(item: Int) -> [WPEParityScriptProperty] {
        [
            WPEParityScriptProperty(name: "visible", owner: .cameraPath(item: item), type: .flagBool),
            WPEParityScriptProperty(name: "name", owner: .cameraPath(item: item), type: .string),
            WPEParityScriptProperty(name: "rate", owner: .cameraPath(item: item), type: .float),
        ]
    }

    /// Particle instance fields (14024d940): all but `rate` set instance+0x1b0.
    public static let particleInstance: [WPEParityScriptProperty] = {
        var fields = ["alpha", "size", "count", "speed", "lifetime", "brightness"].map {
            WPEParityScriptProperty(name: $0, owner: .particleInstance, type: .float, invalidation: .particleInstance)
        }
        fields.append(WPEParityScriptProperty(name: "rate", owner: .particleInstance, type: .float))
        fields.append(WPEParityScriptProperty(name: "colorn", owner: .particleInstance, type: .vec3,
                                              invalidation: .particleInstance))
        for index in 0 ..< 8 {
            fields.append(WPEParityScriptProperty(name: "controlpoint\(index)", owner: .particleInstance,
                                                  type: .vec3, invalidation: .particleInstance))
            fields.append(WPEParityScriptProperty(name: "controlpointangle\(index)", owner: .particleInstance,
                                                  type: .vec3, invalidation: .particleInstance))
        }
        return fields
    }()

    /// Camera fov +0x2d8 and zoom +0x2dc, read by the next frame's V/P (1401f3460.c:72-123).
    public static let camera: [WPEParityScriptProperty] = [
        WPEParityScriptProperty(name: "fov", owner: .camera, type: .float),
        WPEParityScriptProperty(name: "zoom", owner: .camera, type: .float),
        WPEParityScriptProperty(name: "queuemode", owner: .camera, type: .string),
    ]

    /// 1401f3460's byte enum table and 1401f38c0: exact names; any unmatched UTF-8 string chooses entry zero.
    public var stringValues: [String]? {
        owner == .camera && name == "queuemode" ? ["random", "sequential"] : nil
    }

    public func canonicalString(_ value: String, fromJSON: Bool = false) -> String {
        guard let stringValues else { return value }
        // Runtime 1401f38c0 uses strlen; fromJSON 1401f3a20 compares the explicit std::string length.
        let bytes = value.utf8.prefix { fromJSON || $0 != 0 }
        return stringValues.first { bytes.elementsEqual($0.utf8) } ?? stringValues[0]
    }

    /// Basic shader-light fields (14025da80.c). Native fields have no setter hook; the lighting generation is the
    /// parity renderer's consumption boundary. Type/shadow/cookie changes need a real resource reclassification.
    public static let light: [WPEParityScriptProperty] = [
        WPEParityScriptProperty(name: "color", owner: .light, type: .vec3, target: .object(.color),
                                invalidation: .lighting),
        WPEParityScriptProperty(name: "controlpoint", owner: .light, type: .vec3, invalidation: .lighting),
        WPEParityScriptProperty(name: "usecookie", owner: .light, type: .flagBool, invalidation: .lighting),
    ] + ["intensity", "radius", "exponent", "innercone", "outercone"].map {
        WPEParityScriptProperty(name: $0, owner: .light, type: .float, invalidation: .lighting)
    }

    /// Text fields whose hook re-lays the text out; the alpha/colour group has no hook.
    public static let text: [WPEParityScriptProperty] = [
        WPEParityScriptProperty(name: "alpha", owner: .text, type: .float, target: .object(.alpha)),
        WPEParityScriptProperty(name: "color", owner: .text, type: .vec3, target: .object(.color)),
        WPEParityScriptProperty(name: "brightness", owner: .text, type: .float, target: .object(.brightness)),
        WPEParityScriptProperty(name: "backgroundbrightness", owner: .text, type: .float),
        WPEParityScriptProperty(name: "text", owner: .text, type: .string, invalidation: .textLayout),
        WPEParityScriptProperty(name: "font", owner: .text, type: .string, invalidation: .textLayout),
        WPEParityScriptProperty(name: "pointsize", owner: .text, type: .float, invalidation: .textLayout),
        WPEParityScriptProperty(name: "horizontalalign", owner: .text, type: .string, invalidation: .textLayout),
        WPEParityScriptProperty(name: "verticalalign", owner: .text, type: .string, invalidation: .textLayout),
        WPEParityScriptProperty(name: "padding", owner: .text, type: .vec2, invalidation: .textLayout),
        WPEParityScriptProperty(name: "spacing", owner: .text, type: .vec2, invalidation: .textLayout),
        WPEParityScriptProperty(name: "maxwidth", owner: .text, type: .float, invalidation: .textLayout),
        WPEParityScriptProperty(name: "maxrows", owner: .text, type: .int, invalidation: .textLayout),
        WPEParityScriptProperty(name: "blockalign", owner: .text, type: .flagBool, invalidation: .textLayout),
        WPEParityScriptProperty(name: "limitwidth", owner: .text, type: .flagBool, invalidation: .textLayout),
        WPEParityScriptProperty(name: "limitrows", owner: .text, type: .flagBool, invalidation: .textLayout),
        WPEParityScriptProperty(name: "limituseellipsis", owner: .text, type: .flagBool, invalidation: .textLayout),
        WPEParityScriptProperty(name: "pathdeformalign", owner: .text, type: .flagBool, invalidation: .textLayout),
        // Inherited renderable size (1401ee520.c:69; text falls through at 0x14025c00d).
        WPEParityScriptProperty(name: "size", owner: .text, type: .vec2),
    ]

    /// Sound: volume's hook sets each stream's gain to volume² × master (1401f7090.c:71).
    public static let sound: [WPEParityScriptProperty] = [
        WPEParityScriptProperty(name: "volume", owner: .sound, type: .float, invalidation: .soundGain),
        WPEParityScriptProperty(name: "mintime", owner: .sound, type: .float),
        WPEParityScriptProperty(name: "maxtime", owner: .sound, type: .float),
        WPEParityScriptProperty(name: "attenuation", owner: .sound, type: .float),
        WPEParityScriptProperty(name: "mindistance", owner: .sound, type: .float),
    ]

    /// IVideoTexture rate and loop call the player at once.
    public static let video: [WPEParityScriptProperty] = [
        WPEParityScriptProperty(name: "rate", owner: .video, type: .float, invalidation: .mediaPlayer),
        WPEParityScriptProperty(name: "loop", owner: .video, type: .byteBool, invalidation: .mediaPlayer),
        WPEParityScriptProperty(name: "duration", owner: .video, type: .float, flags: .notFromJSON),
    ]

    /// IAnimationLayer writable fields (14026c980.c:44-256); the puppet reads them at its next object update.
    public static let animationLayer: [WPEParityScriptProperty] = [
        WPEParityScriptProperty(name: "visible", owner: .animationLayer, type: .flagBool),
        WPEParityScriptProperty(name: "additive", owner: .animationLayer, type: .flagBool),
        WPEParityScriptProperty(name: "blendin", owner: .animationLayer, type: .flagBool),
        WPEParityScriptProperty(name: "blendout", owner: .animationLayer, type: .flagBool),
        WPEParityScriptProperty(name: "name", owner: .animationLayer, type: .string),
        WPEParityScriptProperty(name: "rate", owner: .animationLayer, type: .float),
        WPEParityScriptProperty(name: "blend", owner: .animationLayer, type: .float),
        WPEParityScriptProperty(name: "blendtime", owner: .animationLayer, type: .float),
    ]

    /// Scene fields: Float bloom parameters set scene+0xe0 bit31; ambient/skylight update lighting.
    /// 140199780 also registers bloom itself as type6/flags0, scene+0xe0 mask2, with no setter hook.
    public static let scene: [WPEParityScriptProperty] = [
        WPEParityScriptProperty(name: "bloomstrength", owner: .scene, type: .float, invalidation: .bloom),
        WPEParityScriptProperty(name: "bloomthreshold", owner: .scene, type: .float, invalidation: .bloom),
        WPEParityScriptProperty(name: "ambientcolor", owner: .scene, type: .vec3, invalidation: .lighting),
        WPEParityScriptProperty(name: "skylightcolor", owner: .scene, type: .vec3, invalidation: .lighting),
        WPEParityScriptProperty(name: "bloom", owner: .scene, type: .flagBool),
        WPEParityScriptProperty(name: "camerafade", owner: .scene, type: .flagBool),
        WPEParityScriptProperty(name: "bloomhdrstrength", owner: .scene, type: .float, invalidation: .bloom),
        WPEParityScriptProperty(name: "bloomhdrthreshold", owner: .scene, type: .float, invalidation: .bloom),
        WPEParityScriptProperty(name: "bloomhdrfeather", owner: .scene, type: .float, invalidation: .bloom),
        WPEParityScriptProperty(name: "bloomhdrscatter", owner: .scene, type: .float, invalidation: .bloom),
        WPEParityScriptProperty(name: "bloomhdriterations", owner: .scene, type: .int, invalidation: .bloom),
        WPEParityScriptProperty(name: "bloomtint", owner: .scene, type: .vec3, invalidation: .bloom),
        // 140199780: flags0, no hooks; Bool is O.e0 mask100, scalars are O334/338/33c.
        WPEParityScriptProperty(name: "cameraparallax", owner: .scene, type: .flagBool),
        WPEParityScriptProperty(name: "cameraparallaxamount", owner: .scene, type: .float),
        WPEParityScriptProperty(name: "cameraparallaxdelay", owner: .scene, type: .float),
        WPEParityScriptProperty(name: "cameraparallaxmouseinfluence", owner: .scene, type: .float),
        // 140199780: flags0, no hooks; Bool is O.e0 mask80, scalars are O328/32c/330.
        WPEParityScriptProperty(name: "camerashake", owner: .scene, type: .flagBool),
        WPEParityScriptProperty(name: "camerashakespeed", owner: .scene, type: .float),
        WPEParityScriptProperty(name: "camerashakeamplitude", owner: .scene, type: .float),
        WPEParityScriptProperty(name: "camerashakeroughness", owner: .scene, type: .float),
        // 140199780: O140/14c/150, flags0/no hooks. Effective/clamped FOV is a separate O148 slot.
        WPEParityScriptProperty(name: "fov", owner: .scene, type: .float),
        WPEParityScriptProperty(name: "nearz", owner: .scene, type: .float),
        WPEParityScriptProperty(name: "farz", owner: .scene, type: .float),
        // 14019aaa5: raw O144, flags0/no hook; effective O148 and the published angle are separate.
        WPEParityScriptProperty(name: "perspectiveoverridefov", owner: .scene, type: .float),
        // 140199780.c:1284-1300: scene+0x154, no hook; ortho scale multiplies it by the effective zoom.
        WPEParityScriptProperty(name: "zoom", owner: .scene, type: .float),
        WPEParityScriptProperty(name: "clearcolor", owner: .scene, type: .vec3),
        WPEParityScriptProperty(name: "gravitydirection", owner: .scene, type: .vec3),
        WPEParityScriptProperty(name: "gravitystrength", owner: .scene, type: .float),
        WPEParityScriptProperty(name: "windenabled", owner: .scene, type: .flagBool),
        WPEParityScriptProperty(name: "winddirection", owner: .scene, type: .vec3),
        WPEParityScriptProperty(name: "windstrength", owner: .scene, type: .float),
    ]

    /// A material constant's instance descriptor (140154480.c:463-514): its onChanged sets pass+0x1f8 |= 3.
    public static func material(name: String, components: Int, angle: Bool = false) -> WPEParityScriptProperty? {
        ValueType(constantComponents: components).map {
            WPEParityScriptProperty(name: name, owner: .material, type: $0, flags: angle ? .angle : [],
                                    target: .constant, invalidation: .materialConstants)
        }
    }

    /// The members a layer of `kind` exposes, base class first.
    public static func layer(_ kind: WPEParityScriptLayerKind) -> [WPEParityScriptProperty] {
        switch kind {
        case .image: base + [visible] + image
        case .text: base + [visible] + text
        case .particle: base + [visible] + particleInstance
        case .sound: base + sound
        case .camera: base + [visible] + camera
        case .light: base + [visible] + light
        case .group: base + [visible]
        case .path: base + [visible] + path
        }
    }

    /// Owners with members of the same name (particle instance `alpha`, video `rate`) keep apart in the state.
    var fieldName: String {
        switch owner {
        case .particleInstance: "instance.\(name)"
        case .video: "video.\(name)"
        case let .cameraPath(item): "paths.\(item).\(name)"
        default: name
        }
    }
}

/// The descriptor table a layer registers, by the object class the scene JSON names.
public enum WPEParityScriptLayerKind: Int, Sendable, CaseIterable {
    case image, text, particle, sound, camera, group, light, path

    /// Shared by script slots and native-unit animation bindings; neither keeps a second object registry.
    public static func classify(id: String, object: WPESceneJSONValue,
                                document: WPESceneDocument) -> WPEParityScriptLayerKind {
        // 14018ff60: a string camera member selects the camera class.
        if case .string? = object["camera"] {
            return .camera
        }
        if document.textObjects.contains(where: { $0.id == id }) {
            return .text
        }
        if document.imageObjects.contains(where: { $0.id == id }) {
            return .image
        }
        if document.particleObjects.contains(where: { $0.id == id }) {
            return .particle
        }
        if document.soundObjects.contains(where: { $0.id == id }) {
            return .sound
        }
        if document.lightObjects.contains(where: { $0.id == id }) {
            return .light
        }
        if document.pathObjects.contains(where: { $0.id == id }) {
            return .path
        }
        return .group
    }
}
