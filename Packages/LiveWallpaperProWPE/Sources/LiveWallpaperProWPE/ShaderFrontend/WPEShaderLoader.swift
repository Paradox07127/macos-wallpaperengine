struct WPEShaderLoader {
    let sources: any WPEShaderSourceProviding

    private static let includeDirective = Latin1.bytes("#include")

    /// Each nesting level is a native stack frame; real shaders nest single digits deep.
    private static let maxIncludeDepth = 64

    func normalized(_ source: [UInt8]?) -> [UInt8] {
        guard let source else { return [] }
        let data = source.firstIndex(of: Latin1.nul).map { Array(source[..<$0]) } ?? source
        let n = data.count
        var out: [UInt8] = []
        var i = 0
        while i < n {
            var j = i
            while j < n, data[j] != Latin1.cr, data[j] != Latin1.lf {
                j += 1
            }
            out += data[i ..< j]
            out.append(Latin1.lf)
            while j < n, data[j] == Latin1.cr || data[j] == Latin1.lf {
                j += 1
            }
            i = j
        }
        return out
    }

    /// An include nested deeper than `maxIncludeDepth` expands to nothing, like a missing file.
    func load(_ source: [UInt8]?, included: inout Set<[UInt8]>, depth: Int = 0) -> [UInt8] {
        var out: [UInt8] = []
        for line in normalized(source).split(separator: Latin1.lf, omittingEmptySubsequences: false).dropLast() {
            if line.starts(with: Self.includeDirective) {
                if depth < Self.maxIncludeDepth, let name = Self.includeName(line), included.insert(name).inserted {
                    out += load(sources.shaderSource(named: "shaders/" + Latin1.string(name)), included: &included,
                                depth: depth + 1)
                }
            } else {
                out += line
            }
            out.append(Latin1.lf)
        }
        return out
    }

    static func includeName(_ line: ArraySlice<UInt8>) -> [UInt8]? {
        guard line.starts(with: includeDirective) else { return nil }
        let rest = line.dropFirst(includeDirective.count).drop { $0 == Latin1.space || $0 == Latin1.tab }
        guard rest.first == Latin1.quote, let close = rest.dropFirst().firstIndex(of: Latin1.quote) else { return nil }
        return Array(rest[rest.index(after: rest.startIndex) ..< close])
    }
}
