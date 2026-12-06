local api = vim.api
local session = require("review.session")
local render = require("review.render")
local navigation = require("review.navigation")

local state = session.state

local M = {}

-- Open a floating scratch buffer and save its text through the review CLI.
local function compose(ctx, title, initial, args, env)
  local origin = api.nvim_get_current_win()
  local width = math.max(20, math.min(100, vim.o.columns - 4))
  local height = math.max(3, math.min(12, vim.o.lines - 4))
  local buf = api.nvim_create_buf(false, true)

  vim.bo[buf].buftype = "acwrite"
  vim.bo[buf].bufhidden = "wipe"
  api.nvim_buf_set_name(buf, "review://message/" .. buf)
  api.nvim_buf_set_lines(buf, 0, -1, false, vim.split(initial, "\n", { plain = true }))
  vim.bo[buf].modified = false

  local win = api.nvim_open_win(buf, true, {
    relative = "editor",
    row = math.max(0, math.floor((vim.o.lines - height) / 2)),
    col = math.max(0, math.floor((vim.o.columns - width) / 2)),
    width = width,
    height = height,
    style = "minimal",
    border = "rounded",
    title = title,
    title_pos = "center",
  })

  local saved
  api.nvim_create_autocmd("BufWriteCmd", {
    buffer = buf,
    callback = function()
      if saved then
        return
      end

      local body = table.concat(api.nvim_buf_get_lines(buf, 0, -1, false), "\n")

      if not session.review_command(ctx, args, body, env) then
        return
      end

      saved = true
      vim.bo[buf].modified = false

      vim.schedule(function()
        if api.nvim_win_is_valid(win) then
          api.nvim_win_close(win, true)
        end

        if api.nvim_win_is_valid(origin) then
          api.nvim_set_current_win(origin)
        end

        render.refresh()
      end)
    end,
  })
end

local function message_label(message)
  return message.author .. ": " .. message.body:match("^[^\n]*")
end

local function choose_message(thread, prompt, callback)
  if #thread.messages == 1 then
    callback(thread.messages[1])
    return
  end

  vim.ui.select(thread.messages, { prompt = prompt, format_item = message_label }, callback)
end

-- Reply to the selected message, or ask which one when there is no selection.
function M.reply(ctx, thread, message)
  local function reply_to(target)
    if target then
      compose(ctx, "Reply to comment", "", { "reply", tostring(thread.id), tostring(target.id) })
    end
  end

  if message then
    reply_to(message)
  else
    choose_message(thread, "Reply to which message?", reply_to)
  end
end

-- Edit the selected message, or ask which one when there is no selection.
function M.edit(ctx, thread, message)
  local function edit_message(target)
    if target then
      compose(ctx, "Edit comment", target.body, { "edit", tostring(target.id) })
    end
  end

  if message then
    edit_message(message)
  else
    choose_message(thread, "Edit which message?", edit_message)
  end
end

-- Delete the selected message after confirmation.
function M.delete_comment(ctx, thread, message)
  local function remove(target)
    if not target then
      return
    end

    local label = ("#%d %s: %s"):format(thread.id, target.author, target.body:match("^[^\n]*"))

    if vim.fn.confirm("Delete " .. label .. "?", "&Yes\n&No", 1) ~= 1 then
      return
    end

    if session.review_command(ctx, { "delete", tostring(target.id) }) then
      if state.active and state.active.buf == api.nvim_get_current_buf() and state.active.thread_id == thread.id then
        state.active = nil
      end

      render.refresh()
    end
  end

  if message then
    remove(message)
  else
    choose_message(thread, "Delete which message?", remove)
  end
end

local function pick_thread(matches, callback)
  vim.ui.select(matches, { prompt = "Review threads", format_item = function(thread)
    local status = thread.resolved and " [resolved]" or ""

    return ("#%d%s %s:%d %s"):format(thread.id, status, thread.file, thread.first,
      thread.messages[1].body:match("^[^\n]*"))
  end }, callback)
end

-- Require a reviewable buffer and tell the user when there is none.
local function selected_context()
  local ctx = session.context(api.nvim_get_current_buf())

  if not ctx then
    vim.notify("Select a file in a Git worktree or a code line in Diffview+.", vim.log.levels.WARN)
  end

  return ctx
end

-- Start a thread on the selected lines.
function M.add_comment(selection)
  local ctx = selected_context()

  if not ctx then
    return
  end

  local first, last = selection.line1, selection.line2
  local selected = session.snapshot(api.nvim_get_current_buf(), first, last)

  if selected == nil then
    return
  end

  compose(ctx, "Leave comment", "", {
    "add", ctx.target, ctx.file, ctx.side, tostring(first), tostring(last),
  }, { NMIN_REVIEW_EXPECT = selected })
end

-- Run an action on the thread anchored under the selection.
function M.at_thread(selection, action)
  local function threads_at_selection(ctx, buf, items)
    local matches = {}

    for _, thread in ipairs(items) do
      if session.in_buffer(ctx, buf, thread)
        and thread.first <= selection.line2 and thread.last >= selection.line1 then
        matches[#matches + 1] = thread
      end
    end

    return matches
  end

  local function active_thread(matches, buf)
    for _, thread in ipairs(matches) do
      if state.active and state.active.buf == buf and state.active.thread_id == thread.id then
        return thread, session.thread_message(thread, state.active.message_id)
      end
    end

    return #matches == 1 and matches[1] or nil
  end

  local selected = navigation.quickfix_review()

  if selected then
    action(selected.ctx, selected.thread, selected.message)
    return
  end

  local ctx = selected_context()

  if not ctx then
    return
  end

  local items = session.threads(ctx)

  if not items then
    return
  end

  local buf = api.nvim_get_current_buf()
  local matches = threads_at_selection(ctx, buf, items)

  if #matches == 0 then
    vim.notify("No comment on the selected code.")
    return
  end

  local thread, message = active_thread(matches, buf)

  if thread then
    if message then
      render.activate(ctx, buf, items, thread, message)
    end

    action(ctx, thread, message)
    return
  end

  pick_thread(matches, function(chosen)
    if chosen then
      action(ctx, chosen)
    end
  end)
end

function M.toggle_resolve(ctx, thread)
  local operation = thread.resolved and "reopen" or "resolve"

  if session.review_command(ctx, { operation, tostring(thread.id) }) then
    if state.active and state.active.buf == api.nvim_get_current_buf() and state.active.thread_id == thread.id then
      state.active = nil
    end

    render.refresh()
  end
end

function M.toggle_fold(ctx, thread)
  state.expanded[thread.id] = not state.expanded[thread.id]
  render.refresh()
end

return M
