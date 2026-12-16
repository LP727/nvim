---
name: show-code
description: Open the code under discussion in the operator's nvim, with the relevant lines highlighted and a note on each. Use when the operator asks to see the code ("show me the code", "where is that", "open it in nvim"), or asks about a feature or a sequence that lives in specific lines.
allowed-tools: Bash, Read, Grep, Write
---

# show-code

Writes a trail of code spots and opens it with ai-trail in the operator's
running nvim. Without a running nvim, one starts in the tmux or kitty split
next to the focused one, when that split sits at a shell. Otherwise a new
kitty window opens one.

## Steps

1. Pick the spots that carry the point: the lines a decision turns on, or
   the steps of a sequence in the order they run. Keep it to what the
   question needs, usually 2 to 10 spots.
2. Read each file and take the line numbers from it. Do not guess them.
3. Write the trail to `$CLAUDE_JOB_DIR/tmp/trail.json` when that folder
   exists, else to a file from `mktemp --suffix=.json`:

   ```json
   {"title": "Boot sequence", "root": "<git toplevel>",
    "session": "<$CLAUDE_CODE_SESSION_ID>",
    "spots": [{"file": "src/boot.c", "start": 40, "end": 58,
               "text": "void boot(void)", "note": "Waits for the clock"}]}
   ```

   - `file` is relative to `root`, or absolute.
   - `start` and `end` are 1-based and inclusive.
   - `text` is the exact first line of the range. It finds the spot again
     when the file moved.
   - `note` is one short sentence on why the spot matters here.
   - Spots go in reading order. The review walks the files in that order.
4. Run `~/.config/nvim/local/ai-trail.nvim/bin/ai-trail-open <trail file>`.
5. Reply in one line: what opened and where. `]e` and `[e` walk the spots,
   `]f` and `[f` the files, and `c` asks about the spot under the cursor.
