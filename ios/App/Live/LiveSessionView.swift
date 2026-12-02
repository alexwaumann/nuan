import SwiftUI
import TranslateCore
import TranslatePipeline
import TranslateUI

/// The conversation: the phone lies between the two people. The far half is turned around and in
/// their language; the near half is the owner's, with the formality and End. Each half has one
/// large hold-to-talk button and its own voice switch. The screen stays awake while it is open.
struct LiveSessionView: View {
    @Bindable var session: LiveSession
    /// The person's name when one was picked.
    let otherName: String?
    let onClose: () -> Void

    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        VStack(spacing: 10) {
            LiveHalfView(session: session, side: .other)
                .rotationEffect(.degrees(180))
            ownerBar
            LiveHalfView(session: session, side: .owner)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(Palette.pageBackground.ignoresSafeArea())
        .persistentSystemOverlays(.hidden)
        .sensoryFeedback(.impact(weight: .medium), trigger: session.phase) { old, new in
            if case .recording = new { return true }
            if case .recording = old { return true }
            return false
        }
        .onAppear { UIApplication.shared.isIdleTimerDisabled = true }
        .onDisappear {
            UIApplication.shared.isIdleTimerDisabled = false
            session.end()
        }
        .onChange(of: scenePhase) { _, phase in
            switch phase {
            case .background:
                session.suspend()
                UIApplication.shared.isIdleTimerDisabled = false
            case .active:
                UIApplication.shared.isIdleTimerDisabled = true
            default:
                break
            }
        }
    }

    /// The owner's controls, between the halves.
    private var ownerBar: some View {
        HStack(spacing: 10) {
            Button {
                session.end()
                onClose()
            } label: {
                Label("End", systemImage: "xmark")
                    .font(.subheadline.weight(.semibold))
            }
            .buttonStyle(.bordered)
            .buttonBorderShape(.capsule)
            .accessibilityIdentifier("live.end")

            Spacer(minLength: 0)

            if let error = session.saveError {
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundStyle(Palette.warnInk)
                    .accessibilityLabel("This conversation couldn't be saved: \(error)")
            }

            Menu {
                Picker("Formality", selection: $session.register) {
                    ForEach(Register.allCases, id: \.self) { r in
                        Text("\(r.label) — \(r.hint)").tag(r)
                    }
                }
            } label: {
                Label(session.register.label, systemImage: "textformat")
                    .font(.subheadline.weight(.semibold))
            }
            .buttonStyle(.bordered)
            .buttonBorderShape(.capsule)
            .accessibilityLabel("Formality")
            .accessibilityValue(session.register.label)
            .accessibilityHint("Applies from the next turn")
            .accessibilityIdentifier("live.register")
        }
    }
}

/// One person's half, in their language.
struct LiveHalfView: View {
    let session: LiveSession
    let side: LiveSpeaker

    private var lang: String { session.setup.lang(of: side) }
    private var strings: LiveStrings { LiveStrings.forLanguage(lang) }
    private var speaks: Bool { session.speaks(to: side) }
    private var isSpeakingHere: Bool { session.phase == .speaking(to: side) }

