import BrowserCore
import Foundation

// Keeps the text of a page the user is reading (`history.text`, hopper#490), once it has been open a few
// seconds. What is left out is decided here; PageTexts keeps and searches it.

extension Tab {
    private static let texts = DispatchQueue(label: "page texts", qos: .utility)

    func keepText() async {
        guard Settings.bool("history.text"), !isPrivate, !showsError, currentDriver == Person.id,
              let url = webView.url, ["http", "https"].contains(url.scheme ?? ""), let host = url.host()?.lowercased(),
              !notToKeep.contains(url.absoluteString), browser.content.siteValue(host, "text") as? String != "never" else { return }
        try? await Task.sleep(for: .seconds(4))
        guard webView.url == url, currentDriver == Person.id else { return }
        // The page's main part when it marks one, so its menus are not what a search finds.
        let text = try? await Drive.call(self, """
            if ([...document.querySelectorAll('input[type=password]')].some((e) => e.getClientRects().length)) return '';
            const main = document.querySelector('main, [role=main]'), said = main ? main.innerText : '';
            return (said.length > 200 ? said : document.body ? document.body.innerText : '').slice(0, most);
            """, ["most": PageTexts.longest]) as? String
        guard let text, !text.isEmpty, webView.url == url else { return }
        let title = webView.title ?? ""
        Tab.texts.async { try? PageTexts().keep(url: url.absoluteString, title: title, text: text) }
    }
}
