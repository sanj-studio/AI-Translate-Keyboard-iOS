import Foundation
import Testing
#if SWIFT_PACKAGE
@testable import TranslatorCore
#else
@testable import AIChatTranslator
#endif

/// Production layout data and geometry, independent of rendered touch tests.
struct KeyboardSymbolLayoutTests {
    @Test func numericPadKeepsItsOwnDigitsAndSideKeys() {
        #expect(KeyboardSymbolLayout.numberRows == [["1", "2", "3"], ["4", "5", "6"], ["7", "8", "9"]])
        #expect(KeyboardSymbolLayout.numberLeft == ["%", "−", "+", "×"])
        #expect(KeyboardSymbolLayout.numberRight == [.backspace, .text("."), .text("@")])
        #expect(Set(KeyboardSymbolPage.allCases.map(\.rawValue)).count == 3)
    }

    @Test func independentSymbolPagesKeepOneDeleteAndEmitTheSelectedWidth() {
        for width in KeyboardPunctuationWidth.allCases {
            for page in [KeyboardSymbolPage.symbols, .more] {
                let rows = KeyboardSymbolLayout.rows(page: page, width: width)
                #expect(rows[2].first == .toggleMore && rows[2].last == .backspace)
                let values = rows.flatMap { $0 }.compactMap { key -> String? in
                    if case .text(let value) = key { return value }; return nil
                }
                #expect(Set(values).count == values.count)
            }
            let common = KeyboardSymbolLayout.rows(page: .symbols, width: width)
            #expect(common[0] == Array("1234567890").map { .text(String($0)) })
            let values = common.flatMap { $0 }
            let expected = width == .full ? ["，", "！", "（", "）"] : [",", "!", "(", ")"]
            let unexpected = width == .full ? [",", "!", "(", ")"] : ["，", "！", "（", "）"]
            #expect(expected.allSatisfy { values.contains(.text($0)) })
            #expect(unexpected.allSatisfy { !values.contains(.text($0)) })
        }
        #expect(KeyboardPunctuationWidth.full.period == "。" && KeyboardPunctuationWidth.half.period == ".")
    }

    @Test func commonSymbolsUseCenteredNineKeyRowAndKeepOtherSymbolsReachable() {
        for width in KeyboardPunctuationWidth.allCases {
            let full = width == .full
            let rows = KeyboardSymbolLayout.rows(page: .symbols, width: width)
            let middle = full ? ["～", "/", "：", "；", "（", "）", "@", "“", "”"]
                              : ["~", "/", ":", ";", "(", ")", "@", "\"", "'"]
            let bottom = full ? ["−", "＿", "#", "？", "！", "，", "。"]
                              : ["−", "_", "#", "?", "!", ",", "."]
            #expect(rows.map(\.count) == [10, 9, 9])
            #expect(rows[1] == middle.map(KeyboardSymbolKey.text))
            #expect(rows[2] == [.toggleMore] + bottom.map(KeyboardSymbolKey.text) + [.backspace])
            let underline = full ? "＿" : "_"
            #expect(rows[2][2] == .text(underline))
            #expect(KeyboardSymbolLayout.keycapLabel(for: underline) == "_")
            #expect(KeyboardSymbolLayout.footerPeriod(page: .symbols, width: width) == ".")
            let more = KeyboardSymbolLayout.rows(page: .more, width: width).flatMap { $0 }
            #expect(["&", "¥", "$"].allSatisfy { more.contains(.text($0)) })
            #expect(KeyboardSymbolLayout.numberLeft.contains("%") && KeyboardSymbolLayout.numberLeft.contains("+"))
        }
    }

