import SkillcaskDomain
import Testing

/// The one link shape the app reads, `skillcask://add?package=<vendor>/<name>`; every other text is invalid.
@Suite struct AddLinkTests {
    @Test(arguments: [
        ("skillcask://add?package=acme/review-tools", "acme/review-tools"),
        ("skillcask://add?package=acme%2Freview-tools", "acme/review-tools"),
        ("skillcask://add?package=acme%2freview-tools", "acme/review-tools"),
        ("SkillCask://add?package=acme/pdf-tools", "acme/pdf-tools"),
        ("skillcask://ADD?package=acme/pdf-tools", "acme/pdf-tools"),
        ("skillcask://add?package=a1/b_2.c-3", "a1/b_2.c-3"),
    ])
    func readsThePackage(text: String, package: String) {
        #expect(AddLink(text) == .package(package))
    }

    @Test(arguments: [
        // The scheme and the action.
        "",
        "skillcask",
        "acme/review-tools",
        "https://add?package=acme/review-tools",
        "skillcask-poc://add?package=acme/review-tools",
        "skillcask:add?package=acme/review-tools",
        "skillcask:/add?package=acme/review-tools",
        "skillcask:///add?package=acme/review-tools",
        "skillcask://remove?package=acme/review-tools",
        "skillcask://address?package=acme/review-tools",
        "skillcask://?package=acme/review-tools",
        // Around the action.
        "skillcask://add/?package=acme/review-tools",
        "skillcask://add/acme/review-tools",
        "skillcask://add/now?package=acme/review-tools",
        "skillcask://add:443?package=acme/review-tools",
        "skillcask://user@add?package=acme/review-tools",
        "skillcask://user:secret@add?package=acme/review-tools",
        "skillcask://%61dd?package=acme/review-tools",
        // The parameters.
        "skillcask://add",
        "skillcask://add?",
        "skillcask://add?package",
        "skillcask://add?package=",
        "skillcask://add?name=acme/review-tools",
        "skillcask://add?Package=acme/review-tools",
        "skillcask://add?=acme/review-tools",
        "skillcask://add?package=acme/review-tools&package=acme/pdf-tools",
        "skillcask://add?package=acme/review-tools&scope=personal",
        "skillcask://add?scope=personal&package=acme/review-tools",
        "skillcask://add?&package=acme/review-tools",
        "skillcask://add?package=acme/review-tools&",
        "skillcask://add?package=acme/review-tools;scope=personal",
        "skillcask://add?package=acme/review-tools#top",
        "skillcask://add?package=acme/review-tools#",
        "skillcask://add?package=acme/review-tools?",
    ])
    func refusesAnyOtherShape(text: String) {
        #expect(AddLink(text) == .invalid)
    }

    @Test(arguments: [
        "review-tools",
        "acme/",
        "/review-tools",
        "acme/review-tools/extra",
        "acme%2Freview-tools%2Fextra",
        "acme//review-tools",
        "Acme/review-tools",
        "acme/review..tools",
        "-acme/review-tools",
        "acme/-review-tools",
        "--global",
        "acme/review-tools-",
        "../review-tools",
        // Sources and constraints.
        "github:acme/review-tools",
        "git:https://git.acme.example/acme/review-tools.git",
        "acme/review-tools@^1.0",
        "acme/review-tools%40main",
        // Escapes other than one for the slash.
        "acme%252Freview-tools",
        "acme%252freview-tools",
        "acme%2%2FFreview-tools",
        "acme%5Creview-tools",
        "acme/review%2Dtools",
        "acme/review-tools%00",
        "acme/review-tools%",
        "acme/review-tools%2",
        "acme/review-tools%20",
        "acme/review+tools",
        // Whitespace and control characters.
        " acme/review-tools",
        "acme/review-tools ",
        "acme/review tools",
        "acme/review-tools\n",
        "acme/review-tools\r\n",
        "acme/\treview-tools",
        "acme/review-tools\u{0}",
        "acme/review\u{7F}tools",
        // Look-alikes: Cyrillic a, fullwidth slash and digit, a combining accent, zero width space, right-to-left mark.
        "\u{430}cme/review-tools",
        "acme\u{FF0F}review-tools",
        "acme/review-tools\u{FF11}",
        "acme/revie\u{301}w-tools",
        "acme/review\u{200B}-tools",
        "acme/review-tools\u{200F}",
    ])
    func refusesWhatIsNotAPackageName(name: String) {
        #expect(AddLink("skillcask://add?package=\(name)") == .invalid)
    }

    @Test(arguments: [
        " skillcask://add?package=acme/review-tools",
        "skillcask://add?package=acme/review-tools ",
        "\nskillcask://add?package=acme/review-tools",
        // The Kelvin sign, which Swift compares equal to K.
        "s\u{212A}illcask://add?package=acme/review-tools",
        "skillcask://\u{430}dd?package=acme/review-tools",
        "skillcask\u{FF1A}//add?package=acme/review-tools",
    ])
    func refusesTextAroundTheLinkAndLookAlikesInIt(text: String) {
        #expect(AddLink(text) == .invalid)
    }

    @Test func readsTheSchemeItIsGivenAndNoOther() {
        #expect(
            AddLink("skillcask-poc://add?package=vendor/name", scheme: "skillcask-poc") == .package("vendor/name"))
        #expect(
            AddLink("Skillcask-PoC://add?package=vendor/name", scheme: "skillcask-poc") == .package("vendor/name"))
        #expect(AddLink("skillcask://add?package=vendor/name", scheme: "skillcask-poc") == .invalid)
    }

    @Test func readsUpToTheLengthCap() {
        let start = "skillcask://add?package=acme/"
        let longest = String(repeating: "a", count: AddLink.maximumLength - start.count)
        #expect(AddLink(start + longest) == .package("acme/" + longest))
        #expect(AddLink(start + longest + "a") == .invalid)
    }
}
