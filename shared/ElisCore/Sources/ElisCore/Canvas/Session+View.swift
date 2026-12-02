import Foundation

extension Session {
    /// canvasPane is the pane the canvas shows on, by identity; nil with no canvas or once its pane is gone.
    public var canvasPane: OverlayPane? {
        guard let canvas else { return nil }
        if canvas.pane == paneIdentity { return .left }
        return canvas.pane == splitPaneIdentity ? .right : nil
    }

    /// restoreCanvas sets a saved canvas awaiting its agent; nil, or one whose pane the row no longer has, clears it.
    func restoreCanvas(_ saved: CanvasSnapshot?) {
        guard let saved, saved.pane == paneIdentity || saved.pane == splitPaneIdentity else { return canvas = nil }
        canvas = SessionCanvas(pane: saved.pane, level: saved.level, awaitingAgent: true)
    }

    /// paneCanvasVisible says the canvas stands in for `pane`'s terminal now.
    public func paneCanvasVisible(_ pane: OverlayPane) -> Bool { canvasPane == pane && content == .terminal }

    /// canvasTakesKeys says the canvas holds `pane`'s keys; under the lead cover the pane's terminal keeps them, so a
    /// key takes the lead as it does on a terminal pane.
    public func canvasTakesKeys(_ pane: OverlayPane) -> Bool {
        paneCanvasVisible(pane) && !ZmxLeadBook.shared.covered(pane: canvas?.pane)
    }

    /// canvasOwnsKeys says the canvas is what the user types into: shown on the focused pane with nothing over it.
    public var canvasOwnsKeys: Bool {
        !coverOverlayVisible && !scratchActive && focusedOverlayPane == nil && canvasTakesKeys(focusedPane)
    }

    /// canvasAvailable says the observed agent has a canvas; it never reads `agentPane`.
    public var canvasAvailable: Bool { runningAgent?.hasCanvas == true }

    /// identity names the pane `pane` addresses, nil for the scratch or a split that does not exist.
    func identity(of pane: StatusPane) -> UUID? {
        switch pane {
        case .left: paneIdentity
        case .right: splitPaneIdentity
        case .scratch: nil
        }
    }

    /// The surface on top and owning keyboard focus: an active PROGRAM overlay (full OR floating), else the
    /// scratch, else the focused pane's own overlay, else the active pane. The overlay renders above the
    /// scratch, and a full overlay or the scratch covers the panes (INCLUDING their pane overlays), so
    /// session-focus helpers route through this to keep first responder off a covered surface — except
    /// `TerminalSurfaceHost.focusIfNeeded`, which targets its own deck slot, already gated by `isActive`. nil while a
    /// pane overlay's slot is open but its surface has not realized yet; the bounded focus retries re-resolve
    /// a beat later, and nil under a page or the agent canvas, which hold no surface.
    ///
    /// A HUD in the slot is SKIPPED, which is what keeps it passive: roughly eight app focus-routing sites
    /// read this (sidebar click, session selection, overlay-close refocus), and handing any of them the HUD
    /// helper would take first responder off the session the message is about — the deck's exemptions one
    /// layer down.
    public var topmostSurface: (any TerminalSurface)? {
        if htmlOverlayVisible { return nil }
        if programOverlayVisible { return overlaySurface }
        if scratchActive { return scratchSurface }
        if let pane = focusedOverlayPane { return paneOverlaySurface(pane) }
        if canvasTakesKeys(focusedPane) { return nil }
        return activeSurface
    }

    /// Where pane-focus moves first responder when asked for `wantSplit`: under a session-wide cover the
    /// requested pane is hidden, so stay on `topmostSurface`; else the pane's OWN overlay when one covers it,
    /// so `session.focus right` cannot make a covered pane first responder; else nil under the agent canvas;
    /// else the pane itself. Returns nil for a covering pane overlay whose surface has not realized yet,
    /// leaving the retry to re-resolve. A HUD is no cover, so the requested pane stays reachable while one is up.
    public func focusTarget(wantSplit: Bool) -> (any TerminalSurface)? {
        if coverOverlayVisible || scratchActive { return topmostSurface }
        let pane: OverlayPane = wantSplit ? .right : .left
        if paneOverlayVisible(pane) { return paneOverlaySurface(pane) }
        if canvasTakesKeys(pane) { return nil }
        return wantSplit ? splitSurface : surface
    }
}
