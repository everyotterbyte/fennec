import { defineSchema, defineTable } from "convex/server";
import { v } from "convex/values";

export const takeState = v.union(v.literal("to_review"), v.literal("approved"), v.literal("left_out"));
export const use = v.union(v.literal("training"), v.literal("left_out"));
export const runState = v.union(
  v.literal("waiting"), // Go chose it; it starts when the run before it ends (one run at a time, R30)
  v.literal("starting"), // the server is freezing and pushing takes and asking the trainer to start it
  v.literal("queued"),
  v.literal("running"),
  v.literal("packaging"),
  v.literal("succeeded"),
  v.literal("failed"),
  v.literal("cancelled"),
  v.literal("no_improvement"),
);

// Where the review page was: kept with the session so it reopens there (wireframes README, Review).
export const view = v.object({
  takeId: v.optional(v.string()),
  sort: v.optional(v.union(v.literal("flags"), v.literal("state"), v.literal("length"), v.literal("date"))),
  order: v.optional(v.union(v.literal("asc"), v.literal("desc"))),
  filter: v.optional(v.union(v.literal("left"), v.literal("all"), v.literal("to_review"), v.literal("approved"), v.literal("left_out"))),
  secondLook: v.optional(v.boolean()),
  otherLanguage: v.optional(v.boolean()),
  search: v.optional(v.string()),
});

