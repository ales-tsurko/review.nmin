# review.nmin

A local code review comments extension for Diffview+. Comments render inline in
Diffview+ and are stored in SQLite next to the repository.

![Inline review comments in Diffview+](assets/review.png)




## Requirements

- Neovim 0.12+
- [diffview-plus.nvim](https://github.com/dlyongemallo/diffview-plus.nvim)
- Git
- POSIX `sh`
- `sqlite3` with JSON support




## Install

Install the CLI into your system's normal bin directory so that it is in
`PATH`.

For example:

```sh
install -m 755 bin/nmin-review ~/.local/bin/
```

Install the plugin with `vim.pack`:

```lua
vim.pack.add({ "https://github.com/ales-tsurko/review.nmin" })
require("review").setup()
```




## Use

Open a diff with `:DiffviewOpen`, then use `:ReviewComment` on a line or
selection. `:ReviewReply`, `:ReviewEdit`, `:ReviewDelete`, and
`:ReviewToggleResolve` work on commented code. Save a comment with `:w`;
close the editor with `:q`.

`:ReviewThreads` opens every comment and reply in the quickfix list.
`:ReviewNextUnresolved` and `:ReviewPreviousUnresolved` move between open
threads. `:ReviewToggleFold` expands folded resolved or outdated threads.

> See `:help review.nmin` for the full command and usage reference.