    @Test func allThreeWidthsKeepEachRowWithinItsPanelAndZeroCentered() {
        for panel in [320.0, 390, 440] {
            let content = panel - 2 * KeyboardKeyGridMetrics.horizontalInset
            let pad = KeyboardSymbolLayout.numberPadWidths(contentWidth: content)
            #expect(pad.side >= 44 && pad.digit >= 44)
            #expect(abs(pad.side * 2 + pad.digit * 3 - content) < 0.001)
            for page in KeyboardSymbolPage.allCases {
                let footer = KeyboardSymbolLayout.footer(page: page, contentWidth: content, spacing: 0)
                #expect(footer.allSatisfy { $0 > 0 })
                #expect(abs(footer.reduce(0, +) - content) < 0.001)
                if page == .numbers {
                    #expect(footer == [pad.side, pad.digit, pad.digit, pad.digit, pad.side])
                    #expect(pad.digit > pad.side)
                    #expect(abs(footer[0] + footer[1] + footer[2] / 2 - content / 2) < 0.001)
                } else {
                    #expect(footer.count == 6)
                    for (index, row) in KeyboardSymbolLayout.rows(page: page, width: .full).enumerated() {
                        let inset = KeyboardSymbolLayout.rowHorizontalInset(page: page, row: index, contentWidth: content)
                        let cells = KeyboardSymbolLayout.widths(for: row, contentWidth: content - 2 * inset, spacing: 0)
                        #expect(cells.count == row.count && cells.allSatisfy { $0 > 0 })
                        #expect(abs(cells.reduce(0, +) + 2 * inset - content) < 0.001)
                        if page == .symbols && index == 1 {
                            #expect(abs(inset - content / 20) < 0.001)
                            #expect(cells.allSatisfy { abs($0 - content / 10) < 0.001 })
                        } else {
                            #expect(inset == 0)
                        }
                    }
                }
            }
        }
    }
}


