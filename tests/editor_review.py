"""Opt-in Mac UI regression. Run with PyObjC and Accessibility access.

python3 tests/editor_review.py dist/YAM.app

Only the isolated process receives keystrokes and Accessibility actions.
"""
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import time

import ApplicationServices as ax
import Quartz

from terminal_focus import desktop, wait_for


def attribute(item, name):
    error, value = ax.AXUIElementCopyAttributeValue(item, 'AX' + name, None)
    return value if not error else None


def descendants(item):
    yield item
    for child in attribute(item, 'Children') or []:
        yield from descendants(child)


def check(app, root):
    project = root / "Sample"
    project.mkdir()
    rows = project / "rows.txt"
    rows.write_text("one\ntwo\nthree\nfour\n")
    file = project / "hello.py"
    file.write_text('print("one")\n')

    def git(*args):
        subprocess.run(['git', '-c', 'user.name=Test', '-c', 'user.email=test@example.invalid',
                        '-c', 'commit.gpgsign=false', '-c', 'core.hooksPath=/dev/null', *args],
                       cwd=project, check=True, stdout=subprocess.DEVNULL)

    git('init', '-q')
    git('add', '.')
    git('commit', '-qm', 'Sample')
    home = root / "workspace"
    with desktop(app, home, vim=True) as yam:
        window = ax.AXUIElementCreateApplication(yam.pid)

        def element(label, role='AXButton'):
            return next((item for item in descendants(window)
                         if attribute(item, 'Role') == role and
                         label in (attribute(item, 'Description'), attribute(item, 'Title'), attribute(item, 'Help'))), None)

        def press(label, role='AXButton'):
            target = wait_for(lambda: element(label, role), label)
            assert ax.AXUIElementPerformAction(target, 'AXPress') == 0, label
            time.sleep(.25)

        def key(code, flags=0, char=None):
            yam.require_foreground()
            for down in [True, False]:
                event = Quartz.CGEventCreateKeyboardEvent(None, code, down)
                Quartz.CGEventSetFlags(event, flags)
                if char:
                    Quartz.CGEventKeyboardSetUnicodeString(event, len(char), char)
                Quartz.CGEventPostToPid(yam.pid, event)
            time.sleep(.08)

        def wait_for_editor(document=file):
            # The toolbar mounts before the asynchronous file read finishes.
            # Look for the document first, then require keyboard focus on it.
            expected = document.read_text()

            def loaded(item):
                return (item and attribute(item, 'Role') == 'AXTextArea' and
                        attribute(item, 'Value') == expected)

            wait_for(lambda: any(loaded(item) for item in descendants(window)), 'visible file text')
            yam.require_foreground()
            wait_for(lambda: loaded(attribute(window, 'FocusedUIElement')), 'focused editor with file')

        def composer_has_focus(text):
            field = attribute(window, 'FocusedUIElement')
            return (field and attribute(field, 'Role') in ('AXTextField', 'AXTextArea') and
                    attribute(field, 'Value') == text)

        def ex(command):
            key(41, Quartz.kCGEventFlagMaskShift, ':')
            for char in command:
                key({'q': 12, 'w': 13}[char], char=char)
            key(36)

        def space():
            return json.loads(yam('list'))['spaces'][0]

        def closed_file():
            tabs = space()['tabs']
            assert len(tabs) == 2
            return any(t['root']['id'] == panel and not t['root'].get('value') for t in tabs)

        args = ('editor', '--value', file.name, '--cwd', str(project))
        panel = yam('tab', 'editor', '--value', rows.name, '--cwd', str(project))
        wait_for_editor(rows)

        def at_line(number):
            # The gutter and the position readout share the active cursor.
            wait_for(lambda: any(attribute(item, 'Role') == 'AXStaticText' and
                                 attribute(item, 'Value') == f'{number}:1' for item in descendants(window)),
                     f'cursor on line {number}')

        key(9, char='v')
        key(38, char='j')
        key(38, char='j')
        at_line(3)  # The AppKit selection still starts on line 1.
        key(53)
        key(5, char='g')
        key(5, char='g')
        at_line(1)
        assert yam('open', '--pane', panel, file.name) == panel
        wait_for_editor()
        # Reopening in a reused pane and replacing an empty editor both
        # have to return keyboard focus after AppKit removes the old view.
        for command in ('choose', 'open', 'open', 'choose'):
            ex('q')
            wait_for(closed_file, 'close file while keeping the tab')
            wait_for(lambda: element('Show Files') and element('Open Folder…'), 'empty editor')
            if command == 'choose':
                panel = yam('choose', *args)
            else:
                assert yam('open', '--pane', panel, file.name) == panel
            wait_for_editor()
        print('Vim close and reopen kept focus across four document loads', flush=True)
        key(14, Quartz.kCGEventFlagMaskCommand | Quartz.kCGEventFlagMaskShift)
        time.sleep(.3)
        key(53)
        key(0, Quartz.kCGEventFlagMaskShift, 'A')
        key(7, char='x')
        key(53)
        ex('q')
        press('Cancel')
        assert not closed_file() and file.read_text() == 'print("one")\n'
        ex('wq')
        wait_for(closed_file, 'save and close file')
        assert file.read_text() == 'print("one")x\n'
        wait_for(lambda: element('Open Folder…'), 'project after save')
        assert not element('Show Files'), 'the file tree should still be visible'

        review = yam('tab', 'review', '--cwd', str(project))
        env = dict(os.environ, YAM_HOME=str(home), YAM_CWD=str(home))
        env.pop('YAM_PANE', None)
        request = dict(op='patch', path=file.name, layer='Unstaged')
        patch = json.loads(subprocess.check_output(
            [app / 'Contents/Helpers/yam', 'project', review, str(project), 'local'],
            env=env, text=True, input=json.dumps(request) + '\n', timeout=8))
        yam('comment', 'Unstaged', file.name, patch['hash'], 'new', '1', 'Keep this?')

        def thread():
            return space()['comments'][0]

        press('Reply', 'AXLink')
        key(7, char='x')
        key(36, Quartz.kCGEventFlagMaskCommand)
        wait_for(lambda: thread()['replies'], 'new reply')
        press('Reply actions', 'AXMenuButton')
        press('Edit…', 'AXMenuItem')
        # The edit field can mount while the menu is still relinquishing focus.
        wait_for(lambda: composer_has_focus('x'), 'editable reply with original text')
        key(0, Quartz.kCGEventFlagMaskCommand)
        key(7, char='x')
        key(7, char='x')
        press('Save changes')
        wait_for(lambda: thread()['replies'][0]['body'] == 'xx', 'edited reply saved')
        press('Resolve')
        # The service acknowledges a resolution before the inline card
        # disappears. Wait for the UI to commit it before opening history.
        wait_for(lambda: thread()['resolved'] and not element('Resolve'), 'resolved inline card')
        press('Review comments')
        wait_for(lambda: element('Done'), 'comment history popover')
        press('Reopen')
        assert not thread()['resolved']
        press('Done')
        for action in ['Cancel', 'Delete']:
            press('Reply actions', 'AXMenuButton')
            press('Delete…', 'AXMenuItem')
            press(action)
            assert bool(thread()['replies']) == (action == 'Cancel')
        yam('reply', thread()['id'], 'Check deletion of replies with the thread')
        press('Comment actions', 'AXMenuButton')
        press('Delete Thread…', 'AXMenuItem')
        press('Delete')
        assert not space().get('comments')


if __name__ == '__main__':
    if not ax.AXIsProcessTrusted():
        sys.exit("This UI test requires Accessibility access.")
    with tempfile.TemporaryDirectory(prefix='yam-review-') as temp:
        check(Path(sys.argv[1]).resolve(), Path(temp).resolve())
    print("Vim document close, draft safety, file tree and review thread controls passed")
