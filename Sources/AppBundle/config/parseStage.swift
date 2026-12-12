import Common

private let stageParser: [String: any ParserProtocol<StageConfig>] = [
    "center-percent": Parser(\.centerPercent, parsePercent),
    "side-percent": Parser(\.sidePercent, parsePercent),
    "side-min-size": Parser(\.sideMinSize, parseNonNegativeInt),
]

func parseStage(_ raw: OrderedJson, _ backtrace: ConfigBacktrace, _ c: inout ConfigParserContext) -> StageConfig {
    let stage = parseNonEmptyTable(raw, StageConfig(), stageParser, backtrace, &c)
    // The two side slots flank the stage, so together they can't ask for more room than is left
    if stage.centerPercent + 2 * stage.sidePercent > 100 {
        let msg = "center-percent + 2 * side-percent must not exceed 100 " +
            "(got \(stage.centerPercent) + 2 * \(stage.sidePercent))"
        c.errors.append(.init(backtrace, msg))
    }
    return stage
}

private func parseNonNegativeInt(_ raw: OrderedJson, _ backtrace: ConfigBacktrace) -> ResOrConfigParseDiagnostic<Int> {
    parseInt(raw, backtrace)
        .filter(.init(backtrace, "The value must not be negative")) { $0 >= 0 }
}

private func parsePercent(_ raw: OrderedJson, _ backtrace: ConfigBacktrace) -> ResOrConfigParseDiagnostic<Int> {
    parseInt(raw, backtrace)
        .filter(.init(backtrace, "The percentage must be in [0, 100] range")) { (0 ... 100).contains($0) }
}
