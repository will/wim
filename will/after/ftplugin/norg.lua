local o = vim.opt_local

o.conceallevel = 3
o.spell = true

o.textwidth = 119
o.colorcolumn = "120"

-- lz.n re-fires FileType once it has packadd'ed neorg, so this file can be sourced twice
-- for one buffer: the keymap below is `unique` and the autocommand would double up.
if not vim.b.will_norg_attached then
  vim.b.will_norg_attached = true
  require("will.journal").attach(0)

  -- neorg's indentexpr only re-runs on the line being edited, so reindent the lot on save
  vim.api.nvim_create_autocmd("BufWritePre", {
    group = vim.api.nvim_create_augroup("will_norg_reindent_" .. vim.api.nvim_get_current_buf(), { clear = true }),
    buffer = 0,
    desc = "Reindent the whole norg buffer",
    callback = function()
      local view = vim.fn.winsaveview()
      vim.cmd "silent keepjumps keeppatterns normal! gg=G"
      vim.fn.winrestview(view)
    end,
  })
end
