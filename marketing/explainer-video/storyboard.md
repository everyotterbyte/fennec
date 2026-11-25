# Fennec in-app explainer: storyboard

Status: agreed by Opus, Fable, Sol and Astra (four rounds) · 2026-11-06 · VO: `Marketing/Explainer Video/script.md` (in-app version)

## 1. Visual concept

**One voice, followed the whole way.** On one quiet Mac desktop, a single amber waveform (the viewer's voice) fans out to dozens of waiting models. The few that suit it write it down, the result is corrected, and it lands where the viewer was typing. The voice and its corrected text are kept together on that desktop. The finale pulls back to show Home's four-step diagram, built from parts the viewer has just watched. It is a product film, not a diagram or slides: no headline words, no characters, no cliché AI imagery such as brains, glowing networks, particles or robots.

- **Palette:** system colours. Light: white surfaces on #F2F2F7 fading to #EDE9E4. Dark: #1C1C1E on #000000 fading to #161412. Accent #9A5B25 / #E0A262 marks only the voice and Fennec's selections. accentSoft #F6E7D2 / #3B2B1A marks replaced words. Green appears only in ✓. Every state also changes shape (dashed → solid, ✓, strikethrough, underline), so colour is never the only signal.
- **Type:** SF Pro at the app's sizes. UI is rebuilt at 2.5 px per pt, so the 680 pt panel is 1,700 px and 22 pt review text is 55 px. Nothing under 13 pt carries meaning.
- **Motion:** the app's own timings: the panel opens in 180 ms from 98% scale and closes in 120 ms; states crossfade in 150 ms; re-layouts take 400–700 ms with no bounce. Camera moves are slow and eased, 2–5 s. The waveform scrolls at 20 bars/s with 3 pt bars, 2 pt gaps and 4 pt dots in silence. No whooshes, glows, glitches or 3D.
- **Sound:** a warm human VO at about 150 wpm, recorded before animation, never sped up. Felt piano and a warm pad at about 70 BPM, no percussion, 14 dB under the VO, lifting at "Yours." and resolving on "pays off". Sound effects: Fennec's real start/stop cues, key clicks, a soft paste. The demo speaker's voice is seen, never heard.
- **Format:** 16:9, 1920 × 1080, 60 fps (the 20 bars/s waveform judders at 30). About **1:28** including a 4 s end card; every timecode below is provisional and is conformed to the recorded VO.

## 2. Scenes

The only in-picture text is what is quoted below; captions are separate (§3). Model names, latencies, transcripts, the combined guess and the correction choices all come from one real take (§3, Truthful content); the sentences below are placeholders showing the shape it needs.

**1 · 0:00–0:05** · "Fennec is a dictation app that is deliberately overkill."
A plain text window with a steady caret. On "dictation app" Fennec's panel opens over it in Listening: the waveform, "Listening 0:01", the microphone name. On "overkill" the camera pulls back as 28 dashed, textless chips (the Waiting style, 7 × 4) fade in below, row by row over 600 ms. *Sound:* music in; start cue.

**2 · 0:05–0:11** · "It's for people who have tried and given up on dictation as a productivity boost."
Hard cut to the window, no panel. A grey generic mic button in the toolbar is clicked and a sentence arrives whole, as ordinary dictation leaves it: "Do you want to crab dinner on thirsty". No product or brand. On "given up" the word "crab" is selected. 2% push-in. *Sound:* one dull click; the music thins.

**3 · 0:11–0:18** · "If you have a disability that affects your speech, a speech impairment, or a strong accent…"
300 ms crossfade to the bare backdrop. One hero waveform crosses the centre at 56 pt, with slow bursts and long runs of flat dots that keep going. No labels, no faces and no second voice: the VO says "you", and no waveform is tied to a condition.

**4 · 0:18–0:22.5** · "or if dictation gets so much wrong that it's easier to type:"
The waveform slides away (500 ms) back to the window. "grab" is typed over "crab", then "thirsty" is double-clicked and "Thursday?" typed, at 4–5 characters a second (13 characters, about 3 s), finishing on "type". The line now reads "Do you want to grab dinner on Thursday?" *Sound:* key clicks.

**5 · 0:22.5–0:26** · "Fennec has already helped people like you."
The panel opens over the window in Listening. The voice runs through a 2 s flat-dot pause while the timer keeps counting, then a visible ⌃R key-cap press stops it. *Sound:* start cue, stop cue only on the press; the music returns.

**6 · 0:26–0:29** · "First, you read some phrases aloud."
Hard cut to a close crop of Setup's voice test: "Phrase 11 of 50" and the phrase on its opaque card ("Do you want to grab dinner on Thursday?", the line just typed), waveform beneath. A pause in flat dots, then the ↩ key cap presses and the take stops (stop cue). Nothing stops by itself.

**7 · 0:29–0:35.5** · "Fennec tests them on dozens of speech-to-text models and finds the few that understand you best."
The card shrinks into a 96 × 32 pt waveform tile above the returning 28 chips. On "dozens", 1 pt amber lines reach all 28 at once (40 ms stagger) and their borders turn solid. On "the few", four chips deep in the grid gain a ✓ and a 3 pt amber leading bar. Every chip except those four and the front row of seven dims to 40%; the front row stays at full strength (solid border, no ✓, no bar) until scene 8. No scores, bars or numbers. *Sound:* four soft ticks.

**8 · 0:35.5–0:39** · "Not the most popular ones. Yours."
On "most popular" the front row dims to 40% as well (no label names it). On "Yours." a 600 ms re-sort lifts the four to the front, where they become real chips with names as plain text and the Setup results' "★ Recommended" mark. The count and names come from the owner's real voice-test results (Setup recommends up to four); "four" and "fifth" throughout are provisional until those exist. The rest recede in parallax. *Sound:* first music lift.

**9 · 0:39–0:45** · "Then, every time you dictate, your words go to several of those models at once."
The window again, caret on a new line. The panel listens for 2 s; ⌃R press and stop cue on "words". 150 ms crossfade to Transcribing: the four chips in the panel's two-column grid with their "cloud" tags. 1 pt amber threads run from the waveform's last bars into all four together (300 ms); spinners become ✓ with the take's real latencies, 150 ms apart.

**10 · 0:45–0:52** · "Each makes different mistakes, so a small, fast, cheap AI compares their answers and writes the best version."
Push in. "What each model heard" opens: each model's full transcript under its name, differing words dotted-underlined (this view is the film's one deliberate departure from the UI; see §3), for example:
- "Can we move dinner with Maria to Thursday?"
- "Can we moved inner with Priya to Thursday?"
- "Can we move dinner with Priya to thirsty?"
- "Can you move dinner with Maya to Thursday?"