export default defineSchema({
  users: defineTable({
    monthlyLimitCents: v.number(),
    keyEnding: v.optional(v.string()), // the API key's last 4 characters, for Settings
    textSize: v.optional(v.union(v.literal("s"), v.literal("m"), v.literal("l"), v.literal("xl"))),
    slowPlayback: v.optional(v.boolean()),
    budgetNoticeDismissed: v.optional(v.boolean()),
  }),

  // API keys and web sign-ins are stored as SHA-256 of a 256-bit random secret.
  keys: defineTable({ userId: v.id("users"), hash: v.string() }).index("by_hash", ["hash"]).index("by_user", ["userId"]),
  webLinks: defineTable({ userId: v.id("users"), hash: v.string(), expiresAt: v.number() }).index("by_hash", ["hash"]).index("by_user", ["userId"]),
  webSignIns: defineTable({ userId: v.id("users"), hash: v.string(), expiresAt: v.number() }).index("by_hash", ["hash"]).index("by_user", ["userId"]),

  // The Modal token and the trainer the server deployed with it (settings.ts). The token and the
  // trainer's secret never leave the server's functions: no query returns them.
  modal: defineTable({
    userId: v.id("users"),
    tokenId: v.string(),
    tokenSecret: v.string(),
    appName: v.string(), // unique to this server: fennec-<10 hex>
    trainerSecret: v.string(),
    // remove_failed: removing failed after its tries; the token stays so Remove (or a new token) can try again.
    state: v.union(v.literal("deploying"), v.literal("deployed"), v.literal("failed"), v.literal("removing"), v.literal("remove_failed")),
    trainerUrl: v.union(v.null(), v.string()),
    trainerVersion: v.union(v.null(), v.string()), // what is deployed
    job: v.union(v.null(), v.string()), // the deployer's job while deploying or removing
    error: v.union(v.null(), v.string()),
    attempts: v.number(),
    // The current operation (connect, replace, redeploy or remove): only one runs at a time, and each
    // scheduled step carries its number, so a step of an earlier operation changes nothing.
    op: v.optional(v.number()),
    updatedAt: v.number(),
  }).index("by_user", ["userId"]),

  sessions: defineTable({
    userId: v.id("users"),
    state: v.union(v.literal("open"), v.literal("finished"), v.literal("deleting")),
    language: v.string(),
    clientId: v.optional(v.string()), // the manifest's client_id, so a retried POST /session finds its session
    importing: v.optional(v.boolean()), // true until every chunk of the manifest is stored; until then no call sees it
    createdAt: v.number(),
    lastActivityAt: v.number(),
    takesSent: v.number(),
    // Counters kept in step with the takes, changes and models, so no request reads every take.
    arrived: v.number(),
    toReview: v.number(),
    approved: v.number(),
    leftOut: v.number(),
    approvedSeconds: v.number(),
    secondLook: v.number(), // flagged at arrival
    otherLanguage: v.number(),
    pileTotal: v.number(), // To check or Second look at arrival: the pile to look at
    pileLeft: v.number(), // of those, not looked at in this session
    changesUnconfirmed: v.number(),
    modelsUnconfirmed: v.number(),
    nextChangeSeq: v.number(),
    nextUndoSeq: v.number(),
    // The dataset (R18): "freezing" while a run marks its takes; "pushing" while their audio goes to
    // the trainer; "sent" once the trainer may have frozen it; "frozen" once it said so. Only a
    // definitive refusal before "frozen" opens it again.
    dataset: v.union(v.literal("open"), v.literal("freezing"), v.literal("pushing"), v.literal("sent"), v.literal("frozen")),
    frozenAt: v.optional(v.number()),
    split: v.optional(v.object({ train: v.number(), dev: v.number(), heldout: v.number() })),
    // The held-out takes' app IDs (at most 4,000), which no model of the session trained on: unset while
    // unknown, empty when there are none. A session frozen before they were kept gets them from `kick`,
    // which asks the trainer (heldoutAskedAt: when it last did).
    heldoutTakes: v.optional(v.array(v.string())),
    heldoutAskedAt: v.optional(v.number()),
    finishedAt: v.optional(v.number()),
    view: v.optional(view),
    // Upload links signed for this session stay valid until this time; deletion outlasts them.
    uploadLinksUntil: v.optional(v.number()),
    deleteAttempts: v.optional(v.number()),
    deleteNextAt: v.optional(v.number()),
    deleted: v.optional(v.object({ audio: v.boolean(), trainer: v.boolean(), records: v.optional(v.boolean()) })),
    deleteReason: v.optional(v.string()), // why the last attempt failed; never text
  })
    .index("by_user", ["userId"])
    .index("by_state", ["state"]),

  takes: defineTable({
    userId: v.id("users"),
    sessionId: v.id("sessions"),
    appId: v.string(), // the dictation's ID in the app
    createdAt: v.string(),
    createdMs: v.number(),
    durationSeconds: v.number(),
    text: v.string(),
    state: takeState,
    reviewed: v.boolean(),
    reviewedBefore: v.boolean(), // the manifest's `reviewed`: approved in an earlier session (R14)
    lookedAt: v.boolean(), // answered in this session
    editedHere: v.boolean(),
    toCheck: v.union(v.null(), v.literal("rewrote"), v.literal("recovered")),
    // Flags at arrival (flags.ts), fixed so rows never move under the user. `tier` orders the table:
    // 2 To check, 1 Second look, 0 the rest; then `score`, then the date.
    flagSecondLook: v.boolean(),
    flagLanguage: v.boolean(),
    score: v.number(),
    tier: v.number(),
    audioBytes: v.number(),
    audioSha256: v.string(),
    arrived: v.boolean(),
    // What the app is known to hold: what it sent, moved on by each confirmed change.
    // baseTextSeq/baseUseSeq: the seq of the change that set them, so an older confirmation never moves them back.
    baseText: v.string(),
    baseTextVersion: v.string(),
    baseTextSeq: v.number(),
    baseUse: v.union(v.null(), use),
    baseUseSeq: v.number(),
    // The text version the app has marked reviewed: the manifest's text_version when it came reviewed, or the
    // version a confirmed reviewed change approved. Approving another version is a new reviewed change.
    baseReviewedVersion: v.union(v.null(), v.string()),
    // Training: in the dataset (with its text as frozen), and pushed to the trainer.
    // Text is never part of an index key, so it lives only in the document.
    inDataset: v.boolean(),
    datasetText: v.optional(v.string()),
    pushed: v.boolean(),
  })
    .index("by_session_app", ["sessionId", "appId"])
    .index("by_session_dataset_pushed", ["sessionId", "inDataset", "pushed"])
    .index("by_session_rank", ["sessionId", "tier", "score", "createdMs"])
    .index("by_session_created", ["sessionId", "createdMs"])
    .index("by_session_duration", ["sessionId", "durationSeconds"])
    .index("by_session_state", ["sessionId", "state", "createdMs"]),

  // What the models heard, apart from the take so the table's scans stay small.
  heard: defineTable({
    userId: v.id("users"),
    sessionId: v.id("sessions"),
    takeId: v.id("takes"),
    transcriptions: v.array(v.object({ model: v.string(), text: v.string() })),
  })
    .index("by_take", ["takeId"])
    .index("by_session", ["sessionId"]),

  // Undo on the review page: one row per answer or save, a multi-row answer being one step.
  undo: defineTable({
    userId: v.id("users"),
    sessionId: v.id("sessions"),
    seq: v.number(),
    takes: v.array(
      v.object({ takeId: v.id("takes"), state: takeState, text: v.string(), lookedAt: v.boolean(), reviewed: v.boolean(), editedHere: v.boolean() }),
    ),
  }).index("by_session_seq", ["sessionId", "seq"]),

  changes: defineTable({
    userId: v.id("users"),
    sessionId: v.id("sessions"),
    takeId: v.id("takes"),
    seq: v.number(),
    kind: v.union(v.literal("text"), v.literal("use"), v.literal("reviewed")),
    baseTextVersion: v.string(),
    text: v.optional(v.string()),
    use: v.optional(use),
    // A reviewed change: the pending text change whose text the user approved, or null for base_text_version itself.
    textChangeId: v.optional(v.union(v.null(), v.id("changes"))),
    at: v.number(),
    // pending: the app has not saved it; superseded: a newer change of the kind replaced it before then.
    status: v.union(v.literal("pending"), v.literal("superseded"), v.literal("confirmed")),
  })
    .index("by_session_status_seq", ["sessionId", "status", "seq"])
    .index("by_take_kind_status", ["takeId", "kind", "status"])
    .index("by_session", ["sessionId"]),

  // The audio of a withdrawn take, deleted again once every upload link of its session has expired
  // (a late upload can land after the first delete), and tried again until the store confirms it.
  withdrawn: defineTable({ userId: v.id("users"), sessionId: v.id("sessions"), key: v.string(), nextAt: v.number() })
    .index("by_next", ["nextAt"])
    .index("by_session", ["sessionId"]),

  runs: defineTable({
    userId: v.id("users"),
    sessionId: v.id("sessions"),
    runId: v.string(), // created before the trainer is asked; the trainer's idempotency key
    base: v.string(),
    name: v.string(), // unique per base in the session: v1, v2, ...
    maxSeconds: v.number(), // the base's enforced cap, sent as max_seconds
    state: runState,
    step: v.number(),
    steps: v.number(),
    loss: v.union(v.null(), v.number()),
    // What it is doing, for the Train page's steps: the server's own ("sending", with sent of sendOf
    // takes, then "checking") while it starts, then the trainer's phase; since when (phaseAt), and
    // the trainer's epoch of epochs. Optional: runs from before these were kept have none.
    phase: v.optional(v.union(v.null(), v.string())),
    phaseAt: v.optional(v.number()),
    sent: v.optional(v.number()),
    sendOf: v.optional(v.number()),
    epoch: v.optional(v.number()),
    epochs: v.optional(v.number()),
    done: v.optional(v.number()), // within the trainer's phase: bytes downloaded, or takes prepared or scored
    total: v.optional(v.number()),
    split: v.optional(v.union(v.null(), v.literal("dev"), v.literal("heldout"))), // which takes an evaluation scores
    part: v.optional(v.union(v.null(), v.string())), // what preparing is doing
    longLeftOut: v.optional(v.number()), // once ended: long takes left out of training, with no safe cut
    gpuSeconds: v.number(),
    error: v.union(v.null(), v.object({ code: v.string(), message: v.string() })),
    createdAt: v.number(),
    startedAt: v.union(v.null(), v.number()), // when the server began starting it
    endedAt: v.union(v.null(), v.number()),
    deadlineAt: v.number(),
    lastPollAt: v.number(), // the last start or poll attempt; a stale one means its chain was lost
    // The chain of start or poll steps that owns the run. `kick` and Cancel start a new chain with the
    // next number; a step of an older one changes nothing and asks the trainer nothing.
    chain: v.optional(v.number()),
    cancelRequested: v.boolean(),
    // Set before PUT /v1/runs/{id} is first sent: from then on the trainer may be running it, so only
    // the trainer's own report ends it, and a cancel goes to the trainer.
    submitted: v.boolean(),
  })
    .index("by_run", ["runId"])
    .index("by_user", ["userId"])
    .index("by_session", ["sessionId"])
    .index("by_state", ["state"]),

  models: defineTable({
    userId: v.id("users"),
    sessionId: v.id("sessions"),
    runId: v.string(),
    name: v.string(),
    base: v.string(),
    heldoutWer: v.object({ base: v.number(), adapter: v.number() }),
    manifestJson: v.string(), // the .fennecmodel manifest, passed on unchanged
    files: v.array(v.object({ path: v.string(), bytes: v.number(), sha256: v.string() })),
    createdAt: v.number(),
    confirmed: v.boolean(),
  }).index("by_session", ["sessionId"]),

  // Spend: each run reserves its highest cost, corrected when it ends. Kept after its session is gone.
  spend: defineTable({
    userId: v.id("users"),
    month: v.string(), // UTC, YYYY-MM
    runId: v.string(),
    reservedCents: v.number(),
    actualCents: v.union(v.null(), v.number()),
  })
    .index("by_user_month", ["userId", "month"])
    .index("by_run", ["runId"]),

  // The newest server release on GitHub (updates.ts), one row.
  updates: defineTable({ newest: v.string(), checkedAt: v.number() }),
});
