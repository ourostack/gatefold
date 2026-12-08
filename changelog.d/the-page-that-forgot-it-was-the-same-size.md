---
title: The Page That Forgot It Was the Same Size
kind: fix
try: On a busy iPad, turn a page and at once tap the bookmark, or close the book and open it again. Both should land on the page you were looking at.
---
Every time the page redrew itself, even when nothing about it had changed, Gatefold stopped trusting its own measurements of where you were and waited for the page to confirm them. On a busy iPad that could take seconds. In those seconds, saving your place, remembering it for Back, marking a bookmark and pulling to the next chapter in Scroll all fell back to the reader engine's guess, which can trail a page behind. Now Gatefold looks twice only when the page really changed size.
