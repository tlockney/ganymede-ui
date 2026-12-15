## 2026-12-15, iPhone API Reference review follow-ups (#1209)

Three low findings from the review of #1208.

- The third iOS root (an idiom that is neither pad nor phone) had no screen
  to push the reference onto, so Help and Settings › Help opened nothing. It
  now shows `APIReferenceSheet`, as a secondary scene's Help does.
- `WebViewStore` remembers whether the last park was for a reference covering
  the notebook screen. `WebView.updateUIView` calls `rehostIfUncovered()`:
  when the page is parked, nothing covers it, and a recorded host view exists
  (`phonePageShouldRehost`, unit tested), it goes back. Limit: the host is the
  weak view recorded before the cover. If SwiftUI freed it and nothing else
  records a new one, there is still nothing to put the page in.
- UI test: no `gan-probe-2` test was added. The ticking-cell tests
  (#1210, `testPhoneReferenceOverANotebookKeepsThePageWithoutReloading` and
  `testPhoneNotebookKeepsItsPageUnderAReferenceFromTheList`) replaced the
  probe approach and already prove the page keeps its JS state: only a page
  holding the run shows the later ticks, which autosaved output cannot.
