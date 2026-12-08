import AppKit
import WebKit

// Exercises the same local test documents used by the compatibility matrix.
// These are browser-engine selection checks; the production matrix measures AX + overlay.
let script = """
(() => {
  const nodes = [...document.querySelectorAll('p')];
  let passed = 0;
  for (const p of nodes) {
    const input = p.querySelector('textarea');
    const expected = input ? input.value : p.textContent;
    let selected = '';
    if (input) {
      input.focus();
      input.setSelectionRange(0, expected.length);
      selected = input.value.substring(input.selectionStart, input.selectionEnd);
    } else {
      const range = document.createRange();
      range.selectNodeContents(p);
      const selection = window.getSelection();
      selection.removeAllRanges();
      selection.addRange(range);
      selected = selection.toString();
    }
    if (expected === selected && /^XTools[A-F0-9]{8}[0-9]{2}$/.test(selected)) passed++;
  }
  return passed;
})()
"""

MainActor.assumeIsolated {
    let root = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
    let config = WKWebViewConfiguration()
    config.websiteDataStore = .nonPersistent()
    let app = NSApplication.shared
    app.setActivationPolicy(.prohibited)
    let web = WKWebView(frame: NSRect(x: 0,y: 0,width: 400,height: 260), configuration: config)
    let window = NSWindow(contentRect: NSRect(x: -8500,y: -8500,width: 400,height: 260), styleMask: [.borderless], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.alphaValue = 0
    window.ignoresMouseEvents = true
    window.contentView = web
    window.orderBack(nil)
    Task { @MainActor in
        for surface in [SelectionSurface.safariPage,.safariForm] {
            let sample = SelectionCompatibility.Sample(surface: surface, appVersion: "fixture")
            web.loadHTMLString(sample.content, baseURL: nil)
            let deadline = Date().addingTimeInterval(10)
            var completed = false
            while Date() < deadline {
                if !web.isLoading, let result = try? await web.evaluateJavaScript(script) as? Int, result == 20 {
                    completed = true; break
                }
                try? await Task.sleep(nanoseconds: 100_000_000)
            }
            guard completed else { print("FAIL: offscreen WebKit selection in " + surface.title); exit(1) }
            print("Offscreen WebKit " + surface.title + ": 20/20 DOM selections")
        }
        let chrome = SelectionCompatibility.Sample(surface: .chromePage, appVersion: "fixture")
        let action = "<script>document.documentElement.dataset.verified = " + script + ";</script>"
        let html = chrome.content.replacingOccurrences(of:"</html>", with:action + "</html>")
        try! html.write(to: root.appendingPathComponent("chrome.html"), atomically:true, encoding:.utf8)
        window.orderOut(nil)
        exit(0)
    }
    app.run()
}
