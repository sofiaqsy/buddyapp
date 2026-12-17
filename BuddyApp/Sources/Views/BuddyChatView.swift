import SwiftUI
import AVFoundation
import MapKit
import PhotosUI
import os

// MARK: – SEARCHING VIEW

// MARK: – BUDDY CHAT VIEW

struct BuddyChatView: View {
    let match: APIMatch
    var journey: APIJourney? = nil
    var initialCategory: String? = nil

    @Environment(\.dismiss) private var dismiss

    // LocationService is read only at action time (sendLocation), not in body.
    // Using LocationService.current avoids subscribing to objectWillChange and
    // prevents the whole chat view from re-rendering on every GPS fix.

    private var effectiveUserId: String? { Session.travelerId }

    /// El `category_card:` real ya llegó (por carga inicial, POST o SSE), así
    /// que la copia optimista debe apagarse para no duplicar la tarjeta.
    private var hasCategoryCardMessage: Bool {
        messages.contains { $0.content?.hasPrefix("category_card:") == true }
    }

    @Environment(\.scenePhase) private var scenePhase

    @State private var matchStatus:   String = ""
    @State private var messages:      [APIMessage] = []
    @State private var inputText      = ""
    @State private var isSending        = false
    @State private var sendFailed       = false
    @State private var pendingSendKey   = ""   // idempotency key para el retry
    @State private var sseTask:           Task<Void, Never>?
    @State private var markReadTask:      Task<Void, Never>?   // debounce markMessagesRead
    @StateObject private var recVM    = AudioRecorderVM()
    @Namespace private var bottomID
    @FocusState private var inputFocused: Bool
    @GestureState private var micDragX: CGFloat = .zero
    @State private var micHoldTask:              Task<Void, Never>? = nil
    @State private var keyboardWasOpenOnRecordStart = false
    /// Burbuja optimista de audio: se muestra inmediatamente con el archivo local
    @State private var pendingAudioLocalURL: URL? = nil
    /// Card de cierre de ciclo — dismissible si el usuario quiere seguir
    @State private var closeCardDismissed = false
    @State private var reportSent         = false
    @State private var showCloseConfirm = false
    @State private var isSendingLocation = false
    @State private var showPhotoPicker   = false
    @State private var locationFailed    = false

    private enum ChatSheet: Identifiable {
        case attach, camera, placePicker, closeFeedback, report
        var id: Self { self }
    }
    @State private var activeSheet: ChatSheet?
    @State private var isSendingImage    = false
    @State private var resolvedDestinationId: String? = nil
    // Pagination
    @State private var hasMoreMessages  = true
    @State private var isLoadingMore    = false
    /// Prevents loadMoreMessages() from firing before the initial scroll-to-bottom
    /// completes. Without this guard the ProgressView at the top of LazyVStack is
    /// immediately visible (before any scroll) and triggers a second batch fetch,
    /// producing up to 3 competing scrollTo(bottomID) calls on first open.
    @State private var initialScrollDone = false
    /// True while the user is at (or very close to) the bottom of the message list.
    /// Used to decide whether to re-scroll when the keyboard appears: if the user
    /// is reading history we must NOT scroll them away; if they're at the bottom we
    /// must keep the last message visible as the keyboard rises.
    @State private var isNearBottom = true
    /// ID of the message that was at the top of the visible area just BEFORE a
    /// load-more prepend. After the prepend, onChange(prependAnchorId) scrolls
    /// back to that message so the user's reading position is preserved.
    @State private var prependAnchorId: String? = nil
    /// Count of new messages that arrived via SSE while the user was scrolled up
    /// reading history. Drives the "↓ N nuevos" floating button.
    @State private var unseenCount = 0
    /// True while the other participant has an active SSE connection to this chat.
    /// Driven by `event: presence` from buddy-core — never hardcoded.
    @State private var buddyIsOnline: Bool = false

    // ── Keyboard latency investigation (temporary instrumentation) ──────────
    @State private var keyboardSignpostState: OSSignpostIntervalState? = nil
    @State private var lastTapTimestamp: Double? = nil

    /// Muestra la card si han pasado >10 min desde el inicio del match y el último msg es del buddy
    private var shouldShowCloseCard: Bool {
        guard matchStatus != "completed" else { return false }
        guard !closeCardDismissed, pendingAudioLocalURL == nil else { return false }
        guard let last = messages.last else { return false }
        let isFromBuddy = last.senderId != effectiveUserId
        let matchStart = match.matchedAt ?? match.createdAt ?? Date()
        let tenMinPassed = Date().timeIntervalSince(matchStart) > 10 * 60
        return isFromBuddy && tenMinPassed
    }

    // When the current user is the buddy, show traveler info (not their own)
    private var isCurrentUserBuddy: Bool {
        effectiveUserId == match.buddyId
    }
    private var otherPersonId: String? {
        (isCurrentUserBuddy ? match.traveler?.id : match.buddy?.id)
            ?? (isCurrentUserBuddy ? match.travelerId : match.buddyId)
    }
    private var buddyName: String {
        let person = isCurrentUserBuddy ? match.traveler : match.buddy
        // El nombre real va en minúscula, como el resto del encabezado. El alias
        // no: "Tortuga Azul" funciona como nombre propio y en minúscula se lee
        // como una cosa, no como alguien.
        if let real = person?.fullName?.trimmingCharacters(in: .whitespacesAndNewlines), !real.isEmpty {
            return real.components(separatedBy: " ").first?.capitalized ?? real
        }
        return TravelerAlias.alias(for: otherPersonId)
    }
    private var buddyInitials: String {
        let person = isCurrentUserBuddy ? match.traveler : match.buddy
        return TravelerAlias.initials(realName: person?.fullName, id: otherPersonId)
    }
    private var buddyAvatarUrl: String? {
        isCurrentUserBuddy ? match.traveler?.avatarUrl : match.buddy?.avatarUrl
    }
    /// Ciudad desde la que se pidió esta ayuda.
    private var helpPlace: String? {
        let name = match.helpRequest?.destination?.name
        return (name?.isEmpty ?? true) ? nil : name
    }