    var body: some View {
        VStack(spacing: 12) {
            header
            ScrollView {
                content
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .animation(.default, value: session.content(for: side))
            }
            .scrollBounceBehavior(.basedOnSize)
            .frame(maxHeight: .infinity)
            statusLine
            LiveTalkButton(session: session, side: side, strings: strings)
        }
        .padding(16)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Palette.cardBackground, in: .rect(cornerRadius: 28, style: .continuous))
        .environment(\.locale, Locale(identifier: lang))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier(side == .owner ? "live.half.owner" : "live.half.other")
    }

    private var header: some View {
        HStack(spacing: 10) {
            Text(Languages.get(lang)?.nativeName ?? lang)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.secondary)
            Spacer(minLength: 0)
            if session.canReplay(side) || isSpeakingHere {
                Button {
                    if isSpeakingHere { session.stopSpeaking() } else { session.replay(side) }
                } label: {
                    Image(systemName: isSpeakingHere ? "stop.fill" : "arrow.counterclockwise")
                        .frame(width: 22, height: 22)
                }
                .buttonStyle(.bordered)
                .buttonBorderShape(.circle)
                .accessibilityLabel(strings.playAgain)
                .accessibilityIdentifier("live.replay.\(side.rawValue)")
            }
            if session.voice(for: side) != nil {
                Button {
                    session.setSpeaks(!speaks, to: side)
                } label: {
                    Image(systemName: speaks ? "speaker.wave.2.fill" : "speaker.slash")
                        .contentTransition(.symbolEffect(.replace))
                        .frame(width: 22, height: 22)
                }
                .buttonStyle(.bordered)
                .buttonBorderShape(.circle)
                .tint(speaks ? .accentColor : .secondary)
                .accessibilityLabel(strings.readAloud)
                .accessibilityValue(speaks ? "1" : "0")
                .accessibilityAddTraits(.isToggle)
                .accessibilityIdentifier("live.voice.\(side.rawValue)")
            }
        }
    }

    @ViewBuilder
    private var content: some View {
        switch session.content(for: side) {
        case .intro:
            Text(strings.intro)
                .font(.title3)
                .foregroundStyle(.secondary)
                .typesettingLanguage(Locale.Language(identifier: lang))
        case .heard(let transcript):
            VStack(alignment: .leading, spacing: 6) {
                Text(strings.heard)
                    .font(.footnote.weight(.semibold))
                    .textCase(.uppercase)
                    .foregroundStyle(.secondary)
                    .accessibilityAddTraits(.isHeader)
                Text(transcript)
                    .font(.title3)
                    .foregroundStyle(.secondary)
                    .typesettingLanguage(Locale.Language(identifier: lang))
                    .textSelection(.enabled)
            }
        case .translation(let text):
            Text(text)
                .font(text.count > 140 ? .title2.weight(.semibold) : .title.weight(.semibold))
                .foregroundStyle(.primary)
                .typesettingLanguage(Locale.Language(identifier: lang))
                .textSelection(.enabled)
                .accessibilityIdentifier("live.translation.\(side.rawValue)")
        }
    }

    @ViewBuilder
    private var statusLine: some View {
        if let notice = session.notice, notice.side == side {
            Label {
                Text(noticeText(notice.notice))
                    .fixedSize(horizontal: false, vertical: true)
            } icon: {
                Image(systemName: "exclamationmark.circle.fill")
            }
            .font(.subheadline)
            .foregroundStyle(Palette.warnInk)
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Palette.warnBackground, in: .rect(cornerRadius: 12, style: .continuous))
            .accessibilityIdentifier("live.notice.\(side.rawValue)")
        } else if side == .owner, let error = session.speechError {
            Text("Couldn't play the voice: \(error)")
                .font(.footnote)
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func noticeText(_ n: LiveSession.Notice) -> String {
        switch n {
        case .didntCatch: strings.didntCatch
        case .holdLonger: strings.holdLonger
        case .failed(let detail): side == .owner ? "\(strings.failed) \(detail)" : strings.failed
        }
    }
}

/// The large hold-to-talk button: pressed while held, released when let go. VoiceOver users
/// double-tap to start and again to send.
struct LiveTalkButton: View {
    let session: LiveSession
    let side: LiveSpeaker
    let strings: LiveStrings
    @State private var holding = false
    /// The turn ended while the finger was still down: ignore that touch until it lifts.
    @State private var spent = false

    private var recording: Bool { session.isRecording(side) }
    private var enabled: Bool { session.canPress(side) }

    private var label: String {
        switch session.phase {
        case .recording(let s): s == side ? strings.listening : strings.otherIsTalking
        case .translating: strings.translating
        case .ready, .speaking: strings.holdToTalk
        }
    }

    var body: some View {
        VStack(spacing: 8) {
            ZStack {
                if recording {
                    TimelineView(.animation(minimumInterval: 1 / 20)) { _ in
                        Circle()
                            .fill(Palette.recording.opacity(0.22))
                            .scaleEffect(1 + CGFloat(min(1, max(0, session.level))) * 0.35)
                            .animation(.easeOut(duration: 0.1), value: session.level)
                    }
                }
                Circle()
                    .fill(fill)
                    .shadow(color: .black.opacity(enabled ? 0.15 : 0), radius: 8, y: 3)
                if case .translating = session.phase {
                    ProgressView().tint(.white).controlSize(.large)
                } else {
                    Image(systemName: recording ? "waveform" : "mic.fill")
                        .font(.system(size: 34, weight: .semibold))
                        .foregroundStyle(.white)
                        .symbolEffect(.variableColor.iterative, isActive: recording)
                }
            }
            .frame(width: 104, height: 104)
            .scaleEffect(recording ? 1.06 : 1)
            .animation(.spring(duration: 0.25), value: recording)
            .contentShape(.circle)
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { _ in
                        guard !holding, !spent, enabled else { return }
                        holding = true
                        session.press(side)
                    }
                    .onEnded { _ in
                        spent = false
                        guard holding else { return }
                        holding = false
                        Task { await session.release(side) }
                    }
            )
            .allowsHitTesting(enabled || holding)
            Text(label)
                .font(.headline)
                .foregroundStyle(enabled ? .primary : .secondary)
                .multilineTextAlignment(.center)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(label)
        .accessibilityAddTraits(.isButton)
        .accessibilityAction {
            if recording {
                Task { await session.release(side) }
            } else if enabled {
                session.press(side)
            }
        }
        .accessibilityIdentifier("live.talk.\(side.rawValue)")
        .onChange(of: session.phase) { _, phase in
            // The 60-second cap or an interruption ended the turn while the finger is still down.
            if holding, phase != .recording(side) {
                holding = false
                spent = true
            }
        }
    }

    private var fill: AnyShapeStyle {
        if recording { return AnyShapeStyle(Palette.recording) }
        return enabled ? AnyShapeStyle(.tint) : AnyShapeStyle(Color.secondary.opacity(0.35))
    }
}
