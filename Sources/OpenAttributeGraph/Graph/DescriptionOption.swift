//
//  DescriptionOption.swift
//  OpenAttributeGraph

#if canImport(Darwin)
public import CoreFoundation
public import OpenAttributeGraphCxx

// Swift gives a wrapper of a CFString no bridging of its own: without this an option used as the key of an
// NSDictionary is an opaque box, which Graph.description does not find.
extension DescriptionOption: @retroactive _ObjectiveCBridgeable {
    public func _bridgeToObjectiveC() -> CFString {
        rawValue
    }

    public static func _forceBridgeFromObjectiveC(_ source: CFString, result: inout DescriptionOption?) {
        result = DescriptionOption(rawValue: source)
    }

    public static func _conditionallyBridgeFromObjectiveC(_ source: CFString, result: inout DescriptionOption?) -> Bool {
        result = DescriptionOption(rawValue: source)
        return true
    }

    public static func _unconditionallyBridgeFromObjectiveC(_ source: CFString?) -> DescriptionOption {
        DescriptionOption(rawValue: source!)
    }
}
#endif
