import Foundation
import Testing
@testable import OhMyTweetDeckCore

@Suite struct ComposedImageTests {
    let file = URL(fileURLWithPath: "/tmp/a.png")

    func draft(_ typed: String, file: URL? = nil) -> PostDraft {
        PostDraft(text: "hi", typedImageAddress: typed, attachment: file, targets: [.threads])
    }

    @Test(arguments: ["https://e.com/a.jpg", "http://e.com/a.jpg", "not an address", ""])
    func attachedFileReplacesTheTypedAddress(typed: String) {
        let draft = draft(typed, file: file)
        #expect(draft.attachment == file)
        #expect(draft.imageURL == nil)
        for service in [Service.x, .threads, .instagram] { #expect(DraftValidator.problems(draft, for: service) == []) }
        #expect(DraftValidator.problems(draft, for: .threads, canUpload: false) == [.imageStorageMissing])
    }

    @Test(arguments: [
        ("\nhttps://e.com/a.jpg\r\n", "https://e.com/a.jpg"),
        ("https://e.com/a\n/b.jpg", "https://e.com/a/b.jpg"),
        ("\u{FEFF}https://e.com/a.jpg\u{200B}", "https://e.com/a.jpg"),
        ("\"https://e.com/a.jpg\"", "https://e.com/a.jpg"),
        ("< https://e.com/a.jpg >", "https://e.com/a.jpg"),
        ("\u{201C}<https://e.com/a.jpg>\u{201D}", "https://e.com/a.jpg"),
        ("https://e.com/a_(1).jpg", "https://e.com/a_(1).jpg"),
        ("https://e.com/my photo.jpg", "https://e.com/my%20photo.jpg"),
        ("https://e.com/my%20trip/day 1.jpg", "https://e.com/my%20trip/day%201.jpg"),
        ("https://e.com/a.jpg?sig=a%2Bb%3D&n=한", "https://e.com/a.jpg?sig=a%2Bb%3D&n=%ED%95%9C"),
        ("https://e.com/100%.jpg", "https://e.com/100%25.jpg"),
        ("https://e.com/a[1].jpg#x#y", "https://e.com/a%5B1%5D.jpg#x%23y"),
        ("https://bücher.example/a%20b ü.jpg", "https://xn--bcher-kva.example/a%20b%20%C3%BC.jpg"),
        ("https://e.com/fetch?u=https://f.com/b.jpg", "https://e.com/fetch?u=https://f.com/b.jpg"),
        ("https://[2001:db8::1]:8443/a.jpg", "https://[2001:db8::1]:8443/a.jpg"),
    ])
    func typedAddressArrivesAsMeant(typed: String, url: String) {
        #expect(ImageAddress(typed: typed) == .url(URL(string: url)!))
        #expect(draft(typed).imageURL?.absoluteString == url)
    }

    @Test(arguments: ["https://", "https:///a.jpg", "https://bad host/a.jpg", "https://e.com:port/a.jpg",
                      "https://e.com/a.jpg\nhttps://e.com/b.jpg"])
    func unreadableAddressStopsThePost(typed: String) {
        #expect(ImageAddress(typed: typed) == .unreadable)
        for service in [Service.x, .threads, .instagram] {
            #expect(DraftValidator.problems(draft(typed), for: service) == [.imageAddressUnreadable])
        }
    }

    @Test(arguments: ["", " \n", "\"\""])
    func blankAddressIsNoImage(typed: String) {
        #expect(ImageAddress(typed: typed) == .none)
        #expect(DraftValidator.problems(draft(typed), for: .threads) == [])
        #expect(DraftValidator.problems(draft(typed), for: .instagram) == [.imageRequired])
    }

    @Test(arguments: ["http://e.com/a.jpg", "e.com/a.jpg", "file:///tmp/a.jpg"])
    func addressThatIsNotHTTPSKeepsItsReason(typed: String) {
        #expect(DraftValidator.problems(draft(typed), for: .threads) == [.imageMustBeHTTPS])
    }
}
