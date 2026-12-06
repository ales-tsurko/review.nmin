# review.nmin

A local code review comments extension for Diffview+. Comments render inline in
Diffview+ and are stored in SQLite next to the repository.

![Inline review comments in Diffview+](assets/review.png)

Comments support inline code, emphasis, and fenced code blocks.




## Requirements

- Neovim 0.12+
- [diffview-plus.nvim](https://github.com/dlyongemallo/diffview-plus.nvim)
- Git
- POSIX `sh`
- `sqlite3` with JSON support




## Install

Install the plugin with `vim.pack`:

```lua
vim.pack.add({ "https://github.com/ales-tsurko/review.nmin" })
require("review").setup()
```

To make the binary follow updates, link the CLI into your system's normal bin
directory so that it is in `PATH`.

For example:

```sh
ln -sf \
  "$HOME/.local/share/nvim/site/pack/core/opt/review.nmin/bin/nmin-review" \
  "$HOME/.local/bin/nmin-review"
```

If your Neovim data directory is not the
default, use the path from `:echo stdpath("data")`.

To give a coding agent the review skill, install it with:

```sh
npx skills add ales-tsurko/review.nmin
```

Remove it with:

```sh
npx skills remove nmin-review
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