    var body: some View {
        VStack(spacing: 0) {
            // ── Header ──────────────────────────────────────────────
            chatHeader

            // ── Dedicated banner ─────────────────────────────────────
            dedicatedBanner

            // ── Messages ─────────────────────────────────────────────
            ScrollViewReader { proxy in
                ScrollView(showsIndicators: false) {
                    messageList
                }
                // ── Keyboard: allow swipe-to-dismiss like iMessage ────────────
                // .interactively lets the user drag the keyboard down with a scroll
                // gesture, matching the WhatsApp / iMessage UX pattern.
                .scrollDismissesKeyboard(.interactively)
                // ── Input bar as safeAreaInset (the iMessage pattern) ─────────
                // Placing the input bar here instead of below the ScrollView is the
                // key fix. safeAreaInset anchors the input bar to the ScrollView's
                // safe area bottom:
                //  • When the keyboard appears, iOS updates safeAreaInsets.bottom →
                //    the input bar rises WITH the keyboard in the same animation,
                //    same curve — no double animation, no jump.
                //  • The ScrollView's contentInset.bottom auto-expands by the
                //    combined height of (input bar + keyboard), so the last message
                //    is never hidden behind either.
                //  • UIKit's UIScrollView maintains the "at-bottom" contentOffset
                //    when contentInset increases, so the user stays at the last
                //    message automatically.
                // The explicit scrollTo below is a safety net for the cases where
                // UIKit's auto-adjustment isn't quite precise enough.
                .safeAreaInset(edge: .bottom, spacing: 0) {
                    if matchStatus == "completed" {
                        closedBar
                    } else {
                        chatInputBar
                    }
                }
                .overlay(alignment: .bottom) {
                    // "↓ N nuevos" badge — shown when new SSE messages arrive while
                    // the user is reading history (isNearBottom == false).
                    // Tapping scrolls to the bottom and resets the counter.
                    newMessagesBadge(proxy: proxy)
                }
                .onChange(of: messages.count) { oldCount, newCount in
                    handleMessageCountChange(from: oldCount, to: newCount, proxy: proxy)
                }
                .onChange(of: prependAnchorId) { _, anchorId in
                    guard let anchorId else { return }
                    // After prepend, ScrollView resets contentOffset to 0 (top of the
                    // now-larger content), showing the freshly-added older messages.
                    // Jumping to anchorId with .top anchor restores the user's visual
                    // position so load-more feels seamless, not jarring.
                    withAnimation(nil) { proxy.scrollTo(anchorId, anchor: .top) }
                    dlog("⏱ [scroll] position restored after prepend → anchor=\(anchorId.prefix(6))")
                    prependAnchorId = nil
                }
                .onChange(of: pendingAudioLocalURL) { _, _ in
                    withAnimation(.easeOut(duration: 0.2)) { proxy.scrollTo(bottomID, anchor: .bottom) }
                    isNearBottom = true
                }
                .onChange(of: inputFocused) { _, focused in
                    handleInputFocusChange(focused, proxy: proxy)
                }
                .onChange(of: recVM.isRecording) { _, isRecording in
                    guard !isRecording else { return }
                    // Recording ended: the body re-render makes the TextField
                    // visible+interactive again, and UIKit may restore it as
                    // first-responder synchronously during that render pass.
                    // Deferring to the next run loop ensures we override that
                    // restoration AFTER it happens, before keyboard animation starts.
                    DispatchQueue.main.async {
                        if recVM.cancelled && keyboardWasOpenOnRecordStart {
                            // Cancel by slide: keyboard was open before recording → restore it
                            inputFocused = true
                            dlog("🎙️ [mic] isRecording ended (cancelled) → keyboard restored (was open before recording)")
                        } else {
                            inputFocused = false
                            dlog("🎙️ [mic] isRecording ended → force-cleared focus (deferred)")
                        }
                    }
                }
            }
        }
        .tracksScreen(.chat)
        .background(Color.canvas)
        .navigationBarHidden(true)
        .sheet(item: $activeSheet) { sheet in
            sheetContent(sheet)
        }
        .toast(isPresented: $reportSent, message: "Reporte enviado. Lo revisaremos pronto.")
        .task {
            await loadInitialChat()
        }
        .onDisappear {
            dlog("🔌 [presence] chat onDisappear — cancelling SSE (leaves 'online')")
            sseTask?.cancel()
            if ChatPresenceTracker.shared.activeChatMatchId == match.id {
                ChatPresenceTracker.shared.activeChatMatchId = nil
            }
        }
        // "En línea" debe significar "dentro del app/chat, listo para responder" — no solo
        // "el socket SSE aún no murió". Sin esto, al mandar la app a segundo plano el stream
        // sigue vivo hasta que iOS lo suspende (puede tardar), y el otro participante seguiría
        // viendo el punto verde aunque el usuario ya no esté mirando la pantalla.
        .onChange(of: scenePhase) { oldPhase, newPhase in
            dlog("📲 [presence] scenePhase \(oldPhase) → \(newPhase) (match=\(match.id.prefix(6)))")
            if newPhase == .background {
                dlog("🔌 [presence] app backgrounded — cancelling SSE so the other side sees 'offline'")
                sseTask?.cancel()
                buddyIsOnline = false
            } else if newPhase == .active, oldPhase == .background {
                dlog("🔌 [presence] app foregrounded — reconnecting SSE so the other side sees 'online' again")
                startSSE()
            }
        }
        // Notificación tapeada mientras el chat ya estaba en pantalla → recargar mensajes.
        // No llamar startSSE() si ya hay una conexión activa (evita dos SSE simultáneos
        // cuando foreground + push llegan al mismo tiempo).
        .onReceive(NotificationCenter.default.publisher(for: .openChatForMatch)) { note in
            guard note.userInfo?["match_id"] as? String == match.id else { return }
            Task {
                await loadMessages()
                if sseTask == nil || sseTask!.isCancelled { startSSE() }
            }
        }
        // Re-evalúa la card cada 60s (por si el tiempo supera los 10 min mientras el chat está abierto)
        .onReceive(Timer.publish(every: 60, on: .main, in: .common).autoconnect()) { _ in
            guard !closeCardDismissed, matchStatus != "completed" else { return }
            if shouldShowCloseCard { closeCardDismissed = false }
        }
        // Keyboard timing instrumentation — measures gap between FocusState change and actual keyboard animation
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillShowNotification)) { n in
            let t = KeyboardTiming.now()
            let duration = (n.userInfo?[UIResponder.keyboardAnimationDurationUserInfoKey] as? Double) ?? 0
            dlog("⌨️ [keyboard] willShow t=\(String(format: "%.3f", t.truncatingRemainder(dividingBy: 1000))) animDuration=\(String(format: "%.2f", duration))s")
            if let tap = lastTapTimestamp {
                dlog("⏱ [keyboard] tap→willShow delta = \(String(format: "%.1f", (t - tap) * 1000))ms")
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardDidShowNotification)) { _ in
            let t = KeyboardTiming.now()
            dlog("⌨️ [keyboard] didShow t=\(String(format: "%.3f", t.truncatingRemainder(dividingBy: 1000)))")
            if let tap = lastTapTimestamp {
                dlog("⏱ [keyboard] tap→didShow TOTAL = \(String(format: "%.1f", (t - tap) * 1000))ms  ← this is what the user actually perceives")
            }
            if let state = keyboardSignpostState {
                KeyboardTiming.signposter.endInterval("TapToKeyboard", state)
                keyboardSignpostState = nil
            }
            lastTapTimestamp = nil
        }
        .alert("No se pudo enviar", isPresented: $sendFailed) {
            Button("OK", role: .cancel) {}
        } message: {
            Text("El mensaje no se envió. Inténtalo de nuevo.")
        }
        .alert("Sin acceso a tu ubicación", isPresented: $locationFailed) {
            Button("Abrir ajustes") {
                if let url = URL(string: UIApplication.openSettingsURLString) {
                    UIApplication.shared.open(url)
                }
            }
            Button("Cancelar", role: .cancel) {}
        } message: {
            Text("Permite el acceso a tu ubicación en Ajustes para compartirla.")
        }
        // Confirmación simple para el buddy (no responde encuesta)
        .alert("¿Cerrar acompañamiento?", isPresented: $showCloseConfirm) {
            Button("Cancelar", role: .cancel) {}
            Button("Cerrar", role: .destructive) {
                Task { await closeAsHelper() }
            }
        } message: {
            // Este alert lo ve el buddy, así que `buddyName` es el viajero:
            // el texto va en segunda persona, sobre lo que deja de hacer QUIEN
            // cierra. Con la redacción del viajero quedaba al revés.
            Text("Dejarás de acompañar a \(buddyName). Podrás recibir nuevas solicitudes.")
        }
        // Keyboard pre-warmer: pays the iOS keyboard subsystem init cost (~400–800ms on
        // real device) during the chat's appear transition — the right moment because:
        //   1. The user already tapped "Hablar con un buddy" / opened the chat — there is
        //      clear intent to write; the Home screen remains completely unaware of this.
        //   2. The user is reading messages for several seconds before typing — the init
        //      runs in the background with zero visual artifact (inputView = UIView() means
        //      UIKit shows no keyboard UI, only initialises the text-input service).
        //   3. Only runs once per process lifetime (KeyboardPrewarmer.hasWarmed guard).
        .background(KeyboardPrewarmer())
    }

    // MARK: Piezas del body (extraídas sin cambiar nada: mismo estado, mismo orden)

    /// Cabecera: volver, avatar, nombre/estado y menú de opciones.
    private var chatHeader: some View {
            HStack(spacing: 12) {
                Button { Haptic.light(); dismiss() } label: {
                    Image(systemName: "chevron.left")
                        .font(.system(size: 17, weight: .semibold))
                        .foregroundStyle(Color.ink)
                        .frame(width: 44, height: 44)
                        .backHitArea()
                }
                .buttonStyle(.pressable)
                .padding(.leading, -10)   // mantiene el glifo cerca del borde pese al target 44

                // Avatar
                ZStack(alignment: .bottomTrailing) {
                    if let url = buddyAvatarUrl {
                        CachedImage(urlString: url) { img in
                            img.resizable().scaledToFill()
                        } placeholder: {
                            Circle().fill(Color.sandLight)
                                .overlay(Text(buddyInitials).font(.system(size: 14, weight: .bold)).foregroundStyle(Color.sand))
                        }
                        .frame(width: 38, height: 38)
                        .clipShape(Circle())
                    } else {
                        Circle()
                            .fill(Color.sandLight)
                            .frame(width: 38, height: 38)
                            .overlay(
                                Text(buddyInitials)
                                    .font(.system(size: 14, weight: .bold))
                                    .foregroundStyle(Color.sand)
                            )
                    }
                }

                VStack(alignment: .leading, spacing: 1) {
                    Text(buddyName)
                        .font(BT.headline)
                        .foregroundStyle(Color.ink)
                    HStack(spacing: 4) {
                        if buddyIsOnline {
                            Circle()
                                .fill(Color.onlineGreen)
                                .frame(width: 7, height: 7)
                        }
                        Text(buddyIsOnline ? "en línea" : (isCurrentUserBuddy ? "Tu viajero" : "Tu buddy"))
                            .font(BT.caption1)
                            .foregroundStyle(buddyIsOnline ? Color.onlineGreen : Color.inkMuted)
                        // Desde dónde piden ayuda. Va aquí arriba porque un
                        // buddy puede tener varias ciudades abiertas a la vez
                        // y necesita saberlo sin salir de la conversación.
                        if let place = helpPlace {
                            Text("·").font(BT.caption1).foregroundStyle(Color.inkMuted)
                            Text(place)
                                .font(BT.caption1)
                                .foregroundStyle(Color.inkMuted)
                                .lineLimit(1)
                        }
                    }
                }

                Spacer()

                Menu {
                    if matchStatus != "completed" {
                        Button(role: .destructive) {
                            requestClose()
                        } label: {
                            Label("Cerrar apoyo", systemImage: "checkmark.circle")
                        }
                    }
                    Divider()
                    Button(role: .destructive) {
                        activeSheet = .report
                    } label: {
                        Label("Reportar usuario", systemImage: "flag")
                    }
                } label: {
                    Image(systemName: "ellipsis")
                        .font(.system(size: 17, weight: .medium))
                        .foregroundStyle(Color.ink)
                        .frame(width: 36, height: 36)
                        .contentShape(Rectangle())
                }
                .accessibilityLabel("Opciones de conversación")
            }
            .padding(.horizontal, Spacing.edge)
            .padding(.vertical, 12)
            .background(Color.surface)
            .overlay(alignment: .bottom) { Divider() }
    }

    /// Aviso de acompañamiento dedicado.
    private var dedicatedBanner: some View {
            Text(isCurrentUserBuddy
                 ? "Estás acompañando a \(buddyName). Respóndele con calma; cuando todo esté resuelto, cierra el apoyo."
                 : "\(buddyName) está dedicado solo a ti. Cierra el ciclo cuando termines para que pueda ayudar a otro viajero.")
                .font(BT.caption1)
                .foregroundStyle(Color.brand)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
                .background(Color.sageTint, in: RoundedRectangle(cornerRadius: 14))
                .padding(.horizontal, Spacing.edge)
                .padding(.top, 10)
    }

    /// Lista de mensajes (LazyVStack) con carga de anteriores, tarjeta de cierre y audio optimista.
    private var messageList: some View {
            LazyVStack(spacing: 0) {
                // Load-more trigger at top of list
                if hasMoreMessages {
                    ProgressView()
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 12)
                        .onAppear {
                            // Only load older messages once the initial scroll
                            // to the bottom has completed. Before that moment the
                            // ProgressView is technically "visible" at the top of
                            // the unscrolled LazyVStack, and firing here causes a
                            // duplicate fetch + multiple competing scrollTo calls.
                            guard initialScrollDone else { return }
                            Task { await loadMoreMessages() }
                        }
                }
                if messages.isEmpty && initialCategory == nil {
                    welcomeMessage.padding(.top, Spacing.xl)
                }
                // La tarjeta de tema ya estaba en pantalla en la vista
                // de espera. Si aquí esperáramos al POST, el hilo se
                // vería vacío ~500ms y la conversación parecería
                // empezar de cero justo cuando llega el buddy. Se pinta
                // localmente hasta que el mensaje real ocupa su lugar.
                if let cat = initialCategory, !hasCategoryCardMessage {
                    HStack {
                        Spacer(minLength: 40)
                        CategoryCardBubble(key: cat, isMe: true)
                    }
                    .padding(.horizontal, Spacing.edge)
                    .padding(.top, Spacing.xl)
                }
                ForEach(Array(messages.enumerated()), id: \.element.id) { i, msg in
                    messageRow(msg: msg, index: i)
                }
                // Card de cierre de ciclo
                if shouldShowCloseCard {
                    CloseCycleCard(buddyName: buddyName, isHelper: isCurrentUserBuddy) {
                        requestClose()
                    } onKeepOpen: {
                        // "tengo otra pregunta" — dismiss card
                        withAnimation { closeCardDismissed = true }
                    }
                    .padding(.top, 8)
                    .padding(.bottom, 4)
                    .transition(.opacity.combined(with: .move(edge: .bottom)))
                }

                // Burbuja optimista — aparece al soltar el mic, desaparece cuando llega por SSE
                if let localURL = pendingAudioLocalURL {
                    AudioPlayerBubble(audioUrl: localURL.absoluteString, isMe: true)
                    .accessibilityLabel("Mensaje de audio enviando…")
                    .padding(.bottom, 4)
                    .overlay(alignment: .bottomTrailing) {
                        // Indicador de "enviando…"
                        ProgressView()
                            .scaleEffect(0.6)
                            .padding(.trailing, 6)
                            .padding(.bottom, 10)
                    }
                    .transition(.opacity.combined(with: .move(edge: .bottom)))
                }
                Color.clear.frame(height: 1).id(bottomID)
                    .onAppear   { isNearBottom = true  }
                    .onDisappear { isNearBottom = false }
            }
            .padding(.horizontal, Spacing.edge)
            .padding(.vertical, Spacing.md)
    }

    /// Insignia «↓ N nuevos» mientras se lee el historial.
    @ViewBuilder
    private func newMessagesBadge(proxy: ScrollViewProxy) -> some View {
            if unseenCount > 0 {
                Button {
                    unseenCount = 0
                    isNearBottom = true
                    withAnimation(.easeOut(duration: 0.25)) {
                        proxy.scrollTo(bottomID, anchor: .bottom)
                    }
                } label: {
                    Label(
                        unseenCount == 1 ? "1 nuevo" : "\(unseenCount) nuevos",
                        systemImage: "chevron.down"
                    )
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(Color.white)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
                    .background(Color.brand, in: Capsule())
                    .shadow(color: .black.opacity(0.18), radius: 4, y: 2)
                }
                .padding(.bottom, 12)
                .transition(.scale.combined(with: .opacity))
                .animation(.spring(duration: 0.3), value: unseenCount)
            }
    }

    private func handleMessageCountChange(from oldCount: Int, to newCount: Int, proxy: ScrollViewProxy) {
            if !initialScrollDone {
                // ── First load: jump to bottom instantly, zero animation ──
                // withAnimation(nil) suppresses the animation context so the
                // scroll is a hard jump, not the slide-from-top the user would
                // otherwise see (the WhatsApp anti-pattern).
                withAnimation(nil) { proxy.scrollTo(bottomID, anchor: .bottom) }
                initialScrollDone = true
                isNearBottom = true
                dlog("⏱ [scroll] initial jump done — \(newCount) messages")
            } else if !isLoadingMore && newCount > oldCount {
                // ── New message appended (SSE / send) ────────────────────
                if isNearBottom {
                    // User is at the bottom: scroll them to the new message
                    withAnimation(.easeOut(duration: 0.2)) { proxy.scrollTo(bottomID, anchor: .bottom) }
                } else {
                    // User is reading history: show a "N nuevos" badge instead
                    unseenCount += (newCount - oldCount)
                    dlog("📬 [scroll] \(newCount - oldCount) new msg(s) while reading — unseenCount=\(unseenCount)")
                }
            }
            // Load-more prepends older messages (isLoadingMore == true):
            // position is restored by onChange(of: prependAnchorId) below.
    }

    private func handleInputFocusChange(_ focused: Bool, proxy: ScrollViewProxy) {
            let t = KeyboardTiming.now()
            dlog("⌨️ [focus] inputFocused → \(focused) t=\(String(format: "%.3f", t.truncatingRemainder(dividingBy: 1000)))")
            if focused, let tap = lastTapTimestamp {
                dlog("⏱ [keyboard] tap→focus delta = \(String(format: "%.1f", (t - tap) * 1000))ms")
            }
            dlog("🎙️ [mic] inputFocused changed → \(focused) (isRecording=\(recVM.isRecording))")
            // If the keyboard was dismissed while actively recording, restore it
            // immediately. AVAudioSession activation (.playAndRecord) can interrupt
            // the system audio session and cause UIKit to resign first-responder,
            // which would collapse the input bar and move the mic button down.
            if !focused && recVM.isRecording {
                inputFocused = true
                dlog("🎙️ [mic] inputFocused restored — keeping keyboard up during recording")
                return
            }
            // When the keyboard appears and the user was already at the bottom,
            // scroll explicitly to pin the last message just above the input bar.
            // The safeAreaInset handles the geometry automatically, but
            // UIKit's contentOffset adjustment has ~1 frame of lag — this
            // call eliminates that lag so the user never sees a gap.
            // If the user is reading history (isNearBottom == false), we must
            // NOT scroll them away from where they are.
            guard focused && isNearBottom else { return }
            // 1-frame delay: let the safeAreaInset height update propagate first
            // so scrollTo targets the correct final position.
            DispatchQueue.main.async {
                withAnimation(.easeOut(duration: 0.25)) {
                    proxy.scrollTo(bottomID, anchor: .bottom)
                }
            }
    }

    @ViewBuilder
    private func sheetContent(_ sheet: ChatSheet) -> some View {
            switch sheet {
            case .closeFeedback:
                CloseFeedbackSheet(buddyName: buddyName, buddyAvatarUrl: buddyAvatarUrl) { feeling, pressure in
                    activeSheet = nil
                    Task { await closeMatch(feeling: feeling, pressure: pressure) }
                } onDismiss: {
                    activeSheet = nil
                }
            case .report:
                ReportUserSheet(
                    buddyName: buddyName,
                    matchId: match.id,
                    reportedUserId: (isCurrentUserBuddy ? match.traveler?.id : match.buddy?.id) ?? ""
                ) {
                    activeSheet = nil
                    reportSent = true
                }
            case .attach:
                attachSheet
                    .presentationDetents([.height(220)])
                    .presentationDragIndicator(.visible)
                    .presentationBackground(Color.canvas)
            case .camera:
                PhotoCaptureView { datas in
                    if let data = datas.first { Task { await sendImage(data: data) } }
                }
            case .placePicker:
                PlacePickerSheet(destinationId: resolvedDestinationId) { name, lat, lng in
                    activeSheet = nil
                    Task {
                        let content = "place:\(lat)|\(lng)|\(name)|"
                        do {
                            let msg = try await APIClient.shared.sendMessage(matchId: match.id, content: content)
                            await MainActor.run { messages.append(msg) }
                        } catch {
                            dlog("⚠️ [chat] sendMessage(place) falló: \(error)")
                        }
                    }
                }
            }
    }

    /// Carga inicial al abrir el chat: caché, red, tarjeta de tema, SSE y leído.
    private func loadInitialChat() async {
            matchStatus = match.status
            ChatPresenceTracker.shared.activeChatMatchId = match.id

            // ── Synchronous: instant ──────────────────────────────────────────
            resolvedDestinationId = journey?.destination?.id ?? journey?.destinationId

            // ── 1. Show cached history immediately (0ms) ─────────────────────
            // ChatStore.messageCache holds the last N messages fetched or received
            // via SSE for this match. Reading it here makes re-opening an already-
            // visited chat feel instant: the conversation appears before the network
            // response arrives.
            // initialScrollDone starts false → onChange(messages.count) will fire
            // and trigger the instant no-animation scroll-to-bottom.
            let cached = ChatStore.shared.cachedHistory(for: match.id)
            if let cached, !cached.isEmpty {
                messages = cached
                dlog("⏱ [chat] cache hit — \(cached.count) msgs shown instantly")
            }

            // ── 2. Background fetch (network) ────────────────────────────────
            // loadMessages() now merges new arrivals into the array instead of
            // replacing it, so a cache hit above doesn't lose its scroll state.
            // fetchHelpRequestInfo runs concurrently (only needed when no journey).
            if resolvedDestinationId == nil {
                async let destFetch = APIClient.shared.fetchHelpRequestInfo(requestId: match.requestId)
                await loadMessages()
                resolvedDestinationId = (try? await destFetch)?.destinationId
            } else {
                await loadMessages()
            }

            // ── category_card send ───────────────────────────────────────────
            // Kept sequential (before startSSE) to avoid a timing race:
            // if SSE starts first and the server echoes the category_card message
            // back on the stream before sendMessage() returns, the SSE path
            // (which has a dedup guard) appends it; then sendMessage() returns the
            // same message and the direct append would create a duplicate.
            // Keeping this before startSSE() eliminates that window entirely.
            if let cat = initialCategory {
                do {
                    let msg = try await APIClient.shared.sendMessage(matchId: match.id, content: "category_card:\(cat)")
                    if !messages.contains(where: { $0.id == msg.id }) {
                        messages.append(msg)
                    }
                } catch {
                    dlog("⚠️ [chat] sendMessage(category_card) falló: \(error)")
                }
            }

            // ── SSE starts AFTER loadMessages() ─────────────────────────────
            // Race condition avoided: if SSE started before loadMessages(),
            // a message arriving on the stream before loadMessages() completes
            // would be appended to `messages`; then the merge in loadMessages()
            // would already include it (dedup by id), so the SSE append would
            // be a no-op. Keeping SSE after loadMessages() costs ~0ms with
            // zero correctness risk.
            startSSE()

            // ── Fire-and-forget: don't block the UI ─────────────────────────
            // markMessagesRead is housekeeping that doesn't affect visible state.
            // ChatStore.load is intentionally NOT called here: the SSE connection
            // already delivers real-time updates, and calling load() would trigger
            // parallel /messages fetches + a full parent re-render cascade.
            // ChatStore.load() is only called when leaving the chat (closeMatch /
            // closeAsHelper / SSE match-completed event) so the chat list badge
            // and last-message preview update at the right moment.
            Task { await APIClient.shared.markMessagesRead(matchId: match.id) }
    }

    /// Enruta el cierre según el rol: el buddy confirma; el viajero responde la
    /// encuesta de cierre.
    private func requestClose() {
        if isCurrentUserBuddy { showCloseConfirm = true }
        else                  { activeSheet = .closeFeedback }
    }

    // ── Conexión cerrada ─────────────────────────────────────────────
    private var closedBar: some View {
        HStack(spacing: 8) {
            Image(systemName: "checkmark.circle.fill")
                .foregroundStyle(Color.brand)
                .font(.system(size: 15))
            Text("Conexión cerrada · gracias por usar Buddy")
                .font(BT.subhead)
                .foregroundStyle(Color.inkMuted)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 16)
        .background(Color.surface)
        .overlay(alignment: .top) { Divider() }
    }

    // ── WhatsApp-style input bar ──────────────────────────────────────
    // KEY INVARIANT: TextField stays in the view tree at all times (opacity 0 when
    // recording). This prevents the keyboard from dismissing on recording start,
    // which is what causes the mic button to "jump" when the keyboard slides away.
    // The + button is also always in the tree (opacity 0 when recording) so the
    // HStack never redistributes its widths.
    private var chatInputBar: some View {
        let hasText   = !inputText.trimmingCharacters(in: .whitespaces).isEmpty
        let recording = recVM.isRecording
        let cancelled = micDragX < -80

        return VStack(spacing: 0) {
            if isSendingImage {
                HStack(spacing: 6) {
                    ProgressView().scaleEffect(0.75)
                    Text("Enviando imagen…")
                        .font(BT.caption1)
                        .foregroundStyle(Color.inkMuted)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, Spacing.edge)
                .padding(.vertical, 6)
            }
            Divider()
            HStack(spacing: 8) {

                // ── Left: + button — always in layout, invisible while recording ──
                Button {
                    Haptic.light()
                    inputFocused = false
                    activeSheet = .attach
                } label: {
                    Image(systemName: "plus")
                        .font(.system(size: 17, weight: .semibold))
                        .foregroundStyle(Color.inkMuted)
                        .frame(width: 38, height: 38)
                        .background(Color.canvas)
                        .clipShape(Circle())
                        .overlay(Circle().stroke(Color.border, lineWidth: 1))
                }
                .opacity(recording ? 0 : 1)
                .allowsHitTesting(!recording)
                .accessibilityLabel("Adjuntar archivo")

                // ── Center: TextField always in tree; recording UI overlaid ──
                ZStack(alignment: .leading) {
                    // TextField always present — keeps keyboard anchored.
                    // allowsHitTesting is intentionally NOT disabled during recording:
                    // disabling it on a first-responder UITextField causes UIKit to
                    // resign first responder, which collapses the keyboard and moves
                    // the mic button. The recording overlay above absorbs gestures.
                    TextField("escríbele a \(buddyName)…", text: $inputText, axis: .vertical)
                        .font(BT.body)
                        .lineLimit(4)
                        .foregroundStyle(Color.ink)
                        .focused($inputFocused)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 10)
                        .background(Color.canvas)
                        .clipShape(Capsule())
                        .overlay(Capsule().stroke(Color.border, lineWidth: 1))
                        .opacity(recording ? 0 : 1)
                        // Raw tap timestamp — fires on touch-down, before FocusState even
                        // updates. simultaneousGesture so it never steals the tap from
                        // the TextField's own first-responder handling.
                        .simultaneousGesture(
                            TapGesture().onEnded {
                                let t = KeyboardTiming.now()
                                lastTapTimestamp = t
                                keyboardSignpostState = KeyboardTiming.signposter.beginInterval("TapToKeyboard")
                                dlog("👆 [keyboard] raw tap t=\(String(format: "%.3f", t.truncatingRemainder(dividingBy: 1000)))")
                            }
                        )

                    // Recording UI fades in over the TextField, same frame
                    if recording {
                        HStack(spacing: 0) {
                            HStack(spacing: 6) {
                                Circle()
                                    .fill(Color.errorRed)
                                    .frame(width: 8, height: 8)
                                    .opacity(recVM.seconds % 2 == 0 ? 1 : 0.3)
                                    .animation(
                                        .easeInOut(duration: 0.5).repeatForever(autoreverses: true),
                                        value: recVM.seconds
                                    )
                                Text(fmtSecs(recVM.seconds))
                                    .font(.system(size: 15, weight: .semibold, design: .monospaced))
                                    .foregroundStyle(Color.ink)
                            }
                            Spacer()
                            HStack(spacing: 4) {
                                Image(systemName: "chevron.left")
                                    .font(.system(size: 12, weight: .medium))
                                Text("Desliza para cancelar")
                                    .font(BT.callout)
                            }
                            .foregroundStyle(cancelled ? Color.errorRed : Color.inkMuted)
                            .offset(x: max(micDragX * 0.6, -110))
                            .animation(.interactiveSpring(), value: micDragX)
                            Spacer()
                        }
                        .padding(.horizontal, 14)
                        .padding(.vertical, 10)
                        .transition(.opacity)
                    }
                }
                .animation(.easeInOut(duration: 0.15), value: recording)

                // ── Right: send (text mode) OR mic (no text / recording) ──
                if hasText && !recording {
                    Button {
                        guard !isSending else { return }
                        isSending = true
                        Task {
                            defer { isSending = false }
                            await sendMessage()
                        }
                    } label: {
                        Image(systemName: "arrow.up")
                            .font(.system(size: 17, weight: .bold))
                            .foregroundStyle(.white)
                            .frame(width: 42, height: 42)
                            .background(isSending ? Color.teal.opacity(0.4) : Color.teal)
                            .clipShape(Circle())
                    }
                    .disabled(isSending)
                    .accessibilityLabel("Enviar mensaje")
                    .transition(.scale.combined(with: .opacity))
                } else if !hasText {
                    // Mic button — single persistent gesture; never removed from tree
                    ZStack {
                        // Pulsing halo while recording
                        Circle()
                            .fill(cancelled ? Color.errorRed.opacity(0.15) : Color.teal.opacity(0.15))
                            .frame(width: 54, height: 54)
                            .scaleEffect(recording ? 1.12 : 0.01)
                            .animation(
                                recording
                                    ? .easeInOut(duration: 0.6).repeatForever(autoreverses: true)
                                    : .easeOut(duration: 0.15),
                                value: recording
                            )

                        Image(systemName: "mic.fill")
                            .font(.system(size: recording ? 22 : 18, weight: .medium))
                            .foregroundStyle(
                                recording ? (cancelled ? Color.errorRed : Color.teal) : Color.inkMuted
                            )
                            .frame(width: 42, height: 42)
                            .background(
                                recording
                                    ? (cancelled ? Color.errorRed.opacity(0.1) : Color.teal.opacity(0.1))
                                    : Color.canvas
                            )
                            .clipShape(Circle())
                            .overlay(!recording ? Circle().stroke(Color.border, lineWidth: 1) : nil)
                            .animation(.spring(response: 0.25, dampingFraction: 0.7), value: recording)
                    }
                    .accessibilityLabel(recVM.isRecording ? "Grabando. Desliza para cancelar." : "Grabar mensaje de voz")
                    .accessibilityHint(recVM.isRecording ? "" : "Mantén presionado para grabar")
                    .gesture(
                        DragGesture(minimumDistance: 0)
                            .updating($micDragX) { val, state, _ in
                                state = min(0, val.translation.width)
                            }
                            .onChanged { _ in
                                guard micHoldTask == nil, !recVM.isRecording else { return }
                                let wasKeyboardOpen = inputFocused
                                keyboardWasOpenOnRecordStart = wasKeyboardOpen
                                dlog("🎙️ [mic] onChanged — inputFocused=\(wasKeyboardOpen) isRecording=\(recVM.isRecording)")
                                // Do NOT dismiss keyboard here — it would move the input bar
                                // (and the mic button with it) while the user is pressing.
                                // Keyboard is dismissed in stopAndSendAudio / cancel instead.
                                micHoldTask = Task {
                                    // 150ms: tap releases before this → nothing happens
                                    dlog("🎙️ [mic] sleeping 150ms — keyboardWasOpen=\(wasKeyboardOpen)")
                                    try? await Task.sleep(nanoseconds: 150_000_000)
                                    if Task.isCancelled {
                                        dlog("🎙️ [mic] task cancelled during 150ms sleep — gesture ended too early")
                                        return
                                    }
                                    dlog("🎙️ [mic] calling recVM.start()")
                                    let ok = await recVM.start()
                                    dlog("🎙️ [mic] recVM.start() → \(ok)")
                                    if ok { Haptic.medium() }
                                    await MainActor.run { micHoldTask = nil }
                                }
                            }
                            .onEnded { val in
                                let tx = val.translation.width
                                let wasRecording = recVM.isRecording
                                let hadTask = micHoldTask != nil
                                dlog("🎙️ [mic] onEnded — tx=\(Int(tx)) isRecording=\(wasRecording) hadTask=\(hadTask)")
                                micHoldTask?.cancel()
                                micHoldTask = nil
                                guard recVM.isRecording else {
                                    dlog("🎙️ [mic] onEnded — not recording (tap too short or start failed)")
                                    return
                                }
                                if tx < -80 {
                                    dlog("🎙️ [mic] onEnded — cancelled by slide (tx=\(Int(tx))) keyboardWasOpen=\(keyboardWasOpenOnRecordStart)")
                                    // Only close keyboard if it wasn't open before recording started.
                                    // If the user had the keyboard up, we restore it after cancel.
                                    if !keyboardWasOpenOnRecordStart { inputFocused = false }
                                    recVM.cancel()
                                    Haptic.light()
                                } else {
                                    dlog("🎙️ [mic] onEnded — sending audio")
                                    Task { await stopAndSendAudio() }
                                }
                            }
                    )
                }
            }
            .padding(.horizontal, Spacing.edge)
            .padding(.vertical, 10)
            .background(Color.surface)
            .animation(.spring(response: 0.25, dampingFraction: 0.8), value: hasText)
        }
        .photosPicker(isPresented: $showPhotoPicker, selection: Binding(
            get: { [] },
            set: { items in
                if let item = items.first {
                    Task { await sendPickedPhoto(item) }
                }
            }
        ), maxSelectionCount: 1, matching: .images)
    }

    private var attachSheet: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("Compartir")
                .font(BT.footnoteBold)
                .foregroundStyle(Color.inkMuted)
                .padding(.horizontal, Spacing.edge)
                .padding(.top, Spacing.lg)
                .padding(.bottom, Spacing.md)

            HStack(spacing: 0) {
                attachOption(icon: "photo", label: "Fotos", color: .brand) {
                    activeSheet = nil
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { showPhotoPicker = true }
                }
                attachOption(icon: "camera", label: "Cámara", color: .brand) {
                    activeSheet = nil
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { activeSheet = .camera }
                }
                attachOption(icon: "location", label: "Ubicación", color: .brand) {
                    activeSheet = nil
                    Task { await sendLocation() }
                }
                attachOption(icon: "map", label: "Locaciones", color: .brand) {
                    activeSheet = nil
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { activeSheet = .placePicker }
                }
            }
            .padding(.horizontal, Spacing.edge)
            .padding(.bottom, Spacing.xl)
        }
    }

    private func attachOption(icon: String, label: String, color: Color, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 8) {
                ZStack {
                    // Misma insignia que Inicio: pale sage, ícono forest.
                    RoundedRectangle(cornerRadius: 16)
                        .fill(Color.paleSage)
                        .frame(width: 58, height: 58)
                    Image(systemName: icon)
                        .font(.system(size: 22, weight: .regular))
                        .foregroundStyle(color)
                }
                Text(label)
                    .font(BT.caption1)
                    .foregroundStyle(Color.ink)
            }
            .frame(maxWidth: .infinity)
        }
        .buttonStyle(.plain)
    }

    private func sendPickedPhoto(_ item: PhotosPickerItem) async {
        dlog("📷 [chat] sendPickedPhoto — loading transferable…")
        guard let data = try? await item.loadTransferable(type: Data.self) else {
            dlog("❌ [chat] sendPickedPhoto — loadTransferable falló (nil)")
            return
        }
        dlog("📷 [chat] sendPickedPhoto — data cargada: \(data.count / 1024) KB")
        await sendImage(data: data)
    }

    private func sendImage(data: Data) async {
        dlog("📤 [chat] sendImage — \(data.count / 1024) KB → matchId=\(match.id)")
        await MainActor.run { isSendingImage = true }
        let clientId = UUID().uuidString
        do {
            let msg = try await APIClient.shared.uploadChatImage(matchId: match.id, imageData: data, clientMessageId: clientId)
            dlog("✅ [chat] sendImage — mensaje recibido id=\(msg.id) imageUrl=\(msg.imageUrl ?? "nil")")
            await MainActor.run { messages.append(msg) }
        } catch {
            dlog("❌ [chat] sendImage — error: \(error)")
            await MainActor.run { sendFailed = true }
        }
        await MainActor.run { isSendingImage = false }
    }

    private var welcomeMessage: some View {
        VStack(spacing: Spacing.sm) {
            Circle()
                .fill(Color.sandLight)
                .frame(width: 64, height: 64)
                .overlay {
                    if let urlStr = buddyAvatarUrl {
                        CachedImage(urlString: urlStr) { img in img.resizable().scaledToFill() }
                            placeholder: { Color.sandLight }
                            .clipShape(Circle())
                    } else {
                        Text(buddyInitials)
                            .font(.system(size: 22, weight: .bold))
                            .foregroundStyle(Color.sand)
                    }
                }
            Text(isCurrentUserBuddy ? "Acompañando a \(buddyName)" : "Conectado con \(buddyName)")
                .font(BT.title3).foregroundStyle(Color.ink)
            Text(isCurrentUserBuddy
                 ? "Puedes ayudar a \(buddyName) con lo que necesite al llegar."
                 : "Tu buddy te ayudará con todo en \(journey?.destination?.name ?? "tu destino").")
                .font(BT.callout).foregroundStyle(Color.inkMuted).multilineTextAlignment(.center)
        }
        .padding(Spacing.edge)
    }

    private func dateSeparator(_ date: Date?) -> some View {
        let label = date.map { BuddyMessageBubble.dateSepFormatter.string(from: $0) } ?? ""
        return Text(label)
            .font(BT.caption1)
            .foregroundStyle(Color.inkMuted)
            .frame(maxWidth: .infinity)
            .padding(.vertical, Spacing.md)
    }

    private func sameDay(_ a: Date?, _ b: Date?) -> Bool {
        guard let a, let b else { return false }
        return Calendar.current.isDate(a, inSameDayAs: b)
    }

    /// Extracted from ForEach to keep BuddyChatView.body small enough for the
    /// Swift type-checker. Complex ViewBuilder expressions with nested conditions,
    /// local lets, and chained modifiers can exceed the type-check budget when
    /// inlined directly inside a large body.
    @ViewBuilder
    private func messageRow(msg: APIMessage, index i: Int) -> some View {
        if i == 0 || !sameDay(messages[i-1].createdAt, msg.createdAt) {
            dateSeparator(msg.createdAt)
        }
        let isMe = msg.senderId != nil && msg.senderId == effectiveUserId
        let prevSame = i > 0 && messages[i-1].senderId == msg.senderId
        BuddyMessageBubble(message: msg, isMe: isMe, onDismissSheet: { dismiss() })
            .equatable()  // skips body re-eval when message.id + isMe are unchanged
            .padding(.bottom, prevSame ? 4 : 12)
            .onAppear {
                #if DEBUG
                BuddyMessageBubble._appears += 1
                dlog("👁 [virtual] onAppear #\(BuddyMessageBubble._appears) idx=\(i) id=\(msg.id.prefix(6))")
                #endif
            }
    }

    private func loadMessages() async {
        let t0 = Date()
        do {
            let fetched = try await APIClient.shared.fetchMessages(matchId: match.id, limit: 30)
            let networkMs = Int(Date().timeIntervalSince(t0) * 1000)
            if messages.isEmpty {
                // Cold open (no cache) — simple assign
                messages = fetched
            } else {
                // Cache was pre-loaded — merge: keep any SSE messages that arrived
                // while the fetch was in flight, append fetched that aren't present
                let existingIds = Set(messages.map(\.id))
                let newOnes = fetched.filter { !existingIds.contains($0.id) }
                if !newOnes.isEmpty {
                    // Insert fetched (older) before the SSE-only tail
                    // fetched is sorted newest-last from the API
                    messages = fetched + messages.filter { msg in
                        !fetched.contains(where: { $0.id == msg.id })
                    }
                }
                dlog("⏱ [chat] loadMessages merge: \(fetched.count) fetched, \(newOnes.count) new, total=\(messages.count)")
            }
            hasMoreMessages = fetched.count == 30
            // Write to cache so next open is instant
            ChatStore.shared.updateCache(messages, for: match.id)
            dlog("⏱ [chat] loadMessages: \(fetched.count) msgs, network=\(networkMs)ms, cache written")
        } catch {
            dlog("❌ loadMessages error → \(error)")
        }
    }

    private func loadMoreMessages() async {
        guard hasMoreMessages, !isLoadingMore, let oldest = messages.first?.createdAt else { return }
        isLoadingMore = true
        isNearBottom = false  // user scrolled up to load history → don't auto-scroll on keyboard
        prependAnchorId = messages.first?.id  // capture before prepend for position restore
        defer { isLoadingMore = false }
        do {
            let fetched = try await APIClient.shared.fetchMessages(matchId: match.id, limit: 30, before: oldest)
            if fetched.isEmpty {
                hasMoreMessages = false
                prependAnchorId = nil
            } else {
                messages = fetched + messages
                hasMoreMessages = fetched.count == 30
                // Cache updated with full history
                ChatStore.shared.updateCache(messages, for: match.id)
            }
        } catch {
            dlog("❌ loadMoreMessages error → \(error)")
            prependAnchorId = nil
        }
    }

    // Debounce: 10 mensajes en ráfaga = 1 PATCH, no 10.
    private func scheduleMarkRead() {
        markReadTask?.cancel()
        markReadTask = Task {
            try? await Task.sleep(nanoseconds: 300_000_000)   // 300 ms
            guard !Task.isCancelled else { return }
            await APIClient.shared.markMessagesRead(matchId: match.id)
        }
    }

    private func sendMessage() async {
        let text = inputText.trimmingCharacters(in: .whitespaces)
        guard !text.isEmpty, let _ = effectiveUserId else { return }
        Haptic.light()
        inputText = ""
        // Genera clave sólo si es un envío nuevo (no un retry).
        // El retry reutiliza pendingSendKey para que el servidor devuelva
        // el mensaje ya creado en vez de duplicarlo.
        if pendingSendKey.isEmpty { pendingSendKey = UUID().uuidString }
        let key = pendingSendKey
        do {
            let msg = try await APIClient.shared.sendMessage(matchId: match.id, content: text, idempotencyKey: key)
            pendingSendKey = ""   // éxito — siguiente envío usa clave nueva
            messages.append(msg)
        } catch {
            // Restore text so the user can retry; pendingSendKey se mantiene para el retry
            inputText = text
            sendFailed = true
            dlog("❌ [chat] sendMessage failed: \(error)")
        }
        // ChatStore.load() omitted: SSE handles the delivered message bubble;
        // load() would fire 11 parallel network fetches for no visible benefit.
    }

    private func sendLocation() async {
        guard let loc = LocationService.current?.userLocation else {
            Haptic.light()
            await MainActor.run { locationFailed = true }
            return
        }
        guard effectiveUserId != nil else { return }
        isSendingLocation = true
        let lat = loc.coordinate.latitude
        let lng = loc.coordinate.longitude
        let content = "location:\(lat),\(lng)"
        do {
            let msg = try await APIClient.shared.sendMessage(matchId: match.id, content: content)
            messages.append(msg)
        } catch {
            dlog("⚠️ [chat] sendMessage(location) falló: \(error)")
        }
        isSendingLocation = false
    }

    private func stopAndSendAudio() async {
        dlog("🎙️ [mic] stopAndSendAudio() called — stopping recorder")
        // Set inputFocused = false BEFORE recVM.stop() publishes isRecording = false.
        // When isRecording goes false, SwiftUI re-renders and UIKit tries to restore
        // first responder to the TextField. Pre-emptively clearing focus blocks that.
        inputFocused = false
        guard let fileURL = recVM.stop() else {
            dlog("🎙️ [mic] stopAndSendAudio() — recVM.stop() returned nil (was cancelled)")
            return
        }
        dlog("🎙️ [mic] stopAndSendAudio() — uploading \(fileURL.lastPathComponent)")
        withAnimation(.spring(response: 0.3)) { pendingAudioLocalURL = fileURL }
        Haptic.light()
        let audioClientId = UUID().uuidString
        do {
            let msg = try await recVM.upload(fileURL: fileURL, matchId: match.id, clientMessageId: audioClientId)
            dlog("🎙️ [mic] stopAndSendAudio() — upload OK msgId=\(msg.id.prefix(8))")
            if !messages.contains(where: { $0.id == msg.id }) {
                messages.append(msg)
            }
            withAnimation(.easeOut(duration: 0.2)) { pendingAudioLocalURL = nil }
            try? FileManager.default.removeItem(at: fileURL)
        } catch {
            dlog("❌ [mic] audio send error: \(error)")
            withAnimation { pendingAudioLocalURL = nil }
            sendFailed = true // reuse same "No se pudo enviar" alert
        }
    }

    private func closeMatch(feeling: String, pressure: String) async {
        // El match puede estar ya en "completed" si fue el buddy quien cerró; ignoramos el error
        do {
            _ = try await APIClient.shared.updateMatchStatus(matchId: match.id, status: "completed")
        } catch {
            dlog("⚠️ [closeMatch] updateMatchStatus(completed) falló (puede estar ya cerrado): \(error)")
        }
        Task {
            try? await APIClient.shared.submitFeedback(matchId: match.id, feeling: feeling, commercialPressure: pressure)
        }
        FeedbackTracker.markSubmitted(match.id)   // viajero ya respondió → no volver a preguntar
        await MainActor.run {
            if ChatStore.shared.pendingFeedbackMatch?.id == match.id {
                ChatStore.shared.pendingFeedbackMatch = nil
            }
        }
        Haptic.success()
        Task { await ChatStore.shared.load() }
        NotificationCenter.default.post(name: .helpCompleted, object: nil)
        dismiss()
    }

    /// Cierre del buddy (quien ayuda): sin encuesta, solo marca completado.
    private func closeAsHelper() async {
        do {
            _ = try await APIClient.shared.updateMatchStatus(matchId: match.id, status: "completed")
        } catch {
            dlog("⚠️ [closeAsHelper] updateMatchStatus(completed) falló: \(error)")
        }
        Haptic.success()
        Task { await ChatStore.shared.load() }
        NotificationCenter.default.post(name: .helpCompleted, object: nil)
        dismiss()
    }

    private func fmtSecs(_ s: Int) -> String {
        "\(s / 60):\(String(format: "%02d", s % 60))"
    }

    private func startSSE() {
        dlog("📡 [presence] startSSE — opening chat stream (this device → 'online')")
        sseTask?.cancel()
        sseTask = Task {
            await connectSSE()
        }
    }

    private func connectSSE() async {
        guard let url = URL(string: "\(APIClient.shared.baseURL)/messages/\(match.id)/stream") else { return }
        var attempt = 0

        while !Task.isCancelled {
            // Reset presence on every (re)connect — corrected state arrives immediately via
            // the `presence` event the backend emits for already-online participants.
            await MainActor.run { buddyIsOnline = false }
            dlog("📡 [presence] connectSSE — connecting to \(url.path)")
            var request = URLRequest(url: url)
            if let token = Session.token {
                request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
            }
            request.timeoutInterval = 300 // 5 min — se reconecta si cae

            do {
                let (bytes, _) = try await URLSession.shared.bytes(for: request)
                attempt = 0   // conexión exitosa
                // Accumulate raw bytes so multi-byte UTF-8 characters (é, ñ, ü…) are not split
                var rawBuffer = Data()
                let newline2 = Data([0x0A, 0x0A]) // \n\n
                for try await byte in bytes {
                    guard !Task.isCancelled else { break }
                    rawBuffer.append(byte)
                    // SSE messages end with \n\n — only decode once the full frame is in the buffer
                    if rawBuffer.suffix(2) == newline2,
                       let chunk = String(data: rawBuffer, encoding: .utf8) {
                        rawBuffer = Data()
                        let lines = chunk.trimmingCharacters(in: .whitespacesAndNewlines)
                            .components(separatedBy: "\n")
                        var eventType = "message"
                        for line in lines {
                            if line.hasPrefix("event:") {
                                eventType = String(line.dropFirst(6)).trimmingCharacters(in: .whitespaces)
                            } else if line.hasPrefix("data:"),
                                      let data = String(line.dropFirst(5)).trimmingCharacters(in: .whitespaces).data(using: .utf8) {
                                if eventType == "match" {
                                    if let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                                       let newStatus = obj["status"] as? String,
                                       let matchId   = obj["id"] as? String,
                                       matchId == match.id,
                                       ["completed", "cancelled"].contains(newStatus) {
                                        await MainActor.run {
                                            // Actualiza el estado visible: cambia el input bar a "Conexión cerrada"
                                            matchStatus = newStatus
                                            // Solo el viajero recibe la encuesta; el buddy solo ve el chat cerrarse.
                                            if newStatus == "completed" && !isCurrentUserBuddy {
                                                NotificationCenter.default.post(name: .matchCompleted, object: nil)
                                            }
                                        }
                                        await ChatStore.shared.load()
                                    }
                                } else if eventType == "presence",
                                          let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                                          let presenceUserId = obj["userId"] as? String,
                                          let status          = obj["status"]  as? String,
                                          presenceUserId != effectiveUserId {
                                    dlog("🟢 [presence] other user \(presenceUserId) → \(status)")
                                    await MainActor.run { buddyIsOnline = status == "online" }
                                } else if let msg = try? JSONDecoder.buddy.decode(APIMessage.self, from: data) {
                                    await MainActor.run {
                                        if !messages.contains(where: { $0.id == msg.id }) {
                                            messages.append(msg)
                                        }
                                        // Keep the cache in sync so a future re-open is instant
                                        ChatStore.shared.appendToCache(msg, for: match.id)
                                    }
                                    scheduleMarkRead()
                                }
                            }
                        }
                    }
                }
            } catch {
                dlog("📡 [presence] SSE dropped (\(error.localizedDescription)) cancelled=\(Task.isCancelled)")
            }

            await sseBackoff(&attempt)
        }
    }
}

// Two BuddyChatView instances are "equal" for SwiftUI's optimization purposes
// when they represent the same match conversation. This lets .equatable() block
// body re-evaluation when ContactarBuddyView re-renders due to parent state
// changes (e.g. InicioView refreshTripState), avoiding 14-bubble cascade waves.
extension BuddyChatView: Equatable {
    static func == (lhs: BuddyChatView, rhs: BuddyChatView) -> Bool {
        lhs.match.id == rhs.match.id &&
        lhs.journey?.id == rhs.journey?.id &&
        lhs.initialCategory == rhs.initialCategory
    }
}
