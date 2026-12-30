import Foundation
import Observation

/// Why a confirmed source text changed.
nonisolated enum SourceEditCause: Equatable, Sendable {
    /// Typing, committing a composition, deleting, undo or redo. Debounced in the reading window.
    case edit
    /// A completed paste transaction. The reading window submits it immediately when eligible.
    case paste
}

/// Outcome of the eligibility check for a confirmed source text.
nonisolated enum SubmitEligibility: Equatable, Sendable {
    case blank
    case rejected
    case eligible
}

/// The settings a request depends on, frozen when its debounce or the request itself starts.
nonisolated struct RequestContext: Equatable, Sendable {
    /// `nil` while no model is set up for the window.
    var model: ModelOption?
    var style: ComposeStyle?
    /// Changes with every style switch, so work started for a style stays invalid after
    /// switching away and back (SPEC §3.3).
    var styleRevision = 0

    /// Renaming a service or model does not make a request outdated.
    static func == (lhs: RequestContext, rhs: RequestContext) -> Bool {
        lhs.model?.target == rhs.model?.target && lhs.style == rhs.style && lhs.styleRevision == rhs.styleRevision
    }
}

/// One window's translation state: confirmed source, debounce, the in-flight request and
/// its output. Each window owns exactly one session and sessions never share state
/// (SPEC §3.3, §7).
///
/// The reading window translates by itself after a pause or a paste. In the compose window an
/// edit only makes the draft `.ready`, and `submit()` is the one way to a request (SPEC §3.2).
///
/// Every timer and callback is checked against the source version, the request ID and the
/// `RequestContext` it started with, so superseded work can never change what the window
/// shows.
@Observable
final class TranslationSession {
    enum Phase: Equatable {
        /// No confirmed text, or whitespace only.
        case empty
        /// Text that this window does not submit (compose: no Han character).
        case untranslatable
        /// Text that could be translated if the window had a model.
        case unconfigured
        /// Compose: a draft that has changed and waits for the user to submit it.
        case ready
        /// Reading: waiting for the pause after the last edit.
        case debouncing
        /// Request started, no output yet.
        case requesting
        /// The model reasons and has not written anything yet.
        case thinking
        case streaming
        /// The translation is complete and is being compared with the source.
        case verifying
        case completed
        /// Stopped by the user. Any visible text is incomplete.
        case stopped
        case failed(TranslationFailure)
        /// A valid draft that needs an explicit resubmit.
        case stale(StaleReason)
    }

    enum StaleReason: Equatable {
        case styleChanged
        case modelChanged
        /// Pending work was cancelled without the text changing.
        case interrupted
    }

    enum OutputChange: Equatable {
        case reset(String)
        case append(String)
        /// The text shown belongs to an earlier version of the draft and is only for comparison.
        case outdate
    }

    static let debounceInterval: Duration = .milliseconds(500)

    let mode: TranslationMode

    private(set) var phase: Phase = .empty
    private(set) var translation = ""
    /// The last complete translation while its draft is being edited (SPEC §2.1). It is still
    /// shown, but is no result any more: it cannot be copied as a whole.
    private(set) var outdatedTranslation = ""
    private(set) var isComposing = false
    /// True when the current `.stopped` state came from IME composition interrupting an in-flight
    /// request rather than an explicit stop, so partial text keeps the held height (SPEC §2.1).
    private(set) var stoppedByComposition = false
    private(set) var sourceText = ""
    /// Identifies the complete result currently on screen, if any.
    private(set) var completedResultID: Int?
    /// What the comparison of the complete result with its source found, if anything.
    private(set) var review: TranslationReview?
    /// Number of requests handed to the provider since launch.
    private(set) var startedRequestCount = 0

    /// Called for every visible change of the translation text.
    @ObservationIgnored var onOutput: (OutputChange) -> Void = { _ in }
    /// Called when a finding arrives or is withdrawn, to mark the places in both texts.
    @ObservationIgnored var onReview: (TranslationReview?) -> Void = { _ in }
    /// Called with the ID of a request right before it is handed to the provider.
    @ObservationIgnored var onStart: (Int) -> Void = { _ in }
    /// Called once when a request finishes completely, with its result ID.
    @ObservationIgnored var onComplete: (Int) -> Void = { _ in }
    /// Supplies the current settings, both to freeze them and to compare with later.
    @ObservationIgnored var requestContext: () -> RequestContext

