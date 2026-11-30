---
title: A Tap Turns Without a Catch
kind: fix
try: Tap the right edge of a page a few times in a row, on the iPad and on the Duo. Then tap a link near the edge, long-press a word near the edge, and tap the edge again to let the selection go.
---
Tapping the edge of the page to turn it made the page's web view take the keyboard focus first, on every tap. That cost a moment on each turn before the page moved, about 840 ms over six turns in our iPad simulator tests and 700 ms in the Duo's. Now Gatefold catches a tap on the edge before the web view sees it, and the page turns straight away. A link near the edge still opens, a long press there still selects, a tap still lets a selection go, and VoiceOver works as before.