On "compares" one thin amber line sweeps down the four lines once (1.5 s). On "best version" one sentence writes itself left to right (400 ms) onto the opaque text surface: "Can we move dinner with Maria to Thursday?", with the build's real caption (for example "Combined · GPT-6 Luna") in 11 pt secondary. No columns, tallies or votes: the AI writes, it doesn't count, and its guess still contains one wrong word.

**11 · 0:52–0:58** · "You fix anything it got wrong, and the text lands wherever you're typing."
A crop of "Review your dictation": the 22 pt review field and, below, the choice list, with the caption band clear. "Maria" is double-clicked and the "Guess again ⇥" key cap pressed; numbered choices drop below with their sources ("⌘1 Priya", "⌘2 Maya"). Row 1 highlights and previews: "Maria" struck through, "Priya" on accentSoft. ⌘1 picks it. "Paste ↩" presses; the panel closes in 120 ms and the sentence lands at the caret. *Sound:* key presses, a soft paste; the music warms.

**12 · 0:58–1:05** · "Every recording and correction stays on your Mac: your voice, and what you meant to say."
A 4 s pull-back. The pasted line lifts into a tile: the take's frozen waveform on the left, the corrected sentence on the right. The waveform brightens on "your voice", the text on "what you meant to say". The tile glides 800 ms into the top row of the History list, its waveform half fading as it becomes a row (History rows show time, app, text, duration and status). Older rows beneath use the owner's voice-test phrases, never real dictations. No cloud, lock, upload arrow or privacy badge: the models already heard the audio in scene 9, and the VO says only what is kept.

**13 · 1:05–1:11** · "Over time, that can train a speech model of your own, one that learned from you."
Rows arrive one every 300 ms, slowing to a stop; no counter, no dates racing. A dashed amber path draws once (1.2 s stroke reveal; the dashes never march) from the list to a fifth chip that fades in beside the four: dashed border, "Your model", "fine-tuned" tag. It stays dashed, outside the active set, because the VO says "can". *Sound:* one unresolved sustained note.

