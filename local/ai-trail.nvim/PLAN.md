# ai-trail: review flow plan

This note checks the review flow asked for on 2026-12-11 against what nvim and Claude Code offer, and lists what is still open.

## Why the last test showed nothing

`~/.config/nvim` is at `3c5dee8`, the first version. The marks, `]e`/`[e`, `<leader>ao` and `<leader>ad` are on `ai-trail-next`, which was not merged. Without those mappings, `<leader>a` falls through to `a`, which starts insert mode, so the `o` is typed into the file.

## Feasibility per step

| Step                              | Feasible | How                                                     |
| --------------------------------- | -------- | ------------------------------------------------------- |
| Launch with a help overlay        | yes      | floating window, help in its title and footer           |
| Commits box over prompts box      | yes      | two buffers in one float, `<Tab>` switches box          |
| One, a range, or all              | yes      | Enter, visual-line range, `a`                           |
| Commits of a prompt, and back     | yes      | same window, filled with the other side                 |
| Explorer left, editor right       | yes      | new tab, file list buffer and editor window             |
| Editor header                     | yes      | winbar: file, n of total, keys                          |
| Hunk marks on by default          | built    | signs, line highlight, removed lines inline             |
| "To Claude" mark on current hunk  | yes      | virtual text on the hunk under the cursor               |
| Prompt template, user completes   | yes      | float with the template, send key                       |
| Find an open session              | partly   | `claude agents --json`, see below                       |
| Push the prompt into that session | partly   | `claude attach <id>` in a vsplit terminal, then paste   |
| New session when none is open     | yes      | `claude` in a vsplit terminal, then paste               |

### Selection

Enter on a line selects that one item. A visual-line selection followed by Enter selects a range: commits in history order, prompts in time order. `a` selects every item in the box.

One prompt can lead to several commits. This happens when a prompt's edits were committed in two steps, or when feature commits were later squashed. The second step lists them like any other set.

### Review tab

The left buffer lists the files of the selection, with their hunk count. The editor's winbar reads, for example:

`BoardSignals.h  3/7   [f ]f file   [e ]e hunk   o marks   c to Claude`

Marks are on when the tab opens. `o` hides and shows them.

### Sending a hunk to Claude

`claude agents --json` lists the active sessions, interactive and background, with their cwd, session id, name and status. The target is chosen in this order:

1. The session that made the hunk, when it is still active.
2. An active session whose cwd is in the same repository.
3. A new session in a vsplit terminal.

The prompt is written in an nvim float first, from this template:

```
About this hunk:
<hunk>
In file: <full path> at line <n>
I'd like to ask:
```

On send, nvim opens `claude attach <id>` (or `claude`) in a vertical split terminal and pastes the text with bracketed paste. The prompt lands in the input box, and Enter submits it.

Kitty has remote control on (`allow_remote_control yes`), so a kitty window can replace the vsplit.

## Not verified

- Whether `claude attach` works on a session that the agent view also shows, and whether the two views stay in step.
- How long the TUI takes to accept a paste after `claude attach`. The send needs a ready check or a short retry.
- Which session has focus. `claude agents --json` reports status (busy, idle), not focus, so "the focused session" cannot be detected. The order above replaces it.

## Standalone TUI later

The parser and the commit mapping are about 500 lines of Lua with no UI code. A lazygit-style TUI has two options:

- Reimplement them in the TUI's language, for example Rust with ratatui.
- Move them to a small CLI that prints JSON, used by both the nvim UI and a TUI.

## Open questions

- In the prompts box, does a range follow time order or list order (newest first)?
- Keys: `c` for "to Claude" and `o` for the marks toggle, or others?
- In the review tab, does the editor show the file as it is now, or as it was after the selection's last edit?
