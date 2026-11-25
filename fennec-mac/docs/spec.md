# Spec: Fennec, the macOS dictation app (Swift)

What the app does, screen by screen. The [style guide](style-guide.md) says
how it looks. Everything here is built except the
[Train your own model](#train-your-own-model) wizard.

## Goal

Fennec, named for the fox with the biggest ears, lets the speaker dictate
anywhere on the Mac: several models transcribe each take, an LLM combines
them into one best guess, the speaker corrects it, and the corrected text is pasted at the
cursor. Every dictation keeps its audio, what each model heard and the
corrected text, so it becomes training data, and each model's accuracy on
real dictation is tracked over time.

Similar apps: Wispr Flow, Superwhisper, OpenWhispr. The difference is that
this one runs many models per take, always shows the result for approval
before pasting, and treats the corrected text as ground truth.

The app is **standalone**. It has its own database, recordings and model
downloads in `~/Library/Application Support/Fennec`, and never reads or starts
[fennec-trainer](../../fennec-trainer/), the CLI
that trains a model of the speaker's voice. The two only exchange files in
documented formats: dictations going out for training, and fine-tuned models
coming in ([Exchange with fennec-trainer](#exchange-with-fennec-trainer)).

## Who it's for and design constraints

Fennec is for people existing dictation apps serve badly: people with
disabilities, speech impairments or heavy accents, and anyone who cares a lot
about accuracy. It is developed with one patient with muscular dystrophy
([core.md](../../core.md)). So:

- **One key does the main job.** The hotkey starts and stops listening. Return
  approves. Every action is also clickable.
- **No time pressure.** Listening never stops on silence and has no maximum
  length. Nothing is pasted, dismissed or approved by itself.
- **Mistakes are cheap.** Cancel keeps the audio. A correction can always be
  undone. Nothing is pasted until the speaker approves it.
- **Readable.** The suggested text is large and high-contrast. Status
  indicators use shape and text as well as colour.
- **Fatigue is real.** Correcting must take as little typing as possible:
  Tab to a marked word and pick another reading instead of retyping it.

## User stories

1. As the speaker, I want to press one shortcut anywhere on the Mac to start dictating and press it again to stop, without holding it down.
2. As the speaker, I want to see a moving waveform while I speak, so I know the microphone hears me.
3. As the speaker, I want to see which models have finished and which are still working, so I know what I'm waiting for.
4. As the speaker, I want the combined best guess shown for approval before anything is typed into my app.
5. As the speaker, I want the few words worth a look marked, so I can step through them and pick another reading or type the right word.
6. As the speaker, I want the approved text inserted where my cursor was, and the window to go away.
7. As the speaker, I want to cancel a dictation without anything being pasted.
8. As the speaker, I want every dictation's audio, each model's text, the LLM's guess and my corrected text saved for training.
9. As the speaker, I want to choose which models run, download local models, add API keys for cloud models and add my fine-tuned models.
10. As the speaker, I want to look back at past dictations and see what each model heard and its error rate against my corrected text.
11. As the speaker, I want each model's accuracy on my real dictation, compared fairly, so I can see which ones are worth running.
12. As the speaker, I want to export my dictations so fennec-trainer can train a model of my voice on them.
13. As a new user, I want Setup to show how Fennec works, take my key and find the models that hear me best with a voice test I can stop once it is sure.
14. As the speaker, I want Fennec to ask me only about the dictations that look wrong, one at a time, and never change my text by itself.
15. As the speaker, I want to see what is worth doing next, without it ever looking like a problem.

## The dictation flow

```
idle ──⌃R──▶ listening ──⌃R──▶ transcribing, then combining ──▶ review ──Return──▶ paste, dismiss
                 │                        │                            │
                Esc                 Esc / Don't wait                  Esc
                 ▼                        ▼                            ▼
             cancelled          (cancel, or combine now)           cancelled
```

1. **Hotkey (idle).** The app notes the frontmost app and its focused element,
   opens the panel and starts the microphone. The panel shows "Listening" only
   once the first audio arrives, so the speaker never talks into a microphone
   that isn't on yet.
2. **Listening.** Seated Ruby, listening, sits to the left of the live
   waveform, with the elapsed time. Ruby blinks, and its listening motion
   follows the microphone level ([style guide](style-guide.md#mascot));
   Reduce Motion keeps only pose changes and blinks. A quiet microphone shows
   in the waveform itself. Audio is written to disk as it arrives.
3. **Hotkey again.** The WAV is finished, pauses are cut and the processed
   audio goes to every enabled model.
4. **Transcribing, then combining**, in one view. One chip per enabled
   model, grouped Yours, On this Mac and Cloud: waiting, running, done (with
   latency) or failed (with a short reason). **Don't wait**, available once
   one model has finished, combines what has finished so far; models still
   running finish in the background and are stored, but don't change this
   dictation's guess. When every model has finished or failed, the
   transcripts go to the chosen LLM. If it fails (offline, refusal, no key),
   the review shows the consensus guess and says so.
5. **Review.** The suggested text, editable, with the cursor at the end.
   See [Review](#review).
6. **Approve (Return).** The panel closes, the original app is brought back,
   the text is pasted at its cursor, and the final text is stored.
7. **Cancel (Esc)** at any step closes the panel without pasting. The
   recording and any results are kept, marked cancelled, and never scored.

During review the hotkey does nothing, never a new dictation, so a stray
press can't lose a correction. Only one dictation is active at a time.

## Screens

Every screen follows the [style guide's principles](style-guide.md#principles).

### Menu bar

A menu bar icon whose shape shows the state: idle, listening, working, and a
badge only for a problem, something that stops or loses dictation: Setup
not finished, the microphone not allowed, the OpenRouter key rejected or out
of credit, or a recording to recover. Pasting not allowed is not a problem
here, since approval copies the text instead.
Suggestions never badge it. Its menu:

- **Start Dictation** ⌃R; while dictating, **Finish Dictation** ⌃R and
  **Cancel Dictation** Esc instead.
- **Copy Last Dictation** ⌃⌘C copies the newest final text, for a paste that
  went to the wrong place.
- When something is due, a short section: under **Needs you**, one item per
  problem that opens its fix (Finish Setup…, Allow the Microphone…,
  OpenRouter Didn't Accept Your Key…, OpenRouter Is Out of Credit…, Review a
  Recovered Recording…); otherwise under **Worth doing next**, Home's
  suggestion (Tune: Compare Models on Your Dictations…).
- **Open Fennec** (Home), **Dictations**, **Settings…** ⌘,, **Quit Fennec**
  ⌘Q.

No Dock icon (`LSUIElement`). The app icon (see the
[style guide](style-guide.md#app-icon)) shows in Finder, Spotlight
and permission prompts.

### Setup

A separate window, 880 × 720 pt, titled **Welcome to Fennec** for the
explainer and **Fennec Setup** after it. It opens on a fresh install and on
later launches until it is finished, where it was left. Closing it finishes
later. Once finished it never opens by itself; **Run setup again…** in
Settings › Fennec opens it at the explainer. Dictation is not offered until
Setup is finished; until then the menu offers **Finish Setup…**.

Every step has a title, a step bar (Key, Voice test, Your model), Back bottom
left and one default button bottom right. Return presses the default button
and ⌘[ goes back, wherever the focus is. The heading takes the focus when a
step opens, so VoiceOver reads it. Seated Ruby sits on the right of the Key,
introduction and Done steps, as a [watermark](style-guide.md#mascot).

0. **How Fennec works.** The animated explainer, a web page bundled from
   `Sources/Fennec/Explainer/`: eleven scenes from [core.md](../../core.md),
   with Replay, Back and Continue (or the arrow keys, Home and End). Its model
   names, speeds and ranking are marked as examples. The last scene's **Set
   up Fennec** starts the steps. Its web view stores no data, loads only the
   bundled files under a content security policy, and refuses every other
   request and navigation.
1. **Key.** "Add your OpenRouter key", with the one line "Enter an OpenRouter
   key with access to speech-to-text models and to Luna or Haiku." A secure
   field (shown from its first character when a long key is pasted), **Show**
   / **Hide** and **Paste** ⌘V. The key is checked with OpenRouter as soon as
   it changes, with free read-only requests (`GET /api/v1/key` and the models
   the key can use), and a newer check replaces an older one. The status
   line says one of: checking; the key works, with what is left on the key
   when it has a limit or budget (the smaller of its `limit_remaining` and
   its `effective_budget.remaining_usd`; a key can't read the account's
   balance, so with neither no amount is shown); OpenRouter didn't accept
   it; it can't use Luna or Haiku (allow one for the key on OpenRouter); it
   can't use any speech model; it has no credit left (what is left is zero
   or less); OpenRouter can't be reached. No response body or key is ever
   shown. The
   default button is **Continue** once the current key's check says it works,
   and **Check again** while a retry could help (no credit, no Luna or Haiku,
   no speech model, offline). A key that works keeps a combining model it can
   use: the saved choice if allowed, else Luna, else Haiku. The "?" says where to get a key
   (openrouter.ai/settings/keys), the voice test's estimated cost (from the
   duration prices of the models the key can use, for 20 phrases, with
   token-priced models named as extra), that a dictation costs a fraction of
   a cent, and that the key stays in the Keychain and
   goes only to OpenRouter. Speech models the key can't use are left out of
   the voice test.
2. **Voice test.** The bundled test set with a live
   ranking, so Fennec finds the models that hear this speaker best.
   - **Introduction:** "Take the voice test", three numbered points (read
     short phrases aloud, at your own pace; watch the speech models get
     ranked on your voice; stop when Fennec says you've recorded enough, with
     a "?" on breaks, retakes and the usual 15 to 25 phrases), the microphone
     pop-up, and **Start** (**Allow microphone…** first while it isn't
     allowed), with **Pick models myself…** beside it in the button row, which asks "Pick
     models without the voice test?" in a sheet whose default is **Take the
     voice test**; **Pick models myself** opens [Tune](#tune)'s Models to
     compare table as Pick your models, on Setup's step bar. After a break the title is "Continue the voice
     test", the aside counts the kept phrases, and "Recorded enough?" and the
     top 4 so far replace the points.
   - **Recording:** the title is "Phrase N" and the aside "N kept · 50 at
     most". On the left, the phrase card, Ruby (72 pt) beside the waveform, a
     state line, the buttons and the microphone pop-up. The buttons keep their
     places from state to state: ready, **Record** ↩ and **Skip** S;
     recording, **Done** ↩ and **Cancel** Esc; a recorded take, **Keep** ↩,
     **Record again** R and **Discard** Esc, with **Play** P on the state line. A very quiet take
     makes **Record again** the default, so a stray Return can't keep it.
     After keeping or discarding, **Undo** ⌘Z brings the take back. Recording
     again keeps the earlier take until the new one is done. **Take a break**
     ⌘B (in Back's place) returns to the introduction and keeps an open take
     for review. Under the buttons, the
     [scoring queue](style-guide.md#voice-test): one pill per kept phrase not
     yet in the ranking, oldest first, filling as the phrase's models answer,
     time out or fail, and leaving once the phrase is in the ranking. A
     phrase waiting for **Try again** keeps its pill, full.
   - **Live ranking**, on the right. "Recorded enough?" answers in one word
     (Not yet, Almost, Yes) above a bar with a mark at 10 scored phrases: the bar
     grows evenly to the mark, then follows how settled the top 4 is, never
     goes back (even when a new top 4 is no longer settled), and is full once
     it is settled. Below it, every speech model:
     the [top 4](#scoring) first, in the order Fennec picked them, then the
     rest by words heard right. Each row has its place, name (a long one wraps, never cut), a dot for the share of words heard right
     with a light band where it could still land, the figure, and a glyph
     (running while it transcribes the newest phrase, failed if it didn't
     answer, up or down when it moved). A line marks the top 4, with an ⓘ:
     Fennec picks the models that hear the most words between them, not the
     four best on their own, because models that make the same mistakes add
     nothing; so a model with a lower score can be in the top 4. Each kept
     phrase is sent at once, whatever is still out for earlier phrases: one
     queue of (phrase, model) requests, oldest phrase first, sent six at a
     time, each checked just before it goes (a phrase no longer kept, after
     Undo or Discard, or a dropped model is skipped; answers already saved
     stay). A model has 15 seconds on a phrase, retries included; past that
     it counts as not answering, its row shows failed, and the footer's
     trouble line isn't raised. A timeout on a phrase another model answered
     counts towards dropping: on the third the model is dropped for the rest
     of the session (a new round or quitting Fennec clears it), even if Undo
     later takes a phrase away. Nothing more is sent to it, it leaves the ranking and the Results
     choice, and its answers are kept; the last model left is never dropped.
     A phrase every model timed out on is OpenRouter out of reach: it waits
     for Try again, and nobody's count grows. Try again asks again what had
     failed when it was pressed; a request still in flight that fails later
     shows in the footer for another press. A phrase whose audio couldn't be
     prepared says so in the footer, and Try again prepares it again. The voice test's requests are its own: Tune's Pause
     never stops them, and Tune's spend never counts them.
     Scores, order and the bar take in a phrase, together, once every model
     has answered, timed out or failed for good on it, even before an earlier
     phrase, so the comparison is always on the same phrases. The
     scale's low end is the lowest score (or band end) rounded down to a ten,
     at most 80% and never below 50%, leaving out models that failed more than 10% of their
     requests (their rows keep the failed mark, and a score below the low end
     pins to the scale's left edge): it drops as soon as a score needs it and rises only once every
     counted score is 15 points clear, so the dots don't jump. The footer
     shows the money spent (what the answered requests cost), or the trouble
     in one calm line: how many models
     didn't answer (tried again; the list marks which), OpenRouter out of
     reach, the key rejected or out of credit, each said as such, with
     **Try again** ⌘R, always enabled; recording can go on meanwhile. A model that still fails after the request retries
     counts as hearing nothing on that phrase and shows failed, so one dead
     model never holds the ranking; an offline phrase waits for **Try again**.
     The list holds every cloud speech model the key can use and scrolls.
     VoiceOver hears one summary per phrase once every model
     is back, and nothing while a take records.
   - **That's enough** ⌘↩ is enabled from 10 scored phrases (every model
     answered or failed for good) and earns the done glyph
     once the top 4 is settled; with a take still open it first asks "Keep the
     take you just recorded?". It opens Results.
   - **Results:** "Fennec found your models" once settled, else "Your best
     models so far", with the phrase count. A table of every model, in the
     ranking's order, with the same ⓘ on Top 4: Use, Speech model, Lab, Top 4, Words heard right (with its band),
     Speed and Per minute. The top 4 are ticked. A line counts the models
     chosen, **Choose the top 4** ⌘T appears once the choice differs, and a
     warning counts phrases not scored yet (scored when Fennec can). Back is
     **Record more phrases**. **Use these models** turns on exactly the
     ticked cloud models and needs at least one.
3. **Your model.** "Train your own model?", two option cards: **Just start
   dictating** (recommended: corrected dictations become training data) and
   **Record training speech now** (160 sentences, about 30 minutes). A "?"
   says how training works. Recording opens
   [Record training speech](#record-training-speech) on Setup's step bar,
   then goes on to Done.
4. **Done.** "Press ⌃R anywhere to dictate", "Press it again to stop." Then
   pasting: allowed, or "Fennec can't paste at the cursor yet" with "Until
   then, paste with ⌘V." and **Open System Settings…** ⌘O, refreshed when
   Fennec becomes active again. Then "Fennec waits in the menu bar" with the
   icon. **Finish** closes Setup.

### Dictation panel

A floating panel centred on the screen of the frontmost window, about the
size of Spotlight, over full-screen apps, on every Space. It takes keyboard
focus while open and gives it back on close. It shows only the dictation:
Esc cancels in every state.

| State | Shows | Buttons |
|---|---|---|
| Listening | "Listening 0:12"; seated Ruby (104 pt, listening) beside the waveform. A quiet microphone shows in the waveform itself | **Cancel** Esc (the recording is kept in Dictations), **Done** ⌃R |
| Transcribing, then combining | "Transcribing…", then "Combining…". One chip per model, grouped Yours (on this Mac), On this Mac and Cloud; under them "GPT-6 Luna combines" with a waiting, then running, glyph | **Cancel** Esc, **Don't wait** ⌘D once a model has answered |
| Review | See [Review](#review) | **Cancel** Esc, **Paste** ↩ |
| Copied | "Copied. Press ⌘V where you want it.", the text | **Allow pasting…** ⌘,, **Close** ↩ |
| Problem | A warning glyph and one sentence, with what happened behind ⓘ; "Recording saved in Dictations" bottom left | Per problem, below |

Problems, each with **Close** Esc:

- **The microphone isn't allowed:** nothing was recorded. **Allow the
  microphone…** ↩.
- **This Mac is offline**, **OpenRouter didn't accept your key** or **Your
  OpenRouter credit has run out**, when a model on this Mac heard the speaker
  (for example Fennec v1): **Review what Fennec v1 heard** ↩ opens its text
  in review, uncombined, so the speaker can finish what they were writing;
  also **Try again** ⌘R, or **Replace the key…** ⌘K for a rejected key.
- **This Mac is offline** with no model on this Mac: **Try again** ↩.

These three show when every cloud model failed for one of them: no
connection, a rejected key (HTTP 401 or 403) or no credit (HTTP 402). Only a
missing connection counts as offline; a bad certificate or response is that
model's own failure. The text offered is from the most trusted model on this
Mac (the speaker's own first, then the fewest words wrong), stored as a
one-transcript consensus guess.

### Review

The status line says "N words worth a look", "Ready to paste" once none are
left, or the selected word in quotes, with an ⓘ for what the marks mean or
why this word is marked. The text is an editable field, following Text size,
that scrolls inside the panel and always stops on a whole line. Typing
replaces a selection, as anywhere.

**Marked words.** A word is marked only when it is worth a look:

- a **dotted underline** where the models split with no clear majority;
- a **double underline** on `accentSoft` where the LLM wrote a word no model
  heard, judged from the sentence (core.md's "Friday" for "fry up").

A word most models agree on is not marked, with one exception: when the LLM
fails and the text is the [consensus](#combining), a banner says "GPT-6 Luna
didn't answer. This is what most models agreed on." and every word the models
did not all agree on is marked; where they split evenly, the speaker's own
model's word is used.

**Walking the marks.** Tab, while the focus is in the text, selects the next
marked word and keeps the one it leaves; ⇧Tab goes back; ⌃Tab
moves the focus to the buttons, whose own Tab, arrows, Space and Return work
as usual. Clicking a mark selects it. A selected word opens its readings under
the text: **Keep "word"** ⇥ first, then each other reading with ⌘1–⌘9, each
with the models (or the LLM) behind it. The arrow keys highlight a reading
and preview it in the text; nothing changes until it is picked. **Paste** is
always the main button: Return pastes the text as shown, a previewed reading
included.

**What each model heard** ⌘E is a disclosure listing every model's
transcript with its differences from the text marked as in
[Error marks](style-guide.md#error-marks), with an ⓘ on how to read
them. Undo (⌘Z) steps back through edits and picked readings.

Every marked word, its kind and the readings offered are stored with the
final text, with its outcome: *kept* (Keep or Tab while it was selected),
*picked* (with the reading chosen and its sources) or *not looked at* (never
selected before Paste).

### Fennec window

One window, 1000 × 680 pt, with a sidebar of four sections: **Home** ⌘1,
**Dictations** ⌘2 (with a count of dictations to check), **Models** ⌘3 and
**Settings** ⌘4. **Open Fennec** opens Home and a recovered recording opens
Dictations › To check.

#### Home

Is it working, what's next, and how a dictation is made right now.

- **Head:** seated Ruby (72 pt, waiting) and "Fennec is ready" with "⌃R to
  dictate". With a problem the heading says it instead ("Fennec can't reach
  its models", "Fennec can't hear you yet") and the card below is that
  problem, with its fix as the primary button (**Replace the key…**, **Allow
  the microphone…**) and a second problem on one line under it.
- **Next:** at most one card. Before 20 dictations: "Next · Dictate as you
  normally would" with a "Dictations pasted 0 of 20" bar (copied dictations
  count too; training speech doesn't). Then "Worth doing
  next" with one suggestion and its wizard as the primary button, plus **Not
  now**, which postpones it: Tune until 20 more dictations are pasted, Train
  until 30 more minutes of speech for training, Turn on until another model
  is imported:
  - **Tune** when 20 dictations have been pasted since the last Tune (or
    Setup): "Find out which models hear your real dictations best", with the
    count, the models that haven't heard them, the time and the cost behind
    ⓘ. **Tune…**
  - **Train** when the speech for training reaches 30 minutes, or, after a
    model of your voice, when the new minutes reach as many as it learned
    from. **Train your own model…**
  - **Turn on** an imported model of your voice that isn't on.
  The same suggestion appears in the menu bar menu.
- **How your dictation is made:** three cards joined by chevrons. 1, "N
  models listen": the models in use with each one's words wrong (ⓘ: on which
  dictations) and Yours on the speaker's model, linking to Models. 2, "GPT-6
  Luna combines". 3, "You check, then paste", with
  [words you had to fix](#scoring) in the last 30 days in large type (ⓘ: over
  how many dictations, next to the best single model on the same ones),
  linking to Dictations. Paused models and an LLM that can't combine say so.
- **The loop:** "A model of your voice" (before one exists) or "The next
  version of your own model", with a bar of speech for training ("0 of 30
  min", or "New speech since Fennec v1 18 of 32 min") and **Train your own
  model…**. The ⓘ says every pasted dictation starts as For training, a model
  doesn't change by itself, and Fennec says when it is worth training.
- **Footer:** **How Fennec works** opens the explainer.

#### Dictations

Everything said, and the place to keep the corrected text right. A list and
its detail side by side.

- **List:** a search field and **All**, **To check** (with its count) and
  **Left out**. Each row: when and the app it went to, the duration, the
  final text, and the status (Pasted, Copied, Kept for training speech,
  Recovered, Failed when no model succeeded on an unreviewed recording,
  Cancelled) with the words fixed and its use; a dictation to check says To
  check instead. Recovered, failed and cancelled rows say what was kept. A
  line at the bottom counts all dictations and links the ones left out as a
  filter. Several rows can be selected.
- **Use.** Every dictation has one of two uses, named the same everywhere:
  **For training** (trained on, and scores the models) and **Left out**
  (neither, but kept). Pasted dictations start For training. ⌘L leaves
  the selection out, or puts it back For training when all of it is already
  left out. With several selected, one segmented control sets all of them,
  next to **Delete N…**.
- **Detail:** the time, app, duration and status with **Delete…** ⌘⌫; one
  player (**Play** Space, a position slider and the time) that plays the
  recording as recorded; **What you said** with **Edit the text** ⌘E;
  **Use this dictation**; **What each model heard**, starting with Fennec's
  guess, each with its errors marked against the final text and its words
  wrong; and **What you changed**: the marked words looked at and the readings
  picked. Editing says to play the recording and make the text match it word
  for word, offers **Start from Fennec's guess** ⌘G, and saves with ⌘↩ (a new
  final; the earlier text is kept) or cancels with Esc. A recovered, failed or
  cancelled recording offers **Run the models and review**, which reviews it in
  the panel, where approving copies the text. Training speech shows the
  sentence, with no guess and no models.
- **Delete…** asks "Delete this dictation?" (or "Delete 3 dictations?"):
  "This can't be undone. Folders you already exported are not touched."
  **Cancel** ↩ is the default and **Delete** ⌘D is destructive. It removes the
  audio files and every row about them; devices and exported folders are
  kept.
- **Empty:** Ruby and "Nothing dictated yet".

<a id="to-check"></a>**To check** is how past dictations are managed. A
dictation is flagged only when:

- the models agree with each other and share almost nothing with the pasted
  text: "Is this what you said?", "All 4 models heard something very
  different from your text.", with **Yes, it's right** ⌘↩, **Edit the text**
  ⌘E and **Leave it out** ⌘L. Heavy corrections are normal and never flag a
  dictation;
- a recording has no text yet: recovered after a crash ("This recording was
  never reviewed") or failed because no model answered ("No model answered",
  with why), with **Run the models and review** ⌘↩ and **Later** Esc.

The thresholds are constants in code. One question shows at a time, with
how many are left; answering opens the next. A flagged dictation is held out
of training and scoring until answered, and the speaker's text is never
replaced unless they choose to. Every shortcut that changes training data
needs ⌘. The list's use and To check shortcuts (⌘L, ⌘↩ on a question)
never fire while a text field has the focus; the text editor's own **Save**
⌘↩ and **Cancel** Esc do.

#### Models

Who listens, how well each hears this speaker, who combines, and the
speaker's own model, in one table.

- **Header:** **Import a trained model…**, **Train your own model…** and
  **Tune…** (primary once there are dictations). A rejected key shows as a
  problem card above the table, with **Replace the key…**.
- **Tools:** a search field over names and labs, and **Table** / **Chart**.
  Scores are on the speaker's dictations, over all time.
- **Table columns:** Use, Model, Lab, where it runs (Cloud, This Mac, Yours ·
  this Mac, or paused), Words wrong (the figure, a bar and how many
  dictations it heard, "early" under 30), Speed, and Per minute (or
  **Download · 3.1 GB**, or **Cancel** while downloading).
- **Rows:**
  - **Transcribing every dictation:** the models in use, compared on the same
    dictations ([Scoring](#scoring)).
  - **Then combined into one text:** the combining row, with a pop-up (GPT-6
    Luna, Claude Haiku 4.5), its lab, "Cloud · LLM", the words wrong of what
    the speaker gets, the time it adds and its price. **Edit its
    instructions…** opens the prompt editor (Save, Revert changes, Restore
    default). The ⓘ says that if the LLM fails Fennec uses the words most
    models agree on.
  - **More cloud models** and **Models on this Mac**, folded, each with its
    count and **Show N more**. Downloaded models sort first. A model this
    Mac can't run (too little memory or disk, or not Apple silicon) stays in
    the list, off, with "Can't run on this Mac" under its name.
  - The speaker's own model is a row like any other, marked Yours.
- **Details:** clicking a row opens its details under it: On your
  dictations, Learned from (for the speaker's model: minutes, date, base),
  Needs (disk and memory), From (lab, licence, source) and Price; for models
  on this Mac, **Remove the download…** (or **Remove this model…**).
  Readiness and errors are in the details too.
- **Chart:** words wrong against seconds to answer, one mark per model:
  circles for the models in use (compared on the same dictations), squares
  for the others (tried on other dictations, so not ranked against the
  circles; "early" under 30), and a diamond for the combined text at the time
  it reaches the speaker, labelled "Combined · what you get". Every mark is
  focusable with Tab and has an accessible name with its figures; an ⓘ says
  how to read it. It is a native chart.
- **New install:** while no dictation has been scored, the voice test's
  scores, with its phrase count.

Also in Models:

- **Downloads** keep progress, cancellation, removal and loading. Models
  remain installed when switched off.
- **Memory:** a single-model estimate above physical RAM blocks loading; a
  combined estimate above it only warns.
- **Removing the speaker's model** asks first and keeps its recordings and
  transcriptions.
- **Prices:** duration prices are starting per-minute rates; token-priced
  models show their input/output rates in details and are never labelled
  free.

#### Settings

One page, grouped:

- **Dictating:** Shortcut (a button showing it: click it, then press the new
  keys, or Esc to keep the old ones), Text size (S, M, L, XL, with a sample),
  Sounds.
- **Microphone:** the picker and its permission (**Allow the microphone…**).
- **Pasting:** Paste at the cursor, allowed or **Open System Settings…**,
  refreshed when Fennec becomes active again.
- **Keys** (ⓘ: kept in the Keychain, sent only to their own service; an
  OpenAI or Anthropic key calls that LLM directly): OpenRouter with its state
  and credit, **Replace…** and **Remove…**; OpenAI and Anthropic, optional,
  **Add a key…**.
- **Fennec:** Open Fennec when I log in; Your data (**Show in Finder**);
  Setup (**Run setup again…**, and
  **Watch "How Fennec works"**, which opens the explainer in its own window).

### Wizards

Tune, Record training speech and Train your own model are wizards in the
Setup window's size and style: the step bar, title and aside, Back (or
Cancel Esc on a first step) bottom left with ⌘[, and one default button
bottom right on Return. Each has one way in and one way out; a wizard can
open another and comes back to where it was. Closing the window keeps
everything, and the wizard opens again where it was. The voice test's
phrases are recorded only in [Setup](#setup).

#### Tune

Chooses the cloud speech models by sending past dictations to them, newest
first, and ranking them against the corrected text, as Setup's voice test
does with phrases. It opens from Home's suggestion, Models' **Tune…** or the
menu bar menu. Steps: Compare, Results.

A dictation is usable when it was pasted or copied and corrected (its final
is approved), is not Left out or To check, and is not training speech. Tune
needs 10 (`VoiceRanking.minimum`); a Tune compares 50 at most.

1. **Start:** "Tune your models", three numbered points (Fennec sends your
   past dictations to the cloud speech models, newest first; the models get
   ranked against the text you corrected; it stops by itself once your best
   models are clear, with a "?": most Tunes stop after 15 to 25 dictations
   and none goes past 50; you can keep dictating while it runs, and it waits
   while you do; Pause or closing keeps every answer). Under them, "Up to
   about $X · sent through OpenRouter" with an ⓘ (the most a Tune of 50
   could cost; a model isn't paid for again on a dictation it has heard;
   token-priced models can add a little; audio goes through OpenRouter to
   each model's lab), and "Comparing N models" under it when not all are
   chosen. **Choose the models to compare…** ⌘K sits in the button row
   beside **Start**, which sends nothing until pressed.
   - Key trouble shows Setup's status line with the fix as the default
     button: rejected (**Replace the key…** opens Settings at the key, and
     Tune checks the new key when it comes back), no credit or offline
     (**Check again**), and "Checking with OpenRouter…" meanwhile.
   - After a pause the title is "Continue tuning", the aside "N compared",
     and "Compared enough?" and "Your top 4 so far" (with the Top 4 ⓘ)
     replace the points; the cost reads "… more", and the models can no
     longer be changed. The button is **Continue**.
   - Fewer than 10 usable dictations: "Dictate a little more first", the
     count as "6 of 10" on a bar with a "?" (what counts; Home suggests Tune
     from 20), and **Done**.
2. **Models to compare:** a table of every cloud speech model the key can
   use (Compare, Speech model, Lab, Now, Per minute), the models in use on
   top, ticked and fixed ("In use", with an ⓘ: they are always compared),
   the rest in catalog order and ticked by default. The aside is the cost;
   a line counts the models chosen, with **Choose every model** ⌘A once one
   is unticked. **Done** needs one. Setup's **Pick models myself** opens
   the same table as "Pick your models" on Setup's step bar: nothing ticked,
   no Now column, and **Use these models** turns them on without comparing
   and goes on to Your model. The ticks are a draft until the default
   button and survive closing.
3. **Comparing:** on the left the dictation being compared (its date, time
   and app above its corrected text), Ruby and a state line; on the right
   Setup's live ranking for the chosen models only, with "Compared enough?"
   (one word, a bar with its mark at 10 that never goes back) and the Top 4
   ⓘ: the top 4 are the models Fennec would pick, and nothing changes
   until Use these models; the models in use start ahead, because the
   corrected text began as their guess, so a mistake you didn't catch
   counts for them. The aside is "N compared · M in all" (or "50 at most").
   It plays by itself: each dictation goes to every chosen model that has no
   result on it, scores move once all have answered, and the next is sent.
   When the top 4 is settled, at 50, or when the dictations run out it stops,
   says why ("Your top 4 is settled", "50 dictations compared", "Every
   dictation compared"), and opens Results by itself.
   - Requests: at most six at once and one per model, audio prepared once per recording, a model's result
     on the latest processed audio reused and never paid for again, each
     result committed as it arrives, the request timeouts and retry limits
     of the cloud providers, with no 15-second limit: no model times out or is
     dropped in Tune, and its left column has no scoring pills, since it
     sends one dictation at a time. Nothing is combined and no final or
     reference changes. While a dictation records, Tune waits.
   - A model that fails after its retries counts as hearing nothing on that
     dictation and the comparison goes on; the ranking's foot says "X didn't
     answer dictation N." with an ⓘ and **Try again** ⌘R. Offline, no
     credit and a rejected key stop it: the state line says so, the models
     wait, and the default button is **Try again** (⌘R) or **Replace the
     key…**.
   - **Pause** ⌘B (Back's place) or closing keeps every answer and returns
     to Start. **That's enough** ⌘↩ is on from 10 compared and earns the
     done glyph once settled.
   - VoiceOver hears one summary per dictation once every model is back, the
     trouble, and the stop.
4. **Results:** Setup's results table with a Now column: Use, Speech model,
   Lab, Top 4 (with its ⓘ), Now, words heard right (with the band), Speed,
   Per minute, in the ranking's order. The title is the finding: "Fennec
   found your models" (settled, a change), "Keep your current models"
   (settled, the top 4 is what is in use) or "Your best models so far" (not
   settled; the aside adds "Compared enough? Almost"). Settled, the top 4 are
   ticked; not settled, the models in use stay ticked and **Choose the top
   4** ⌘T takes the top 4. The line under the table counts the models
   chosen and says "Added X · Removed Y" or "No change · your current
   models stay". **Use these models** turns on exactly the ticked cloud
   models; with no change the only button is **Done** (Return or Esc);
   **Cancel** Esc closes and changes nothing. A model that didn't answer
   shows its glyph in the score cell and a line with **Try again** ⌘R.
   Back is **Compare more dictations**: it opens Continue tuning (the cost
   first) and goes on until the top 4 settles again on new dictations; it is
   off, with an ⓘ saying why, once every usable dictation or 50 are compared.

A Tune's results are scores on dictations like any other: Models' scores
and the chart include them. Using the models records the Tune's date for
Home's suggestion.

#### Record training speech

Records the 160 training sentences (about 30 minutes); nothing is sent to
any model. It opens from Train's first step or from Setup's Your model step,
keeps the opener's step bar (Train's at Export, Setup's at Your model), and
goes back to it.

- **Introduction:** "Record training speech", two numbered points (read 160
  sentences aloud, about 30 minutes; take a break whenever you like and
  Fennec keeps your place, with a "?": recording never stops on silence,
  nothing recorded here is sent to any model and it stays on this Mac until
  exported for training, That's enough stops early), the microphone pop-up
  and **Start** (**Allow microphone…** while it isn't allowed, with
  "Fennec can't use the microphone yet."). After a break the title is
  "Continue recording", the aside "N of 160 kept", the speech card replaces
  the points, and an open take says "Sentence N has a take to review".
  **Continue**.
- **Session:** Setup's recording screen: the title "Sentence N", the aside
  "N of 160 kept", the sentence card, Ruby beside the waveform, the state
  line, the buttons in fixed places and the microphone pop-up; on the right,
  the speech card. Ready: **Record** ↩, **Skip** S, **Previous** B.
  Recording: **Done** ↩, **Cancel** Esc. A take: **Keep** ↩, **Record
  again** R, **Discard** Esc, **Play** P. A very quiet take: **Record
  again** ↩, **Keep** K, **Discard** Esc. **Previous** opens the sentence
  before with its kept take ("Kept 0:06"): **Next** ↩, **Record again** R,
  **Previous** B, and **Remove** ⌘⌫, which acts at once. A new take over a
  kept one shows both ("Kept 0:06 · New 0:05", **Play kept** ⇧P, **Play
  new** P) and **Replace** ↩ (K when very quiet); Discard keeps the kept
  take. **Undo** ⌘Z brings back the take just kept, discarded or removed.
  Nothing advances or stops by itself; Keep goes to the next sentence (or,
  after Previous, back towards where it started), and after the last
  sentence to Finished. **Take a break** ⌘B returns to the introduction and
  keeps an open take for review. **That's enough** ⌘↩ goes back to the
  opener with what was kept, first asking "Keep the take you just
  recorded?" (**Keep it** ↩, **Discard it** ⌘⌫, Cancel Esc) when a take is
  open.
- **Finished:** "Recording finished", the speech card, Undo for the last
  take, **Previous** B, **Record the N skipped** ⌘R when some were skipped
  (walking only those), **Record another round…** ⌘N, and **Continue**.
- **Speech card:** the speech for training, drawn the same way here and on
  Train's first step: "Enough speech to train?" (or "Enough new speech to
  train?" with a model already imported) in one word, the count ("19 of 30
  min" up to the mark, plain minutes past it) and a bar with the mark at
  half, with a "?" on what counts.

While the session has the focus, or a take records, the dictation shortcut
controls the session instead of dictation; it never starts both.

The sentences are bundled as `training-set.json`: 160 sentences that don't
overlap the voice test's phrases. A
kept take is a recording with Training speech as its app and target bundle
ID `fennec.training-speech`. Keeping it adds a `training-sentence`
consolidation (no inputs) with the sentence and a final with that text
(outcome `copied`), approved and For training. Undo or Remove sets the take
aside as cancelled, keeping its audio, and deletes that final and
consolidation. It runs
no models, joins no accuracy set (not even Dictations), and counts in the
speech for training but not in the dictations. Dictations lists it with
status Kept; exports include it as a dictation with no transcriptions. A
take cut off by a crash is recovered as cancelled. A sentence is kept in
this round once it has more kept takes than the least-read sentence; once
every sentence has one, a new round starts (or **Record another round…**
starts one). Rounds are counted from the final texts, so a take edited in
Dictations no longer counts for its sentence.

#### Train your own model

This wizard is not built yet. Until it is, **Train your own model…** (Home's
suggestion and loop, Models and the menu) asks whether to **Export for
training…**, which writes the [export](#dictations-out) to a folder chosen in
a save panel, or **Record training speech…**, which opens
[Record training speech](#record-training-speech) in its own window on
Train's step bar. **Import a trained model…** in Models imports a package
chosen in an open panel.

Optional. Training happens outside the app: Fennec exports the speech, shows
the command that trains on it and imports the model it makes. It opens from
Home's suggestion, the loop on Home, Models or the menu bar menu. Steps:
Export, Train, Import.

1. **Export:** "Train your own model", the speech card and a "?" (training
   happens outside the app, with
   [fennec-trainer](../../fennec-trainer/) on a
   rented GPU; exporting changes nothing in Fennec). **Export…** opens a
   save panel, writes the [export](#dictations-out) to the folder chosen and
   opens the next step; a failure says why, with **Try again**. **Record
   training speech…** ⌘R, a plain button, opens
   [Record training speech](#record-training-speech) for more speech first.
2. **Train:** "Train your model", a **Base model** pop-up (Whisper
   large-v3-turbo, the default; Whisper large-v3; Voxtral Mini 3B) and the
   command, with the export's real path and a name filled in, and **Copy**
   ⌘C:

   ```sh
   uv run fennec-train whisper-large-v3-turbo '<export folder>' --name <name>
   ```

   The "?" links fennec-trainer, which trains and packages in that one
   command, and says what to expect: it prints the model's scores and the
   package's path when it finishes. **Continue** opens Import.
3. **Import:** "Add your model". Fennec finds the newest package in
   `~/fennec-trainer/fennec/` by itself and names it; with none there, or
   for another one, **Choose…** ⌘O opens an open panel. **Import** checks
   the package as [Fine-tuned models in](#fine-tuned-models-in) says, adds
   the speaker's model to Models, marked Yours, and offers to turn it on
   (**Turn it on** ↩ or **Done** Esc). A problem says why, with **Choose…**
   as the default.

Closing the window keeps the place; the wizard reopens at the step it was
on.

The speech for training is the minutes of approved dictations For training,
training speech included, rounded down. The minutes recorded before a
model's `created_at` are what it learned from; those after are new. Train is
due at 30 minutes, then whenever the new minutes reach as many as the newest
model learned from, so Fennec asks about every 30 minutes at first and less
often later. The thresholds (10 dictations to tune, 20 to suggest Tune, 30
minutes) are constants in code.

## Recording

- A native Core Audio input queue on the chosen device UID, opened at the hotkey and closed at
  stop. The orange microphone indicator shows only while recording. No
  pre-roll.
- Recorded at the device's native rate, mono, written as it arrives to a
  `.wav.tmp` file whose header is updated as blocks are written, then
  renamed when the take ends. A crash never loses what was already said.
- On launch, any leftover `.wav.tmp` is finalized and listed in Dictations
  as recovered, with no final text, to check.
- Each recording stores the microphone's Core Audio UID, name and transport,
  because microphones change results.
- Start/stop sound cues (on by default), kept out of the take
  ([style guide](style-guide.md#sound)).

**Pause cutting.** The processed copy cuts pauses (energy VAD with adaptive
floor and hysteresis, 200 ms padding, pauses over 1,100 ms cut to 700 ms), written as
a separate file; the raw recording is never changed. Models get the
processed audio as 16 kHz mono 16-bit WAV.

## Models

### Catalog

`Sources/Fennec/Resources/models.json`, bundled with the app, lists every
model it knows: id, name, kind (local or cloud), lab, source and the date it
was checked; for cloud models the provider, its model ID and the price; for
local ones the runtime, license, estimated RAM and a pinned download (URL,
bytes and SHA256). Versions of one model share a `family` (MAI-Transcribe 1.5 and 2 do;
a model's sizes, like Voxtral Mini and Small, don't); an entry without one is
its own. Adding a model with a known runtime or API shape is one entry.
Results keep the model ID they were made with: a model that leaves the
catalog keeps its past results and their names, and simply does not run.
Provider model IDs and prices
are checked against the provider's docs when an entry is written; prices and
links are snapshots, not live quotes.

The catalog has 44 entries:

- **28 cloud models**, all through OpenRouter with the one OpenRouter key:
  each calls `/api/v1/audio/transcriptions` with a base64 WAV and
  `language: en`, including models labelled Streaming upstream. 25 have
  duration prices (Microsoft's MAI rates are published per hour and
  converted to per minute); GPT-4o Transcribe, GPT-4o Mini Transcribe and
  Gemini 3.5 Transcribe have input and output token rates instead, are never
  labelled free or given a made-up per-minute rate, and are called out beside
  a duration estimate. A response's `usage.cost` takes precedence over both
  estimates.
- **15 local downloads:** Whisper large-v3 and large-v3-turbo with their
  q5_0 quantizations, Distil-Whisper large-v3.5 and Whisper small.en
  (whisper.cpp, Metal or CPU); Cohere Transcribe 2B, Parakeet TDT 0.6B v2 and v3, Canary 180M Flash,
  Moonshine tiny and base English and SenseVoice Small 2024 and 2025
  (sherpa-onnx, CPU, no NVIDIA GPU needed); and Voxtral Mini 3B 2507
  (transcribe.cpp). Quantized Whisper variants are separate entries because
  their disk and RAM needs differ.
- **Apple SpeechTranscriber**, built into macOS.

Models lists the cloud models and the local models from NVIDIA, Cohere,
OpenAI and Hugging Face (Whisper and Distil-Whisper); imported models always
show.

RAM figures are rough working-memory estimates, not measured peaks. A
single-model estimate above physical RAM blocks loading; the
combined estimate of the models turned on only warns. Disk preflight compares
available capacity with the single GGML file size or roughly three times
the archive size for download plus extraction. Archive estimates cannot
guarantee sufficient space; install errors are kept and staging is
cleaned. Capacity refreshes on opening Models, reactivating the app, starting
a download, and completing, cancelling or removing one.

### Running

- **Cloud** models run in parallel. Each result is stored as it arrives.
  Network errors, rate limits and 5xx errors are retried twice, after the
  provider's Retry-After hint when it gives one; a hint over 90 seconds
  fails at once.
- **Local** models run one at a time and stay loaded between dictations while
  enabled. Loading happens at launch and when a model is enabled, not at the
  hotkey; load time isn't counted in latency.
- A model failing never stops the others or the guess.

### Downloads

Downloads go to `models/` in the app's data folder, show progress, can be
cancelled, and are staged: a model is usable only after its SHA256 matches.
Removing a download deletes only the model files, never results.

### Fine-tuned models

fennec-trainer trains fine-tunes; the app imports them as model packages
([format](#fine-tuned-models-in)). An imported model appears in Models as its
own entry, marked Yours, scored separately from its base and only on
dictations recorded after its `created_at`. Import checks the format version,
that the runtime is one the app has, the base is in the catalog and every
file's SHA256, and refuses a name that already exists.

## Combining

The successful transcripts go to the chosen LLM with a versioned prompt
(`Sources/Fennec/Resources/prompts/consolidation-v2.md`, bundled with the
app). The version is stored with each guess. Each transcript is labelled with
its model and that model's running accuracy on dictation, in model ID order
(not the order they answered in, so a take always asks the same thing). A
dictation keeps the LLM it asked, even if Settings change while it answers.

**Edit its instructions…** in Models shows the exact system instructions
and allows editing them. Transcripts, model names and running word error rates are added
separately as the request input. Each save creates a new
`prompts/consolidation-custom-<UUID>.md` file in Fennec's data directory;
its version is stored with the guess. Earlier prompt files are kept, including
after restoring the bundled default. Empty prompts cannot be saved, and a
failed save leaves the active version unchanged.

| Option | Where it runs |
|---|---|
| GPT-6 Luna | OpenAI Responses API (`gpt-6-luna`, low reasoning effort, `store: false`) with an OpenAI key; otherwise OpenRouter (`openai/gpt-6-luna`) |
| Claude Haiku 4.5 | Anthropic Messages API (`claude-haiku-4-5`, `anthropic-version: 2026-10-21`) with an Anthropic key; otherwise OpenRouter (`anthropic/claude-haiku-4.5`) |
| Consensus | No LLM: the transcripts aligned word by word; each position takes the word most models have, and an even split takes the speaker's own model's word, or else the word of the model with the fewest words wrong on dictations. Always the fallback |

A saved direct key always takes precedence; a failing direct request falls
back to Consensus like any other failure, not to OpenRouter. The review
message names the route. Direct prices are the same per-token rates as
through OpenRouter. The default is GPT-6 Luna; a saved choice is kept.

**Marks.** After combining, each transcript is aligned word by word with the
guess. A guess word, or a place between two words where models add one, is
disputed unless more than half of the models that answered agree with the
guess there. A mark covers a whole phrase: neighbouring disputed words make
one mark ("fizzy oh" against "physio"), a word the guess leaves out marks the
two words around it ("do consent" against "do not consent"), and a mark with
a word the models left out takes in the word before it ("do not" against
"do"), so every reading reads right when picked. A mark is *LLM* where no
model has the guess's phrase, and *unsure* otherwise. With one transcript
(one model answered, or a model on this Mac's text reviewed uncombined)
nothing is marked. The readings offered for a mark are the distinct phrases
the models have there, each with the models behind it. With the consensus
fallback, every word the models did not all agree on is marked unsure, and
an even split takes the speaker's own model's word when there is one.

## Pasting

At the start of dictation, Fennec remembers the original app, window, focused
text element and its cursor/selection range when available. It requests the
application role (which initializes Chromium's web accessibility support) and
waits up to 500 ms for the focused field before opening the panel. On approval the
panel closes, the original app, window and text field regain focus, and the
saved cursor or selection is restored. Fennec waits up to one second for actual
keyboard focus instead of assuming activation has finished after a fixed delay.
It also allows up to 500 ms for a browser to confirm the restored selection.
The clipboard is saved, the approved text is put on it, ⌘V is posted only
after verifying the target, and the original clipboard is restored after a
short delay (unless the user has copied something else). The same path is used
for native, Electron (Claude) and web apps. If the original app has quit or its focused element
isn't a text field any more, the text is left on the clipboard and the
panel's Copied state says so. Pasting needs Accessibility
permission; without it the same clipboard fallback applies, and the panel's
Copied state offers direct pasting (**Allow pasting…**) in System Settings → Privacy & Security →
Device Control and Data Access (macOS 27; Accessibility on macOS 26).

## Permissions

- **Microphone**, asked on the voice test's introduction or on the first
  dictation or take.
- **Accessibility**, for pasting. Setup's Done step and Settings › Pasting
  provide a button to open System Settings; without access, approval copies
  the text.

The ⌃R hotkey is a registered global shortcut and needs no permission.

## Data

Everything lives in `~/Library/Application Support/Fennec`:

| Path | Holds |
|---|---|
| `fennec.db` | SQLite (the system library) |
| `recordings/<yyyy-mm-dd>/` | Raw and processed WAVs |
| `models/` | Downloaded and imported local models |
| `prompts/` | Combining prompts saved from **Edit its instructions…** |

Preferences are in `UserDefaults`, API keys in the Keychain. The database
stores paths relative to the data folder, so the folder can be backed up and
restored as one piece.

Tables (exact columns are in `Sources/FennecKit/Store.swift`):

- `devices`: Core Audio UID, name, manufacturer, transport.
- `recordings`: path, created_at, device, sample rate, duration, peak and RMS
  level, clipped, warnings, the target app's name and bundle id, status
  (`unreviewed`, `approved`, `cancelled`, `recovered`), its use (`training`,
  the default, or `left_out`), whether it is to check and why
  (`rewrote`, `recovered`, `failed`), and the error when no model answered.
- `processed_audio`: recording, path, params, duration.
- `transcriptions`: recording, processed audio, model id, params, status
  (`ok`, `error`, `unreachable` for the network or OpenRouter, `timeout` when
  the voice test stopped waiting), text, error, started_at, latency, cost,
  raw response.
- `consolidations`: recording, method, prompt version, input transcription
  ids, status, text, error, latency, cost, raw response.
- `finals`: recording, text, the consolidation shown, outcome (`pasted` or
  `copied`; a kept training sentence is `copied`), edits (a JSON list with each
  marked word: `kind` `unsure` or `llm`, the `word` and its `location` and
  `length` in the guess, the `sources` behind it, the `readings` offered with
  theirs, and the `outcome` `kept`, `picked` (with the `picked` reading) or
  `not looked at`; model sources are catalog IDs, the LLM its name),
  created_at.
- `corrections`: an older dictation's guess-again and say-it-again events
  (see [Older databases](#older-databases)); nothing new is written here.
- `accuracy_sets`: test sets recorded in Setup's voice test: set ID, name and
  manifest.
- `accuracy_items`: recording, set, source ID, exact reference and category.
  The set's manifest has `kind: "fennec-recorded-test-set"` and the
  phrases; each take's source ID is `<phrase ID>/<recording ID>` and its
  reference is the phrase `text`. A take is registered when it starts, so it
  never appears in Dictations or training exports (its use is `left_out`). A take recovered after a crash is not to check. Status `approved` marks the
  kept take; keeping another take of the phrase marks the earlier one
  `cancelled` (rejected). Cancelled, rejected and unreviewed takes keep their
  audio and are never scored. Set counts include only kept takes.

A dictation's history is only added to. Running a recording through the
models again adds rows; approving it again or editing the final text in
Dictations adds a final, and the newest final is the reference. Answering To
check or changing a use changes only the recording's use and flag. Two
things delete rows: **Delete…** in Dictations, which the speaker confirms,
and Undo or Remove of a kept training sentence, which deletes that take's
final and `training-sentence` consolidation and keeps its audio, cancelled.

<a id="older-databases"></a>**Older databases.** A database from an earlier
version gains each recording's use and To check flag: its for-training flag
maps yes to For training and no to Left out, voice test takes become Left
out, and unreviewed recoveries and dictations no model answered are to
check. A dictation stored as scoring-only is treated as Left out. It may
hold say-it-again clips (recordings that point to the dictation they correct) and guess-again and say-it-again events in
`corrections`: What you changed lists them, exports put the clips under
`respeaks`, Delete removes them with their dictation, and they are never
scored. An earlier install keeps its key, model choices, recorded phrases and
a saved Consensus choice; an unfinished earlier Setup starts again at the
explainer, and an enabled direct AssemblyAI, Mistral or ElevenLabs model
moves to its OpenRouter route.

## Scoring

- **Reference:** for Dictations, the recording's newest final; for a voice
  test's phrases, the exact phrase text in its set's manifest. Dictations
  without a final (cancelled, not yet reviewed) are never scored, nor are
  dictations Left out or still to check.
- **WER** (words wrong): lowercase, punctuation removed, whitespace collapsed.
  Unlike Whisper's English normalizer, number forms aren't merged: a model that
  writes "forty two" where the speaker approved "42" made an error, because
  it would have needed fixing.
- **Words you had to fix:** the WER of the guess shown in review against the
  final text, over the approved dictations in the period (pasted or copied,
  not Left out, not to check), next to the best single model on the same
  dictations.
- **Models table and chart:** the models in use are compared on the same
  dictations, only those where every one of them succeeded, and the count is
  shown. The speaker's own model is scored only on
  dictations recorded after its `created_at`, so the comparison set starts
  there when it is in use. The Combined row and the chart's diamond score the
  guess shown in review on that same set, and show unavailable when it has
  none. Every other model is scored on the dictations it has heard. Under 30
  dictations a score is marked early.
  Each model's latest successful transcription of the latest processed audio
  counts;
  a later failed attempt does not hide a success. With none, scores
  show as unavailable, not zero. fennec-trainer normalizes with Whisper's
  English normalizer, so its WER may differ from the app's.

- **Voice test ranking:** each cloud model's latest result on each kept
  take's latest processed audio (a later failure does not hide a success),
  over the phrases every model has answered. A failed request, or one past
  the voice test's 15 seconds, counts as hearing nothing; a model the voice
  test dropped after three timeouts is left out. Each model's score is its words heard right (100% − WER).
  The **top 4** are the models that hear the most words between them, as
  [core.md](../../core.md) asks, even when that ranks a model with a lower
  score above a better one. Candidates fail at most 10% of requests, whatever
  their score, and the top 4 never holds two versions of one model (one per
  catalog `family`), so it is always four models when four families have a
  candidate. The most accurate candidate comes first (ties: faster median,
  then ID); then, up to four, Fennec adds the candidate from a family not yet
  chosen that gets right the most normalized reference words that every
  chosen model missed (ties: higher score, then faster).
  The other models follow by score; scores equal to one decimal keep their
  earlier order. From 10 phrases, Fennec resamples the phrases
  400 times and picks the top 4 again on each: the top 4 is *settled* when
  the same four models are the top 4 on two phrases running and at least 90%
  of resamples pick them on both (a swap between models within 4 points
  counts as the same). It stays settled while those four stay the top 4; a
  new top 4 has to settle again. A model's band is where its score lands in 90%
  of resamples. "Almost" shows once the bar is at 80% or the current
  resample agrees.

Keep in mind that the speaker corrects starting from the LLM's guess, so an
error they miss counts in the guess's favour.

## Exchange with fennec-trainer

The only contracts between Fennec and
[fennec-trainer](../../fennec-trainer/). Both are
folders with a `manifest.json` carrying a `format` version.

### Fine-tuned models in

A `<name>.fennecmodel/` folder exported by fennec-trainer:

```json
{
  "format": 1,
  "name": "whisper-large-v3 v1",
  "base": "whisper-large-v3",
  "runtime": "whisper.cpp",
  "files": [{"path": "ggml-model.bin", "bytes": 3095033483, "sha256": "…"}],
  "trained_on": ["train-01"],
  "heldout_wer": 0.061,
  "created_at": "2026-10-14T18:02:00Z"
}
```

The weights are merged into a full model in the runtime's format. fennec-trainer
writes Whisper and Voxtral Mini 3B packages when `fennec-train` finishes training
([fine-tuning](../../fennec-trainer/docs/fine-tuning.md#export-for-fennec)). Voxtral packages use base
`mistralai/Voxtral-Mini-3B-2507`, runtime `transcribe.cpp`, and `model.gguf`.
Fennec bundles transcribe.cpp v0.4.1 as a pinned XCFramework with embedded
Metal, alongside whisper.cpp and Sherpa. Its cached session owns the model and
is freed on unload; the decoder cache grows to each utterance rather than
preallocating the model's maximum context. Input-limit or memory failures keep
the audio and report an error. Speech is never cut off or recording stopped on
silence. The same checksum/path validation and staged import apply to GGUF
packages. Checksumming drains Foundation's temporary buffers after each block
to avoid retaining the whole model while checking it.

`FENNEC_VOXTRAL_QA=<config.json> swift test --filter voxtralPackageTranscribesAndReleases`
accepts JSON keys `package` (absolute package directory), `audio` (array of
processed 16 kHz mono WAV paths), and `report` (external JSON destination). It
validates the real package, loads it through `LocalModels`, transcribes each
clip, records latency/RSS/physical footprint, and verifies unload. These
diagnostics do not write dictations or training data.

### Dictations out

Train your own model's **Export** writes a folder with the raw and processed
WAVs of all approved dictations For training (none still to check), and a
`manifest.json`. `respeaks` is empty except for an older dictation's
say-it-again clips ([Older databases](#older-databases)):

```json
{
  "format": 1,
  "exported_at": "…",
  "dictations": [{
    "id": "…", "created_at": "…",
    "audio": "audio/….wav", "processed_audio": "audio/….processed.wav",
    "final_text": "…", "device": {"uid": "…", "name": "…"},
    "transcriptions": [{"model": "…", "text": "…"}],
    "respeaks": [{"audio": "audio/….wav", "processed_audio": "audio/….processed.wav",
                  "selection": "…", "inserted": "…",
                  "transcriptions": [{"model": "…", "text": "…"}]}]
  }]
}
```

Exporting never changes the app's data.
`fennec-train <base> <export-folder> --name NAME` reads the export where it is,
trains on its corrected text and processed audio, and records the export's
manifest SHA256 with the adapter. Each export holds every approved
dictation, so the latest one is the whole dataset.

## Scenarios

End-to-end visual checks: a scenario drives the real debug app through a
user's path with XCUITest and leaves a video and a screenshot per step for
a person, or a model, to judge. They take over the screen, so they run on
demand, never in CI, and nothing compares pixels. They live in
`Scenarios/`: an Xcode project holding only a UI test target,
the scenarios, `run.sh` and the cassettes.

```sh
sh Scenarios/run.sh voice-test|dictation|training-speech --audio <folder> [--phrases N] [--speed 1] [--fault 402=audio/transcriptions] [--record]
```

`--record` calls OpenRouter for what the cassette doesn't have yet, with the
key in the `OPENROUTER_API_KEY` environment variable; without it a run only
replays.

`run.sh` builds the debug app (`sh build.sh debug`: `.build/FennecDebug.app`,
bundle identifier `app.fennec.dictation.debug`, so its preferences are its
own and are cleared before and after a run), runs the scenario and writes
`.build/scenarios/<time>-<scenario>/`: `video.mp4` (XCUITest's recording
of the screen, cropped to the largest window the steps screenshotted), one PNG per step, `steps.json`
(the options, the provider calls by kind, the models chosen on Results when
there are some, and each step's name, screenshot and offset in seconds into the video),
`cassette.log` and the redacted `xcodebuild.log`. The test data folder and the
full-screen result bundle are deleted. A default run takes about 37 MB, so
only the newest 10 runs are kept, along with any that have comments.

**voice-test** is the first-run voice test: a fresh launch, every scene of
the explainer, the key typed (and checked), the introduction, each phrase
ready, listening, recorded and kept (phrases 5 to 7 are read as quickly as a
speaker might, with Return and only their kept step, so phrases queue for
scoring), That's enough once it is enabled,
Results once every phrase is scored (the ticked models are recorded in
`steps.json`), and Use these models on to Your model. `--phrases` is
how many phrases are read before That's enough; it is at least 10, since
That's enough needs 10 scored phrases, and 50 reads the whole set.
`--audio` is a folder of WAVs, one per phrase in test-set order
(`01-p01.wav` …), each recording playing the next; recordings of a voice
stay outside the repository. When the ranking can't reach OpenRouter (offline, a
rejected key, no credit) the run stops on a `trouble` screenshot, and fails
unless a fault was asked for; a model that doesn't answer a phrase is part
of the run.

**dictation** is everyday use after Setup's quick path (the explainer and
key without screenshots, Pick models myself with MAI-Transcribe 2,
Universal-3.5 Pro, Scribe v2 and Whisper 1, Your model, Finish), with the
Fennec window in front. Each dictation starts from the menu bar menu and is
listening, transcribing, review and Paste, which copies, and Close; the first also
shows what each model heard. One dictation is cancelled while listening. Then the
window: Home, Dictations with a dictation's detail and editing, Models as a
table and a chart, and Settings to its end. `--phrases` is the number of
dictations, 3 by default.

**training-speech** is Record training speech from Setup's Your model: the
introduction, a kept take, one recorded again, one discarded, a skipped
sentence, Previous to a kept take, Remove and ⌘Z, a break and Continue, and
That's enough with a take open (Keep it), on to Finish. Nothing is
transcribed; its cassette holds only the key and model checks.

Debug builds only, none of it compiled into a release build
(`Sources/FennecKit/TestMode.swift`, `FileCapture` in `Recorder.swift`):

- `FENNEC_TEST_HOME`, an absolute path: the data folder. With it, keys live
  in memory (never the Keychain), the global shortcut is not registered,
  every other app is hidden (Finder may refuse), Paste only copies, to a
  clipboard of the app's own (never the general one), and
  the app refuses to start under the release bundle identifier.
- `FENNEC_TEST_AUDIO`: a folder of mono WAVs the microphone plays instead,
  one per recording in filename order, at real-time pace in 20 ms buffers,
  then silence (not written) until Done; it needs no microphone permission.
  Stopping early keeps what was heard.
- `FENNEC_CASSETTE` (a folder) and `FENNEC_CASSETTE_MODE`: a `URLProtocol` on
  the provider session, beneath `HTTP.send`'s retries. `record` calls
  OpenRouter for each request the cassette doesn't have and saves the
  response, its status and latency as `<hash>.json`, the hash being of the
  method, URL and body (JSON with sorted keys). It keeps only what Fennec
  reads (a key's limits, model IDs, a transcript and its usage) and never a
  request body, header or key; a combining answer keeps only its text,
  finish reason, usage and error message and code; a body that isn't JSON
  keeps nothing. A rate limit, server error or 200 carrying
  an error is not saved (logged `transient`), so the app's retry is what gets
  recorded (where the app doesn't retry, as for a 200 or a key check, the
  next recording does). Otherwise it replays with no network: a
  request with no recording fails as unreachable and is logged `unmatched`,
  and a replay the app stopped waiting for is logged `cancelled`.
  `FENNEC_CASSETTE_SPEED` scales the recorded latency (0 instant, 1 as
  recorded, 3 slow). The app measures that latency, so a speed other than 1
  can break ties in the ranking differently, and at 3 an answer recorded
  after 30 seconds passes the app's 90-second request timeout. `FENNEC_CASSETTE_FAULTS`, such as
  `402=audio/transcriptions,timeout=whisper-1`, answers calls whose URL or
  model contains the text with that status or a timeout.

**Review.** `python3 Scenarios/review.py [run-folder]` (the newest run
when omitted) serves the run on 127.0.0.1 and opens `review.html`: the
video, a timeline marked with every step, the step list and the comments.
A comment is pinned to a moment and may box an area of the frame; each
change is written at once to the run folder's `comments.json`: per comment
`n`, `time` (seconds into the video), the `step` on screen and its
`screenshot`, the `text` and the `box` (x, y, width and height as fractions
of the frame, or null). To act on a review, read each comment, its step's
screenshot and the frame at its time
(`ffmpeg -ss <time> -i video.mp4 -frames:v 1 frame.png`), then re-run the
scenario to check the fix.

The voice-test cassette holds OpenRouter's answers to the 50 test phrases;
the dictation cassette its transcriptions and combining.

## Acceptance criteria

Checked items were verified live on the built app. Unchecked ones still
need a live check on a real Mac, with the microphone, permissions, provider
keys or displays they name.

### Flow

- [ ] ⌃R opens the panel from any app, including full-screen apps, and "Listening" appears only after the first audio frame.
- [ ] With several monitors and Spaces, the panel opens centred on the screen of the frontmost window, and Return pastes into the original window.
- [ ] Unplugging the microphone or revoking its permission while listening keeps what was already recorded.
- [x] Listening never stops on silence; a 10-minute dictation completes.
- [ ] The waveform moves with speech within 100 ms and stays flat in silence; a quiet microphone shows in it.
- [ ] Each enabled model's chip, in its group, reaches done or failed; a failed model doesn't block the others or the guess.
- [ ] Don't wait produces a guess from the finished models; late results are still stored.
- [ ] With the LLM unreachable, the review shows the consensus guess, says so, and marks every word the models did not all agree on.
- [ ] Return pastes the reviewed text at the original cursor in TextEdit, Claude, Safari and Notes, and the previous clipboard comes back.
- [ ] When the original field is gone, the text is left on the clipboard and the panel says Copied.
- [ ] Esc at any step pastes nothing and keeps the recording, marked cancelled.
- [ ] During review the hotkey does nothing; no hotkey press closes the panel or discards the text.
- [ ] Offline, or with the key rejected or out of credit, a model on this Mac's text can be reviewed and pasted uncombined.

### Review

- [x] Typing over a selection replaces it.
- [ ] Only words where the models split with no clear majority (dotted) and words no model heard (double) are marked.
- [ ] Tab walks the marks while the focus is in the text, ⇧Tab goes back and ⌃Tab reaches the buttons; a selected mark lists Keep ⇥ and the other readings with ⌘1–⌘9 and their sources; arrows preview without changing the text; ⌘Z undoes a pick.
- [ ] Return always pastes the text as shown, a previewed reading included.
- [ ] Every mark, its readings and whether it was kept, picked (and which reading) or not looked at are stored with the final text and shown in Dictations' What you changed.

### Recording and data

- [x] Killing the app while listening leaves audio that the next launch recovers and lists in Dictations.
- [ ] The raw WAV is never modified; the processed copy follows [Pause cutting](#recording).
- [ ] Delete… in Dictations, after confirmation, removes the dictation's audio and all its rows, and it no longer appears in Dictations, scores or exports. Nothing else deletes a recording or transcription; only Undo or Remove of a kept training sentence deletes a final.
- [ ] The app works without fennec-trainer and its data.
- [ ] A database from an earlier version keeps every dictation; its for-training flag becomes For training or Left out, and a scoring-only dictation is Left out.

### Models and settings

- [x] Turning a model off stops it running on the next dictation; turning it on loads it before the next one.
- [x] A local model downloads with progress, can be cancelled, and is usable only after its checksum matches.
- [ ] A key entered in Setup or Settings is stored only in the Keychain, and the matching models become ready.
- [ ] Importing a valid model package adds a Yours row; a bad checksum, unknown base, unknown runtime or duplicate name is refused with the reason.
- [x] The memory warning appears when the enabled local models don't fit together.
- [ ] Models shows one table with the Lab column: in use, the combining row, then folded cloud and local groups; search matches names and labs; clicking a row opens its details.
- [ ] The models in use are compared on the same dictations with the count shown, the speaker's model only on dictations after its `created_at`, and scores under 30 dictations are marked early; table, chart and a hand-computed WER agree.
- [ ] Edit its instructions… saves a new prompt version used by the next dictation.
- [ ] Settings holds the shortcut, text size, sounds, microphone, pasting, keys, login, data and Setup, on one page.
- [ ] Open Fennec when I log in registers Fennec as a login item, and turning it off removes it.

### Setup

- [ ] A fresh install opens the explainer, then Key, Voice test, Your model and Done; closing it reopens where it was left; once finished it never opens by itself; Run setup again… opens it.
- [ ] Key checks as the key changes and tells apart works (with credit), rejected, no Luna or Haiku, no credit and offline, without showing the key or a response body; Continue needs a working key.
- [ ] The voice test never stops on silence or advances by itself; Record, Done, Keep, Record again, Discard, Skip, Play, Undo and Take a break work by key and click; a very quiet take records again on Return.
- [ ] Each kept phrase goes to every speech model the key can use; scores, order and Recorded enough? change together once every model has answered; That's enough is enabled from 10 scored phrases; a model that keeps failing counts as hearing nothing on that phrase instead of holding the ranking.
- [ ] Results tick the top 4 and Use these models turns on exactly the ticked cloud models; Pick models myself opens Tune's model table as Pick your models and goes on to Your model.
- [ ] Done shows the shortcut and the pasting permission with Open System Settings…, refreshed on return.

### Home, Dictations and suggestions

- [ ] Home shows the models in use, the combining model, words you had to fix and the speech for training; a problem shows as a problem card with its fix, a suggestion as Worth doing next with Not now, and never both alike.
- [ ] The menu bar badge shows only for problems; the menu shows Needs you or Worth doing next, Copy Last Dictation and the four destinations.
- [ ] Tune is suggested after 20 dictations since the last Tune; Train at 30 minutes For training, then when the new minutes match the newest model's.
- [ ] Every approved dictation appears in Dictations with one player, each model's text with errors marked against the final text, and its use.
- [ ] For training and Left out change exports and scores as named, for one dictation or several; ⌘L works outside text fields only.
- [ ] To check flags only dictations the models agree are different from the text, recovered recordings and failed ones; flagged ones are held out of training and scoring until answered; the text changes only when the speaker edits it.
- [ ] Editing a final text in Dictations adds a final that becomes the reference; earlier finals are kept.
- [ ] Cancelled dictations appear in Dictations but are never scored.

### Wizards

- [ ] Tune needs 10 usable dictations, shows the cost before Start and sends nothing until then; it compares only the chosen models (those in use always), never pays twice for a model on a dictation, goes on when one model fails, waits offline or without credit, stops by itself when settled, at 50 or when the dictations run out, and opens Results; Pause and closing keep every answer; Use these models turns on exactly the ticked cloud models, and Cancel changes nothing.
- [ ] Record training speech never stops on silence or advances by itself, resumes at the first sentence without a kept take in this round, Undo and Remove reject the take again, That's enough asks about an open take, and nothing is sent.
- [ ] A kept training sentence is an approved For-training recording whose final is the sentence, listed in Dictations as Training speech with status Kept, counted in the speech for training, exported, and absent from every score; no model runs on it.
- [ ] Train your own model exports a folder matching the format above, changing nothing in the app's data; its command runs as copied with the export's real path and the chosen base model; Import finds the newest package in `~/fennec-trainer/fennec/` by itself, adds the speaker's model and offers to turn it on; closing the window reopens it at the same step.

### Accessibility

- [ ] Every control is reachable with VoiceOver and the keyboard; status is never shown by colour alone.
- [ ] The suggestion and readings follow the Text size setting; the panel follows Reduce Motion, Reduce Transparency and Increase Contrast.
- [ ] Small secondary text has at least 4.5:1 contrast in light and dark.

## Out of scope

- Screen or app context sent to models.
- Streaming transcription while speaking.
- Training in the app.
- Local Qwen3-ASR and other Voxtral variants; transcribe.cpp runs only Voxtral Mini 3B 2507.
- iOS, sync between devices, voice commands.
