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
  local string = api.nvim_get_hl(0, { name = "String", link = false })

  background = background or (vim.o.background == "light" and 0xe7ebf0 or 0x303844)

  local active_fg = visual.fg or normal.fg
  local active_bg = visual.bg or background
  local code_fg = string.fg or title.fg or normal.fg

  api.nvim_set_hl(0, "NminReviewComment", { fg = normal.fg, bg = background })
  api.nvim_set_hl(0, "NminReviewAuthor", { fg = title.fg or normal.fg, bg = background, bold = true })
  api.nvim_set_hl(0, "NminReviewActive", { fg = active_fg, bg = active_bg })
  api.nvim_set_hl(0, "NminReviewActiveAuthor", { fg = active_fg, bg = active_bg, bold = true })
  api.nvim_set_hl(0, "NminReviewCode", { fg = code_fg, bg = background })
  api.nvim_set_hl(0, "NminReviewStrong", { fg = normal.fg, bg = background, bold = true })
  api.nvim_set_hl(0, "NminReviewEmphasis", { fg = normal.fg, bg = background, italic = true })
  api.nvim_set_hl(0, "NminReviewActiveCode", { fg = code_fg, bg = active_bg })
  api.nvim_set_hl(0, "NminReviewActiveStrong", { fg = active_fg, bg = active_bg, bold = true })
  api.nvim_set_hl(0, "NminReviewActiveEmphasis", { fg = active_fg, bg = active_bg, italic = true })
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

-- Find the closing backtick run for an inline code span.
local function code_close(text, start, ticks)
  local search = start + #ticks

  while search <= #text do
    local close = text:find("`+", search)

    if not close then
      return
    end

    local run = text:match("^`+", close)

    if #run == #ticks then
      return close
    end

    search = close + #run
  end
end

-- Find the closing marker for strong or emphasized text.
local function emphasis_close(text, start, char, strong)
  local token = strong and (char .. char) or char
  local open = start + #token

  if text:sub(open, open):match("%s") then
    return
  end

  if char == "_" and text:sub(start - 1, start - 1):match("%w") then
    return
  end

  local search = open

  while search <= #text do
    local close = text:find(token, search, true)

    if not close then
      return
    end

    local before = text:sub(close - 1, close - 1)
    local after = text:sub(close + #token, close + #token)

    if close > open and not before:match("%s")
      and (strong or (before ~= char and after ~= char))
      and (char ~= "_" or not after:match("%w")) then
      return close, open, #token
    end

    search = close + 1
  end
end

-- Split one line of comment text into styled chunks.
local function inline_chunks(text, body_highlight, code_highlight, strong_highlight, emphasis_highlight)
  local chunks = {}
  local plain_start = 1
  local index = 1

  local function flush(stop)
    if stop >= plain_start then
      chunks[#chunks + 1] = { text:sub(plain_start, stop), body_highlight }
    end
  end

  while index <= #text do
    local char = text:sub(index, index)

    if char == "`" then
      local ticks = text:match("^`+", index)
      local close = code_close(text, index, ticks)

      if close then
        flush(index - 1)
        chunks[#chunks + 1] = { text:sub(index + #ticks, close - 1), code_highlight }
        index = close + #ticks
        plain_start = index
      else
        index = index + #ticks
      end
    elseif char == "*" or char == "_" then
      local strong = text:sub(index + 1, index + 1) == char
      local close, open, size = emphasis_close(text, index, char, strong)

      if close then
        flush(index - 1)
        chunks[#chunks + 1] = { text:sub(open, close - 1), strong and strong_highlight or emphasis_highlight }
        index = close + size
        plain_start = index
      else
        index = index + 1
      end
    else
      index = index + 1
    end
  end

  flush(#text)
  return chunks
end

-- Render a message body with inline styles and fenced code blocks.
local function body_lines(body, lead, body_highlight, code_highlight, strong_highlight, emphasis_highlight)
  local lines = {}
  local fence_char
  local fence_size

  for _, source in ipairs(vim.split(body:gsub("\n$", ""), "\n", { plain = true })) do
    local trimmed = source:match("^%s*(.-)%s*$")
    local run = trimmed:match("^([`~]+)")

    if fence_char then
      if run and run:sub(1, 1) == fence_char and #run >= fence_size and trimmed == run then
        fence_char = nil
      else
        lines[#lines + 1] = {
          { lead, body_highlight },
          { source, code_highlight },
        }
      end
    elseif run and #run >= 3
      and (trimmed:sub(#run + 1) == "" or trimmed:sub(#run + 1):match("^[%w_+.-]+$")) then
      fence_char, fence_size = run:sub(1, 1), #run
    else
      local chunks = { { lead, body_highlight } }

      vim.list_extend(chunks,
        inline_chunks(source, body_highlight, code_highlight, strong_highlight, emphasis_highlight))
      lines[#lines + 1] = chunks
    end
  end

  return lines
end

-- Build the virtual lines for a thread and its reply tree.
function M.comment_lines(thread, width, active_message, outdated, folded)
  local root, children = M.message_tree(thread)
  local lines = {}

  local function push(chunks, highlight)
    local used = 0

    for _, chunk in ipairs(chunks) do
      used = used + vim.fn.strdisplaywidth(chunk[1])
    end

    local padding = math.max(0, width - used)

    if padding > 0 then
      chunks[#chunks + 1] = { string.rep(" ", padding), highlight }
    end

    lines[#lines + 1] = chunks
  end

  local function line(text, highlight)
    push({ { text, highlight } }, highlight)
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
    local code_highlight = selected and "NminReviewActiveCode" or "NminReviewCode"
    local strong_highlight = selected and "NminReviewActiveStrong" or "NminReviewStrong"
    local emphasis_highlight = selected and "NminReviewActiveEmphasis" or "NminReviewEmphasis"
    local lead = "  " .. prefix .. continuation

    line(author .. prefix .. branch .. message.author, author_highlight)

    for _, chunks in ipairs(body_lines(message.body, lead, body_highlight, code_highlight,
      strong_highlight, emphasis_highlight)) do
      push(chunks, body_highlight)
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
