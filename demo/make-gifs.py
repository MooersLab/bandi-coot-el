#!/usr/bin/env python3
"""Record the GIFs in the README from a real terminal Emacs session.

Usage: make-gifs.py /path/to/site-packages/coot

Emacs runs inside a private tmux server and talks to the bridge started by
test/fake-bridge.py, so the translator, the bridge, and the Scheme interpreter
are real and only Coot itself is a stand-in. Needs tmux, Emacs, and Pillow.
"""

import os
import re
import subprocess
import sys
import tempfile
import time
from pathlib import Path

from PIL import Image, ImageDraw, ImageFont

REPO = Path(__file__).resolve().parent.parent
IMAGES = REPO / "images"
EMACS = os.environ.get("EMACS", "emacs")
FONT_FILE = os.environ.get("DEMO_FONT", "/System/Library/Fonts/Menlo.ttc")

BRIDGE_PORT = 18799  # differs from the test port, so both can run at once
COLUMNS, ROWS = 94, 16
TAB_WIDTH = 8
FONT_SIZE = 18
MARGIN = 14
WAIT_SECONDS = 10

TYPING_MS = 60
PAUSE_MS = 900
READING_MS = 2600

FOREGROUND = (36, 41, 47)
BACKGROUND = (255, 255, 255)
BASE_COLORS = [
    (0, 0, 0), (178, 24, 24), (24, 120, 24), (150, 100, 0),
    (30, 70, 180), (140, 40, 140), (0, 120, 130), (200, 200, 200),
    (100, 100, 100), (230, 60, 60), (40, 160, 40), (200, 150, 0),
    (60, 110, 230), (180, 70, 180), (0, 160, 170), (255, 255, 255),
]  # fmt: skip


