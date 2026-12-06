---
name: nmin-review
description: Use when someone asks to read, leave, or answer local review comments.
---

# review.nmin

Run `nmin-review` from the Git worktree under review.

- `list` returns the worktree draft as JSON. Use `list SHA` for a commit.
- `reply THREAD [MESSAGE]` reads your reply from stdin. Use the parent message
  ID to reply to a specific message. Omit it to reply to the original comment.
  Set `NMIN_REVIEW_AUTHOR`.
- `edit MESSAGE` reads replacement text from stdin. Use the message ID.
- `delete MESSAGE` removes a message and its replies. Deleting a thread's
  original comment removes the whole thread.
- `prune [draft|SHA]` removes threads whose files or line ranges no longer exist
  in the target.
- `resolve THREAD` marks a thread resolved. `reopen THREAD` brings it back. Do
  not resolve or reopen a thread unless the commenter asks. The commenter
  resolves their own threads by default.
- `add draft FILE new FIRST LAST` starts a thread from stdin on working code.
  Use a commit SHA in place of `draft` for a commit review and `old` for the
  base side or `index` for staged code in a draft. Line numbers are one-based
  and inclusive.
- `link THREAD SHA` moves that draft thread and its history to the commit. Use
  it when the reviewer asks to link a thread.

Use the saved code snapshot to understand the original comment if its lines have
moved. Keep discussion in the same thread. Wrap reply prose to the reviewed
file's configured line width (`textwidth` or `.editorconfig`); use 80 columns
when the file does not set one.