    @ObservationIgnored private let provider: TranslationProvider
    @ObservationIgnored private let verifier: TranslationVerifier?
    @ObservationIgnored private let scheduler: DelayScheduler
    @ObservationIgnored private let eligibility: (String) -> SubmitEligibility
    @ObservationIgnored private var sourceVersion = 0
    /// The text as it is was handed to a provider before, whatever came of it.
    @ObservationIgnored private var wasRequested = false
    @ObservationIgnored private var nextRequestID = 0
    @ObservationIgnored private var activeRequest: Ticket?
    @ObservationIgnored private var run: RequestRun?
    @ObservationIgnored private var verification: Task<Void, Never>?
    @ObservationIgnored private var debounce: ScheduledWork?

    /// What a debounce or a request was started for.
    private struct Ticket: Equatable {
        /// 0 while the text is still waiting for its request.
        var requestID = 0
        let sourceVersion: Int
        let context: RequestContext
    }

    init(
        mode: TranslationMode,
        provider: TranslationProvider,
        verifier: TranslationVerifier? = nil,
        scheduler: DelayScheduler,
        eligibility: @escaping (String) -> SubmitEligibility,
        requestContext: @escaping () -> RequestContext
    ) {
        self.mode = mode
        self.provider = provider
        self.verifier = verifier
        self.scheduler = scheduler
        self.eligibility = eligibility
        self.requestContext = requestContext
    }

    var isInFlight: Bool {
        switch phase {
        case .requesting, .thinking, .streaming, .verifying: true
        default: false
        }
    }

    var hasCompleteResult: Bool {
        phase == .completed && completedResultID != nil
    }

    // MARK: Source edits

    /// A confirmed change of the source text. Marked (uncommitted) text never reaches here.
    /// `replacesAll` is true when another text took the place of the whole draft.
    func sourceDidChange(_ text: String, cause: SourceEditCause, replacesAll: Bool = false) {
        let eligibility = eligibility(text)
        let keepsOutdated = !mode.translatesByItself && eligibility == .eligible && !replacesAll
            && (hasCompleteResult || !outdatedTranslation.isEmpty)
        sourceText = text
        sourceVersion += 1
        wasRequested = false
        cancelPendingWork()
        clearOutput(keepsOutdated: keepsOutdated)

        switch eligibility {
        case .blank:
            phase = .empty
        case .rejected:
            phase = .untranslatable
        case .eligible where requestContext().model == nil:
            phase = .unconfigured
        case .eligible where !mode.translatesByItself:
            phase = .ready
        case .eligible:
            switch cause {
            case .paste:
                startRequest()
            case .edit:
                scheduleDebounce()
            }
        }
    }

    // MARK: Composition (SPEC §3.2)

    /// Marked text appeared. Pending work is cancelled; a complete result stays visible.
    func beginComposition() {
        guard !isComposing else { return }
        isComposing = true
        switch phase {
        case .debouncing:
            cancelPendingWork()
            phase = .stale(.interrupted)
        case .requesting, .thinking, .streaming, .verifying:
            cancelPendingWork()
            stoppedByComposition = true
            phase = .stopped
        default:
            break
        }
    }

    /// Marked text ended. Cancelled work is not revived; a commit arrives separately as
    /// `sourceDidChange`.
    func endComposition() {
        isComposing = false
    }

    // MARK: Explicit actions

    /// Submits the confirmed text once, skipping any remaining debounce.
    @discardableResult
    func submit() -> Bool {
        guard !isComposing, !isInFlight, eligibility(sourceText) == .eligible, requestContext().model != nil
        else { return false }
        cancelPendingWork()
        startRequest()
        return true
    }

    /// Stops the in-flight request. Text already shown stays, marked incomplete by the phase.
    func stop() {
        guard isInFlight else { return }
        cancelPendingWork()
        phase = .stopped
    }

    /// Cancels the debounce without submitting.
    func cancelDebounce() {
        guard phase == .debouncing else { return }
        cancelPendingWork()
        phase = .stale(.interrupted)
    }

    /// Withdraws the current work and result after a configuration change. Nothing is
    /// resubmitted automatically (SPEC §3.2). For a draft that was not submitted yet nothing
    /// changes, and an outdated translation stays for comparison.
    func invalidate(reason: StaleReason) {
        cancelPendingWork()
        clearOutput(keepsOutdated: !outdatedTranslation.isEmpty)
        switch eligibility(sourceText) {
        case .blank: phase = .empty
        case .rejected: phase = .untranslatable
        case .eligible where requestContext().model == nil: phase = .unconfigured
        case .eligible: phase = wasRequested || mode.translatesByItself ? .stale(reason) : .ready
        }
    }

