import Foundation
import WebKit

/// Installs the pre-load `WKUserScript`s shared by every notebook web view
/// (`WebViewCoordinator.installPageScripts`), kept independent of `AppModel`
/// and `CrashReports` so unit tests can verify script installation in a real
/// `WKWebView` (#292).
enum PageScripts {
    @MainActor
    static func install(
        on view: WKWebView,
        loaded: URL?,
        place: Place,
        settings: PlaceSettings,
        extraScripts: [WKUserScript] = [],
        pyodideDefaults: UserDefaults = UITestHarness.defaults
    ) {
        let scripts = view.configuration.userContentController
        scripts.removeAllUserScripts()
        for script in extraScripts {
            scripts.addUserScript(script)
        }
        // The UI theme and appearance (#856), before the page loads.
        scripts.addUserScript(ThemeStore.shared.pageScript)
        // The code font (#354), before the page loads.
        scripts.addUserScript(CodeFont.pageScript)
        // Whether in-app Pyodide may fetch unbundled packages (#292, #294).
        scripts.addUserScript(PyodideSettings.pageScript(defaults: pyodideDefaults))
        #if DEBUG
        // UI tests: the seeded menu keys go where a person's live, the page's
        // storage, since the page's first sync resets what it has none for (#1169).
        if let script = UITestHarness.menuKeysPageScript() {
            scripts.addUserScript(script)
        }
        // DIAGNOSTIC (scratch, #1248): show the page's last keydowns to the UI test.
        if UITestHarness.isActive {
            let source = """
            (() => {
              const log = [];
              const show = () => {
                let el = document.getElementById('uitest-keylog');
                if (!el && document.body) {
                  el = document.createElement('div');
                  el.id = 'uitest-keylog';
                  el.setAttribute('role', 'note');
                  el.style.cssText = 'position:fixed;left:0;bottom:0;z-index:99999;font-size:9px;background:#ff0;color:#000;max-width:60vw;pointer-events:none';
                  document.body.appendChild(el);
                }
                if (el) el.textContent = 'keylog ' + log.join(' | ');
              };
              window.__uitestLog = (m) => { log.push(m); while (log.length > 12) log.shift(); show(); };
              const desc = (t) => t ? (t.tagName + '.' + String(t.className || '').slice(0, 20)) : '-';
              window.addEventListener('pointerdown', e => window.__uitestLog('P:' + desc(e.target)), true);
              window.addEventListener('focusin', e => window.__uitestLog('FI:' + desc(e.target)), true);
              window.addEventListener('focusout', e => window.__uitestLog('FO:' + desc(e.target)), true);
              window.addEventListener('keydown', e => {
                const t = e.target;
                log.push([e.key, e.code, e.keyCode, (e.metaKey?'M':'')+(e.altKey?'A':'')+(e.ctrlKey?'C':'')+(e.shiftKey?'S':''), t && t.tagName, t && t.className && String(t.className).slice(0,30), e.defaultPrevented].join(','));
                while (log.length > 12) log.shift();
                show();
              }, true);
              document.addEventListener('DOMContentLoaded', show);
            })();
            """
            scripts.addUserScript(WKUserScript(source: source, injectionTime: .atDocumentStart, forMainFrameOnly: true))
        }
        #endif
        // The person's name for the notebook rooms (#606): a machine's
        // window only when its remote's setting says so (#842).
        if let script = PersonName.pageScript(for: loaded, place: place, settings: settings) {
            scripts.addUserScript(script)
        }
    }
}
