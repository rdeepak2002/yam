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
        case "click" where args.count == 3:
            guard let x = Int(args[1]), let y = Int(args[2]), (0..<width).contains(x), (0..<height).contains(y) else {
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
        if args.first == "click", let x = values["x"] as? Double, let y = values["y"] as? Double {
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
    const sensitive = el => el.matches('input[type=password],input[type=file],input[autocomplete=one-time-code]');
    if (action === 'click') {
        const px = x * innerWidth, py = y * innerHeight;
        const target = document.elementFromPoint(px, py);
        if (!target || target.closest('iframe,frame,:disabled,[inert]') || sensitive(target) ||
            (target.closest('label')?.control && sensitive(target.closest('label').control)))
            return 'Error: Choose an enabled control on the main page.';
        const focus = target.closest('input,textarea,select,button,a[href],[tabindex],[contenteditable]');
        if (focus) focus.focus({preventScroll:true});
        else document.activeElement?.blur();
        const options = {bubbles:true, cancelable:true, composed:true, clientX:px, clientY:py, view:window};
        for (const type of ['mousedown','mouseup','click']) {
            if (!target.isConnected) break;
            target.dispatchEvent(new MouseEvent(type, options));
        }
        return 'Clicked. Check the result with screenshot.';
    }
    const el = document.activeElement;
    if (!el || sensitive(el) || el.matches('iframe,frame,:disabled,[inert]'))
        return 'Error: Choose an ordinary text field or control first.';
    const editable = el.isContentEditable || el.matches('textarea,input:not([type]),input[type=text],input[type=search],input[type=url],input[type=email],input[type=tel],input[type=number]');
    if (action === 'type') {
        if (!editable || el.readOnly || !document.execCommand('insertText', false, value))
            return 'Error: Click an editable text field first.';
        return 'Inserted text.';
    }
    const send = type => el.dispatchEvent(new KeyboardEvent(type,
        {key:value,code:value,bubbles:true,composed:true,cancelable:true}));
    if (send('keydown') && el === document.activeElement) {
        if (value === 'Enter') {
            if (el.matches('button,a[href],input[type=submit]')) el.click();
            else if (el.matches('input') && el.form) el.form.requestSubmit();
            else if (editable) document.execCommand('insertLineBreak');
        } else if (value === 'Backspace' && editable) document.execCommand('delete');
        else if (value === 'Tab') {
            const nodes = [...document.querySelectorAll('a[href],button,input,select,textarea,[tabindex],[contenteditable]')]
                .filter(n => n.tabIndex >= 0 && !n.disabled && n.getClientRects().length && !sensitive(n));
            nodes[(nodes.indexOf(el) + 1) % nodes.length]?.focus();
        } else if (value.startsWith('Arrow') && editable) {
            const direction = ['ArrowLeft','ArrowUp'].includes(value) ? 'backward' : 'forward';
            window.getSelection()?.modify('move',direction,['ArrowUp','ArrowDown'].includes(value) ? 'line' : 'character');
        }
    }
    send('keyup');
    return 'Sent key. Check the result with screenshot.';
    """
}