def xterm_color(index):
    """Return the RGB color for an index in the 256-color palette."""
    if index < 16:
        return BASE_COLORS[index]
    if index >= 232:
        gray = 8 + 10 * (index - 232)
        return (gray, gray, gray)
    index -= 16
    levels = (0, 95, 135, 175, 215, 255)
    return (levels[index // 36], levels[index // 6 % 6], levels[index % 6])


class Style:
    """The colors and attributes in force at one point of the screen text."""

    def __init__(self):
        self.reset()

    def reset(self):
        self.foreground = FOREGROUND
        self.background = BACKGROUND
        self.bold = False
        self.inverse = False

    def apply(self, codes):
        """Update the style from the numbers of one SGR escape sequence."""
        codes = iter(codes)
        for code in codes:
            if code == 0:
                self.reset()
            elif code in (1, 22):
                self.bold = code == 1
            elif code in (7, 27):
                self.inverse = code == 7
            elif code in (38, 48):
                self._set(code == 38, self._extended_color(codes))
            elif code in (39, 49):
                self._set(code == 39, FOREGROUND if code == 39 else BACKGROUND)
            elif 30 <= code <= 37 or 40 <= code <= 47:
                self._set(code < 40, BASE_COLORS[code % 10])
            elif 90 <= code <= 97 or 100 <= code <= 107:
                self._set(code < 100, BASE_COLORS[code % 10 + 8])

    @staticmethod
    def _extended_color(codes):
        if next(codes) == 5:
            return xterm_color(next(codes))
        return (next(codes), next(codes), next(codes))

    def _set(self, is_foreground, color):
        if is_foreground:
            self.foreground = color
        else:
            self.background = color

    def colors(self, under_cursor):
        """Return the foreground and background to draw with."""
        if self.inverse != under_cursor:
            return self.background, self.foreground
        return self.foreground, self.background


class Renderer:
    """Draw tmux screen captures as images."""

    def __init__(self):
        self.regular = ImageFont.truetype(FONT_FILE, FONT_SIZE, index=0)
        self.bold = ImageFont.truetype(FONT_FILE, FONT_SIZE, index=1)
        self.cell_width = round(self.regular.getlength("M"))
        self.cell_height = round(FONT_SIZE * 1.3)

    def draw(self, screen, cursor):
        size = (
            COLUMNS * self.cell_width + 2 * MARGIN,
            ROWS * self.cell_height + 2 * MARGIN,
        )
        image = Image.new("RGB", size, BACKGROUND)
        canvas = ImageDraw.Draw(image)
        style = Style()
        for row, line in enumerate(screen.split("\n")[:ROWS]):
            self._draw_line(canvas, row, line, style, cursor)
        return image

    def _draw_line(self, canvas, row, line, style, cursor):
        column = 0
        for codes, character in re.findall(r"\x1b\[([\d;]*)m|(.)", line):
            if not character:
                style.apply([int(code or 0) for code in codes.split(";")])
                continue
            if character == "\t":
                end = (column // TAB_WIDTH + 1) * TAB_WIDTH
                self._draw_blanks(canvas, row, range(column, end), style, cursor)
                column = end
                continue
            self._draw_cell(canvas, row, column, character, style, cursor)
            column += 1
        self._draw_blanks(canvas, row, range(column, COLUMNS), style, cursor)

    def _draw_blanks(self, canvas, row, columns, style, cursor):
        for column in columns:
            self._draw_cell(canvas, row, column, " ", style, cursor)

    def _draw_cell(self, canvas, row, column, character, style, cursor):
        foreground, background = style.colors((column, row) == cursor)
        x = MARGIN + column * self.cell_width
        y = MARGIN + row * self.cell_height
        box = (x, y, x + self.cell_width - 1, y + self.cell_height - 1)
        canvas.rectangle(box, fill=background)
        font = self.bold if style.bold else self.regular
        canvas.text((x, y + 1), character, font=font, fill=foreground)


class Recorder:
    """Drive Emacs inside tmux and collect frames."""

    def __init__(self, bridge_file, visit=None):
        self.socket = f"bandi-coot-demo-{os.getpid()}"
        self.renderer = Renderer()
        self.frames = []
        command = [
            EMACS, "-nw", "-Q", "-L", str(REPO), "-l", str(REPO / "demo/demo-init.el"),
            "--eval", f'(setq bandi-coot-bridge-file "{bridge_file}")',
        ]  # fmt: skip
        if visit:
            command.append(str(visit))
        self._tmux(
            "-f", "/dev/null", "new-session", "-d",
            "-x", str(COLUMNS), "-y", str(ROWS), *command,
            ";", "set-option", "-g", "status", "off",
        )  # fmt: skip

    def __enter__(self):
        return self

    def __exit__(self, *exc_info):
        self._tmux("kill-server")

    def _tmux(self, *args):
        command = ["tmux", "-L", self.socket, *args]
        return subprocess.run(
            command, check=True, capture_output=True, text=True
        ).stdout

    def _screen(self):
        return self._tmux("capture-pane", "-p", "-e", "-N")

    def _cursor(self):
        position = self._tmux("display-message", "-p", "#{cursor_x} #{cursor_y}")
        x, y = position.split()
        return int(x), int(y)

    def wait_for(self, text):
        """Wait until the screen shows the text, or fail with the screen."""
        deadline = time.monotonic() + WAIT_SECONDS
        while time.monotonic() < deadline:
            plain = re.sub(r"\x1b\[[\d;]*m", "", self._screen())
            if text in plain:
                return
            time.sleep(0.02)
        raise TimeoutError(f"{text!r} never appeared in:\n{plain}")

    def _wait_for_change(self, before):
        deadline = time.monotonic() + 1
        while time.monotonic() < deadline:
            if (self._screen(), self._cursor()) != before:
                return
            time.sleep(0.005)

    def snap(self, milliseconds):
        """Record the present screen as a frame."""
        image = self.renderer.draw(self._screen(), self._cursor())
        self.frames.append((image, milliseconds))

    def press(self, *keys):
        """Send keys by their tmux names without recording a frame."""
        # A bare semicolon would end the tmux command.
        self._tmux("send-keys", *(key.replace(";", "\\;") for key in keys))

    def type(self, text):
        """Type text with one frame for each character."""
        for character in text:
            before = (self._screen(), self._cursor())
            if character == "\n":
                self.press("Enter")
            else:
                self._tmux("send-keys", "-l", "--", character.replace(";", "\\;"))
            self._wait_for_change(before)
            self.snap(TYPING_MS)

    def command(self, *keys, shows):
        """Run a key sequence and record the screen once it shows a text."""
        self.snap(PAUSE_MS)
        self.press(*keys)
        self.wait_for(shows)
        self.snap(READING_MS)

    def save(self, name):
        """Write the frames as a looping GIF in the images folder."""
        images = [image for image, _ in self.frames]
        palette = images[-1].quantize(colors=64)
        indexed = [
            image.quantize(palette=palette, dither=Image.Dither.NONE)
            for image in images
        ]
        path = IMAGES / name
        indexed[0].save(
            path,
            save_all=True,
            append_images=indexed[1:],
            duration=[milliseconds for _, milliseconds in self.frames],
            loop=0,
            optimize=True,
        )
        print(f"{path.relative_to(REPO)}: {len(indexed)} frames")


def record_eval(bridge_file):
    """Send two forms, then show the log of what went to Bandicoot."""
    with Recorder(bridge_file) as demo:
        demo.wait_for("*scratch*")
        demo.type("(molecule-name 0)")
        demo.command("C-c", ";", "e", shows='=> "model.pdb"')
        demo.type("\n(mapcar #'molecule-name (list 0 1))")
        demo.command("C-c", ";", "e", shows='("model.pdb" "map.mtz")')
        demo.command("C-c", ";", "l", shows="(map molecule-name (list 0 1))")
        demo.save("eval-last-sexp.gif")


def record_show_scheme(bridge_file):
    """Show the Scheme translation of a loop, then send the loop."""
    with Recorder(bridge_file) as demo:
        demo.wait_for("*scratch*")
        demo.type('(dolist (c (chain-ids 0))\n(message "chain %s" c))')
        demo.command("C-c", ";", "s", shows="(for-each (lambda (c)")
        demo.command("C-c", ";", "e", shows="chain B")
        demo.save("show-scheme.gif")


def record_org_babel(bridge_file, scratch):
    """Run one Org source block and insert its result."""
    org_file = scratch / "models.org"
    org_file.write_text("* Molecules in this session\n\n")
    with Recorder(bridge_file, visit=org_file) as demo:
        demo.wait_for("Molecules")
        demo.press("M->")
        demo.type("#+begin_src bandi-coot\n")
        demo.type("(mapcar #'molecule-name (list 0 1))\n#+end_src")
        demo.press("Up")
        demo.command("C-c", "C-c", shows="| model.pdb | map.mtz |")
        demo.save("org-babel.gif")


def start_bridge(package_dir, home):
    """Start the stand-in bridge and return its process and bridge file."""
    bridge_file = home / ".bandicoot-ai" / "bridge.json"
    process = subprocess.Popen(
        [sys.executable, REPO / "test/fake-bridge.py", package_dir, str(BRIDGE_PORT)],
        env={**os.environ, "HOME": str(home)},
    )
    deadline = time.monotonic() + WAIT_SECONDS
    while not bridge_file.exists():
        if process.poll() is not None or time.monotonic() > deadline:
            process.kill()
            raise RuntimeError("The stand-in bridge did not start")
        time.sleep(0.05)
    return process, bridge_file


def main():
    """Record every GIF."""
    if len(sys.argv) != 2:
        sys.exit(__doc__)
    IMAGES.mkdir(exist_ok=True)
    with tempfile.TemporaryDirectory() as scratch_name:
        scratch = Path(scratch_name)
        bridge, bridge_file = start_bridge(sys.argv[1], scratch)
        try:
            record_eval(bridge_file)
            record_show_scheme(bridge_file)
            record_org_babel(bridge_file, scratch)
        finally:
            bridge.terminate()
            bridge.wait()


if __name__ == "__main__":
    main()
