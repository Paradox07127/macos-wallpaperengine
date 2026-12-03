import Foundation
import LiveWallpaperCore
import LiveWallpaperProWPE
import Testing
@testable import LiveWallpaper

@Suite("WPESceneDocumentParser")
struct WPESceneDocumentParserTests {
    @Test("Attachment on a pure group lowers onto its renderable children")
    func groupAttachmentLowersOntoChildren() throws {
        let payload: [String: Any] = [
            "camera": ["center": "0 0 0"],
            "general": ["orthogonalprojection": ["width": 1920, "height": 1080]],
            "objects": [
                [
                    "id": 100,
                    "name": "身体",
                    "image": "models/body.json",
                    "origin": "500 -300 0",
                ],
                [
                    "id": 200,
                    "name": "头发组",
                    "attachment": "头发",
                    "parent": 100,
                    "origin": "-1 -220 0",
                ],
                [
                    "id": 300,
                    "name": "主发",
                    "image": "models/hair.json",
                    "parent": 200,
                    "origin": "89 -31 0",
                ],
                [
                    "id": 400,
                    "name": "眼睛",
                    "image": "models/eye.json",
                    "attachment": "头发",
                    "parent": 100,
                    "origin": "-112 -281 0",
                ],
            ],
        ]
        let data = try JSONSerialization.data(withJSONObject: payload)
        let document = try WPESceneDocumentParser.parse(data: data)
        let byID = Dictionary(uniqueKeysWithValues: document.imageObjects.map { ($0.id, $0) })

        let hair = try #require(byID["300"])
        #expect(hair.attachment == "头发")
        #expect(hair.parentObjectID == "100")
        #expect(abs(hair.origin.x - (500 - 1 + 89)) < 0.001)

        let eye = try #require(byID["400"])
        #expect(eye.attachment == "头发")
        #expect(eye.parentObjectID == "100")

        let body = try #require(byID["100"])
        #expect(body.attachment == nil)
    }

