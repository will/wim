local utils = require "will.utils"
local packadd = utils.packadd

---@diagnostic disable: missing-fields

-- diffview picks its VCS adapter when a command runs, trying git before jj, so in a
-- colocated repo git wins. Only the history panel wants jj, for change IDs and jj
-- commit stats: jujutsu.nvim shells out to `DiffviewOpen <sha>^!`, git revspec syntax
-- that jj cannot parse, so global detection has to stay on git.
local function jj_file_history(paths)
  local config = require("diffview.config").get_config()
  local previous = config.preferred_adapter
  config.preferred_adapter = "jj"
  local ok, err = pcall(vim.cmd, "DiffviewFileHistory " .. paths)
  config.preferred_adapter = previous
  if not ok then vim.notify(tostring(err), vim.log.levels.ERROR) end
end

---@type lz.n.Spec
return {
  {
    "which-key.nvim", -- https://github.com/folke/which-key.nvim
    event = "DeferredUIEnter",
    after = function() require("which-key").setup { preset = "modern" } end,
  },

  {
    "snacks.nvim", -- https://github.com/folke/snacks.nvim
    cmd = "Pick",
    beforeAll = function()
      if vim.fn.argc() == 1 then
        local stat = vim.uv.fs_stat(vim.fn.argv(0)) ---@diagnostic disable-line
        if stat and stat.type == "directory" then require("lz.n").trigger_load "snacks.nvim" end
      end
    end,
    after = function()
      require("snacks").setup {
        explorer = {},
        notifier = { style = "fancy", timeout = 5000 },
        picker = {
          ui_select = false, -- leave vim.ui.select alone
          sources = {
            projects = { dev = { "~/code" }, patterns = { ".git", ".jj" } },
          },
        },
      }

      -- :Pick files, :Pick grep, ... so that mappings and the dashboard can lazy load us
      vim.api.nvim_create_user_command("Pick", function(args) Snacks.picker[args.args]() end, {
        nargs = 1,
        complete = function(lead)
          local sources = vim.tbl_keys(require "snacks.picker.config.sources")
          table.sort(sources)
          return vim.tbl_filter(function(name) return vim.startswith(name, lead) end, sources)
        end,
      })

      -- not in keys below: blink's own <c-j> falls back to whatever was mapped when it came
      -- up, and lz.n's stub would press <c-j> again, forever
      vim.keymap.set("i", "<c-j>", "<esc><cmd>lua require('will.terminal').toggle()<cr>", { desc = "Toggle terminal" })

      vim.api.nvim_create_autocmd("TermOpen", {
        pattern = "term://*",
        group = vim.api.nvim_create_augroup("TerminalKeys", { clear = true }),
        callback = function(args)
          local function map(lhs, rhs) vim.keymap.set("t", lhs, rhs, { buffer = args.buf }) end
          map("jk", [[<C-\><C-n>]])
          map("<C-h>", [[<C-\><C-n><C-W>h]])
          map("<C-k>", [[<C-\><C-n><C-W>k]])
          map("<C-l>", [[<C-\><C-n><C-W>l]])
          -- hides will.terminal's own
          if not vim.b[args.buf].snacks_terminal then map("<C-j>", [[<C-\><C-n><C-W>j]]) end
        end,
      })

      -- the explorer would otherwise be left behind, filling the screen
      vim.api.nvim_create_autocmd("QuitPre", {
        group = vim.api.nvim_create_augroup("ExplorerLastWindow", { clear = true }),
        callback = function()
          local explorer = Snacks.picker.get({ source = "explorer" })[1]
          if not explorer or explorer:is_focused() then return end
          -- quitting a float, such as the terminal, leaves the window under it
          if vim.api.nvim_win_get_config(0).relative ~= "" then return end

          local theirs, others = {}, 0
          for _, win in ipairs(vim.api.nvim_tabpage_list_wins(0)) do
            if vim.bo[vim.api.nvim_win_get_buf(win)].filetype:find "^snacks_" then
              table.insert(theirs, win)
            elseif vim.api.nvim_win_get_config(win).relative == "" then
              others = others + 1
            end
          end
          if others > 1 then return end

          -- close() only gets to the windows a tick later, too late for this :quit
          explorer:close()
          for _, win in ipairs(theirs) do
            pcall(vim.api.nvim_win_close, win, true)
          end
        end,
      })
    end,
    keys = {
      { "<c-j>", "<cmd>lua require('will.terminal').toggle()<cr>", desc = "Toggle terminal" },
      { "<leader>jj", function() require("will.terminal").run "!!" end, desc = "Rerun last command" },
      { "<leader>e", "<cmd>Pick explorer<cr>", desc = "Explorer toggle" },
      { "<leader>ss", "<cmd>Pick resume<cr>", desc = "Resume" },
      { "<leader>sf", "<cmd>Pick files<cr>", desc = "Files" },
      { "<leader>sb", "<cmd>Pick git_branches<cr>", desc = "Checkout branch" },
      { "<leader>st", "<cmd>Pick grep<cr>", desc = "Find text" },
      { "<leader>sc", "<cmd>Pick colorschemes<cr>", desc = "Colorscheme" },
      { "<leader>sh", "<cmd>Pick help<cr>", desc = "Find Help" },
      { "<leader>sM", "<cmd>Pick man<cr>", desc = "Man Pages" },
      -- the same as :Noice pick, without needing noice to be up
      {
        "<leader>sn",
        function() Snacks.picker(require("noice.integrations.snacks").source) end,
        desc = "Notifications",
      },
      { "<leader>sR", "<cmd>Pick registers<cr>", desc = "Registers" },
      { "<leader>sk", "<cmd>Pick keymaps<cr>", desc = "Keymaps" },
      { "<leader>sC", "<cmd>Pick commands<cr>", desc = "Commands" },
    },
  },

  {
    "fileline.nvim", -- https://github.com/lewis6991/fileline.nvim
    event = "BufNewFile",
  },

  {
    "nvim-treesitter-context", -- https://github.com/nvim-treesitter/nvim-treesitter-context
    event = "BufReadPre",
    after = function() require("treesitter-context").setup { multiline_threshold = 1 } end,
  },

  {
    "vim-test", -- https://github.com/vim-test/vim-test
    cmd = { "TestNearest", "TestFile", "TestSuite", "TestLast" },
    before = function()
      vim.g["test#custom_strategies"] = { float = function(cmd) require("will.terminal").run(cmd) end }
      vim.g["test#strategy"] = "float"
      vim.g["test#ruby#rspec#executable"] = "ppspec"
    end,
    keys = {
      { "<leader>jd", "<cmd>TestNearest<CR>", desc = "Nearest" },
      { "<leader>jf", "<cmd>TestFile<CR>", desc = "File" },
      { "<leader>js", "<cmd>TestSuite<CR>", desc = "Suite" },
    },
  },

  {
    "neotest", -- https://github.com/nvim-neotest/neotest
    before = function() packadd "nvim-nio" end,
    after = function()
      packadd "neotest-rspec"
      require("neotest").setup {
        adapters = {
          require "neotest-rspec" {
            -- rspec_cmd = function() return { "pspec" } end
          },
        },
      }
    end,
    keys = {
      { "<leader>jk", function() require("neotest").run.run() end, desc = "Nearest (neotest)" },
      { "<leader>jK", function() require("neotest").run.attach() end, desc = "Nearest Attach (neotest)" },
      { "<leader>jo", function() require("neotest").output_panel.toggle() end, desc = "Toggle Output (neotest)" },
      { "<leader>jp", function() require("neotest").summary.toggle() end, desc = "Toggle Summary (neotest)" },
    },
  },

  {
    "gitsigns.nvim", -- https://github.com/lewis6991/gitsigns.nvim
    event = "BufReadPre",
    after = function()
      require("gitsigns").setup {
        numhl = true,
        -- git signs are rendered into 'statuscolumn' (see will.options) so they
        -- sit beside the line number instead of fighting diagnostics for the
        -- sign column
        signcolumn = false,
        current_line_blame_opts = { delay = 0 },
        on_attach = function(bufnr)
          local gitsigns = require "gitsigns"

          local function map(mode, l, r, desc, opts)
            opts = opts or { desc = desc }
            opts.buffer = bufnr
            vim.keymap.set(mode, l, r, opts)
          end

          -- Navigation
          map("n", "]c", function()
            if vim.wo.diff then
              vim.cmd.normal { "]c", bang = true }
            else
              gitsigns.nav_hunk "next"
            end
          end, "Next Hunk")

          map("n", "[c", function()
            if vim.wo.diff then
              vim.cmd.normal { "[c", bang = true }
            else
              gitsigns.nav_hunk "prev"
            end
          end, "Prev Hunk")

          -- Actions
          map("n", "<leader>hs", gitsigns.stage_hunk, "Stage Hunk")
          map("n", "<leader>hr", gitsigns.reset_hunk, "Reset Hunk")
          map("v", "<leader>hs", function() gitsigns.stage_hunk { vim.fn.line ".", vim.fn.line "v" } end, "Stage Hunk")
          map("v", "<leader>hr", function() gitsigns.reset_hunk { vim.fn.line ".", vim.fn.line "v" } end, "Reset Hunk")
          map("n", "<leader>hS", gitsigns.stage_buffer, "Stage Buffer")
          -- only touches the index, unlike <leader>hR
          map("n", "<leader>hU", gitsigns.reset_buffer_index, "Unstage Buffer")
          map("n", "<leader>hR", gitsigns.reset_buffer, "Reset Buffer")
          map("n", "<leader>hp", gitsigns.preview_hunk, "Preview Hunk")
          map("n", "<leader>hb", function() gitsigns.blame_line { full = true } end, "Blame Line")
          map("n", "<leader>tb", gitsigns.toggle_current_line_blame, "Toggle Line Blame")
          map("n", "<leader>hd", gitsigns.diffthis, "Diff this")
          map("n", "<leader>hD", function() gitsigns.diffthis "~" end, "Diff This ~")
          -- clears itself on CursorMoved, so it does not belong in the <leader>t toggles
          map("n", "<leader>hi", gitsigns.preview_hunk_inline, "Preview Hunk Inline")
          map("n", "<leader>hc", function() gitsigns.show("HEAD", { open = "vsplit" }) end, "Show Commit")

          -- Text object
          map({ "o", "x" }, "ih", ":<C-U>Gitsigns select_hunk<CR>")
        end,
      }
    end,
  },

  {
    "jujutsu.nvim", -- https://github.com/yannvanhalewyn/jujutsu.nvim
    before = function()
      packadd "diffview-plus.nvim"
      vim.cmd.runtime "plugin/diffview.lua"
    end,
    after = function()
      local jj = require "jujutsu-nvim"
      jj.setup { diff_preset = "diffview" }

      -- Patch to support custom jj log format (short lowercase change IDs like "mup")
      local jj_internal = require "jujutsu-nvim.jujutsu"
      jj_internal.extract_change_id = function(line)
        local clean = line:gsub("\27%[[@-~?]", ""):gsub("\27%[[0-9:;<=>?]*[!-/]*[@-~]", "")
        local change_id = clean:match "^%W*([a-z]+)%s"
        if change_id and #change_id >= 2 and #change_id <= 8 then return change_id end
      end

      -- Patch to accept 2+ char change IDs (default requires 4+)
      jj.with_change_at_cursor = function(operation)
        local line = vim.api.nvim_get_current_line()
        local change_id = jj_internal.extract_change_id(line)
        if change_id then
          operation(change_id)
        else
          vim.notify("Could not find change ID on current line", vim.log.levels.WARN)
        end
      end
    end,
    cmd = "JJ",
    keys = {
      { "<leader>jl", "<cmd>JJ log<cr>", desc = "JJ Log" },
      { "<leader>jh", function() jj_file_history "%" end, desc = "File history (jj)" },
      { "<leader>jH", function() jj_file_history "" end, desc = "Repo history (jj)" },
    },
  },

  {
    "trouble.nvim",
    cmd = "Trouble",
    after = function() require("trouble").setup() end,
    keys = {
      { "<leader>xx", "<cmd>Trouble diagnostics toggle<cr>", desc = "Diagnostics (Trouble)" },
      { "<leader>xX", "<cmd>Trouble diagnostics toggle filter.buf=0<cr>", desc = "Buffer Diagnostics (Trouble)" },
      { "<leader>cs", "<cmd>Trouble symbols toggle focus=false<cr>", desc = "Symbols (Trouble)" },
      {
        "<leader>cl",
        "<cmd>Trouble lsp toggle focus=false win.position=right<cr>",
        desc = "LSP Definitions / references / ... (Trouble)",
      },
      { "<leader>xL", "<cmd>Trouble loclist toggle<cr>", desc = "Location List (Trouble)" },
      { "<leader>xQ", "<cmd>Trouble qflist toggle<cr>", desc = "Quickfix List (Trouble)" },
    },
  },

  {
    "other.nvim", -- https://github.com/rgroli/other.nvim
    cmd = { "Other", "OtherSplit", "OtherVSplit" },
    keys = {
      { "<leader>a", "<cmd>Other<cr>", desc = "Other file" },
    },
    after = function()
      require("other-nvim").setup {
        mappings = {
          {
            pattern = "/app/(.*)/(.*).rb$",
            target = "/spec/%1/%2_spec.rb",
          },
          {
            pattern = "/spec/(.*)/(.*)_spec.rb$",
            target = "/app/%1/%2.rb",
          },
        },
      }
    end,
  },
}
