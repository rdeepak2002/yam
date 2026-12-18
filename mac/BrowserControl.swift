import AppKit
import WebKit

private final class ClickMark: NSView {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

extension BrowserView {
    // Never post system events. Values enter WebKit as data in an isolated
    // world, so text cannot become script and focus cannot redirect input
    // to another panel or to the Mac's frontmost app.
    func performPanelAction(_ args: [String], width: Int, height: Int, expires: TimeInterval) async throws -> String {
        var values: [String: Any] = ["action": args.first ?? "", "x": 0, "y": 0, "value": "",
                                    "deadline": expires * 1000]
        switch args.first {
        case "click", "double_click":
            guard args.count == 3, let x = Int(args[1]), let y = Int(args[2]),
                  (0..<width).contains(x), (0..<height).contains(y) else {
                throw AgentPanelTools.Failure(reason: "Click inside the screenshot.")
            }
            values["x"] = (Double(x) + 0.5) / Double(width)
            values["y"] = (Double(y) + 0.5) / Double(height)
        case "type" where args.count == 2 && !args[1].isEmpty && args[1].utf8.count <= 4096:
            values["value"] = args[1]
        case "scroll" where args.count == 2 && Int(args[1]).map({ (-4096...4096).contains($0) }) == true:
            values["value"] = Int(args[1])
        case "key" where args.count == 2 && ["Enter", "Escape", "Tab", "Backspace", "ArrowUp", "ArrowDown",
                                               "ArrowLeft", "ArrowRight"].contains(args[1]):
            values["value"] = args[1]
        default:
            throw AgentPanelTools.Failure(reason: "Invalid browser action.")
        }
        let response = try await web.callAsyncJavaScript(Self.inputScript, arguments: values, in: nil,
                                                         contentWorld: .defaultClient)
        guard let message = response as? String else { throw AgentPanelTools.Failure(reason: "No page response.") }
        if message.hasPrefix("Error: ") { throw AgentPanelTools.Failure(reason: String(message.dropFirst(7))) }
        if let action = args.first, ["click", "double_click"].contains(action),
           let x = values["x"] as? Double, let y = values["y"] as? Double {
            showAgentClick(x: x, y: y)
        }
        return message
    }

    // A sibling overlay stays out of WebKit snapshots and the page's DOM.
    private func showAgentClick(x: Double, y: Double) {
        guard window != nil else { return }
        let point = NSPoint(x: web.frame.minX + x * web.frame.width, y: web.frame.maxY - y * web.frame.height)
        let mark = ClickMark(frame: NSRect(x: point.x - 12, y: point.y - 12, width: 24, height: 24))
        mark.wantsLayer = true
        mark.layer?.cornerRadius = 12
        mark.layer?.borderWidth = 2
        mark.layer?.borderColor = NSColor.controlAccentColor.cgColor
        mark.layer?.backgroundColor = NSColor.controlAccentColor.withAlphaComponent(0.24).cgColor
        addSubview(mark, positioned: .above, relativeTo: web)
        NSAnimationContext.runAnimationGroup { context in
            context.duration = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? 0 : 0.65
            mark.animator().alphaValue = 0
        } completionHandler: {
            Task { @MainActor in mark.removeFromSuperview() }
        }
    }

