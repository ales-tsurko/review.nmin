local api = vim.api
local session = require("review.session")

local state = session.state

local M = {}

-- Give messages their own surface instead of reusing the code background.
function M.comment_highlights()
  local normal = api.nvim_get_hl(0, { name = "Normal", link = false })
  local title = api.nvim_get_hl(0, { name = "Title", link = false })
  local background

  for _, name in ipairs({ "NormalFloat", "CursorLine" }) do
    local color = api.nvim_get_hl(0, { name = name, link = false }).bg

    if color and color ~= normal.bg then
      background = color
      break
    end
  end

  local visual = api.nvim_get_hl(0, { name = "Visual", link = false })

  background = background or (vim.o.background == "light" and 0xe7ebf0 or 0x303844)

  local active_fg = visual.fg or normal.fg
  local active_bg = visual.bg or background

  api.nvim_set_hl(0, "NminReviewComment", { fg = normal.fg, bg = background })
  api.nvim_set_hl(0, "NminReviewAuthor", { fg = title.fg or normal.fg, bg = background, bold = true })
  api.nvim_set_hl(0, "NminReviewActive", { fg = active_fg, bg = active_bg })
  api.nvim_set_hl(0, "NminReviewActiveAuthor", { fg = active_fg, bg = active_bg, bold = true })
end

function M.message_tree(thread)
  local root = thread.messages[1]
  local children = {}

  for index = 2, #thread.messages do
    local message = thread.messages[index]
    local parent = type(message.parent) == "number" and message.parent or root.id

    children[parent] = children[parent] or {}
    table.insert(children[parent], message)
  end

  return root, children
end

-- Messages in the order their replies are drawn.
function M.message_order(thread)
  local root, children = M.message_tree(thread)
  local result = {}

  local function walk(message)
    result[#result + 1] = message

    for _, child in ipairs(children[message.id] or {}) do
      walk(child)
    end
  end

  walk(root)
  return result
end

-- Build the virtual lines for a thread and its reply tree.
function M.comment_lines(thread, width, active_message, outdated, folded)
  local root, children = M.message_tree(thread)
  local lines = {}
  local function line(text, highlight)
    local padding = math.max(0, width - vim.fn.strdisplaywidth(text))

    lines[#lines + 1] = { { text .. string.rep(" ", padding), highlight } }
  end

  local status = (thread.resolved and " [resolved]" or "") .. (outdated and " [outdated]" or "")

  if folded then
    local text = "  ▸ #" .. thread.id .. status .. " " .. root.author .. ": "
      .. (root.body:match("^[^\n]*") or "")

    line(text, active_message and "NminReviewActiveAuthor" or "NminReviewAuthor")
    return lines
  end

  local function render(message, prefix, branch, continuation)
    local selected = message.id == active_message
    local author = selected and "▶ " or "  "
    local author_highlight = selected and "NminReviewActiveAuthor" or "NminReviewAuthor"
    local body_highlight = selected and "NminReviewActive" or "NminReviewComment"

    line(author .. prefix .. branch .. message.author, author_highlight)

    for _, text in ipairs(vim.split(message.body:gsub("\n$", ""), "\n", { plain = true })) do
      line("  " .. prefix .. continuation .. text, body_highlight)
    end

    line("", body_highlight)

    local replies = children[message.id] or {}

    for index, child in ipairs(replies) do
      local last = index == #replies

      render(child, prefix .. continuation, last and "└─ " or "├─ ", last and "   " or "│  ")
    end
  end

  render(root, "", "#" .. thread.id .. status .. " ", "")

  return lines
end

-- Draw inline threads in diff buffers only.
function M.draw(ctx, buf, items)
  api.nvim_buf_clear_namespace(buf, state.marks, 0, -1)

  local inline = state.visible and ctx and ctx.diff
  state.drawn[buf] = inline and { ctx = ctx, items = items } or nil

  if not inline then
    return
  end

  for _, thread in ipairs(items or {}) do
    if session.in_buffer(ctx, buf, thread) then
      local selected = state.active and state.active.buf == buf and state.active.thread_id == thread.id
        and state.active.message_id or nil
      local outdated = not session.anchored(ctx, buf, thread)
      local folded = (thread.resolved or outdated) and not state.expanded[thread.id]

      api.nvim_buf_set_extmark(buf, state.marks, thread.last - 1, 0, {
        virt_lines = M.comment_lines(thread, vim.o.columns, selected, outdated, folded),
        virt_lines_leftcol = true,
      })
    end
  end
end

function M.threads_at_line(ctx, buf, items, line)
  local result = {}

  for _, thread in ipairs(items or {}) do
    if thread.first <= line and thread.last >= line and session.in_buffer(ctx, buf, thread) then
      result[#result + 1] = thread
    end
  end

  return result
end

function M.activate(ctx, buf, items, thread, message)
  local previous = state.active

  state.active = (thread and message) and { buf = buf, thread_id = thread.id, message_id = message.id } or nil

  if previous and previous.buf ~= buf then
    local entry = state.drawn[previous.buf]

    if entry then
      M.draw(entry.ctx, previous.buf, entry.items)
    end
  end

  M.draw(ctx, buf, items)
end

-- Keep the highlighted message in step with the cursor.
function M.sync_active(ctx, buf, items)
  local line = api.nvim_win_get_cursor(0)[1]
  local matches = M.threads_at_line(ctx, buf, items, line)
  local current_thread
  local current_message

  if state.active and state.active.buf == buf then
    for _, thread in ipairs(matches) do
      if thread.id == state.active.thread_id then
        current_thread = thread
        current_message = session.thread_message(thread, state.active.message_id)
        break
      end
    end
  end

  if current_thread and current_message then
    return
  end

  local thread = matches[1]
  local message = thread and thread.messages[1] or nil
  local next_id = message and message.id or nil
  local current_id = state.active and state.active.buf == buf and state.active.message_id or nil

  if current_id == next_id then
    return
  end

  M.activate(ctx, buf, items, thread, message)
end

-- Reload and redraw every visible review buffer.
function M.refresh()
  if not state.visible then
    return
  end

  local loaded = {}
  local seen = {}

  for _, win in ipairs(api.nvim_tabpage_list_wins(0)) do
    local buf = api.nvim_win_get_buf(win)

    if not seen[buf] and api.nvim_win_get_config(win).relative == "" then
      seen[buf] = true
      local ctx = session.context(buf, win)

      if ctx then
        local key = ctx.root .. "\0" .. ctx.target

        if loaded[key] == nil then
          loaded[key] = session.threads(ctx) or false
        end

        M.draw(ctx, buf, loaded[key])
      else
        M.draw(nil, buf)
      end
    end
  end
end

-- Hide or show all inline comments without discarding threads.
function M.toggle_comments()
  state.visible = not state.visible

  if state.visible then
    M.refresh()
    return
  end

  for _, buf in ipairs(api.nvim_list_bufs()) do
    if api.nvim_buf_is_loaded(buf) then
      api.nvim_buf_clear_namespace(buf, state.marks, 0, -1)
    end
  end

  state.drawn = {}
  state.active = nil
end

return M
