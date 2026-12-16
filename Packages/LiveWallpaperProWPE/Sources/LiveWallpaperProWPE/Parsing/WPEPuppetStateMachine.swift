import Foundation

public struct WPEPuppetMeshGroup: Equatable, Sendable {
    public let selection: UInt16
    public let meshSets: [[Int]]

    public init(selection: UInt16, meshSets: [[Int]]) {
        self.selection = selection
        self.meshSets = meshSets
    }
}

public struct WPEPuppetAnimationBlock: Equatable, Sendable {
    public let type: UInt32
    public let argument: UInt32
    public let data: Data

    public init(type: UInt32, argument: UInt32, data: Data) {
        self.type = type
        self.argument = argument
        self.data = data
    }
}

public struct WPEPuppetStateMachine: Equatable, Sendable {
    public struct Target: Equatable, Sendable {
        public let id: UInt64
        public let name: String
        public let state: Int

        public init(id: UInt64, name: String, state: Int) {
            self.id = id
            self.name = name
            self.state = state
        }
    }

    public struct State: Equatable, Sendable {
        public let id: UInt64
        public let name: String
        public let motion: Int
        public let speed: Float
        public let loops: ClosedRange<UInt32>
        public let flags: UInt32
        public let transitions: Range<Int>
        public let enterEvents: [String]
        public let exitEvents: [String]

        public var playsBlendAnimation: Bool {
            flags & 2 != 0
        }

        public init(id: UInt64, name: String, motion: Int, speed: Float, loops: ClosedRange<UInt32>, flags: UInt32,
                    transitions: Range<Int>, enterEvents: [String] = [], exitEvents: [String] = []) {
            self.id = id
            self.name = name
            self.motion = motion
            self.speed = speed
            self.loops = loops
            self.flags = flags
            self.transitions = transitions
            self.enterEvents = enterEvents
            self.exitEvents = exitEvents
        }
    }

    public struct Transition: Equatable, Sendable {
        public let id: UInt64
        public let target: Int
        public let destination: Int
        public let blend: Float
        public let weight: Float
        public let flags: UInt32
        public let exitTime: Float
        public let exitPoint: Float
        public let eventName: String

        public init(id: UInt64, target: Int, destination: Int, blend: Float, weight: Float = 1, flags: UInt32 = 0,
                    exitTime: Float = 0, exitPoint: Float = 0, eventName: String = "") {
            self.id = id
            self.target = target
            self.destination = destination
            self.blend = blend
            self.weight = weight
            self.flags = flags
            self.exitTime = exitTime
            self.exitPoint = exitPoint
            self.eventName = eventName
        }
    }

    public let id: UInt64
    public let name: String
    public let initialTarget: Int
    public let targets: [Target]
    public let states: [State]
    public let transitions: [Transition]

    public init(id: UInt64, name: String, initialTarget: Int, targets: [Target], states: [State],
                transitions: [Transition]) {
        self.id = id
        self.name = name
        self.initialTarget = initialTarget
        self.targets = targets
        self.states = states
        self.transitions = transitions
    }
}

public struct WPEPuppetBlendParameter: Equatable, Sendable {
    public let id: UInt64
    public let name: String
    public let defaultValue: Float
    public let minimum: Float
    public let maximum: Float

    public init(id: UInt64, name: String, defaultValue: Float, minimum: Float, maximum: Float) {
        self.id = id
        self.name = name
        self.defaultValue = defaultValue
        self.minimum = minimum
        self.maximum = maximum
    }
}

public struct WPEPuppetBlendAnimation: Equatable, Sendable {
    public struct Sample: Equatable, Sendable {
        public let animation: Int
        public let position: SIMD2<Float>

        public init(animation: Int, position: SIMD2<Float>) {
            self.animation = animation
            self.position = position
        }
    }

    public let id: UInt64
    public let name: String
    public let parameterX: Int
    public let parameterY: Int?
    public let samples: [Sample]
    public let referenceSample: Int
    public let triangles: [SIMD3<Int>]
    public let edges: [SIMD2<Int>]

    public init(id: UInt64, name: String, parameterX: Int, parameterY: Int?, samples: [Sample], referenceSample: Int,
                triangles: [SIMD3<Int>] = [], edges: [SIMD2<Int>] = []) {
        self.id = id
        self.name = name
        self.parameterX = parameterX
        self.parameterY = parameterY
        self.samples = samples
        self.referenceSample = referenceSample
        self.triangles = triangles
        self.edges = edges
    }
}
