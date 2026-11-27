# Fennec server: wireframes

Wireframes for the [PRD](../prd.md): the server's web page and the app's
**Train your own model** wizard, now server-only. They follow the app's
[style guide](../../../fennec-mac/docs/style-guide.md), including its new
**Web** section.

Each HTML file is self-contained (no network) and opens from `file://`.
`?state=<name>` picks a state and `?theme=dark` the dark look; a switcher sits
bottom right. `png/` has every state in light and dark, named
`<file>-<state>-<theme>.png`, rendered by headless Chrome at 1440 × 900
(the app at 880 × 752, title bar included). The sample is a session of 3,214
takes: mostly English, 41 in Bulgarian, some with errors the speaker never
corrected.

## Web

### Review (`review.html`), the heart

States: `arriving`, `review`, `edit`, `to-check`, `filtered`, `keys`.

A dense table of every take with the selected take beside it, as Dictations
is a list and its detail in the app. The take's text is the largest thing on
screen (22 px, the app's Text size).

- **Columns:** play, State, Flags, Text (one line), Length, Date. Every
  header sorts (`aria-sort`, arrow glyph). The default sort is **Flags**:
  To check first, then Second look strongest first, then the rest newest
  first, so the pile is on top without a separate mode.
- **States:** glyph and word: open circle To review, filled check Approved,
  circle with a bar Left out (R10).
- **Flags:** glyph and word, never colour alone: an eye for **Second look**,
  a globe for **Other language**, the app's warning triangle for **To check**
  with its reason, **Rewritten** or **Recovered** (R11, R12). Flags are
  advice: no flag blocks anything (R13). Other-language takes arrive left out;
  Approve puts one back. Their models' text shows without marks and words
  wrong shows "—", because the marks would cover every word.
- **Filters:** the state as a segmented control with counts, the two flags as
  toggles (pressed: soft fill, accent border and a check in place of the
  glyph), and a search field on `/`. Counts are for the whole session.
- **Progress:** "Looked at 130 of 212" with a bar, no percentage. The pile is
  what arrived To check or with Second look. An answer clears both flags, as
  R14 needs. The Review tab shows what is left (82).
- **One take after another:** ↓ and ↑ walk the rows; Space plays; ↩ edits;
  ⌘↩ approves and ⌘L leaves out, and both move to the next row. Rows never
  move under you: an answered row stays where it is until the sort or filter
  changes. The last answer stays in the footer with **Undo ⌘Z**. It never
  hides by itself.
- **Editing:** the text becomes a field in place, with the accent border the
  app's editor uses. Every model's text stays visible below, with the app's
  error marks against the text being typed and its words wrong. ⌥Space plays
  without leaving the field. ⌥1–⌥4 start from what that model heard (⌘Z in
  the field undoes it). **Save and approve ⌘↩** saves the new text, approves
  it and moves on. A fixed text has been looked at, so one key does all
  three. Esc cancels.
- **To check:** the app's question card ("Is this what you said?" with its
  sentence) sits above the player, with the app's buttons and keys: **Yes,
  it's right ⌘↩**, **Edit the text ↩**, **Leave it out ⌘L**. Either answer
  clears To check in the app (R11, R16).
- **Edited here:** a pencil before the text, named "Edited here" for
  VoiceOver (R15).
- **Arriving (R6):** the manifest comes first, so every row, its text and its
  flags exist from the start, and review can begin at once. A banner shows
  "Arriving from Fennec 1,906 of 3,214". A row whose audio isn't here yet
  shows a dashed circle in place of Play ("Not here yet").
- **A few thousand rows:** 32 px rows, one line each, rendered as a window
  over the list (virtualised). Sorting, filtering, search and counts run on
  the server with indexes, so the page only ever holds a few screens of rows.
  The footer says where you are ("Row 4 of 3,214"). Page Up/Down, Home and
  End jump.
- **Short sittings:** nothing times out and nothing counts down. The page
  reopens on the take you were on, with the same sort and filter, kept on the
  server with the session.

### Train (`train.html`)

States: `choose`, `running`, `cancel`, `results`, `over-limit`, `no-modal`.

- The approved takes and minutes that Go trains on are at the top (R18). The
  ⓘ says only approved takes count.
- **Choose:** a row per base model with a checkbox, the training time and
  "about $3 · at most $5". The total leads with **At most**, because that is
  what is reserved against the limit (R28, R29), with "about" under it. Next
  to it is this month's spend against the limit, then **Go ⌘↩**.
