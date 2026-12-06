local api = vim.api
local session = require("review.session")
local render = require("review.render")
local comments = require("review.comments")
local navigation = require("review.navigation")

local M = {}

-- Keep inline comments in sync with editor and Diffview+ events.
local function watch_buffers()
  local group = api.nvim_create_augroup("NminReview", { clear = true })
  local state = session.state
  local refresh_pending

  local function schedule_refresh()
    if refresh_pending then
      return
    end

    refresh_pending = true

    vim.schedule(function()
      refresh_pending = false
      render.refresh()
    end)
  end

  api.nvim_create_autocmd("User", {
    group = group,
    pattern = "DiffviewDiffBufWinEnter",
    callback = function(event)
      local ctx = event.data

      if ctx.adapter == "git" then
        state.diffs[ctx.winid] = ctx
        schedule_refresh()
      end
    end,
  })
  api.nvim_create_autocmd("WinClosed", {
    group = group,
    callback = function(event)
      state.diffs[tonumber(event.match)] = nil
    end,
  })
  api.nvim_create_autocmd({ "BufEnter", "WinEnter", "BufWritePost", "FocusGained", "VimResized" },
    { group = group, callback = schedule_refresh })
  api.nvim_create_autocmd("BufWinEnter", {
    group = group,
    callback = function()
      vim.schedule(function()
        local buf = api.nvim_get_current_buf()
        local entry = state.drawn[buf]

        if entry then
          render.sync_active(entry.ctx, buf, entry.items)
        end
      end)
    end,
  })
  api.nvim_create_autocmd("CursorMoved", {
    group = group,
    callback = function()
      local buf = api.nvim_get_current_buf()

      if vim.bo[buf].filetype == "qf" then
        navigation.follow_quickfix()
        return
      end

      local entry = state.drawn[buf]

      if entry then
        render.sync_active(entry.ctx, buf, entry.items)
      end
    end,
  })
  api.nvim_create_autocmd("BufWipeout", {
    group = group,
    callback = function(event)
      state.drawn[event.buf] = nil

      if state.active and state.active.buf == event.buf then
        state.active = nil
      end
    end,
  })
  api.nvim_create_autocmd("ColorScheme", { group = group, callback = render.comment_highlights })
end

-- Check dependencies, then register commands and events.
function M.setup()
  for _, name in ipairs({ "sqlite3", "git" }) do
    if vim.fn.executable(name) ~= 1 then
      vim.notify("Review comments are unavailable. Add " .. name .. " to PATH and restart Neovim.",
        vim.log.levels.ERROR)
      return
    end
  end

  session.state.cli = vim.fn.exepath("nmin-review")

  if session.state.cli == "" then
    session.state.cli = api.nvim_get_runtime_file("bin/nmin-review", false)[1]
  end

  if not session.state.cli or vim.fn.executable(session.state.cli) ~= 1 then
    vim.notify("Review comments need nmin-review on PATH or in the plugin's bin directory.",
      vim.log.levels.ERROR)
    return
  end

  if vim.system({ session.state.cli, "check" }):wait().code ~= 0 then
    vim.notify("Review comments require sqlite3 with JSON support.", vim.log.levels.ERROR)
    return
  end

  render.comment_highlights()
  watch_buffers()
  api.nvim_create_user_command("ReviewComment", comments.add_comment, { range = true, desc = "Leave a new comment" })
  api.nvim_create_user_command("ReviewReply", function(selection)
    comments.at_thread(selection, comments.reply)
  end, { range = true, desc = "Reply to a comment on the selected code" })
  api.nvim_create_user_command("ReviewEdit", function(selection)
    comments.at_thread(selection, comments.edit)
  end, { range = true, desc = "Edit a comment on the selected code" })
  api.nvim_create_user_command("ReviewDelete", function(selection)
    comments.at_thread(selection, comments.delete_comment)
  end, { range = true, desc = "Delete a comment and its replies" })
  api.nvim_create_user_command("ReviewToggleResolve", function(selection)
    comments.at_thread(selection, comments.toggle_resolve)
  end, { range = true, desc = "Resolve or reopen a thread" })
  api.nvim_create_user_command("ReviewToggleFold", function(selection)
    comments.at_thread(selection, comments.toggle_fold)
  end, { range = true, desc = "Expand or fold a resolved or outdated thread" })
  api.nvim_create_user_command("ReviewNextUnresolved", function()
    navigation.goto_thread(1)
  end, { desc = "Go to the next unresolved review thread" })
  api.nvim_create_user_command("ReviewPreviousUnresolved", function()
    navigation.goto_thread(-1)
  end, { desc = "Go to the previous unresolved review thread" })
  api.nvim_create_user_command("ReviewRefresh", render.refresh, { desc = "Refresh inline comments" })
  api.nvim_create_user_command("ReviewThreads", navigation.browse_threads,
    { desc = "Browse comments and replies" })
  api.nvim_create_user_command("ReviewToggle", render.toggle_comments, { desc = "Show or hide inline review comments" })
end

return M
