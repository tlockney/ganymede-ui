## 2026-12-07, automate the viewer dialog's Light/Dark check (#1202)

`e2e/variable-viewer.spec.ts` gains `opens a large array as a dialog over a
dimmed notebook, in Light and Dark`, for #1202's "Mac notebook tab: Open in
Modal on a large array…" line. In each color scheme it opens the 2,000-item
`ships` array and checks:

- the window's corner is the backdrop, semi-transparent (the notebook shows
  through, dimmed), and the dialog is opaque, in other colors in Dark than
  in Light;
- a text selection started in the Raw view and dragged out onto the
  backdrop leaves the dialog open;
- a click on the backdrop closes it.

The dialog's size, centering and phone layout stay in
`variable-modal.spec.ts`.

Found while writing it:

- The Table view's text can't be selected (`body` is `user-select: none`
  and the dialog doesn't turn it back on), so the drag starts in Raw, whose
  text can.
- In Chromium the selection is cleared once the drag reaches the backdrop;
  the dialog stays open either way, which is what the line asks.
- Raw shows cdp-kernel's ANSI color codes as text: already #1196.

Mutation checked: a backdrop that closes on mouseup instead of click fails
the drag step.
