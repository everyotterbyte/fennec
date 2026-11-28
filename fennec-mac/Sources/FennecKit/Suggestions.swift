import Foundation

/// What is worth doing next (spec › Home): Dictate until 20 dictations, then at most one of Download, Turn on, Train and
/// Tune.
/// Each Not now postpones its suggestion by the same step. Dates are ISO 8601 UTC, which sort as strings.
public struct Suggestions: Equatable, Sendable {
    /// Tune is worth doing every this many dictations, and Dictate leads until the first of them.
    public static let tuneDictations = 20
    /// Train is worth doing at this many minutes of speech for training, then whenever the new minutes reach as many as
    /// the newest model of your voice learned from.
    public static let trainMinutes = 30.0

    public enum Next: Equatable, Sendable { case dictate, tune, train, turnOn(String), download(String) }
    /// The active session on Fennec server: whether there is one, and the newest model of it Fennec doesn't have yet.
    public struct Session: Equatable, Sendable {
        public struct Ready: Equatable, Sendable { public let id: String, name: String }
        public let active: Bool
        public let ready: Ready?
        public init(active: Bool = false, ready: (id: String, name: String)? = nil) { self.active = active; self.ready = ready.map { Ready(id: $0.id, name: $0.name) } }
    }
    /// A model of the speaker's voice: its catalog ID, name, `created_at` and whether it is turned on.
    public struct Own: Equatable, Sendable {
        public let id: String, name: String, createdAt: String, on: Bool
        public init(id: String, name: String, createdAt: String, on: Bool) { self.id = id; self.name = name; self.createdAt = createdAt; self.on = on }
    }
    /// When each suggestion was last done or put off with Not now.
    public struct Postponed: Equatable, Sendable {
        /// The last Tune or Setup, or Tune's Not now.
        public var tune: String?
        /// Train's Not now.
        public var train: String?
        /// The model of your voice Turn on's Not now was for.
        public var turnOn: String?
        /// The server's model Download's Not now was for.
        public var download: String?
        public init(tune: String? = nil, train: String? = nil, turnOn: String? = nil, download: String? = nil) {
            self.tune = tune; self.train = train; self.turnOn = turnOn; self.download = download
        }
    }

    /// Approved dictations (pasted or copied), not counting training speech.
    public let dictations: Int
    /// Dictations since the last Tune, Setup or Tune's Not now.
    public let sinceTune: Int
    /// The newest model of your voice.
    public let newest: Own?
    /// Speech for training, in minutes: before the newest model (what it learned from) and since.
    public let learnedFrom: Double
    public let minutes: Double
    public let next: Next?

    public init(recordings: [Recording], own: [Own] = [], postponed: Postponed = .init(), session: Session = .init()) {
        let approved = recordings.filter { $0.isApproved && !$0.isTrainingSpeech }
        let training = recordings.filter(\.trains)
        let newest = own.max { $0.createdAt < $1.createdAt }
        func minutes(_ takes: [Recording]) -> Double { takes.reduce(0) { $0 + $1.duration } / 60 }
        dictations = approved.count
        sinceTune = approved.count { $0.createdAt > postponed.tune ?? "" }
        self.newest = newest
        learnedFrom = newest.map { cut in minutes(training.filter { $0.createdAt < cut.createdAt }) } ?? 0
        let new = newest.map { cut in training.filter { $0.createdAt >= cut.createdAt } } ?? training
        self.minutes = minutes(new)
        let target = Self.target(newest: newest, learnedFrom: learnedFrom)
        let trainDue = self.minutes >= target && minutes(new.filter { $0.createdAt > postponed.train ?? "" }) >= (postponed.train == nil ? 0 : Self.trainMinutes)
        if approved.count < Self.tuneDictations { next = .dictate }
        else if let ready = session.ready, ready.id != postponed.download { next = .download(ready.name) }
        else if let newest, !newest.on, newest.id != postponed.turnOn { next = .turnOn(newest.name) }
        else if trainDue, !session.active { next = .train }
        else if sinceTune >= Self.tuneDictations { next = .tune }
        else { next = nil }
    }

    /// The minutes the loop's bar fills toward: 30, then as many as the newest model learned from.
    public var target: Double { Self.target(newest: newest, learnedFrom: learnedFrom) }
    /// 30 minutes before a model of your voice; after one, as many new minutes as it learned from (30 again for a model
    /// trained on no speech recorded here).
    static func target(newest: Own?, learnedFrom: Double) -> Double { newest == nil || learnedFrom == 0 ? trainMinutes : learnedFrom }
    /// The bar's count, "18 of 32 min", whole minutes rounded down.
    public var minutesText: String { "\(Int(minutes)) of \(Int(target)) min" }
    /// Enough speech to train, in whole minutes: Yes at the mark, Almost from 80% of it, else Not yet.
    public var enough: String {
        let mark = Int(target), have = Int(minutes)
        return have >= mark ? "Yes" : Double(have) >= Double(mark) * 0.8 ? "Almost" : "Not yet"
    }
    public var progress: Double { min(minutes, target) / target }
}