- **Over the limit:** Go is off, with a warning line ("This would pass your
  monthly limit of $50.") and **Change the limit…** (R29).
- **Runs:** after Go, the same place becomes one table: each run's state as a
  glyph and a word, Step N of M with loss on a bar while training (R20), and
  its cost so far. Runs go one at a time (R30): the next says Waiting.
  **Cancel…** asks first, with **Keep training** as the default (R20).
- **Scores side by side:** words wrong of the base model and of yours, on the
  same 152 held-out takes, in the same row (R18, R21). Figures come before
  their bars, as in Models. The best of yours is in bold with a star and the
  word Best. Whether each model is in Fennec yet is shown last.
- **Failed:** the reason is in the row ("Failed · ran out of time (3 h)"),
  with **Try again**. A run that ends `no_improvement` reads "No better than
  the base model" and has nothing to download.
- **Takes fixed:** once the first run starts, a lock line gives the date. The
  ⓘ says fixes made after it still go back to Fennec but don't change this
  session's models.
- **No Modal (R8):** Review works as usual. Train shows the takes and one
  card, **Add a Modal token…**, in place of Go.

### Settings (`settings.html`)

States: `no-token`, `connected`. One grouped form, like the app's Settings.

- **Training on Modal:** Token ID and secret, **Connect ↩**. Once connected:
  "Connected · training code 0.4.0 deployed", and only the token ID's tail
  (the secret is never shown again), with **Replace…** and **Remove…**. A
  "Worth doing next" card asks for a budget in Modal too (R31). It shows only
  once Modal is connected, so it never competes with Connect.
- **Spending:** the monthly limit in dollars, and this month's spend as a bar
  (R29).
- **Reading:** Text size S–XL, as in the app. It changes the take's text and
  the models' lines.
- **Deleting:** "After 3 days without activity", and **What deleting means**,
  the provider-by-provider page (R27).

### Session (`session.html`)

States: `open`, `finish`, `waiting`, `delete`, `deleting`, `deleted`.

- **Kept until Sat 28 Nov, 14:02:** a date, never a countdown, here and in
  the top bar of every page (R23). The ⓘ says it moves with every change.
- **Not in Fennec yet / In Fennec:** the changes made here (with how many
  were text, left out or approved) and each model. Fennec confirms each one
  (R16, R21).
- **Finish… (R22):** asks, and lists what deletion waits for: the changes
  (always) and a tick for each model not yet in Fennec. That tick is how
  "the chosen models" get chosen. Then **Waiting for Fennec to collect**.
- **Delete now… (R25):** always there, even after Finish. It asks, with
  **Cancel** as the default and counts of what Fennec hasn't collected.
- **Deleting (R26):** each part with its glyph: recordings, text and changes,
  everything on Modal. A part that has to be retried says "trying again".
- **Deleted:** the same list, all done. It says how to train again and links
  to what deleting means.

## App: Train your own model (`app-train-wizard.html`)

States: `connect`, `send`, `sending`, `handoff`, `collect`, `conflict`,
`expiring`, `done`.

Steps: **Connect, Send, Train, Collect**, in the existing wizard frame. The
earlier Export, Train, Import steps and their terminal command are gone. The
CLI keeps **Export for training…** and **Import a trained model…** in Models.

- **Connect (R1, R4):** once. The server address and the key (a secure field
  with Show and Paste ⌘V, as Setup's key). The "?" says the server prints both
  when it first starts. When the key works: "Connected. Modal is ready for
  training." (or "Training needs a Modal token on the server's Settings
  page."). An address that isn't HTTPS or this Mac fails with "Use an https://
  address, or a server on this Mac." Later visits skip this step.
- **Send (R6):** three numbered points, a "?" that says nothing goes to
  Modal until you train and that dictations no model answered stay here, and
  **Send ↩**. While sending: a bar with "1,906 of 3,214", **Pause ⌘B** in
  Back's place, and **Open the page ↩**, so review can start straight away.
  Closing the window or losing the server keeps the place; it picks up where
  it stopped. Offline: Setup's status line, "Your server can't be reached",
  with **Try again**.
- **Train:** the hand-off. **Open the page ↩** opens the browser with a
  one-time link (R3). A card shows what the server reports: sent, looked at,
  each run. **Collect ⌘]** goes on.
- **Collect (R16, R21):** fixes are pulled by themselves while Fennec runs,
  not only here, so this step shows a count. Takes changed in Fennec since
  sending are counted with **Choose… ⌘K**. Models are a table of name, words
  wrong before → yours, size, and a tick to download, with progress,
  **Cancel**, then Imported. **Finish… ↩** asks as the web's Finish does.
- **Which text is right? (R17):** one take at a time ("1 of 2"), with the
  player. The two texts are the app's Readings rows: **⇥** keeps Fennec's,
  **⌘1** takes the web's, the arrow keys move the highlight, and **Use
  this ↩** picks. Words that differ carry the replaced-word mark. **Edit the
  text ⌘E** edits by hand. **Later ⌘[** keeps Fennec's text and asks again
  next time. Nothing is overwritten silently.
- **Expiring (R23):** a warning card at the top of Collect ("Your server
  deletes this session on Saturday at 14:02", with what isn't in Fennec yet)
  and **Collect now ↩**. From 24 hours before, Home shows the same problem
  card and the menu bar icon its badge. The spec says where.
- **Done:** what was saved and imported, and "Your server deleted the
  session". **Turn on Voxtral Mini 3B ↩** or **Done Esc**.

### Native controls

| In the wireframe | In the app |
|---|---|
| Window, step bar, title, aside, rule, footer | `WizardWindow` (880 × 720 pt) |
| Address and key fields | `TextField`, `SecureField` (Show swaps to a `TextField`) |
| "?" | `InfoButton(help: true)`, a popover |
| Numbered points | `WizardPoint` |
| Status rows | `StatusLine` on a `textBackgroundColor` card, 12 pt radius |
| Sending bar, download bar | `ProgressBar`; linear `ProgressView` in a row |
| Models table | SwiftUI `Table` like `ResultsTable`, `Toggle(.checkbox)`, the words-wrong bar |
| Texts to choose from | Readings rows (`ChoiceRow`) |
| Player | Dictations' player: Play Space, a `Slider`, the time |
| Expiry card | The To check card: 1.5 pt `warning` border, warning glyph |
| Buttons and key caps | `FennecButtonStyle` at `.large`, `KeyCap` |
| Ruby | `RubyPortrait(seated:)`, the 15% watermark |

## Keys for review

No key acts while the search field has the focus. Keys that change training
data need ⌘, as in the app.

| Key | Does |
|---|---|
| ↓ ↑ (or J K) | Next and previous take |
| ⇧↓ ⇧↑ | Add to the selection; ⌘↩ and ⌘L then answer all of it |
| Space | Play or pause |
| ← → | Back or forward 2 s |
| ↩ | Edit the text |
| ⌘↩ | Approve (or "Yes, it's right"), then the next take |
| ⌘L | Leave out, then the next take |
| ⌘Z | Undo the last answer |
| / | Search |
| Page Up/Down, Home, End | Jump |
| ? | Keys |
| **In the text field** | |
| ⌥Space | Play or pause |
| ⌥1–⌥4 | Start from that model's text |
| ⌘↩ | Save and approve, then the next take |
| Esc | Cancel |

## Behind the ⓘ

- **Second look:** "Your text is the one most different from what the models
  heard, or the models disagreed and it was kept as it was. Often your text
  is right; models mishear. Play it to be sure."
- **Other language:** "The text, or what the models heard, isn't English.
  These takes start as left out. Approve puts one back for training."
- **Kept until:** "Your server deletes this session 3 days after the last
  change, collected or not. Anything you do here moves the date."
- **Takes fixed:** "Every model in this session is trained and scored on the
  same takes. Fixes you make now still go back to Fennec."
- **At most:** "The most these runs can cost. It's set aside from your
  monthly limit before they start, and what isn't used is given back. Runs go
  one at a time."

## Open questions

1. **Browser keys.** ⌘L is Chrome's and Safari's address-bar key. Pages can
   usually take it, but this needs checking in each browser. The fallback is
   ⌘⌫ for Leave out, which differs from the app.
2. **Go while takes are arriving.** The takes are fixed at the first Go, so
   Go should probably wait until every take has arrived, with "Waiting for
   N takes". The PRD doesn't say.
3. **After Finish.** Should the page become read-only? A change made after
   Finish would hold up deletion.
4. **The key for the app.** These wireframes assume the server prints its
   address and key on first start. Should Settings also show, replace or
   revoke it?
5. **Second look's size.** How many takes it flags, and whether "strongest
   first" should weigh length (a one-word take with one wrong word looks
   extreme).
6. **Slower playback.** Hearing a take at 0.75× may help with some voices.
   It isn't in the PRD, so it isn't drawn.
7. **Narrow windows.** Below about 1100 px the take could open over the
   table, with Esc back. Not drawn.
8. **Per-run time limits.** 2 h for Whisper large-v3-turbo, 3 h for Whisper
   large-v3 and 4 h for Voxtral Mini 3B are placeholders, as are the costs.
9. **Merging two texts.** In a conflict, should Edit the text start from the
   highlighted text (as drawn) or show both?
