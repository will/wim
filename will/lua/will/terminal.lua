-- Floating shells that stay around while hidden. <c-j> shows and hides the first one,
-- 2<c-j> the second, and so on.
local M = {}

---@type table<integer, snacks.terminal>
local terminals = {}

--- Snacks finds its terminals again by working directory, which loses them on a :cd, so
--- they are kept here instead.
---@param count integer
local function open(count)
  require("lz.n").trigger_load "snacks.nvim"
  local terminal = Snacks.terminal.open(nil, {
    count = count,
    auto_close = false, -- leaves the window behind when the shell exits with an error
    win = {
      position = "float",
      border = "rounded",
      backdrop = false,
      width = function() return math.min(vim.o.columns, math.max(80, vim.o.columns - 20)) end,
      height = function() return math.min(vim.o.lines, math.max(20, vim.o.lines - 10)) end,
      wo = { winblend = 10 },
      keys = {
        hide_terminal = { "<c-j>", "hide", mode = "t" },
        term_normal = false, -- double escape, which programs in the terminal may want
      },
    },
  })
  terminal:on("WinLeave", function() terminal:hide() end, { buf = true })
  -- not terminal:on, which only listens while the window is showing
  vim.api.nvim_create_autocmd("TermClose", {
    buffer = terminal.buf,
    once = true,
    callback = function() terminal:close() end,
  })
  terminals[count] = terminal
  return terminal
end

---@param count integer?
function M.toggle(count)
  count = count or vim.v.count1
  local terminal = terminals[count]
  if terminal and terminal:buf_valid() then
    terminal:toggle()
  else
    open(count)
  end
end

--- Type a command into the first terminal, and show it
---@param cmd string
function M.run(cmd)
  local terminal = terminals[1]
  if terminal and terminal:buf_valid() then
    terminal:show():focus()
  else
    terminal = open(1)
  end
  vim.fn.chansend(vim.bo[terminal.buf].channel, cmd .. "\r")
end

return M
