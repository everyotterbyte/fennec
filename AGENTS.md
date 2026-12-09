# AGENTS.md

Guidance for coding agents working in the Fennec repository: what connects
its projects, and the material that belongs to no single project.

Read [core.md](core.md) first. It is the core truth and wins over every
project's docs; where work would contradict it, stop and ask. Never change
core.md, not even to fix a typo, unless the owner expressly asks for that
change; otherwise only the owner edits it, by hand.

## Projects

| Folder | What it is | Its guide |
| --- | --- | --- |
| `fennec-mac/` | The macOS dictation app (Swift) | [fennec-mac/AGENTS.md](fennec-mac/AGENTS.md) |
| `fennec-trainer/` | The CLI that trains a model of the user's voice (Python) | [fennec-trainer/AGENTS.md](fennec-trainer/AGENTS.md) |
| `fennec-server/` | The self-hosted server and web page for reviewing dictations and training (TypeScript, Docker) | [fennec-server/AGENTS.md](fennec-server/AGENTS.md) |

Each project has its own build root, commands and docs; run its commands from
its folder. Planned: a Windows app and the landing page, each as a new
folder here.

## How they connect

Projects never import each other's source. They talk only through these
formats, each owned and documented by one project:

- **Training export** (app → trainer): the app exports corrected dictations
  as a format-1 training folder; the trainer imports it. Owned by
  `fennec-mac/docs/spec.md#dictations-out`.
- **Model package** (trainer → app): the trainer writes a `.fennecmodel`
  folder; the app validates and imports it. Owned by
  `fennec-mac/docs/spec.md#fine-tuned-models-in`.

- **The server's API** (app → server): the app sends dictations to a
  session, collects the fixes made on its web page, and downloads the
  models. Owned by `fennec-server/docs/spec.md#the-api`.
- **Training interface** (server → trainer): the server runs training
  through the trainer's Modal app over HTTPS. Owned by
  `fennec-trainer/docs/fine-tuning.md`.

A change to a format bumps its `format` number and updates the owning
spec and both projects in the same pull request.

Each project bundles its own copy of what it needs, such as prompts and test
phrases. When a second project needs the same file, decide where it lives
then, not before.

## Here

- `design/brand/`: Ruby, the mascot: the vector parts, the artwork they are
  traced from and `vectorize.py`, which redraws them. After it runs, copy the
  SVGs and the rig into `fennec-mac/Sources/Fennec/Resources/Ruby/` (the rig
  renamed `ruby-v3-rig.json`).
- There are no prototypes or flow diagrams to keep in step: the app's spec
  says what each screen and flow is, and its debug gallery
  (`--gallery <dir>`) draws every screen from the real code.
- `marketing/`: the explainer video and product visuals.
- `planning/roadmap.md`: what is open, by project, including known issues.
  `planning/server/` holds Fennec server's PRD, wireframes and proofs.
- `local-wip/`: ignored by git. Prototypes, scenario runs, experiments and
  anything else that stays on this Mac go here; clear it when a piece of work
  is done. Nothing in the repository may depend on it.
- `.github/`: the CI workflow (each project's job runs when its folder
  changes; the secret and link checks always run), the release
  workflows (a `mac-v*` tag for the Mac app, or each merge to `main` that
  changes it, or a run on `main`, for its nightly build; `server-v*` for the server's images) and the templates: the issue forms (Work item for the owner's
  planned work; Problem and Idea for users, which the app will pre-fill)
  and the pull request template. Ideas are voted on in Discussions.
- `.claude/`: a hook that lints each Swift or Python file an agent edits.

Data never lives in the repository: the app keeps its own in
`~/Library/Application Support/Fennec`, the trainer in `~/fennec-trainer`,
the server in its Docker volumes.

## How the owner works

- Every pull request gets verified reviews by models from both Anthropic and
  OpenAI, so code one provider's model wrote is always read by the other's,
  plus a `/simplify` pass, and `/security-review` when keys, Keychain, paste
  or network change. Findings are fixed or explicitly declined in the PR.
- Comments an agent posts under the owner's account end with a signature
  naming the role and the model that wrote them, for example
  `— Reviewer: Claude Fable 5.1`.
- The owner approves the UX against the style guide before a UI change
  merges. A change to how Fennec hears the owner's voice also needs live
  evidence with that voice.
