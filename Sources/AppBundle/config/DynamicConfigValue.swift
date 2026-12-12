import Common

struct PerMonitorValue<Value: Equatable>: Equatable {
    let description: MonitorDescription
    let value: Value
}
extension PerMonitorValue: Sendable where Value: Sendable {}

enum DynamicConfigValue<Value: Equatable>: Equatable {
    case constant(Value)
    case perMonitor([PerMonitorValue<Value>], default: Value)
}
extension DynamicConfigValue: Sendable where Value: Sendable {}

extension DynamicConfigValue {
    @MainActor func getValue(for monitor: any MonitorInfo) -> Value {
        switch self {
            case .constant(let value): return value
            case .perMonitor(let array, let defaultValue):
                let sortedMonitors = globalSortedMonitorInfos
                return array
                    .lazy
                    .compactMap {
                        $0.description.resolveMonitorInfo(sortedMonitors: sortedMonitors)?.rect.topLeftCorner == monitor.rect.topLeftCorner
                            ? $0.value
                            : nil
                    }
                    .first ?? defaultValue
        }
    }
}

func parseDynamicValue<T>(
    _ raw: OrderedJson,
    ofType valueType: T.Type,
    _ fallback: T,
    _ backtrace: ConfigBacktrace,
    _ c: inout ConfigParserContext,
) -> DynamicConfigValue<T> {
    parseDynamicValue(raw, ofType: valueType, fallback, backtrace, &c) { raw, _ in
        parseSimpleType(raw, ofType: T.self).map { .success($0) }
    }
}

/// `parseValue` tells the two failures apart: it returns `nil` when `raw` isn't a value of type `T`
/// at all (so the per-monitor array form is tried instead), and a diagnostic when `raw` is one but
/// can't be parsed
func parseDynamicValue<T>(
    _ raw: OrderedJson,
    ofType valueType: T.Type,
    _ fallback: T,
    _ backtrace: ConfigBacktrace,
    _ c: inout ConfigParserContext,
    _ parseValue: (OrderedJson, ConfigBacktrace) -> ResOrConfigParseDiagnostic<T>?,
) -> DynamicConfigValue<T> {
    if let parsed = parseValue(raw, backtrace) {
        return .constant(parsed.getOrNil(appendErrorTo: &c.errors) ?? fallback)
    } else if let array = raw.asArrayOrNil {
        if array.isEmpty {
            c.errors.append(.init(backtrace, "The array must not be empty"))
            return .constant(fallback)
        }

        guard let defaultValue = array.last.flatMap({ parseValue($0, backtrace)?.getOrNil(appendErrorTo: &c.errors) }) else {
            c.errors.append(.init(backtrace, "The last item in the array must be of type \(T.self)"))
            return .constant(fallback)
        }

        if array.dropLast().isEmpty {
            c.errors.append(.init(backtrace, "The array must contain at least one monitor pattern"))
            return .constant(fallback)
        }

        let rules: [PerMonitorValue<T>] = parsePerMonitorValues(array.dropLast(), backtrace, &c, parseValue)

        return .perMonitor(rules, default: defaultValue)
    } else {
        c.errors.append(.init(backtrace, "Unsupported type: \(raw.tomlType), expected: \(valueType) or array"))
        return .constant(fallback)
    }
}

func parsePerMonitorValues<T>(
    _ array: OrderedJson.JsonArray,
    _ backtrace: ConfigBacktrace,
    _ c: inout ConfigParserContext,
    _ parseValue: (OrderedJson, ConfigBacktrace) -> ResOrConfigParseDiagnostic<T>?,
) -> [PerMonitorValue<T>] {
    array.enumerated().compactMap { (index: Int, raw: OrderedJson) -> PerMonitorValue<T>? in
        var backtrace = backtrace + .index(index)

        guard let (key, value) = raw.unwrapTableWithSingleKey(expectedKey: "monitor", &backtrace)
            .flatMap({ $0.value.unwrapTableWithSingleKey(expectedKey: nil, &backtrace) })
            .getOrNil(appendErrorTo: &c.errors)
        else {
            return nil
        }

        let monitorDescriptionResult = parseMonitorDescription(.string(key), backtrace)

        guard let monitorDescription = monitorDescriptionResult.getOrNil(appendErrorTo: &c.errors) else { return nil }

        guard let parsed = parseValue(value, backtrace) else {
            c.errors.append(.init(backtrace, "Expected type is '\(T.self)'. But actual type is '\(value.tomlType)'"))
            return nil
        }
        guard let value = parsed.getOrNil(appendErrorTo: &c.errors) else { return nil }

        return PerMonitorValue(description: monitorDescription, value: value)
    }
}
