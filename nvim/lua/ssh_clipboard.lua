-- Over SSH there is no Wayland clipboard, so with clipboard=unnamedplus yanks and pastes
-- never reach the Mac. Use OSC 52 instead: a yank is sent to the client terminal, and `p`
-- asks the terminal for its clipboard.
--
-- Reading needs the Mac terminal to allow it (Ghostty: `clipboard-read = allow`; with the
-- default `ask` it pops up a prompt on every paste). Inside tmux, `get-clipboard request`
-- makes tmux forward the question to the terminal instead of answering from its own buffer.
-- If the terminal never answers, `p` falls back to the last yank made in this nvim and stops
-- asking for the rest of the session.
local M = {}

local TIMEOUT_MS = 10000

local function osc52(reg, payload)
  return string.format('\027]52;%s;%s\027\\', reg == '+' and 'c' or 'p', payload)
end

function M.setup()
  if not (vim.env.SSH_TTY or vim.env.SSH_CONNECTION) then
    return
  end

  local last = {} -- reg -> { lines, regtype } of the last yank made in this nvim
  local terminal_answers = true

  local function copy(reg)
    return function(lines, regtype)
      last[reg] = { lines, regtype }
      vim.api.nvim_ui_send(osc52(reg, vim.base64.encode(table.concat(lines, '\n'))))
    end
  end

  -- Returns the terminal's clipboard text, or nil plus vim.wait's status (-1 timeout, -2 Ctrl-C).
  local function ask_terminal(reg)
    local contents
    local id = vim.api.nvim_create_autocmd('TermResponse', {
      callback = function(ev)
        local encoded = ev.data.sequence:match('\027%]52;%w*;([A-Za-z0-9+/=]*)')
        if encoded then
          local ok, decoded = pcall(vim.base64.decode, encoded)
          contents = ok and decoded or ''
          return true
        end
      end,
    })
    vim.api.nvim_ui_send(osc52(reg, '?'))

    local done = function()
      return contents ~= nil
    end
    local ok, status = vim.wait(1000, done, 5)
    if not ok and status == -1 then
      vim.api.nvim_echo({ { 'Waiting for the terminal clipboard (Ctrl-C to cancel)...' } }, false, {})
      ok, status = vim.wait(TIMEOUT_MS - 1000, done, 20)
      vim.api.nvim_echo({ { '' } }, false, {})
    end
    if not ok then
      pcall(vim.api.nvim_del_autocmd, id)
      return nil, status
    end
    return contents
  end

  local function paste(reg)
    return function()
      local mine = last[reg]
      if not terminal_answers then
        return mine or { { '' }, 'v' }
      end

      local contents, status = ask_terminal(reg)
      if contents == nil then
        if status == -1 then
          terminal_answers = false
          vim.notify('No clipboard answer from terminal; p now pastes last yank', vim.log.levels.WARN)
        end
        return mine or { { '' }, 'v' }
      end

      contents = contents:gsub('\r\n', '\n')
      -- Our own yank coming back: keep its register type, so `yy` then `p` stays linewise.
      if mine and table.concat(mine[1], '\n') == contents then
        return mine
      end
      -- Text copied on the Mac. A trailing newline makes nvim paste it linewise.
      return vim.split(contents, '\n', { plain = true })
    end
  end

  vim.g.clipboard = {
    name = 'OSC 52 (SSH)',
    copy = { ['+'] = copy('+'), ['*'] = copy('*') },
    paste = { ['+'] = paste('+'), ['*'] = paste('*') },
  }
end

return M