struct KeyboardLetterKeyLayoutTests {
    @Test func adjacentHitCellsAndInsetFacesFitTheThreeSupportedWidths() {
        for panelWidth in [320.0, 390, 440, 844] {
            let width = panelWidth - 2 * KeyboardKeyGridMetrics.horizontalInset
            let layout = KeyboardLetterKeyLayout(contentWidth: width)
            let rows = [
                (0.0, Array(repeating: layout.letterWidth(row: 0), count: 10)),
                (layout.centeredLetterRowInset, Array(repeating: layout.letterWidth(row: 1), count: 9)),
                (0.0, [layout.letterRowModifierWidth] + Array(repeating: layout.letterWidth(row: 2), count: 7)
                    + [layout.letterRowModifierWidth]),
                (0.0, [layout.symbol, layout.number, layout.punctuation, layout.space, layout.language, layout.enter])
            ]
            for (inset, widths) in rows {
                var left = inset
                for cell in widths {
                    let right = left + cell
                    #expect(cell > KeyboardKeyGridMetrics.faceHorizontalInset(cell: cell) * 2)
                    #expect(right <= width + 0.001)
                    left = right
                }
                #expect(abs(left + inset - width) < 0.001)
            }
            #expect(layout.letter == width / 10)
            #expect(layout.letterRowModifierWidth >= 44)
            #expect(abs(layout.letterRowModifierWidth - max(44, layout.modifier - 7)) < 0.001)
            let originalFace = layout.letter - 2 * KeyboardKeyGridMetrics.faceHorizontalInset(cell: layout.letter)
            for row in 0..<3 {
                let cell = layout.letterWidth(row: row)
                let insets = layout.letterFaceInsets(row: row)
                let face = cell - (insets.map { $0.leading + $0.trailing }
                                   ?? 2 * KeyboardKeyGridMetrics.faceHorizontalInset(cell: cell))
                #expect(face > originalFace && face < cell)
                if panelWidth >= 390 { #expect(abs(face - originalFace - 2) < 0.001) }
            }
            #expect(layout.punctuation >= 36 && layout.space > max(layout.punctuation, layout.language, layout.enter))
            #expect(layout.enter > layout.language && layout.symbol > layout.number)
            let height = KeyboardKeyGridMetrics.rowHeight(keyArea: KeyboardKeyGridMetrics.portraitHeight
                - KeyboardLetterKeyLayout.candidateHeight(compact: false) - 36 - 2 - 8)
            #expect(height == 56.5)
            #expect((44...45).contains(height - 2 * KeyboardKeyGridMetrics.faceVerticalInset(cell: height)))
            #expect((49...50).contains(height - 2 * KeyboardKeyGridMetrics.faceVerticalInset(cell: height, numericPadRow: true)))
        }
    }

    @Test func dedicatedGlobeKeepsPortraitHeaderAndFitsCompactHeight() {
        for compact in [false, true] {
            let outer = KeyboardKeyGridMetrics.preferredHeight(compact: compact, showsSwitcher: true)
            let panel = outer - KeyboardKeyGridMetrics.switcherHeight(compact: compact)
            #expect((panel < KeyboardKeyGridMetrics.compactThreshold) == compact)
            #expect(KeyboardKeyGridMetrics.maxOuterHeight(compact: compact, showsSwitcher: true) == outer)
            #expect(KeyboardKeyGridMetrics.maxPanelHeight(compact: compact, showsSwitcher: true) == panel)
        }
        #expect(KeyboardKeyGridMetrics.switcherWidth >= 44)
    }

    @Test func extremeContainerHeightsClampPanelAndKeyRowHeightsWithinNormalRange() {
        // Normal portrait and compact heights remain exact.
        let portrait = KeyboardKeyGridMetrics.panelVerticalLayout(containerHeight: KeyboardKeyGridMetrics.portraitHeight)
        #expect(portrait.panelHeight == 304 && !portrait.compact && portrait.rowHeight == 56.5)

        let componentPortrait = KeyboardKeyGridMetrics.panelVerticalLayout(containerHeight: 308)
        #expect(componentPortrait.panelHeight == 308 && !componentPortrait.compact && componentPortrait.rowHeight == 57.5)

        let landscape = KeyboardKeyGridMetrics.panelVerticalLayout(containerHeight: KeyboardKeyGridMetrics.compactHeight)
        #expect(landscape.panelHeight == 250 && landscape.compact && landscape.rowHeight == 47)

        // Simulated OS overlay / UIPasteboard alert transient container expansion (e.g. 850pt).
        for extreme in [520.0, 680.0, 850.0, 1200.0] {
            let clamped = KeyboardKeyGridMetrics.clampedPanelHeight(extreme)
            #expect(clamped == KeyboardKeyGridMetrics.maxPanelHeight)
            let layout = KeyboardKeyGridMetrics.panelVerticalLayout(containerHeight: extreme)
            #expect(layout.panelHeight == KeyboardKeyGridMetrics.maxPanelHeight)
            #expect(!layout.compact)
            #expect(layout.rowHeight == KeyboardKeyGridMetrics.maxRowHeight)
            #expect((45.0...60.0).contains(layout.rowHeight))
            #expect(layout.keyAreaHeight <= KeyboardKeyGridMetrics.maxPanelHeight)
            #expect(abs(layout.rowHeight * Double(KeyboardKeyGridMetrics.rowCount) - layout.keyAreaHeight) < 0.001)
        }

        // Direct rowHeight(keyArea:) cap prevents stretched keys even if called with raw inflated keyArea.
        #expect(KeyboardKeyGridMetrics.rowHeight(keyArea: 772) == KeyboardKeyGridMetrics.maxRowHeight)
        #expect(KeyboardKeyGridMetrics.rowHeight(keyArea: 900) <= 60)
        #expect(KeyboardKeyGridMetrics.rowHeight(keyArea: -50) == 0)
        #expect(KeyboardKeyGridMetrics.rowHeight(keyArea: .nan) == 0)
        #expect(KeyboardKeyGridMetrics.rowHeight(keyArea: .infinity) == 0)

        // Non-finite or negative proposed heights safely normalize.
        #expect(KeyboardKeyGridMetrics.clampedPanelHeight(-20) == 0)
        #expect(KeyboardKeyGridMetrics.clampedPanelHeight(.nan) == KeyboardKeyGridMetrics.portraitHeight)
        #expect(KeyboardKeyGridMetrics.clampedPanelHeight(.infinity) == KeyboardKeyGridMetrics.portraitHeight)
    }

    @Test func alphabeticEdgeFacesAreNarrowerAndMirrorWithoutReducingHitAreas() {
        for proposal in [320.0, 390, 440, 844] {
            let layout = KeyboardLetterKeyLayout(contentWidth: proposal - 2 * KeyboardKeyGridMetrics.horizontalInset)
            let left = layout.modifierFaceInsets(onLeadingEdge: true)
            let right = layout.modifierFaceInsets(onLeadingEdge: false)
            let visualWidth = layout.modifier - left.leading - left.trailing
            let originalWidth = layout.modifier - 2 * KeyboardKeyGridMetrics.faceHorizontalInset(cell: layout.modifier)
            #expect(layout.modifier >= 44)
            #expect(abs(visualWidth - layout.letter * 1.18) < 0.001)
            #expect(visualWidth < originalWidth)
            #expect(left.leading == right.trailing && left.trailing == right.leading)
            #expect(left.centerOffset == -right.centerOffset && left.centerOffset < 0)
            #expect(abs(2 * layout.modifier + 7 * layout.letter - layout.contentWidth) < 0.001)
        }
    }

    @Test func artworkFitsVisibleCapsAcrossPortraitAndLandscape() {
        let role: KeyboardKeyGridMetrics.Glyph = .delete
        let panels: [(width: Double, height: Double)] = [(320, 45.5), (390, 56.5), (440, 56.5), (844, 45.5)]
        for panel in panels {
            let width = panel.width - 2 * KeyboardKeyGridMetrics.horizontalInset
            let layout = KeyboardLetterKeyLayout(contentWidth: width)
            let alpha = layout.modifierFaceInsets(onLeadingEdge: true)
            let edgeCapWidth = layout.letterRowModifierWidth - alpha.leading - alpha.trailing
            let visualHeight = panel.height - 2 * KeyboardKeyGridMetrics.faceVerticalInset(cell: panel.height)
            let numberPad = KeyboardSymbolLayout.numberPadWidths(contentWidth: width)
            #expect(role.size(height: panel.height) * role.horizontalScale < edgeCapWidth)
            #expect(role.size(height: panel.height) * role.verticalScale < visualHeight)
            #expect(KeyboardKeyGridMetrics.Glyph.shift.size(height: panel.height) < edgeCapWidth)
            #expect(KeyboardKeyGridMetrics.Glyph.shift.size(height: panel.height) < visualHeight)
            #expect(KeyboardKeyGridMetrics.numericDigitInset(cell: numberPad.digit)
                    < KeyboardKeyGridMetrics.faceHorizontalInset(cell: numberPad.digit))
            let symbols = KeyboardSymbolLayout.rows(page: .symbols, width: .full)
            let thirdRow = KeyboardSymbolLayout.widths(for: symbols[2], contentWidth: width, spacing: 0)
            #expect(abs(thirdRow[0] - layout.modifier) < 0.001)
            #expect(abs(thirdRow[8] - layout.modifier) < 0.001)
        }
    }

