//  Measurement, never for a pull request: which dictionary keys Graph.description understands.
import Foundation
import Testing

private func probe(_ name: String, _ value: Any) {
    Issue.record("PROBE \(name) \(value)")
}

private func answer(_ name: String, _ options: NSDictionary) {
    let key = options.allKeys[0] as AnyObject
    probe(name, "key is NSString=\(key is NSString) equal=\((key as? NSObject)?.isEqual("format") ?? false) found=\(options.object(forKey: "format" as NSString) != nil) answer nil=\(Graph.description(nil, options: options) == nil)")
}

@Suite(.serialized) struct UpdateProbe {
    @Test func g_t60_keys() {
        answer("t60 plain", ["format": "graph/dict"] as NSDictionary)
        answer("t60 option literal", [DescriptionOption.format: Graph.descriptionFormatDictionary] as NSDictionary)
        answer("t60 option raw", [DescriptionOption.format.rawValue: Graph.descriptionFormatDictionary] as NSDictionary)
        let mutable = NSMutableDictionary()
        mutable[DescriptionOption.format] = Graph.descriptionFormatDictionary
        answer("t60 option set", mutable)
        answer("t61 option key, plain value", [DescriptionOption.format: "graph/dict"] as NSDictionary)
        answer("t61 plain key, constant value", ["format": Graph.descriptionFormatDictionary] as NSDictionary)
        let value = mutable.allValues[0] as AnyObject
        probe("t61", "value is NSString=\(value is NSString) equal=\((value as? NSObject)?.isEqual("graph/dict") ?? false) reversed=\(("graph/dict" as NSString).isEqual(value))")
        probe("t61", "constant=\(Graph.descriptionFormatDictionary as String) dot=\(Graph.descriptionFormatDot as String) format=\(DescriptionOption.format.rawValue as String)")
        probe("t60", "end")
    }
}
