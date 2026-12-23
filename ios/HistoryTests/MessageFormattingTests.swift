import XCTest
@testable import XauXatNext

final class MessageFormattingTests: XCTestCase {
    func testEditedTextIsHiddenEvenBeforeTheChangeCallback() {
        var state = MessageFormatting.Reveal()
        state.toggle(0, in: "#antes#")
        XCTAssertEqual(state.visible(in: "#antes#"), [0])
        XCTAssertTrue(state.visible(in: "#depois#").isEmpty)
        state.toggle(2, in: "#novo# e #outro#")
        XCTAssertEqual(state.visible(in: "#novo# e #outro#"), [2])
        state.toggle(2, in: "#novo# e #outro#")
        XCTAssertTrue(state.visible(in: "#novo# e #outro#").isEmpty)
    }

    func testMixedStylesDontOpenLinksInsideSecretsOrSnippets() {
        let input = "*Olá* _cidade_ ~ontem~ `https://example.invalid`\n!1 cor! !blue mar! !- letra! #https://example.invalid#"
        let parsed = MessageFormatting.parse(input).filter { $0.style != .plain }
        XCTAssertEqual(parsed.map(\.style), [.bold, .italic, .strike, .snippet, .red, .blue, .small, .secret])
        XCTAssertEqual(parsed.first?.text, "Olá")
        XCTAssertEqual(MessageFormatting.preview("Vê #segredo# e ##duplo##."), "Vê •••••• e ••••••.")
        XCTAssertEqual(MessageFormatting.parse("##duplo##").first?.text, "#duplo#")
        XCTAssertEqual(MessageFormatting.preview("A #parte cortada", truncated: true), "A ••••••")
        XCTAssertEqual(MessageFormatting.preview("A #parte cortada"), "A #parte cortada")
        for text in ["pasta_com_dados", "* aberto*", "sem _fim", "!7 cor!", "https://example.invalid/a#fragment",
                     "👋🏽 _frase\nseguinte_", "a + b = # 3 #", "*(nome) *", "C#"] {
            XCTAssertEqual(MessageFormatting.preview(text), text)
        }
        XCTAssertEqual(MessageFormatting.preview("🔒 XauXat protected content. Update XauXat to unlock it.\nxauxat-code-lock:v1:x"), "🔒 Conteúdo protegido")
    }
}