    /// The window was hidden or closed: pending work is cancelled, the draft and any
    /// complete result stay in memory and nothing restarts when the window returns.
    func suspend() {
        stoppedByComposition = false
        switch phase {
        case .debouncing:
            cancelPendingWork()
            phase = .stale(.interrupted)
        case .requesting, .thinking, .streaming, .verifying:
            cancelPendingWork()
            phase = .stopped
        default:
            break
        }
    }

    /// Clears everything this session holds.
    func reset() {
        cancelPendingWork()
        sourceVersion += 1
        wasRequested = false
        sourceText = ""
        isComposing = false
        clearOutput()
        phase = .empty
    }

    // MARK: Private

    /// Invalidates identifiers first, then cancels the underlying work (SPEC §3.3).
    private func cancelPendingWork() {
        stoppedByComposition = false
        activeRequest = nil
        debounce?.cancel()
        debounce = nil
        run?.cancel()
        run = nil
        verification?.cancel()
        verification = nil
    }

    private func clearOutput(keepsOutdated: Bool = false) {
        completedResultID = nil
        if review != nil {
            review = nil
            onReview(nil)
        }
        if keepsOutdated {
            guard !translation.isEmpty else { return }
            outdatedTranslation = translation
            translation = ""
            onOutput(.outdate)
            return
        }
        guard !translation.isEmpty || !outdatedTranslation.isEmpty else { return }
        translation = ""
        outdatedTranslation = ""
        onOutput(.reset(""))
    }

    private func makeTicket(requestID: Int = 0) -> Ticket {
        Ticket(requestID: requestID, sourceVersion: sourceVersion, context: requestContext())
    }

    private func isCurrent(_ ticket: Ticket) -> Bool {
        activeRequest == ticket && ticket == makeTicket(requestID: ticket.requestID)
    }

    private func scheduleDebounce() {
        phase = .debouncing
        let ticket = makeTicket()
        debounce = scheduler.schedule(after: Self.debounceInterval) { [weak self] in
            guard let self, self.phase == .debouncing, !self.isComposing, ticket == self.makeTicket()
            else { return }
            self.debounce = nil
            self.startRequest()
        }
    }

    private func startRequest() {
        let context = requestContext()
        guard let model = context.model else {
            phase = .unconfigured
            return
        }
        nextRequestID += 1
        stoppedByComposition = false
        let ticket = makeTicket(requestID: nextRequestID)
        let request = TranslationRequest(
            instruction: mode.instruction(style: context.style), sourceText: sourceText,
            target: model.target, serviceName: model.serviceName
        )
        activeRequest = ticket
        wasRequested = true
        startedRequestCount += 1
        clearOutput()
        phase = .requesting
        onStart(ticket.requestID)

        run = RequestRun(request, provider: provider, scheduler: scheduler) { [weak self] chunk in
            guard let self, self.isCurrent(ticket) else { return }
            self.receive(chunk)
        } onEnd: { [weak self] end in
            guard let self, self.isCurrent(ticket) else { return }
            switch end {
            case .finished: self.finish(ticket)
            case .cutOff: self.fail(with: self.incompleteReply)
            case .failed(let error): self.fail(with: error)
            }
        }
    }

    private func receive(_ chunk: TranslationChunk) {
        switch chunk {
        case .reasoning:
            if phase == .requesting { phase = .thinking }
        case .content(let text) where !text.isEmpty:
            translation += text
            phase = .streaming
            onOutput(.append(text))
        case .sent, .content, .stop, .finished:
            break
        }
    }

    private var incompleteReply: TranslationFailure {
        .message(translation.isBlank ? "No translation received. Try again." : "The reply ended early. Try again.")
    }

    /// The provider confirmed the end. The text is a result only if there is any.
    private func finish(_ ticket: Ticket) {
        guard !translation.isBlank else {
            fail(with: incompleteReply)
            return
        }
        guard let verifier else {
            complete(ticket)
            return
        }
        phase = .verifying
        verification = Task { [weak self, sourceText, translation] in
            let review = await verifier.verify(source: sourceText, translation: translation)
            guard let self, self.isCurrent(ticket) else { return }
            if let review {
                self.review = review
                self.onReview(review)
            }
            self.complete(ticket)
        }
    }

    private func complete(_ ticket: Ticket) {
        activeRequest = nil
        run = nil
        verification = nil
        completedResultID = ticket.requestID
        phase = .completed
        onComplete(ticket.requestID)
    }

    private func fail(with error: any Error) {
        activeRequest = nil
        run = nil
        guard !(error is CancellationError) else {
            phase = .stopped
            return
        }
        phase = .failed(error as? TranslationFailure ?? .message("Translation failed. Try again."))
    }
}
