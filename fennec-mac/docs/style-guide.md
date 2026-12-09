# Fennec style guide

How Fennec looks and talks. The [spec](spec.md) says what each screen does.
The tokens and shared components below are built in
`Sources/Fennec/DesignSystem.swift`; a debug build's `--gallery` renders them
([AGENTS.md](../AGENTS.md#code-map)).

Fennec is a native macOS 26 app. It uses system fonts, controls, colours and
materials everywhere. Its own touches are the amber accent, the fennec-head
icon and the way it talks. This guide covers only what differs from the
system defaults, and the rules that keep the app readable for its speaker.

## Principles

1. **Readable first.** The text being reviewed is the largest thing on
   screen and sits on an opaque surface, never directly on glass.
2. **Native.** If macOS has a control, colour or behaviour for something,
   use it. That keeps dark mode, Increase Contrast and VoiceOver working.
3. **Calm.** No countdowns and nothing that dismisses itself. Status controls
   do not blink or pulse. Ruby's natural blinks and attentive listening
   motion are the deliberate character-animation exception.
4. **Never colour alone.** Every status has a shape and a word. Colour only
   reinforces them.
5. **Warm, not loud.** One accent colour, used sparingly.
6. **Few words.** No explanatory small text under controls or headings. An
   explanation that isn't needed to use the screen goes behind an ⓘ (a "?"
   in Setup) that opens on hover, focus or click and closes on Esc.
7. **A problem never looks like a suggestion.** A problem stops or loses
   dictation: a failed or warning glyph, an alert role and its fix as the
   primary button. A
   suggestion is worth doing: a quiet card with "Worth doing next" and Not
   now, no glyph, no badge.

## Decisions

Chosen from a board of existing Mac apps (Superwhisper, Spokenly,
MacWhisper, Wispr Flow, Raycast, Alfred, Grammarly, macOS 26 Spotlight).

| # | Choice | Decision | After |
|---|---|---|---|
| 1 | Panel | Centred panel, about the size of Spotlight | Superwhisper, Spotlight |
| 2 | Material | Liquid Glass frame; text and choices on an opaque surface | macOS 26 Spotlight |
| 3 | Listening | Dense mirrored bars, flat dots in silence | Superwhisper |
| 4 | Key hints | Key caps inside the buttons | |
| 5 | Corrections | Marked words walked with Tab; readings picked with ⇥ (keep) and ⌘1–⌘9; the highlighted reading previews in the text | Alfred, Grammarly |
| 6 | Windows | One Fennec window: Home, Dictations, Models, Training (with the server sessions' cards), Fennec Service, Settings; wizards for Setup, Tune, the voice test in another language and Record training speech | Superwhisper, MacWhisper |
| 7 | Model list | One table: in use on top, the combining row, then folded cloud and local groups; Lab column; search | |
| 8 | Dictations | List and detail side by side | Raycast, MacWhisper |
| 9 | Look | Native macOS 26, light and dark | MacWhisper |
| 10 | Accent | Fennec amber | |
| 11 | Review text | SF Pro, 22 pt by default, with a Text size setting | |
| 12 | Menu bar icon | Fennec head | |

## Colour

Use the system's semantic colours for text, backgrounds and separators. They
already adapt to light, dark and Increase Contrast. Fennec defines only the
accent and the status tints below, in `Palette`.

| Token | Use | Light | Dark | Contrast |
|---|---|---|---|---|
| `accent` | Primary button, waveform, record dot, highlighted choice bar, links | `#9A5B25` | `#E0A262` | 5.4:1 on white; 7.7:1 on `#1C1C1E` |
| `onAccent` | Label on an accent fill | `#FFFFFF` | `#1C1208` | 5.4:1; 8.4:1 |
| `accent`, Increase Contrast | Same uses | `#7A4519` | `#F0BC86` | 7.8:1; 9.9:1 |
| `accentSoft` | Highlighted choice row, replaced words | `#F6E7D2` | `#3B2B1A` | Label text on it: 13.9:1; 12.5:1 |
| `success` | Done glyph | `#248A3D` | `#30D158` | Glyph only, at least 3:1 |
| `danger` | Failed glyph, destructive button text | `#D70015` | `#FF6961` | 5.4:1; 6.0:1 |
| `warning` | Warning glyph | `#B25000` | `#FFB340` | 5.2:1; 9.5:1 |
| `secondaryLabel` | Secondary text, meta lines, key caps | `#000000A6` (65%) | `#FFFFFFB3` (70%) | 6.5:1 on the window; Increase Contrast 85% |

The rest are system colours: `labelColor`, `separatorColor`,
`textBackgroundColor` (the opaque surface under the text being reviewed) and
`selectedTextBackgroundColor`. `secondaryLabel` replaces the system's
`secondaryLabelColor`, whose 50% black is about 4:1 on white, so 11 pt grey
text passes 4.5:1.

Rules:

- Status words stay in the label colour. Only the glyph next to them takes
  `success`, `danger` or `warning`.
- Never put accent-coloured text on `accentSoft` (only 4.4:1). Use the label
  colour there.
- The brand amber `#C98A4B` is 2.9:1 on white. Use it only in the app icon
  and on marketing, never for text or a meaningful graphic.
- Ratios were computed with the WCAG formula against white and `#1C1C1E`.
  Recheck them if a token changes.

## Type

SF Pro, the system font, throughout. Numbers that change or line up (timer,
latency, WER) use monospaced digits.

| Role | M (default) | S | L | XL |
|---|---|---|---|---|
| Suggestion text, line height 1.35 | 22 pt regular | 18 | 26 | 32 |
| Choice text | 17 pt regular | 15 | 20 | 24 |

Text size (Settings) changes only these two rows. Everything else
uses the system's sizes:

| Role | Style |
|---|---|
| Panel status ("Listening 0:12") | 15 pt semibold, monospaced digits |
| Window section title ("Models") | 22 pt semibold |
| Card title ("Worth doing next", To check question) | 17 pt semibold |
| Words you had to fix on Home | 32 pt semibold, monospaced digits |
| Model chip name, buttons, window body | 13 pt (system body) |
| Sources, tags, meta lines | 11 pt, secondary label colour |
| Key caps | 11 pt medium |

## Space and shape

- A 4-point grid: 4, 8, 12, 16, 24, 32.
- **Panel:**
  - 680 pt wide, 16 pt padding, 28 pt corner radius.
  - Horizontally centred on the screen of the frontmost window, with its top
    at 22% of the screen height, so it grows downward like Spotlight.
  - At most 70% of the screen tall. Choices scroll inside it.
- **Inner corners are concentric:** the text area is 12 pt (28 − 16), and
  chips and choice rows are 8 pt.
- **Buttons:** regular size only, never small or mini. 8 pt apart within a
  group, 24 pt between groups.
- **Chips:** two columns, 32 pt tall, 8 pt gap.
- **Choice rows:** 40 pt tall at M, growing with Text size.
- **Fennec window:** 1000 × 680 pt, at least 1000 × 600. Sidebar 200 pt,
  Dictations list 300 pt.
- **Setup and wizard windows:** 880 × 720 pt, with a step bar, the title,
  Back bottom left and one default button bottom right.

## Materials

- **Panel:** Liquid Glass (`glassEffect(.regular, in: .rect(cornerRadius: 28))`).
  The suggestion text and the choice list sit on `textBackgroundColor`, so
  their contrast never depends on the wallpaper. With Reduce Transparency on,
  macOS makes the glass opaque, and nothing else changes.
- **Fennec window:** a standard `NavigationSplitView`. The sidebar's glass
  comes from the system; the selected section is on `accentSoft`. Cards
  (Home's next card and three "how your dictation is made" cards, To check's
  question) sit on `textBackgroundColor` with the 12 pt radius. Settings
  uses one grouped form.

## Components

### Buttons with key caps

- **Layout:** the label, then its key cap, as in "Paste ↩".
- **Key cap:** 11 pt medium, 1 pt border, 4 pt radius, 0 × 4 pt padding, in
  the secondary label colour. Inside the primary button it takes the
  `onAccent` colour at 80% opacity.
- **Primary:** one per state (Paste, Done, Retry, Copy), using
  `.borderedProminent` with the accent. Every other button is `.bordered`.
- **Destructive:** Delete… is `.bordered` with `danger` text. It is never
  the default button.
- **Footer:**
  - A status bottom left when there is one ("Recording saved in
    Dictations").
  - Cancel or Close Esc and the primary button on the right.
  - At most three buttons.
- **Keys that change training data** need ⌘ (⌘L, ⌘↩). The list's use
  and To check keys never fire while a text field has the focus; an editor's
  own Save ⌘↩ and Cancel Esc do. A bare Return never answers To check.
- **Tooltips** repeat the shortcut.

### Model chips

- **Contents:** a glyph, the model name and a value. Chips are grouped
  under small headings: Yours, on this Mac; On this Mac; Cloud.
- **Glyphs:**

  | Status | Glyph | Colour |
  |---|---|---|
  | Waiting | `circle` | Secondary |
  | Running | Small system spinner | |
  | Done | `checkmark.circle.fill` | `success` |
  | Failed | `xmark.circle.fill` | `danger` |

  The value is the latency, or a short reason for a failure.
- **Border:** 1 pt `separatorColor`. A failed chip's border is `danger`, and
  a waiting chip's border is dashed.

### Waveform

- **Bars:** mirrored, 3 pt wide, 2 pt apart, fully rounded, in the accent
  colour.
- **Height:** follows the level, from a 4 pt dot at −60 dB or quieter to
  56 pt at 0 dB.
- **Movement:** scrolls right to left at 20 bars a second, one bar per 50 ms,
  so about 6.5 s are visible.
- **Reduce Motion:** the waveform keeps moving, because it is the feedback.

### Suggestion text

- **Field:** an opaque field with a 12 pt radius and 12 × 14 pt padding.
  Size follows Text size. Insertion point and selection are the system's.
- **Marked words:** an accent underline 5 pt below the text. Dotted, 3 pt,
  where the models split; double, 1.5 pt, on `accentSoft`, where no model
  heard the word. The shape carries the meaning, so it reads without colour.
- **Selected mark:** the word on `selectedTextBackgroundColor`; the readings
  open under the text.
- **Replaced words** (after a pick): `accentSoft` background with a 2 pt
  accent underline until the next edit.
- **Previewing a highlighted choice:** the old words show struck through in
  the secondary colour, with the new words on `accentSoft` right after them.
  Nothing changes until the choice is picked.

### Readings

- **Rows, for the selected mark:** first **Keep "word"** with ⇥, then each
  other reading with ⌘1 to ⌘9.
- **Row, left to right:**
  - The key cap.
  - The text, in the choice size.
  - The sources, 11 pt secondary, for example "Scribe v2 · Fennec v1", or
    the LLM.
- **Highlighted row:** set by the arrow keys or hover. It gets an
  `accentSoft` background and a 3 pt accent bar on the leading edge.
- **One list,** up to ten rows, with no section headers.

### Error marks

The shape carries the meaning, and colour may add `danger` or `success`:

| Error | Shown as |
|---|---|
| Wrong word | The heard word struck through in the secondary colour, then the right word in bold |
| Extra word | Struck through inside a dashed outline |
| Missing word | Bold inside a dashed outline |

Used in Dictations and in the panel's What each model heard.

### Next card

- **Suggestion:** 11 pt semibold uppercase secondary kicker ("Worth doing
  next", or "Next" before 20 dictations), a 17 pt semibold line, the wizard
  as the primary button and **Not now**, on the text background with a
  1.5 pt `accent` inner border. No glyph.
- **Problem:** the `danger` failed glyph, the 17 pt line and the fix as the
  primary button, with a 1.5 pt `danger` inner border and an alert role.

### To check

The question card has a 1.5 pt `warning` inner border, the warning glyph,
the 17 pt question with its ⓘ, and how many are left. In the list, a flagged
row says To check with the warning glyph instead of its status.

### Uses

For training and Left out are one segmented control, named the same
everywhere, with an ⓘ that explains both and their keys.

### Voice test

- **Recorded enough?** One word (Not yet, Almost, Yes, with the done glyph)
  above a 10 pt meter whose track has a mark at 10 phrases.
- **Ranking rows:** 30 pt tall, with the place, name, a 96 pt score plot
  (a dot for words heard right and a light band where it could land, in
  accent for the top 4), the figure and a status glyph. A line with "Top 4"
  and its ⓘ separates the top 4, which may include a lower score than a
  model below the line. Rows move with `duration-move` (450 ms ease-out);
  with Reduce Motion a row that changes place fades in where it now is.
- **Scoring queue:** under the take's buttons, in a spot of fixed height, a
  26 × 8 pt pill per phrase still being scored, oldest first, outlined in
  `secondaryLabel` (at least 3:1 on the window, stronger with Increase
  Contrast) and filled with the accent in steps, never a continuous
  animation; at most five, then "+N" in secondary text. A leaving pill's
  neighbours slide over, or fade into place with Reduce Motion. VoiceOver
  reads one element, "2 phrases being scored", never announced.

### Progress bars

Home's dictations and speech-for-training bars: a label, a count with
monospaced digits ("18 of 32 min") and an accent fill. No percentages
anywhere.

### Tables

- **Numbers:** right-aligned, with monospaced digits.
- **Words wrong bar:**
  - After the figure: 6 pt tall, accent on a `separator` track; the
    combined row's bar is the accent too, with its figure in bold.
  - Length is proportional to words wrong, full at 30% or more.
  - The figure is always shown, so the bar never stands alone. Then the
    count of dictations in secondary digits, and an outlined "early" tag
    under 30.
- **Lab:** its own column after the model's name, 11 pt secondary.
- **Rows:** 40 pt tall; a selected row is on `accentSoft` and opens its
  details under it.

### Menu bar icon

- **Image:** a monochrome template image, 22 × 16 pt, with a 1.25 pt stroke,
  drawn in code: Ruby v2's ears and face, traced from its artwork. The ears
  sit behind the face. macOS tints it for light, dark and a selected state.
- **States:**
  - Idle: outline.
  - Listening: filled.
  - Working: outline with three dots in place of the eyes.
  - Needs attention: outline with a small filled badge, bottom right, only
    for a problem, never for a suggestion.

### Mascot

**Ruby** (v3) is a sand fennec with clean outlines and pink fox ears, drawn
as vector parts that animate (`Sources/Fennec/Resources/Ruby/`).
`RubyPortrait` draws it in two artworks, head and shoulders and seated, in three states:

- **Listening:** attentive, following the microphone level; a pause relaxes
  it after 0.9 s.
- **Speaking** and **waiting:** when waiting, each ear turns out from its
  root on the crown and looks a little shorter as it turns; the seated Ruby
  breathes slowly and leans a little with its head.
- **Now and then:** Ruby blinks, sometimes twice, and flicks an ear.
- **Reduce Motion:** Ruby changes pose and only blinks.

Sizes: 104 pt seated in the panel, 72 pt on Home and in the voice test.
Behind a wizard step's words (Setup's Key, voice test introduction and Done;
Tune's start; Record training speech), Ruby is a watermark instead: seated,
ears up (the listening pose), still, at 15% opacity, three quarters of the
window's height, sitting on the rule above the buttons, behind the words,
with the right paw 90 pt from the window's right edge and the right ear
running past it. Ruby is decorative and hidden from
VoiceOver. Done and asleep poses are not drawn yet.

**Ruby v2,** the earlier mascot, is drawn only in the menu bar icon,
traced from its artwork: red fur, ivory markings, blue anime-style eyes, oversized ears and
a curled tail. Keep any character gender-neutral, with no lashes or blush,
less infant-like proportions and a calm expression. The UI accent stays
amber.

### App icon

`AppIcon.icon`, an Icon Composer icon: Ruby seated (`ruby-seated.svg`), ears
near the top and paws at the bottom edge, on a deep night-blue
gradient (`#243868` to `#0E1634`). The fox layer has no glass or
translucency, so the system adds only the Liquid Glass edge and shadow.
`build.sh` compiles it with `actool`.
The brand artwork, its generation prompts and tools are kept outside this
repo.

## Motion

| Moment | Animation |
|---|---|
| Panel opens | Fades in and scales up from 98%, 180 ms ease-out |
| Panel closes | Fades out, 120 ms |
| State change | Content crossfades, 150 ms. Height follows a spring with no bounce, about 250 ms |

The record dot stays steady. Status controls never pulse or blink. Ruby
blinks naturally every few seconds, sometimes twice, and moves as described
under [Mascot](#mascot). With Reduce Motion on, Ruby changes pose and only
blinks.
Other UI transitions use crossfades only, with no scaling or height animation.

## Sound

The start and stop cues are short (at most 150 ms) and soft. The start cue
rises and the stop cue falls. Start plays before the microphone opens and
stop after it closes, so neither ends up in the recording. They play at the
system volume and can be turned off in Settings.

## Words

- Sentence case. No exclamation marks. Never blame the speaker.
- Say what happened and what was kept: "None of the models could transcribe
  this. Your recording is saved."
- Buttons are verbs: Paste, Copy, Try again, Delete…. Add "…" when the
  button asks before acting or opens a wizard (Tune…).
- No percentages for certainty; one word says whether to keep going.
- The same thing has the same name everywhere: For training, Left out;
  Yours for the speaker's own model.
- Units are written 0:12, 1.8 s, 4.9% and 3.1 GB.
- Model names match the catalog exactly.

## Accessibility checklist

- Text has at least 4.5:1 contrast, and glyphs and graphics at least 3:1
  ([Colour](#colour)).
- Every status has a glyph and a word.
- **VoiceOver:**
  - A chip reads "AssemblyAI, cloud, done, 1.8 seconds".
  - A mark reads its word and why: "Friday, no model heard it".
  - A reading reads its key, its words and its sources.
  - Panel changes are announced: "Listening", "Transcribing with 8 models",
    "Suggestion ready".
  - The voice test speaks one summary per phrase, and nothing while a take
    records.
- **Keyboard:** an action used often has a key as well as its button;
  the rest can be a button alone, like the language control while
  listening. Every control stays reachable with Full Keyboard Access, and
  focus rings stay visible.
- **System settings:** Text size covers the suggestion and choices. Reduce
  Motion, Reduce Transparency and Increase Contrast are followed through
  system colours and the accent's high-contrast variant.
- Controls are regular size, so targets stay large for tired hands.

## Web

Fennec server's web page ([wireframes](../../planning/server/wireframes/))
follows the principles above, with these tokens and rules in place of the
system's.

### Tokens

CSS variables on `:root`. Dark values apply under
`prefers-color-scheme: dark`, and the Increase Contrast values under
`prefers-contrast: more`. A px is a pt.

| App | CSS variable | Light | Dark |
|---|---|---|---|
| `accent` | `--accent` | `#9A5B25` (more contrast `#7A4519`) | `#E0A262` (`#F0BC86`) |
| `onAccent` | `--on-accent` | `#FFFFFF` | `#1C1208` |
| `accentSoft` | `--accent-soft` | `#F6E7D2` | `#3B2B1A` |
| `success`, `danger`, `warning` | `--success`, `--danger`, `--warning` | as in [Colour](#colour) | as in Colour |
| `labelColor` | `--label` | black 85% | white 88% |
| `secondaryLabel` | `--secondary` | black 65% (85%) | white 70% (85%) |
| `tertiaryLabelColor` (control borders) | `--tertiary` | black 45% (60%), 3.3:1 | white 42% (60%), 3.9:1 |
| `separatorColor` | `--separator` | black 10% | white 13% |
| `windowBackgroundColor` | `--window` | `#F0F0F2` | `#262628` |
| `textBackgroundColor` (tables, cards, text) | `--surface` | `#FFFFFF` | `#1C1C1E` |
| keyboard focus | `--focus` | `#0064E1` | `#4C9BFF` |

Spacing is `--space-xs` to `--space-xxl` (4 to 32). The radii are
`--radius-keycap` 4, `--radius-chip` 8, `--radius-button` 10,
`--radius-field` 12 and `--radius-dialog` 16. The two Text size rows are
`--text-review` (22) and `--text-choice` (17); Settings' Text size changes
only those. The font is the system's (`-apple-system, system-ui`), with
`tabular-nums` wherever figures change or line up. Body text is 15, table
text 14, meta 13. Only key caps and kickers go smaller, to 11.

### Components

[shadcn/ui](https://ui.shadcn.com), restyled by mapping its variables to
these: `--primary` to `--accent`, `--background` to `--window`, `--card` and
`--popover` to `--surface`, `--border` to `--separator`, `--input` to
`--tertiary`, `--ring` to `--focus`, and `--radius` 10 px. Only dialogs and
popovers have shadows.

- **Button:** primary (one per view), secondary, destructive (danger text on
  a bordered button) and link. 36 px tall with the key cap inside, as in the
  app. A compact 32 px size is used only in toolbars and table rows.
- **Toggle group:** the segmented control (the review's state filter, Text
  size). **Toggle:** the flag filters; pressed shows a check glyph and an
  accent border, not only a fill.
- **Table:** the data table recipe (TanStack Table) with a virtualiser.
- **Dialog**, and **Alert dialog** for anything destructive.
- **Popover** for ⓘ; **Tooltip** only to repeat a shortcut.
- **Progress** as the app's bar; **Slider** for the player; **Checkbox**,
  **Input**.
- Not used: Toast (Sonner), Skeleton, Badge with colour only, Carousel.

### Density

The review table is the one exception to the app's sizes: rows are 32 px
with 14 px text on one line and a 28 px play button. Its current row is
`--accent-soft` with a 3 px accent bar on the leading edge. Everything else
keeps the wizard sizes: 36 px controls and rows of 48 px or more.

### Focus and keyboard

- Every action has a button; one used often also has a key, shown as a
  key cap, and the rest can do without. Keys that change
  training data need ⌘, and none fires while a text field has the focus,
  except that field's own Save ⌘↩ and Cancel Esc.
- Keyboard focus shows a 3 px `--focus` ring 2 px outside the control
  (`:focus-visible`). It is never removed.
- The review table is one tab stop: arrows move the current row
  (`aria-activedescendant`). Dialogs keep the focus inside them, and Esc
  closes them and returns the focus to where it was.
- Destructive buttons have no shortcut. They are reached with Tab, and the
  safe choice is the default.
- Status changes reach screen readers through polite live regions, never by
  moving the focus.

### Not allowed

- Toasts or anything else that dismisses itself, countdowns, and pulsing.
- Percentages for progress, and colour alone for any state.
- Explanatory small text under controls, placeholder text as the only label,
  and actions that appear only on hover.
- Fonts, scripts or images from other servers: the page makes no requests
  beyond its own server.
