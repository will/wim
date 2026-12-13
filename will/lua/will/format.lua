local utils = require "will.utils"
local M = {}

-- filetypes formatted by a program of their own. The rest go through their LSP, see will.lsp
local formatters_by_ft = {
  lua = { "stylua" },
  crystal = { "crystal" },
}

-- falls back to the LSP when the program is not installed
local opts = { timeout_ms = 10000, lsp_format = "fallback" }

--- Whether conform formats this buffer, in which case its LSP should stay out of it.
---@param buf integer
---@return boolean
function M.handles(buf) return utils.sandboxed() and formatters_by_ft[vim.bo[buf].filetype] ~= nil end

function M.format()
  if M.handles(0) then
    require("conform").format(opts)
  else
    vim.lsp.buf.format()
  end
end

function M.setup()
  if not utils.sandboxed() then return end

  utils.packadd "conform.nvim" -- https://github.com/stevearc/conform.nvim
  require("conform").setup {
    formatters_by_ft = formatters_by_ft,
    format_on_save = function(buf)
      if M.handles(buf) then return opts end
    end,
  }
end

return M