**14 · 1:11–1:15** · "Next, a few quick questions, then your voice test."
On "a few quick questions", crossfade to a crop of the redesign's first Setup question, its default preselected and nothing clicked. On "then your voice test", crossfade to scene 6's voice-test card, reset to "Phrase 1 of 50" with Record ↩ waiting.

**15 · 1:15–1:24** · "The better Fennec knows your voice, the better it gets, and it keeps learning. The time you put in pays off."
A 5 s pull-back to the whole stage in one row: waveform tile, the four chips plus the dashed fifth, the review sentence, the pasted text. Home's card titles fade in above: "Speak", "Several models listen", "One best guess", "Check, then paste". On "keeps learning" Home's dashed arrow draws in 1.2 s from card 4 back to the still-dashed "Your model" chip in card 2, labelled "Every fix teaches Fennec your voice", and one tile travels it once. The four active chips don't change. On "pays off" everything holds and the waveform settles to flat dots. *Sound:* second lift, resolving.

**16 · 1:24–1:28** · end card, no VO
A 600 ms crossfade to the backdrop, then "Fennec" in SF Pro Display Semibold, accent, about 64 px, centred. The wordmark is the only logo; the app icon is left out because its artwork is the fox. Hold 3 s; Setup then shows Continue. *Sound:* music tail.

## 3. Accessibility and production notes

- **Captions:** verbatim, on by default, toggleable, never burned in. Author them as WebVTT and mux them into the movie as a selectable subtitle track (tx3g/mov_text), since AVPlayer doesn't load a sidecar .vtt for a local file; the player then draws them in the viewer's macOS caption style. At most two lines on an opaque backing. The bottom 20% of the frame carries no UI or meaningful text.
- **Player:** watching to the end, or finishing the equivalent slides, unlocks Continue; pause (Space), replay, volume, captions and the slides alternative always work by keyboard and VoiceOver. A descriptive transcript (including the correction and paste) ships with it.
- **No flashing:** the caret is steady; the fastest change is the 120 ms panel close. Run a Harding PSE check on every render.
- **Reduced motion:** a second render with the same audio and timing, chosen with `accessibilityDisplayShouldReduceMotion`. Camera moves, flights, the re-sort and morphs become 250–400 ms in-place crossfades; strokes appear whole; rows and chips appear at once. The waveform keeps its level animation in place but does not travel across the frame.
- **Light/dark:** one timeline, two palettes, four renders (appearance × motion), chosen at playback and never switched mid-film. Text at least 4.5:1, graphics at least 3:1. Check legibility at the real Setup player size.
- **Real UI vs abstract:** real UI (vector rebuilds of captures, or close crops) for the panel's Listening, Transcribing, Combining, Review and choice states; Setup's first question, voice test and Recommended mark; History; Home's card titles and arrow label. **Capture these from the redesigned app**, since the owner is redesigning it; crop or frame so no mascot appears, and if the mascot's space shows, match the redesign rather than inventing UI. Abstract vectors: the 28 waiting chips, the threads, the sweep line, the tile and the dashed path. **One deliberate departure:** scene 10's "What each model heard" is drawn tall enough for four full transcripts with dotted underlines, and the guess writes itself after them to dramatise Combining; the build shows a 100 pt scroll box of plain text once Review has the guess. **Redesign dependencies:** the first Setup question, the voice-test card and Recommended mark must come from the redesigned Setup.
- **Truthful content:** the owner records one consented dictation in the hero voice (slow, with real pauses) through Fennec. First capture the same speaker's completed voice-test results; their recommended models are the ones shown in scenes 7–15, and only those models are enabled for the take. The film uses that take's real chip names, latencies, transcripts, guess and choices. Re-dictate until the models disagree on two or more words and the guess keeps one error. The same take drives the waveform. Model names appear as text only, never vendor logos. No statistics, WER, scores, testimonials, faces, locks or privacy badges.
- **Delivery and order of work:** record VO, conform timecodes, animatic checked inside the real Setup window, animation, reduced-motion pass, captions, music last. Deliver HEVC with AAC at −16 LUFS and −1 dBTP, the WebVTT file, the transcript, matching slides and the layered project.
