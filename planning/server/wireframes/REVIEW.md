# Changes agreed in review

Opus and Astra reviewed the wireframes on 2026-11-25. Both said: build it
after changes. These are the changes, agreed by both reviewers and the
author. Where a wireframe and this list disagree, this list wins. The
renders were not redrawn.

## Review

1. **One pile, one name, one count.** The first filter segment is **Left to
   look at N**, and the page opens on it. It holds every take not yet
   answered in this session: To check takes and Second look takes, whatever
   their state. The Review tab's count, the segment and the progress bar
   all show this one number. "To review" as a separate count goes.
2. **Looked at is shown per row**, with a glyph and a word, apart from the
   state. A take reviewed in an earlier session has its own mark (R14).
3. **On a take that is already approved, the action reads "It's right ⌘↩"**,
   not Approve.
4. **After an answer, focus moves to the next take not yet looked at.** Rows
   never move under the user. At the end of the pile the page offers Undo
   and a way back to All. Training is available throughout.
5. **The disputed word is marked in the large text**, with what the models
   heard beside it ("Tuesday · 4 models"). The user can replay and replace
   that word without retyping the sentence. Each model's full reading stays
   available.
6. **Words wrong is a count of words** ("1 word"), not a percentage.
7. **Keys that change data ignore key repeat.** Undo goes back one step at a
   time, and a multi-row answer is one step. A bulk action names its scope
   on the button ("Leave out 12"). The focused row and a multi-row
   selection look different.
8. **Leave out is ⌘⌫**, with the table focused. ⌘L stays the browser's.
9. **Filters by date and by length** join the sorting (R9).
10. **Playback at 0.75×** as one toggle key beside 1×, remembered.
11. **Edit has Save as well as Save and approve.** The editor's playback
    and copy-from-model keys are a stated exception to the text-field rule,
    and never type characters into the field.
12. **Focus after Save, Cancel and Undo** returns to the row acted on.
13. **Narrow windows** (under about 1100 px, common at 150% zoom): the take
    opens full width over the table, and Esc returns to the same row and
    scroll position.

## Train

14. **Go waits until every take has arrived**, showing how many are missing;
    review works meanwhile.
15. **By Go, a line says how many takes are not looked at yet**, since the
    takes are fixed at the first Go.
16. **Try again after a failed run shows the cost first**, like Go (R28).
17. **Time limits and costs come from the server's enforced caps**, not
    placeholders.

## Session

18. **Finish's confirmation has no shortcut and focuses Cancel.** It names
    any model that will be lost and any run it stops.
19. **After Finish the page is read-only**, with collecting, **Reopen**
    (which cancels Finish) and Delete now still available. "Kept until"
    then shows what deletion waits for.
20. **An expired or used sign-in link** shows a page that says to open the
    session from Fennec again.

## Settings

21. The key shows only its ending, with **Replace…**, which revokes the old
    key and every browser sign-in, and shows the new key once.
22. The first version makes no OpenRouter calls (R32), so Settings asks only
    for the Modal budget.

## App wizard

23. In the conflict view, Tab moves between controls and Return chooses the
    highlighted text.
24. The models table fits its card, and one count of what is not yet in
    Fennec is shown, the same number the web page shows.
25. Sending shows its count once.