    private static let inputScript = """
    if (Date.now() > deadline || !['http:', 'https:'].includes(location.protocol))
        return 'Error: Take a new screenshot.';
    if (action === 'scroll') {
        window.scrollBy({top: value, behavior: 'instant'});
        return 'Scrolled. Take a new screenshot.';
    }
    const sensitive = el => el.matches('input[type=password],input[type=file],input[autocomplete~=one-time-code i]');
    const blocked = el => !el || el.closest(':disabled,[inert]') || sensitive(el);
    const frameError = 'Error: This editor is in a restricted frame. Use a same-origin editor in this pane.';
    let doc = document;
    if (action === 'click' || action === 'double_click') {
        let px = x * innerWidth, py = y * innerHeight;
        let target = doc.elementFromPoint(px, py);
        while (target?.matches('iframe,frame')) {
            if (blocked(target) || !target.contentDocument) return frameError;
            const rect = target.getBoundingClientRect();
            px = (px - rect.left) * target.offsetWidth / rect.width - target.clientLeft;
            py = (py - rect.top) * target.offsetHeight / rect.height - target.clientTop;
            doc = target.contentDocument;
            target = doc.elementFromPoint(px, py);
        }
        const control = target?.closest('label')?.control;
        if (blocked(target) || (control && blocked(control)))
            return 'Error: Choose an enabled control on the page.';
        const view = doc.defaultView;
        const send = (type, detail, buttons) => target.dispatchEvent(new view.MouseEvent(type, {
            bubbles:true, cancelable:true, composed:true, clientX:px, clientY:py, view, detail, buttons
        }));
        const count = action === 'double_click' ? 2 : 1;
        for (let detail = 1; detail <= count; ++detail) {
            if (!target.isConnected || doc.defaultView?.document !== doc || blocked(target)) break;
            const previous = doc.activeElement;
            if (send('mousedown', detail, 1) && doc.activeElement === previous) {
                const focus = target.closest('input,textarea,select,button,a[href],[tabindex],[contenteditable]');
                if (focus) focus.focus({preventScroll:true});
                else if (!previous?.matches('iframe,frame')) previous?.blur();
            }
            if (target.isConnected) send('mouseup', detail, 0);
            if (target.isConnected) send('click', detail, 0);
            if (detail === 2 && target.isConnected) send('dblclick', 2, 0);
        }
        return count === 2 ? 'Double-click sent. Check the result with screenshot.' : 'Clicked. Check the result with screenshot.';
    }
    // Canvas editors can keep a caret in an offscreen editing frame. Follow
    // only the browser's current focus chain. Never search for a hidden field.
    let el = doc.activeElement;
    while (el?.matches('iframe,frame')) {
        if (blocked(el) || !el.contentDocument) return frameError;
        doc = el.contentDocument;
        el = doc.activeElement;
    }
    if (blocked(el)) return 'Error: Choose an enabled, non-sensitive field or control first.';
    const editable = el.isContentEditable || doc.designMode === 'on' ||
        el.matches('textarea,input:not([type]),input[type=text],input[type=search],input[type=url],input[type=email],input[type=tel],input[type=number]');
    if (action === 'type') {
        if (!editable || el.readOnly) return 'Error: Click a text field or double_click the cell to edit it first.';
        // WebKit can issue a second replacement edit for smart quotes. Keep
        // this single insertion literal and restore the original attribute.
        const spelling = el.getAttribute('spellcheck');
        try {
            el.spellcheck = false;
            if (!doc.execCommand('insertText', false, value))
                return 'Error: This editor did not accept text. Check the caret.';
        } finally {
            if (spelling === null) el.removeAttribute('spellcheck');
            else el.setAttribute('spellcheck', spelling);
        }
        return 'Text sent. Verify the edit with screenshot before repeating it.';
    }
    const send = type => el.dispatchEvent(new doc.defaultView.KeyboardEvent(type,
        {key:value,code:value,bubbles:true,composed:true,cancelable:true}));
    if (send('keydown') && el === doc.activeElement) {
        if (value === 'Enter') {
            if (el.matches('button,a[href],input[type=submit]')) el.click();
            else if (el.matches('input') && el.form) el.form.requestSubmit();
            else if (editable) doc.execCommand('insertLineBreak');
        } else if (value === 'Backspace' && editable) doc.execCommand('delete');
        else if (value === 'Tab') {
            const nodes = [...doc.querySelectorAll('a[href],button,input,select,textarea,[tabindex],[contenteditable]')]
                .filter(n => n.tabIndex >= 0 && !n.disabled && n.getClientRects().length && !sensitive(n));
            nodes[(nodes.indexOf(el) + 1) % nodes.length]?.focus();
        } else if (value.startsWith('Arrow') && editable) {
            const direction = ['ArrowLeft','ArrowUp'].includes(value) ? 'backward' : 'forward';
            doc.getSelection()?.modify('move',direction,['ArrowUp','ArrowDown'].includes(value) ? 'line' : 'character');
        }
    }
    send('keyup');
    return 'Sent key. Check the result with screenshot.';
    """
}