    @Test func alternatesCoverEveryLetterAndRespectInputLanguage() {
        for english in [false, true] {
            for (row, letters) in KeyboardLetterRows.letters.enumerated() {
                let alternates = letters.indices.enumerated().map {
                    KeyboardLetterRows.alternate(row: row, column: $0.offset, english: english)
                }
                #expect(alternates.count == letters.count)
                if row == 0 { #expect(alternates.joined() == "1234567890") }
                else { #expect(alternates.allSatisfy { !$0.isEmpty && !$0.first!.isLetter }) }
            }
        }
        #expect(KeyboardLetterRows.alternate(row: 2, column: 6, english: false) == "。")
        #expect(KeyboardLetterRows.alternate(row: 2, column: 6, english: true) == "*")
        #expect(KeyboardLetterRows.alternate(row: 1, column: 0, english: false) == "~")
        #expect(KeyboardLetterRows.primary("q", shift: true) == "Q")
        #expect(KeyboardLetterRows.primary("q", shift: false) == "q")
    }

    @Test func bottomPunctuationKeepsChineseCommaAndUsesEnglishPeriod() {
        let chinese = KeyboardLetterRows.punctuation(english: false)
        #expect(chinese.primary == "，" && chinese.alternate == "。")
        let english = KeyboardLetterRows.punctuation(english: true)
        #expect(english.primary == "." && english.alternate == ",")
    }

    @Test func englishShiftSupportsOneLetterAndDoubleTapLock() {
        var shift = EnglishKeyboardShift()
        #expect(shift.state == .off)
        shift.enterEnglish()
        #expect(shift.state == .once && shift.usesUppercase)
        shift.didEnterLetter()
        #expect(shift.state == .off && !shift.usesUppercase)
        shift.tap(at: 1)
        #expect(shift.state == .once)
        shift.tap(at: 1.15)
        #expect(shift.state == .locked)
        shift.didEnterLetter()
        shift.didEnterLetter()
        #expect(shift.state == .locked && shift.usesUppercase)
        shift.tap(at: 3)
        #expect(shift.state == .off)
        shift.tap(at: 4)
        shift.tap(at: 5)
        #expect(shift.state == .off)
        shift.tap(at: 5.1)
        #expect(shift.state == .locked)
    }
}