    @Test("Top-level array throws rootNotObject")
    func rootArrayThrows() throws {
        let data = try JSONSerialization.data(withJSONObject: [["camera": [:]]], options: [])
        #expect(throws: WPESceneDocumentError.rootNotObject) {
            try WPESceneDocumentParser.parse(data: data)
        }
    }

    @Test("Corpus-frequency general zoom is preserved without changing camera semantics")
    func generalZoomIsPreservedAsUnconsumedMetadata() throws {
        // The seed here is deliberately not the 1.0 default: only a discriminating
        // value separates "parser retained the field" from "parser defaulted".
        let payload: [String: Any] = [
            "camera": ["center": "0 0 0"],
            "general": [
                "orthogonalprojection": ["width": 1920, "height": 1080, "auto": true],
                "zoom": [
                    "value": 1.375,
                    "script": "export function update(value) { return value; }",
                    "scriptproperties": ["gain": ["user": "zoomGain", "value": 1.0]]
                ]
            ]
        ]
        let data = try JSONSerialization.data(withJSONObject: payload)

        let document = try WPESceneDocumentParser.parse(
            data: data,
            userValues: ["zoomGain": .number(1.5)]
        )

        #expect(document.general.zoom == 1.375)
        #expect(document.general.zoomField.seed == 1.375)
        #expect(document.general.zoomField.script?.contains("update(value)") == true)
        #expect(document.general.zoomField.scriptProperties["gain"] == .number(1.5))
        #expect(document.general.zoomField.userBindings == [
            WPESceneAuthoredUserBinding(propertyKey: "zoomGain")
        ])
        #expect(WPEParityUserProperties.bindings(document: document)["zoomGain"]?.contains {
            $0.target == .generalField(name: "zoom.scriptproperties.gain") && $0.action == .reload
        } == true)
        #expect(document.camera == WPESceneCamera.defaultCamera)
        #expect(document.diagnostics.contains {
            $0.message.contains("general.zoom") && $0.message.contains("are preserved as metadata")
        })
    }

    @Test("Camera object overrides the top-level editor camera")
    func cameraObjectOverridesTopLevelCamera() throws {
        let payload: [String: Any] = [
            "camera": [
                "center": "-1.83970 0.51670 9.15603",
                "eye": "-2.05772 0.85240 10.07242",
                "up": "0 1 0"
            ],
            "general": ["orthogonalprojection": NSNull(), "fov": 60],
            "objects": [[
                "id": 443,
                "camera": "default",
                "origin": "0.00000 0.00000 6.00000",
                "fov": ["user": "newproperty71", "value": 50.0],
                "zoom": 1.0,
                "solid": true
            ]]
        ]
        let data = try JSONSerialization.data(withJSONObject: payload, options: [])

        let document = try WPESceneDocumentParser.parse(data: data)

        #expect(document.camera.eye == SIMD3<Double>(0, 0, 6))
        #expect(document.camera.center == SIMD3<Double>(0, 0, 5))
        #expect(document.camera.up == SIMD3<Double>(0, 1, 0))
        #expect(document.camera.fov == 50)
    }

    @Test("Text object dynamic origin script is captured for runtime ticking")
    func textDynamicOriginScriptCaptured() throws {
        let payload: [String: Any] = [
            "camera": ["center": "0 0 0"],
            "general": ["orthogonalprojection": NSNull()],
            "objects": [[
                "id": 408,
                "name": "coord",
                "text": "[x]",
                "origin": [
                    "script": "export function update(v){v.x=shared.xx1;v.y=shared.yy1;v.z=shared.zz1;return v;}",
                    "value": "0 1 0"
                ]
            ]]
        ]
        let data = try JSONSerialization.data(withJSONObject: payload)
        let document = try WPESceneDocumentParser.parse(data: data)
        let label = try #require(document.textObjects.first { $0.id == "408" })
        #expect(label.originScript != nil)
        #expect(label.originScript?.script.contains("shared.xx1") == true)
        let staticPayload: [String: Any] = [
            "camera": ["center": "0 0 0"],
            "general": ["orthogonalprojection": NSNull()],
            "objects": [[
                "id": 1,
                "text": "clock",
                "origin": ["script": "export function update(v){v.x=0.5;return v;}", "value": "0 0 0"]
            ]]
        ]
        let staticDoc = try WPESceneDocumentParser.parse(
            data: JSONSerialization.data(withJSONObject: staticPayload)
        )
        let constant = try #require(staticDoc.textObjects.first { $0.id == "1" })
        #expect(constant.origin == SIMD3.zero, "Parsing preserves authored seeds until the bounded VM runs")
        #expect(constant.originScript?.script == "export function update(v){v.x=0.5;return v;}")
    }

    @Test("Image material instance preserves static and dynamic binding overrides")
    func imageMaterialInstancePreservesBindingOverrides() throws {
        let payload: [String: Any] = [
            "camera": ["center": "0 0 0"],
            "general": ["orthogonalprojection": ["width": 1920, "height": 1080, "auto": true]],
            "objects": [[
                "id": 7,
                "name": "Album Cover",
                "image": "models/cover.json",
                "solid": true,
                "instance": [
                    "id": 820,
                    "combos": ["version": 2, "USE_MASK": 1],
                    "textures": ["util/white", NSNull(), "masks/cover"],
                    "usertextures": [
                        "$legacyProperty",
                        ["name": "$mediaThumbnail", "type": "system"]
                    ]
                ],
                "effects": [[
                    "id": 9,
                    "name": "Dynamic Mask",
                    "file": "effects/dynamic/effect.json",
                    "passes": [[
                        "usertextures": [["name": "$effectMask", "type": "usershortcut"]]
                    ]]
                ]]
            ]]
        ]
        let data = try JSONSerialization.data(withJSONObject: payload)

        let document = try WPESceneDocumentParser.parse(data: data)
        let instance = try #require(document.imageObjects.first?.materialInstance)

        #expect(instance.id == 820)
        #expect(instance.combos == ["version": 2, "USE_MASK": 1])
        #expect(instance.textures == [0: "util/white", 2: "masks/cover"])
        // Array position is the overridden texture slot, so `$mediaThumbnail`
        // here overrides slot 1, not slot 0.
        #expect(instance.userTextures == [
            WPESceneUserTextureBinding(name: "$legacyProperty", slot: 0),
            WPESceneUserTextureBinding(name: "$mediaThumbnail", type: "system", slot: 1)
        ])
        #expect(document.imageObjects.first?.solid == true)
        #expect(document.imageObjects.first?.effects.first?.passOverrides.first?.userTextures == [
            WPESceneUserTextureBinding(name: "$effectMask", type: "usershortcut", slot: 0)
        ])
        #expect(document.diagnostics.contains { $0.message.contains("dynamic instance user textures") })
    }

    @Test("Host and image angles/scale keyframes are parsed with relative seeds (3798688689)")
    func anglesAndScaleKeyframesAreParsed() throws {
        let angles: [String: Any] = [
            "value": "0 0 -1.05242",
            "animation": [
                "relative": true,
                "c0": [["frame": 0, "value": 0]],
                "c1": [["frame": 0, "value": 0]],
                "c2": [["frame": 0, "value": 0], ["frame": 2600, "value": 1.05242]],
                "options": ["fps": 1200, "length": 2600, "mode": "single", "startpaused": true, "name": "信封_root_1_angles"],
            ],
        ]
        let scale: [String: Any] = [
            "value": "1 1 1",
            "animation": [
                "relative": true,
                "c0": [["frame": 0, "value": -1], ["frame": 2600, "value": 0]],
                "c1": [["frame": 0, "value": -1], ["frame": 2600, "value": 0]],
                "c2": [["frame": 0, "value": 0]],
                "options": ["fps": 1200, "length": 2600, "mode": "single", "startpaused": true, "name": "信封_root_1_scale"],
            ],
        ]
        let payload: [String: Any] = [
            "camera": ["center": "0 0 0"],
            "general": ["orthogonalprojection": ["width": 1920, "height": 1080, "auto": true]],
            "objects": [
                ["id": "1122", "name": "[122] paper", "angles": angles, "scale": scale],
                ["id": "7", "type": "image", "image": "models/util/solidlayer.json", "angles": angles, "scale": scale],
            ],
        ]
        let document = try WPESceneDocumentParser.parse(data: JSONSerialization.data(withJSONObject: payload))

        let host = try #require(document.transformHostObjects.first { $0.id == "1122" })
        let image = try #require(document.imageObjects.first { $0.id == "7" })
        #expect(host.localAngles == SIMD3<Double>(0, 0, -1.05242))
        for (anglesAnimation, scaleAnimation) in [(host.anglesAnimation, host.scaleAnimation), (image.anglesAnimation, image.scaleAnimation)] {
            let anglesTrack = try #require(anglesAnimation)
            let scaleTrack = try #require(scaleAnimation)
            #expect(anglesTrack.relative && scaleTrack.relative)
            #expect(anglesTrack.animation.name == .value("信封_root_1_angles"))
            #expect(scaleTrack.vectorFallback == [1, 1, 1])
            #expect(scaleTrack.animation.tracks.map { $0.map(\.value) } == [[-1, 0], [-1, 0], [0]])
            #expect(anglesTrack.vectorFallback == [0, 0, -1.05242])
            #expect(anglesTrack.animation.tracks.last?.map(\.value) == [0, 1.05242])
        }
    }

    @Test("A user property reaches scriptProperties nested inside a script envelope")
    func userPropertyResolvesInsideScriptEnvelope() throws {
        let script = """
        export function update(value) { return scriptProperties.showSeconds ? '12:34:56' : '12:34'; }
        """
        func payload() -> [String: Any] {
            [
                "camera": ["center": "0 0 0"],
                "general": ["orthogonalprojection": ["width": 1920, "height": 1080, "auto": true]],
                "objects": [[
                    "id": "531", "name": "Clock", "type": "text",
                    "text": [
                        "value": "12:34",
                        "script": script,
                        "scriptproperties": [
                            "delimiter": ":",
                            "showSeconds": ["user": "newproperty8", "value": false]
                        ]
                    ]
                ]]
            ]
        }
        let data = try JSONSerialization.data(withJSONObject: payload(), options: [])

        let on = try #require(try WPESceneDocumentParser.parse(
            data: data, userValues: ["newproperty8": .bool(true)]
        ).textObjects.first)
        #expect(on.textScript != nil, "the script envelope must survive resolution")
        #expect(on.scriptProperties["showSeconds"] == .bool(true),
                "the user's checkbox must override the baked value")

        let offDocument = try WPESceneDocumentParser.parse(data: data, userValues: [:])
        let off = try #require(offDocument.textObjects.first)
        #expect(off.scriptProperties["showSeconds"] == .bool(false),
                "with no override the baked value stands")
        #expect(off.scriptProperties["delimiter"] == .string(":"),
                "literal siblings must survive the same pass")

        let binding = try #require(WPEParityUserProperties.bindings(document: offDocument)["newproperty8"]?.first)
        #expect(binding.target == .objectResource(
            objectID: "531", field: "text.scriptproperties.showSeconds"
        ))
        #expect(binding.kind == .scriptProperty)
        #expect(binding.action == .incremental,
                "the live scriptproperty watcher updates the existing script binding")
        let patch = WPEScenePropertyPatch(
            bindingsByProperty: WPEParityUserProperties.bindings(document: offDocument),
            oldValues: ["newproperty8": .bool(false)],
            newValues: ["newproperty8": .bool(true)]
        )
        #expect(!patch.requiresReload,
                "a bound scriptproperty does not remount the scene")
    }

    @Test("Effect-constant scripts preserve their authored bindings")
    func effectConstantScriptsCountTowardTheCap() throws {
        let script = "export function update(v) { return shared.x; }"
        let payload: [String: Any] = [
            "camera": ["center": "0 0 0"],
            "general": ["orthogonalprojection": ["width": 1920, "height": 1080, "auto": true]],
            "objects": [[
                "id": "1", "name": "img", "image": "models/util/solidlayer.json",
                "effects": [[
                    "name": "fx", "visible": true, "file": "effects/x/effect.json",
                    "passes": [["constantshadervalues": [
                        "a": ["value": 1, "script": script],
                        "b": ["value": 1, "script": script]
                    ]]]
                ]]
            ]]
        ]
        let data = try JSONSerialization.data(withJSONObject: payload, options: [])
        let document = try WPESceneDocumentParser.parse(data: data)
        #expect(document.imageObjects.first?.effects.first?.passOverrides.first?.constantScripts.count == 2)
    }

    @Test("Image origin scripts preserve authored values for runtime", arguments: [
        ("154", "苍月草1/Nemophila1", "models/nemophila.json", """
        'use strict';
        export function update(value) {
            value.x = input.cursorWorldPosition.x;
            value.y = input.cursorWorldPosition.y;
            return value;
        }
        """, "860.29364 133.27734 0", "360 248 0", SIMD3<Double>(860.29364, 133.27734, 0)),
        ("188", "Star1 model1", "models/star.json", """
        'use strict';
        export function update(value) {
            value.x = shared.xx1;
            value.y = shared.yy1;
            value.z = shared.zz1;
            return value;
        }
        """, "0 1 0", "100 100 0", SIMD3<Double>(0, 1, 0)),
        ("189", "RuntimeMover", "models/star.json", """
        export function update(value) {
            value.x = engine.runtime;
            return value;
        }
        """, "0 1 0", "100 100 0", SIMD3<Double>(0, 1, 0)),
    ])
    func imageOriginScriptsArePreservedForRuntime(id: String, name: String, image: String, script: String,
                                                  value: String, size: String, expected: SIMD3<Double>) throws {
        let payload: [String: Any] = [
            "camera": ["center": "0 0 0"],
            "general": ["orthogonalprojection": ["width": 3840, "height": 2160, "auto": true]],
            "objects": [[
                "id": id,
                "name": name,
                "type": "image",
                "image": image,
                "origin": [
                    "script": script,
                    "value": value,
                ],
                "size": size,
            ]],
        ]
        let data = try JSONSerialization.data(withJSONObject: payload)

        let document = try WPESceneDocumentParser.parse(data: data)
        let layer = try #require(document.imageObjects.first)

        #expect(layer.origin == expected)
        #expect(layer.originScript?.script == script)
        #expect(layer.originScript?.seed == expected)
    }

    @Test("Image object inherits parent X rotation in 3D")
    func imageObjectInheritsParentXRotationIn3D() throws {
        let payload: [String: Any] = [
            "camera": ["center": "0 0 0"],
            "general": ["orthogonalprojection": ["width": 1920, "height": 1080, "auto": true]],
            "objects": [
                [
                    "id": 10,
                    "name": "Group",
                    "origin": "1 2 3",
                    "scale": "2 3 4",
                    "angles": "1.5707963267948966 0 0",
                ],
                [
                    "id": 11,
                    "name": "Child",
                    "image": "materials/child.png",
                    "parent": 10,
                    "origin": "0 1 0",
                    "scale": "1 1 1",
                    "angles": "0 0 0",
                ]
            ]
        ]
        let data = try JSONSerialization.data(withJSONObject: payload, options: [])

        let document = try WPESceneDocumentParser.parse(data: data)

        let layer = try #require(document.imageObjects.first)
        #expect(abs(layer.origin.x - 1) < 0.0001)
        #expect(abs(layer.origin.y - 2) < 0.0001)
        #expect(abs(layer.origin.z - 6) < 0.0001)
        #expect(layer.scale == SIMD3<Double>(2, 3, 4))
        #expect(abs(layer.angles.x - 1.5707963267948966) < 0.0001)
    }

    @Test("Property-bound visibility {user,value:false} hides the layer (style-combo selection)")
    func propertyBoundVisibilityHidesLayer() throws {
        let data = try styleSelectorSceneData()
        let document = try WPESceneDocumentParser.parse(data: data)
        let byID = Dictionary(uniqueKeysWithValues: document.imageObjects.map { ($0.id, $0) })
        #expect(byID["269"]?.visible == true)
        #expect(byID["488"]?.visible == false)
    }

    private func styleSelectorSceneData() throws -> Data {
        let payload: [String: Any] = [
            "camera": ["center": "0 0 0"],
            "general": ["orthogonalprojection": ["width": 3840, "height": 2160, "auto": true]],
            "objects": [
                [
                    "id": 269, "name": "斜", "image": "models/util/solidlayer.json",
                    "origin": "100 100 0",
                    "visible": ["user": ["condition": "1", "name": "newproperty14"], "value": true]
                ],
                [
                    "id": 488, "name": "底", "image": "models/util/solidlayer.json",
                    "origin": "100 100 0",
                    "visible": ["user": ["condition": "2", "name": "newproperty14"], "value": false]
                ]
            ]
        ]
        return try JSONSerialization.data(withJSONObject: payload, options: [])
    }

    @Test("Condition-form visibility records conditioned bindings and switches through an incremental patch")
    func styleSelectorBindingIsIncrementalWithCondition() throws {
        let data = try styleSelectorSceneData()
        let document = try WPESceneDocumentParser.parse(data: data, userValues: ["newproperty14": .number(1)])

        let bindings = try #require(WPEParityUserProperties.bindings(document: document)["newproperty14"])
        #expect(bindings.count == 2)
        for binding in bindings {
            #expect(binding.kind == .visible)
            #expect(binding.action == .incremental)
            #expect(binding.condition != nil)
        }
        #expect(bindings.contains { $0.target == .imageObject(id: "269") && $0.condition == "1" })
        #expect(bindings.contains { $0.target == .imageObject(id: "488") && $0.condition == "2" })
        let patch = WPEScenePropertyPatch(
            bindingsByProperty: WPEParityUserProperties.bindings(document: document),
            oldValues: ["newproperty14": .number(1)],
            newValues: ["newproperty14": .number(2)]
        )
        #expect(!patch.requiresReload)
        #expect(patch.changedBindings.count == 2)
    }

    @Test("shape:quad DIRECTDRAW layer parses as a transparent-base image layer with perspective points")
    func shapeQuadLayerParsesAsImageWithPoints() throws {
        let payload: [String: Any] = [
            "camera": ["center": "0 0 0"],
            "general": ["orthogonalprojection": ["width": 3840, "height": 2160, "auto": true]],
            "objects": [[
                "id": 96,
                "name": "光束 - 线性",
                "shape": "quad",
                "scale": "3 3 1",
                "angles": "0 0 0.41952",
                "effects": [[
                    "file": "effects/lightshafts/effect.json",
                    "id": 97,
                    "visible": true,
                    "passes": [[
                        "combos": ["DIRECTDRAW": 1, "RENDERING": 1],
                        "constantshadervalues": [
                            "point0": "0.4 0.25",
                            "point1": "0.6 0.25",
                            "point2": "0.94451 0.83623",
                            "point3": "0.09498 0.88795"
                        ]
                    ]]
                ]]
            ]]
        ]
        let data = try JSONSerialization.data(withJSONObject: payload, options: [])
        let document = try WPESceneDocumentParser.parse(data: data)

        let layer = try #require(document.imageObjects.first)
        #expect(layer.id == "96")
        #expect(layer.imageRelativePath == "models/util/solidlayer.json")
        #expect(layer.alpha == 0)
        #expect(layer.blendMode == .additive)
        let points = try #require(layer.shapePoints)
        #expect(points.count == 4)
        #expect(points[0] == SIMD2<Double>(0.4, 0.25))
        #expect(points[1] == SIMD2<Double>(0.6, 0.25))
        #expect(points[2] == SIMD2<Double>(0.94451, 0.83623))
        #expect(points[3] == SIMD2<Double>(0.09498, 0.88795))
    }

    @Test("Ambiguous WPE object emits warning and preserves renderable image layer")
    func ambiguousObjectEmitsWarningAndPreservesImage() throws {
        let payload: [String: Any] = [
            "camera": ["center": "0 0 0"],
            "general": ["orthogonalprojection": ["width": 1, "height": 1, "auto": true]],
            "objects": [[
                "name": "ImageWithSound",
                "image": "materials/bg.png",
                "sound": ["file": "sounds/loop.ogg"]
            ]]
        ]
        let data = try JSONSerialization.data(withJSONObject: payload, options: [])

        let document = try WPESceneDocumentParser.parse(data: data)

        #expect(document.imageObjects.count == 1)
        #expect(document.diagnostics.contains(where: {
            $0.severity == .warning && $0.message.contains("Ambiguous object ImageWithSound")
        }))
    }

    @Test("Image effects preserve file, pass overrides, constants, textures, material, and animation metadata")
    func imageEffectsPreserveRenderMetadata() throws {
        let payload: [String: Any] = [
            "camera": ["center": "0 0 0"],
            "general": ["orthogonalprojection": ["width": 1920, "height": 1080, "auto": true]],
            "objects": [[
                "id": "layer1",
                "name": "Foreground",
                "type": "image",
                "image": "models/foreground.json",
                "material": "materials/foreground.json",
                "effects": [[
                    "id": 7,
                    "name": "Shake",
                    "file": "effects/shake/effect.json",
                    "visible": true,
                    "passes": [[
                        "id": 2,
                        "combos": ["MASK": 1],
                        "constantshadervalues": [
                            "speed": 0.59,
                            "strength": 0.133,
                            "bounds": "0.1 0.2 0.3 0.4"
                        ],
                        "textures": [NSNull(), "masks/shake_mask"]
                    ]]
                ]],
                "animationlayers": [[
                    "id": 3,
                    "rate": 24,
                    "visible": true,
                    "blend": 0.5,
                    "additive": true,
                    "animation": 9
                ]]
            ]]
        ]
        let data = try JSONSerialization.data(withJSONObject: payload, options: [])

        let document = try WPESceneDocumentParser.parse(data: data)

        let layer = try #require(document.imageObjects.first)
        #expect(layer.materialRelativePath == "materials/foreground.json")
        #expect(layer.effects.count == 1)
        let effect = try #require(layer.effects.first)
        #expect(effect.id == "7")
        #expect(effect.name == "Shake")
        #expect(effect.fileRelativePath == "effects/shake/effect.json")
        #expect(effect.visible == true)

        let pass = try #require(effect.passOverrides.first)
        #expect(pass.id == 2)
        #expect(pass.combos["MASK"] == 1)
        #expect(pass.constants["speed"]?.numberValue == 0.59)
        #expect(pass.constants["strength"]?.numberValue == 0.133)
        #expect(pass.constants["bounds"]?.vectorValue == [0.1, 0.2, 0.3, 0.4])
        #expect(pass.textures[1] == "masks/shake_mask")

        let animation = try #require(layer.animationLayers.first)
        #expect(animation.id == 3)
        #expect(animation.rate == 24)
        #expect(animation.visible == true)
        #expect(animation.blend == 0.5)
        #expect(animation.additive == true)
        #expect(animation.animation == 9)
    }

    @Test("Particle object preserves instance overrides")
    func particleObjectPreservesInstanceOverrides() throws {
        let json = """
        {
          "camera": { "center": "0 0 0" },
          "general": { "orthogonalprojection": { "width": 100, "height": 50, "auto": true } },
          "objects": [{
            "id": 17,
            "name": "Leaves",
            "type": "particle",
            "particle": "particles/presets/leaves2.json",
            "instanceoverride": {
              "count": 0.2,
              "rate": 0.7,
              "lifetime": 1.77,
              "size": 0.69,
              "speed": 1.32,
              "alpha": 0.03,
              "brightness": 4.0,
              "colorn": "0.75294 0.75294 0.75294"
            }
          }]
        }
        """

        let document = try WPESceneDocumentParser.parse(data: Data(json.utf8))
        let object = try #require(document.particleObjects.first)
        let override = try #require(object.instanceOverride)

        #expect(override.count == 0.2)
        #expect(override.rate == 0.7)
        #expect(override.lifetime == 1.77)
        #expect(override.size == 0.69)
        #expect(override.speed == 1.32)
        #expect(override.alpha == 0.03)
        #expect(override.brightness == 4.0)
        let color = try #require(override.color)
        #expect(abs(color.x - 192) < 0.001)
        #expect(abs(color.y - 192) < 0.001)
        #expect(abs(color.z - 192) < 0.001)
    }

    @Test("Particle object inherits parent transform from group object")
    func particleObjectInheritsParentTransform() throws {
        let json = """
        {
          "camera": { "center": "0 0 0" },
          "general": { "orthogonalprojection": { "width": 100, "height": 50, "auto": true } },
          "objects": [
            {
              "id": "group",
              "origin": "1920 1080 0",
              "scale": "2 2 1"
            },
            {
              "id": "leaves",
              "type": "particle",
              "particle": "particles/presets/leaves2.json",
              "parent": "group",
              "origin": "-10 15 0",
              "scale": "0.5 0.25 1"
            }
          ]
        }
        """

        let document = try WPESceneDocumentParser.parse(data: Data(json.utf8))
        let object = try #require(document.particleObjects.first)

        #expect(object.origin == SIMD3<Double>(1900, 1110, 0))
        #expect(object.scale == SIMD3<Double>(1, 0.5, 1))
    }
}
