//  Measurement, never for a pull request: which dictionary keys Graph.description understands.
import Foundation
import Testing

private func probe(_ name: String, _ value: Any) {
    print("PROBE \(name) \(value)")
    fflush(stdout)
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
        probe("t60", "end")
    }
}
